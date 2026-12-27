//! The pinned node of the npm rules, `buildrules//rules/npm:node` (rules/npm/node.bzl), built by the engine and run for real
//! (docs/design/npm-from-package-lock.md, section 10, step 0): the engine evaluates the build files, analyses `npm_node`, `npm_test` and
//! `npm_build`, fetches each download through engine/fetch, which checks its pin, and stores every output; each command it hands a sandbox
//! is run as a process by `Host` below, over the inputs the engine laid out from its store. The node is the real one: the files of
//! rules/node's `:node` and `:native_libs` and of rules/npm's `:npm_run`, which engine/test/BUCK stages below BUILDRULES_TEST_WORK and the
//! repository's fixture rules download (an executable reaches an action only as an output: a source of the tree is 0644).
//!
//! `Host` is a stand-in for the engine's sandbox, not a sandbox: the command sees this machine's root, as a farm action does. It lays out
//! the request's inputs below a fresh directory, runs `argv` there with the request's environment and a fresh HOME and TMPDIR (as
//! engine/sandbox gives them), and reads each output back.
//!
//! The last two tests hold the pin of the node archive (rules/node/pins.bzl) as the engine fetches it with one `download_file`, the action
//! of rules/core's `pinned_file`:
//! the archive's bytes are its pin's, and a pin whose sha256 is not theirs is refused, with nothing stored.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const store = @import("store");
const tstr = store.tstr;
const fetch = @import("fetch");
const executor = @import("job").executor;
const kit = @import("kit_test.zig");
const tst = @import("test_record.zig");
const t = std.testing;

/// RULES.toml: the kit's platforms, with the cell `buildrules`.
const rules_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\buildrules = "buildrules"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
;

/// The fixture rules: a directory of downloaded files, and a downloaded executable whose RunInfo is itself.
const fixture_bzl =
    \\def _fetched_dir(ctx):
    \\    files = {}
    \\    for path, (url, sha256, size, executable) in ctx.attrs.files.items():
    \\        f = ctx.actions.declare_output(path.replace("/", "_"))
    \\        ctx.actions.download_file(f.as_output(), url, sha256 = sha256, size_bytes = size, is_executable = executable)
    \\        files[path] = f
    \\    return [DefaultInfo(default_output = ctx.actions.copied_dir("out", files))]
    \\
    \\fetched_dir = rule(impl = _fetched_dir, attrs = {"files": attrs.dict(attrs.string(), attrs.tuple(attrs.string(), attrs.string(), attrs.int(), attrs.bool()))})
    \\
    \\def _fetched_tool(ctx):
    \\    f = ctx.actions.declare_output(ctx.label.name)
    \\    ctx.actions.download_file(f.as_output(), ctx.attrs.url, sha256 = ctx.attrs.sha256, size_bytes = ctx.attrs.size, is_executable = True)
    \\    return [DefaultInfo(default_output = f), RunInfo(args = cmd_args(f))]
    \\
    \\fetched_tool = rule(impl = _fetched_tool, attrs = {"url": attrs.string(), "sha256": attrs.string(), "size": attrs.int()})
    \\
;

const web_build =
    \\load("@buildrules//rules/npm:defs.bzl", "npm_build", "npm_modules", "npm_test")
    \\
    \\npm_modules(name = "modules", lockfile = "package-lock.json")
    \\
    \\npm_test(name = "version", script = "version", modules = ":modules", srcs = ["package.json"])
    \\
    \\npm_test(name = "libs", script = "libs", modules = ":modules", srcs = ["package.json", "libs.js"])
    \\
    \\npm_test(name = "exits", script = "exits", modules = ":modules", srcs = ["package.json"])
    \\
    \\npm_build(name = "dist", script = "build", out = "dist", modules = ":modules", srcs = ["package.json", "write.js"])
    \\
;

/// A lockfile with no package: the tree is built in-process, with no download.
const lock = "{\"name\": \"web\", \"lockfileVersion\": 3, \"requires\": true, \"packages\": {\"\": {\"name\": \"web\"}}}";

const package_json =
    \\{"name": "web", "version": "1.0.0", "scripts": {
    \\  "version": "node -e \"console.log(process.version)\"",
    \\  "libs": "node libs.js",
    \\  "exits": "node -e \"process.exit(3)\"",
    \\  "build": "node write.js"
    \\}}
;

/// Prints each library node mapped whose name starts with lib, one path a line: where its C++ runtime came from.
const libs_js =
    \\const maps = require('fs').readFileSync('/proc/self/maps', 'utf8').split('\n');
    \\const paths = new Set(maps.map((l) => l.split(' ').pop()).filter((p) => /\/lib(stdc\+\+|gcc_s)\.so/.test(p)));
    \\console.log([...paths].sort().join('\n'));
    \\
;

const write_js =
    \\const fs = require('fs');
    \\fs.mkdirSync('dist');
    \\fs.writeFileSync('dist/hello.txt', `Hello from ${process.version}\n`);
    \\
;

/// The directory the tests' data is staged in (engine/test/BUCK).
fn work(a: Allocator) ![]const u8 {
    return std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
}

fn data(a: Allocator, path: []const u8) ![]const u8 {
    return std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ try work(a), path }), 1 << 30);
}

/// The version rules/node/pins.bzl pins, as node prints it: `v<version>`.
fn pinnedVersion(a: Allocator) ![]const u8 {
    const pins = try data(a, "node/pins.bzl");
    const key = "\"version\": \"";
    const at = (std.mem.indexOf(u8, pins, key) orelse return error.NoVersion) + key.len;
    return std.mem.concat(a, u8, &.{ "v", pins[at .. at + std.mem.indexOfScalarPos(u8, pins, at, '"').? - at] });
}

// ---- The network: each URL served from a file of the data ------------------------------------------------------------------------------

const Served = struct { url: []const u8, path: []const u8 };

/// engine/fetch's network over files: a URL it serves is 200 with the bytes of its file, any other is 404. No request leaves the process.
const Files = struct {
    a: Allocator,
    served: []const Served,
    gets: usize = 0,

    fn http(f: *Files) fetch.Http {
        return .{ .ctx = f, .vtable = &.{ .get = get } };
    }

    fn get(ctx: *anyopaque, url: []const u8, max: u64, sink: fetch.Sink, status: *u16) anyerror!void {
        const f: *Files = @ptrCast(@alignCast(ctx));
        f.gets += 1;
        for (f.served) |s| if (std.mem.eql(u8, s.url, url)) {
            const bytes = try std.fs.cwd().readFileAlloc(f.a, s.path, 1 << 30);
            if (bytes.len > max) return error.TooLarge;
            status.* = 200;
            return sink.write(bytes);
        };
        status.* = 404;
        return error.HttpStatus;
    }
};

// ---- Host: the commands run as processes ------------------------------------------------------------------------------------------------

/// Runs each request as a process below `dir` (the file comment). `runs` counts them.
const Host = struct {
    s: ObjectStore,
    dir: []const u8,
    runs: usize = 0,

    fn sandbox(h: *Host) executor.Sandbox {
        return .{ .ctx = h, .vtable = &.{ .run = run } };
    }

    fn run(ctx: *anyopaque, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        const h: *Host = @ptrCast(@alignCast(ctx));
        defer h.runs += 1;
        const at = try std.fmt.allocPrint(a, "{s}/run{d}", .{ h.dir, h.runs });
        const root = try std.fs.path.join(a, &.{ at, "project" });
        for ([_][]const u8{ root, try std.fs.path.join(a, &.{ at, "home" }), try std.fs.path.join(a, &.{ at, "tmp" }) }) |d| try std.fs.cwd().makePath(d);
        for (req.inputs) |in| try h.place(a, try std.fs.path.join(a, &.{ root, in.path }), in.mode, in.what);
        for (req.outputs) |o| if (std.fs.path.dirname(o.path)) |d| try std.fs.cwd().makePath(try std.fs.path.join(a, &.{ root, d }));
        var env = std.process.EnvMap.init(a);
        for (req.env) |e| try env.put(e.key, e.value);
        try env.put("HOME", try std.fs.path.join(a, &.{ at, "home" }));
        try env.put("TMPDIR", try std.fs.path.join(a, &.{ at, "tmp" }));
        const r = try std.process.Child.run(.{
            .allocator = a,
            .argv = req.argv,
            .cwd = try std.fs.path.join(a, &.{ root, req.cwd }),
            .env_map = &env,
            .max_output_bytes = 1 << 20,
        });
        const status: executor.Status = switch (r.term) {
            .Exited => |c| .{ .exited = c },
            .Signal => |sig| .{ .signaled = @intCast(sig) },
            else => return error.Stopped,
        };
        const outputs = try a.alloc(executor.Produced, req.outputs.len);
        for (req.outputs, outputs) |o, *p| p.* = try produced(a, try std.fs.path.join(a, &.{ root, o.path }));
        return .{ .status = status, .stdout = r.stdout, .stderr = r.stderr, .outputs = outputs };
    }

    /// Writes the input `what` at `path`, from the store.
    fn place(h: *Host, a: Allocator, path: []const u8, mode: executor.Mode, what: executor.Input.What) anyerror!void {
        if (std.fs.path.dirname(path)) |d| try std.fs.cwd().makePath(d);
        switch (what) {
            .file => |b| {
                const bytes = (try store.records.get_blob(a, h.s, b)) orelse return error.BlobMissing;
                std.fs.cwd().deleteFile(path) catch |e| if (e != error.FileNotFound) return e;
                try std.fs.cwd().writeFile(.{ .sub_path = path, .data = bytes, .flags = .{ .mode = mode } });
            },
            .directory => |d| {
                try std.fs.cwd().makePath(path);
                const key = tstr.keyOf(d);
                const folder = try tstr.parse(a, try h.s.get(a, &key));
                for (folder.children) |c| {
                    const below = try std.fs.path.join(a, &.{ path, c.name() });
                    switch (c) {
                        .file => |f| try h.place(a, below, f.mode, .{ .file = .{ .size = f.size, .sha256 = f.sha256 } }),
                        .dir => |x| try h.place(a, below, 0o755, .{ .directory = x.digest }),
                        .symlink => |l| try h.place(a, below, 0o777, .{ .symlink = l.target }),
                    }
                }
            },
            .symlink => |target| {
                std.fs.cwd().deleteFile(path) catch |e| if (e != error.FileNotFound) return e;
                try std.fs.cwd().symLink(target, path, .{});
            },
        }
    }
};

/// What is at `path` once a command ended, as the executor reads it back.
fn produced(a: Allocator, path: []const u8) anyerror!executor.Produced {
    const st = std.posix.fstatat(std.fs.cwd().fd, path, std.posix.AT.SYMLINK_NOFOLLOW) catch |e| switch (e) {
        error.FileNotFound => return .missing,
        else => return e,
    };
    const mode: executor.Mode = @intCast(st.mode & 0o7777);
    if (std.posix.S.ISLNK(st.mode)) {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        return .{ .symlink = try a.dupe(u8, try std.fs.cwd().readLink(path, &buf)) };
    }
    if (std.posix.S.ISDIR(st.mode)) {
        var d = try std.fs.cwd().openDir(path, .{ .iterate = true });
        defer d.close();
        var entries: std.ArrayList(executor.Entry) = .empty;
        var it = d.iterate();
        while (try it.next()) |e| try entries.append(a, .{ .name = try a.dupe(u8, e.name), .node = try produced(a, try std.fs.path.join(a, &.{ path, e.name })) });
        return .{ .directory = .{ .mode = mode, .entries = entries.items } };
    }
    return .{ .file = .{ .mode = mode, .bytes = try std.fs.cwd().readFileAlloc(a, path, 1 << 30) } };
}

// ---- The repository --------------------------------------------------------------------------------------------------------------------

/// One file of the data, at `url`, with its sha256 and size as a fixture rule pins it (a Starlark tuple of `fetched_dir`'s `files`).
fn pinOf(a: Allocator, served: *std.ArrayList(Served), path: []const u8, executable: bool) ![]const u8 {
    const full = try std.fs.path.join(a, &.{ try work(a), path });
    const bytes = try std.fs.cwd().readFileAlloc(a, full, 1 << 30);
    const url = try std.mem.concat(a, u8, &.{ "https://files.example/", path });
    try served.append(a, .{ .url = url, .path = full });
    return std.fmt.allocPrint(a, "(\"{s}\", \"{s}\", {d}, {s})", .{ url, &kit.hex(kit.sha(bytes)), bytes.len, if (executable) "True" else "False" });
}

/// The build file of buildrules//rules/npm: the real `npm_node` over the staged node and its libraries, and the staged npm_run.
fn npmBuild(a: Allocator, served: *std.ArrayList(Served)) ![]const u8 {
    var libs: std.ArrayList(u8) = .empty;
    var dir = try std.fs.cwd().openDir(try std.fs.path.join(a, &.{ try work(a), "node/libs/lib" }), .{ .iterate = true });
    defer dir.close();
    var it = dir.iterate();
    var names: std.ArrayList([]const u8) = .empty;
    while (try it.next()) |e| try names.append(a, try a.dupe(u8, e.name));
    std.mem.sort([]const u8, names.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.lt);
    for (names.items) |n| try libs.print(a, "\"lib/{s}\": {s}, ", .{ n, try pinOf(a, served, try std.mem.concat(a, u8, &.{ "node/libs/lib/", n }), false) });
    const run_path = "node/npm_run";
    const bytes = try data(a, run_path);
    const run_url = try std.mem.concat(a, u8, &.{ "https://files.example/", run_path });
    try served.append(a, .{ .url = run_url, .path = try std.fs.path.join(a, &.{ try work(a), run_path }) });
    return std.fmt.allocPrint(a,
        \\load(":node.bzl", "npm_node")
        \\load("@root//fixture:defs.bzl", "fetched_dir", "fetched_tool")
        \\fetched_dir(name = "dist", files = {{"bin/node": {s}}})
        \\fetched_dir(name = "libs", files = {{{s}}})
        \\npm_node(name = "node", dist = ":dist", libs = ":libs", visibility = ["PUBLIC"])
        \\fetched_tool(name = "npm_run", url = "{s}", sha256 = "{s}", size = {d}, visibility = ["PUBLIC"])
        \\
    , .{ try pinOf(a, served, "node/dist/bin/node", true), libs.items, run_url, &kit.hex(kit.sha(bytes)), bytes.len });
}

/// A built repository: the kit, its network and the host that runs its commands.
const Repo = struct {
    k: *kit.Kit,
    files: *Files,
    host: *Host,
    f: *fetch.Fetch,
};

/// The repository of the tests, its node, npm_run and `//web:modules` built, the commands run by a `Host` below `tmp`.
fn repo(a: Allocator, tmp: []const u8) !Repo {
    var served: std.ArrayList(Served) = .empty;
    const npm = try npmBuild(a, &served);
    const k = try kit.Kit.empty(a, &.{
        .{ "RULES.toml", rules_src },
        .{ "prelude/prelude.bzl", kit.prelude_bzl },
        .{ "cfg/RULES", kit.cfg_build },
        .{ "fixture/defs.bzl", fixture_bzl },
        .{ "fixture/RULES", "" },
        .{ "buildrules/rules/npm/defs.bzl", try data(a, "npm/defs.bzl") },
        .{ "buildrules/rules/npm/node.bzl", try data(a, "npm/node.bzl") },
        .{ "buildrules/rules/npm/RULES", npm },
        .{ "web/RULES", web_build },
        .{ "web/package-lock.json", lock },
        .{ "web/package.json", package_json },
        .{ "web/libs.js", libs_js },
        .{ "web/write.js", write_js },
    }, null);
    const files = try a.create(Files);
    files.* = .{ .a = a, .served = served.items };
    const f = try a.create(fetch.Fetch);
    f.* = .{ .http = files.http() };
    const host = try a.create(Host);
    host.* = .{ .s = k.m.store(), .dir = tmp };
    k.fetcher = f.fetcher();
    k.build_sandbox = host.sandbox();
    k.test_sandbox = host.sandbox();
    try k.buildOn("buildrules//rules/npm:dist", "//cfg:exec", "fetched_dir", &.{}, &.{});
    try k.buildOn("buildrules//rules/npm:libs", "//cfg:exec", "fetched_dir", &.{}, &.{});
    try k.buildOn("buildrules//rules/npm:node", "//cfg:exec", "npm_node", &.{ "buildrules//rules/npm:dist", "buildrules//rules/npm:libs" }, &.{});
    try k.buildOn("buildrules//rules/npm:npm_run", "//cfg:exec", "fetched_tool", &.{}, &.{});
    try k.build("//web:modules", "_npm_modules", &.{}, &.{});
    return .{ .k = k, .files = files, .host = host, .f = f };
}

/// A fresh directory of the test's own, absolute.
fn scratch(a: Allocator, tmp: *t.TmpDir) ![]const u8 {
    return tmp.dir.realpathAlloc(a, ".");
}

/// The stdout the runner kept for the one test of `rep`, and its record.
fn ranTest(a: Allocator, r: Repo, target: []const u8) !struct { record: tst.Record, stdout: []const u8 } {
    // Its dependencies: the tree, and the exec_deps whose outputs its command runs, the node directory and npm_run.
    try r.k.build(target, "_npm_test", &.{ "//web:modules", "buildrules//rules/npm:node", "buildrules//rules/npm:npm_run" }, &.{});
    const rep = try r.k.report(kit.trusted, &.{target});
    const d = try kit.doneOf(rep.results[0]);
    return .{ .record = d.record, .stdout = (try store.records.get_blob(a, r.k.m.store(), d.record.stdout)).? };
}

// ---- The tests -------------------------------------------------------------------------------------------------------------------------

// Each check below is one behaviour of the pinned node in a built repository. The test after them builds the repository once and runs
// them all: building it fetches, hashes and stores the real node, and once is enough to show each behaviour.

/// npm_node: buildrules//rules/npm:node is one directory holding the pinned bin/node, executable, and the lib/ it loads; every download
/// went through the fetch, which checked its pin, and nothing ran: the directory is a copy.
fn expectLayout(a: Allocator, r: Repo) !void {
    const node = r.k.node("buildrules//rules/npm:node");
    try t.expectEqual(1, node.outputs[0].len);
    const out = node.outputs[0][0];
    try t.expect(std.mem.endsWith(u8, out.path, "/node"));
    const key = tstr.keyOf(out.what.directory);
    const top = try tstr.parse(a, try r.k.m.store().get(a, &key));
    try t.expectEqual(2, top.children.len);
    const bin_key = tstr.keyOf(top.child("bin").?.dir.digest);
    const bin = try tstr.parse(a, try r.k.m.store().get(a, &bin_key));
    const exe = bin.child("node").?.file;
    try t.expectEqual(@as(executor.Mode, 0o755), exe.mode);
    try t.expectEqualDeep(kit.sha(try data(a, "node/dist/bin/node")), exe.sha256);
    const lib_key = tstr.keyOf(top.child("lib").?.dir.digest);
    const lib = try tstr.parse(a, try r.k.m.store().get(a, &lib_key));
    try t.expect(lib.child("libstdc++.so.6") != null);
    try t.expectEqual(0, r.host.runs);
    try t.expect(r.files.gets > 0);
}

/// npm_test: a script `node -e "console.log(process.version)"` prints the version rules/node/pins.bzl pins, and the test passes.
fn expectVersion(a: Allocator, r: Repo) !void {
    const got = try ranTest(a, r, "//web:version");
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ try pinnedVersion(a), "\n" }), got.stdout);
    try t.expectEqual(tst.Status.pass, got.record.status);
    try t.expectEqual(tst.End{ .exited = 0 }, got.record.end);
}

/// npm_test: node loads its C++ runtime from the toolchain's lib/, not from the machine: each library is below the directory the
/// engine laid buildrules//rules/npm:node out at, in its lib/.
fn expectLibraries(a: Allocator, r: Repo) !void {
    const got = try ranTest(a, r, "//web:libs");
    try t.expectEqual(tst.Status.pass, got.record.status);
    const node_dir = r.k.node("buildrules//rules/npm:node").outputs[0][0].path;
    const want_dir = try std.mem.concat(a, u8, &.{ "/project/", node_dir, "/lib/" });
    var lines = std.mem.splitScalar(u8, std.mem.trimRight(u8, got.stdout, "\n"), '\n');
    var stdcxx = false;
    while (lines.next()) |l| {
        try t.expect(std.mem.indexOf(u8, l, want_dir) != null);
        stdcxx = stdcxx or std.mem.endsWith(u8, l, "/libstdc++.so.6");
    }
    try t.expect(stdcxx);
}

/// npm_test: a script whose node exits 3 fails the test with that status.
fn expectExit(a: Allocator, r: Repo) !void {
    const got = try ranTest(a, r, "//web:exits");
    try t.expectEqual(tst.Status.fail, got.record.status);
    try t.expectEqual(tst.End{ .exited = 3 }, got.record.end);
}

/// npm_build: the file the script writes into out is in the target's output, the only one, its bytes the script's; one command ran.
fn expectBuild(a: Allocator, r: Repo) !void {
    const runs = r.host.runs;
    try r.k.build("//web:dist", "_npm_build", &.{"//web:modules"}, &.{});
    try t.expectEqual(runs + 1, r.host.runs);
    const out = r.k.node("//web:dist").outputs[0][0];
    try t.expect(std.mem.endsWith(u8, out.path, "/dist"));
    const key = tstr.keyOf(out.what.directory);
    const dist = try tstr.parse(a, try r.k.m.store().get(a, &key));
    try t.expectEqual(1, dist.children.len);
    const hello = dist.child("hello.txt").?.file;
    const bytes = (try store.records.get_blob(a, r.k.m.store(), .{ .size = hello.size, .sha256 = hello.sha256 })).?;
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ "Hello from ", try pinnedVersion(a), "\n" }), bytes);
}

test "the pinned node in a repository: npm_node builds one directory of bin/node and its lib/; npm_test prints the pinned version, loads the C++ runtime from that lib/ and fails with node's exit 3; npm_build's file is in its output" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const r = try repo(a, try scratch(a, &tmp));
    // The layout first: it holds that nothing has run yet.
    try expectLayout(a, r);
    try expectVersion(a, r);
    try expectLibraries(a, r);
    try expectExit(a, r);
    try expectBuild(a, r);
}

// ---- The pin of the archive ------------------------------------------------------------------------------------------------------------

/// A download pinned by its sha256 and size, as rules/core's `pinned_file` makes it: the one action `download_file`, named by the target.
const pinned_bzl =
    \\def _pinned(ctx):
    \\    out = ctx.actions.declare_output(ctx.label.name)
    \\    ctx.actions.download_file(out.as_output(), ctx.attrs.url, sha256 = ctx.attrs.sha256, size_bytes = ctx.attrs.size_bytes)
    \\    return [DefaultInfo(default_output = out)]
    \\
    \\pinned = rule(impl = _pinned, attrs = {"url": attrs.string(), "sha256": attrs.string(), "size_bytes": attrs.int()})
    \\
;

/// The build file of a package that downloads the node archive by the row of `pins.bzl`.
const archive_build =
    \\load(":pinned.bzl", "pinned")
    \\load(":pins.bzl", "NODE")
    \\
    \\pinned(name = "archive", url = NODE["url"], sha256 = NODE["sha256"], size_bytes = NODE["size"])
    \\
;

/// A kit over that download and `pins`, as the text of rules/node/pins.bzl; its fetch serves the staged archive at the URL
/// the real pins.bzl names.
fn archiveKit(a: Allocator, pins: []const u8) !struct { k: *kit.Kit, f: *fetch.Fetch, url: []const u8 } {
    const real = try data(a, "node/pins.bzl");
    const key = "\"url\": \"";
    const at = std.mem.indexOf(u8, real, key).? + key.len;
    const url = real[at..std.mem.indexOfScalarPos(u8, real, at, '"').?];
    const k = try kit.Kit.empty(a, &.{
        .{ "RULES.toml", rules_src },
        .{ "prelude/prelude.bzl", kit.prelude_bzl },
        .{ "cfg/RULES", kit.cfg_build },
        .{ "buildrules/rules/node/pinned.bzl", pinned_bzl },
        .{ "buildrules/rules/node/pins.bzl", pins },
        .{ "buildrules/rules/node/RULES", archive_build },
    }, null);
    const files = try a.create(Files);
    const served = try a.alloc(Served, 1);
    served[0] = .{ .url = url, .path = try std.fs.path.join(a, &.{ try work(a), "node/archive" }) };
    files.* = .{ .a = a, .served = served };
    const f = try a.create(fetch.Fetch);
    f.* = .{ .http = files.http() };
    k.fetcher = f.fetcher();
    return .{ .k = k, .f = f, .url = url };
}

/// The sha256 rules/node/pins.bzl pins the archive by.
fn pinnedSha(a: Allocator) ![]const u8 {
    const real = try data(a, "node/pins.bzl");
    const key = "\"sha256\": \"";
    const at = std.mem.indexOf(u8, real, key).? + key.len;
    return real[at .. at + 64];
}

test "the node archive's pin: the engine downloads rules/node/pins.bzl's archive by its row, and its bytes are the ones the sha256 and size pin" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try archiveKit(a, try data(a, "node/pins.bzl"));
    try x.k.build("buildrules//rules/node:archive", "pinned", &.{}, &.{});
    const out = x.k.node("buildrules//rules/node:archive").outputs[0][0];
    const blob = out.what.file.blob;
    try t.expectEqualStrings(try pinnedSha(a), &kit.hex(blob.sha256));
    try t.expectEqual((try data(a, "node/archive")).len, blob.size);
}

test "the node archive's pin: a pins.bzl whose sha256 is not the archive's fails the fetch, naming the URL and both digests, and stores nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const right = try pinnedSha(a);
    var wrong_buf: [64]u8 = undefined;
    @memcpy(&wrong_buf, right);
    wrong_buf[0] = if (right[0] == '0') '1' else '0';
    const wrong: []const u8 = &wrong_buf;
    const pins = try std.mem.replaceOwned(u8, a, try data(a, "node/pins.bzl"), right, wrong);
    const x = try archiveKit(a, pins);
    const blobs = x.k.m.count(store.ac_record.blob_prefix);
    // The job refuses the download's action with the fetch's error and the URL; the fetch says why, naming both digests.
    const o = try x.k.job("buildrules//rules/node:archive", "//cfg:linux");
    try t.expect(o == .refused);
    try t.expect(o.refused.kind == .action);
    try t.expect(std.mem.startsWith(u8, o.refused.message, "buildrules//rules/node:archive ("));
    try t.expect(std.mem.endsWith(u8, o.refused.message, try std.fmt.allocPrint(a, "): action `download_file archive`: PinMismatch `{s}`", .{x.url})));
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "the bytes at {s} have sha256 {s}; the pin says {s}. Nothing was stored", .{ x.url, right, wrong }), x.f.why);
    try t.expectEqual(blobs, x.k.m.count(store.ac_record.blob_prefix));
}
