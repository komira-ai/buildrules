//! The provider format's bytes (provider_format.zig): a document holding every tag and every choice of each byte that holds one is
//! written and read back equal, and to the same bytes; its bytes cut anywhere are refused at the cut; each other refusal of the reader,
//! at the byte it names; the version a document is written as and read in; artifact tags and the values they tag; the canonical order
//! of the nodes; and a chain of ten thousand nodes written and read on a small stack.

const std = @import("std");
const Allocator = std.mem.Allocator;
const format = @import("provider_format.zig");
const record = @import("actions").record;
const kit = @import("provider_kit_test.zig");
const t = std.testing;
const V = format.Value;

// ---------------------------------------------------------------------------------------------------------------------------------
// A document of every tag.

const source: format.Artifact = .{
    .base = .{ .source = .{ .cell = "root", .package = "pkg", .path = "a.c" } },
    .projected = "inc/x.h",
    .hidden = 1,
    .associated = &.{.{ .base = .{ .source = .{ .cell = "root", .package = "", .path = "b" } } }},
};
const output_by_step: format.Artifact = .{ .base = .{ .output = .{
    .owner = "root//pkg:t (cfg)",
    .step = 2,
    .path = "dir/out",
    .hidden = 1,
    .type = .directory,
    .content_based = true,
    .binding = .{ .dynamic = 3 },
    .tree = [_]u8{0xab} ** 32,
} } };
const output_by_action: format.Artifact = .{ .base = .{ .output = .{ .owner = "root//pkg:t (cfg)", .path = "f.txt", .type = .file, .content_based = false, .binding = .{ .action = 7 } } } };
const output_either: format.Artifact = .{ .base = .{ .output = .{ .owner = "root//pkg:u (cfg)", .path = "e", .type = .file_or_directory, .content_based = true, .binding = .{ .action = 0 } } } };

const relative: V = .{ .artifact = &source };
const plain_args: format.CmdArgs = .{ .items = &.{ .{ .string = "a" }, .{ .artifact = &output_by_action } }, .hidden = &.{.{ .artifact = &source }} };
const full_args: format.CmdArgs = .{ .items = &.{.{ .string = "x" }}, .options = .{
    .relative_to = &relative,
    .relative_to_parent = 1,
    .absolute_prefix = "/p/",
    .absolute_suffix = ".s",
    .parent = 2,
    .ignore_artifacts = true,
    .salt_hidden = true,
    .delimiter = ",",
    .format = "--x={}",
    .prepend = "-I",
    .quote = true,
    .replacements = &.{ .{ .pattern = "a+", .replacement = "b" }, .{ .pattern = "c", .replacement = "" } },
} };
const default_options: format.CmdArgs = .{ .options = .{} };

const plain_fields = [_]format.Field{
    .{ .name = "none", .value = .none },
    .{ .name = "yes", .value = .{ .bool = true } },
    .{ .name = "no", .value = .{ .bool = false } },
    .{ .name = "ints", .value = .{ .list = &.{ .{ .int = 0 }, .{ .int = -1 }, .{ .int = 1 }, .{ .int = std.math.maxInt(i64) }, .{ .int = std.math.minInt(i64) }, .{ .int = 300 } } } },
    .{ .name = "big", .value = .{ .tuple = &.{
        .{ .big_int = .{ .negative = false, .magnitude = &.{ 0, 0, 0, 0, 0, 0, 0, 0x80 } } },
        .{ .big_int = .{ .negative = true, .magnitude = &.{ 1, 0, 0, 0, 0, 0, 0, 0x80 } } },
        .{ .big_int = .{ .negative = false, .magnitude = &.{ 1, 2, 3, 4, 5, 6, 7, 8, 9 } } },
    } } },
    .{ .name = "floats", .value = .{ .list = &.{ .{ .float = format.floatBits(1.5) }, .{ .float = format.floatBits(std.math.nan(f64)) }, .{ .float = format.floatBits(-0.0) } } } },
    .{ .name = "text", .value = .{ .string = "h\xc3\xa9\x00\xff" } },
    .{ .name = "dict", .value = .{ .dict = &.{ .{ .key = .{ .string = "b" }, .value = .{ .int = 1 } }, .{ .key = .{ .string = "a" }, .value = .none } } } },
    .{ .name = "set", .value = .{ .set = &.{ .{ .int = 2 }, .{ .int = 1 } } } },
    .{ .name = "struct", .value = .{ .structure = &.{ .{ .name = "z", .value = .{ .int = 1 } }, .{ .name = "a", .value = .{ .list = &.{} } } } } },
    .{ .name = "records", .value = .{ .list = &.{
        .{ .record = .{ .type_name = "R", .fields = &.{.{ .name = "a", .value = .{ .int = 1 } }} } },
        .{ .record = .{ .type_name = null, .fields = &.{} } },
    } } },
    .{ .name = "enums", .value = .{ .list = &.{
        .{ .enum_value = .{ .type_name = "E", .index = 1, .value = "y" } },
        .{ .enum_value = .{ .type_name = null, .index = 0, .value = "x" } },
    } } },
    .{ .name = "range", .value = .{ .range = .{ .start = 10, .stop = -3, .step = -2 } } },
    .{ .name = "inner", .value = .{ .provider = .{ .module = "root//defs.bzl", .name = "InnerInfo", .fields = &.{.{ .name = "x", .value = .{ .int = 1 } }} } } },
    .{ .name = "sub", .value = .{ .dict = &.{.{ .key = .{ .string = "s" }, .value = .{ .collection = &.{
        .{ .module = "", .name = "DefaultInfo", .fields = &.{.{ .name = "default_outputs", .value = .{ .list = &.{} } }} },
        .{ .module = "root//defs.bzl", .name = "InnerInfo", .fields = &.{} },
    } } }} } },
    .{ .name = "labels", .value = .{ .list = &.{
        .{ .label = .{ .form = .providers, .text = "root//pkg:t[s] (cfg)" } },
        .{ .label = .{ .form = .configured_target, .text = "root//pkg:t (cfg) (exec)" } },
        .{ .label = .{ .form = .target, .text = "root//pkg:t (cfg)" } },
        .{ .label = .{ .form = .unconfigured, .text = "root//pkg:t[s] (cfg)" } },
    } } },
    .{ .name = "dep", .value = .{ .dependency = "root//pkg:d (cfg)" } },
    .{ .name = "package", .value = .{ .cell_path = "root//pkg" } },
    .{ .name = "artifacts", .value = .{ .list = &.{ .{ .artifact = &source }, .{ .output_artifact = &output_by_step }, .{ .artifact = &output_by_action }, .{ .artifact = &output_either } } } },
    .{ .name = "args", .value = .{ .list = &.{ .{ .cmd_args = &plain_args }, .{ .cmd_args = &full_args }, .{ .cmd_args = &default_options } } } },
    .{ .name = "set_node", .value = .{ .tset = 2 } },
    .{ .name = "projections", .value = .{ .list = &.{
        .{ .projection = .{ .kind = .args, .node = 2, .index = 0, .ordering = .preorder } },
        .{ .projection = .{ .kind = .json, .node = 0, .index = 1, .ordering = .postorder } },
        .{ .projection = .{ .kind = .args, .node = 1, .index = 0, .ordering = .topological } },
        .{ .projection = .{ .kind = .json, .node = 2, .index = 0, .ordering = .bfs } },
        .{ .projection = .{ .kind = .args, .node = 2, .index = 0, .ordering = .dfs } },
    } } },
    .{ .name = "functions", .value = .{ .list = &.{
        .{ .function = .{ .kind = .def, .module = "root//defs.bzl", .name = "helper" } },
        .{ .function = .{ .kind = .rule, .module = "root//defs.bzl", .name = "r" } },
        .{ .function = .{ .kind = .transitive_set, .module = "root//defs.bzl", .name = "S" } },
    } } },
    .{ .name = "dynamic", .value = .{ .dynamic_value = .{ .owner = "root//pkg:t (cfg)", .step = 4 } } },
    .{ .name = "objects", .value = .{ .list = &.{
        .{ .object = .{ .kind = .validation_spec, .fields = &.{ .{ .name = "name", .value = .{ .string = "v" } }, .{ .name = "validation_result", .value = .{ .artifact = &source } }, .{ .name = "optional", .value = .{ .bool = false } } } } },
        .{ .object = .{ .kind = .command_executor_config, .fields = &.{.{ .name = "local_enabled", .value = .{ .bool = true } }} } },
        .{ .object = .{ .kind = .required_test_local_resource, .fields = &.{.{ .name = "name", .value = .{ .string = "r" } }} } },
        .{ .object = .{ .kind = .command_line_inputs, .fields = &.{.{ .name = "artifacts", .value = .{ .list = &.{} } }} } },
        .{ .object = .{ .kind = .write_json_cli_args, .fields = &.{.{ .name = "content", .value = .none }} } },
        .{ .object = .{ .kind = .resolved_string_with_macros, .fields = &.{.{ .name = "parts", .value = .{ .list = &.{ .{ .string = "-I" }, .{ .structure = &.{ .{ .name = "write_to_file", .value = .{ .bool = false } }, .{ .name = "source", .value = .{ .artifact = &source } } } } } } }} } },
        .{ .object = .{ .kind = .project_root, .fields = &.{} } },
        .{ .object = .{ .kind = .cell_root, .fields = &.{.{ .name = "cell", .value = .{ .string = "root" } }} } },
    } } },
    .{ .name = "tags", .value = .{ .list = &.{
        .{ .artifact_tag = tag_a },
        .{ .tagged = &.{ .tag = tag_a, .kind = .command_line, .inputs_only = false, .value = .{ .cmd_args = &plain_args } } },
        .{ .tagged = &.{ .tag = tag_b, .kind = .value, .inputs_only = true, .value = .{ .list = &.{ .{ .tset = 0 }, .{ .artifact_tag = tag_b } } } } },
    } } },
};

const tag_a: format.ArtifactTag = .{ .owner = "root//pkg:t (cfg)", .index = 0 };
const tag_b: format.ArtifactTag = .{ .owner = "root//pkg:t (cfg)/__dynamic_2__", .index = 7 };

const rich_nodes = [_]format.Node{
    .{ .definition = .{ .module = "root//defs.bzl", .name = "S" }, .owner = "root//pkg:t (cfg)", .ordinal = 0, .value = .{ .int = 1 }, .projections = &.{ .{ .string = "p0" }, .{ .string = "p1" } }, .reductions = &.{.{ .int = 0 }} },
    .{ .definition = .{ .module = "root//defs.bzl", .name = "S" }, .owner = "root//pkg:t (cfg)", .ordinal = 1, .children = &.{0}, .reductions = &.{.{ .tset = 0 }} },
    .{ .definition = .{ .module = "root//defs.bzl", .name = "S" }, .owner = "root//pkg:t (cfg)", .ordinal = 2, .value = .{ .list = &.{.{ .projection = .{ .kind = .args, .node = 1, .index = 0, .ordering = .preorder } }} }, .projections = &.{.{ .cmd_args = &plain_args }} },
};

const write_record: record.Record = .{
    .category = "write",
    .identifier = "out.txt",
    .inputs = &.{},
    .outputs = &.{.{ .path = "buck-out/out.txt", .type = .file, .content_based = false }},
    .payload = .{ .write = .{ .content = "hi" } },
};

/// Every tag, every choice of each byte that holds one, an option given and not, three nodes (one refers to another by a projection
/// in its value, one by a reduction) and one action.
const rich: format.Document = .{
    .nodes = &rich_nodes,
    .providers = &.{
        .{ .module = "root//defs.bzl", .name = "PlainInfo", .fields = &plain_fields },
        .{ .module = "", .name = "DefaultInfo", .fields = &.{} },
    },
    .actions = &.{write_record},
};

test "provider format: a document of every tag reads back equal, and is written to the same bytes again" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try format.encode(a, rich);
    var diag: format.Diagnostic = .{};
    const back = try format.decode(a, bytes, &diag);
    try t.expectEqualStrings(try kit.describe(a, rich), try kit.describe(a, back));
    try t.expectEqualSlices(u8, bytes, try format.encode(a, back));
    try t.expectEqualStrings("PRV\x02\x03", bytes[0..5]);
}

test "provider format: two writes of equal documents give equal bytes, and a document's bytes do not hold where it is in memory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const once = try format.encode(a, rich);
    // The same document copied value by value: other slices, other pointers.
    var diag: format.Diagnostic = .{};
    const copy = try format.decode(a, try a.dupe(u8, once), &diag);
    try t.expectEqualSlices(u8, once, try format.encode(a, copy));
    try t.expectEqualSlices(u8, once, try format.encode(a, rich));
}

test "provider format: a dict keeps its order, and the same entries in another order are other bytes that read back in that order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ba = try format.encode(a, try one(a, .{ .dict = &.{ .{ .key = .{ .string = "b" }, .value = .{ .int = 1 } }, .{ .key = .{ .string = "a" }, .value = .{ .int = 2 } } } }));
    const ab = try format.encode(a, try one(a, .{ .dict = &.{ .{ .key = .{ .string = "a" }, .value = .{ .int = 2 } }, .{ .key = .{ .string = "b" }, .value = .{ .int = 1 } } } }));
    try t.expect(!std.mem.eql(u8, ab, ba));
    try t.expectEqualStrings("provider :P f={\"b\": 1, \"a\": 2}\n", try kit.read(a, ba));
    try t.expectEqualStrings("provider :P f={\"a\": 2, \"b\": 1}\n", try kit.read(a, ab));
}

test "provider format: a varint is written in its shortest form, an int as its zigzag varint, a float as its bits with one NaN" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { v: V, bytes: []const u8 };
    const cases = comptime [_]Case{
        .{ .v = .{ .int = 0 }, .bytes = "\x03\x00" },
        .{ .v = .{ .int = -1 }, .bytes = "\x03\x01" },
        .{ .v = .{ .int = 1 }, .bytes = "\x03\x02" },
        .{ .v = .{ .int = 64 }, .bytes = "\x03\x80\x01" },
        .{ .v = .{ .int = std.math.minInt(i64) }, .bytes = "\x03\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01" },
        .{ .v = .{ .float = format.floatBits(1.0) }, .bytes = "\x05\x00\x00\x00\x00\x00\x00\xf0\x3f" },
        .{ .v = .{ .float = format.floatBits(-std.math.nan(f64)) }, .bytes = "\x05\x00\x00\x00\x00\x00\x00\xf8\x7f" },
        .{ .v = .{ .float = 0xfff0000000000001 }, .bytes = "\x05\x00\x00\x00\x00\x00\x00\xf8\x7f" },
        .{ .v = .{ .string = "" }, .bytes = "\x06\x00" },
    };
    inline for (cases) |c| try t.expectEqualSlices(u8, oneBytes(c.bytes), try format.encode(a, try one(a, c.v)));
}

test "provider format: an action record that record.encode refuses is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var bad = write_record;
    bad.outputs = &.{};
    try t.expectError(error.Inconsistent, format.encode(arena.allocator(), .{ .actions = &.{bad} }));
}

test "provider format: every allocation of a write and of a read refused in turn gives out of memory, then the document" {
    const Run = struct {
        pub fn run(_: @This(), a: Allocator) !void {
            const bytes = try format.encode(a, rich);
            var diag: format.Diagnostic = .{};
            _ = try format.decode(a, bytes, &diag);
        }
    };
    try kit.everyAllocationFails(Run{});
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Refusals.

/// A document of one provider `:P` with one field `f` holding `v`, made in `a`.
fn one(a: Allocator, v: V) Allocator.Error!format.Document {
    const fields = try a.dupe(format.Field, &.{.{ .name = "f", .value = v }});
    return .{ .providers = try a.dupe(format.Instance, &.{.{ .module = "", .name = "P", .fields = fields }}) };
}

/// The bytes of `one`'s document, its field holding the value whose bytes are `v`: the value starts at byte 12.
fn oneBytes(comptime v: []const u8) []const u8 {
    return head ++ v ++ "\x00";
}

const head = "PRV\x01" ++ "\x00" ++ "\x01" ++ "\x00" ++ "\x01P" ++ "\x01" ++ "\x01f";
const at_value = head.len;

/// `oneBytes` in version 2.
fn oneBytes2(comptime v: []const u8) []const u8 {
    return comptime "PRV\x02" ++ oneBytes(v)[4..];
}

fn expectRefused(bytes: []const u8, want: format.DecodeError, offset: usize) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var diag: format.Diagnostic = .{};
    try t.expectError(want, format.decode(arena.allocator(), bytes, &diag));
    try t.expectEqual(offset, diag.offset);
}

/// What `format.explain` writes of `e` and `d`, made in `a`.
fn explained(a: Allocator, e: format.DecodeError, d: format.Diagnostic) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    try format.explain(&out.writer, e, d);
    return out.written();
}

test "provider format: an unknown version is refused by name, and bytes that are not the format by their first bytes" {
    for ([_]u8{ 0, 3, 255 }) |v| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var diag: format.Diagnostic = .{};
        const bytes = [_]u8{ 'P', 'R', 'V', v, 0, 0, 0 };
        try t.expectError(error.UnknownVersion, format.decode(arena.allocator(), &bytes, &diag));
        try t.expectEqual(v, diag.version);
        try t.expectEqual(3, diag.offset);
        const want = try std.fmt.allocPrint(arena.allocator(), "provider format: version {d} is not one this reader reads (it reads versions 1 and 2)", .{v});
        try t.expectEqualStrings(want, try explained(arena.allocator(), error.UnknownVersion, diag));
    }
    try expectRefused("PRX\x01\x00\x00\x00", error.BadMagic, 0);
    var scratch = std.heap.ArenaAllocator.init(t.allocator);
    defer scratch.deinit();
    try t.expectEqualStrings("provider format: the bytes do not begin with `PRV`", try explained(scratch.allocator(), error.BadMagic, .{}));
}

test "provider format: bytes cut at any byte are refused at the cut, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const bytes = try format.encode(arena.allocator(), rich);
    for (0..bytes.len) |n| {
        var cut = std.heap.ArenaAllocator.init(t.allocator);
        defer cut.deinit();
        var diag: format.Diagnostic = .{};
        try t.expectError(error.Truncated, format.decode(cut.allocator(), bytes[0..n], &diag));
        try t.expectEqual(n, diag.offset);
    }
    try t.expectEqualStrings("provider format: the bytes end at byte 37, inside a field", try explained(arena.allocator(), error.Truncated, .{ .offset = 37 }));
}

test "provider format: a count longer than the bytes left is refused as bytes cut short, before anything is made of it" {
    // A list of 2^40 elements in a file of 20 bytes.
    try expectRefused(oneBytes("\x07\x80\x80\x80\x80\x80\x20"), error.Truncated, at_value + 8);
}

test "provider format: bytes after the last action record are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const bytes = try format.encode(arena.allocator(), try one(arena.allocator(), .none));
    const more = try std.mem.concat(arena.allocator(), u8, &.{ bytes, "\x00" });
    try expectRefused(more, error.TrailingBytes, bytes.len);
    try t.expectEqualStrings("provider format: TrailingBytes at byte 14", try explained(arena.allocator(), error.TrailingBytes, .{ .offset = 14 }));
}

test "provider format: a varint not in its shortest form, past 64 bits, or past its field is refused where it starts" {
    try expectRefused(oneBytes("\x03\x80\x00"), error.NonMinimalVarint, at_value + 1);
    try expectRefused(oneBytes("\x03\x81\x80\x00"), error.NonMinimalVarint, at_value + 1);
    try expectRefused(oneBytes("\x03\xff\xff\xff\xff\xff\xff\xff\xff\xff\x02"), error.VarintOverflow, at_value + 1);
    try expectRefused(oneBytes("\x03\xff\xff\xff\xff\xff\xff\xff\xff\xff\x80"), error.VarintOverflow, at_value + 1);
    // An enum's index past 32 bits.
    try expectRefused(oneBytes("\x0d\x00\x80\x80\x80\x80\x10\x00"), error.VarintOverflow, at_value + 2);
}

test "provider format: a tag no tag has is refused, and so is each byte holding a choice that holds none of its values" {
    try expectRefused(oneBytes("\x00"), error.UnknownTag, at_value);
    try expectRefused(oneBytes("\x1e"), error.UnknownTag, at_value);
    try expectRefused(oneBytes2("\x1e"), error.UnknownTag, at_value);
    // A label's form, a projection's kind, an object's kind, a function's kind.
    try expectRefused(oneBytes("\x11\x00\x00"), error.UnknownValue, at_value + 1);
    try expectRefused(oneBytes("\x11\x05\x00"), error.UnknownValue, at_value + 1);
    try expectRefused(oneBytes("\x18\x03"), error.UnknownValue, at_value + 1);
    try expectRefused(oneBytes("\x1b\x07\x00"), error.UnknownValue, at_value + 1);
    try expectRefused(oneBytes2("\x1b\x09\x00"), error.UnknownValue, at_value + 1);
    try expectRefused(oneBytes("\x19\x04\x00\x00"), error.UnknownValue, at_value + 1);
    // An artifact's base, an output's type and binding.
    try expectRefused(oneBytes("\x14\x03"), error.UnknownValue, at_value + 1);
    try expectRefused(oneBytes("\x14\x02\x00\x00\x00\x00\x03"), error.UnknownValue, at_value + 6);
    try expectRefused(oneBytes("\x14\x02\x00\x00\x00\x00\x01\x00\x03"), error.UnknownValue, at_value + 8);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("provider format: UnknownValue at byte 13", try explained(arena.allocator(), error.UnknownValue, .{ .offset = 13 }));
}

/// What `format.explain` writes of the refusal of `bytes`, made in `a`; `bytes` must be refused.
fn refusal(a: Allocator, bytes: []const u8) ![]const u8 {
    var diag: format.Diagnostic = .{};
    if (format.decode(a, bytes, &diag)) |_| return error.TestUnexpectedResult else |e| return explained(a, e, diag);
}

test "provider format: a document holding an object kind its version has not is refused, naming the kind, its byte and the version" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // In bytes of version 1: the first kind past version 1's last (a kind of version 2), the byte below the first, the largest byte.
    try t.expectEqualStrings("provider format: object kind 7 at byte 13 is not one of version 1 (it has kinds 1 to 6)", try refusal(a, oneBytes("\x1b\x07\x00")));
    try t.expectEqualStrings("provider format: object kind 0 at byte 13 is not one of version 1 (it has kinds 1 to 6)", try refusal(a, oneBytes("\x1b\x00\x00")));
    try t.expectEqualStrings("provider format: object kind 255 at byte 13 is not one of version 1 (it has kinds 1 to 6)", try refusal(a, oneBytes("\x1b\xff\x00")));
    // Inside a list, the byte is the kind's own, not the list's.
    try t.expectEqualStrings("provider format: object kind 7 at byte 15 is not one of version 1 (it has kinds 1 to 6)", try refusal(a, oneBytes("\x07\x01\x1b\x07\x00")));
    // In bytes of version 2: the first kind past its last, and the byte below the first.
    try t.expectEqualStrings("provider format: object kind 9 at byte 13 is not one of version 2 (it has kinds 1 to 8)", try refusal(a, oneBytes2("\x1b\x09\x00")));
    try t.expectEqualStrings("provider format: object kind 0 at byte 13 is not one of version 2 (it has kinds 1 to 8)", try refusal(a, oneBytes2("\x1b\x00\x00")));
    // The last kind of version 1 is read in bytes of version 1.
    var diag: format.Diagnostic = .{};
    const d = try format.decode(a, oneBytes("\x1b\x06\x00"), &diag);
    try t.expectEqual(format.ObjectKind.resolved_string_with_macros, d.providers[0].fields[0].value.object.kind);
    // Another choice byte that holds none of its values is refused as before, the kind not named.
    try t.expectEqualStrings("provider format: UnknownValue at byte 13", try refusal(a, oneBytes("\x11\x05\x00")));
}

test "provider format: a projection's order past the five is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try format.encode(a, try oneNode(a, .{ .projection = .{ .kind = .args, .node = 0, .index = 0, .ordering = .dfs } }));
    const at = std.mem.lastIndexOfScalar(u8, bytes, @intFromEnum(format.Ordering.dfs)).?;
    const bad = try a.dupe(u8, bytes);
    bad[at] = 6;
    try expectRefused(bad, error.UnknownValue, at);
}

/// A document of one node (no value), which the provider `:P`'s field `f`, holding `v`, refers to, made in `a`.
fn oneNode(a: Allocator, v: V) Allocator.Error!format.Document {
    var d = try one(a, v);
    d.nodes = try a.dupe(format.Node, &.{.{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 0 }});
    return d;
}

test "provider format: a bool or an option's byte other than 0 and 1 is refused" {
    try expectRefused(oneBytes("\x02\x02"), error.BadFlag, at_value + 1);
    try expectRefused(oneBytes("\x0c\x02"), error.BadFlag, at_value + 1);
}

test "provider format: a key, an element, a field's name or a provider given twice is refused at the second" {
    // {1: None, 1: None}
    try expectRefused(oneBytes("\x09\x02\x03\x02\x01\x03\x02\x01"), error.Duplicate, at_value + 5);
    // set(1, 1)
    try expectRefused(oneBytes("\x0a\x02\x03\x02\x03\x02"), error.Duplicate, at_value + 4);
    // struct(a = None, a = None)
    try expectRefused(oneBytes("\x0b\x02\x01a\x01\x01a\x01"), error.Duplicate, at_value + 5);
    // A collection with `:Q` twice.
    try expectRefused(oneBytes("\x10\x02\x00\x01Q\x00\x00\x01Q\x00"), error.Duplicate, at_value + 6);
    // The document's providers: `:P` twice.
    try expectRefused("PRV\x01\x00\x02\x00\x01P\x00\x00\x01P\x00\x00", error.Duplicate, 10);
}

test "provider format: a node written twice is refused at the second, so a node a diamond shares is one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Two nodes alike, the providers referring to both.
    const twice = [_]format.Node{
        .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 0 },
        .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 0 },
    };
    var d = try one(a, .{ .list = &.{ .{ .tset = 0 }, .{ .tset = 1 } } });
    d.nodes = &twice;
    const bytes = try format.encode(a, d);
    const second = 5 + nodeLen(twice[0]);
    try expectRefused(bytes, error.Duplicate, second);
}

fn nodeLen(n: format.Node) usize {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const d: format.Document = .{ .nodes = &.{n}, .providers = &.{} };
    // The node's bytes: all but the header (5) and the two empty counts (2).
    return (format.encode(arena.allocator(), d) catch unreachable).len - 7;
}

test "provider format: a reference to a node at or after the one that holds it, or past the last, is refused" {
    // No node, and the providers refer to node 0.
    try expectRefused(oneBytes("\x17\x00"), error.BadReference, at_value + 1);
    try expectRefused(oneBytes("\x18\x01\x00\x00\x01"), error.BadReference, at_value + 2);
    // Node 0 a child of itself.
    try expectRefused("PRV\x01\x01\x01m\x01S\x01o\x00\x01\x00", error.BadReference, 13);
}

test "provider format: a node nothing refers to, and nodes out of the canonical order, are refused at the node" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const nodes = [_]format.Node{
        .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 0 },
        .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 1 },
    };
    // Node 1 referred to before node 0: the walk finishes it first.
    var swapped = try one(a, .{ .list = &.{ .{ .tset = 1 }, .{ .tset = 0 } } });
    swapped.nodes = &nodes;
    try expectRefused(try format.encode(a, swapped), error.OutOfOrder, 5);
    var lone = try one(a, .{ .tset = 1 });
    lone.nodes = &nodes;
    try expectRefused(try format.encode(a, lone), error.Unreferenced, 5);
    try t.expectEqualStrings("provider format: Unreferenced at byte 5", try explained(arena.allocator(), error.Unreferenced, .{ .offset = 5 }));
}

test "provider format: a value nested deeper than 1000 is refused, an artifact's associated artifacts too; one nested 999 deep is read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A field's value is at depth 1: 998 lists around None are read, 999 are refused at the None.
    const ok = try std.mem.concat(a, u8, &.{ head, "\x07\x01" ** 998, "\x01", "\x00" });
    var diag: format.Diagnostic = .{};
    _ = try format.decode(a, ok, &diag);
    try expectRefused(try std.mem.concat(a, u8, &.{ head, "\x07\x01" ** 999, "\x01", "\x00" }), error.TooDeep, at_value + 2 * 999);
    // A source artifact whose one associated artifact has one, and so on.
    const link = "\x01\x00\x00\x00" ++ "\x00\x00" ++ "\x01";
    const last = "\x01\x00\x00\x00" ++ "\x00\x00" ++ "\x00";
    try expectRefused(try std.mem.concat(a, u8, &.{ head, "\x14", link ** 999, last, "\x00" }), error.TooDeep, at_value + 1 + link.len * 999);
}

test "provider format: a value with a form its encoding does not have is refused" {
    // A NaN other than the quiet one.
    try expectRefused(oneBytes("\x05\x01\x00\x00\x00\x00\x00\xf8\x7f"), error.NonCanonical, at_value);
    // A big int that fits in 64 bits, with a zero byte last, with no byte; -2^63 fits too.
    try expectRefused(oneBytes("\x04\x00\x01\x01"), error.NonCanonical, at_value + 2);
    try expectRefused(oneBytes("\x04\x00\x02\x01\x00"), error.NonCanonical, at_value + 2);
    try expectRefused(oneBytes("\x04\x00\x00"), error.NonCanonical, at_value + 2);
    try expectRefused(oneBytes("\x04\x01\x08\x00\x00\x00\x00\x00\x00\x00\x80"), error.NonCanonical, at_value + 2);
    try expectRefused(oneBytes("\x04\x00\x08\xff\xff\xff\xff\xff\xff\xff\x7f"), error.NonCanonical, at_value + 2);
    // A range with a step of 0.
    try expectRefused(oneBytes("\x0e\x00\x02\x00"), error.NonCanonical, at_value);
    // A node with no value and projected values.
    try expectRefused("PRV\x01\x01\x01m\x01S\x01o\x00\x00\x00\x01\x01\x00", error.NonCanonical, 14);
}

test "provider format: an action record that is not one is refused, naming the record's own refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var diag: format.Diagnostic = .{};
    try t.expectError(error.BadAction, format.decode(arena.allocator(), "PRV\x01\x00\x00\x01\x04TACX", &diag));
    try t.expectEqual(7, diag.offset);
    try t.expectEqual(error.BadMagic, diag.action.?);
    try t.expectEqualStrings("provider format: the action record at byte 7 is not one: BadMagic", try explained(arena.allocator(), error.BadAction, diag));
    try t.expectEqualStrings("provider format: out of memory", try explained(arena.allocator(), error.OutOfMemory, .{}));
}

test "provider format: an action record is read back equal, its bytes those record.encode gives" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try format.encode(a, .{ .actions = &.{write_record} });
    const tact = try record.encode(a, write_record);
    // The record is a string: its length (one byte, the record being shorter than 128 bytes) at byte 7, its bytes after.
    try t.expectEqual(tact.len, bytes[7]);
    try t.expectEqualSlices(u8, bytes[8..], tact);
    var diag: format.Diagnostic = .{};
    const back = try format.decode(a, bytes, &diag);
    try t.expectEqualStrings("action write out.txt\n", try kit.describe(a, back));
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Artifact tags and the version a document is written as.

/// The bytes of an artifact tag of the owner `o` numbered `n` (below 128), as a value.
fn tagBytes(comptime n: u8) []const u8 {
    return "\x1c\x01o" ++ [_]u8{n};
}

test "provider format: an artifact tag read back is the tag written: tags of one owner with other numbers, or of other owners, stay two, and one tag held twice is one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const first: format.ArtifactTag = .{ .owner = "root//pkg:t (cfg)", .index = 0 };
    const next: format.ArtifactTag = .{ .owner = "root//pkg:t (cfg)", .index = 1 };
    const step: format.ArtifactTag = .{ .owner = "root//pkg:t (cfg)/__dynamic_0__", .index = 0 };
    const held = try one(a, .{ .list = &.{ .{ .artifact_tag = first }, .{ .artifact_tag = next }, .{ .artifact_tag = step }, .{ .artifact_tag = first } } });
    var diag: format.Diagnostic = .{};
    const back = (try format.decode(a, try format.encode(a, held), &diag)).providers[0].fields[0].value.list;
    const Same = struct {
        fn same(x: format.Value, y: format.Value) bool {
            return std.mem.eql(u8, x.artifact_tag.owner, y.artifact_tag.owner) and x.artifact_tag.index == y.artifact_tag.index;
        }
    };
    try t.expect(Same.same(back[0], back[3]));
    try t.expect(!Same.same(back[0], back[1]));
    try t.expect(!Same.same(back[0], back[2]));
    try t.expectEqualStrings("root//pkg:t (cfg)/__dynamic_0__", back[2].artifact_tag.owner);
    // As a dict's keys and a set's elements: three tags are three, one tag twice is refused at the second.
    const keyed = try one(a, .{ .dict = &.{ .{ .key = .{ .artifact_tag = first }, .value = .none }, .{ .key = .{ .artifact_tag = next }, .value = .none }, .{ .key = .{ .artifact_tag = step }, .value = .none } } });
    try t.expectEqual(3, (try format.decode(a, try format.encode(a, keyed), &diag)).providers[0].fields[0].value.dict.len);
    try expectRefused(oneBytes2("\x09\x02" ++ tagBytes(0) ++ "\x01" ++ tagBytes(0) ++ "\x01"), error.Duplicate, at_value + 7);
    try expectRefused(oneBytes2("\x0a\x02" ++ tagBytes(1) ++ tagBytes(1)), error.Duplicate, at_value + 6);
    _ = try format.decode(a, oneBytes2("\x0a\x02" ++ tagBytes(0) ++ tagBytes(1)), &diag);
}

test "provider format: a document that holds no artifact tag is written as version 1, one that holds one anywhere as version 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(1, (try format.encode(a, try one(a, .{ .list = &.{ .none, .{ .string = "s" } } })))[3]);
    try t.expectEqual(1, (try format.encode(a, .{}))[3]);
    try t.expectEqual(2, (try format.encode(a, try one(a, .{ .artifact_tag = tag_a })))[3]);
    const tagged: format.Tagged = .{ .tag = tag_a, .kind = .value, .inputs_only = false, .value = .none };
    try t.expectEqual(2, (try format.encode(a, try one(a, .{ .dict = &.{.{ .key = .none, .value = .{ .tagged = &tagged } }} })))[3]);
    // A tag in a node's projected value alone.
    try t.expectEqual(2, (try format.encode(a, try twoNodes(a, .none, &.{.{ .artifact_tag = tag_a }}, &.{})))[3]);
    // A version 2 document read back is written as version 2 again.
    var diag: format.Diagnostic = .{};
    const bytes = try format.encode(a, try one(a, .{ .tagged = &tagged }));
    try t.expectEqualSlices(u8, bytes, try format.encode(a, try format.decode(a, bytes, &diag)));
}

test "provider format: bytes of version 1 holding a tag of version 2 are refused as a tag they have not, bytes of version 2 holding none as not canonical" {
    try expectRefused(oneBytes(tagBytes(0)), error.UnknownTag, at_value);
    try expectRefused(oneBytes("\x1d\x01o\x00\x01\x00\x01"), error.UnknownTag, at_value);
    try expectRefused(oneBytes("\x07\x01" ++ tagBytes(0)), error.UnknownTag, at_value + 2);
    try expectRefused(oneBytes2("\x01"), error.NonCanonical, 3);
    try expectRefused("PRV\x02\x00\x00\x00", error.NonCanonical, 3);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var diag: format.Diagnostic = .{};
    _ = try format.decode(arena.allocator(), oneBytes2(tagBytes(0)), &diag);
    try t.expectEqualStrings("provider format: NonCanonical at byte 3", try explained(arena.allocator(), error.NonCanonical, .{ .offset = 3 }));
}

test "provider format: a tagged value's kind past the two, its byte of inputs only past 0 and 1, and a tag's number past 32 bits are refused" {
    try expectRefused(oneBytes2("\x1d\x01o\x00\x00\x00\x01"), error.UnknownValue, at_value + 4);
    try expectRefused(oneBytes2("\x1d\x01o\x00\x03\x00\x01"), error.UnknownValue, at_value + 4);
    try expectRefused(oneBytes2("\x1d\x01o\x00\x01\x02\x01"), error.BadFlag, at_value + 5);
    try expectRefused(oneBytes2("\x1c\x01o\x80\x80\x80\x80\x10"), error.VarintOverflow, at_value + 3);
    try expectRefused(oneBytes2("\x1d\x01o\x80\x80\x80\x80\x10\x01\x00\x01"), error.VarintOverflow, at_value + 3);
    // The value a tag tagged, an unknown tag.
    try expectRefused(oneBytes2("\x1d\x01o\x00\x01\x00\x1e"), error.UnknownTag, at_value + 6);
}

test "provider format: an object of the project root or a cell root is written as version 2 and read back equal; in bytes of version 1 its kind is refused, as one no kind has" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: format.Diagnostic = .{};
    // Each kind of version 2 alone makes the document version 2; one of version 1 alone leaves it version 1.
    const kinds = [_]format.ObjectKind{ .project_root, .cell_root };
    for (kinds) |k| {
        const bytes = try format.encode(a, try one(a, .{ .object = .{ .kind = k, .fields = &.{} } }));
        try t.expectEqual(2, bytes[3]);
        try t.expectEqual(@intFromEnum(k), bytes[at_value + 1]);
        const back = try format.decode(a, bytes, &diag);
        try t.expectEqual(k, back.providers[0].fields[0].value.object.kind);
        try t.expectEqualSlices(u8, bytes, try format.encode(a, back));
    }
    try t.expectEqual(1, (try format.encode(a, try one(a, .{ .object = .{ .kind = .resolved_string_with_macros, .fields = &.{} } })))[3]);
    // A cell root's name is read back as written.
    const root: format.Value = .{ .object = .{ .kind = .project_root, .fields = &.{} } };
    const cell: format.Value = .{ .object = .{ .kind = .cell_root, .fields = &.{.{ .name = "cell", .value = .{ .string = "toolchains" } }} } };
    const back = try format.decode(a, try format.encode(a, try one(a, .{ .list = &.{ root, cell } })), &diag);
    try t.expectEqualStrings("provider :P f=[project_root{}, cell_root{cell=\"toolchains\"}]\n", try kit.describe(a, back));
    // In bytes of version 1, each kind of version 2 is refused at its byte; in bytes of version 2 it is read.
    inline for (.{ "\x07", "\x08" }) |k| {
        try expectRefused(oneBytes("\x1b" ++ k ++ "\x00"), error.UnknownValue, at_value + 1);
        _ = try format.decode(a, oneBytes2("\x1b" ++ k ++ "\x00"), &diag);
    }
}

test "provider format: the value a tag tagged is a level below it, so 997 lists around a tagged None are read and 998 refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tagged = "\x1d\x01o\x00\x01\x00";
    const head2 = oneBytes2("")[0..at_value];
    var diag: format.Diagnostic = .{};
    _ = try format.decode(a, try std.mem.concat(a, u8, &.{ head2, "\x07\x01" ** 997, tagged, "\x01", "\x00" }), &diag);
    try expectRefused(try std.mem.concat(a, u8, &.{ head2, "\x07\x01" ** 998, tagged, "\x01", "\x00" }), error.TooDeep, at_value + 2 * 998 + tagged.len);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The order of the nodes.

test "provider format: the nodes are placed in the order a walk from the providers finishes them, each node's references in order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 0 refers to 3 by its value and to 1 by a reduction; 2 is a child of 1; the providers refer to 0, then 2.
    const nodes = [_]format.Node{
        .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 0, .value = .{ .tset = 3 }, .reductions = &.{.{ .tset = 1 }} },
        .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 1, .children = &.{2} },
        .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 2 },
        .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 3, .projections = &.{} },
    };
    const providers = [_]format.Instance{.{ .module = "", .name = "P", .fields = &.{.{ .name = "f", .value = .{ .list = &.{ .{ .tset = 0 }, .{ .tset = 2 } } } }} }};
    const got = try format.place(a, &nodes, &providers);
    try t.expectEqualSlices(?u32, &.{ 3, 2, 1, 0 }, got);
    // Written at those places, the references renumbered, the bytes are a document the reader takes.
    const bytes = try format.encodePlaced(a, .{ .nodes = &nodes, .providers = &providers }, &.{ 3, 2, 1, 0 });
    try t.expectEqualStrings(
        \\node 0 m:S by o #3 children [] value - projections [] reductions []
        \\node 1 m:S by o #2 children [] value - projections [] reductions []
        \\node 2 m:S by o #1 children [1] value - projections [] reductions []
        \\node 3 m:S by o #0 children [] value tset #0 projections [] reductions [tset #2]
        \\provider :P f=[tset #3, tset #1]
        \\
    , try kit.read(a, bytes));
}

test "provider format: a node a node's projected value refers to is placed before it, as one its cmd_args' relative_to refers to" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rel: V = .{ .tset = 0 };
    const args: format.CmdArgs = .{ .options = .{ .relative_to = &rel } };
    const nodes = [_]format.Node{
        .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 0 },
        .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 1, .value = .none, .projections = &.{.{ .cmd_args = &args }} },
    };
    const providers = [_]format.Instance{.{ .module = "", .name = "P", .fields = &.{.{ .name = "f", .value = .{ .tset = 1 } }} }};
    try t.expectEqualSlices(?u32, &.{ 0, 1 }, try format.place(a, &nodes, &providers));
}

/// The node `0`, as each kind of value that holds other values holds it.
const zero: format.Value = .{ .tset = 0 };
const in_field: []const format.Field = &.{.{ .name = "f", .value = zero }};
const holding_zero = [_]format.Value{
    .{ .list = &.{zero} },
    .{ .dict = &.{.{ .key = zero, .value = .none }} },
    .{ .dict = &.{.{ .key = .none, .value = zero }} },
    .{ .structure = in_field },
    .{ .record = .{ .type_name = "R", .fields = in_field } },
    .{ .object = .{ .kind = .validation_spec, .fields = in_field } },
    .{ .provider = .{ .module = "m", .name = "I", .fields = in_field } },
    .{ .collection = &.{.{ .module = "m", .name = "I", .fields = in_field }} },
    .{ .cmd_args = &.{ .items = &.{zero} } },
    .{ .cmd_args = &.{ .hidden = &.{zero} } },
    .{ .cmd_args = &.{ .options = .{ .relative_to = &zero } } },
    .{ .tagged = &.{ .tag = tag_a, .kind = .value, .inputs_only = false, .value = zero } },
};

/// Two nodes, the second referring to the first by `value`, `projections` or `reductions` as given, the providers to the second.
fn twoNodes(a: Allocator, value: ?format.Value, projections: []const format.Value, reductions: []const format.Value) !format.Document {
    const nodes = try a.dupe(format.Node, &.{
        .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 0 },
        .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = 1, .value = value, .projections = projections, .reductions = reductions },
    });
    const fields = try a.dupe(format.Field, &.{.{ .name = "f", .value = .{ .tset = 1 } }});
    return .{ .nodes = nodes, .providers = try a.dupe(format.Instance, &.{.{ .module = "", .name = "P", .fields = fields }}) };
}

test "provider format: every allocation of placing the nodes refused in turn gives out of memory, then the order: a node referred to from inside each kind of value, a projected and a reduced value, and down a chain deeper than the walk's first stack" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Run = struct {
        doc: format.Document,
        pub fn run(r: @This(), b: Allocator) !void {
            const order = try format.place(b, r.doc.nodes, r.doc.providers);
            for (order, 0..) |o, k| try t.expectEqual(@as(?u32, @intCast(k)), o);
        }
    };
    for (holding_zero) |v| try kit.everyAllocationFails(Run{ .doc = try twoNodes(a, v, &.{}, &.{}) });
    try kit.everyAllocationFails(Run{ .doc = try twoNodes(a, null, &.{zero}, &.{}) });
    try kit.everyAllocationFails(Run{ .doc = try twoNodes(a, null, &.{}, &.{zero}) });
    try kit.everyAllocationFails(Run{ .doc = try chain(a, 64) });
}

test "provider format: a float of any NaN's bits is written as the one NaN, and a writer too short for an explanation fails with it" {
    var nan = -std.math.nan(f64);
    _ = &nan;
    try t.expectEqual(format.floatBits(std.math.nan(f64)), format.floatBits(nan));
    var one_point_five: f64 = 1.5;
    _ = &one_point_five;
    try t.expectEqual(@as(u64, @bitCast(one_point_five)), format.floatBits(one_point_five));
    var buffer: [4]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buffer);
    try t.expectError(error.WriteFailed, format.explain(&w, error.Truncated, .{}));
}

const chain_length = 10_000;

/// A chain of `length` nodes, each the child of the next, the providers referring to the last.
fn chain(a: Allocator, length: u32) !format.Document {
    const nodes = try a.alloc(format.Node, length);
    for (nodes, 0..) |*n, k| {
        const children = try a.alloc(u32, @min(k, 1));
        if (k != 0) children[0] = @intCast(k - 1);
        n.* = .{ .definition = .{ .module = "m", .name = "S" }, .owner = "o", .ordinal = @intCast(k), .children = children, .value = .{ .int = @intCast(k) } };
    }
    const fields = try a.alloc(format.Field, 1);
    fields[0] = .{ .name = "f", .value = .{ .tset = length - 1 } };
    const providers = try a.alloc(format.Instance, 1);
    providers[0] = .{ .module = "", .name = "P", .fields = fields };
    return .{ .nodes = nodes, .providers = providers };
}

/// Runs `f(ctx)` on a thread whose stack is 256 KiB, a stack that a walk of ten thousand nodes by recursion overflows.
pub fn onSmallStack(ctx: anytype, comptime f: fn (@TypeOf(ctx)) anyerror!void) !void {
    const Box = struct {
        ctx: @TypeOf(ctx),
        result: anyerror!void = {},
        fn run(b: *@This()) void {
            b.result = f(b.ctx);
        }
    };
    var box: Box = .{ .ctx = ctx };
    const thread = try std.Thread.spawn(.{ .stack_size = 256 * 1024 }, Box.run, .{&box});
    thread.join();
    return box.result;
}

test "provider format: a chain of 10,000 nodes is written, placed and read on a 256 KiB stack, each node once" {
    const Run = struct {
        fn run(_: void) anyerror!void {
            var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
            defer arena.deinit();
            const a = arena.allocator();
            const d = try chain(a, chain_length);
            const bytes = try format.encode(a, d);
            var diag: format.Diagnostic = .{};
            const back = try format.decode(a, bytes, &diag);
            try t.expectEqual(chain_length, back.nodes.len);
            for (back.nodes, 0..) |n, k| try t.expectEqual(@as(i64, @intCast(k)), n.value.?.int);
        }
    };
    try onSmallStack({}, Run.run);
}
