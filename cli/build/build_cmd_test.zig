//! The tests of `buildrules build`, `test` and `run` (cli/build), one file each: the command line (args_test.zig), its reading against
//! RULES.toml (request_test.zig), where `--out` puts each output and the copy (out_test.zig), and the commands against a fake runner:
//! `build` (build_test.zig), its `--out` and `--json` (out_cmd_test.zig), `test` (test_verb_test.zig) and `run` (run_test.zig).
test {
    _ = @import("args_test.zig");
    _ = @import("request_test.zig");
    _ = @import("out_test.zig");
    _ = @import("build_test.zig");
    _ = @import("out_cmd_test.zig");
    _ = @import("test_verb_test.zig");
    _ = @import("run_test.zig");
}
