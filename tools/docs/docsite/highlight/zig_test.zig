//! zig.zig: comments, strings and characters on their line, multiline string lines, builtins and quoted identifiers, integer types of
//! any width, and the words.

const zig = @import("zig.zig");
const marks = @import("marks_test.zig");
const samples = @import("samples_test.zig");

fn expect(src: []const u8, want: []const u8) !void {
    try marks.expect(zig.tokenize, src, want);
}

test "hl_zig_sample" {
    try expect(samples.zig.src, samples.zig.want);
}

test "strings and characters stop at their line ending; a multiline string line runs to it" {
    try expect("\"a\\\"\nb\" 'c\n\\\\d\\\"", "«string:\"a\\\"»\nb«string:\" 'c»\n«string:\\\\d\\\"»");
    try expect("'\\'' 'a", "«string:'\\''» «string:'a»");
    try expect("\"a\\\nconst", "«string:\"a\\»\n«keyword:const»");
}

test "a builtin is meta; a quoted identifier and an @ before no name are no span" {
    try expect("@\"a b\" @\"open\n@ x @0 @This()", "@\"a b\" @\"open\n@ x @«number:0» «meta:@This»()");
}

test "integer types of any width, listed types, capitalised names, keywords and literals" {
    try expect("u i x8 u8x i64 u0 c_int Self anytype MAX", "u i x8 u8x «type:i64» «type:u0» «type:c_int» «type:Self» «keyword:anytype» MAX");
    try expect("undefined true 0x1p-3 1e+5", "«literal:undefined» «literal:true» «number:0x1p-3» «number:1e+5»");
}
