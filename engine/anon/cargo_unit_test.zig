//! The rules of rules/rust/cargo_unit.bzl, `cargo_unit` and `crate_src`, asked for as anon targets, as the derived form of `cargo_package`
//! asks for them from a dynamic step (docs/design/cargo-units.md, section 3.6). rules/rust/cargo_unit.bzl and the files it loads are the
//! tests' data (engine/anon/BUCK), in a cell `buildrules`. Each kind of attribute they take is given as an anon target's: a plain value,
//! an artifact, the requester's own dependency, and another anon target's request; a value of another kind is refused naming the
//! attribute; and each unit's compile and run actions, `-C metadata=<the unit id's 10 hex>` among their flags, are those of the target the
//! committed glue declares with the same attributes (the `cargo_unit` macro's), but for where outputs are.

const std = @import("std");
const Allocator = std.mem.Allocator;
const actions = @import("actions");
const analysis = @import("analysis");
const kit = @import("kit_test.zig");
const record = actions.record;
const t = std.testing;

/// kit_test.zig's RULES.toml, with the cells cargo_unit.bzl names and the config key it reads.
const rules_toml_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\buildrules = "buildrules"
    \\toolchains = "toolchains"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
    \\[config]
    \\unit_nonce = { type = "string", default = "", doc = "rules/rust/cargo_unit.bzl's nonce." }
    \\
;

/// The tests' data: rules/rust/cargo_unit.bzl and what it loads, at their paths below the data directory and in the repository.
const staged = [_][]const u8{
    "buildrules/rules/graph/graph.bzl",
    "buildrules/rules/isa.bzl",
    "buildrules/rules/rust/cargo_unit.bzl",
    "buildrules/rules/rust/pins.bzl",
    "buildrules/rules/rust/providers.bzl",
    "buildrules/rules/rust/select.bzl",
    "buildrules/rules/rust/test_run.bzl",
};

/// The units of a workspace whose member `hello` has a build script and depends on the registry crate `itoa` (with an override's
/// native archive) and, through its build script's `links`, on the git package `zsys`, whose build script is patched; `hello`'s library
/// has a lint twin. `UNITS` holds each unit's attributes but its tools, a source by its path, the requester's dependency by its target's
/// name and a unit or a `crate_src` by its name; `form` gives them as targets (`glue`) or as anon targets (`requests`).
const defs_bzl =
    \\load("@buildrules//rules/rust:cargo_unit.bzl", "cargo_unit", "cargo_unit_rule", "crate_src")
    \\load("@buildrules//rules/rust:providers.bzl", "RustToolchainInfo")
    \\
    \\def _tc_impl(ctx):
    \\    def w(n):
    \\        return ctx.actions.write(n, n)
    \\    return [DefaultInfo(), RustToolchainInfo(
    \\        busybox = w("busybox"),
    \\        sysroot = w("sysroot"),
    \\        zig = w("zig"),
    \\        cc_target = "x86_64-linux-gnu.2.34",
    \\        launcher = w("launcher"),
    \\        bs_runner = w("bs_runner"),
    \\        cargo = w("cargo"),
    \\        version_ok = w("version_ok"),
    \\        version = "1.95.0",
    \\        clippy = w("clippy"),
    \\    )]
    \\
    \\tc = rule(impl = _tc_impl, attrs = {})
    \\
    \\def _tool_impl(ctx):
    \\    out = ctx.actions.write(ctx.label.name, ctx.label.name, is_executable = True)
    \\    return [DefaultInfo(default_output = out), RunInfo(args = cmd_args(out))]
    \\
    \\tool = rule(impl = _tool_impl, attrs = {})
    \\
    \\SRCS = {
    \\    "src-itoa-1.0.15": {"pkg": "itoa", "version": "1.0.15", "url": "https://example.com/crates/itoa-1.0.15.crate", "sha256": "4a5f13b858c8d314ee3e8f639011f7ccefe71f97f96e50151fb991f267928e2c"},
    \\    "src-zsys-0.2.0": {
    \\        "pkg": "zsys",
    \\        "version": "0.2.0",
    \\        "url": "https://example.com/zsys/0123456789abcdef0123456789abcdef01234567.tar.gz",
    \\        "sha256": "9a0f6c2b1e4d7c8a5b3f2e1d0c9b8a7f6e5d4c3b2a1f0e9d8c7b6a5f4e3d2c1b",
    \\        "size_bytes": 4096,
    \\        "top": "zsys-0123456789abcdef0123456789abcdef01234567",
    \\        "patch": {"sub": [{"file": "zsys/build.rs", "from": "cc::Build", "to": "noop::Build"}]},
    \\    },
    \\}
    \\
    \\_BASE = {"opt_level": "0", "debuginfo": "2", "debug_assertions": True, "overflow_checks": True, "edition": "2021", "isa_flags": []}
    \\_ZSYS = dict(_BASE, pkg = "zsys", version = "0.2.0", crate_name = "zsys", side = "host", root = "build.rs", cap_lints = True, src = "src-zsys-0.2.0", src_dir = "zsys")
    \\_HELLO = dict(_BASE, pkg = "hello", version = "0.1.0", crate_name = "hello", srcs = ["build.rs", "src/lib.rs"])
    \\_HELLO_LIB = dict(
    \\    _HELLO,
    \\    mode = "build",
    \\    crate_type = "rlib",
    \\    root = "src/lib.rs",
    \\    target_kind = "lib",
    \\    target_name = "hello",
    \\    crate_hash = "6666666666",
    \\    rustc_flags = ["--check-cfg", "cfg(docsrs)"],
    \\    extra_srcs = ["data.txt"],
    \\    deps = {"build_script_build": "hello-0.1.0_3333333333", "itoa": "itoa-1.0.15_1111111111"},
    \\)
    \\
    \\UNITS = [
    \\    ("itoa-1.0.15_1111111111", dict(_BASE, pkg = "itoa", version = "1.0.15", crate_name = "itoa", mode = "build", crate_type = "rlib", root = "src/lib.rs", crate_hash = "1111111111", cap_lints = True, cfgs = ["feature=\"std\""], src = "src-itoa-1.0.15", native_deps = ["libnat.a"])),
    \\    ("zsys-0.2.0_4444444444", dict(_ZSYS, mode = "build", crate_type = "bin", build_script_name = "build_script_build", crate_hash = "4444444444")),
    \\    ("zsys-0.2.0_5555555555", dict(_ZSYS, mode = "run-custom-build", links = "z", crate_hash = "5555555555", deps = {"build_script_build": "zsys-0.2.0_4444444444"})),
    \\    ("hello-0.1.0_2222222222", dict(_HELLO, mode = "build", crate_type = "bin", side = "host", root = "build.rs", build_script_name = "build_script_build", target_kind = "custom-build", target_name = "build-script-build", crate_hash = "2222222222")),
    \\    ("hello-0.1.0_3333333333", dict(_HELLO, mode = "run-custom-build", side = "host", root = "build.rs", links = "hello", crate_hash = "3333333333", deps = {"build_script_build": "hello-0.1.0_2222222222"}, link_deps = ["zsys-0.2.0_5555555555"], stamp_env = {"GIT_COMMIT": "commit"})),
    \\    ("hello-0.1.0_6666666666", _HELLO_LIB),
    \\    ("hello-0.1.0_6666666666_lint", dict(_HELLO_LIB, mode = "lint", unit_mode = "build", lint_flags = ["-Wclippy::all"], deny_warnings = True, conf_dir = "clippy.toml")),
    \\]
    \\
    \\_SOURCES = ["conf_dir", "extra_srcs", "srcs"]
    \\_TARGETS = ["native_deps", "stamp_env"]
    \\_UNITS = ["deps", "link_deps", "src"]
    \\
    \\def _each(v, f):
    \\    if type(v) == "list":
    \\        return [f(x) for x in v]
    \\    if type(v) == "dict":
    \\        return {k: f(x) for k, x in v.items()}
    \\    return f(v)
    \\
    \\def form(attrs, source, target, unit):
    \\    out = {}
    \\    for k, v in attrs.items():
    \\        if k in _SOURCES:
    \\            v = _each(v, source)
    \\        elif k in _TARGETS:
    \\            v = _each(v, target)
    \\        elif k in _UNITS:
    \\            v = _each(v, unit)
    \\        out[k] = v
    \\    return out
    \\
    \\def _same(x):
    \\    return x
    \\
    \\def _local(n):
    \\    return ":" + n
    \\
    \\def glue():
    \\    for name, a in SRCS.items():
    \\        crate_src(name = name, _toolchain = ":tc", _patch_tool = ":tool", **dict(a, size_bytes = a.get("size_bytes", 11231)))
    \\    for name, a in UNITS:
    \\        cargo_unit(name = name, toolchain = ":tc", _rustc_diag = ":tool", _graph_index = ":tool", _graph_syntactic = ":tool", **form(a, _same, _local, _local))
    \\
    \\def tools(ctx):
    \\    return {"_graph_index": ctx.attrs.tool, "_graph_syntactic": ctx.attrs.tool, "_rustc_diag": ctx.attrs.tool, "toolchain": ctx.attrs.toolchain}
    \\
    \\def src_tools(ctx):
    \\    return {"_patch_tool": ctx.attrs.tool, "_toolchain": ctx.attrs.toolchain}
    \\
    \\def requests(ctx):
    \\    sources = {s.short_path: s for s in ctx.attrs.srcs}
    \\    targets = {d.label.name: d for d in ctx.attrs.targets}
    \\    made = {}
    \\    for name, a in SRCS.items():
    \\        made[name] = ctx.actions.anon_target(crate_src, dict(a, name = "//:" + name, **src_tools(ctx)))
    \\    for name, a in UNITS:
    \\        kw = form(a, lambda p: sources[p], lambda n: targets[n], lambda n: made[n])
    \\        made[name] = ctx.actions.anon_target(cargo_unit_rule(), dict(kw, name = "//:" + name, **tools(ctx)))
    \\    return made
    \\
    \\def _units_impl(ctx):
    \\    requests(ctx)
    \\    return [DefaultInfo()]
    \\
    \\_ATTRS = {
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\    "targets": attrs.list(attrs.dep(), default = []),
    \\    "tool": attrs.exec_dep(providers = [RunInfo]),
    \\    "toolchain": attrs.exec_dep(providers = [RustToolchainInfo]),
    \\}
    \\
    \\units = rule(impl = _units_impl, attrs = _ATTRS)
    \\
    \\def _bad_impl(ctx):
    \\    case = ctx.attrs.case
    \\    if case == "size_bytes":
    \\        ctx.actions.anon_target(crate_src, dict(SRCS["src-itoa-1.0.15"], name = "//:src-itoa-1.0.15", size_bytes = "11231", **src_tools(ctx)))
    \\        return [DefaultInfo()]
    \\    src = ctx.actions.anon_target(crate_src, dict(SRCS["src-itoa-1.0.15"], name = "//:src-itoa-1.0.15", **src_tools(ctx)))
    \\    kw = dict(UNITS[0][1], name = "//:itoa-1.0.15_1111111111", src = src, native_deps = [], **tools(ctx))
    \\    if case == "toolchain":
    \\        kw.pop("toolchain")
    \\    else:
    \\        kw[case] = {
    \\            "cap_lints": "yes",
    \\            "conf_dir": src,
    \\            "crate_hash": 1111111111,
    \\            "deps": {"itoa": "itoa-1.0.15_1111111111"},
    \\            "link_deps": "zsys-0.2.0_5555555555",
    \\            "native_deps": [ctx.attrs.srcs[0]],
    \\            "src": ctx.attrs.srcs[0],
    \\            "srcs": ["src/lib.rs"],
    \\        }[case]
    \\    ctx.actions.anon_target(cargo_unit_rule(), kw)
    \\    return [DefaultInfo()]
    \\
    \\bad = rule(impl = _bad_impl, attrs = dict(_ATTRS, case = attrs.string()))
    \\
;

/// The build file's targets every test has: the toolchain, the tools, and the targets the units name.
const common =
    \\load(":defs.bzl", "bad", "glue", "tc", "tool", "units")
    \\load("@buildrules//rules/rust:cargo_unit.bzl", "stamp_file")
    \\
    \\tc(name = "tc")
    \\tool(name = "tool")
    \\tool(name = "libnat.a")
    \\stamp_file(name = "commit", src = "commit.txt")
    \\
;

/// The repository: kit_test.zig's files, the staged rules, `defs_bzl`, the sources of the member `hello` and the build file `common`,
/// then `build`.
fn fixture(a: Allocator, f: *kit.Fixture, comptime build: []const u8) !void {
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    var files: std.ArrayList([2][]const u8) = .empty;
    for (staged) |p| try files.append(a, .{ p, try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, p }), 1 << 20) });
    try files.appendSlice(a, &.{
        .{ "defs.bzl", defs_bzl },
        .{ "RULES", common ++ build },
        .{ "build.rs", "fn main() {}\n" },
        .{ "src/lib.rs", "pub fn hello() {}\n" },
        .{ "data.txt", "data\n" },
        .{ "clippy.toml", "" },
        .{ "commit.txt", "0123456\n" },
    });
    try f.initRules(a, rules_toml_src, files.items, false);
}

/// The analysis of `label`; a failure shows its message.
fn analyse(f: *kit.Fixture, label: []const u8) !kit.Fixture.Done {
    return f.analyse(label) catch |e| {
        std.debug.print("{s}: {s}{s}\n", .{ label, f.failure.message, f.graph.message });
        return e;
    };
}

/// `s` with each output directory of a target that starts a path, `out/<cell>/<name>__<digits>` (engine/analysis's docs/output-paths.md), written
/// `{<name>}`: an anon target's and a target's of the same name, in the same package, alike.
fn plain(a: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, s, i, "out/")) |at| {
        try out.appendSlice(a, s[i..at]);
        // Only an `out/` that starts a path: at the start, or after `=` or `/` (the project's root).
        if (at != 0 and s[at - 1] != '=' and s[at - 1] != '/') {
            try out.appendSlice(a, "out/");
            i = at + 4;
            continue;
        }
        const cell = std.mem.indexOfScalarPos(u8, s, at + 4, '/') orelse s.len;
        const end = if (cell == s.len) s.len else std.mem.indexOfScalarPos(u8, s, cell + 1, '/') orelse s.len;
        const dir = s[@min(cell + 1, s.len)..end];
        if (std.mem.lastIndexOf(u8, dir, "__")) |k| {
            try out.print(a, "{{{s}}}", .{dir[0..k]});
            i = end;
        } else {
            try out.appendSlice(a, "out/");
            i = at + 4;
        }
    }
    try out.appendSlice(a, s[i..]);
    return out.items;
}

/// The categories of the actions that compile a unit, run a build script, and unpack and patch a crate's sources.
const compiles = [_][]const u8{ "build_script", "crate_patch", "crate_unpack", "rustc" };

/// Adds to `into` each action of `records` in `compiles`, by `<category> <identifier>`: its arguments and its environment, one a line,
/// each `plain`.
fn compilesOf(a: Allocator, records: []const record.Record, into: *std.StringArrayHashMapUnmanaged([]const u8)) !void {
    for (records) |r| {
        for (compiles) |c| {
            if (std.mem.eql(u8, c, r.category)) break;
        } else continue;
        const x = r.payload.run;
        var text: std.ArrayList(u8) = .empty;
        for (x.exe) |s| try text.print(a, "exe {s}\n", .{try plain(a, s)});
        for (x.arguments) |s| try text.print(a, "arg {s}\n", .{try plain(a, s)});
        for (x.env) |p| try text.print(a, "env {s}={s}\n", .{ p.key, try plain(a, p.value) });
        const key = try std.fmt.allocPrint(a, "{s} {s}", .{ r.category, r.identifier.? });
        try t.expect(!into.contains(key));
        try into.put(a, key, text.items);
    }
}

/// The `download_file` record of `records` whose URL is `url`.
fn download(records: []const record.Record, url: []const u8) !record.Download {
    for (records) |r| if (r.payload == .download_file and std.mem.eql(u8, r.payload.download_file.url, url)) return r.payload.download_file;
    return error.TestExpectedDownload;
}

/// Whether `text` holds the line `line`; when it does not, shows `text`.
fn hasLine(text: []const u8, line: []const u8) bool {
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| if (std.mem.eql(u8, l, line)) return true;
    std.debug.print("no line `{s}` in:\n{s}\n", .{ line, text });
    return false;
}

/// Expects `text` to hold the line `line` (`hasLine`).
fn expectLine(text: []const u8, line: []const u8) !void {
    if (!hasLine(text, line)) return error.TestExpectedLine;
}

/// The build file of the units as anon targets (`//:units`) and as the glue's targets.
const both =
    \\units(name = "units", srcs = ["build.rs", "clippy.toml", "data.txt", "src/lib.rs"], targets = [":commit", ":libnat.a"], tool = ":tool", toolchain = ":tc")
    \\glue()
    \\
;

/// The compile and run actions of every unit, `<category> <identifier>`, sorted.
const every_compile = [_][]const u8{
    "build_script hello-0.1.0_3333333333",
    "build_script zsys-0.2.0_5555555555",
    "crate_patch zsys-0.2.0",
    "crate_unpack itoa-1.0.15",
    "crate_unpack zsys-0.2.0",
    "rustc hello-0.1.0_2222222222",
    "rustc hello-0.1.0_6666666666",
    "rustc hello-0.1.0_6666666666_lint",
    "rustc itoa-1.0.15_1111111111",
    "rustc zsys-0.2.0_4444444444",
};

/// The compile and run actions of the units asked for as anon targets by `//:units`, in `into`; and the records of its job.
fn anonCompiles(a: Allocator, f: *kit.Fixture, into: *std.StringArrayHashMapUnmanaged([]const u8)) ![]const record.Record {
    const d = try analyse(f, "//:units");
    try compilesOf(a, d.actions.records, into);
    return d.actions.records;
}

/// The keys of `m`, sorted.
fn sortedKeys(a: Allocator, m: std.StringArrayHashMapUnmanaged([]const u8)) ![]const []const u8 {
    const keys = try a.dupe([]const u8, m.keys());
    std.mem.sort([]const u8, keys, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    return keys;
}

test "cargo_unit and crate_src as anon targets: plain values, artifacts, the requester's dependencies and other anon targets' requests are each taken, and every unit analysed (defect: a kind refused, or a request never analysed)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try fixture(a, &f, both);
    defer f.deinit();
    var got: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    const records = try anonCompiles(a, &f, &got);
    const keys = try sortedKeys(a, got);
    try t.expectEqual(every_compile.len, keys.len);
    for (every_compile, keys) |want, key| try t.expectEqualStrings(want, key);

    var missing: usize = 0;
    // Requests: the crate_src of `src`, the units of `deps` and of `link_deps`, each analysed first and read through its providers.
    const lib = got.get("rustc hello-0.1.0_6666666666").?;
    missing += @intFromBool(!hasLine(lib, "arg itoa={itoa-1.0.15_1111111111}/itoa-1.0.15_1111111111/libitoa.rlib"));
    missing += @intFromBool(!hasLine(lib, "arg --br-run"));
    missing += @intFromBool(!hasLine(lib, "arg {hello-0.1.0_3333333333}/hello-0.1.0_3333333333_run"));
    const itoa = got.get("rustc itoa-1.0.15_1111111111").?;
    missing += @intFromBool(!hasLine(itoa, "env CARGO_MANIFEST_DIR={src-itoa-1.0.15}/itoa-1.0.15"));
    const run = got.get("build_script hello-0.1.0_3333333333").?;
    missing += @intFromBool(!hasLine(run, "arg z={zsys-0.2.0_5555555555}/zsys-0.2.0_5555555555_run={src-zsys-0.2.0}/patched-zsys-0.2.0/zsys"));
    // The requester's dependencies: the stamp of `stamp_env`, the archive of `native_deps` (carried by itoa's crate info to a binary).
    missing += @intFromBool(!hasLine(run, "arg GIT_COMMIT=./commit.txt"));
    // Artifacts: the member's sources, its extra source and the lint twin's clippy.toml.
    missing += @intFromBool(!hasLine(lib, "arg ./src/lib.rs"));
    const lint = got.get("rustc hello-0.1.0_6666666666_lint").?;
    missing += @intFromBool(!hasLine(lint, "env CLIPPY_CONF_DIR=."));
    // Plain values: a string, a list of strings, a bool, an option left None, a dict of any (the patch) and an option given.
    missing += @intFromBool(!hasLine(itoa, "arg feature=\"std\""));
    missing += @intFromBool(!hasLine(itoa, "arg allow"));
    missing += @intFromBool(!hasLine(lint, "arg -Wclippy::all"));
    missing += @intFromBool(!hasLine(lint, "arg warnings"));
    try t.expectEqual(@as(usize, 0), missing);
    try t.expectEqual(@as(?u64, null), (try download(records, "https://example.com/crates/itoa-1.0.15.crate")).size);
    try t.expectEqual(@as(?u64, 4096), (try download(records, "https://example.com/zsys/0123456789abcdef0123456789abcdef01234567.tar.gz")).size);
}

test "cargo_unit and crate_src as anon targets: each unit's compile and run actions, -C metadata among their flags, are the glue's target's with the same attributes (defect: a flag, an identifier or the unit id's hash differs)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try fixture(a, &f, both);
    defer f.deinit();
    var anon: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    _ = try anonCompiles(a, &f, &anon);
    var glue: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    const targets = [_][]const u8{ "src-itoa-1.0.15", "src-zsys-0.2.0", "itoa-1.0.15_1111111111", "zsys-0.2.0_4444444444", "zsys-0.2.0_5555555555", "hello-0.1.0_2222222222", "hello-0.1.0_3333333333", "hello-0.1.0_6666666666", "hello-0.1.0_6666666666_lint" };
    for (targets) |name| {
        const d = try analyse(&f, try std.fmt.allocPrint(a, "//:{s}", .{name}));
        try compilesOf(a, d.actions.records, &glue);
    }
    const keys = try sortedKeys(a, glue);
    try t.expectEqual(every_compile.len, keys.len);
    for (every_compile, keys) |want, key| {
        try t.expectEqualStrings(want, key);
        try t.expectEqualStrings(glue.get(key).?, anon.get(key).?);
    }
    // Each compile's -C metadata is the 10 hex of its unit id, the end of the target's name (a twin's before its `_lint`).
    const hashes = [_][2][]const u8{
        .{ "rustc hello-0.1.0_2222222222", "2222222222" },
        .{ "rustc hello-0.1.0_6666666666", "6666666666" },
        .{ "rustc hello-0.1.0_6666666666_lint", "6666666666" },
        .{ "rustc itoa-1.0.15_1111111111", "1111111111" },
        .{ "rustc zsys-0.2.0_4444444444", "4444444444" },
    };
    for (hashes) |h| try expectLine(anon.get(h[0]).?, try std.fmt.allocPrint(a, "arg metadata={s}", .{h[1]}));
}

/// The request of itoa's `crate_src` in `_bad_impl`: the place `defs.bzl` declares it is where a refusal of it says it was declared.
const src_request = "ctx.actions.anon_target(crate_src, dict(SRCS[\"src-itoa-1.0.15\"], name = \"//:src-itoa-1.0.15\", **src_tools(ctx)))";

/// Expects `//:<case>`, a request of `itoa`'s units with the attribute `case` given a value of another kind (`_bad_impl`), to fail with
/// `template`, its `@` replaced by the place in `defs.bzl` of `src_request` (engine/analysis's out_path.zig, `site`).
fn expectRefused(comptime case: []const u8, template: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const at = std.mem.indexOf(u8, defs_bzl, src_request).?;
    try t.expect(std.mem.indexOfPos(u8, defs_bzl, at + 1, src_request) == null);
    const site = try analysis.out_path.site(a, "root//defs.bzl", defs_bzl, at, at + src_request.len);
    const message = try std.mem.replaceOwned(u8, a, template, "@", site);
    var f: kit.Fixture = undefined;
    try fixture(a, &f, "bad(name = \"" ++ case ++ "\", case = \"" ++ case ++ "\", srcs = [\"src/lib.rs\"], tool = \":tool\", toolchain = \":tc\")\n");
    defer f.deinit();
    try t.expectError(error.AnalysisFailed, analyse(&f, "//:" ++ case));
    try t.expectEqualStrings(message, f.failure.message);
}

test "cargo_unit and crate_src as anon targets: a plain value, an artifact or a request of the wrong kind is refused naming the attribute (defect: taken, or refused without the attribute's name)" {
    try expectRefused("cap_lints", "Error coercing attribute `cap_lints`\n\nCaused by:\n    Expected value of type `bool`, got value with type `string` (value was `\"yes\"`)");
    try expectRefused("conf_dir", "Error coercing attribute `conf_dir`\n\nCaused by:\n    Expected value of type `artifact`, got value with type `AnonTarget` (value was `<anon target declared at @>`)");
    try expectRefused("crate_hash", "Error coercing attribute `crate_hash`\n\nCaused by:\n    Expected value of type `string`, got value with type `int` (value was `1111111111`)");
    try expectRefused("size_bytes", "Error coercing attribute `size_bytes`\n\nCaused by:\n    Expected value of type `int`, got value with type `string` (value was `\"11231\"`)");
    try expectRefused("srcs", "Error coercing attribute `srcs`\n\nCaused by:\n    Expected value of type `artifact`, got value with type `string` (value was `\"src/lib.rs\"`)");
    try expectRefused("src", "Error coercing attribute `src`\n\nCaused by:\n    Expected value of type `dependency`, got value with type `Artifact` (value was `<source artifact src/lib.rs>`)");
    try expectRefused("deps", "Error coercing attribute `deps`\n\nCaused by:\n    Expected value of type `dependency`, got value with type `string` (value was `\"itoa-1.0.15_1111111111\"`)");
    try expectRefused("link_deps", "Error coercing attribute `link_deps`\n\nCaused by:\n    Expected value of type `list`, got value with type `string` (value was `\"zsys-0.2.0_5555555555\"`)");
    try expectRefused("native_deps", "Error coercing attribute `native_deps`\n\nCaused by:\n    Expected value of type `dependency`, got value with type `Artifact` (value was `<source artifact src/lib.rs>`)");
}

test "cargo_unit as an anon target: a tool not given is refused naming it, an anon target taking no default of a dependency (defect: the default configured)" {
    try expectRefused("toolchain", "Anon targets do not support default values for `attrs.dep()`, specify `toolchain` explicitly");
}
