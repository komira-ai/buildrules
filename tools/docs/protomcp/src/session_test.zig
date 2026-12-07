// SPDX-License-Identifier: Apache-2.0
//! The three session files of testdata/sessions, one per MCP protocol revision protomcp serves: each client line (`> `) is written to the
//! stdio loop in order, and what the loop writes to stdout must be the reply lines (`< `) byte for byte, with nothing logged. The files
//! are written by hand from the examples of the specification; the comment above each exchange names the page it comes from and what
//! of the example's reply this server does not have. The server serves testdata/weather.catalog.json without --allow-writes, and its
//! one call goes to a fake that answers as the example does.

const std = @import("std");
const K = @import("kit_test.zig");
const t = std.testing;

fn session(comptime file: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fake: K.Fake = .{};
    var srv = try K.serverOf(a, K.weather, false, &fake);
    var input: std.ArrayList(u8) = .empty;
    var want: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, @embedFile("testdata/sessions/" ++ file), '\n');
    while (lines.next()) |line| {
        const into = if (std.mem.startsWith(u8, line, "> ")) &input else if (std.mem.startsWith(u8, line, "< ")) &want else {
            if (line.len == 0 or line[0] == '#') continue;
            std.debug.print("{s}: a line that is neither a comment nor a message: {s}\n", .{ file, line });
            return error.BadSessionLine;
        };
        try into.appendSlice(a, line[2..]);
        try into.append(a, '\n');
    }
    try t.expect(want.items.len != 0);
    const ran = try K.run(a, &srv, input.items);
    try t.expectEqualStrings(want.items, ran.stdout);
    try t.expectEqualStrings("", ran.stderr);
    try t.expectEqual(@as(usize, 1), fake.calls);
    try K.everyAllocationFails(K.handleEach, .{ K.weather, input.items });
}

test "legacy_june_session_replies_exactly" {
    try session("legacy_june.session");
}

test "legacy_november_session_replies_exactly" {
    try session("legacy_november.session");
}

test "modern_session_replies_exactly" {
    try session("modern.session");
}
