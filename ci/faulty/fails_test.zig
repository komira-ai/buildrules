//! A Zig test that fails by design (ci/faulty/BUCK): the input of `//ci/faulty:host_run_of_a_failing_test`, whose run must be red, and of the
//! `zig_exe` targets behind it, which must not exist.
test "this zig test fails by design" {
    return error.FailsByDesign;
}
