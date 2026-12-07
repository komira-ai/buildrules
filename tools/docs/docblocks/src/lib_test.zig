//! lib.zig: each name of the module is the docblocks file it says, so a tool that imports the module reads docs.toml, pages and links as
//! docblocks does.

const std = @import("std");
const lib = @import("lib.zig");
const t = std.testing;

test "the module names the files docblocks checks with" {
    try t.expect(lib.toml == @import("toml.zig"));
    try t.expect(lib.schema == @import("schema.zig"));
    try t.expect(lib.scan == @import("scan.zig"));
    try t.expect(lib.markdown == @import("inline.zig"));
    try t.expect(lib.linkcheck == @import("linkcheck.zig"));
    try t.expect(lib.report == @import("report.zig"));
}
