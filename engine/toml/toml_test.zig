//! The tests of the `toml` module, one file each: the parser (parse_test.zig), the lines of a tree (lines_test.zig), the writer and the
//! tree (emit_test.zig), and the toml-test corpus over both (corpus_test.zig).

test {
    _ = @import("parse_test.zig");
    _ = @import("lines_test.zig");
    _ = @import("emit_test.zig");
    _ = @import("corpus_test.zig");
}
