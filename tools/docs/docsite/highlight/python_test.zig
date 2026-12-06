//! python.zig: decorators only where a line starts, string prefixes, strings of every quote, numbers, and the words.

const python = @import("python.zig");
const marks = @import("marks_test.zig");
const samples = @import("samples_test.zig");

fn expect(src: []const u8, want: []const u8) !void {
    try marks.expect(python.tokenize, src, want);
}

test "hl_python_sample" {
    try expect(samples.python.src, samples.python.want);
}

test "a decorator starts a line: its dotted name is meta, a . with no name after it is not" {
    try expect("  @app.route('/')\n@a.\n@ x\nx @y", "  «meta:@app.route»(«string:'/'»)\n«meta:@a».\n@ x\nx @y");
}

test "a prefix is part of the string; a word that is no prefix is not" {
    try expect("Rb'a' U\"b\" bR'c' x\"d\" abc'e' uu'f'", "«string:Rb'a'» «string:U\"b\"» «string:bR'c'» x«string:\"d\"» abc«string:'e'» uu«string:'f'»");
}

test "strings: three quotes over lines, one quote to its line ending, escapes, and the end" {
    try expect("'''a\n''' \"b\\\"\" 'c\nd", "«string:'''a\n'''» «string:\"b\\\"\"» «string:'c»\nd");
    try expect("\"\"\"never closed\n", "«string:\"\"\"never closed\n»");
}

test "words: keywords, literals, types, capitalised names, and the rest" {
    try expect("lambda x: Optional[int] or MAX is not None\x00", "«keyword:lambda» x: «type:Optional»[«type:int»] «keyword:or» MAX «keyword:is» «keyword:not» «literal:None»\x00");
}
