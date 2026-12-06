//! Every case of every part, in one test program: the coverage of the package is the blocks that ran in it, so a block that one part's cases run and
//! another's do not is counted once (rules/coverage/README.md, "Zig coverage").
test {
    _ = @import("pb_test.zig");
    _ = @import("hpack_test.zig");
    _ = @import("h2_test.zig");
    _ = @import("reapi_test.zig");
    _ = @import("proxy_test.zig");
    _ = @import("server_test.zig");
    _ = @import("driver_test.zig");
    _ = @import("pin_test.zig");
}
