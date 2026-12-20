//! `//ci/faulty:zig_exe_of_a_module_behind_a_failing_test` (ci/faulty/BUCK): a program that imports a module whose unit test fails, so it must not be built.
const module = @import("zig_module_behind_a_failing_test");

pub fn main() void {
    _ = module.answer();
}
