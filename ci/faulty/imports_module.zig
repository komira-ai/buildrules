//! A program that imports `module_with_a_failing_test` (ci/faulty/BUCK).
const module = @import("module_with_a_failing_test");

pub fn main() void {
    if (module.answer() != 42) unreachable;
}
