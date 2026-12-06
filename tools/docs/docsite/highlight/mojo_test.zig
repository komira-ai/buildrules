//! mojo.zig: Python's rules with Mojo's words.

const mojo = @import("mojo.zig");
const marks = @import("marks_test.zig");
const samples = @import("samples_test.zig");

fn expect(src: []const u8, want: []const u8) !void {
    try marks.expect(mojo.tokenize, src, want);
}

test "hl_mojo_sample" {
    try expect(samples.mojo.src, samples.mojo.want);
}

test "Mojo's own words, and Python's still" {
    try expect("fn f(mut a: Int, owned b: str) -> Bool: pass", "«keyword:fn» f(«keyword:mut» a: «type:Int», «keyword:owned» b: «type:str») -> «type:Bool»: «keyword:pass»");
    try expect("comptime N = 1 # n", "«keyword:comptime» N = «number:1» «comment:# n»");
}
