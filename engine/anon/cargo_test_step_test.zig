//! `:test` in the derived form of `cargo_package` (rules/rust/derived.bzl; docs/design/cargo-units.md, section 3.6, question 5 (a), and
//! section 5, task 8a): one target whose step compiles every test binary of the member as an anon `cargo_unit` and runs them all with one
//! command, `rust_tests` (rules/rust/rust_tests.zig), which reports each by name. What that command does with a failing binary is
//! rust_tests_test.zig's.
//!
//! The tests here are over the small workspace of cargo_package_test.zig: the names and their order, a member with no test, a refused test
//! unit, and the Postgres fixture. The command held to the table form over the example workspaces is examples/cargo_examples_test.zig's.

const std = @import("std");
const cargo_kit = @import("cargo_kit_test.zig");
const kit = cargo_kit.kit;
const pkg = @import("cargo_package_test.zig");
const t = std.testing;

const derivedCommand = cargo_kit.derivedCommand;

test "cargo_package derived: :test runs only the member's test units, named <kind>-<target name> and in the order of the names, each binary compiled as <unit>__bin with its run's data (defect: a built unit run as a test, two tests under one name, or the run's files missing)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try pkg.smallFixture(a, &f, .{});
    defer f.deinit();
    const records = (try cargo_kit.derived(&f, "//crates/a:test")).records;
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
    try cargo_kit.compilesOf(a, records, &compiles);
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
    const records = (try cargo_kit.derived(&f, "//crates/b:test")).records;
    try t.expect((try derivedCommand(a, records)) == null);
    var compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    try cargo_kit.compilesOf(a, records, &compiles);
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
    const records = (try cargo_kit.derived(&f, "//crates/a:test")).records;
    const cmd = (try derivedCommand(a, records)).?;
    try t.expectEqual(@as(usize, 2), cmd.starts.len);
    for (cmd.starts) |s| try t.expect(std.mem.startsWith(u8, s, "under {pg_run}/pg_run\nunder --prefix\nunder {prefix}/prefix\nunder --url-env\nunder A_URL\nunder --\ncheck {check}/check\n"));
}

test "cargo_package derived: the one command of :test has the sum of the time limits its row names for the targets of the binaries it runs, at most the u32 maximum, and none when the row names none of them (defect: a limit dropped, one binary's limit for a command that runs two, or a sum past what an action holds)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]struct { []const u8, []const u8, ?u32 }{
        // Both test binaries of `a` are of the target `a` (its library's and tests/a.rs): two runs of 7200 seconds, one after the other.
        .{ "a", ", \"test_timeouts\": {\"a\": 7200}", 14400 },
        // Two runs at the most one limit may be: the sum is held at the most an action's timeout holds, not passed on past it.
        .{ "a", ", \"test_timeouts\": {\"a\": 4294967295}", 4294967295 },
        // The two binaries of two targets, each named: the one command has the two limits, one after the other.
        .{ "it", ", \"test_timeouts\": {\"a\": 60, \"it\": 900}", 960 },
        .{ "a", ", \"test_timeouts\": {\"other\": 7200}", null },
        .{ "a", "", null },
    }) |c| {
        var f: kit.Fixture = undefined;
        try pkg.smallFixture(a, &f, .{ .integration_target = c[0], .test_timeouts = c[1] });
        defer f.deinit();
        const cmd = (try derivedCommand(a, (try cargo_kit.derived(&f, "//crates/a:test")).records)).?;
        try t.expectEqual(@as(usize, 2), cmd.starts.len);
        try t.expectEqual(c[2], cmd.timeout_seconds);
    }
}

test "cargo_package derived: :test of a member whose row names a time limit for some of its test targets and not the others fails, naming the member and the targets without one, as its one action would cut those at the others' sum (defect: a test that had the executor's default run under another test's limit)" {
    // `a`'s library test is of the target `a`, its integration test of `it`: naming one leaves the other without a limit.
    try pkg.expectStepRefused(.{ .integration_target = "it", .test_timeouts = ", \"test_timeouts\": {\"it\": 900}" }, "//crates/a:test", "fail: root//crates/a:test: the derived form runs every test of a in one action: name a limit for each in test-timeouts (unnamed: a) or name none");
    try pkg.expectStepRefused(.{ .integration_target = "it", .test_timeouts = ", \"test_timeouts\": {\"a\": 60}" }, "//crates/a:test", "fail: root//crates/a:test: the derived form runs every test of a in one action: name a limit for each in test-timeouts (unnamed: it) or name none");
    // The refusal is :test's, whose one action runs them all: the member's other targets are declared and built as before.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try pkg.smallFixture(arena.allocator(), &f, .{ .integration_target = "it", .test_timeouts = ", \"test_timeouts\": {\"it\": 900}" });
    defer f.deinit();
    _ = try cargo_kit.derived(&f, "//crates/a:lib");
}

test "cargo_package derived: a test unit units.json refuses fails :test, naming it, and not :lib, which does not need it (defect: the test built, or the library failed)" {
    const s: pkg.Small = .{ .refused = "{\"a-0.1.0:eeeeeeeeee\": \"crate type cdylib not in v0\"}" };
    try pkg.expectStepRefused(s, "//crates/a:test", "fail: root//crates/a:test: needs the unit a-0.1.0:eeeeeeeeee, which units.json refuses: crate type cdylib not in v0");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try pkg.smallFixture(arena.allocator(), &f, s);
    defer f.deinit();
    _ = try cargo_kit.derived(&f, "//crates/a:lib");
}
