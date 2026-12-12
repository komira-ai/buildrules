//! The MCP server the docs_site macro writes for the fixture with one (rules/docs/tests/fixture_mcp, rules/docs/README.md "docs_site"),
//! read back after buck2 built it. The targets are handed to the test as the paths of their outputs: MCP_BIN and MCP_CATALOG of `docs_mcp`,
//! AGAIN_BIN and AGAIN_CATALOG of `again_mcp` (the same call under another site name), PROTOMCP the program the server is a copy of,
//! EXPECT_CATALOG the catalog written by hand and INSTRUCTIONS_PAGE the page the catalog's instructions are the text of.
//!
//! mcp_true_builds_binary_and_catalog (both files are there, the catalog named for the program, the program executable, the
//! catalog the hand-written one byte for byte and holding the instructions page whole), catalog_is_a_separate_file (the program is protomcp
//! byte for byte and holds neither the catalog nor its instructions: nothing is appended to it) and same_inputs_equal_bytes (a second site
//! with the same inputs writes the same program and the same catalog, under its own names).

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// The path in the variable `name`, as buck2 gave it (relative to the directory the test runs in).
fn path(a: Allocator, name: []const u8) ![]const u8 {
    return std.process.getEnvVarOwned(a, name);
}

/// The bytes of the file at the path in the variable `name`.
fn bytes(a: Allocator, name: []const u8) ![]const u8 {
    return std.fs.cwd().readFileAlloc(a, try path(a, name), 1 << 28);
}

test "mcp_true_builds_binary_and_catalog: the program and its catalog, the catalog named for the program and equal to the hand-written one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bin = try path(a, "MCP_BIN");
    const catalog = try path(a, "MCP_CATALOG");
    // `<site>-mcp` and `<site>-mcp.catalog.json`: the file protomcp reads when it is given no --catalog is its own name with
    // `.catalog.json` appended, in its own directory. The two are declared outputs of one target, so they are in one directory of buck-out;
    // the test is handed each where the build put it for the test's inputs (a directory of its own for each file), so it holds the names.
    try t.expectEqualStrings("docs-mcp", std.fs.path.basename(bin));
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ std.fs.path.basename(bin), ".catalog.json" }), std.fs.path.basename(catalog));
    const program = try std.fs.cwd().statFile(bin);
    try t.expectEqual(std.fs.File.Kind.file, program.kind);
    try t.expect(program.mode & 0o111 != 0);
    try t.expect(program.size > 0);
    try t.expectEqual(std.fs.File.Kind.file, (try std.fs.cwd().statFile(catalog)).kind);
    const got = try bytes(a, "MCP_CATALOG");
    try t.expectEqualStrings(try bytes(a, "EXPECT_CATALOG"), got);
    // The instructions are the text of the page, whole (a final newline too), and fit what an MCP server may tell a client.
    const page = try bytes(a, "INSTRUCTIONS_PAGE");
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, a, got, .{});
    try t.expectEqualStrings(page, parsed.object.get("instructions").?.string);
    try t.expect(page.len > 0 and page.len <= 4096);
}

test "catalog_is_a_separate_file: the program is protomcp byte for byte and holds neither the catalog nor its instructions" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const program = try bytes(a, "MCP_BIN");
    const catalog = try bytes(a, "MCP_CATALOG");
    try t.expect(program.len > catalog.len);
    // Nothing is appended to the program, or put in it: it is the executable protomcp is, whole.
    try t.expect(std.mem.eql(u8, try bytes(a, "PROTOMCP"), program));
    try t.expect(std.mem.indexOf(u8, program, catalog) == null);
    try t.expect(std.mem.indexOf(u8, program, try bytes(a, "INSTRUCTIONS_PAGE")) == null);
    try t.expect(std.mem.indexOf(u8, program, "greeter_greet") == null);
}

test "same_inputs_equal_bytes: a second site of the same inputs writes the same program and the same catalog, under its own names" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The names differ: each file is named for its site, and no site name is inside either file.
    try t.expectEqualStrings("again-mcp", std.fs.path.basename(try path(a, "AGAIN_BIN")));
    try t.expectEqualStrings("again-mcp.catalog.json", std.fs.path.basename(try path(a, "AGAIN_CATALOG")));
    try t.expect(!std.mem.eql(u8, try path(a, "AGAIN_BIN"), try path(a, "MCP_BIN")));
    const catalog = try bytes(a, "MCP_CATALOG");
    try t.expect(std.mem.eql(u8, catalog, try bytes(a, "AGAIN_CATALOG")));
    try t.expect(std.mem.eql(u8, try bytes(a, "MCP_BIN"), try bytes(a, "AGAIN_BIN")));
    try t.expect(std.mem.indexOf(u8, catalog, "again") == null);
}
