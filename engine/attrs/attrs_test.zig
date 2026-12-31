//! The tests of the `attrs` module, one file each: Buck2's cases as a table (cases_test.zig), the node value (node_value_test.zig) and
//! the coercion's properties (coerce_test.zig), the dependency kinds' properties (deps_test.zig), the value of `attrs.arg` and its macros
//! (macros_test.zig), execution groups and the attributes that name one (exec_group_test.zig), the coercion of queries and their target literals (query_test.zig), transition objects in the attributes that take one (transition_test.zig); kit_test.zig is what they share.

test {
    _ = @import("cases_test.zig");
    _ = @import("coerce_test.zig");
    _ = @import("deps_test.zig");
    _ = @import("exec_group_test.zig");
    _ = @import("macros_test.zig");
    _ = @import("node_value_test.zig");
    _ = @import("query_test.zig");
    _ = @import("transition_test.zig");
}
