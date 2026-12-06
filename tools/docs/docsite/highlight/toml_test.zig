//! toml.zig: headers and keys where a key goes, values after `=`, the brackets that say which, strings of every kind, numbers, dates,
//! `inf` and `nan`, and nesting past what is kept.

const toml = @import("toml.zig");
const marks = @import("marks_test.zig");
const samples = @import("samples_test.zig");

fn expect(src: []const u8, want: []const u8) !void {
    try marks.expect(toml.tokenize, src, want);
}

test "hl_toml_sample" {
    try expect(samples.toml.src, samples.toml.want);
}

test "a header starts a line outside any bracket; a [ elsewhere opens an array" {
    try expect("  [a.b] # t\n", "  «key:[a.b]» «comment:# t»\n");
    try expect("[a\nb = 1", "«key:[a»\n«key:b» = «number:1»");
    try expect("a [b]", "«key:a» [b]");
    try expect("x = {[1]}", "«key:x» = {[«number:1»]}");
}

test "quoted keys, and strings of each kind as values" {
    try expect("\"a b\" = 'c'\n'd' = \"e\\\"\"", "«key:\"a b\"» = «string:'c'»\n«key:'d'» = «string:\"e\\\"\"»");
    try expect("a = '''x\n'y'''", "«key:a» = «string:'''x\n'y'''»");
    try expect("a = 'x\\'", "«key:a» = «string:'x\\'»");
    try expect("a = \"x\nb = 1", "«key:a» = «string:\"x»\n«key:b» = «number:1»");
    // A three-quote string's own quotes before the three that close it, up to two; a one-quote string has none.
    try expect("s = \"\"\"say \"hi\"\"\"\"  # c", "«key:s» = «string:\"\"\"say \"hi\"\"\"\"»  «comment:# c»");
    try expect("t = '''a'''''''", "«key:t» = «string:'''a'''''»«string:''»");
    try expect("u = \"a\"\"\"", "«key:u» = «string:\"a\"»«string:\"\"»");
}

test "in an array a line ending starts no key; in an inline table a , does" {
    try expect("a = [\n1,\n2]\nb = 3", "«key:a» = [\n«number:1»,\n«number:2»]\n«key:b» = «number:3»");
    try expect("a = {b = 1,\nc = 2}", "«key:a» = {«key:b» = «number:1»,\n«key:c» = «number:2»}");
    try expect("a = [{b = 1}, {c = 2}]", "«key:a» = [{«key:b» = «number:1»}, {«key:c» = «number:2»}]");
}

test "numbers, signs, dates, inf, nan, true, false, and words that are none" {
    try expect("a = +1_0.5:3+4-5,", "«key:a» = «number:+1_0.5:3+4-5»,");
    try expect("a = -inf\nb = +nan\nc = nan", "«key:a» = «number:-inf»\n«key:b» = «number:+nan»\n«key:c» = «number:nan»");
    try expect("a = + 1\nb = - x\nc = false\nd = yes", "«key:a» = + «number:1»\n«key:b» = - x\n«key:c» = «literal:false»\n«key:d» = yes");
    try expect("a = 07:32:00 ; é", "«key:a» = «number:07:32:00» ; é");
}

test "a stray closing bracket is read past, and a , outside any bracket starts no key" {
    try expect("a = 1]}\nb = 2", "«key:a» = «number:1»]}\n«key:b» = «number:2»");
    try expect("a = 1, b = 2", "«key:a» = «number:1», b = «number:2»");
}

test "past 64 levels each bracket reads as an array, and the levels below are kept" {
    const deep = "x = " ++ "[" ** 64 ++ "{k = 1, j = 2}" ++ "]" ** 64 ++ "\ny = {m = 1, n = 2}";
    const want = "«key:x» = " ++ "[" ** 64 ++ "{«key:k» = «number:1», j = «number:2»}" ++ "]" ** 64 ++
        "\n«key:y» = {«key:m» = «number:1», «key:n» = «number:2»}";
    try expect(deep, want);
    // 63 arrays and a table: the table is the 64th level and is kept.
    const kept = "x = " ++ "[" ** 63 ++ "{k = 1, j = 2}" ++ "]" ** 63;
    try expect(kept, "«key:x» = " ++ "[" ** 63 ++ "{«key:k» = «number:1», «key:j» = «number:2»}" ++ "]" ** 63);
}
