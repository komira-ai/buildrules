//! Every case of every part, in one test program: the coverage of the package is the blocks that ran in it (rules/coverage/README.md, "Zig
//! coverage"), so a block one part's cases run and another's do not is counted once.
test {
    _ = @import("asserts_test.zig");
    _ = @import("chunks_test.zig");
    _ = @import("errors_test.zig");
    _ = @import("exclusions_test.zig");
    _ = @import("expect_test.zig");
    _ = @import("fake_test.zig");
    _ = @import("ours_test.zig");
    _ = @import("pins_test.zig");
    _ = @import("ratchet_test.zig");
    _ = @import("stub_test.zig");
    _ = @import("syntax_test.zig");
}
