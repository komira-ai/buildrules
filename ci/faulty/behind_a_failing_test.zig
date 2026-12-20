//! The root of `//ci/faulty:zig_module_behind_a_failing_test` (ci/faulty/BUCK), a module whose unit test fails by design (fails_test.zig).

pub fn answer() u32 {
    return 42;
}
