//! listing.zig: Buck2's listing read and refused, the engine's records listed, paths of both layouts made one, and the comparison of
//! two listings; each again with every allocation refused in turn (kit_test.zig's `sweep`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const actions = @import("actions");
const listing = @import("listing.zig");
const sweep = @import("kit_test.zig").sweep;
const record = actions.record;
const t = std.testing;

const sample =
    \\# The actions Buck2 gives the targets
    \\# buck2 version
    \\target "root//pkg:t (root//platforms:linux#0123456789abcdef)"
    \\platform "root//platforms:linux"
    \\action 0
    \\attr "buck.x" "y"
    \\attr "category" "genrule"
    \\attr "cmd" "[/usr/bin/env, bash, -e, buck-out/v2/art/root/0123456789abcdef/pkg/__t__/sh/genrule.sh]"
    \\attr "identifier" ""
    \\attr "kind" "run"
    \\output "out.txt"
    \\end
    \\target "root//pkg:u (root//platforms:linux#0123456789abcdef)"
    \\platform "root//platforms:linux"
    \\fails "root//missing:" "error: Missing named-only parameter `main` for call to `sh_binary`"
    \\
;

fn parsesSample(a: Allocator) !void {
    var r: listing.Refusal = .{};
    const l = try listing.parse(a, sample, &r);
    try t.expectEqual(@as(usize, 2), l.targets.len);
    const x = l.find("root//pkg:t", "root//platforms:linux").?;
    try t.expectEqualStrings("root//pkg:t (root//platforms:linux#0123456789abcdef)", x.label);
    try t.expectEqual(@as(usize, 1), x.actions.len);
    try t.expectEqualStrings("genrule", x.actions[0].get("category").?);
    try t.expectEqualStrings("", x.actions[0].get("identifier").?);
    try t.expectEqual(@as(?[]const u8, null), x.actions[0].get("contents"));
    try t.expectEqual(@as(usize, 1), x.actions[0].outputs.len);
    try t.expectEqualStrings("out.txt", x.actions[0].outputs[0]);
    try t.expectEqual(@as(usize, 0), l.find("root//pkg:u", "root//platforms:linux").?.actions.len);
    try t.expectEqual(@as(?listing.Target, null), l.find("root//pkg:u", "root//platforms:mac"));
    try t.expectEqual(@as(?listing.Target, null), l.find("root//pkg:v", "root//platforms:linux"));
    try t.expectEqualStrings("error: Missing named-only parameter `main` for call to `sh_binary`", l.failure("root//missing:").?);
    try t.expectEqual(@as(?[]const u8, null), l.failure("root//other:"));
}

test "listing: Buck2's listing gives each target its platform, each action its attributes and outputs, and each failing package its line" {
    try sweep(parsesSample);
}

fn refusedLine(a: Allocator, text: []const u8) ![]const u8 {
    var r: listing.Refusal = .{};
    if (listing.parse(a, text, &r)) |_| return error.TestUnexpectedResult else |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidListing => return std.fmt.allocPrint(a, "{d}: {s}", .{ r.line, r.message }),
    }
}

fn refusesEachMalformedLine(a: Allocator) !void {
    const cases = [_][2][]const u8{
        .{ "end\n", "1: `end` outside an action" },
        .{ "target \"x\"\naction 0\nother\n", "3: an action holds `attr` and `output` lines, then `end`" },
        .{ "target \"x\"\naction 0\n", "3: an action with no `end`" },
        .{ "platform \"p\"\n", "1: `platform` before a `target`" },
        .{ "action 0\n", "1: `action` before a `target`" },
        .{ "what\n", "1: an unknown line" },
        .{ "target x\n", "1: a JSON string is expected" },
        .{ "target\n", "1: a JSON string is expected" },
        .{ "target \"x\n", "1: a JSON string is not closed" },
        .{ "target \"x\\\"\n", "1: a JSON string is not closed" },
        .{ "target \"\\q\"\n", "1: a JSON string does not decode" },
        .{ "target \"x\" y\n", "1: text after the last JSON string" },
        .{ "fails \"p\"\"l\"\n", "1: two JSON strings are separated by a space" },
        .{ "fails \"p\"\n", "1: two JSON strings are separated by a space" },
        .{ "target \"x\"\naction 0\nattr \"n\" \"v\" z\n", "3: text after the last JSON string" },
        .{ "target \"x\"\naction 0\noutput \"o\" z\n", "3: text after the last JSON string" },
        .{ "target \"x\"\nplatform \"p\" z\n", "2: text after the last JSON string" },
        .{ "fails \"p\" \"l\" z\n", "1: text after the last JSON string" },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], try refusedLine(a, c[0]));
}

test "listing: a line outside the form is refused, naming its number and what is wrong" {
    try sweep(refusesEachMalformedLine);
}

test "listing: the label of a configured label is what precedes its configuration" {
    try t.expectEqualStrings("root//pkg:t", listing.unconfigured("root//pkg:t (cfg#0123456789abcdef)"));
    try t.expectEqualStrings("root//pkg:t", listing.unconfigured("root//pkg:t"));
}

test "listing: each kind of action has Buck2's name" {
    const want = [_][2][]const u8{
        .{ "write", "write" },
        .{ "write_json", "write" },
        .{ "write_macros_to_file", "writemacrostofile" },
        .{ "copy", "copy" },
        .{ "symlinked_dir", "symlinkeddir" },
        .{ "download_file", "downloadfile" },
        .{ "cas_artifact", "casartifact" },
        .{ "run", "run" },
    };
    for (want) |w| try t.expectEqualStrings(w[1], listing.kindName(std.meta.stringToEnum(record.Kind, w[0]).?));
}

const out_dir = "out/root/pkg/t__0123456789abcdef";

fn output(path: []const u8) record.Output {
    return .{ .path = path, .type = .file, .content_based = false };
}

fn listsRecords(a: Allocator) !void {
    const records = [_]record.Record{
        .{
            .category = "genrule",
            .identifier = null,
            .inputs = &.{},
            .outputs = &.{output(out_dir ++ "/out.txt")},
            .payload = .{ .run = .{ .exe = &.{"tool"}, .arguments = &.{ "-e", "x" } } },
        },
        .{
            .category = "write",
            .identifier = "sh/genrule.sh",
            .inputs = &.{},
            .outputs = &.{output(out_dir ++ "/sh/genrule.sh")},
            .payload = .{ .write = .{ .content = "echo hi", .is_executable = true, .absolute = false } },
        },
        .{
            .category = "write_json",
            .identifier = "j.json",
            .inputs = &.{},
            .outputs = &.{output(out_dir ++ "/j.json")},
            .payload = .{ .write_json = .{ .content = "{}", .pretty = false, .absolute = false } },
        },
        .{
            .category = "copy",
            .identifier = "e",
            .inputs = &.{},
            .outputs = &.{output("elsewhere/e")},
            .payload = .{ .copy = .{ .mode = .copy, .executable = null } },
        },
    };
    const got = try listing.fromRecords(a, &records);
    try t.expectEqual(@as(usize, 4), got.len);
    try t.expectEqualStrings("run", got[0].get("kind").?);
    try t.expectEqualStrings("genrule", got[0].get("category").?);
    try t.expectEqualStrings("", got[0].get("identifier").?);
    try t.expectEqualStrings("[tool, -e, x]", got[0].get("cmd").?);
    try t.expectEqualStrings("out.txt", got[0].outputs[0]);
    try t.expectEqualStrings("echo hi", got[1].get("contents").?);
    try t.expectEqualStrings("sh/genrule.sh", got[1].outputs[0]);
    try t.expectEqualStrings("{}", got[2].get("contents").?);
    try t.expectEqualStrings("write", got[2].get("kind").?);
    try t.expectEqual(@as(?[]const u8, null), got[3].get("cmd"));
    // An output outside any target's directory keeps its whole path.
    try t.expectEqualStrings("elsewhere/e", got[3].outputs[0]);
}

test "listing: the engine's records give the kind, category, identifier, command line or contents, and outputs' short paths" {
    try sweep(listsRecords);
}

fn normalizesBothLayouts(a: Allocator) !void {
    const cases = [_][2][]const u8{
        .{ "[bash, buck-out/v2/art/root/0123456789abcdef/pkg/sub/__t__/sh/genrule.sh]", "[bash, $OUT(root//pkg/sub:t)/sh/genrule.sh]" },
        .{ "[bash, out/root/pkg/sub/t__0123456789abcdef/sh/genrule.sh]", "[bash, $OUT(root//pkg/sub:t)/sh/genrule.sh]" },
        // An execution configuration after the target's, and a target of a cell's root package.
        .{ "buck-out/v2/art/prelude/0123456789abcdef-fedcba9876543210/__x__/y", "$OUT(prelude//:x)/y" },
        .{ "out/prelude/x__0123456789abcdef-fedcba9876543210/y", "$OUT(prelude//:x)/y" },
        .{ "a=out/root/t__0123456789abcdef \"buck-out/v2/art/root/0123456789abcdef/__t__\"", "a=$OUT(root//:t) \"$OUT(root//:t)\"" },
        // A path after a `/` in a word.
        .{ "about/out/root/t__0123456789abcdef/x", "about/$OUT(root//:t)/x" },
        .{ "P/buck-out/v2/art/root/0123456789abcdef/__t__/x", "P/$OUT(root//:t)/x" },
        // Not output paths: left as they are.
        .{ "buck-out/v2/art/root/nothash/pkg/__t__/x", "buck-out/v2/art/root/nothash/pkg/__t__/x" },
        .{ "buck-out/v2/art/root/0123456789abcdef/pkg/x", "buck-out/v2/art/root/0123456789abcdef/pkg/x" },
        .{ "buck-out/v2/art/root", "buck-out/v2/art/root" },
        .{ "out/root/pkg/t__0123456789abcdeg/x", "out/root/pkg/t__0123456789abcdeg/x" },
        .{ "out/root/pkg/__0123456789abcdef/x", "out/root/pkg/__0123456789abcdef/x" },
        .{ "out/root", "out/root" },
        .{ "a/b/c", "a/b/c" },
        .{ "pkg/a.txt", "pkg/a.txt" },
        .{ "", "" },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], try listing.normalize(a, c[0]));
}

test "listing: an output path of Buck2's layout and of the engine's is written the same way; any other word is left as it is" {
    try sweep(normalizesBothLayouts);
}

fn resolvesRelative(a: Allocator) !void {
    const cases = [_][3][]const u8{
        .{ "P/../../x/__s__/s.sh", "o/a/b", "P/o/x/__s__/s.sh" },
        .{ "../x ../../y", "o/a/b", "o/a/x o/y" },
        .{ "\"../x\"", "o", "\"x\"" },
        .{ "../../../x", "o", "../../x" },
        .{ "a/./../b", "o", "a/./b" },
        .{ "../a/./b", "o/c", "o/a/b" },
        .{ "x../y", "o", "x../y" },
        .{ "..", "o", ".." },
    };
    for (cases) |c| try t.expectEqualStrings(c[2], try listing.resolveRelative(a, c[0], c[1]));
}

test "listing: a path relative to an output's directory is made a path below the project's root; `..` above the root stays" {
    try sweep(resolvesRelative);
}

fn targetDirs(a: Allocator) !void {
    const label = "root//pkg/sub:t (root//platforms:linux#0123456789abcdef)";
    try t.expectEqualStrings("buck-out/v2/art/root/0123456789abcdef/pkg/sub/__t__", (try listing.targetDir(a, label, .buck2)).?);
    try t.expectEqualStrings("out/root/pkg/sub/t__0123456789abcdef", (try listing.targetDir(a, label, .engine)).?);
    const top = "root//:t (root//platforms:linux#0123456789abcdef)";
    try t.expectEqualStrings("buck-out/v2/art/root/0123456789abcdef/__t__", (try listing.targetDir(a, top, .buck2)).?);
    try t.expectEqualStrings("out/root/t__0123456789abcdef", (try listing.targetDir(a, top, .engine)).?);
    for ([_][]const u8{ "root//pkg:t (<unspecified>)", "root//pkg:t (#x", "root//pkg:t (p)#x", "rootpkg:t (p#x)", "root//pkg (p#x)", "a:b//c (p#x)" }) |bad| {
        try t.expectEqual(@as(?[]const u8, null), try listing.targetDir(a, bad, .engine));
    }
}

test "listing: the directory of a target's outputs in each layout, and none for a label with no configuration hash" {
    try sweep(targetDirs);
}

fn act(attrs: []const listing.Attr, outputs: []const []const u8) listing.Action {
    return .{ .attrs = attrs, .outputs = outputs };
}

const buck2_dir = "buck-out/v2/art/root/0123456789abcdef/pkg/__t__";
const engine_dir = "out/root/pkg/t__0123456789abcdef";

fn comparesListings(a: Allocator) !void {
    const want = [_]listing.Action{
        act(&.{ .{ .name = "kind", .value = "run" }, .{ .name = "category", .value = "genrule" }, .{ .name = "cmd", .value = "[bash, " ++ buck2_dir ++ "/s]" }, .{ .name = "buck.x", .value = "ignored" } }, &.{"o"}),
        act(&.{ .{ .name = "kind", .value = "write" }, .{ .name = "contents", .value = "P/../../q/__u__/u" } }, &.{"w/w.sh"}),
        act(&.{.{ .name = "kind", .value = "copy" }}, &.{}),
    };
    const same = [_]listing.Action{
        act(&.{ .{ .name = "kind", .value = "run" }, .{ .name = "category", .value = "genrule" }, .{ .name = "cmd", .value = "[bash, " ++ engine_dir ++ "/s]" } }, &.{"o"}),
        act(&.{ .{ .name = "kind", .value = "write" }, .{ .name = "contents", .value = "P/../../q/u__0123456789abcdef/u" } }, &.{"w/w.sh"}),
        act(&.{.{ .name = "kind", .value = "copy" }}, &.{}),
    };
    try t.expectEqual(@as(usize, 0), (try listing.compare(a, &want, buck2_dir, &same, engine_dir)).len);
    const differs = [_]listing.Action{
        act(&.{ .{ .name = "kind", .value = "run" }, .{ .name = "cmd", .value = "[bash, -x]" } }, &.{ "o", "p" }),
        act(&.{ .{ .name = "kind", .value = "write" }, .{ .name = "contents", .value = "P/../../q/u__0123456789abcdef/u" } }, &.{"w/w.sh"}),
        act(&.{.{ .name = "kind", .value = "copy" }}, &.{"c"}),
        act(&.{.{ .name = "category", .value = "extra" }}, &.{}),
    };
    const lines = try listing.compare(a, &want, buck2_dir, &differs, engine_dir);
    const expected = [_][]const u8{
        "action 0 category: Buck2 \"genrule\", the engine none",
        "action 0 cmd: Buck2 \"[bash, $OUT(root//pkg:t)/s]\", the engine \"[bash, -x]\"",
        "action 0 outputs: Buck2 [\"o\"], the engine [\"o\", \"p\"]",
        "action 2 outputs: Buck2 [], the engine [\"c\"]",
        "action 3: the engine has it (extra), Buck2 has not",
    };
    try t.expectEqual(expected.len, lines.len);
    for (expected, lines) |e, l| try t.expectEqualStrings(e, l);
    const fewer = try listing.compare(a, &want, buck2_dir, same[0..1], engine_dir);
    try t.expectEqual(@as(usize, 2), fewer.len);
    try t.expectEqualStrings("action 1: Buck2 has it (), the engine has not", fewer[0]);
    try t.expectEqualStrings("action 2: Buck2 has it (), the engine has not", fewer[1]);
    // Outputs that differ in a path, not in their number.
    const renamed = [_]listing.Action{act(&.{.{ .name = "kind", .value = "copy" }}, &.{"d"})};
    const named = [_]listing.Action{act(&.{.{ .name = "kind", .value = "copy" }}, &.{"c"})};
    try t.expectEqualStrings("action 0 outputs: Buck2 [\"d\"], the engine [\"c\"]", (try listing.compare(a, &renamed, buck2_dir, &named, engine_dir))[0]);
}

test "listing: two listings match when each action's compared attributes and outputs agree once paths are normalized; each difference is a line" {
    try sweep(comparesListings);
}
