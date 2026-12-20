//! `:test` in the derived form of `cargo_package` (rules/rust/derived.bzl; docs/design/cargo-units.md, section 3.6, question 5 (a), and
//! section 5, task 8a): one target whose step compiles every test binary of the member as an anon `cargo_unit` and runs them all with one
//! command, `rust_tests` (rules/rust/rust_tests.zig), which reports each by name. What that command does with a failing binary is
//! rust_tests_test.zig's; here the command itself is held to the table form.
//!
//! Over the example workspaces of cargo_package_test.zig, every member's `:test` compiles the units the table form's `:test` compiles,
//! each with the table form's actions, and gives one test command that names each test binary and starts each as the table form's
//! `test_run` starts it: the same `check` options, environment, Postgres fixture and inputs. The small workspace written there holds the
//! rest: the names and their order, a member with no test, a refused test unit, and the fixture.

const std = @import("std");
const Allocator = std.mem.Allocator;
const actions = @import("actions");
const config = @import("config");
const kit = @import("kit_test.zig");
const pkg = @import("cargo_package_test.zig");
const record = actions.record;
const t = std.testing;

/// The test binaries `:test` of each member of the example workspaces names, in the order it runs them: `<kind>-<target name>` of each
/// test unit of the member in the committed table.
const want_names = [_]struct { []const u8, []const []const u8 }{
    .{ "crates/covdemo", &.{ "bin-covdemo", "lib-covdemo", "test-runs" } },
    .{ "crates/hook", &.{ "bin-example_hook", "lib-hook", "test-cargo", "test-hook" } },
    .{ "crates/linked", &.{"lib-linked"} },
    .{ "crates/linkuser", &.{"lib-linkuser"} },
    .{ "crates/macros", &.{ "lib-macros", "test-macros" } },
    .{ "crates/pgdemo", &.{ "lib-pgdemo", "test-row" } },
    .{ "crates/protos", &.{ "lib-protos", "test-protos" } },
    .{ "crates/selfdev", &.{ "lib-selfdev", "test-pairs" } },
    .{ "crates/stamped", &.{"lib-stamped"} },
    .{ "crates/zdemo", &.{"lib-zdemo"} },
    .{ "crates/gdemo", &.{"lib-gdemo"} },
};

/// The command line of a run action, its program first.
fn argvOf(a: Allocator, r: record.Record) ![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.appendSlice(a, r.payload.run.exe);
    try argv.appendSlice(a, r.payload.run.arguments);
    return argv.items;
}

/// How one test binary is started, one fact a line, each path `plain`: what it runs under (the Postgres fixture, or nothing), the
/// `check` program, the options `check` starts it with, its environment sorted, and the binary.
fn startText(a: Allocator, fixture: []const []const u8, check: []const u8, start: []const []const u8, env: []const [2][]const u8, exe: []const u8) ![]const u8 {
    var text: std.ArrayList(u8) = .empty;
    for (fixture) |x| try text.print(a, "under {s}\n", .{try pkg.plain(a, x)});
    try text.print(a, "check {s}\n", .{try pkg.plain(a, check)});
    for (start) |x| try text.print(a, "option {s}\n", .{try pkg.plain(a, x)});
    var lines: std.ArrayList([]const u8) = .empty;
    for (env) |kv| try lines.append(a, try std.fmt.allocPrint(a, "env {s}={s}\n", .{ kv[0], try pkg.plain(a, kv[1]) }));
    std.mem.sort([]const u8, lines.items, {}, pkg.lessStr);
    for (lines.items) |l| try text.appendSlice(a, l);
    try text.print(a, "binary {s}\n", .{try pkg.plain(a, exe)});
    return text.items;
}

/// Where `word` is in `argv`, after its program: the first index of it that follows the `check` program, which is the word before it.
fn verbAt(argv: []const []const u8, word: []const u8) !usize {
    for (argv, 0..) |x, i| {
        if (i > 0 and std.mem.eql(u8, x, word) and std.mem.endsWith(u8, argv[i - 1], "/check")) return i;
    }
    std.debug.print("no `check {s}` in {any}\n", .{ word, argv });
    return error.TestExpectedCheck;
}

/// The test command of a derived `:test`: the directory it writes, and of each test, in the order of the command line, its name and how it
/// is started (`startText`).
const Command = struct { out: []const u8, names: []const []const u8, starts: []const []const u8, inputs: []const []const u8 };

/// The one `rust_test` action of `records` (a derived step's), read as `rust_tests --out DIR (--test NAME [FIXTURE...] CHECK run
/// [OPTION...] (--env K=V)... -- BINARY)...`; null when the step has none.
fn derivedCommand(a: Allocator, records: []const record.Record) !?Command {
    var found: ?record.Record = null;
    for (records) |r| if (std.mem.eql(u8, r.category, "rust_test")) {
        if (found != null) return error.TestExpectedOneTestCommand;
        found = r;
    };
    const r = found orelse return null;
    const argv = try argvOf(a, r);
    try t.expectEqualStrings("{rust_tests}/rust_tests", try pkg.plain(a, argv[0]));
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
    return .{ .out = argv[2], .names = names.items, .starts = starts.items, .inputs = try inputsOf(a, &.{r}) };
}

/// The inputs of `rs`, each once, `plain`, sorted.
fn inputsOf(a: Allocator, rs: []const record.Record) ![]const []const u8 {
    var set: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (rs) |r| for (r.inputs) |in| try set.put(a, try pkg.plain(a, pkg.inputPath(in)), {});
    const keys = try a.dupe([]const u8, set.keys());
    std.mem.sort([]const u8, keys, {}, pkg.lessStr);
    return keys;
}

/// The table form's `:table_test` of `path`: the compile actions of every unit it builds (into `compiles`), and its `test_run` actions,
/// one per test, each read as `[FIXTURE...] CHECK marker --out MARKER --capture --stamp-log [OPTION...] -- BINARY` with its environment.
fn tableTests(a: Allocator, f: *kit.Fixture, path: []const u8, compiles: *std.StringArrayHashMapUnmanaged([]const u8)) !struct { starts: []const []const u8, inputs: []const []const u8 } {
    const label = try std.fmt.allocPrint(a, "//{s}:table_test", .{path});
    const d = f.analyse(label) catch |e| {
        std.debug.print("{s}: {s}{s}\n", .{ label, f.failure.message, f.graph.message });
        return e;
    };
    var runs: std.ArrayList(record.Record) = .empty;
    var seen: std.AutoHashMapUnmanaged(*const config.configured.Node, void) = .empty;
    var todo: std.ArrayList(*const config.configured.Node) = .empty;
    try todo.append(a, d.node);
    while (todo.pop()) |n| {
        if ((try seen.getOrPut(a, n)).found_existing) continue;
        for (f.done.items) |x| if (x.node == n) {
            try pkg.compilesOf(a, x.actions.records, compiles);
            for (x.actions.records) |r| if (std.mem.eql(u8, r.category, "rust_test")) try runs.append(a, r);
        };
        try todo.appendSlice(a, n.deps);
    }
    var starts: std.ArrayList([]const u8) = .empty;
    for (runs.items) |r| {
        const argv = try argvOf(a, r);
        const k = try verbAt(argv, "marker");
        try t.expectEqualStrings("--out", argv[k + 1]);
        try t.expectEqualStrings("--capture", argv[k + 3]);
        try t.expectEqualStrings("--stamp-log", argv[k + 4]);
        try t.expectEqualStrings("--", argv[argv.len - 2]);
        var env: std.ArrayList([2][]const u8) = .empty;
        for (r.payload.run.env) |p| try env.append(a, .{ p.key, p.value });
        try starts.append(a, try startText(a, argv[0 .. k - 1], argv[k - 1], argv[k + 5 .. argv.len - 2], env.items, argv[argv.len - 1]));
    }
    return .{ .starts = starts.items, .inputs = try inputsOf(a, runs.items) };
}

fn sortedCopy(a: Allocator, xs: []const []const u8) ![]const []const u8 {
    const c = try a.dupe([]const u8, xs);
    std.mem.sort([]const u8, c, {}, pkg.lessStr);
    return c;
}

fn expectSameLines(what: []const u8, kind: []const u8, got: []const []const u8, want: []const []const u8) !void {
    var i: usize = 0;
    while (i < @max(got.len, want.len)) : (i += 1) {
        const g = if (i < got.len) got[i] else "(none)\n";
        const w = if (i < want.len) want[i] else "(none)\n";
        if (!std.mem.eql(u8, g, w)) {
            std.debug.print("{s}: {s} {d} differs:\nderived:\n{s}\ntable:\n{s}\n", .{ what, kind, i, g, w });
            return error.TestExpectedEqual;
        }
    }
}

/// Holds `:test` of each member of `ex` to the table form's (see the file comment); returns how many test binaries were compared.
fn expectTests(ex: pkg.Example) !usize {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try pkg.exampleFixture(a, &f, ex);
    defer f.deinit();
    var compared: usize = 0;
    for (ex.members) |m| {
        const what = try std.fmt.allocPrint(a, "{s} //{s}:test", .{ ex.cell, m.path });
        const got = try pkg.derived(&f, try std.fmt.allocPrint(a, "//{s}:test", .{m.path}));
        var derived_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        try pkg.compilesOf(a, got.records, &derived_compiles);
        try pkg.withoutExtraInputs(a, what, m, &derived_compiles);
        var table_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        const table = try tableTests(a, &f, m.path, &table_compiles);
        try pkg.expectSameCompiles(a, what, derived_compiles, table_compiles);
        // Every member of the examples has a test: one command, the step's own directory its output.
        const cmd = (try derivedCommand(a, got.records)) orelse {
            std.debug.print("{s}: no test command\n", .{what});
            return error.TestExpectedTestCommand;
        };
        try t.expectEqualStrings("{test}/test", try pkg.plain(a, cmd.out));
        const names = for (want_names) |w| {
            if (std.mem.eql(u8, w[0], m.path)) break w[1];
        } else return error.TestNoNamesForTheMember;
        try t.expectEqual(names.len, cmd.names.len);
        for (names, cmd.names) |w, g| try t.expectEqualStrings(w, g);
        try expectSameLines(what, "the start of test binary", try sortedCopy(a, cmd.starts), try sortedCopy(a, table.starts));
        // The command's inputs are the table form's runs' and the command's own program; a source of the line's `extra_srcs` that names a
        // target is one more input of the derived form, as of its compiles (cargo_package_test.zig, `Member`).
        var inputs: std.ArrayList([]const u8) = .empty;
        for (cmd.inputs) |in| {
            if (std.mem.eql(u8, in, "{rust_tests}/rust_tests")) continue;
            for (m.extra_inputs) |x| {
                if (std.mem.eql(u8, in, x)) break;
            } else try inputs.append(a, in);
        }
        try expectSameLines(what, "input", inputs.items, table.inputs);
        compared += cmd.names.len;
    }
    return compared;
}

test "cargo_package derived: :test of every member of examples/crates compiles the table form's test units and runs every test binary in one command, each named and started as the table form's test_run starts it (defect: a binary left out, named otherwise, or run with other options, environment, fixture or inputs)" {
    // 19 test units in the table (`grep -c '"mode": "test"'` of examples/crates/buildrules.lock.bzl).
    try t.expectEqual(@as(usize, 19), try expectTests(pkg.crates));
}

test "cargo_package derived: :test of the member of examples/gitcrates runs its library's test binary (defect: a member whose dependencies are a git commit's packages has no test)" {
    try t.expectEqual(@as(usize, 1), try expectTests(pkg.gitcrates));
}


test "cargo_package derived: :test runs only the member's test units, named <kind>-<target name> and in the order of the names, each binary compiled as <unit>__bin with its run's data (defect: a built unit run as a test, two tests under one name, or the run's files missing)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try pkg.smallFixture(a, &f, .{});
    defer f.deinit();
    const records = (try pkg.derived(&f, "//crates/a:test")).records;
    const cmd = (try derivedCommand(a, records)).?;
    // units.json lists the integration test first, and the library among the roots: the library's test and the integration test are run,
    // both of the target `a`, told apart by their kind.
    try t.expectEqual(@as(usize, 2), cmd.names.len);
    try t.expectEqualStrings("lib-a", cmd.names[0]);
    try t.expectEqualStrings("test-a", cmd.names[1]);
    try t.expect(std.mem.endsWith(u8, cmd.starts[0], "binary {a-0.1.0_dddddddddd__bin}/a-0.1.0_dddddddddd__bin_bin/a\n"));
    try t.expect(std.mem.endsWith(u8, cmd.starts[1], "binary {a-0.1.0_eeeeeeeeee__bin}/a-0.1.0_eeeeeeeeee__bin_bin/a\n"));
    try t.expect(std.mem.indexOf(u8, cmd.starts[0], "check {check}/check\noption --tmpdir-link-in\noption /tmp\n") != null);
    try t.expect(std.mem.indexOf(u8, cmd.starts[1], "env CARGO_TARGET_TMPDIR=cargo_target_tmp/eeeeeeeeee\n") != null);
    try t.expect(std.mem.indexOf(u8, cmd.starts[0], "under ") == null);
    var compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    try pkg.compilesOf(a, records, &compiles);
    try t.expect(compiles.contains("rustc a-0.1.0_dddddddddd__bin"));
    try t.expect(compiles.contains("rustc a-0.1.0_eeeeeeeeee__bin"));
    // The library itself is built as the integration test's dependency, not run.
    try t.expect(compiles.contains("rustc a-0.1.0_aaaaaaaaaa"));
    // The run reads the member's sources and tests, not its manifest.
    for ([_][]const u8{ "crates/a/src/lib.rs", "crates/a/tests/a.rs" }) |x| {
        for (cmd.inputs) |in| {
            if (std.mem.eql(u8, in, x)) break;
        } else {
            std.debug.print("the test command lacks the input {s}: {any}\n", .{ x, cmd.inputs });
            return error.TestExpectedInput;
        }
    }
    for (cmd.inputs) |in| try t.expect(!std.mem.endsWith(u8, in, "Cargo.toml"));
}

test "cargo_package derived: :test of a member with no test binary is an empty directory and runs nothing (defect: a command with no test, which rust_tests refuses, or a failure)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try pkg.smallFixture(a, &f, .{});
    defer f.deinit();
    const records = (try pkg.derived(&f, "//crates/b:test")).records;
    try t.expect((try derivedCommand(a, records)) == null);
    var compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    try pkg.compilesOf(a, records, &compiles);
    try t.expectEqual(@as(usize, 0), compiles.count());
    var dirs: usize = 0;
    for (records) |r| if (r.payload == .symlinked_dir) {
        try t.expectEqual(@as(usize, 0), r.payload.symlinked_dir.entries.len);
        dirs += 1;
    };
    try t.expectEqual(@as(usize, 1), dirs);
}

test "cargo_package derived: a member whose row declares postgres runs each test binary under pg_run, its URL in the variable the row names (defect: the fixture left out, or the URL in another variable)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try pkg.smallFixture(a, &f, .{ .postgres = ", \"postgres\": {\"url_env\": \"A_URL\"}" });
    defer f.deinit();
    const records = (try pkg.derived(&f, "//crates/a:test")).records;
    const cmd = (try derivedCommand(a, records)).?;
    try t.expectEqual(@as(usize, 2), cmd.starts.len);
    for (cmd.starts) |s| try t.expect(std.mem.startsWith(u8, s, "under {pg_run}/pg_run\nunder --prefix\nunder {prefix}/prefix\nunder --url-env\nunder A_URL\nunder --\ncheck {check}/check\n"));
}

test "cargo_package derived: a test unit units.json refuses fails :test, naming it, and not :lib, which does not need it (defect: the test built, or the library failed)" {
    const s: pkg.Small = .{ .refused = "{\"a-0.1.0:eeeeeeeeee\": \"crate type cdylib not in v0\"}" };
    try pkg.expectStepRefused(s, "//crates/a:test", "fail: root//crates/a:test: needs the unit a-0.1.0:eeeeeeeeee, which units.json refuses: crate type cdylib not in v0");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try pkg.smallFixture(arena.allocator(), &f, s);
    defer f.deinit();
    _ = try pkg.derived(&f, "//crates/a:lib");
}
