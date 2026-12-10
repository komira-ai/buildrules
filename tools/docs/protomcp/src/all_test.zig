// SPDX-License-Identifier: Apache-2.0
//! Every unit test file of protomcp in one program, for the coverage figure: coverage keeps, for a source position compiled into several
//! test programs, the most blocks that ran in any one of them, so tests that each run some arms of one function count together only in
//! one program. Each file is also a test target of its own (BUCK). main_test.zig is not here: it runs the built program.
test {
    _ = @import("args_test.zig");
    _ = @import("calls_test.zig");
    _ = @import("catalog_test.zig");
    _ = @import("cli_test.zig");
    _ = @import("exec_test.zig");
    _ = @import("kit_test.zig");
    _ = @import("rpc_test.zig");
    _ = @import("server_test.zig");
    _ = @import("session_test.zig");
}
