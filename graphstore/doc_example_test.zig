//! table_format_doc_example: the worked example of docs/table-format.md (its ```hex block: hex byte pairs, each line's `#` comment ignored) is
//! byte for byte testdata/tbl_1.tbl. Red if the document and the fixture (and so the writer) disagree.
const std = @import("std");
const t = std.testing;

const doc = @embedFile("docs/table-format.md");
const tbl_1 = @embedFile("testdata/tbl_1.tbl");

/// The bytes of the first ```hex block of `text`.
fn hexBlock(out: *std.ArrayList(u8), text: []const u8) !void {
    const open = "```hex\n";
    const start = (std.mem.indexOf(u8, text, open) orelse return error.NoHexBlock) + open.len;
    const len = std.mem.indexOf(u8, text[start..], "```") orelse return error.NoHexBlock;
    var lines = std.mem.splitScalar(u8, text[start..][0..len], '\n');
    while (lines.next()) |line| {
        const code = line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len];
        var words = std.mem.tokenizeAny(u8, code, " \t");
        while (words.next()) |w| {
            if (w.len != 2) return error.NotAByte;
            try out.append(t.allocator, try std.fmt.parseInt(u8, w, 16));
        }
    }
}

test "table_format_doc_example: the worked example in docs/table-format.md is tbl_1.tbl" {
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(t.allocator);
    try hexBlock(&bytes, doc);
    try t.expectEqualSlices(u8, tbl_1, bytes.items);
}

test "table_format_doc_example: the parser reads pairs and skips comments, and refuses what is not a byte" {
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(t.allocator);
    try hexBlock(&bytes, "x\n```hex\n00 ff  # a comment 12\n\tab\n```\n```hex\n01\n```");
    try t.expectEqualSlices(u8, &.{ 0x00, 0xff, 0xab }, bytes.items);
    try t.expectError(error.NoHexBlock, hexBlock(&bytes, "no block"));
    try t.expectError(error.NoHexBlock, hexBlock(&bytes, "```hex\n00"));
    try t.expectError(error.NotAByte, hexBlock(&bytes, "```hex\n000\n```"));
}
