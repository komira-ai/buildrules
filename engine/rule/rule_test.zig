//! The tests of the `rule` module, one file each: `rule()` and the rules it makes (spec_test.zig), a package and its nodes, files and
//! validity set (package_test.zig), the natives (natives_test.zig), the JSON of targets (json_test.zig) and the `targets` command
//! (targets_test.zig); kit_test.zig is what they share.

test {
    _ = @import("json_test.zig");
    _ = @import("natives_test.zig");
    _ = @import("package_test.zig");
    _ = @import("spec_test.zig");
    _ = @import("targets_test.zig");
}
