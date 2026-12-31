//! output.zig: each format as `buck2 uquery` prints it, attributes in JSON and dot, the refusals, and a writer that fails at each byte.

const std = @import("std");
const fx = @import("fixture_kit_test.zig");
const query = @import("query.zig");
const output = query.output;
const t = std.testing;

fn expectOut(q: []const u8, options: output.Options, want: []const u8) !void {
    try fx.expectAnswer(q, "", options, want);
    // A writer with room for fewer bytes than the output fails, at every length.
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: query.Failure = .{};
    const result = try query.evaluate(a, q, fx.options(""), &f);
    const buf = try a.alloc(u8, want.len);
    for (0..want.len) |n| {
        var w: std.Io.Writer = .fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, output.write(a, &w, result, options, &fx.resolver, &f));
    }
}

test "output: one label or path a line, and the JSON array of them" {
    try expectOut("//lib:a + //lib:b", .{}, "root//lib:a\nroot//lib:b\n");
    try expectOut("inputs(//lib:c)", .{}, "lib/c.c\nlib/b.c\n");
    try expectOut("buildfile(other//pkg:t)", .{}, "other/pkg/BUCK\n");
    try expectOut("//lib:a + //lib:b", .{ .format = .json },
        \\[
        \\  "root//lib:a",
        \\  "root//lib:b"
        \\]
        \\
    );
    try expectOut("//empty:", .{ .format = .json }, "[]\n");
    try expectOut("//empty:", .{}, "");
    try expectOut("inputs(//lib:c)", .{ .format = .json },
        \\[
        \\  "lib/c.c",
        \\  "lib/b.c"
        \\]
        \\
    );
    try expectOut("fileset()", .{ .format = .json }, "[]\n");
}

test "output: attributes turn the default format into JSON, an object from each label to the attributes the regexes select" {
    try expectOut("//app:", .{ .attributes = &.{"name"} },
        \\{
        \\  "root//app:bin": {
        \\    "name": "bin"
        \\  },
        \\  "root//app:test": {}
        \\}
        \\
    );
    try expectOut("//app:test", .{ .format = .json, .attributes = &.{output.all_attributes} },
        \\{
        \\  "root//app:test": {
        \\    "buck.type": "cxx_test",
        \\    "buck.configuration_deps": [],
        \\    "buck.deps": [
        \\      "root//app:bin"
        \\    ],
        \\    "buck.package": "root//app:BUCK",
        \\    "buck.oncall": null,
        \\    "buck.tree_modifiers": null
        \\  }
        \\}
        \\
    );
    try expectOut("//app:test", .{ .attributes = &.{output.basic_attributes} },
        \\{
        \\  "root//app:test": {
        \\    "buck.type": "cxx_test",
        \\    "buck.package": "root//app:BUCK"
        \\  }
        \\}
        \\
    );
    try expectOut("//empty:", .{ .attributes = &.{"x"} }, "{}\n");
}

test "output: every shape of attribute value in JSON, as Buck2 serializes it, the keys of a dict or select sorted" {
    try expectOut("//app:bin", .{ .attributes = &.{output.all_attributes} },
        \\{
        \\  "root//app:bin": {
        \\    "buck.type": "cxx_binary",
        \\    "buck.configuration_deps": [
        \\      "root//lib:c"
        \\    ],
        \\    "buck.deps": [
        \\      "root//lib:a",
        \\      "root//lib:b"
        \\    ],
        \\    "buck.package": "root//app:BUCK",
        \\    "buck.oncall": "team",
        \\    "buck.tree_modifiers": [
        \\      "root//cfg:linux"
        \\    ],
        \\    "name": "bin",
        \\    "srcs": [
        \\      "root//app/main.c"
        \\    ],
        \\    "labels": [
        \\      "prod",
        \\      "say \"hi\""
        \\    ],
        \\    "linkable": true,
        \\    "stripped": false,
        \\    "count": -3,
        \\    "env": {
        \\      "K": "v",
        \\      "Z": "z"
        \\    },
        \\    "pair": [
        \\      1,
        \\      null
        \\    ],
        \\    "flags": {
        \\      "__type": "selector",
        \\      "entries": {
        \\        "DEFAULT": [
        \\          "-d"
        \\        ],
        \\        "root//cfg:linux": [
        \\          "-l"
        \\        ]
        \\      }
        \\    },
        \\    "joined": {
        \\      "__type": "concat",
        \\      "items": [
        \\        [
        \\          "-l"
        \\        ],
        \\        [
        \\          "-d"
        \\        ]
        \\      ]
        \\    },
        \\    "broken": {
        \\      "__type": "select_fail",
        \\      "message": "no match"
        \\    },
        \\    "never": {
        \\      "__type": "select_incompatible",
        \\      "message": "incompatible"
        \\    },
        \\    "nothing": null
        \\  }
        \\}
        \\
    );
    // A key given twice keeps its last value; control characters are escaped.
    try expectOut("//odd:odd", .{ .attributes = &.{ "^dup$", "^control$", "^pick$", "^choose$" } },
        \\{
        \\  "root//odd:odd": {
        \\    "dup": {
        \\      "a": 2
        \\    },
        \\    "pick": {
        \\      "__type": "selector",
        \\      "entries": {
        \\        "DEFAULT": "x"
        \\      }
        \\    },
        \\    "choose": {
        \\      "__type": "selector",
        \\      "entries": {
        \\        "root//cfg:linux": []
        \\      }
        \\    },
        \\    "control": "\t\n\r\b\f\u0001\\\""
        \\  }
        \\}
        \\
    );
}

test "output: dot and dot_compact, with the edges among the targets of the result" {
    try expectOut("deps(//app:bin)", .{ .format = .dot },
        \\digraph result_graph {
        \\  "root//lib:c" [style=filled,color="#DFECDF"];
        \\  "root//lib:b" [style=filled,color="#DFECDF"];
        \\  "root//lib:b" -> "root//lib:c";
        \\  "root//lib:a" [style=filled,color="#DFECDF"];
        \\  "root//lib:a" -> "root//lib:c";
        \\  "root//app:bin" [style=filled,color="#DFECDF"];
        \\  "root//app:bin" -> "root//lib:a";
        \\  "root//app:bin" -> "root//lib:b";
        \\}
        \\
    );
    try expectOut("deps(//app:bin)", .{ .format = .dot_compact },
        \\digraph result_graph {
        \\  1 [style=filled,color="#DFECDF",label="root//lib:c"];
        \\  2 [style=filled,color="#DFECDF",label="root//lib:b"];
        \\  2 -> 1;
        \\  3 [style=filled,color="#DFECDF",label="root//lib:a"];
        \\  3 -> 1;
        \\  4 [style=filled,color="#DFECDF",label="root//app:bin"];
        \\  4 -> 3;
        \\  4 -> 2;
        \\}
        \\
    );
    try expectOut("//app:bin + //lib:a", .{ .format = .dot_compact },
        \\digraph result_graph {
        \\  1 [style=filled,color="#DFECDF",label="root//app:bin"];
        \\  1 -> 2;
        \\  2 [style=filled,color="#DFECDF",label="root//lib:a"];
        \\}
        \\
    );
    try expectOut("//odd:odd", .{ .format = .dot }, "digraph result_graph {\n  \"root//odd:odd\" [style=filled,color=\"#DFECDF\"];\n}\n");
}

test "output: the attributes of a dot node, each displayed as Buck2 displays it, strings bare" {
    try expectOut("//app:bin", .{ .format = .dot, .attributes = &.{"^(name|srcs|labels|linkable|count|env|pair|flags|joined|broken|never|nothing)$"} },
        \\digraph result_graph {
        \\  "root//app:bin" [style=filled,color="#DFECDF",buck_name=bin,buck_srcs="[\"root//app/main.c\"]",buck_labels="[prod, say \"hi\"]",buck_linkable=True,buck_count=-3,buck_env="{Z: z, K: v}",buck_pair="(1, None)",buck_flags="select({\"root//cfg:linux\": [-l], \"DEFAULT\": [-d]})",buck_joined="[-l]+[-d]",buck_broken="select_fail(\"no match\")",buck_never="select_incompatible(\"incompatible\")",buck_nothing=None];
        \\}
        \\
    );
    try expectOut("//odd:odd", .{ .format = .dot_compact, .attributes = &.{"^(dup|pick|choose)$"} },
        \\digraph result_graph {
        \\  1 [style=filled,color="#DFECDF",buck_dup="{\"a\": 1, a: 2}",buck_pick="select({\"DEFAULT\": x})",buck_choose="select({\"root//cfg:linux\": ()})",label="root//odd:odd"];
        \\}
        \\
    );
}

test "output: escape_id leaves an identifier and Buck2's number form bare and quotes the rest" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("abc_1", try output.escape(a, "abc_1"));
    try t.expectEqualStrings("_", try output.escape(a, "_"));
    try t.expectEqualStrings("\"1abc\"", try output.escape(a, "1abc"));
    try t.expectEqualStrings("\"\"", try output.escape(a, ""));
    try t.expectEqualStrings("\"a b\"", try output.escape(a, "a b"));
    try t.expectEqualStrings("\"-x5 \"", try output.escape(a, "-x5 "));
    try t.expectEqualStrings("\" 5.\"", try output.escape(a, " 5."));
    try t.expectEqualStrings("\"-O2 \"", try output.escape(a, "-O2 "));
    try t.expectEqualStrings("\"1.2.3\"", try output.escape(a, "1.2.3"));
    for ([_][]const u8{ "12", "-3", "-7", "1.5", "5.", ".5" }) |n| try t.expectEqualStrings(n, try output.escape(a, n));
    try t.expectEqualStrings("\"say \\\"hi\\\"\"", try output.escape(a, "say \"hi\""));
    try t.expectEqualStrings("\"C:\\\\dir\\\\\"", try output.escape(a, "C:\\dir\\"));
    try t.expectEqualStrings("\"a\\\\\\\"b\"", try output.escape(a, "a\\\"b"));
}

test "output: the refusals, each with its message" {
    try fx.expectAnswer("inputs(//lib:c)", "", .{ .attributes = &.{"x"} }, "error output\nquery result was a set of files and one or more --output-attribute was requested, but files have not attributes");
    try fx.expectAnswer("inputs(//lib:c)", "", .{ .format = .dot }, "error output\ndot output for files not implemented yet");
    try fx.expectAnswer("inputs(//lib:c)", "", .{ .format = .dot_compact }, "error output\ndot_compact output for files not implemented yet");
    try fx.expectAnswer("//lib:a", "", .{ .attributes = &.{"["} }, "error regex\nregex parse error in `[`: unclosed character class");
    try fx.expectAnswer("//odd:odd", "", .{ .attributes = &.{"\\w"} }, "error regex\nthe attribute name `na\u{ef}ve` is not ASCII");
    try fx.expectAnswer("//odd:odd", "", .{ .attributes = &.{"^numbers$"} }, "error output\nCannot serialize dict attr with non-string key type");
    try fx.expectAnswer("inputs(//odd:odd)", "", .{}, "error output\nunknown cell name: `gone`. known cell names are `other, root`");
    try fx.expectAnswer("inputs(//odd:odd)", "", .{ .format = .json }, "error output\nunknown cell name: `gone`. known cell names are `other, root`");
}

test "output: a value displayed outside a dot node keeps its quotes" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var w: std.Io.Writer.Allocating = .init(arena.allocator());
    const entries = [_]query.graph.Entry{.{ .key = .{ .string = "k" }, .value = .{ .bool = false } }};
    try output.display(&w.writer, .{ .list = &.{ .{ .string = "s" }, .{ .dict = &entries }, .{ .int = 7 } } }, false);
    try t.expectEqualStrings("[\"s\", {\"k\": False}, 7]", w.written());
}

test "output: display fails with the writer at every byte of every shape of value" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (fx.bin_attrs ++ fx.odd[0].attrs[0..4].*) |attr| {
        for ([_]bool{ false, true }) |bare| {
            var full: std.Io.Writer.Allocating = .init(a);
            try output.display(&full.writer, attr.value, bare);
            const buf = try a.alloc(u8, full.written().len);
            for (0..buf.len) |n| {
                var w: std.Io.Writer = .fixed(buf[0..n]);
                try t.expectError(error.WriteFailed, output.display(&w, attr.value, bare));
            }
        }
    }
}

test "output: each allocation failing in turn while writing dot and escaping gives error.OutOfMemory" {
    const selects = [_]query.Value{.{ .select = .{ .entries = &.{ .{ .key = "c1", .value = .{ .string = "x" } }, .{ .key = "c2", .value = .{ .string = "y" } } } } }};
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var shown: std.Io.Writer.Allocating = .init(arena.allocator());
    try output.display(&shown.writer, selects[0], false);
    try t.expectEqualStrings("select({\"c1\": \"x\", \"c2\": \"y\"})", shown.written());
    const buf = try arena.allocator().alloc(u8, 1 << 16);
    for (0..shown.written().len) |n| {
        var w: std.Io.Writer = .fixed(buf[0..n]);
        try t.expectError(error.WriteFailed, output.display(&w, selects[0], false));
    }
    const runs = [_]struct { []const u8, output.Options }{
        .{ "deps(//app:bin)", .{ .format = .dot, .attributes = &.{"^(name|labels|count)$"} } },
        .{ "deps(//app:bin)", .{ .format = .dot_compact, .attributes = &.{"^(name|labels|count)$"} } },
    };
    for (runs) |run| {
        var f: query.Failure = .{};
        const result = try query.evaluate(arena.allocator(), run[0], fx.options(""), &f);
        var i: usize = 0;
        while (true) : (i += 1) {
            var inner: std.heap.ArenaAllocator = .init(t.allocator);
            defer inner.deinit();
            var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
            var w: std.Io.Writer = .fixed(buf);
            output.write(failing.allocator(), &w, result, run[1], &fx.resolver, &f) catch |err| {
                try t.expectEqual(error.OutOfMemory, err);
                continue;
            };
            break;
        }
    }
    for ([_][]const u8{ "say \"hi\"", "-x5 ", "1abc", "C:\\dir\\", "1.5" }) |s| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var inner: std.heap.ArenaAllocator = .init(t.allocator);
            defer inner.deinit();
            var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
            _ = output.escape(failing.allocator(), s) catch continue;
            break;
        }
    }
}
