// SPDX-License-Identifier: Apache-2.0
//! The tests of results.zig: the report of a page byte for byte, the lines printed, the exit status, and what is not written.

const std = @import("std");
const results = @import("results.zig");
const report = @import("report.zig");
const t = std.testing;

const rows = [_]results.Row{
    .{ .line = 3, .lang = "py", .class = .ran, .exit = 0 },
    .{ .line = 9, .lang = "py", .class = .ran, .exit = 1, .diff = "exit 1, expected 0" },
    .{ .line = 14, .lang = "py", .class = .signal, .signal = 15, .diff = "killed by signal 15\n" },
    .{ .line = 20, .lang = "py", .class = .ran, .exit = 0, .no_run = true },
    .{ .line = 25, .lang = "toml", .class = .written, .file = "a/b.toml" },
    .{ .line = 30, .lang = "py", .class = .ignored, .reason = "needs a \"cloud\" account" },
    .{ .line = 35, .lang = "text", .class = .shown },
    .{ .line = 40, .lang = "json", .class = .checked },
    .{ .line = 45, .lang = "yaml", .class = .skipped, .reason = "no yaml runner yet" },
};

test "the report of a page: counts, every kind of row and the refusals, byte for byte" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var refusals = [_]report.Refusal{
        .{ .file = "docs/p.md", .line = 9, .code = "z", .message = "second" },
        .{ .file = "docs/p.md", .line = 1, .code = "blocks-none", .message = "first" },
    };
    const r: results.Report = .{ .page = "docs/p.md", .rows = &rows, .refusals = &refusals };
    try t.expectEqualStrings("{\"page\":\"docs/p.md\",\"counts\":{\"blocks\":9,\"failed\":2,\"ran\":3,\"hang\":0,\"output-too-big\":0," ++
        "\"signal\":1,\"oom\":0,\"refused\":0,\"ignored\":1,\"written\":1,\"shown\":1,\"checked\":1,\"skipped\":1,\"refusals\":2},\"rows\":[" ++
        "{\"line\":3,\"lang\":\"py\",\"class\":\"ran\",\"exit\":0}," ++
        "{\"line\":9,\"lang\":\"py\",\"class\":\"ran\",\"exit\":1,\"diff\":\"exit 1, expected 0\"}," ++
        "{\"line\":14,\"lang\":\"py\",\"class\":\"signal\",\"signal\":15,\"diff\":\"killed by signal 15\\n\"}," ++
        "{\"line\":20,\"lang\":\"py\",\"class\":\"ran\",\"exit\":0,\"no_run\":true}," ++
        "{\"line\":25,\"lang\":\"toml\",\"class\":\"written\",\"file\":\"a/b.toml\"}," ++
        "{\"line\":30,\"lang\":\"py\",\"class\":\"ignored\",\"reason\":\"needs a \\\"cloud\\\" account\"}," ++
        "{\"line\":35,\"lang\":\"text\",\"class\":\"shown\"}," ++
        "{\"line\":40,\"lang\":\"json\",\"class\":\"checked\"}," ++
        "{\"line\":45,\"lang\":\"yaml\",\"class\":\"skipped\",\"reason\":\"no yaml runner yet\"}]," ++
        "\"refusals\":[{\"file\":\"docs/p.md\",\"line\":1,\"code\":\"blocks-none\",\"message\":\"first\"}," ++
        "{\"file\":\"docs/p.md\",\"line\":9,\"code\":\"z\",\"message\":\"second\"}]}\n", try results.render(a, r));
    try t.expectEqualStrings("docs/p.md:9: exit 1, expected 0\ndocs/p.md:14: killed by signal 15\n" ++
        "docs/p.md:1:blocks-none: first\ndocs/p.md:9:z: second\n", try results.lines(a, r));
    try t.expectEqual(@as(u8, 1), results.exitCode(r));
}

test "a page with no block and no refusal: every count 0, and exit 0" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r: results.Report = .{ .page = "README.md", .rows = &.{}, .refusals = &.{} };
    try t.expectEqualStrings("{\"page\":\"README.md\",\"counts\":{\"blocks\":0,\"failed\":0,\"ran\":0,\"hang\":0,\"output-too-big\":0," ++
        "\"signal\":0,\"oom\":0,\"refused\":0,\"ignored\":0,\"written\":0,\"shown\":0,\"checked\":0,\"skipped\":0,\"refusals\":0},\"rows\":[],\"refusals\":[]}\n", try results.render(arena.allocator(), r));
    try t.expectEqualStrings("", try results.lines(arena.allocator(), r));
    try t.expectEqual(@as(u8, 0), results.exitCode(r));
}

test "exit 1 for a refusal alone, 0 for rows that all passed" {
    var refusals = [_]report.Refusal{.{ .file = "a.md", .line = 1, .code = "c", .message = "m" }};
    try t.expectEqual(@as(u8, 1), results.exitCode(.{ .page = "a.md", .rows = rows[0..1], .refusals = &refusals }));
    try t.expectEqual(@as(u8, 0), results.exitCode(.{ .page = "a.md", .rows = rows[3..], .refusals = &.{} }));
}

test "a report that would name a file by an absolute path, or hold text that is not UTF-8, is not written" {
    const a = t.allocator;
    try t.expectError(error.AbsolutePath, results.render(a, .{ .page = "/x/README.md", .rows = &.{}, .refusals = &.{} }));
    try t.expectError(error.InvalidUtf8, results.render(a, .{ .page = "a\xff.md", .rows = &.{}, .refusals = &.{} }));
    try t.expectError(error.InvalidUtf8, results.render(a, .{ .page = "a.md", .rows = &.{.{ .line = 1, .lang = "s\xff", .class = .shown }}, .refusals = &.{} }));
    try t.expectError(error.InvalidUtf8, results.render(a, .{ .page = "a.md", .rows = &.{.{ .line = 1, .lang = "py", .class = .ran, .diff = "\xc3" }}, .refusals = &.{} }));
    var abs = [_]report.Refusal{.{ .file = "/etc/a.md", .line = 1, .code = "c", .message = "m" }};
    try t.expectError(error.AbsolutePath, results.render(a, .{ .page = "a.md", .rows = &.{}, .refusals = &abs }));
    var bad = [_]report.Refusal{.{ .file = "a.md", .line = 1, .code = "c", .message = "\xff" }};
    try t.expectError(error.InvalidUtf8, results.render(a, .{ .page = "a.md", .rows = &.{}, .refusals = &bad }));
}

test "every allocation failing is OutOfMemory" {
    var refusals = [_]report.Refusal{.{ .file = "a.md", .line = 1, .code = "c", .message = "m" }};
    const r: results.Report = .{ .page = "a.md", .rows = &rows, .refusals = &refusals };
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        const got = results.render(failing.allocator(), r) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        _ = got;
        _ = results.lines(failing.allocator(), r) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        break;
    }
}
