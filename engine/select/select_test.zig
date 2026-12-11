//! The tests of the `select` module, one file each: the globals and their values (functions_test.zig), the coercion of a select as a
//! table (cases_test.zig over cases.tsv) and its properties (coerce_test.zig), and its printing (json_test.zig); kit_test.zig is what
//! they share.

test {
    _ = @import("cases_test.zig");
    _ = @import("coerce_test.zig");
    _ = @import("functions_test.zig");
    _ = @import("json_test.zig");
}
