//! The stub interpreter: what the conformance runner (README.md) is run against until the interpreter exists. Whatever it is given, it says
//! `not implemented` on stderr and exits 1, so every chunk fails and the runner reports `scripts 0/10`.

const std = @import("std");

pub fn main() u8 {
    std.fs.File.stderr().writeAll("not implemented\n") catch {};
    return 1;
}
