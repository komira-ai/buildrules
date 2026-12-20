//! `//ci/faulty:zig_test_of_a_module_behind_a_failing_test` (ci/faulty/BUCK): a test that imports a module whose own unit test fails. It runs beside that
//! test, not after it, so it passes: the module's answer is what it returns.
const std = @import("std");
const module = @import("zig_module_behind_a_failing_test");

test "a test of an importer runs whatever the imported module's tests say" {
    try std.testing.expectEqual(@as(u32, 42), module.answer());
}
