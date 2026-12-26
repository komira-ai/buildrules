//! `:coverage`, `:coverage_floor` and the named actions in the derived form of `cargo_package` (rules/rust/derived.bzl;
//! docs/design/cargo-units.md, question 5 (a), and section 5, task 8c).
//!
//! Over the example workspaces of cargo_package_test.zig, every member's `:coverage` asks for the units the table form's `:coverage`
//! builds, each with the table form's actions (the coverage twins `<unit>_cov` among them), runs each test as the table form's `cov_run`
//! runs it, and reads the profiles with the table form's rust_cov action; its `:coverage_floor` is the table form's check, held to the
//! same floor file, of the derived `:coverage`. The floor check of a member under its floor is run, as the build runs it, and fails. The
//! small workspace written in cargo_package_test.zig holds the rest: which units are instrumented, each member's `coverage_branches`, the
//! order of the runs, a member with no test, the Postgres fixture, the refusals of the step, and the actions of the line.

const std = @import("std");
const Allocator = std.mem.Allocator;
const actions = @import("actions");
const config = @import("config");
const kit = @import("kit_test.zig");
const pkg = @import("cargo_package_test.zig");
const record = actions.record;
const t = std.testing;

/// The categories of the actions that measure: the run of an instrumented test, the coverage of a member, and its floor check.
const measures = [_][]const u8{ "rust_cov_test", "rust_coverage", "zig_cov_floor" };

/// One action as text, one fact a line, each path `plain`: its program and arguments, its environment, its inputs sorted, its outputs.
fn actionText(a: Allocator, r: record.Record) ![]const u8 {
    const x = r.payload.run;
    var text: std.ArrayList(u8) = .empty;
    for (x.exe) |s| try text.print(a, "exe {s}\n", .{try pkg.plain(a, s)});
    for (x.arguments) |s| try text.print(a, "arg {s}\n", .{try pkg.plain(a, s)});
    for (x.env) |p| try text.print(a, "env {s}={s}\n", .{ p.key, try pkg.plain(a, p.value) });
    var ins: std.ArrayList([]const u8) = .empty;
    for (r.inputs) |in| try ins.append(a, try pkg.plain(a, pkg.inputPath(in)));
    std.mem.sort([]const u8, ins.items, {}, pkg.lessStr);
    for (ins.items) |in| try text.print(a, "in {s}\n", .{in});
    for (r.outputs) |o| try text.print(a, "out {s}\n", .{try pkg.plain(a, o.path)});
    return text.items;
}

/// Adds to `into` each action of `records` in `measures`, by `<category> <identifier>`. With `table`, each name `table_coverage...` (the
/// table form's targets of cargo_table_form_test.zig) is written as the derived form names it, `coverage...`.
fn addMeasures(a: Allocator, records: []const record.Record, table: bool, into: *std.StringArrayHashMapUnmanaged([]const u8)) !void {
    for (records) |r| {
        for (measures) |c| {
            if (std.mem.eql(u8, c, r.category)) break;
        } else continue;
        var key = try std.fmt.allocPrint(a, "{s} {s}", .{ r.category, r.identifier.? });
        var text = try actionText(a, r);
        if (table) {
            key = try std.mem.replaceOwned(u8, a, key, "table_coverage", "coverage");
            text = try std.mem.replaceOwned(u8, a, text, "table_coverage", "coverage");
        }
        if (into.get(key)) |was| {
            try t.expectEqualStrings(was, text);
        } else try into.put(a, key, text);
    }
}

/// `into` (the derived form's measures of member `m`) without the sources of `m`'s line that name a target (cargo_package_test.zig,
/// `Member.extra_inputs`), which the table form here is declared without: as inputs, and as the `--extra` of the coverage action.
fn withoutExtraMeasures(a: Allocator, m: pkg.Member, into: *std.StringArrayHashMapUnmanaged([]const u8)) !void {
    for (into.values()) |*v| for (m.extra_inputs) |p| {
        v.* = try std.mem.replaceOwned(u8, a, v.*, try std.fmt.allocPrint(a, "arg --extra\narg {s}\n", .{p}), "");
        v.* = try std.mem.replaceOwned(u8, a, v.*, try std.fmt.allocPrint(a, "in {s}\n", .{p}), "");
    };
}

/// The compile and measuring actions of every target `label` depends on, at any depth, itself included.
fn reached(a: Allocator, f: *kit.Fixture, label: []const u8, compiles: *std.StringArrayHashMapUnmanaged([]const u8), ms: *std.StringArrayHashMapUnmanaged([]const u8)) !void {
    const d = f.analyse(label) catch |e| {
        std.debug.print("{s}: {s}{s}\n", .{ label, f.failure.message, f.graph.message });
        return e;
    };
    var seen: std.AutoHashMapUnmanaged(*const config.configured.Node, void) = .empty;
    var todo: std.ArrayList(*const config.configured.Node) = .empty;
    try todo.append(a, d.node);
    while (todo.pop()) |n| {
        if ((try seen.getOrPut(a, n)).found_existing) continue;
        for (f.done.items) |x| if (x.node == n) {
            try pkg.compilesOf(a, x.actions.records, compiles);
            try addMeasures(a, x.actions.records, true, ms);
        };
        try todo.appendSlice(a, n.deps);
    }
}

/// Whether the target `label` is declared: the analysis of one that is not is refused.
fn declared(f: *kit.Fixture, label: []const u8) !bool {
    _ = f.analyse(label) catch |e| switch (e) {
        error.Refused => return false,
        else => return e,
    };
    return true;
}

/// What holding `:coverage` and `:coverage_floor` of every member of an example to the table form saw.
const Seen = struct { runs: usize = 0, floors: usize = 0, compiles: usize = 0 };

/// Holds `:coverage` and `:coverage_floor` of each member of `ex` to the table form's (see the file comment).
fn expectCoverage(ex: pkg.Example) !Seen {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try pkg.exampleFixture(a, &f, ex);
    defer f.deinit();
    var seen: Seen = .{};
    for (ex.members) |m| {
        const what = try std.fmt.allocPrint(a, "{s} //{s}:coverage", .{ ex.cell, m.path });
        const got = try pkg.derived(&f, try std.fmt.allocPrint(a, "//{s}:coverage", .{m.path}));
        var derived_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        var derived_measures: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        try pkg.compilesOf(a, got.records, &derived_compiles);
        try pkg.withoutExtraInputs(a, what, m, &derived_compiles);
        try addMeasures(a, got.records, false, &derived_measures);
        var table_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        var table_measures: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        try reached(a, &f, try std.fmt.allocPrint(a, "//{s}:table_coverage", .{m.path}), &table_compiles, &table_measures);
        // A member has `:coverage_floor` in the derived form exactly when it has one in the table form: with a coverage_floor.txt.
        const floor = try std.fmt.allocPrint(a, "//{s}:coverage_floor", .{m.path});
        const has_floor = try declared(&f, floor);
        try t.expectEqual(try declared(&f, try std.fmt.allocPrint(a, "//{s}:table_coverage_floor", .{m.path})), has_floor);
        if (has_floor) {
            try addMeasures(a, (try f.analyse(floor)).actions.records, false, &derived_measures);
            try addMeasures(a, (try f.analyse(try std.fmt.allocPrint(a, "//{s}:table_coverage_floor", .{m.path}))).actions.records, true, &table_measures);
            seen.floors += 1;
        }
        try withoutExtraMeasures(a, m, &derived_measures);
        try pkg.expectSameCompiles(a, what, derived_compiles, table_compiles);
        try pkg.expectSameCompiles(a, what, derived_measures, table_measures);
        for (derived_measures.keys()) |k| {
            if (std.mem.startsWith(u8, k, "rust_cov_test ")) seen.runs += 1;
        }
        try t.expect(derived_measures.contains("rust_coverage coverage"));
        seen.compiles += derived_compiles.count();
    }
    return seen;
}

test "cargo_package derived: :coverage of every member of examples/crates builds and runs the table form's coverage twins and reads them with the table form's action, and :coverage_floor is the table form's check of it (defect: a twin, a flag, a run, a profile, an object or the floor not the table form's)" {
    const seen = try expectCoverage(pkg.crates);
    // 19 test units in the table (`grep -c '"mode": "test"'` of examples/crates/buildrules.lock.bzl), each run once; every member but
    // crates/protos has a coverage_floor.txt (`find examples/crates -name coverage_floor.txt`).
    try t.expectEqual(@as(usize, 19), seen.runs);
    try t.expectEqual(@as(usize, 9), seen.floors);
    try t.expect(seen.compiles > 0);
}

test "cargo_package derived: :coverage and :coverage_floor of the member of examples/gitcrates are the table form's (defect: a member whose dependencies are a git commit's packages measured otherwise)" {
    const seen = try expectCoverage(pkg.gitcrates);
    try t.expectEqual(@as(usize, 1), seen.runs);
    try t.expectEqual(@as(usize, 1), seen.floors);
}

/// The command line of a run action, its program first, each word `plain`.
fn argvOf(a: Allocator, r: record.Record) ![]const []const u8 {
    var argv: std.ArrayList([]const u8) = .empty;
    for (r.payload.run.exe) |s| try argv.append(a, try pkg.plain(a, s));
    for (r.payload.run.arguments) |s| try argv.append(a, try pkg.plain(a, s));
    return argv.items;
}

/// The one action of `category` among `records`.
fn only(records: []const record.Record, category: []const u8) !record.Record {
    var found: ?record.Record = null;
    for (records) |r| if (std.mem.eql(u8, r.category, category)) {
        if (found != null) return error.TestExpectedOneAction;
        found = r;
    };
    return found orelse error.TestExpectedAnAction;
}

fn expectArgv(want: []const []const u8, got: []const []const u8) !void {
    for (0..@max(want.len, got.len)) |i| {
        const w = if (i < want.len) want[i] else "(none)";
        const g = if (i < got.len) got[i] else "(none)";
        if (!std.mem.eql(u8, w, g)) {
            std.debug.print("word {d}: want `{s}`, got `{s}`\nall: {any}\n", .{ i, w, g, got });
            return error.TestExpectedEqual;
        }
    }
}

test "cargo_package derived: the floor check of a member under its floor, run as the build runs it, fails naming each figure that fell, and passes at the floor (defect: :coverage_floor not held to :coverage, or to another floor)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try pkg.exampleFixture(a, &f, pkg.crates);
    defer f.deinit();
    // covdemo's tests are written not to reach its floor (examples/crates/crates/covdemo/coverage_floor.txt): its `:coverage` measures 18/21
    // lines and 4/6 branch arms (ci/negative.bzl, COVERAGE_REDS).
    const check = try only((try f.analyse("//crates/covdemo:coverage_floor")).actions.records, "zig_cov_floor");
    const argv = try argvOf(a, check);
    try expectArgv(&.{ "{cov_floor}/cov_floor", "--coverage", "{coverage}/coverage.txt", "--floor", "crates/covdemo/coverage_floor.txt", "--label", "crates/covdemo", "--out", "{coverage_floor}/coverage_floor.txt" }, argv);

    // The command, with the built cov_floor for its program, what `:coverage` wrote for its coverage and the member's floor file of the tree.
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(a, ".");
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const run_argv = [_][]const u8{
        try std.fs.path.join(a, &.{ work, "cov_floor" }),
        argv[1], try std.fs.path.join(a, &.{ dir, "coverage.txt" }),
        argv[3], try std.fs.path.join(a, &.{ work, "crates", argv[4] }),
        argv[5], argv[6],
        argv[7], try std.fs.path.join(a, &.{ dir, "out.txt" }),
    };
    inline for (.{
        .{ "total 18/21 85.71%\nbranches total 4/6 66.66%\n", 1, "cov_floor: crates/covdemo: line coverage is 85.71% (18/21), below its floor 99.00%: coverage fell\ncov_floor: crates/covdemo: branch coverage is 66.66% (4/6), below its floor 99.00%: coverage fell\n", "" },
        .{ "total 21/21 100.00%\nbranches total 3/6 50.00%\n", 1, "cov_floor: crates/covdemo: branch coverage is 50.00% (3/6), below its floor 99.00%: coverage fell\n", "" },
        .{ "total 99/100 99.00%\nbranches total 99/100 99.00%\n", 0, "", "crates/covdemo lines 99.00% (99/100); 0 more to 99%\ncrates/covdemo branches 99.00% (99/100); 0 more to 99%\n" },
    }) |c| {
        try tmp.dir.writeFile(.{ .sub_path = "coverage.txt", .data = c[0] });
        tmp.dir.deleteFile("out.txt") catch {};
        const r = try std.process.Child.run(.{ .allocator = a, .argv = &run_argv });
        try t.expectEqualStrings(c[2], r.stderr);
        try t.expectEqual(std.process.Child.Term{ .Exited = c[1] }, r.term);
        if (c[3].len == 0) {
            try t.expectError(error.FileNotFound, tmp.dir.access("out.txt", .{}));
        } else try t.expectEqualStrings(c[3], try tmp.dir.readFileAlloc(a, "out.txt", 1 << 16));
    }
}

// ---- the small workspace ---------------------------------------------------------------------------------------------

/// The records of the step of `label` in the small workspace of `s`.
fn smallRecords(a: Allocator, s: pkg.Small, label: []const u8) ![]const record.Record {
    var f: kit.Fixture = undefined;
    try pkg.smallFixture(a, &f, s);
    defer f.deinit();
    return (try pkg.derived(&f, label)).records;
}

/// The compile actions of `records`, by `<category> <identifier>`.
fn compilesIn(a: Allocator, records: []const record.Record) !std.StringArrayHashMapUnmanaged([]const u8) {
    var m: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    try pkg.compilesOf(a, records, &m);
    return m;
}

fn has(text: []const u8, part: []const u8) bool {
    return std.mem.indexOf(u8, text, part) != null;
}

/// The small workspace with `b`'s line built without branch counters.
const lines_only_b: pkg.Small = .{ .b_args = "extra_srcs = [\"data/b.txt\"], coverage_branches = False, " };

test "cargo_package derived: :coverage instruments each test and each member unit on the target it links, each with its own member's coverage_branches, and leaves registry crates and build scripts the plain build's (defect: a unit built twice, a twin uninstrumented, or another member's setting)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try compilesIn(a, try smallRecords(a, lines_only_b, "//crates/a:coverage"));
    const instrument = "arg -C\narg instrument-coverage\n";
    const branches = "arg -Z\narg coverage-options=branch\n";
    // a's tests and library, its own: with branch counters.
    for ([_][]const u8{ "rustc a-0.1.0_aaaaaaaaaa_cov", "rustc a-0.1.0_dddddddddd_cov__bin", "rustc a-0.1.0_eeeeeeeeee_cov__bin" }) |k| {
        const x = got.get(k) orelse {
            std.debug.print("no `{s}` in {any}\n", .{ k, got.keys() });
            return error.TestExpectedTwin;
        };
        try t.expect(has(x, instrument) and has(x, branches));
    }
    // b's library, which a's test links: b's line says lines only, and its extra source is an input.
    const b = got.get("rustc b-0.1.0_bbbbbbbbbb_cov").?;
    try t.expect(has(b, instrument) and !has(b, branches) and has(b, "in crates/b/data/b.txt\n"));
    // The test links the twins, not the plain units, which are not built.
    try t.expect(has(got.get("rustc a-0.1.0_dddddddddd_cov__bin").?, "{b-0.1.0_bbbbbbbbbb_cov}/"));
    try t.expect(!got.contains("rustc a-0.1.0_aaaaaaaaaa") and !got.contains("rustc b-0.1.0_bbbbbbbbbb"));
    try t.expect(!got.contains("rustc a-0.1.0_dddddddddd__bin"));
    // The registry crate and its build script are the plain build's.
    try t.expect(!has(got.get("rustc reg-0.1.0_1111111111").?, instrument));
    try t.expect(got.contains("build_script reg-0.1.0_3333333333"));
    try t.expect(!got.contains("rustc reg-0.1.0_1111111111_cov"));
}

test "cargo_package derived: :coverage runs each test once as cov_run and reads every run's profiles and programs, in the order of units.json's roots, against the member's Cargo.toml (defect: a run left out, the runs reordered, or another package measured)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const records = try smallRecords(a, .{}, "//crates/a:coverage");
    var runs: std.ArrayList([]const u8) = .empty;
    for (records) |r| if (std.mem.eql(u8, r.category, "rust_cov_test")) try runs.append(a, r.identifier.?);
    std.mem.sort([]const u8, runs.items, {}, pkg.lessStr);
    try t.expectEqual(@as(usize, 2), runs.items.len);
    try t.expectEqualStrings("a-0.1.0_dddddddddd_cov", runs.items[0]);
    try t.expectEqualStrings("a-0.1.0_eeeeeeeeee_cov", runs.items[1]);
    const bin = "{llvm_tools_1_95_0}/llvm_tools_1_95_0/lib/rustlib/x86_64-unknown-linux-gnu/bin/";
    try expectArgv(&.{
        "{rust_cov}/rust_cov",
        "--profdata", bin ++ "llvm-profdata",
        "--llvm-cov", bin ++ "llvm-cov",
        "--package", "crates/a",
        "--out", "{coverage}/coverage.txt",
        "--lcov", "{coverage}/coverage.lcov",
        "--branches", "yes",
        // units.json lists the integration test first.
        "--profiles", "{a-0.1.0_eeeeeeeeee_cov}/a-0.1.0_eeeeeeeeee_cov.profiles",
        "--object", "{a-0.1.0_eeeeeeeeee_cov__bin}/a-0.1.0_eeeeeeeeee_cov__bin_bin/a",
        "--profiles", "{a-0.1.0_dddddddddd_cov}/a-0.1.0_dddddddddd_cov.profiles",
        "--object", "{a-0.1.0_dddddddddd_cov__bin}/a-0.1.0_dddddddddd_cov__bin_bin/a",
    }, try argvOf(a, try only(records, "rust_coverage")));
}

test "cargo_package derived: :coverage of a member with no test reads no profile, and is that member's own sources, extra sources and coverage_branches (defect: a failure, or another member's setting)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const records = try smallRecords(a, lines_only_b, "//crates/b:coverage");
    try t.expectEqual(@as(usize, 0), (try compilesIn(a, records)).count());
    const bin = "{llvm_tools_1_95_0}/llvm_tools_1_95_0/lib/rustlib/x86_64-unknown-linux-gnu/bin/";
    try expectArgv(&.{
        "{rust_cov}/rust_cov",
        "--profdata", bin ++ "llvm-profdata",
        "--llvm-cov", bin ++ "llvm-cov",
        "--package", "crates/b",
        "--out", "{coverage}/coverage.txt",
        "--lcov", "{coverage}/coverage.lcov",
        "--branches", "no",
        "--extra", "crates/b/data/b.txt",
    }, try argvOf(a, try only(records, "rust_coverage")));
}

test "cargo_package derived: a member whose row declares postgres runs each instrumented test under pg_run, its URL in the variable the row names (defect: the fixture left out of a coverage run)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const records = try smallRecords(a, .{ .postgres = ", \"postgres\": {\"url_env\": \"A_URL\"}" }, "//crates/a:coverage");
    var n: usize = 0;
    for (records) |r| if (std.mem.eql(u8, r.category, "rust_cov_test")) {
        const argv = try argvOf(a, r);
        try expectArgv(&.{ "{pg_run}/pg_run", "--prefix", "{prefix}/prefix", "--url-env", "A_URL", "--", "{check}/check", "marker" }, argv[0..8]);
        n += 1;
    };
    try t.expectEqual(@as(usize, 2), n);
}

test "cargo_package derived: :coverage refuses, by name, a Rust release without pinned llvm-tools (and :lib of it builds), a test unit units.json refuses, and a member :cargo_members does not list (defect: a silent other answer)" {
    try pkg.expectStepRefused(.{ .rustc = "1.85.0" }, "//crates/a:coverage", "fail: root//crates/a:coverage: coverage needs the llvm-tools component (llvm-profdata, llvm-cov) of rustc 1.85.0, which rules/rust/pins.bzl does not pin");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    _ = try smallRecords(arena.allocator(), .{ .rustc = "1.85.0" }, "//crates/a:lib");
    try pkg.expectStepRefused(.{ .refused = "{\"a-0.1.0:eeeeeeeeee\": \"crate type cdylib not in v0\"}" }, "//crates/a:coverage", "fail: root//crates/a:coverage: needs the unit a-0.1.0:eeeeeeeeee, which units.json refuses: crate type cdylib not in v0");
    try pkg.expectStepRefused(.{ .members = "[\"crates/a\"]" }, "//crates/b:coverage", "fail: root//crates/b:coverage: the member crates/b is not one the workspace's :cargo_members lists (cargo_workspace's `members`)");
}

/// A floor file for `a`.
const a_floor = [_][2][]const u8{.{ "crates/a/coverage_floor.txt", "lines 99.00\n" }};

test "cargo_package derived: a member with a coverage_floor.txt has :coverage_floor, cov_floor holding its :coverage to that file, and a member without has none (defect: no floor, a floor of another coverage, or a target with no file)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try pkg.smallFixture(a, &f, .{ .a_files = &a_floor });
    defer f.deinit();
    const check = try only((try f.analyse("//crates/a:coverage_floor")).actions.records, "zig_cov_floor");
    try expectArgv(&.{ "{cov_floor}/cov_floor", "--coverage", "{coverage}/coverage.txt", "--floor", "crates/a/coverage_floor.txt", "--label", "crates/a", "--out", "{coverage_floor}/coverage_floor.txt" }, try argvOf(a, check));
    try t.expect(!try declared(&f, "//crates/b:coverage_floor"));
}

/// The labels of the targets `label` depends on, sorted, and its default outputs, `plain`.
fn actionOf(a: Allocator, s: pkg.Small, label: []const u8) !struct { deps: []const []const u8, outputs: []const u8 } {
    var f: kit.Fixture = undefined;
    try pkg.smallFixture(a, &f, s);
    defer f.deinit();
    const d = f.analyse(label) catch |e| {
        std.debug.print("{s}: {s}{s}\n", .{ label, f.failure.message, f.graph.message });
        return e;
    };
    var deps: std.ArrayList([]const u8) = .empty;
    for (d.node.deps) |n| {
        const l = n.label.label;
        try deps.append(a, try std.fmt.allocPrint(a, "{s}//{s}:{s}", .{ l.cell, l.package, l.name }));
    }
    std.mem.sort([]const u8, deps.items, {}, pkg.lessStr);
    var out: std.Io.Writer.Allocating = .init(a);
    for (d.collection.providers) |p| {
        if (!std.mem.eql(u8, p.provider.name orelse "", "DefaultInfo")) continue;
        // The value of its field `default_outputs`, by name.
        for (p.provider.fields, p.values) |field, v| {
            if (std.mem.eql(u8, field.name, "default_outputs")) try @import("starlark_eval").value.writeRepr(&out.writer, v, 0);
        }
    }
    return .{ .deps = deps.items, .outputs = try pkg.plain(a, out.written()) };
}

test "cargo_package derived: a named action of the line builds the member targets it names and gives their outputs, one target per action (defect: an action that builds another target, or none)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s: pkg.Small = .{ .a_args = "actions = {\"ci\": [\"test\", \"coverage_floor\"], \"quick\": [\"lib\"]}, ", .a_files = &a_floor };
    const ci = try actionOf(a, s, "//crates/a:ci");
    try t.expectEqual(@as(usize, 2), ci.deps.len);
    try t.expectEqualStrings("root//crates/a:coverage_floor", ci.deps[0]);
    try t.expectEqualStrings("root//crates/a:test", ci.deps[1]);
    // An artifact's repr names the target it is bound to (engine/analysis/artifact.zig).
    try t.expect(has(ci.outputs, "bound to root//crates/a:test (") and has(ci.outputs, "coverage_floor.txt bound to root//crates/a:coverage_floor ("));
    const quick = try actionOf(a, s, "//crates/a:quick");
    try t.expectEqual(@as(usize, 1), quick.deps.len);
    try t.expectEqualStrings("root//crates/a:lib", quick.deps[0]);
    try t.expect(has(quick.outputs, "bound to root//crates/a:lib (") and !has(quick.outputs, "root//crates/a:test"));
}

/// Expects the build file of `a` in the small workspace of `s` to be refused, with `message` in the refusal.
fn expectLineRefused(s: pkg.Small, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try pkg.smallFixture(arena.allocator(), &f, s);
    defer f.deinit();
    try t.expectError(error.Refused, f.analyse("//crates/a:lib"));
    if (!has(f.graph.message, message)) {
        std.debug.print("want `{s}` in:\n{s}\n", .{ message, f.graph.message });
        return error.TestExpectedRefusal;
    }
}

test "cargo_package derived: an action that names what is not a target of the member, coverage_floor with no floor file among them, or that takes the name of a target, is refused by name when the build file is read (defect: a target that fails only when built, or a target replaced)" {
    try expectLineRefused(.{ .a_args = "actions = {\"ci\": [\"test\", \"doc\"]}, " }, "cargo_package: the action ci names doc, which is not a target of the member (an action builds some of: bin, coverage, debug, flycheck, fmt, lib, lint, release, test, typecheck)");
    try expectLineRefused(.{ .a_args = "actions = {\"ci\": [\"coverage_floor\"]}, " }, "cargo_package: the action ci names coverage_floor, which is not a target of the member (an action builds some of: bin, coverage, debug, flycheck, fmt, lib, lint, release, test, typecheck)");
    try expectLineRefused(.{ .a_args = "actions = {\"ci\": [\"doc\"]}, ", .a_files = &a_floor }, "cargo_package: the action ci names doc, which is not a target of the member (an action builds some of: bin, coverage, coverage_floor, debug, flycheck, fmt, lib, lint, release, test, typecheck)");
    for ([_][]const u8{ "fmt", "sources", "test" }) |name| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const args = try std.fmt.allocPrint(arena.allocator(), "actions = {{\"{s}\": [\"lib\"]}}, ", .{name});
        const message = try std.fmt.allocPrint(arena.allocator(), "cargo_package: the action {s} has the name of a target of the member; an action takes a name of its own (the member's targets: bin, coverage, debug, flycheck, fmt, lib, lint, release, test, typecheck)", .{name});
        try expectLineRefused(.{ .a_args = args }, message);
    }
}
