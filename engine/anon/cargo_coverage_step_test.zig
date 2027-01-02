//! `:coverage`, `:coverage_floor` and the named actions in the derived form of `cargo_package` (rules/rust/derived.bzl;
//! docs/design/cargo-units.md, question 5 (a), and section 5, task 8c), over the small workspace of cargo_package_test.zig: which units
//! are instrumented, each member's `coverage_branches`, the order of the runs, a member with no test, the Postgres fixture, the refusals
//! of the step, the floor target, and the actions of the line. engine/anon/examples/cargo_coverage_examples_test.zig holds `:coverage`
//! and `:coverage_floor` of the example workspaces to the table form's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const actions = @import("actions");
const cargo_kit = @import("cargo_kit_test.zig");
const kit = cargo_kit.kit;
const pkg = @import("cargo_package_test.zig");
const record = actions.record;
const t = std.testing;

const expectArgv = cargo_kit.expectArgv;
const only = cargo_kit.only;
const plainArgvOf = cargo_kit.plainArgvOf;

/// The records of the step of `label` in the small workspace of `s`.
fn smallRecords(a: Allocator, s: pkg.Small, label: []const u8) ![]const record.Record {
    var f: kit.Fixture = undefined;
    try pkg.smallFixture(a, &f, s);
    defer f.deinit();
    return (try cargo_kit.derived(&f, label)).records;
}

/// The compile actions of `records`, by `<category> <identifier>`.
fn compilesIn(a: Allocator, records: []const record.Record) !std.StringArrayHashMapUnmanaged([]const u8) {
    var m: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    try cargo_kit.compilesOf(a, records, &m);
    return m;
}

fn has(text: []const u8, part: []const u8) bool {
    return std.mem.indexOf(u8, text, part) != null;
}

/// Whether the target `label` is declared: the analysis of one that is not is refused.
fn declared(f: *kit.Fixture, label: []const u8) !bool {
    _ = f.analyse(label) catch |e| switch (e) {
        error.Refused => return false,
        else => return e,
    };
    return true;
}

/// The small workspace with `b`'s line built without branch counters.
const lines_only_b: pkg.Small = .{ .b_args = "extra_srcs = [\"data/b.txt\"], coverage_branches = False" };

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
    std.mem.sort([]const u8, runs.items, {}, cargo_kit.lessStr);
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
    }, try plainArgvOf(a, try only(records, "rust_coverage")));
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
    }, try plainArgvOf(a, try only(records, "rust_coverage")));
}

test "cargo_package derived: a member whose row declares postgres runs each instrumented test under pg_run, its URL in the variable the row names (defect: the fixture left out of a coverage run)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const records = try smallRecords(a, .{ .postgres = ", \"postgres\": {\"url_env\": \"A_URL\"}" }, "//crates/a:coverage");
    var n: usize = 0;
    for (records) |r| if (std.mem.eql(u8, r.category, "rust_cov_test")) {
        const argv = try plainArgvOf(a, r);
        try expectArgv(&.{ "{pg_run}/pg_run", "--prefix", "{prefix}/prefix", "--url-env", "A_URL", "--", "{check}/check", "marker" }, argv[0..8]);
        n += 1;
    };
    try t.expectEqual(@as(usize, 2), n);
}

test "cargo_package derived: each instrumented test run has the time limit its row names for the test's target, and none when the row names another target or none (defect: a coverage run of a long test cut at the executor's default, or a limit on a test that named none)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]struct { []const u8, ?u32 }{
        .{ ", \"test_timeouts\": {\"a\": 7200}", 7200 },
        .{ ", \"test_timeouts\": {\"other\": 7200}", null },
        .{ "", null },
    }) |c| {
        var n: usize = 0;
        for (try smallRecords(a, .{ .test_timeouts = c[0] }, "//crates/a:coverage")) |r| if (std.mem.eql(u8, r.category, "rust_cov_test")) {
            try t.expectEqual(c[1], r.payload.run.timeout_seconds);
            n += 1;
        };
        try t.expectEqual(@as(usize, 2), n);
    }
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
    try expectArgv(&.{ "{cov_floor}/cov_floor", "--coverage", "{coverage}/coverage.txt", "--floor", "crates/a/coverage_floor.txt", "--label", "crates/a", "--out", "{coverage_floor}/coverage_floor.txt" }, try plainArgvOf(a, check));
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
    std.mem.sort([]const u8, deps.items, {}, cargo_kit.lessStr);
    var out: std.Io.Writer.Allocating = .init(a);
    for (d.collection.providers) |p| {
        if (!std.mem.eql(u8, p.provider.name orelse "", "DefaultInfo")) continue;
        // The value of its field `default_outputs`, by name.
        for (p.provider.fields, p.values) |field, v| {
            if (std.mem.eql(u8, field.name, "default_outputs")) try @import("starlark_eval").value.writeRepr(&out.writer, v, 0);
        }
    }
    return .{ .deps = deps.items, .outputs = try cargo_kit.plain(a, out.written()) };
}

test "cargo_package derived: a named action of the line builds the member targets it names and gives their outputs, one target per action (defect: an action that builds another target, or none)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s: pkg.Small = .{ .a_args = "actions = {\"ci\": [\"test\", \"coverage_floor\"], \"quick\": [\"lib\"]}", .a_files = &a_floor };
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
    try expectLineRefused(.{ .a_args = "actions = {\"ci\": [\"test\", \"doc\"]}" }, "cargo_package: the action ci names doc, which is not a target of the member (an action builds some of: bin, coverage, debug, flycheck, fmt, lib, lint, release, test, typecheck)");
    try expectLineRefused(.{ .a_args = "actions = {\"ci\": [\"coverage_floor\"]}" }, "cargo_package: the action ci names coverage_floor, which is not a target of the member (an action builds some of: bin, coverage, debug, flycheck, fmt, lib, lint, release, test, typecheck)");
    try expectLineRefused(.{ .a_args = "actions = {\"ci\": [\"doc\"]}", .a_files = &a_floor }, "cargo_package: the action ci names doc, which is not a target of the member (an action builds some of: bin, coverage, coverage_floor, debug, flycheck, fmt, lib, lint, release, test, typecheck)");
    for ([_][]const u8{ "fmt", "sources", "test" }) |name| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const args = try std.fmt.allocPrint(arena.allocator(), "actions = {{\"{s}\": [\"lib\"]}}", .{name});
        const message = try std.fmt.allocPrint(arena.allocator(), "cargo_package: the action {s} has the name of a target of the member; an action takes a name of its own (the member's targets: bin, coverage, debug, flycheck, fmt, lib, lint, release, test, typecheck)", .{name});
        try expectLineRefused(.{ .a_args = args }, message);
    }
}
