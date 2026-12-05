//! proto.zig: comments of both kinds, strings of both quotes on their line, numbers and the words.

const proto = @import("proto.zig");
const marks = @import("marks_test.zig");
const samples = @import("samples_test.zig");

fn expect(src: []const u8, want: []const u8) !void {
    try marks.expect(proto.tokenize, src, want);
}

test "hl_proto_sample" {
    try expect(samples.proto.src, samples.proto.want);
}

test "strings of both quotes stop at their line ending; a block comment left open runs to the end" {
    try expect("'a\\'' \"b\nc /* d\ne", "«string:'a\\''» «string:\"b»\nc «comment:/* d\ne»");
}

test "enum values, options and reserved ranges" {
    try expect("enum E { A = 0; } reserved 2 to max; option x = -1.5;", "«keyword:enum» E { A = «number:0»; } «keyword:reserved» «number:2» «keyword:to» «keyword:max»; «keyword:option» x = -«number:1.5»;");
}
