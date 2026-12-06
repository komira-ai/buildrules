//! json.zig: keys and strings, numbers with and without a sign, the three literals, a string not closed, and what is no span.

const json = @import("json.zig");
const marks = @import("marks_test.zig");
const samples = @import("samples_test.zig");

fn expect(src: []const u8, want: []const u8) !void {
    try marks.expect(json.tokenize, src, want);
}

test "hl_json_sample" {
    try expect(samples.json.src, samples.json.want);
}

test "a string is a key when a : follows it, over blanks and lines" {
    try expect("{\"a\" \r\n\t: 1}", "{«key:\"a\"» \r\n\t: «number:1»}");
    try expect("[\"a\", \"b\"]", "[«string:\"a\"», «string:\"b\"»]");
    try expect("\"a\"", "«string:\"a\"»");
    try expect("\"a\\\"b\": 0", "«key:\"a\\\"b\"»: «number:0»");
}

test "a string not closed stops at its line ending, or at the end" {
    try expect("\"ab\n\"c\"", "«string:\"ab»\n«string:\"c\"»");
    try expect("\"ab\\", "«string:\"ab\\»");
    // A backslash before the line ending does not carry the string over it.
    try expect("\"ab\\\n\"c\"", "«string:\"ab\\»\n«string:\"c\"»");
}

test "a - is a number's only before a digit; other words and bytes are no span" {
    try expect("-1 - -x 1e5", "«number:-1» - -x «number:1e5»");
    try expect("True NULL nul\x00 é", "True NULL nul\x00 é");
}
