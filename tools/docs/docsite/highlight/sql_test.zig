//! sql.zig: comments of both kinds, strings with a doubled quote and no backslash escape, quoted identifiers, numbers, and words in any
//! case.

const sql = @import("sql.zig");
const marks = @import("marks_test.zig");
const samples = @import("samples_test.zig");

fn expect(src: []const u8, want: []const u8) !void {
    try marks.expect(sql.tokenize, src, want);
}

test "hl_sql_sample" {
    try expect(samples.sql.src, samples.sql.want);
}

test "a string: '' is a quote in it, a backslash is a byte of it, and it goes over lines and to the end" {
    try expect("'a\\' 'b''' 'c\nd' 'e", "«string:'a\\'» «string:'b'''» «string:'c\nd'» «string:'e»");
    try expect("''''", "«string:''''»");
}

test "a quoted identifier is no span, \"\" in it included" {
    try expect("\"select\" \"a\"\"b\" \"open", "\"select\" \"a\"\"b\" \"open");
}

test "a comment left open, a - that starts none, and words in any case" {
    try expect("a - b /* c", "a - b «comment:/* c»");
    try expect("Select Count(*) From t Where x Is Null And y::Varchar <> True", "«keyword:Select» Count(*) «keyword:From» t «keyword:Where» x «keyword:Is» «literal:Null» «keyword:And» y::«type:Varchar» <> «literal:True»");
}
