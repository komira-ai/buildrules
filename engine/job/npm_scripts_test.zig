//! The executor's `npm_scripts` (npm.zig): the install scripts of one package of a node_modules tree, run in a sandbox in memory that
//! writes the package's directory as each command asks (`Box`). What each request asks of the sandbox (its words, its environment, the
//! directory it starts in and the one it may write), the order of the runs, the directory the action gives, and each refusal by its words.
//! The tree is the output of an `npm_tree` run in the same store (kit_test.zig); node is a directory holding `bin/node`.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const record = @import("actions").record;
const engine_store = @import("store");
const executor = @import("executor.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const node_path = "tools/node";
const tree_path = "out/tree";
const node_exe = node_path ++ "/bin/node";

/// What a run of `Box` does to the package's directory.
pub const Act = union(enum) {
    /// Adds a file of these name and bytes, and exits 0.
    write: [2][]const u8,
    /// Exits 1 with this on stderr, writing nothing.
    fail: []const u8,
    /// Leaves a file where the directory was, and exits 0.
    file,
    /// Leaves nothing there, and exits 0.
    nothing,
};

/// A sandbox in memory: each run starts from the directory `Request.writable.start` names, read from the store, and does what `plan`
/// says for its number (or `decide` for its request); every request is kept.
pub const Box = struct {
    a: Allocator,
    s: graph.ObjectStore,
    plan: []const Act = &.{},
    decide: ?*const fn (executor.Request) Act = null,
    seen: std.ArrayList(executor.Request) = .empty,

    pub fn sandbox(b: *Box) executor.Sandbox {
        return .{ .ctx = b, .vtable = &.{ .run = run } };
    }

    fn run(ctx: *anyopaque, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        const b: *Box = @ptrCast(@alignCast(ctx));
        try b.seen.append(b.a, req);
        const act = if (b.decide) |d| d(req) else b.plan[b.seen.items.len - 1];
        const out = try a.alloc(executor.Produced, 1);
        switch (act) {
            .fail => |why| {
                out[0] = .missing;
                return .{ .status = .{ .exited = 1 }, .stdout = "started\n", .stderr = why, .outputs = out };
            },
            .file => out[0] = .{ .file = .{ .mode = 0o644, .bytes = "flat" } },
            .nothing => out[0] = .missing,
            .write => |w| {
                var dir = (try producedOf(a, b.s, req.writable.?.start)).directory;
                dir.entries = try std.mem.concat(a, executor.Entry, &.{ dir.entries, &.{.{ .name = w[0], .node = .{ .file = .{ .mode = 0o644, .bytes = w[1] } } }} });
                out[0] = .{ .directory = dir };
            },
        }
        return .{ .status = .{ .exited = 0 }, .stdout = "ran\n", .duration_us = 5, .outputs = out };
    }
};

/// The stored directory `digest`, as a sandbox gives what it found.
fn producedOf(a: Allocator, s: graph.ObjectStore, digest: kit.Digest) !executor.Produced {
    const rec = try engine_store.tstr.parse(a, try s.get(a, &engine_store.tstr.keyOf(digest)));
    const entries = try a.alloc(executor.Entry, rec.children.len);
    for (rec.children, entries) |c, *e| e.* = .{ .name = c.name(), .node = switch (c) {
        .file => |f| .{ .file = .{ .mode = f.mode, .bytes = (try engine_store.records.get_blob(a, s, .{ .size = f.size, .sha256 = f.sha256 })).? } },
        .dir => |d| try producedOf(a, s, d.digest),
        .symlink => |l| .{ .symlink = l.target },
    } };
    return .{ .directory = .{ .mode = rec.mode, .entries = entries } };
}

/// The package.json of `a@1.0.0` with `scripts`, the text of a JSON object.
fn manifest(comptime scripts: []const u8) kit.TarEntry {
    return .{ .path = "package/package.json", .data = "{\"name\":\"a\",\"version\":\"1.0.0\",\"scripts\":" ++ scripts ++ "}" };
}

/// node: a directory of `bin/node`, stored in `s`, as the input at `tools/node`.
fn nodeInput(a: Allocator, s: graph.ObjectStore) !executor.Input {
    _ = try engine_store.records.put_blob(s, "ELF");
    const bin = try kit.putFolder(s, try kit.folder(a, 0o755, &.{.{ .file = .{ .name = "node", .mode = 0o755, .bytes = "ELF" } }}));
    const root = try kit.putFolder(s, try kit.folder(a, 0o755, &.{.{ .dir = .{ .name = "bin", .digest = bin } }}));
    return .{ .path = node_path, .mode = 0o755, .what = .{ .directory = root } };
}

/// A tree of `a@1.0.0` at `node_modules/a` (its tarball's other files `extra`) and of the packages `more`, each `<name>@1.0.0` at its
/// path with its bins; laid out in `s` and given as the input at `out/tree`.
const More = struct { path: []const u8, name: []const u8, bin: []const record.Pair = &.{}, extra: []const kit.TarEntry = &.{} };

fn treeInput(a: Allocator, s: graph.ObjectStore, extra: []const kit.TarEntry, more: []const More) !executor.Input {
    var inputs: std.ArrayList(executor.Input) = .empty;
    var packages: std.ArrayList(record.NpmPackage) = .empty;
    try inputs.append(a, try kit.unpacked(a, s, "a", "1.0.0", extra));
    try packages.append(a, .{ .path = "node_modules/a", .input = 0 });
    for (more) |m| {
        try inputs.append(a, try kit.unpacked(a, s, m.name, "1.0.0", m.extra));
        try packages.append(a, .{ .path = m.path, .input = @intCast(inputs.items.len - 1), .bin = m.bin });
    }
    var failure: executor.Failure = .{};
    const got = try kit.exec(a, s, try kit.treeAction(a, packages.items, inputs.items), &failure);
    var input = kit.inputOf(got.ran.outputs[0]);
    input.path = tree_path;
    return input;
}

/// The `npm_scripts` of `a@1.0.0` at `node_modules/a` over `tree` and `node`, its output the directory `out/s`.
fn scriptsAction(a: Allocator, tree: executor.Input, node: executor.Input) !executor.Action {
    return .{
        .record = try kit.kindRecord(a, .{ .npm_scripts = .{ .path = "node_modules/a", .name = "a", .version = "1.0.0" } }, 2, &.{kit.out("out/s", .directory)}),
        .inputs = try a.dupe(executor.Input, &.{ tree, node }),
    };
}

fn exec(a: Allocator, s: graph.ObjectStore, box: *Box, act: executor.Action, failure: *executor.Failure) !executor.Outcome {
    return executor.execute(a, act, s, .shared, box.sandbox(), .{}, failure);
}

/// The action must be refused with `message` before any command runs.
fn expectRefused(a: Allocator, m: *kit.MemStore, act: executor.Action, message: []const u8) !void {
    var box: Box = .{ .a = a, .s = m.store() };
    var failure: executor.Failure = .{};
    try t.expectError(error.NpmRefused, exec(a, m.store(), &box, act, &failure));
    try t.expectEqualStrings(message, failure.message);
    try t.expectEqualStrings("npm_scripts", failure.action);
    try t.expectEqual(@as(usize, 0), box.seen.items.len);
}

/// The `name=value` lines of an environment, in its order.
fn envText(a: Allocator, env: []const record.Pair) ![]const u8 {
    var o: std.ArrayList(u8) = .empty;
    for (env) |e| try o.print(a, "{s}={s}\n", .{ e.key, e.value });
    return o.items;
}

test "npm_scripts: a postinstall that writes a file leaves it in the package's directory beside the package's own files, and node runs the script in that directory, which alone it may write, with PATH and TZ only (defect: the file lost, or the script run elsewhere or with the host's environment)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const tree = try treeInput(a, m.store(), &.{ manifest("{\"postinstall\": \"node post.js --done\", \"test\": \"jest\"}"), .{ .path = "package/post.js", .data = "w()" } }, &.{});
    const node = try nodeInput(a, m.store());
    var box: Box = .{ .a = a, .s = m.store(), .plan = &.{.{ .write = .{ "built.txt", "made by postinstall" } }} };
    var failure: executor.Failure = .{};
    const got = try exec(a, m.store(), &box, try scriptsAction(a, tree, node), &failure);
    try t.expect(got == .ran);
    try t.expectEqualStrings(
        \\built.txt 644 made by postinstall
        \\package.json 644 {"name":"a","version":"1.0.0","scripts":{"postinstall": "node post.js --done", "test": "jest"}}
        \\post.js 644 w()
        \\
    , try kit.dump(a, m.store(), kit.directoryOf(got)));
    try t.expectEqual(@as(usize, 1), box.seen.items.len);
    const req = box.seen.items[0];
    try t.expectEqualDeep(@as([]const []const u8, &.{ node_exe, "post.js", "--done" }), req.argv);
    try t.expectEqualStrings("out/tree/node_modules/a", req.cwd);
    try t.expectEqualStrings("out/tree/node_modules/a", req.writable.?.at);
    try t.expectEqualSlices(u8, &try kit.digestAt(a, m.store(), tree.what.directory, "node_modules/a"), &req.writable.?.start);
    try t.expectEqualStrings("PATH=../../../../tools/node/bin:node_modules/.bin:../.bin\nLD_LIBRARY_PATH=../../../../tools/node/lib\nTZ=UTC\n", try envText(a, req.env));
    // Its inputs are the tree and node; what it gives back is the package's directory; it has no timeout.
    try t.expectEqual(@as(usize, 2), req.inputs.len);
    try t.expectEqualStrings(tree_path, req.inputs[0].path);
    try t.expectEqualStrings(node_path, req.inputs[1].path);
    try t.expectEqual(@as(usize, 1), req.outputs.len);
    try t.expectEqualStrings("out/tree/node_modules/a", req.outputs[0].path);
    try t.expectEqual(record.OutputType.directory, req.outputs[0].type);
    try t.expectEqual(@as(?u32, null), req.timeout_seconds);
    // The same action again is a hit: nothing runs.
    const again = try exec(a, m.store(), &box, try scriptsAction(a, tree, node), &failure);
    try t.expect(again == .hit);
    try t.expectEqual(@as(usize, 1), box.seen.items.len);
}

test "npm_scripts: preinstall, install and postinstall run in that order, each command of a && script after the one before, each starting from the directory the last one left; prepare and other scripts do not run (defect: a script out of order, or a run that starts from the tarball's files)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const tree = try treeInput(a, m.store(), &.{manifest(
        \\{"postinstall": "node d.js", "prepare": "node p.js", "install": "node c.js", "preinstall": "node a.js && node b.js", "build": "node x.js"}
    )}, &.{});
    const node = try nodeInput(a, m.store());
    var box: Box = .{ .a = a, .s = m.store(), .plan = &.{
        .{ .write = .{ "1", "a" } },
        .{ .write = .{ "2", "b" } },
        .{ .write = .{ "3", "c" } },
        .{ .write = .{ "4", "d" } },
    } };
    var failure: executor.Failure = .{};
    const got = try exec(a, m.store(), &box, try scriptsAction(a, tree, node), &failure);
    try t.expectEqual(@as(usize, 4), box.seen.items.len);
    for (box.seen.items, [_][]const u8{ "a.js", "b.js", "c.js", "d.js" }) |req, file| try t.expectEqualStrings(file, req.argv[1]);
    // The first starts from the package as the tree holds it; each later one from what the one before left, which holds its file.
    try t.expectEqualSlices(u8, &try kit.digestAt(a, m.store(), tree.what.directory, "node_modules/a"), &box.seen.items[0].writable.?.start);
    for (box.seen.items[1..], 1..) |req, i| {
        const listed = try kit.dump(a, m.store(), req.writable.?.start);
        try t.expect(std.mem.indexOf(u8, listed, try std.fmt.allocPrint(a, "{d} 644 ", .{i})) != null);
        try t.expect(std.mem.indexOf(u8, listed, try std.fmt.allocPrint(a, "{d} 644 ", .{i + 1})) == null);
    }
    const listed = try kit.dump(a, m.store(), kit.directoryOf(got));
    try t.expect(std.mem.startsWith(u8, listed, "1 644 a\n2 644 b\n3 644 c\n4 644 d\n"));
    // Each run's log is kept, one after another.
    try t.expectEqualStrings("ran\nran\nran\nran\n", (try engine_store.records.get_blob(a, m.store(), (try engine_store.records.get_ac(a, m.store(), .shared, got.ran.key)).?.record.stdout)).?);
}

test "npm_scripts: a program that is not node is the first bin of its name in the .bin directories the package sees, nearest first, run by node through its link; a command's assignments join the environment, one of PATH's name replacing it (defect: a bin of the wrong package, or one run without node)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const cli: []const kit.TarEntry = &.{.{ .path = "package/cli.js", .data = "#!/usr/bin/env node" }};
    const tree = try treeInput(a, m.store(), &.{manifest("{\"install\": \"tool --go && FOO=1 other x && PATH=/p TZ= tool\"}")}, &.{
        .{ .path = "node_modules/a/node_modules/near", .name = "near", .bin = &.{.{ .key = "tool", .value = "cli.js" }}, .extra = cli },
        .{ .path = "node_modules/far", .name = "far", .bin = &.{ .{ .key = "tool", .value = "cli.js" }, .{ .key = "other", .value = "cli.js" } }, .extra = cli },
    });
    const node = try nodeInput(a, m.store());
    var box: Box = .{ .a = a, .s = m.store(), .plan = &.{ .{ .write = .{ "x", "" } }, .{ .write = .{ "y", "" } }, .{ .write = .{ "z", "" } } } };
    var failure: executor.Failure = .{};
    _ = try exec(a, m.store(), &box, try scriptsAction(a, tree, node), &failure);
    const runs = box.seen.items;
    try t.expectEqualDeep(@as([]const []const u8, &.{ node_exe, "node_modules/.bin/tool", "--go" }), runs[0].argv);
    try t.expectEqualDeep(@as([]const []const u8, &.{ node_exe, "../.bin/other", "x" }), runs[1].argv);
    try t.expectEqualStrings("PATH=../../../../tools/node/bin:node_modules/.bin:../.bin\nLD_LIBRARY_PATH=../../../../tools/node/lib\nTZ=UTC\nFOO=1\n", try envText(a, runs[1].env));
    try t.expectEqualStrings("PATH=/p\nLD_LIBRARY_PATH=../../../../tools/node/lib\nTZ=\n", try envText(a, runs[2].env));
}

test "npm_scripts: a command that fails (a script that opens a socket, which the sandbox has no network for) fails the action with its stdout and stderr, runs no later command, and writes no record (defect: a failed script's tree kept, or the next script run on it)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const tree = try treeInput(a, m.store(), &.{manifest("{\"preinstall\": \"node fetch.js\", \"install\": \"node net.js\", \"postinstall\": \"node after.js\"}")}, &.{});
    const node = try nodeInput(a, m.store());
    const refused = "Error: connect ENETUNREACH 192.0.2.1:443\n";
    var box: Box = .{ .a = a, .s = m.store(), .plan = &.{ .{ .write = .{ "fetched", "" } }, .{ .fail = refused } } };
    var failure: executor.Failure = .{};
    const got = try exec(a, m.store(), &box, try scriptsAction(a, tree, node), &failure);
    try t.expect(got == .failed);
    try t.expectEqual(executor.Status{ .exited = 1 }, got.failed.status);
    try t.expectEqualStrings("ran\nstarted\n", (try engine_store.records.get_blob(a, m.store(), got.failed.stdout)).?);
    try t.expectEqualStrings(refused, (try engine_store.records.get_blob(a, m.store(), got.failed.stderr)).?);
    try t.expectEqual(@as(usize, 2), box.seen.items.len);
    try t.expect(try engine_store.records.get_ac(a, m.store(), .shared, got.failed.key) == null);
}

test "npm_scripts: a package with a binding.gyp, or a script that calls node-gyp, is refused by name before anything runs (defect: native code built with no pinned C toolchain)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const node = try nodeInput(a, m.store());
    const message = "a builds native code with node-gyp; that needs a pinned C toolchain and node headers, which these rules do not have";
    // A binding.gyp and no install script: npm runs `node-gyp rebuild`.
    try expectRefused(a, &m, try scriptsAction(a, try treeInput(a, m.store(), &.{.{ .path = "package/binding.gyp", .data = "{}" }}, &.{}), node), message);
    // A binding.gyp beside a script of its own, and a script that calls node-gyp.
    try expectRefused(a, &m, try scriptsAction(a, try treeInput(a, m.store(), &.{ manifest("{\"install\": \"node i.js\"}"), .{ .path = "package/binding.gyp", .data = "{}" } }, &.{}), node), message);
    try expectRefused(a, &m, try scriptsAction(a, try treeInput(a, m.store(), &.{manifest("{\"install\": \"node i.js\", \"postinstall\": \"node-gyp rebuild\"}")}, &.{}), node), message);
}

test "npm_scripts: a script that cannot be run without a shell, or that runs a program that is neither node nor a bin the package sees, is refused by its words before anything runs (defect: a shell's meaning guessed, or a host program run)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const node = try nodeInput(a, m.store());
    const cases = [_][2][]const u8{
        .{ "{\"preinstall\": \"node ok.js\", \"install\": \"node a.js | tee log\"}", "a@1.0.0: the script \"node a.js | tee log\" cannot be run without a shell: a pipe or `||` at byte 10" },
        .{ "{\"postinstall\": \"npx tsc\"}", "a@1.0.0: the script \"npx tsc\" cannot be run without a shell: `npm` or `npx`, which no action runs (name the script in a target of its own) at byte 0" },
        .{ "{\"install\": \"node a.js && make\"}", "a@1.0.0: the script \"node a.js && make\" runs `make`, which is neither node nor a bin in a node_modules/.bin the package sees" },
        .{ "{\"install\": \"./build.sh\"}", "a@1.0.0: the script \"./build.sh\" runs `./build.sh`, which is neither node nor a bin in a node_modules/.bin the package sees" },
        .{ "{\"install\": \"[\"}", "a@1.0.0: the script \"[\" cannot be run without a shell: a glob or brace pattern (quote it to pass it to the program) at byte 0" },
        .{ "[1]", "a@1.0.0: its package.json is not a JSON object" },
        .{ "{\"install\": 1}", "a@1.0.0: its package.json has a script \"install\" that is not a string" },
    };
    for (cases) |c| {
        errdefer std.debug.print("scripts: {s}\n", .{c[0]});
        const pj: kit.TarEntry = if (c[0][0] == '[') .{ .path = "package/package.json", .data = c[0] } else .{ .path = "package/package.json", .data = try std.fmt.allocPrint(a, "{{\"name\":\"a\",\"version\":\"1.0.0\",\"scripts\":{s}}}", .{c[0]}) };
        // The tree's own unpack checks the name and version, so a package.json that is not an object is put in the tree by hand.
        const tree = if (c[0][0] == '[') try handTree(a, m.store(), c[0]) else try treeInput(a, m.store(), &.{pj}, &.{});
        try expectRefused(a, &m, try scriptsAction(a, tree, node), c[1]);
    }
    // A bin of the name that is a directory in .bin is not a bin.
    const dir_bin = try treeInput(a, m.store(), &.{ manifest("{\"install\": \"tool\"}"), .{ .path = "package/node_modules/.bin/tool/x", .data = "" } }, &.{});
    try expectRefused(a, &m, try scriptsAction(a, dir_bin, node), "a@1.0.0: the script \"tool\" runs `tool`, which is neither node nor a bin in a node_modules/.bin the package sees");
}

/// A tree whose `node_modules/a` holds only a package.json of `bytes`, written by hand.
fn handTree(a: Allocator, s: graph.ObjectStore, bytes: []const u8) !executor.Input {
    _ = try engine_store.records.put_blob(s, bytes);
    const pkg = try kit.putFolder(s, try kit.folder(a, 0o755, &.{.{ .file = .{ .name = "package.json", .mode = 0o644, .bytes = bytes } }}));
    const nm = try kit.putFolder(s, try kit.folder(a, 0o755, &.{.{ .dir = .{ .name = "a", .digest = pkg } }}));
    const root = try kit.putFolder(s, try kit.folder(a, 0o755, &.{.{ .dir = .{ .name = "node_modules", .digest = nm } }}));
    return .{ .path = tree_path, .mode = 0o755, .what = .{ .directory = root } };
}

test "npm_scripts: a package.json with no install script to run (npm marks hasInstallScript for a binding.gyp too) gives the package's directory unchanged, and nothing runs (defect: a sandbox started for nothing)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const tree = try treeInput(a, m.store(), &.{manifest("{\"install\": \"\", \"test\": \"node t.js\"}")}, &.{});
    var box: Box = .{ .a = a, .s = m.store() };
    var failure: executor.Failure = .{};
    const got = try exec(a, m.store(), &box, try scriptsAction(a, tree, try nodeInput(a, m.store())), &failure);
    try t.expectEqualSlices(u8, &try kit.digestAt(a, m.store(), tree.what.directory, "node_modules/a"), &kit.directoryOf(got));
    try t.expectEqual(@as(usize, 0), box.seen.items.len);
}

test "npm_scripts: a tree or node that is not a directory, a path the tree has no package at, a package with no package.json, and not two inputs or not one output, are refused before anything runs (defect: scripts run over the wrong inputs)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const tree = try treeInput(a, m.store(), &.{manifest("{\"install\": \"node i.js\"}")}, &.{});
    const node = try nodeInput(a, m.store());
    const file = try kit.fileInput(m.store(), "out/f", 0o644, "f");
    try expectRefused(a, &m, try scriptsAction(a, file, node), "a@1.0.0: the tree is not a directory");
    try expectRefused(a, &m, try scriptsAction(a, tree, file), "a@1.0.0: node is not a directory");
    var elsewhere = try scriptsAction(a, tree, node);
    elsewhere.record.payload.npm_scripts.path = "node_modules/a/node_modules/b";
    try expectRefused(a, &m, elsewhere, "a@1.0.0: the tree has no package at `node_modules/a/node_modules/b`");
    // A name on the way that is a file.
    elsewhere.record.payload.npm_scripts.path = "node_modules/a/package.json/x";
    try expectRefused(a, &m, elsewhere, "a@1.0.0: the tree has no package at `node_modules/a/package.json/x`");
    // A package whose package.json is not there, or is a directory.
    const bare = try kit.putFolder(m.store(), try kit.folder(a, 0o755, &.{}));
    const pj_dir = try kit.putFolder(m.store(), try kit.folder(a, 0o755, &.{.{ .dir = .{ .name = "package.json", .digest = bare } }}));
    for ([_]kit.Digest{ bare, pj_dir }) |pkg| {
        const nm = try kit.putFolder(m.store(), try kit.folder(a, 0o755, &.{.{ .dir = .{ .name = "a", .digest = pkg } }}));
        const root = try kit.putFolder(m.store(), try kit.folder(a, 0o755, &.{.{ .dir = .{ .name = "node_modules", .digest = nm } }}));
        try expectRefused(a, &m, try scriptsAction(a, .{ .path = tree_path, .mode = 0o755, .what = .{ .directory = root } }, node), "a@1.0.0: `node_modules/a` has no package.json");
    }
    var box: Box = .{ .a = a, .s = m.store() };
    var failure: executor.Failure = .{};
    var one = try scriptsAction(a, tree, node);
    one.record.inputs = one.record.inputs[0..1];
    one.inputs = one.inputs[0..1];
    // A record of one input, resolved: an npm_scripts runs over two.
    try t.expectError(error.InputsMismatch, exec(a, m.store(), &box, one, &failure));
    // A resolution of one input for a record of two.
    var short = try scriptsAction(a, tree, node);
    short.inputs = short.inputs[0..1];
    try t.expectError(error.InputsMismatch, exec(a, m.store(), &box, short, &failure));
    // A record of two outputs: an npm_scripts gives one, the package's directory.
    var two = try scriptsAction(a, tree, node);
    two.record.outputs = &.{ kit.out("out/s", .directory), kit.out("out/t", .directory) };
    try t.expectError(error.OutputsMismatch, exec(a, m.store(), &box, two, &failure));
    try t.expectEqual(@as(usize, 0), box.seen.items.len);
}

test "npm_scripts: with node in a directory above the tree, PATH and LD_LIBRARY_PATH climb to it from the package's directory, and node is run by its path (defect: a directory above the package named below it)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var tree = try treeInput(a, m.store(), &.{manifest("{\"install\": \"node i.js\"}")}, &.{});
    tree.path = "n/bin/tree";
    var node = try nodeInput(a, m.store());
    node.path = "n";
    var box: Box = .{ .a = a, .s = m.store(), .plan = &.{.{ .write = .{ "built.txt", "" } }} };
    var failure: executor.Failure = .{};
    try t.expect(try exec(a, m.store(), &box, try scriptsAction(a, tree, node), &failure) == .ran);
    const req = box.seen.items[0];
    try t.expectEqualDeep(@as([]const []const u8, &.{ "n/bin/node", "i.js" }), req.argv);
    try t.expectEqualStrings("n/bin/tree/node_modules/a", req.cwd);
    try t.expectEqualStrings("PATH=../../..:node_modules/.bin:../.bin\nLD_LIBRARY_PATH=../../../../lib\nTZ=UTC\n", try envText(a, req.env));
}

test "npm_scripts: a run that leaves a file, or nothing, where the package's directory was is refused at the package's path (defect: a file stored as a package)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const tree = try treeInput(a, m.store(), &.{manifest("{\"install\": \"node i.js\"}")}, &.{});
    const node = try nodeInput(a, m.store());
    var failure: executor.Failure = .{};
    var box: Box = .{ .a = a, .s = m.store(), .plan = &.{.file} };
    try t.expectError(error.OutputWrongKind, exec(a, m.store(), &box, try scriptsAction(a, tree, node), &failure));
    try t.expectEqualStrings("out/tree/node_modules/a", failure.path);
    box = .{ .a = a, .s = m.store(), .plan = &.{.nothing} };
    try t.expectError(error.OutputMissing, exec(a, m.store(), &box, try scriptsAction(a, tree, node), &failure));
    try t.expectEqualStrings("out/tree/node_modules/a", failure.path);
}

test "npm_scripts: a tree whose folder records or package.json the store lost is InputMissing at the path being read (defect: scripts read from a lost package)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { lose: Lost, at: []const u8 }{
        .{ .lose = .package, .at = "out/tree/node_modules/a" },
        .{ .lose = .package_json, .at = "out/tree/node_modules/a/package.json" },
        .{ .lose = .bin, .at = "out/tree/node_modules/.bin" },
    };
    for (cases) |c| {
        errdefer std.debug.print("lost: {s}\n", .{@tagName(c.lose)});
        var read = false;
        var n: usize = 0;
        while (true) : (n += 1) {
            var m: kit.MemStore = .{ .a = a };
            const made = try lostTree(a, m.store());
            // The sandbox reads the package from a store of its own, which loses nothing.
            var copy: kit.MemStore = .{ .a = a };
            _ = try lostTree(a, copy.store());
            m.calls = 0;
            m.lose_from = n;
            m.lose_prefix = switch (c.lose) {
                .package => try a.dupe(u8, &engine_store.tstr.keyOf(made.package)),
                .package_json => try a.dupe(u8, &engine_store.ac_record.blobKey(made.json.sha256)),
                .bin => try a.dupe(u8, &engine_store.tstr.keyOf(made.bin)),
            };
            var box: Box = .{ .a = a, .s = copy.store(), .plan = &.{.{ .write = .{ "x", "" } }} };
            var failure: executor.Failure = .{};
            _ = exec(a, m.store(), &box, made.act, &failure) catch |e| {
                try t.expectEqual(error.InputMissing, e);
                if (std.mem.eql(u8, failure.path, c.at)) read = true;
                continue;
            };
            break;
        }
        try t.expect(read);
    }
}

const Lost = enum { package, package_json, bin };

/// A tree written by hand: `node_modules/a` with a package.json whose install runs `tool`, and `node_modules/.bin/tool`; its scripts
/// action, and the objects a test loses.
fn lostTree(a: Allocator, s: graph.ObjectStore) !struct { act: executor.Action, package: kit.Digest, json: kit.Blob, bin: kit.Digest } {
    const pj = "{\"name\":\"a\",\"version\":\"1.0.0\",\"scripts\":{\"install\":\"tool\"}}";
    const json = try engine_store.records.put_blob(s, pj);
    const bin = try kit.putFolder(s, try kit.folder(a, 0o755, &.{.{ .symlink = .{ .name = "tool", .target = "../tool/cli.js" } }}));
    const pkg = try kit.putFolder(s, try kit.folder(a, 0o755, &.{.{ .file = .{ .name = "package.json", .mode = 0o644, .bytes = pj } }}));
    const nm = try kit.putFolder(s, try kit.folder(a, 0o755, &.{ .{ .dir = .{ .name = ".bin", .digest = bin } }, .{ .dir = .{ .name = "a", .digest = pkg } } }));
    const root = try kit.putFolder(s, try kit.folder(a, 0o755, &.{.{ .dir = .{ .name = "node_modules", .digest = nm } }}));
    const act = try scriptsAction(a, .{ .path = tree_path, .mode = 0o755, .what = .{ .directory = root } }, try nodeInput(a, s));
    return .{ .act = act, .package = pkg, .json = json, .bin = bin };
}

// ---- Allocations and store calls ------------------------------------------------------------------------------------------------

/// A sweep of the scripts of a tree whose package's scripts are `scripts`, run by `plan`: `run` must give `want`, or the error `err`.
const Sweep = struct {
    scripts: []const u8,
    plan: []const Act = &.{},
    want: ?std.meta.Tag(executor.Outcome) = .ran,
    err: ?anyerror = null,
    prime: bool = false,
    /// Where node is, below the root.
    node_at: []const u8 = node_path,

    fn actOf(c: Sweep, a: Allocator, s: graph.ObjectStore) !executor.Action {
        const pj = try std.fmt.allocPrint(a, "{{\"name\":\"a\",\"version\":\"1.0.0\",\"scripts\":{s}}}", .{c.scripts});
        const cli: []const kit.TarEntry = &.{.{ .path = "package/cli.js", .data = "x" }};
        var node = try nodeInput(a, s);
        node.path = c.node_at;
        return scriptsAction(a, try treeInput(a, s, &.{.{ .path = "package/package.json", .data = pj }}, &.{
            .{ .path = "node_modules/tool", .name = "tool", .bin = &.{.{ .key = "tool", .value = "cli.js" }}, .extra = cli },
        }), node);
    }

    pub fn setup(c: Sweep, a: Allocator, s: graph.ObjectStore) !void {
        const act = try c.actOf(a, s);
        if (!c.prime) return;
        var box: Box = .{ .a = a, .s = s, .plan = c.plan };
        var failure: executor.Failure = .{};
        _ = try exec(a, s, &box, act, &failure);
    }

    pub fn run(c: Sweep, a: Allocator, s: graph.ObjectStore) !void {
        // The action is made again, with allocations that do not fail, over a store of its own (the digests are the same in every
        // store); `setup` stocked `s` with its objects.
        var made = std.heap.ArenaAllocator.init(t.allocator);
        defer made.deinit();
        var scratch: kit.MemStore = .{ .a = made.allocator() };
        const act = try c.actOf(made.allocator(), scratch.store());
        var box: Box = .{ .a = a, .s = s, .plan = c.plan };
        var failure: executor.Failure = .{};
        const got = exec(a, s, &box, act, &failure) catch |e| {
            if (c.err) |want| if (e == want) return;
            return e;
        };
        try t.expect(c.err == null);
        try t.expectEqual(c.want.?, std.meta.activeTag(got));
    }
};

const sweeps = [_]Sweep{
    .{ .scripts = "{\"preinstall\": \"node a.js && A=1 tool x\", \"postinstall\": \"tool\"}", .plan = &.{ .{ .write = .{ "1", "a" } }, .{ .write = .{ "2", "b" } }, .{ .write = .{ "3", "c" } } } },
    .{ .scripts = "{\"install\": \"node a.js\"}", .plan = &.{.{ .write = .{ "1", "a" } }}, .prime = true, .want = .hit },
    .{ .scripts = "{\"install\": \"node a.js\", \"postinstall\": \"node b.js\"}", .plan = &.{ .{ .write = .{ "1", "a" } }, .{ .fail = "no\n" } }, .want = .failed },
    .{ .scripts = "{\"install\": \"\"}" },
    // A command with more assignments than the environment has room for, and a node whose PATH outgrows its first allocation.
    .{ .scripts = "{\"install\": \"A=1 B=2 C=3 D=4 E=5 F=6 G=7 H=8 node a.js\"}", .plan = &.{.{ .write = .{ "1", "a" } }} },
    .{ .scripts = "{\"install\": \"node a.js\"}", .plan = &.{.{ .write = .{ "1", "a" } }}, .node_at = "tools/node-with-a-longer-path-name" },
    .{ .scripts = "{\"install\": \"node-gyp rebuild\"}", .err = error.NpmRefused },
    .{ .scripts = "{\"install\": \"a|b\"}", .err = error.NpmRefused },
    .{ .scripts = "{\"install\": \"make\"}", .err = error.NpmRefused },
    .{ .scripts = "[]", .err = error.NpmRefused },
};

test "npm_scripts: every allocation failing in turn gives OutOfMemory, in each sweep, and the last run gives what the sweep wants" {
    for (sweeps) |c| try kit.everyAllocationFails(c);
}

test "npm_scripts: every store call failing in turn gives the store's error unchanged, in each sweep, and the last run gives what it wants" {
    for (sweeps) |c| try kit.everyStoreCallFails(c);
}
