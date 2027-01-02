//! `:coverage` and `:coverage_floor` in the derived form of `cargo_package` (rules/rust/derived.bzl; docs/design/cargo-units.md, section 5,
//! task 8c) over the example workspaces of cargo_examples_test.zig. Every member's `:coverage` asks for the units the table form's
//! `:coverage` builds, each with the table form's actions (the coverage twins `<unit>_cov` among them), runs each test as the table form's
//! `cov_run` runs it, and reads the profiles with the table form's rust_cov action; its `:coverage_floor` is the table form's check, held
//! to the same floor file, of the derived `:coverage`. The floor check of a member under its floor is run, as the build runs it, and
//! fails. The rest of `:coverage`, and the named actions of the line, are engine/anon/cargo_coverage_step_test.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const actions = @import("actions");
const config = @import("config");
const cargo_kit = @import("cargo_kit");
const kit = cargo_kit.kit;
const examples = @import("cargo_examples_test.zig");
const record = actions.record;
const t = std.testing;

const expectArgv = cargo_kit.expectArgv;
const only = cargo_kit.only;
const plain = cargo_kit.plain;
const plainArgvOf = cargo_kit.plainArgvOf;

/// The table form of a member's coverage, as `cargo_package` (rules/rust/cargo.bzl, `_coverage`) declares it from the committed table,
/// with cargo.bzl's own functions (`cargo_unit`, `rust_coverage`, `instrumented`, `nested_members`, `zig_coverage_floor_rule`): the twin
/// `<unit>_cov` of each test of the member and of each of its units a test of any member links, `:table_coverage` over the runs of its
/// tests, and `:table_coverage_floor` when the member has a coverage_floor.txt.
const table_coverage_bzl =
    \\load("@buildrules//rules/core:platform.bzl", "LINUX_X86_64")
    \\load("@buildrules//rules/coverage:zig_cover.bzl", "zig_coverage_floor_rule")
    \\load("@buildrules//rules/rust:cargo_unit.bzl", "cargo_unit")
    \\load("@buildrules//rules/rust:coverage.bzl", "instrumented", "nested_members", "rust_coverage")
    \\load("@buildrules//rules/rust:select.bzl", "llvm_tools_for", "rust_version_for")
    \\load("@buildrules//rules/rust:unit_attrs.bzl", "NOT_SOURCES", "cargo_unit_attrs", "run_data_globs", "test_timeout", "unit_name")
    \\load("//:buildrules.lock.bzl", "MEMBERS", "PACKAGES", "RUSTC", "UNITS")
    \\
    \\def _closure(roots):
    \\    seen = {}
    \\    todo = list(roots)
    \\    for _ in range(100000):
    \\        if not todo:
    \\            break
    \\        k = todo.pop()
    \\        if k in seen:
    \\            continue
    \\        seen[k] = True
    \\        for _ext, d in UNITS[k]["deps"]:
    \\            todo.append(d)
    \\    return seen
    \\
    \\def _cov_label(did):
    \\    d = UNITS[did]
    \\    lab = ("//third_party/buildrules:" if d["source"] != "path" else "//" + d["path"] + ":") + unit_name(did)
    \\    return lab + "_cov" if instrumented(d) else lab
    \\
    \\def table_coverage(extra_srcs = [], stamp_env = {}, stamp_rustc_env = {}, coverage_branches = True):
    \\    here = native.package_name()
    \\    name = [n for n, row in PACKAGES.items() if row["path"] == here][0]
    \\    row = PACKAGES[name]
    \\    mine = {uid: u for uid, u in UNITS.items() if u["source"] == "path" and u["crate"] == name and u["mode"] != "doctest"}
    \\    tests = [r for r in MEMBERS[name]["test"]["roots"] if UNITS[r]["mode"] == "test"]
    \\    linked = _closure([r for m in MEMBERS.values() for r in m["test"]["roots"] if UNITS[r]["mode"] == "test"])
    \\    for uid, u in sorted(mine.items()):
    \\        if not ((instrumented(u) and uid in linked) or uid in tests):
    \\            continue
    \\        kw = cargo_unit_attrs(uid, u, UNITS, _cov_label, row = row, sources = lambda g: native.glob(g, exclude = NOT_SOURCES), rustc = RUSTC)
    \\        if extra_srcs:
    \\            kw["extra_srcs"] = list(extra_srcs)
    \\        if u["mode"] == "test":
    \\            kw["run_data"] = native.glob(run_data_globs(mine))
    \\            if row.get("postgres"):
    \\                kw["postgres_url_env"] = row["postgres"]["url_env"]
    \\            kw["timeout_seconds"] = test_timeout(row, u)
    \\        kw["coverage"] = True
    \\        if not coverage_branches:
    \\            kw["coverage_branches"] = False
    \\        cargo_unit(name = unit_name(uid) + "_cov", visibility = ["PUBLIC"], **kw)
    \\    rust_coverage(
    \\        name = "table_coverage",
    \\        anchor = "Cargo.toml",
    \\        runs = [":" + unit_name(r) + "_cov" for r in tests],
    \\        exclude = nested_members(PACKAGES, name),
    \\        extra = list(extra_srcs),
    \\        llvm_tools = llvm_tools_for(RUSTC),
    \\        rustc = rust_version_for(RUSTC),
    \\        branches = coverage_branches,
    \\    )
    \\    floor = native.glob(["coverage_floor.txt"])
    \\    if floor:
    \\        zig_coverage_floor_rule(name = "table_coverage_floor", coverage = ":table_coverage", floor = floor[0], exec_compatible_with = LINUX_X86_64)
    \\
;

const more: examples.More = .{ .files = &.{.{ "table_coverage.bzl", table_coverage_bzl }}, .load = .{ "//:table_coverage.bzl", "table_coverage" } };

/// The categories of the actions that measure: the run of an instrumented test, the coverage of a member, and its floor check.
const measures = [_][]const u8{ "rust_cov_test", "rust_coverage", "zig_cov_floor" };

/// One action as text, one fact a line, each path `plain`: its time limit when it has one, its program and arguments, its environment, its
/// inputs sorted, its outputs.
fn actionText(a: Allocator, r: record.Record) ![]const u8 {
    const x = r.payload.run;
    var text: std.ArrayList(u8) = .empty;
    if (x.timeout_seconds) |n| try text.print(a, "timeout_seconds {d}\n", .{n});
    for (x.exe) |s| try text.print(a, "exe {s}\n", .{try plain(a, s)});
    for (x.arguments) |s| try text.print(a, "arg {s}\n", .{try plain(a, s)});
    for (x.env) |p| try text.print(a, "env {s}={s}\n", .{ p.key, try plain(a, p.value) });
    var ins: std.ArrayList([]const u8) = .empty;
    for (r.inputs) |in| try ins.append(a, try plain(a, cargo_kit.inputPath(in)));
    std.mem.sort([]const u8, ins.items, {}, cargo_kit.lessStr);
    for (ins.items) |in| try text.print(a, "in {s}\n", .{in});
    for (r.outputs) |o| try text.print(a, "out {s}\n", .{try plain(a, o.path)});
    return text.items;
}

/// Adds to `into` each action of `records` in `measures`, by `<category> <identifier>`. With `table`, each name `table_coverage...` (the
/// table form's targets of `table_coverage_bzl`) is written as the derived form names it, `coverage...`.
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

/// `into` (the derived form's measures of member `m`) without the sources of `m`'s line that name a target (cargo_examples_test.zig,
/// `Member.extra_inputs`), which the table form here is declared without: as inputs, and as the `--extra` of the coverage action.
fn withoutExtraMeasures(a: Allocator, m: examples.Member, into: *std.StringArrayHashMapUnmanaged([]const u8)) !void {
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
            try cargo_kit.compilesOf(a, x.actions.records, compiles);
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
const Seen = struct { runs: usize = 0, floors: usize = 0, compiles: usize = 0, limited: usize = 0 };

/// Holds `:coverage` and `:coverage_floor` of each member of `ex` to the table form's (see the file comment).
fn expectCoverage(ex: examples.Example) !Seen {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try examples.exampleFixtureWith(a, &f, ex, more);
    defer f.deinit();
    var seen: Seen = .{};
    for (ex.members) |m| {
        const what = try std.fmt.allocPrint(a, "{s} //{s}:coverage", .{ ex.cell, m.path });
        const got = try cargo_kit.derived(&f, try std.fmt.allocPrint(a, "//{s}:coverage", .{m.path}));
        var derived_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        var derived_measures: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        try cargo_kit.compilesOf(a, got.records, &derived_compiles);
        try examples.withoutExtraInputs(a, what, m, &derived_compiles);
        try addMeasures(a, got.records, false, &derived_measures);
        var table_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        var table_measures: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        try reached(a, &f, try std.fmt.allocPrint(a, "//{s}:table_coverage", .{m.path}), &table_compiles, &table_measures);
        // A member has `:coverage_floor` in the derived form exactly when it has one in the table form: with a coverage_floor.txt.
        const floor = try std.fmt.allocPrint(a, "//{s}:coverage_floor", .{m.path});
        const table_floor = try std.fmt.allocPrint(a, "//{s}:table_coverage_floor", .{m.path});
        const has_floor = try declared(&f, floor);
        try t.expectEqual(try declared(&f, table_floor), has_floor);
        if (has_floor) {
            try addMeasures(a, (try f.analyse(floor)).actions.records, false, &derived_measures);
            try addMeasures(a, (try f.analyse(table_floor)).actions.records, true, &table_measures);
            seen.floors += 1;
        }
        try withoutExtraMeasures(a, m, &derived_measures);
        try examples.expectSameCompiles(a, what, derived_compiles, table_compiles);
        try examples.expectSameCompiles(a, what, derived_measures, table_measures);
        for (derived_measures.keys(), derived_measures.values()) |k, v| {
            if (!std.mem.startsWith(u8, k, "rust_cov_test ")) continue;
            seen.runs += 1;
            if (std.mem.startsWith(u8, v, "timeout_seconds ")) seen.limited += 1;
        }
        try t.expect(derived_measures.contains("rust_coverage coverage"));
        seen.compiles += derived_compiles.count();
    }
    return seen;
}

test "cargo_package derived: :coverage of every member of examples/crates builds and runs the table form's coverage twins and reads them with the table form's action, and :coverage_floor is the table form's check of it (defect: a twin, a flag, a run, a profile, an object or the floor not the table form's)" {
    const seen = try expectCoverage(examples.crates);
    // 19 test units in the table (`grep -c '"mode": "test"'` of examples/crates/buildrules.lock.bzl), each run once; every member but
    // crates/protos has a coverage_floor.txt (`find examples/crates -name coverage_floor.txt`).
    try t.expectEqual(@as(usize, 19), seen.runs);
    try t.expectEqual(@as(usize, 9), seen.floors);
    try t.expect(seen.compiles > 0);
    // Two coverage runs have a time limit, each the one its package names: pgdemo's library test and `row` (`test-timeouts = { pgdemo =
    // 600, row = 900 }`), held to the table form's with the rest of their action text.
    try t.expectEqual(@as(usize, 2), seen.limited);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try examples.exampleFixtureWith(arena.allocator(), &f, examples.crates, more);
    defer f.deinit();
    var n: usize = 0;
    for ((try cargo_kit.derived(&f, "//crates/pgdemo:coverage")).records) |r| if (std.mem.eql(u8, r.category, "rust_cov_test")) {
        const exe = r.payload.run.arguments[r.payload.run.arguments.len - 1];
        try t.expectEqual(@as(?u32, if (std.mem.endsWith(u8, exe, "/row")) 900 else 600), r.payload.run.timeout_seconds);
        n += 1;
    };
    try t.expectEqual(@as(usize, 2), n);
}

test "cargo_package derived: :coverage and :coverage_floor of the member of examples/gitcrates are the table form's (defect: a member whose dependencies are a git commit's packages measured otherwise)" {
    const seen = try expectCoverage(examples.gitcrates);
    try t.expectEqual(@as(usize, 1), seen.runs);
    try t.expectEqual(@as(usize, 1), seen.floors);
    try t.expectEqual(@as(usize, 0), seen.limited);
}

test "cargo_package derived: the floor check of a member under its floor, run as the build runs it, fails naming each figure that fell, and passes at the floor (defect: :coverage_floor not held to :coverage, or to another floor)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try examples.exampleFixtureWith(a, &f, examples.crates, .{});
    defer f.deinit();
    // covdemo's tests are written not to reach its floor (examples/crates/crates/covdemo/coverage_floor.txt): its `:coverage` measures 18/21
    // lines and 4/6 branch arms (ci/negative.bzl, COVERAGE_REDS).
    const check = try only((try f.analyse("//crates/covdemo:coverage_floor")).actions.records, "zig_cov_floor");
    const argv = try plainArgvOf(a, check);
    try expectArgv(&.{ "{cov_floor}/cov_floor", "--coverage", "{coverage}/coverage.txt", "--floor", "crates/covdemo/coverage_floor.txt", "--label", "crates/covdemo", "--out", "{coverage_floor}/coverage_floor.txt" }, argv);

    // The command, with the built cov_floor for its program, what `:coverage` wrote for its coverage and the member's floor file of the tree.
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realpathAlloc(a, ".");
    const work = try cargo_kit.work(a);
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
