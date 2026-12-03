//! `farm_probe_run` (defs.bzl) through its build action: `:rule_check_subject` and `:rule_check_bare` are the rule given the stand-in (stand_in.zig) in
//! place of the probe, which writes back the command line it was run with. Its report is the target's declared output, here under BUILDRULES_TEST_WORK
//! (the zig_test's `data`). The command `buck2 test` runs for the same targets is held by ci/negative.bzl (TEST_COMMANDS).

const std = @import("std");
const t = std.testing;

/// The lines of the declared output of the subject staged at `name`, and checks them against `want`; the `--out` path is checked by its file name.
fn expectCommand(name: []const u8, out_suffix: []const u8, want_after_out: []const []const u8) !void {
    const a = t.allocator;
    const work = std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK") catch |e| {
        std.debug.print("BUILDRULES_TEST_WORK is not in the environment (the zig_test's data)\n", .{});
        return e;
    };
    defer a.free(work);
    const path = try std.fs.path.join(a, &.{ work, name });
    defer a.free(path);
    const text = try std.fs.cwd().readFileAlloc(a, path, 1 << 16);
    defer a.free(text);
    var lines = std.mem.splitScalar(u8, text, '\n');
    try t.expectEqualStrings("build", lines.next() orelse "");
    try t.expectEqualStrings("--out", lines.next() orelse "");
    const out = lines.next() orelse "";
    if (!std.mem.endsWith(u8, out, out_suffix)) {
        std.debug.print("--out is {s}, not the target's declared output (…{s})\n", .{ out, out_suffix });
        return error.TestUnexpectedResult;
    }
    for (want_after_out) |want| try t.expectEqualStrings(want, lines.next() orelse "(end of the command)");
    // The command ends there: the last line's newline, then nothing.
    try t.expectEqualStrings("", lines.next() orelse "(no final newline)");
    try t.expectEqual(@as(?[]const u8, null), lines.next());
}

test "the build action runs the probe as `build --out <its declared output> --egress <egress> --run <run>`" {
    try expectCommand("subject.txt", "/rule_check_subject.txt", &.{ "--egress", "192.0.2.1:443", "--run", "r1" });
}

test "a target with no egress and no run gives the probe neither flag" {
    try expectCommand("bare.txt", "/rule_check_bare.txt", &.{});
}
