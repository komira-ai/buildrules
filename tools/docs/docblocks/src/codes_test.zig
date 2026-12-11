//! codes.zig: each name of the module is the enum or table of the docblocks file it says, so a tool that imports the module lists the
//! codes, classes and languages docblocks has.

const std = @import("std");
const codes = @import("codes.zig");
const t = std.testing;

test "the module names the enums and the table docblocks writes and runs with" {
    try t.expect(codes.manifest == @import("schema.zig").Code);
    try t.expect(codes.toml == @import("toml.zig").Code);
    try t.expect(codes.links == @import("linkcheck.zig").Code);
    try t.expectEqualStrings(@import("linkcheck.zig").listed_code, codes.listed);
    try t.expect(codes.fence == @import("info.zig").Code);
    try t.expect(codes.class == @import("results.zig").Class);
    try t.expectEqual(&@import("langs.zig").table, codes.languages);
}
