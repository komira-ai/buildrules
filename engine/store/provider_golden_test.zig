//! The golden files of the provider format (testdata/prv1_*.hex and prv2_*.hex, docs/provider-format.md "Golden files"): bytes
//! written by hand, each line annotated with what it holds. Each is checked both ways: the writer gives exactly those bytes for the
//! document written here, and the reader reads them back as that document. A change to the format that changes the bytes of version 1
//! or of version 2 turns these red.

const std = @import("std");
const Allocator = std.mem.Allocator;
const format = @import("provider_format.zig");
const kit = @import("provider_kit_test.zig");
const t = std.testing;

/// The bytes a golden file's text holds: its hex pairs, each line's text after a `#` left out.
fn bytesOf(a: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const data = line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len];
        var pairs = std.mem.tokenizeAny(u8, data, " \t\r");
        while (pairs.next()) |p| try out.append(a, try std.fmt.parseInt(u8, p, 16));
    }
    return out.items;
}

const Golden = struct { name: []const u8, text: []const u8, doc: format.Document, shown: []const u8 };

const owner = "root//pkg:t (cfg)";
const m = "root//defs.bzl";

const default_only: format.Document = .{ .providers = &.{.{ .module = "", .name = "DefaultInfo", .fields = &.{
    .{ .name = "sub_targets", .value = .{ .dict = &.{} } },
    .{ .name = "default_outputs", .value = .{ .list = &.{} } },
    .{ .name = "other_outputs", .value = .{ .list = &.{} } },
} }} };

const plain_data: format.Document = .{ .providers = &.{.{ .module = m, .name = "DataInfo", .fields = &.{
    .{ .name = "none", .value = .none },
    .{ .name = "flag", .value = .{ .bool = true } },
    .{ .name = "count", .value = .{ .int = -3 } },
    .{ .name = "big", .value = .{ .int = 300 } },
    .{ .name = "name", .value = .{ .string = "hello" } },
    .{ .name = "items", .value = .{ .list = &.{ .{ .int = 1 }, .{ .string = "a" } } } },
    .{ .name = "pair", .value = .{ .tuple = &.{ .{ .int = 1 }, .{ .int = 2 } } } },
    .{ .name = "map", .value = .{ .dict = &.{ .{ .key = .{ .string = "z" }, .value = .{ .int = 1 } }, .{ .key = .{ .string = "a" }, .value = .{ .int = 2 } } } } },
    .{ .name = "info", .value = .{ .structure = &.{ .{ .name = "b", .value = .{ .bool = false } }, .{ .name = "a", .value = .none } } } },
} }} };

const src: format.Artifact = .{ .base = .{ .source = .{ .cell = "root", .package = "pkg", .path = "a.c" } } };
const object: format.Artifact = .{ .base = .{ .output = .{ .owner = owner, .path = "out/t/a.o", .type = .file, .content_based = true, .binding = .{ .action = 0 } } } };
const header: format.Artifact = .{
    .base = .{ .source = .{ .cell = "root", .package = "pkg", .path = "inc/x.h" } },
    .projected = "x.h",
    .hidden = 1,
    .associated = &.{.{ .base = .{ .source = .{ .cell = "root", .package = "pkg", .path = "inc" } } }},
};
const args: format.CmdArgs = .{ .items = &.{ .{ .string = "-c" }, .{ .string = "x" } }, .hidden = &.{.{ .cell_path = "root//pkg" }} };
const artifacts: format.Document = .{ .providers = &.{.{ .module = m, .name = "FileInfo", .fields = &.{
    .{ .name = "label", .value = .{ .label = .{ .form = .providers, .text = owner } } },
    .{ .name = "src", .value = .{ .artifact = &src } },
    .{ .name = "out", .value = .{ .artifact = &object } },
    .{ .name = "header", .value = .{ .artifact = &header } },
    .{ .name = "args", .value = .{ .cmd_args = &args } },
} }} };

fn node(comptime ordinal: u32, comptime children: []const u32, comptime v: []const u8) format.Node {
    return .{ .definition = .{ .module = m, .name = "S" }, .owner = owner, .ordinal = ordinal, .children = children, .value = .{ .string = v } };
}
const diamond: format.Document = .{
    .nodes = &.{ node(0, &.{}, "d"), node(1, &.{0}, "b"), node(2, &.{0}, "c"), node(3, &.{ 1, 2 }, "a") },
    .providers = &.{.{ .module = m, .name = "SetInfo", .fields = &.{.{ .name = "s", .value = .{ .tset = 3 } }} }},
};

const run_args: format.CmdArgs = .{ .items = &.{.{ .string = "x" }} };
const references: format.Document = .{ .providers = &.{.{ .module = m, .name = "RefInfo", .fields = &.{
    .{ .name = "impl", .value = .{ .function = .{ .kind = .def, .module = m, .name = "helper" } } },
    .{ .name = "rule", .value = .{ .function = .{ .kind = .rule, .module = m, .name = "r" } } },
    .{ .name = "set", .value = .{ .function = .{ .kind = .transitive_set, .module = m, .name = "S" } } },
    .{ .name = "inner", .value = .{ .provider = .{ .module = "", .name = "RunInfo", .fields = &.{.{ .name = "args", .value = .{ .cmd_args = &run_args } }} } } },
    .{ .name = "sub", .value = .{ .collection = &.{.{ .module = m, .name = "EmptyInfo" }} } },
    .{ .name = "dep", .value = .{ .dependency = "root//pkg:d (cfg)" } },
    .{ .name = "later", .value = .{ .dynamic_value = .{ .owner = owner, .step = 0 } } },
} }} };

const written: format.Artifact = .{ .base = .{ .output = .{ .owner = owner, .path = "out/t/out.txt", .type = .file, .content_based = false, .binding = .{ .action = 0 } } } };
const with_actions: format.Document = .{
    .providers = &.{.{ .module = "", .name = "DefaultInfo", .fields = &.{
        .{ .name = "sub_targets", .value = .{ .dict = &.{} } },
        .{ .name = "default_outputs", .value = .{ .list = &.{.{ .artifact = &written }} } },
        .{ .name = "other_outputs", .value = .{ .list = &.{} } },
    } }},
    .actions = &.{.{
        .category = "write",
        .identifier = "out.txt",
        .inputs = &.{},
        .outputs = &.{.{ .path = "out/t/out.txt", .type = .file, .content_based = false }},
        .payload = .{ .write = .{ .content = "hi" } },
    }},
};

const source_header: format.Artifact = .{ .base = .{ .source = .{ .cell = "root", .package = "pkg", .path = "a.h" } } };
const tag_0: format.ArtifactTag = .{ .owner = owner, .index = 0 };
const tag_1: format.ArtifactTag = .{ .owner = owner, .index = 1 };
const tags: format.Document = .{ .providers = &.{.{ .module = m, .name = "TagInfo", .fields = &.{
    .{ .name = "tag", .value = .{ .artifact_tag = tag_0 } },
    .{ .name = "other", .value = .{ .artifact_tag = tag_1 } },
    .{ .name = "line", .value = .{ .tagged = &.{ .tag = tag_0, .kind = .command_line, .inputs_only = false, .value = .{ .artifact = &source_header } } } },
    .{ .name = "inputs", .value = .{ .tagged = &.{ .tag = tag_1, .kind = .value, .inputs_only = true, .value = .{ .dict = &.{.{ .key = .{ .string = "k" }, .value = .{ .int = 1 } }} } } } },
    .{ .name = "tags", .value = .{ .list = &.{ .{ .artifact_tag = tag_0 }, .{ .artifact_tag = tag_1 }, .{ .artifact_tag = tag_0 } } } },
    .{ .name = "by_tag", .value = .{ .dict = &.{
        .{ .key = .{ .artifact_tag = tag_0 }, .value = .{ .tagged = &.{ .tag = tag_0, .kind = .command_line, .inputs_only = false, .value = .{ .string = "x" } } } },
        .{ .key = .{ .artifact_tag = tag_1 }, .value = .{ .list = &.{.{ .artifact_tag = tag_1 }} } },
    } } },
} }} };

/// `tags` with each tagged value in place of the value it tags and no tag: a document of version 1.
const untagged: format.Document = .{ .providers = &.{.{ .module = m, .name = "TagInfo", .fields = &.{
    .{ .name = "line", .value = .{ .artifact = &source_header } },
    .{ .name = "inputs", .value = .{ .dict = &.{.{ .key = .{ .string = "k" }, .value = .{ .int = 1 } }} } },
    .{ .name = "tags", .value = .{ .list = &.{} } },
    .{ .name = "by_tag", .value = .{ .dict = &.{.{ .key = .{ .string = "x" }, .value = .{ .string = "x" } }} } },
} }} };

const goldens = [_]Golden{
    .{ .name = "default_only", .text = @embedFile("testdata/prv1_default_only.hex"), .doc = default_only, .shown = 
    \\provider :DefaultInfo sub_targets={} default_outputs=[] other_outputs=[]
    \\
    },
    .{ .name = "plain_data", .text = @embedFile("testdata/prv1_plain_data.hex"), .doc = plain_data, .shown = 
    \\provider root//defs.bzl:DataInfo none=None flag=True count=-3 big=300 name="hello" items=[1, "a"] pair=(1, 2) map={"z": 1, "a": 2} info=struct(b=False, a=None)
    \\
    },
    .{ .name = "artifacts", .text = @embedFile("testdata/prv1_artifacts.hex"), .doc = artifacts, .shown = 
    \\provider root//defs.bzl:FileInfo label=label/providers root//pkg:t (cfg) src=artifact <src root//pkg a.c> out=artifact <out root//pkg:t (cfg) out/t/a.o hidden 0 file content_based action 0> header=artifact <src root//pkg inc/x.h projected x.h hidden 1 with artifact <src root//pkg inc>> args=cmd_args(["-c", "x"], hidden=[cellpath root//pkg])
    \\
    },
    .{ .name = "tset_diamond", .text = @embedFile("testdata/prv1_tset_diamond.hex"), .doc = diamond, .shown = 
    \\node 0 root//defs.bzl:S by root//pkg:t (cfg) #0 children [] value "d" projections [] reductions []
    \\node 1 root//defs.bzl:S by root//pkg:t (cfg) #1 children [0] value "b" projections [] reductions []
    \\node 2 root//defs.bzl:S by root//pkg:t (cfg) #2 children [0] value "c" projections [] reductions []
    \\node 3 root//defs.bzl:S by root//pkg:t (cfg) #3 children [1, 2] value "a" projections [] reductions []
    \\provider root//defs.bzl:SetInfo s=tset #3
    \\
    },
    .{ .name = "references", .text = @embedFile("testdata/prv1_references.hex"), .doc = references, .shown = 
    \\provider root//defs.bzl:RefInfo impl=fn def root//defs.bzl:helper rule=fn rule root//defs.bzl:r set=fn transitive_set root//defs.bzl:S inner=:RunInfo(args=cmd_args(["x"], hidden=[])) sub=collection[root//defs.bzl:EmptyInfo()] dep=dep root//pkg:d (cfg) later=dynamic root//pkg:t (cfg) #0
    \\
    },
    .{ .name = "actions", .text = @embedFile("testdata/prv1_actions.hex"), .doc = with_actions, .shown = 
    \\provider :DefaultInfo sub_targets={} default_outputs=[artifact <out root//pkg:t (cfg) out/t/out.txt hidden 0 file action 0>] other_outputs=[]
    \\action write out.txt
    \\
    },
    .{ .name = "untagged", .text = @embedFile("testdata/prv1_untagged.hex"), .doc = untagged, .shown = 
    \\provider root//defs.bzl:TagInfo line=artifact <src root//pkg a.h> inputs={"k": 1} tags=[] by_tag={"x": "x"}
    \\
    },
    .{ .name = "artifact_tags", .text = @embedFile("testdata/prv2_artifact_tags.hex"), .doc = tags, .shown = 
    \\provider root//defs.bzl:TagInfo tag=tag root//pkg:t (cfg)#0 other=tag root//pkg:t (cfg)#1 line=tagged command_line{value=artifact <src root//pkg a.h>, tag=root//pkg:t (cfg)#0, inputs_only=false} inputs=tagged value{value={"k": 1}, tag=root//pkg:t (cfg)#1, inputs_only=true} tags=[tag root//pkg:t (cfg)#0, tag root//pkg:t (cfg)#1, tag root//pkg:t (cfg)#0] by_tag={tag root//pkg:t (cfg)#0: tagged command_line{value="x", tag=root//pkg:t (cfg)#0, inputs_only=false}, tag root//pkg:t (cfg)#1: [tag root//pkg:t (cfg)#1]}
    \\
    },
};

test "provider format: each golden file is the bytes the writer gives for its document, and reads back as that document" {
    for (goldens) |g| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const bytes = try bytesOf(a, g.text);
        t.expectEqualSlices(u8, bytes, try format.encode(a, g.doc)) catch |e| {
            std.debug.print("golden file {s}\n", .{g.name});
            return e;
        };
        try t.expectEqualStrings(g.shown, try kit.read(a, bytes));
        try t.expectEqualStrings(g.shown, try kit.describe(a, g.doc));
    }
}

test "provider format: each golden file cut short anywhere, or with a byte past its end, is refused" {
    for (goldens) |g| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const bytes = try bytesOf(a, g.text);
        var diag: format.Diagnostic = .{};
        try t.expectError(error.Truncated, format.decode(a, bytes[0 .. bytes.len - 1], &diag));
        try t.expectError(error.TrailingBytes, format.decode(a, try std.mem.concat(a, u8, &.{ bytes, "\x00" }), &diag));
    }
}

test "provider format: each golden file of a document with no artifact tag is version 1, so its bytes are those it had before version 2, and the one with tags is version 2" {
    for (goldens) |g| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const bytes = try bytesOf(arena.allocator(), g.text);
        const want: u8 = if (std.mem.eql(u8, g.name, "artifact_tags")) 2 else 1;
        try t.expectEqual(want, bytes[3]);
    }
}
