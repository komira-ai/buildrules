//! The tests of `buildrules convert-config` (cli/convert_config), one file each: the `.buckconfig` reader (buckconfig_test.zig), the scan
//! for reads (scan_test.zig), the keys declared from them (keys_test.zig), the mapping (map_test.zig), the command (cmd_test.zig), and
//! this repository's `.buckconfig` converted (repo_test.zig).
test {
    _ = @import("buckconfig_test.zig");
    _ = @import("scan_test.zig");
    _ = @import("keys_test.zig");
    _ = @import("map_test.zig");
    _ = @import("cmd_test.zig");
    _ = @import("repo_test.zig");
}
