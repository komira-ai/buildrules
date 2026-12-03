//! Every test file of the package in one program, for the coverage figure: coverage keeps, for a source position the compiler emits several
//! blocks for (the instantiations of a generic function, such as `std.testing.expectEqual` for each type), the largest count of blocks that
//! ran in any one test program, so the tests that each run some of them count together only in one program. Each file is also a test program
//! of its own (BUCK), one per scenario.

test {
    _ = @import("diagnostic_test.zig");
    _ = @import("dialect_test.zig");
    _ = @import("failures_test.zig");
    _ = @import("fstrings_test.zig");
    _ = @import("indentation_test.zig");
    _ = @import("numbers_test.zig");
    _ = @import("operators_test.zig");
    _ = @import("strings_test.zig");
}
