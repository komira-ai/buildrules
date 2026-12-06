// SPDX-License-Identifier: Apache-2.0
//! frontmatter.zig: the front matter the assembler writes, read back field by field; each line shape it refuses, with its line and
//! message; the three ways of writing a value; the plain values YAML would read as something else; and every allocation failing.

const std = @import("std");
const fm = @import("frontmatter.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn ok(p: fm.Parsed) !fm.FrontMatter {
    return switch (p) {
        .ok => |f| f,
        .bad => |b| {
            std.debug.print("refused at {d}: {s}\n", .{ b.line, b.message });
            return error.Refused;
        },
    };
}

fn refused(a: Allocator, text: []const u8) ![]const u8 {
    return switch (try fm.parse(a, text)) {
        .ok => error.NotRefused,
        .bad => |b| std.fmt.allocPrint(a, "{d}: {s}", .{ b.line, b.message }),
    };
}

test "reads_the_front_matter_the_assembler_writes: each key, metadata, the body and its first line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        \\---
        \\name: tierstore
        \\description: Configure, run and check tierstore. Use when the user mentions tierstore.
        \\license: Apache-2.0
        \\compatibility: Needs a tierstore binary on PATH. Linux or macOS.
        \\allowed-tools: Bash(tierstore:*) Read
        \\
        \\# a comment
        \\metadata:
        \\  source: https://example.org/owner/tierstore
        \\  version: "1.0"
        \\---
        \\# tierstore
        \\
    ;
    const f = try ok(try fm.parse(a, text));
    try t.expectEqualStrings("tierstore", f.name.?.value);
    try t.expectEqual(@as(u32, 2), f.name.?.line);
    try t.expectEqualStrings("Configure, run and check tierstore. Use when the user mentions tierstore.", f.description.?.value);
    try t.expectEqualStrings("Apache-2.0", f.license.?.value);
    try t.expectEqualStrings("Needs a tierstore binary on PATH. Linux or macOS.", f.compatibility.?.value);
    try t.expectEqual(@as(u32, 5), f.compatibility.?.line);
    try t.expectEqualStrings("Bash(tierstore:*) Read", f.allowed_tools.?.value);
    try t.expectEqual(@as(usize, 2), f.metadata.len);
    try t.expectEqualStrings("source", f.metadata[0].key);
    try t.expectEqualStrings("https://example.org/owner/tierstore", f.metadata[0].value);
    try t.expectEqual(@as(u32, 10), f.metadata[0].line);
    try t.expectEqualStrings("1.0", f.metadata[1].value);
    try t.expectEqualStrings("# tierstore\n", f.body);
    try t.expectEqual(@as(u32, 13), f.body_line);

    const bare = try ok(try fm.parse(a, "---\nname: x\n---"));
    try t.expectEqualStrings("", bare.body);
    try t.expectEqual(@as(u32, 4), bare.body_line);
    try t.expectEqual(@as(?fm.Field, null), bare.description);
    const empty = try ok(try fm.parse(a, "---\ndescription:\ncompatibility:   \n---\n"));
    try t.expectEqualStrings("", empty.description.?.value);
    try t.expectEqualStrings("", empty.compatibility.?.value);
}

test "refuses_each_line_shape_with_its_line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "# x\n", "1: SKILL.md starts with its front matter: a line `---`, the keys, and a line `---`" },
        .{ "", "1: SKILL.md starts with its front matter: a line `---`, the keys, and a line `---`" },
        .{ "---\nname: x\n", "1: the front matter is never closed by a line `---`" },
        .{ "---\nname x\n---\n", "2: a line of the front matter is `key: value`" },
        .{ "---\nversion: 1\n---\n", "2: unknown key `version`; the keys are name, description, license, compatibility, allowed-tools and metadata" },
        .{ "---\nname: a\nname: b\n---\n", "3: key `name` given twice" },
        .{ "---\nname:x\n---\n", "2: name: write a space after the `:`" },
        .{ "---\n  source: x\n---\n", "2: an indented line not under `metadata:`" },
        .{ "---\nmetadata: x\n---\n", "2: metadata is a map: a line `metadata:`, then two spaces and `key: value` a line" },
        .{ "---\nmetadata:\n---\n", "2: metadata holds no key; under `metadata:` each line is two spaces and `key: value`" },
        .{ "---\nmetadata:\nname: x\n---\n", "2: metadata holds no key; under `metadata:` each line is two spaces and `key: value`" },
        .{ "---\nmetadata:\n source: x\n---\n", "3: a line under `metadata:` is two spaces and `key: value`" },
        .{ "---\nmetadata:\n   source: x\n---\n", "3: a line under `metadata:` is two spaces and `key: value`" },
        .{ "---\nmetadata:\n  \n---\n", "3: a line under `metadata:` is two spaces and `key: value`" },
        .{ "---\nmetadata:\n  source x\n---\n", "3: a line under `metadata:` is two spaces and `key: value`" },
        .{ "---\nmetadata:\n  a b: x\n---\n", "3: a metadata key is letters, digits, `_`, `.` and `-`" },
        .{ "---\nmetadata:\n  : x\n---\n", "3: a metadata key is letters, digits, `_`, `.` and `-`" },
        .{ "---\nmetadata:\n  a: x\n  a: y\n---\n", "4: metadata key `a` given twice" },
        .{ "---\nmetadata:\n  a: [x]\n---\n", "3: metadata a: a value starting with this character is not plain text in YAML; quote it" },
        .{ "---\nname: \xff\n---\n", "2: the front matter is not UTF-8" },
        .{ "---\nlicense: MIT\nmetadata:\n  a: b\nname: x\n  c: d\n---\n", "6: an indented line not under `metadata:`" },
    };
    for (cases) |c| {
        errdefer std.debug.print("case: {s}\n", .{c[0]});
        try t.expectEqualStrings(c[1], try refused(a, c[0]));
    }
}

fn value(a: Allocator, raw: []const u8) ![]const u8 {
    return switch (try fm.scalar(a, raw)) {
        .ok => |v| v,
        .bad => |why| {
            std.debug.print("refused {s}: {s}\n", .{ raw, why });
            return error.Refused;
        },
    };
}

fn refusal(a: Allocator, raw: []const u8) ![]const u8 {
    return switch (try fm.scalar(a, raw)) {
        .ok => error.NotRefused,
        .bad => |w| w,
    };
}

test "scalar_plain_double_and_single_quoted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("", try value(a, ""));
    try t.expectEqualStrings("", try value(a, "  "));
    try t.expectEqualStrings("pdf-tools", try value(a, " pdf-tools  "));
    try t.expectEqualStrings("-pdf", try value(a, " -pdf"));
    try t.expectEqualStrings("?x", try value(a, " ?x"));
    try t.expectEqualStrings("a:b", try value(a, " a:b"));
    try t.expectEqualStrings("tab\there", try value(a, " tab\there"));
    try t.expectEqualStrings("pdf-2", try value(a, " pdf-2"));
    try t.expectEqualStrings("e", try value(a, " e"));
    try t.expectEqualStrings("0xg", try value(a, " 0xg"));
    try t.expectEqualStrings("Text: \"quoted\" \\ and\nlines\t.", try value(a, " \"Text: \\\"quoted\\\" \\\\ and\\nlines\\t.\""));
    try t.expectEqualStrings("x", try value(a, " \"x\" # a comment"));
    try t.expectEqualStrings("it's: here", try value(a, " 'it''s: here'"));
    try t.expectEqualStrings("y", try value(a, " 'y'   # a comment"));
    try t.expectEqualStrings("", try value(a, " ''"));

    try t.expectEqualStrings("text after the closing quote", try refusal(a, " \"x\"y"));
    try t.expectEqualStrings("text after the closing quote", try refusal(a, " \"x\" y"));
    try t.expectEqualStrings("text after the closing quote", try refusal(a, " 'x'#c"));
    try t.expectEqualStrings("the quote is never closed", try refusal(a, " \"x"));
    try t.expectEqualStrings("the quote is never closed", try refusal(a, " \"x\\"));
    try t.expectEqualStrings("the quote is never closed", try refusal(a, " 'x"));
    try t.expectEqualStrings("the quote is never closed", try refusal(a, " 'x''"));
    try t.expectEqualStrings("an escape other than \\\", \\\\, \\n and \\t", try refusal(a, " \"\\u0041\""));
    try t.expectEqualStrings("a control character; write it as an escape", try refusal(a, " \"a\x01\""));
    try t.expectEqualStrings("a control character in a quoted value", try refusal(a, " 'a\x7f'"));
    try t.expectEqualStrings("a control character in a quoted value", try refusal(a, " 'a\x01'"));
    try t.expectEqualStrings("a control character; quote the value and write it as an escape", try refusal(a, " a\x01b"));
    try t.expectEqualStrings("a control character; quote the value and write it as an escape", try refusal(a, " a\x7f"));
}

test "plain_values_yaml_reads_otherwise_are_refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const start = "a value starting with this character is not plain text in YAML; quote it";
    for ([_][]const u8{ " [x]", " {x}", " ,x", " #x", " &x", " *x", " !x", " |", " >x", " %x", " @x", " `x", " - x", " -", " ? x", " : x" }) |raw| {
        errdefer std.debug.print("value: {s}\n", .{raw});
        try t.expectEqualStrings(start, try refusal(a, raw));
    }
    for ([_][]const u8{ " a: b", " a:" }) |raw| try t.expectEqualStrings("a plain value holding `: ` or ending in `:` is not text in YAML; quote it", try refusal(a, raw));
    try t.expectEqualStrings("` #` starts a comment in YAML; quote the value", try refusal(a, " a #b"));
    for ([_][]const u8{ " ~", " null", " True", " no", " OFF", " y" }) |raw| {
        try t.expectEqualStrings("YAML reads this value as a null or a boolean, not text; quote it", try refusal(a, raw));
    }
    for ([_][]const u8{ " 1", " -2", " 1.5", " 1e3", " 1_000", " 1:20", " 0x1F", " 0o17", " 0b1", " .inf", " -.Inf", " .NaN", " +.inf" }) |raw| {
        errdefer std.debug.print("value: {s}\n", .{raw});
        try t.expectEqualStrings("YAML reads this value as a number, not text; quote it", try refusal(a, raw));
    }
    for ([_][]const u8{ " 1.0.0", " 1-2-3", " 1e", " 1e+", " 1e5x", " :1", " 1.e2.3", " v1.0", " 0x", " 1:2e3", " 1:2.3.4" }) |raw| {
        errdefer std.debug.print("value: {s}\n", .{raw});
        try t.expectEqualStrings(raw[1..], try value(a, raw));
    }
    try t.expectEqualStrings("YAML reads this value as a number, not text; quote it", try refusal(a, " 1e-3"));
    try t.expectEqualStrings("YAML reads this value as a number, not text; quote it", try refusal(a, " .5"));
    try t.expectEqualStrings("YAML reads this value as a number, not text; quote it", try refusal(a, " 190:20:30.15"));
    try t.expectEqualStrings("1", try value(a, " \"1\""));
    try t.expectEqualStrings("true", try value(a, " 'true'"));
}

fn parseAll(a: Allocator, texts: []const []const u8) !void {
    for (texts) |text| _ = try fm.parse(a, text);
}

test "every allocation of parse failing in turn returns OutOfMemory" {
    const texts = [_][]const u8{
        "---\nname: a\ndescription: \"q\\\"\"\nlicense: 'it''s'\nmetadata:\n  k: v\n---\nbody\n",
        "---\nname: a\nname: b\n---\n",
        "---\nversion: 1\n---\n",
        "---\nmetadata:\n  a: x\n  a: y\n---\n",
        "---\nmetadata:\n  a: [x]\n---\n",
        "---\nname: [x]\n---\n",
        "x\n",
        "---\nmetadata:\n---\n",
        "---\nmetadata:\n  a: \"q\"\n  b: [x]\n---\n",
    };
    try kit.everyAllocationFails(parseAll, .{@as([]const []const u8, &texts)});
}
