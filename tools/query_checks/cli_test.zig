//! The command line (cli.zig): every command line that is refused, with the exact message and status 2; a file that cannot be read or is
//! not a query output, status 1; streams that cannot be written, status 1.

const std = @import("std");
const t = std.testing;
const cli = @import("cli.zig");
const kit = @import("testkit.zig");

fn expectUsage(args: []const []const u8, first: []const u8) !void {
    var c = kit.Case.init();
    defer c.deinit();
    const r = c.run(args);
    try t.expectEqual(cli.exit_usage, r.status);
    try t.expectEqualStrings("", r.out);
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    try t.expectEqualStrings(try std.mem.concat(ar.allocator(), u8, &.{ "query_checks: ", first, "\n", cli.usage_text }), r.err);
    // with a stderr that cannot take the usage
    try t.expectEqual(cli.exit_fail, c.runMute(args));
}

test "a command line that is no command, or not one of a command's forms, is refused with the usage" {
    try expectUsage(&.{}, "no command");
    try expectUsage(&.{"nope"}, "unknown command nope");
    try expectUsage(&.{"blackbox-candidate"}, "blackbox-candidate takes --state STATE and one file");
    try expectUsage(&.{ "blackbox-candidate", "--state", "absent" }, "blackbox-candidate takes --state STATE and one file");
    try expectUsage(&.{ "blackbox-candidate", "--stat", "absent", "q.json" }, "blackbox-candidate takes --state STATE and one file");
    try expectUsage(&.{ "blackbox-candidate", "--state", "present", "q.json" }, "--state is absent or given, not present");
    try expectUsage(&.{"mojo-versions"}, "mojo-versions takes one file");
    try expectUsage(&.{ "mojo-versions", "a", "b" }, "mojo-versions takes one file");
    try expectUsage(&.{ "side-by-side", "--exclusions", "ex", "x", "old" }, "side-by-side takes --exclusions FILE and one or more NAME OLD NEW");
    try expectUsage(&.{ "side-by-side", "--exclude", "ex", "x", "old", "new" }, "side-by-side takes --exclusions FILE and one or more NAME OLD NEW");
    try expectUsage(&.{ "side-by-side", "--exclusions", "ex", "x", "old", "new", "y" }, "side-by-side takes --exclusions FILE and one or more NAME OLD NEW");
}

test "a query file that cannot be read, or is not a query output, fails the check" {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("list.json", "[\"buildrules//ci/blackbox_candidate:released_package\"]\n");
    var r = c.run(&.{ "blackbox-candidate", "--state", "given", "missing.json" });
    try t.expectEqualStrings("query_checks: cannot read missing.json: FileNotFound\n", r.err);
    try t.expectEqual(cli.exit_fail, r.status);
    r = c.run(&.{ "mojo-versions", "list.json" });
    try t.expectEqualStrings("query_checks: list.json is not the output of a query with attributes (a JSON object from each label to its attributes)\n", r.err);
    try t.expectEqualStrings("", r.out);
    try t.expectEqual(cli.exit_fail, r.status);
    r = c.run(&.{ "mojo-versions", "missing.json" });
    try t.expectEqual(cli.exit_fail, r.status);
    // with a stderr that cannot take the reason
    try t.expectEqual(cli.exit_fail, c.runMute(&.{ "mojo-versions", "missing.json" }));
    try t.expectEqual(cli.exit_fail, c.runMute(&.{ "mojo-versions", "list.json" }));
}

test "a run whose streams cannot be written ends with status 1" {
    var c = kit.Case.init();
    defer c.deinit();
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var absent = try kit.blackboxAbsent(a);
    try c.put("q.json", try absent.text());
    const check = [_][]const u8{ "blackbox-candidate", "--state", "absent", "q.json" };
    // mojo-versions on the black-box graph: its problems go to stderr
    const red = [_][]const u8{ "mojo-versions", "q.json" };
    var none: [0]u8 = .{};
    var room_out: [4096]u8 = undefined;
    var room_err: [4096]u8 = undefined;

    // stdout with no room: the line cannot be written
    var full = std.Io.Writer.fixed(&none);
    var err = std.Io.Writer.fixed(&room_err);
    try t.expectEqual(cli.exit_fail, cli.run(.{ .a = a, .cwd = c.tmp.dir, .out = &full, .err = &err }, &check));

    // stdout takes the line into its buffer and cannot hand it on: the flush fails
    var gone_out = std.Io.Writer.fixed(&room_out);
    gone_out.vtable = &gone;
    err = std.Io.Writer.fixed(&room_err);
    try t.expectEqual(cli.exit_fail, cli.run(.{ .a = a, .cwd = c.tmp.dir, .out = &gone_out, .err = &err }, &check));

    // the same of stderr
    var out = std.Io.Writer.fixed(&room_out);
    var gone_err = std.Io.Writer.fixed(&room_err);
    gone_err.vtable = &gone;
    try t.expectEqual(cli.exit_fail, cli.run(.{ .a = a, .cwd = c.tmp.dir, .out = &out, .err = &gone_err }, &red));

    // stderr takes the count of the problems and not the first problem
    var short: [48]u8 = undefined;
    out = std.Io.Writer.fixed(&room_out);
    var short_err = std.Io.Writer.fixed(&short);
    try t.expectEqual(cli.exit_fail, cli.run(.{ .a = a, .cwd = c.tmp.dir, .out = &out, .err = &short_err }, &red));
    try t.expectEqualStrings("query_checks mojo-versions: 2 problem(s):\n", short_err.buffered()[0.."query_checks mojo-versions: 2 problem(s):\n".len]);

    // an allocation that fails, with a stderr that cannot take the message
    var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = 0 });
    full = std.Io.Writer.fixed(&none);
    var full_err = std.Io.Writer.fixed(&none);
    try t.expectEqual(cli.exit_fail, cli.run(.{ .a = failing.allocator(), .cwd = c.tmp.dir, .out = &full, .err = &full_err }, &red));
}

/// The streams of a reader that went away: whatever is handed on fails.
const gone: std.Io.Writer.VTable = .{ .drain = failingDrain };

/// A drain that hands nothing on: what a stream whose reader went away does.
fn failingDrain(_: *std.Io.Writer, _: []const []const u8, _: usize) std.Io.Writer.Error!usize {
    return error.WriteFailed;
}

test "every allocation of a refused command line, failed in turn, ends the run with status 1" {
    var c = kit.Case.init();
    defer c.deinit();
    const r = try kit.sweep(&c, &.{ "blackbox-candidate", "--state", "present", "q.json" });
    try t.expectEqual(cli.exit_usage, r.status);
    const missing = try kit.sweep(&c, &.{ "mojo-versions", "missing.json" });
    try t.expectEqual(cli.exit_fail, missing.status);
    try c.put("list.json", "[]");
    const list = try kit.sweep(&c, &.{ "mojo-versions", "list.json" });
    try t.expectEqual(cli.exit_fail, list.status);
}
