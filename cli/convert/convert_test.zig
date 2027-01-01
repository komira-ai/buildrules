//! The tests of `buildrules convert` (cli/convert), one file each: the command line (args_test.zig), the walk (walk_test.zig), the scan
//! for refused constructs and its table (refused_test.zig), the conversion (convert_cmd_test.zig), `--check` (check_test.zig), and the
//! file system the command is given (fs_test.zig).
test {
    _ = @import("args_test.zig");
    _ = @import("walk_test.zig");
    _ = @import("refused_test.zig");
    _ = @import("convert_cmd_test.zig");
    _ = @import("check_test.zig");
    _ = @import("fs_test.zig");
}
