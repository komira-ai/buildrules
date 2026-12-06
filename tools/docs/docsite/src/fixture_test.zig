//! The fixture site (testdata/site/README.md) as files, for the tests that render it: dist_test.zig, cli_test.zig and main_test.zig.
//! Not a test of its own.

const std = @import("std");

pub const File = struct { path: []const u8, bytes: []const u8 };

fn file(comptime path: []const u8) File {
    return .{ .path = path, .bytes = @embedFile("testdata/site/" ++ path) };
}

/// The pages of the fixture, in the order of its docs.toml.
pub const pages = [_][]const u8{
    "docs/index.md",
    "docs/quickstart.md",
    "docs/install.md",
    "docs/guide/index.md",
    "docs/guide/links.md",
    "docs/guide/examples.md",
    "docs/guide/blocks.md",
    "docs/guide/diagrams.md",
    "docs/reference/flags.md",
    "docs/reference/codes.md",
    "docs/reference/output.md",
    "docs/faq.md",
};

/// Every file of the tree: docs.toml, the pages, the example files.
pub const files = [_]File{file("docs.toml")} ++ blk: {
    var out: [pages.len]File = undefined;
    inline for (pages, &out) |p, *f| f.* = file(p);
    break :blk out;
} ++ [_]File{ file("examples/logo.svg"), file("examples/site.toml") };

/// Writes the fixture site into `dir`.
pub fn write(dir: std.fs.Dir) !void {
    for (files) |f| {
        if (std.fs.path.dirname(f.path)) |d| try dir.makePath(d);
        try dir.writeFile(.{ .sub_path = f.path, .data = f.bytes });
    }
}
