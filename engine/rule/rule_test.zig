//! The tests of the `rule` module, one file each: `rule()` and the rules it makes (spec_test.zig), a package and its nodes, files and
//! validity set (package_test.zig), the natives (natives_test.zig), `npm_lock()` and `npm_script()` (npm_test.zig), the JSON of targets
//! (json_test.zig), the `targets` command (targets_test.zig), package files and package values (package_file_test.zig), `plugins` (plugins_test.zig),
//! visibility and `within_view` (visibility_test.zig), `transition()` (transition_test.zig), what a host gives an evaluation
//! (host_test.zig), the execution groups a rule declares (exec_groups_test.zig), a package of an external cell and `globals` as a file of a cell (cells_test.zig), `.bzl` files loaded in turn (modules_test.zig), the natives of load_natives.zig and the stubs (load_natives_test.zig), and `call_stack()` (call_stack_test.zig);
//! kit_test.zig is what they share.

test {
    _ = @import("call_stack_test.zig");
    _ = @import("cells_test.zig");
    _ = @import("exec_groups_test.zig");
    _ = @import("host_test.zig");
    _ = @import("json_test.zig");
    _ = @import("load_natives_test.zig");
    _ = @import("modules_test.zig");
    _ = @import("natives_test.zig");
    _ = @import("npm_test.zig");
    _ = @import("package_file_test.zig");
    _ = @import("package_test.zig");
    _ = @import("plugins_test.zig");
    _ = @import("spec_test.zig");
    _ = @import("targets_test.zig");
    _ = @import("transition_test.zig");
    _ = @import("visibility_test.zig");
}
