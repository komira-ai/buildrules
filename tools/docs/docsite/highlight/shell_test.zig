//! shell.zig: comments only where a word starts, strings of both quotes over lines, the parameters, a backslash outside a string, numbers
//! and keywords as whole words.

const shell = @import("shell.zig");
const marks = @import("marks_test.zig");
const samples = @import("samples_test.zig");

fn expect(src: []const u8, want: []const u8) !void {
    try marks.expect(shell.tokenize, src, want);
}

test "hl_sh_sample" {
    try expect(samples.sh.src, samples.sh.want);
}

test "a # starts a comment only where a word starts" {
    try expect("a#b x #c\n;#d", "a#b x «comment:#c»\n;«comment:#d»");
}

test "strings: ' takes no escape, \" does, both go over lines and to the end" {
    try expect("'a\\' \"b\\\"c\"", "«string:'a\\'» «string:\"b\\\"c\"»");
    try expect("'a\nb' \"c\nd\"", "«string:'a\nb'» «string:\"c\nd\"»");
    try expect("echo 'abc", "echo «string:'abc»");
}

test "parameters: a name, braces to their close or the line ending, the special ones, and a $ that names none" {
    try expect("$a_1 ${b:-x} $1 $@ $# $- $$", "«variable:$a_1» «variable:${b:-x}» «variable:$1» «variable:$@» «variable:$#» «variable:$-» «variable:$$»");
    try expect("${x\ny", "«variable:${x»\ny");
    try expect("$(pwd) $ $", "$(pwd) $ $");
}

test "a backslash takes the byte after it, the last one too" {
    try expect("\\\"a \\$b \\", "\\\"a \\$b \\");
}

test "numbers and keywords are whole words" {
    try expect("42 4a if --if-exists done.txt fi", "«number:42» 4a «keyword:if» --if-exists done.txt «keyword:fi»");
    try expect("a|while(x)`do`\r\nesac \x00", "a|«keyword:while»(x)`«keyword:do»`\r\n«keyword:esac» \x00");
}
