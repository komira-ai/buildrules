//! Every test of tools/guards in one program: the package's coverage is measured on it, so that a branch one file's tests take and
//! another's do not counts as taken.

test {
    _ = @import("cli_test.zig");
    _ = @import("compare_test.zig");
    _ = @import("completeness_test.zig");
}
