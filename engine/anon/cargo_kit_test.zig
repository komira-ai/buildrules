//! What the tests of the derived form of `cargo_package` share (cargo_package_test.zig, cargo_package_lint_test.zig and
//! cargo_test_step_test.zig here, and the package examples, which imports this file as the module `cargo_kit`): the files every repository in memory of them has,
//! the content of what a step reads, the compile and run actions of an analysis as text, and the one test command of a `:test`, read.

const std = @import("std");
const Allocator = std.mem.Allocator;
const actions = @import("actions");
const analysis = @import("analysis");
const dynamic = @import("dynamic");
pub const kit = @import("kit_test.zig");
const record = actions.record;
const t = std.testing;

/// The repository's RULES.toml: the cells the rules name, and the keys they read. `{form}` is the value of `cargo_units`. A target that
/// states `exec_compatible_with = LINUX_X86_64` (rules/core/platform.bzl), as `:coverage_floor` does, runs on `exec_linux`.
const rules_toml_src =
    \\execution_platforms = ["exec", "exec_linux"]
    \\globals = "testing/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\buildrules = "buildrules"
    \\toolchains = "toolchains_cell"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\exec_linux = "buildrules//platforms:linux_x86_64"
    \\linux = "root//cfg:linux"
    \\
    \\[config]
    \\unit_nonce = { type = "string", default = "", doc = "rules/rust/cargo_unit.bzl's nonce." }
    \\cargo_units = { type = "string", default = "{form}", doc = "The form of cargo_package." }
    \\local_host = { type = "string", default = "", doc = "rules/core/platform.bzl's `[buildrules_re] local_host`." }
    \\mode = { type = "string", default = "remote", doc = "rules/core/platform.bzl's `[buildrules_re] mode`." }
    \\rerun = { type = "string", default = "", doc = "rules/core/rerun.bzl's `[buildrules] rerun`." }
    \\
;

/// The globals of every build file: kit_test.zig's configuration rules, and Buck2's `filegroup` and `export_file` as the glue's package
/// and `examples/crates/shared` use them.
const prelude_bzl = kit.prelude_bzl ++
    \\
    \\def _filegroup_impl(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.copied_dir(ctx.label.name, {s.short_path: s for s in ctx.attrs.srcs}))]
    \\
    \\filegroup = rule(impl = _filegroup_impl, attrs = {"srcs": attrs.list(attrs.source())})
    \\
    \\def _export_file_impl(ctx):
    \\    return [DefaultInfo(default_output = ctx.attrs.src)]
    \\
    \\export_file = rule(impl = _export_file_impl, attrs = {"src": attrs.source(allow_directory = True), "mode": attrs.string(default = "copy")})
    \\
;

/// The toolchains and tools the rules name by their default labels, and units.json as a target.
const testing_bzl =
    \\load("@buildrules//rules/rust:derived.bzl", "cargo_package_derived", "cargo_units_form")
    \\load("@buildrules//rules/rust:providers.bzl", "ExecIsaInfo", "RustToolchainInfo")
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
    \\        version = ctx.label.name,
    \\        clippy = w("clippy"),
    \\        rustfmt = w("rustfmt"),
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
    \\def _exec_isa_impl(ctx):
    \\    return [DefaultInfo(), ExecIsaInfo(level = "x86-64")]
    \\
    \\exec_isa = rule(impl = _exec_isa_impl, attrs = {})
    \\
    \\def _units_file_impl(ctx):
    \\    return [DefaultInfo(default_output = ctx.attrs.src)]
    \\
    \\units_file = rule(impl = _units_file_impl, attrs = {"src": attrs.source()})
    \\
    \\def _two_impl(ctx):
    \\    return [DefaultInfo(default_outputs = [ctx.actions.write("one", "1"), ctx.actions.write("two", "2")])]
    \\
    \\two_outputs = rule(impl = _two_impl, attrs = {})
    \\
    \\def small_member(third_party, **kw):
    \\    if cargo_units_form() == "dynamic":
    \\        cargo_package_derived(path = ".", third_party = third_party, **kw)
    \\    else:
    \\        units_file(name = "lib", src = "Cargo.toml")
    \\
;

/// The packages of the labels the rules name by default: the constraints of the Rust release and the ISA level a `select` of
/// rules/rust/select.bzl and rules/isa.bzl reads, and those of `LINUX_X86_64` with the execution platform that has them; each pinned
/// release's toolchain and the llvm-tools of each release that pins them; and the tools.
const support = [_][2][]const u8{
    .{ "testing/RULES", "" },
    .{ "buildrules/platforms/RULES",
    \\load("@buildrules//rules:isa.bzl", "ISA_LEVELS")
    \\load("@buildrules//rules/rust:pins.bzl", "RUST_VERSIONS", "vname")
    \\
    \\constraint_setting(name = "rust_version")
    \\constraint_setting(name = "isa_level")
    \\
    \\[constraint_value(name = "rust_is_" + vname(v), constraint_setting = ":rust_version", visibility = ["PUBLIC"]) for v in RUST_VERSIONS]
    \\
    \\[constraint_value(name = "isa_is_" + l["id"], constraint_setting = ":isa_level", visibility = ["PUBLIC"]) for l in ISA_LEVELS.values()]
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux", constraint_setting = ":os", visibility = ["PUBLIC"])
    \\constraint_setting(name = "cpu")
    \\constraint_value(name = "x86_64", constraint_setting = ":cpu", visibility = ["PUBLIC"])
    \\platform(name = "linux_x86_64", constraint_values = [":linux", ":x86_64"], visibility = ["PUBLIC"])
    \\
    },
    .{ "toolchains_cell/RULES",
    \\load("@buildrules//rules/rust:pins.bzl", "RUST_VERSIONS", "vname")
    \\load("@root//:testing.bzl", "tc", "tool")
    \\
    \\tc(name = "rust", visibility = ["PUBLIC"])
    \\
    \\[tc(name = "rust_" + vname(v), visibility = ["PUBLIC"]) for v in RUST_VERSIONS]
    \\[tool(name = "llvm_tools_" + vname(v), visibility = ["PUBLIC"]) for v in RUST_VERSIONS if "llvm_tools" in RUST_VERSIONS[v]]
    \\
    },
    .{ "buildrules/rules/rust/RULES",
    \\load("@root//:testing.bzl", "exec_isa", "tool")
    \\
    \\tool(name = "crate_patch", visibility = ["PUBLIC"])
    \\exec_isa(name = "exec_isa", visibility = ["PUBLIC"])
    \\tool(name = "rust_cov", visibility = ["PUBLIC"])
    \\tool(name = "rust_tests", visibility = ["PUBLIC"])
    \\tool(name = "rustc_diag", visibility = ["PUBLIC"])
    \\
    },
    .{ "buildrules/rules/coverage/RULES",
    \\load("@root//:testing.bzl", "tool")
    \\tool(name = "cov_floor", visibility = ["PUBLIC"])
    },
    .{ "buildrules/rules/check/RULES",
    \\load("@root//:testing.bzl", "tool")
    \\
    \\tool(name = "check", visibility = ["PUBLIC"])
    \\
    },
    .{ "buildrules/rules/postgres/RULES",
    \\load("@root//:testing.bzl", "tool")
    \\
    \\tool(name = "pg_run", visibility = ["PUBLIC"])
    \\tool(name = "prefix", visibility = ["PUBLIC"])
    \\
    },
    .{ "buildrules/tools/graph_index/RULES",
    \\load("@root//:testing.bzl", "tool")
    \\
    \\tool(name = "graph_index_for_host", visibility = ["PUBLIC"])
    \\tool(name = "syntactic_for_host", visibility = ["PUBLIC"])
    \\
    },
    .{ "testing.bzl", testing_bzl },
};

/// The rules and what they load, at their paths below the data directory and in the cell `buildrules`.
const staged = [_][]const u8{
    "buildrules/rules/core/hang_limit.bzl",
    "buildrules/rules/core/platform.bzl",
    "buildrules/rules/core/rerun.bzl",
    "buildrules/rules/core/test_runtime.bzl",
    "buildrules/rules/core/unpack.bzl",
    "buildrules/rules/coverage/checks.bzl",
    "buildrules/rules/coverage/zig_cover.bzl",
    "buildrules/rules/graph/graph.bzl",
    "buildrules/rules/isa.bzl",
    "buildrules/rules/rust/cargo_unit.bzl",
    "buildrules/rules/rust/coverage.bzl",
    "buildrules/rules/rust/derived.bzl",
    "buildrules/rules/rust/fmt.bzl",
    "buildrules/rules/rust/pins.bzl",
    "buildrules/rules/rust/providers.bzl",
    "buildrules/rules/rust/refusal.bzl",
    "buildrules/rules/rust/select.bzl",
    "buildrules/rules/rust/test_run.bzl",
    "buildrules/rules/rust/unit_attrs.bzl",
    "buildrules/rules/zig/checks.bzl",
    "buildrules/rules/zig/zig.bzl",
};

pub fn work(a: Allocator) ![]const u8 {
    return std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
}

/// `rules_toml_src` with `cargo_units` set to `form`.
pub fn rulesToml(a: Allocator, form: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, a, rules_toml_src, "{form}", form);
}

/// The files every repository of these tests has: the globals, the packages of `support` and the staged rules.
pub fn common(a: Allocator, files: *std.ArrayList([2][]const u8)) !void {
    const w = try work(a);
    try files.append(a, .{ "testing/prelude.bzl", prelude_bzl });
    try files.appendSlice(a, &support);
    for (staged) |p| try files.append(a, .{ p, try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ w, p }), 1 << 20) });
}

/// The content of what a step reads: a source by its path, from the repository; an output, by its path, from what a write or a
/// `write_json` of a job analysed so far wrote.
pub const Sources = struct {
    f: *kit.Fixture,

    pub fn contents(s: *Sources) dynamic.Contents {
        return .{ .ctx = s, .get = get };
    }

    fn get(ctx: *anyopaque, a: Allocator, in: record.Input) Allocator.Error!?[]const u8 {
        const s: *Sources = @ptrCast(@alignCast(ctx));
        return switch (in.base) {
            .output => |x| {
                for (s.f.done.items) |d| for (d.actions.records) |r| switch (r.payload) {
                    .write => |y| if (std.mem.eql(u8, r.outputs[0].path, x.path)) return y.content,
                    .write_json => |y| if (std.mem.eql(u8, r.outputs[0].path, x.path)) return y.content,
                    else => {},
                };
                return null;
            },
            .source => |x| {
                var tf: @import("tree").Failure = .{};
                return s.f.mem.tree().read(a, x.path, &tf) catch |e| switch (e) {
                    error.OutOfMemory => error.OutOfMemory,
                    else => null,
                };
            },
            else => null,
        };
    }
};

/// The analysis of `label` and the run of its one step; a failure shows its message. The records are the step's, the anon targets'
/// following its own.
pub fn derived(f: *kit.Fixture, label: []const u8) !struct { done: kit.Fixture.Done, records: []const record.Record } {
    const d = f.analyse(label) catch |e| {
        std.debug.print("{s}: {s}{s}\n", .{ label, f.failure.message, f.graph.message });
        return e;
    };
    try t.expectEqual(@as(usize, 1), d.pending.len);
    var sources: Sources = .{ .f = f };
    const o = dynamic.step(f.a, d.pending[0], sources.contents(), &f.failure) catch |e| {
        std.debug.print("{s}, its step: {s}\n", .{ label, f.failure.message });
        return e;
    };
    return .{ .done = d, .records = try doneRecords(label, o) };
}

/// The records of the step that ran, or, for one that waits, what it waits for, shown.
pub fn doneRecords(label: []const u8, o: dynamic.Outcome) ![]const record.Record {
    return switch (o) {
        .done => |x| x.records,
        .waiting => |w| {
            std.debug.print("{s}: its step waits for {any}\n", .{ label, w });
            return error.TestStepWaits;
        },
    };
}

/// `s` with each output directory of a configured or anon target that starts a path, `out/<cell>/<package>/<name>__<digits>` or
/// `out/anon/<name>__<digits>` (engine/analysis's docs/output-paths.md), written `{<name>}`: a unit's anon target and its target in the
/// table form, which have one name, alike.
pub fn plain(a: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, s, i, "out/")) |at| {
        try out.appendSlice(a, s[i..at]);
        if (at != 0 and s[at - 1] != '=' and s[at - 1] != '/' and s[at - 1] != ' ' and s[at - 1] != '"') {
            try out.appendSlice(a, "out/");
            i = at + 4;
            continue;
        }
        // The first part of the path after `out/` that is `<name>__<16 hex>`, with `-<16 hex>` for an execution configuration.
        var k = at + 4;
        const found: ?[2]usize = while (k < s.len) {
            const end = std.mem.indexOfAnyPos(u8, s, k, "/\"\n ") orelse s.len;
            const part = s[k..end];
            if (std.mem.lastIndexOf(u8, part, "__")) |u| if (isDigits(part[u + 2 ..])) break .{ k + u, end };
            if (end == s.len or s[end] != '/') break null;
            k = end + 1;
        } else null;
        if (found) |x| {
            const name_at = std.mem.lastIndexOfScalar(u8, s[at..x[0]], '/').? + at + 1;
            try out.print(a, "{{{s}}}", .{s[name_at..x[0]]});
            i = x[1];
        } else {
            try out.appendSlice(a, "out/");
            i = at + 4;
        }
    }
    try out.appendSlice(a, s[i..]);
    return out.items;
}

/// `<16 hex>` or `<16 hex>-<16 hex>`.
fn isDigits(s: []const u8) bool {
    if (s.len != 16 and s.len != 33) return false;
    for (s, 0..) |c, i| {
        if (i == 16) {
            if (c != '-') return false;
        } else if (!std.ascii.isHex(c)) return false;
    }
    return true;
}

/// The categories of the actions that compile a unit, run a build script, and unpack and patch a crate's sources.
const compiles = [_][]const u8{ "build_script", "crate_patch", "crate_unpack", "rustc" };

/// Adds to `into` each action of `records` in `compiles`, by `<category> <identifier>`: its inputs, arguments and environment, one a
/// line, each `plain`. An action met twice must be the same.
pub fn compilesOf(a: Allocator, records: []const record.Record, into: *std.StringArrayHashMapUnmanaged([]const u8)) !void {
    for (records) |r| {
        for (compiles) |c| {
            if (std.mem.eql(u8, c, r.category)) break;
        } else continue;
        const x = r.payload.run;
        var text: std.ArrayList(u8) = .empty;
        for (x.exe) |s| try text.print(a, "exe {s}\n", .{try plain(a, s)});
        for (x.arguments) |s| try text.print(a, "arg {s}\n", .{try plain(a, s)});
        for (x.env) |p| try text.print(a, "env {s}={s}\n", .{ p.key, try plain(a, p.value) });
        // In the order of their paths as written, which differ between the forms (a table unit's outputs are below its package, an
        // anon unit's below out/anon): sorted once written `plain`.
        var ins: std.ArrayList([]const u8) = .empty;
        for (r.inputs) |in| try ins.append(a, try plain(a, inputPath(in)));
        std.mem.sort([]const u8, ins.items, {}, lessStr);
        for (ins.items) |in| try text.print(a, "in {s}\n", .{in});
        const key = try std.fmt.allocPrint(a, "{s} {s}", .{ r.category, r.identifier.? });
        if (into.get(key)) |was| {
            try t.expectEqualStrings(was, text.items);
        } else try into.put(a, key, text.items);
    }
}

pub fn inputPath(in: record.Input) []const u8 {
    return switch (in.base) {
        .source => |s| s.path,
        .output => |o| o.path,
        .dynamic => |o| o.path,
    };
}

pub fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The entries of the directory a derived step fills: `name path` a line, in the order the directory lays them out, each path `plain`.
pub fn entriesOf(a: Allocator, d: kit.Fixture.Done, step: []const u8, records: []const record.Record) ![]const u8 {
    const path = try analysis.out_path.output(a, d.node.label, step);
    for (records) |r| {
        if (r.payload != .symlinked_dir or !std.mem.eql(u8, r.outputs[0].path, path)) continue;
        var out: std.ArrayList(u8) = .empty;
        for (r.payload.symlinked_dir.entries) |e| try out.print(a, "{s} {s}\n", .{ e.path, try plain(a, inputPath(r.inputs[e.input])) });
        return out.items;
    }
    return error.TestExpectedTheStepsDirectory;
}

/// The keys of `m`, sorted.
pub fn sortedKeys(a: Allocator, m: std.StringArrayHashMapUnmanaged([]const u8)) ![]const []const u8 {
    const keys = try a.dupe([]const u8, m.keys());
    std.mem.sort([]const u8, keys, {}, lessStr);
    return keys;
}

/// The command line of a run action, its program first.
pub fn argvOf(a: Allocator, r: record.Record) ![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(a, r.payload.run.exe);
    try argv.appendSlice(a, r.payload.run.arguments);
    return argv.items;
}

/// The command line of a run action, its program first, each word `plain`.
pub fn plainArgvOf(a: Allocator, r: record.Record) ![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    for (try argvOf(a, r)) |s| try argv.append(a, try plain(a, s));
    return argv.items;
}

/// The one action of `category` among `records`.
pub fn only(records: []const record.Record, category: []const u8) !record.Record {
    var found: ?record.Record = null;
    for (records) |r| if (std.mem.eql(u8, r.category, category)) {
        if (found != null) return error.TestExpectedOneAction;
        found = r;
    };
    return found orelse error.TestExpectedAnAction;
}

/// Expects the command line `got` to be `want`, word by word, naming the first word that differs.
pub fn expectArgv(want: []const []const u8, got: []const []const u8) !void {
    for (0..@max(want.len, got.len)) |i| {
        const w = if (i < want.len) want[i] else "(none)";
        const g = if (i < got.len) got[i] else "(none)";
        if (!std.mem.eql(u8, w, g)) {
            std.debug.print("word {d}: want `{s}`, got `{s}`\nall: {any}\n", .{ i, w, g, got });
            return error.TestExpectedEqual;
        }
    }
}

/// How one test binary is started, one fact a line, each path `plain`: what it runs under (the Postgres fixture, or nothing), the
/// `check` program, the options `check` starts it with, its environment sorted, and the binary.
pub fn startText(a: Allocator, fixture: []const []const u8, check: []const u8, start: []const []const u8, env: []const [2][]const u8, exe: []const u8) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for (fixture) |x| try text.print(a, "under {s}\n", .{try plain(a, x)});
    try text.print(a, "check {s}\n", .{try plain(a, check)});
    for (start) |x| try text.print(a, "option {s}\n", .{try plain(a, x)});
    var lines: std.ArrayList([]const u8) = .empty;
    for (env) |kv| try lines.append(a, try std.fmt.allocPrint(a, "env {s}={s}\n", .{ kv[0], try plain(a, kv[1]) }));
    std.mem.sort([]const u8, lines.items, {}, lessStr);
    for (lines.items) |l| try text.appendSlice(a, l);
    try text.print(a, "binary {s}\n", .{try plain(a, exe)});
    return text.items;
}

/// Where `word` is in `argv`, after its program: the first index of it that follows the `check` program, which is the word before it.
pub fn verbAt(argv: []const []const u8, word: []const u8) !usize {
    for (argv, 0..) |x, i| {
        if (i > 0 and std.mem.eql(u8, x, word) and std.mem.endsWith(u8, argv[i - 1], "/check")) return i;
    }
    std.debug.print("no `check {s}` in {any}\n", .{ word, argv });
    return error.TestExpectedCheck;
}

/// The test command of a derived `:test`: the directory it writes, and of each test, in the order of the command line, its name and how it
/// is started (`startText`); and its action's time limit (`timeout_seconds`, null when it has none).
const Command = struct { out: []const u8, names: []const []const u8, starts: []const []const u8, inputs: []const []const u8, timeout_seconds: ?u32 };

/// The one `rust_test` action of `records` (a derived step's), read as `rust_tests --out DIR (--test NAME [FIXTURE...] CHECK run
/// [OPTION...] (--env K=V)... -- BINARY)...`; null when the step has none.
pub fn derivedCommand(a: Allocator, records: []const record.Record) !?Command {
    var found: ?record.Record = null;
    for (records) |r| if (std.mem.eql(u8, r.category, "rust_test")) {
        if (found != null) return error.TestExpectedOneTestCommand;
        found = r;
    };
    const r = found orelse return null;
    const argv = try argvOf(a, r);
    try t.expectEqualStrings("{rust_tests}/rust_tests", try plain(a, argv[0]));
    try t.expectEqualStrings("--out", argv[1]);
    var names: std.ArrayList([]const u8) = .empty;
    var starts: std.ArrayList([]const u8) = .empty;
    var i: usize = 3;
    while (i < argv.len) {
        try t.expectEqualStrings("--test", argv[i]);
        var end = i + 2;
        while (end < argv.len and !std.mem.eql(u8, argv[end], "--test")) end += 1;
        const group = argv[i + 2 .. end];
        const k = try verbAt(group, "run");
        // The options, then `--env NAME=VALUE` each, then `--` and the binary, its last word.
        var e = k + 1;
        while (!std.mem.eql(u8, group[e], "--env") and !std.mem.eql(u8, group[e], "--")) e += 1;
        var env: std.ArrayList([2][]const u8) = .empty;
        var j = e;
        while (std.mem.eql(u8, group[j], "--env")) : (j += 2) {
            const eq = std.mem.indexOfScalar(u8, group[j + 1], '=').?;
            try env.append(a, .{ group[j + 1][0..eq], group[j + 1][eq + 1 ..] });
        }
        try t.expectEqualStrings("--", group[j]);
        try t.expectEqual(j + 2, group.len);
        try names.append(a, argv[i + 1]);
        try starts.append(a, try startText(a, group[0 .. k - 1], group[k - 1], group[k + 1 .. e], env.items, group[j + 1]));
        i = end;
    }
    return .{ .out = argv[2], .names = names.items, .starts = starts.items, .inputs = try inputsOf(a, &.{r}), .timeout_seconds = r.payload.run.timeout_seconds };
}

/// The inputs of `rs`, each once, `plain`, sorted.
pub fn inputsOf(a: Allocator, rs: []const record.Record) ![]const []const u8 {
    var set: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (rs) |r| for (r.inputs) |in| try set.put(a, try plain(a, inputPath(in)), {});
    const keys = try a.dupe([]const u8, set.keys());
    std.mem.sort([]const u8, keys, {}, lessStr);
    return keys;
}

/// The steps of the twins, as the derived form names its targets.
pub const checks = [_][]const u8{ "flycheck", "lint", "typecheck" };

/// The rustfmt runs of `records`, by edition: each one's text (`runText`).
pub fn rustfmtRuns(a: Allocator, records: []const record.Record) !std.StringArrayHashMapUnmanaged(record.Record) {
    var out: std.StringArrayHashMapUnmanaged(record.Record) = .empty;
    for (records) |r| {
        if (!std.mem.eql(u8, r.category, "rustfmt")) continue;
        const id = r.identifier.?;
        try t.expect(std.mem.startsWith(u8, id, "edition_"));
        try out.put(a, id["edition_".len..], r);
    }
    return out;
}
