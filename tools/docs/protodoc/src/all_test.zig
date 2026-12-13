// SPDX-License-Identifier: Apache-2.0
//! Every test file of protodoc in one program, for the coverage figure: coverage keeps, for a source position compiled into several test
//! programs, the most blocks that ran in any one of them, so tests that each run some arms of one function count together only in one
//! program. Each file is also a test target of its own (BUCK).
test {
    _ = @import("catalog_test.zig");
    _ = @import("cli_test.zig");
    _ = @import("comments_test.zig");
    _ = @import("converge_test.zig");
    _ = @import("descriptor_test.zig");
    _ = @import("encode_test.zig");
    _ = @import("operator_test.zig");
    _ = @import("fixture_test.zig");
    _ = @import("pool_test.zig");
    _ = @import("regex_test.zig");
    _ = @import("render_cases_test.zig");
    _ = @import("render_md_test.zig");
    _ = @import("schema_test.zig");
    _ = @import("set_test.zig");
    _ = @import("validator_keywords_test.zig");
    _ = @import("validator_test.zig");
    _ = @import("wire_test.zig");
}
