//! rust.zig: nested comments, strings of every prefix, raw strings and raw identifiers, characters and lifetimes, attributes, macros,
//! and what is left open at the end.

const rust = @import("rust.zig");
const marks = @import("marks_test.zig");
const samples = @import("samples_test.zig");

fn expect(src: []const u8, want: []const u8) !void {
    try marks.expect(rust.tokenize, src, want);
}

test "hl_rust_sample" {
    try expect(samples.rust.src, samples.rust.want);
}

test "comments: a line, nested blocks, and a block left open" {
    try expect("a // b\nc", "a «comment:// b»\nc");
    try expect("/* a /* b */ c", "«comment:/* a /* b */ c»");
    try expect("/**/x", "«comment:/**/»x");
}

test "strings: over lines, escapes, byte and C strings, and one left open" {
    try expect("\"a\nb\\\"\" b\"c\" c\"d\" \"e", "«string:\"a\nb\\\"\"» «string:b\"c\"» «string:c\"d\"» «string:\"e»");
}

test "raw strings close at a quote with as many #, raw identifiers are not strings" {
    try expect("br\"a\\\" cr##\"b\"#\"##", "«string:br\"a\\\"» «string:cr##\"b\"#\"##»");
    try expect("r#type r + r\"open", "r#«keyword:type» r + «string:r\"open»");
    try expect("r#\"never", "«string:r#\"never»");
}

test "characters, bytes and lifetimes" {
    try expect("'\\n' '\\'' 'é' '\x80' b'a' b'\\'' 'static ''", "«string:'\\n'» «string:'\\''» «string:'é'» «string:'\x80'» «string:b'a'» «string:b'\\''» «meta:'static» ''");
    try expect("' x '", "' x '");
    try expect("'", "'");
}

test "attributes with their path, macros, and what is neither" {
    try expect("#![allow(x)] #[a::b::c] #[a:b] #x", "«meta:#![allow»(x)] «meta:#[a::b::c»] «meta:#[a»:b] #x");
    try expect("vec![1] a!=b c!", "«meta:vec!»[«number:1»] a!=b «meta:c!»");
    try expect("b + x c'd'", "b + x c«string:'d'»");
}
