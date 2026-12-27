//! A Zig test that passes and imports a file whose own case fails by design: the split file of `zig_test_split_beside_a_failing_import` (ci/faulty/BUCK).
//! Its action runs the case below and not the imported file's.
const fails = @import("fails_test.zig");

test "this zig test passes beside the failing case of a file it imports" {
    _ = fails;
}
