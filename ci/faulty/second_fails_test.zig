//! Two Zig cases, the second of which fails by design: the split file of `zig_test_shard_with_a_failing_case` (ci/faulty/BUCK), one action per case.
test "this zig test passes in the first shard" {}

test "this zig test fails by design in the second shard" {
    return error.FailsByDesign;
}
