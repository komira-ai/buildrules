//! typescript.zig: comments of both kinds, strings and template strings, decorators, names with `$`, numbers and the words.

const typescript = @import("typescript.zig");
const marks = @import("marks_test.zig");
const samples = @import("samples_test.zig");

fn expect(src: []const u8, want: []const u8) !void {
    try marks.expect(typescript.tokenize, src, want);
}

test "hl_typescript_sample" {
    try expect(samples.typescript.src, samples.typescript.want);
}

test "a quoted string stops at its line ending, a template string goes to the end, escapes in both" {
    try expect("'a\\'' \"b\nc `d\\`\n${e}", "«string:'a\\''» «string:\"b»\nc «string:`d\\`\n${e}»");
}

test "decorators: @ before a name or a $, and not before anything else" {
    try expect("@$dec @Input() @ x a@b", "«meta:@$dec» «meta:@Input»() @ x a«meta:@b»");
}

test "a $ is part of a name, so $if and if$ are no keyword; a block comment left open runs to the end" {
    try expect("$if if$ $ if /* x", "$if if$ $ «keyword:if» «comment:/* x»");
}
