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
        .{ "target \"x\"\naction 0\nother\n", "3: an action holds `attr`, `owner`, `output` and `input` lines, then `end`" },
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
        .{ "target \"x\"\naction 0\nattr x\n", "3: a JSON string is expected" },
        .{ "target \"x\"\naction 0\nattr \"n\"\n", "3: two JSON strings are separated by a space" },
        .{ "target \"x\"\naction 0\nattr \"n\" v\n", "3: a JSON string is expected" },
        .{ "target \"x\"\naction 0\noutput o\n", "3: a JSON string is expected" },
        .{ "target \"x\"\nplatform p\n", "2: a JSON string is expected" },
        .{ "fails p\n", "1: a JSON string is expected" },
        .{ "fails \"p\" l\n", "1: a JSON string is expected" },
        .{ "failed \"boom\"\n", "1: `failed` before a `target`" },
        .{ "target \"x\"\nfailed \"boom\" z\n", "2: text after the last JSON string" },
        .{ "target \"x\"\naction 0\nowner x\n", "3: a JSON string is expected" },
        .{ "target \"x\"\naction 0\nowner \"o\" z\n", "3: text after the last JSON string" },
        .{ "target \"x\"\naction 0\ninput \"o\"\n", "3: two JSON strings are separated by a space" },
        .{ "target \"x\"\naction 0\ninput \"o\" p\n", "3: a JSON string is expected" },
        .{ "target \"x\"\naction 0\ninput \"o\" \"p\" z\n", "3: text after the last JSON string" },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], try refusedLine(a, c[0]));
}

fn parsesOneTarget(a: Allocator) !void {
    var r: listing.Refusal = .{};
    const l = try listing.parse(a, "target \"x (p#0123456789abcdef)\"\nplatform \"p\"\naction 0\nattr \"kind\" \"copy\"\noutput \"o\"\nend\n", &r);
    try t.expectEqual(@as(usize, 1), l.targets.len);
    try t.expectEqual(@as(usize, 0), l.fails.len);
    try t.expectEqualStrings("p", l.targets[0].platform);
    try t.expectEqual(@as(usize, 1), l.targets[0].actions.len);
    try t.expectEqualStrings("copy", l.targets[0].actions[0].get("kind").?);
    try t.expectEqualStrings("o", l.targets[0].actions[0].outputs[0]);
}

test "listing: a listing of one target gives that target with its action" {
    try sweep(parsesOneTarget);
}

fn parsesOwnersInputsAndFailures(a: Allocator) !void {
    var r: listing.Refusal = .{};
    const text =
        \\target "root//pkg:t (p#0123456789abcdef)"
        \\action 0
        \\attr "kind" "run"
        \\owner "root//pkg:g (p#0123456789abcdef)"
        \\output "o"
        \\input "root//pkg:h (p#0123456789abcdef)" "h.txt"
        \\input "root//pkg:h (p#0123456789abcdef)" "i.txt"
        \\end
        \\action 1
        \\output "p"
        \\end
        \\target "root//pkg:f (p#0123456789abcdef)"
        \\failed "error: boom"
        \\
    ;
    const l = try listing.parse(a, text, &r);
    try t.expectEqual(@as(usize, 2), l.targets.len);
    const x = l.targets[0].actions[0];
    try t.expectEqualStrings("root//pkg:g (p#0123456789abcdef)", x.owner);
    try t.expectEqual(@as(usize, 2), x.inputs.len);
    try t.expectEqualStrings("root//pkg:h (p#0123456789abcdef)", x.inputs[1].owner);
    try t.expectEqualStrings("i.txt", x.inputs[1].path);
    // An action with no `owner` line has none: the owner of one action is not carried to the next.
    try t.expectEqualStrings("", l.targets[0].actions[1].owner);
    try t.expectEqual(@as(usize, 0), l.targets[0].actions[1].inputs.len);
    try t.expectEqual(@as(?[]const u8, null), l.targets[0].failed);
    try t.expectEqualStrings("error: boom", l.targets[1].failed.?);
    try t.expectEqual(@as(usize, 0), l.targets[1].actions.len);
}

test "listing: an action's owner and the outputs it reads, and a target whose analysis failed, are read from their lines" {
    try sweep(parsesOwnersInputsAndFailures);
}

fn parsesNoTarget(a: Allocator) !void {
    var r: listing.Refusal = .{};
    const l = try listing.parse(a, "# no target\n\nfails \"p\" \"l\"\n", &r);
    try t.expectEqual(@as(usize, 0), l.targets.len);
    try t.expectEqual(@as(usize, 1), l.fails.len);
    try t.expectEqualStrings("l", l.failure("p").?);
}

test "listing: a listing of failing packages alone gives no target" {
    try sweep(parsesNoTarget);
}

test "listing: a line outside the form is refused, naming its number and what is wrong" {
    try sweep(refusesEachMalformedLine);
}

test "listing: the label of a configured label is what precedes its configuration" {
    try t.expectEqualStrings("root//pkg:t", listing.unconfigured("root//pkg:t (cfg#0123456789abcdef)"));
    try t.expectEqualStrings("root//pkg:t", listing.unconfigured("root//pkg:t"));
}

test "listing: each kind of action has Buck2's name, and the engine's npm actions a name made the same way" {
    const want = [_][2][]const u8{
        .{ "write", "write" },
        .{ "write_json", "write" },
        .{ "write_macros_to_file", "writemacrostofile" },
        .{ "copy", "copy" },
        .{ "symlinked_dir", "symlinkeddir" },
        .{ "download_file", "downloadfile" },
        .{ "cas_artifact", "casartifact" },
        .{ "run", "run" },
        .{ "npm_unpack", "npmunpack" },
        .{ "npm_tree", "npmtree" },
        .{ "npm_scripts", "npmscripts" },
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
        .{
            .category = "copy",
            .identifier = "d",
            .inputs = &.{},
            .outputs = &.{output(out_dir)},
            .payload = .{ .copy = .{ .mode = .copy, .executable = null } },
        },
        .{
            .category = "link",
            .identifier = null,
            .inputs = &.{},
            .outputs = &.{output(out_dir ++ "/a.out")},
            .payload = .{ .run = .{ .arguments = &.{"ld"} } },
            .exec_group = "Link",
        },
    };
    const got = try listing.fromRecords(a, &records);
    try t.expectEqual(records.len, got.len);
    // An output that is a target's directory itself has nothing after it, and keeps its whole path.
    try t.expectEqualStrings(out_dir, got[4].outputs[0]);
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
    // A record's execution group is `buck.exec_group`; a record with none has none.
    try t.expectEqualStrings("Link", got[5].get("buck.exec_group").?);
    try t.expectEqual(@as(?[]const u8, null), got[0].get("buck.exec_group"));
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
        // A content-based path has no configuration: an output of an action, or an input in the aquery's placeholder directory.
        .{ "[z, buck-out/v2/art/root/pkg/sub/__t__/output_artifacts/o/z.zip, buck-out/v2/art/root/__z__/aquery_placeholder/entries]", "[z, $OUT(root//pkg/sub:t)/o/z.zip, $OUT(root//:z)/entries]" },
        // An argument file: the path after the `@`.
        .{ "[ld, @buck-out/v2/art/root/0123456789abcdef/pkg/__b__/b.argsfile]", "[ld, @$OUT(root//pkg:b)/b.argsfile]" },
        .{ "@out/root/pkg/b__0123456789abcdef/b.argsfile", "@$OUT(root//pkg:b)/b.argsfile" },
        .{ "@pkg/a.c", "@pkg/a.c" },
        .{ "@", "@" },
        // A one-letter option glued to an output path (rustc's `-o<path>`): the path after the letter; any other such word is left.
        .{ "[rustc, -obuck-out/v2/art/root/rust/__l__/output_artifacts/LPPeD/libl.rs]", "[rustc, -o$OUT(root//rust:l)/LPPeD/libl.rs]" },
        .{ "-oout/root/rust/l__0123456789abcdef/LPPeD/libl.rs", "-o$OUT(root//rust:l)/LPPeD/libl.rs" },
        .{ "-L@out/root/t__0123456789abcdef/x", "-L@out/root/t__0123456789abcdef/x" },
        .{ "-opkg/a.rs", "-opkg/a.rs" },
        .{ "--out/root/t__0123456789abcdef/x", "--out/root/t__0123456789abcdef/x" },
        .{ "-1out/root/t__0123456789abcdef/x", "-1out/root/t__0123456789abcdef/x" },
        .{ "-o", "-o" },
        // An output of an anon target with a content-based path, as Buck2's aquery prints it, and as the engine has it.
        .{ "@buck-out/v2/art-anon/anonaquery_placeholder/___compiler_type_flags_anon_rule__/compiler_type_args", "@$OUT(anon//:_compiler_type_flags_anon_rule)/compiler_type_args" },
        .{ "buck-out/v2/art-anon/anonoutput_artifacts/__a__/d/o", "$OUT(anon//:a)/d/o" },
        .{ "@out/anon/_compiler_type_flags_anon_rule__0123456789abcdef/compiler_type_args", "@$OUT(anon//:_compiler_type_flags_anon_rule)/compiler_type_args" },
        // Not output paths: left as they are.
        .{ "buck-out/v2/art-anon/anonaquery_placeholder/__a__", "buck-out/v2/art-anon/anonaquery_placeholder/__a__" },
        .{ "buck-out/v2/art-anon/aquery_placeholder/__a__/x", "buck-out/v2/art-anon/aquery_placeholder/__a__/x" },
        .{ "buck-out/v2/art-anon/anonother/__a__/x", "buck-out/v2/art-anon/anonother/__a__/x" },
        .{ "buck-out/v2/art-anon/anonaquery_placeholder/a/x", "buck-out/v2/art-anon/anonaquery_placeholder/a/x" },
        .{ "buck-out/v2/art-anon/anonaquery_placeholder/__a/x", "buck-out/v2/art-anon/anonaquery_placeholder/__a/x" },
        .{ "buck-out/v2/art-anon/anonaquery_placeholder/a__/x", "buck-out/v2/art-anon/anonaquery_placeholder/a__/x" },
        .{ "buck-out/v2/art-anon/anonaquery_placeholder/____/x", "buck-out/v2/art-anon/anonaquery_placeholder/____/x" },
        .{ "buck-out/v2/art/root/pkg/__t__/other/x", "buck-out/v2/art/root/pkg/__t__/other/x" },
        .{ "buck-out/v2/art/root/pkg/__t__/output_artifacts", "buck-out/v2/art/root/pkg/__t__/output_artifacts" },
        .{ "buck-out/v2/art/root/nothash/pkg/__t__/x", "buck-out/v2/art/root/nothash/pkg/__t__/x" },
        .{ "buck-out/v2/art/root/0123456789abcdef/pkg/x", "buck-out/v2/art/root/0123456789abcdef/pkg/x" },
        .{ "buck-out/v2/art/root", "buck-out/v2/art/root" },
        .{ "out/root/pkg/t__0123456789abcdeg/x", "out/root/pkg/t__0123456789abcdeg/x" },
        .{ "out/root/pkg/__0123456789abcdef/x", "out/root/pkg/__0123456789abcdef/x" },
        .{ "out/root", "out/root" },
        .{ "out/root/x-zzzzzzzzzzzzzzzz/y", "out/root/x-zzzzzzzzzzzzzzzz/y" },
        .{ "out/root/pkg/abc0123456789abcdef/x", "out/root/pkg/abc0123456789abcdef/x" },
        .{ "out/root/pkg/t__0123456789ABCDEF/x", "out/root/pkg/t__0123456789ABCDEF/x" },
        // A configuration that is not 16 hexadecimal digits, nor two of them after a `-`.
        .{ "buck-out/v2/art/root/0123456789abcdefX0123456789abcdef/pkg/__t__/x", "buck-out/v2/art/root/0123456789abcdefX0123456789abcdef/pkg/__t__/x" },
        .{ "buck-out/v2/art/root/zzzzzzzzzzzzzzzz-0123456789abcdef/pkg/__t__/x", "buck-out/v2/art/root/zzzzzzzzzzzzzzzz-0123456789abcdef/pkg/__t__/x" },
        .{ "buck-out/v2/art/root/0123456789abcdef-zzzzzzzzzzzzzzzz/pkg/__t__/x", "buck-out/v2/art/root/0123456789abcdef-zzzzzzzzzzzzzzzz/pkg/__t__/x" },
        // A part that begins `__` and does not end with it.
        .{ "buck-out/v2/art/root/0123456789abcdef/pkg/__txx/x", "buck-out/v2/art/root/0123456789abcdef/pkg/__txx/x" },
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
        // A base with no parts, or with an empty part.
        .{ "../x", "", "../x" },
        .{ "../x", "o/", "x" },
    };
    for (cases) |c| try t.expectEqualStrings(c[2], try listing.resolveRelative(a, c[0], &[_][]const u8{c[1]}));
}

test "listing: a path relative to an output's directory is made a path below the project's root; `..` above the root stays" {
    try sweep(resolvesRelative);
}

fn resolvesFromTheFirstBaseThatGivesAnOutputPath(a: Allocator) !void {
    const own = "o/a";
    const dir = buck2_dir ++ "/d";
    // The first base gives no output path, the second does.
    try t.expectEqualStrings("[" ++ buck2_dir ++ "/x]", try listing.resolveRelative(a, "[../x]", &.{ own, dir }));
    // The first base that does is taken, though a later one does too.
    try t.expectEqualStrings("[" ++ buck2_dir ++ "/x]", try listing.resolveRelative(a, "[../x]", &.{ dir, buck2_dir ++ "/e/f" }));
    // None does: the first.
    try t.expectEqualStrings("[o/x]", try listing.resolveRelative(a, "[../x]", &.{ own, "p/q" }));
}

test "listing: a relative path is taken from the first of several directories under which it is an output path, else from the first" {
    try sweep(resolvesFromTheFirstBaseThatGivesAnOutputPath);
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
        act(&.{.{ .name = "kind", .value = "copy" }}, &.{"c"}),
    };
    const same = [_]listing.Action{
        act(&.{ .{ .name = "kind", .value = "run" }, .{ .name = "category", .value = "genrule" }, .{ .name = "cmd", .value = "[bash, " ++ engine_dir ++ "/s]" } }, &.{"o"}),
        act(&.{ .{ .name = "kind", .value = "write" }, .{ .name = "contents", .value = "P/../../q/u__0123456789abcdef/u" } }, &.{"w/w.sh"}),
        act(&.{.{ .name = "kind", .value = "copy" }}, &.{"c"}),
    };
    try t.expectEqual(@as(usize, 0), (try listing.compare(a, &want, buck2_dir, &same, engine_dir)).len);
    const differs = [_]listing.Action{
        act(&.{ .{ .name = "kind", .value = "run" }, .{ .name = "cmd", .value = "[bash, -x]" } }, &.{ "o", "p" }),
        act(&.{ .{ .name = "kind", .value = "write" }, .{ .name = "contents", .value = "P/../../q/u__0123456789abcdef/u" } }, &.{"w/w.sh"}),
        act(&.{.{ .name = "kind", .value = "copy" }}, &.{ "c", "d" }),
        act(&.{.{ .name = "category", .value = "extra" }}, &.{"x"}),
    };
    const lines = try listing.compare(a, &want, buck2_dir, &differs, engine_dir);
    const expected = [_][]const u8{
        "action \"c\" outputs: Buck2 [\"c\"], the engine [\"c\", \"d\"]",
        "action \"o\" category: Buck2 \"genrule\", the engine none",
        "action \"o\" cmd: Buck2 \"[bash, $OUT(root//pkg:t)/s]\", the engine \"[bash, -x]\"",
        "action \"o\" outputs: Buck2 [\"o\"], the engine [\"o\", \"p\"]",
        "action \"x\": the engine has it (extra), Buck2 has not",
    };
    try t.expectEqual(expected.len, lines.len);
    for (expected, lines) |e, l| try t.expectEqualStrings(e, l);
    const fewer = try listing.compare(a, &want, buck2_dir, same[0..1], engine_dir);
    try t.expectEqual(@as(usize, 2), fewer.len);
    try t.expectEqualStrings("action \"c\": Buck2 has it (), the engine has not", fewer[0]);
    try t.expectEqualStrings("action \"w/w.sh\": Buck2 has it (), the engine has not", fewer[1]);
}

test "listing: two listings match when each action's compared attributes and outputs agree once paths are normalized; each difference is a line" {
    try sweep(comparesListings);
}

fn comparesActionsWhateverTheirOrder(a: Allocator) !void {
    const entries = act(&.{ .{ .name = "kind", .value = "write" }, .{ .name = "identifier", .value = "entries" } }, &.{"entries"});
    const zip = act(&.{ .{ .name = "kind", .value = "run" }, .{ .name = "category", .value = "zip" } }, &.{"z.zip"});
    const bare = act(&.{.{ .name = "kind", .value = "copy" }}, &.{});
    // A written file with no output is identified by the empty key, as `bare` is.
    const unnamed = act(&.{ .{ .name = "kind", .value = "write" }, .{ .name = "contents", .value = "x" } }, &.{});
    const want = [_]listing.Action{ zip, entries, bare, unnamed };
    const got = [_]listing.Action{ bare, unnamed, entries, zip };
    try t.expectEqual(@as(usize, 0), (try listing.compare(a, &want, buck2_dir, &got, engine_dir)).len);
}

test "listing: the same actions in a different order match, each identified by its first output" {
    try sweep(comparesActionsWhateverTheirOrder);
}

fn namesActionsByTheirOutputs(a: Allocator) !void {
    const kind = [_]listing.Attr{.{ .name = "kind", .value = "copy" }};
    // A later output that differs is a difference of the outputs of one action.
    const later = try listing.compare(a, &.{act(&kind, &.{ "c", "d" })}, buck2_dir, &.{act(&kind, &.{ "c", "e" })}, engine_dir);
    try t.expectEqual(@as(usize, 1), later.len);
    try t.expectEqualStrings("action \"c\" outputs: Buck2 [\"c\", \"d\"], the engine [\"c\", \"e\"]", later[0]);
    // A first output that differs is an action each side lacks, in the order of their outputs.
    const first = try listing.compare(a, &.{act(&kind, &.{"d"})}, buck2_dir, &.{act(&kind, &.{"c"})}, engine_dir);
    try t.expectEqual(@as(usize, 2), first.len);
    try t.expectEqualStrings("action \"c\": the engine has it (), Buck2 has not", first[0]);
    try t.expectEqualStrings("action \"d\": Buck2 has it (), the engine has not", first[1]);
    // An action only Buck2 has is named with its category.
    const zip = [_]listing.Attr{ .{ .name = "kind", .value = "run" }, .{ .name = "category", .value = "zip" } };
    const lacking = try listing.compare(a, &.{act(&zip, &.{"z.zip"})}, buck2_dir, &.{}, engine_dir);
    try t.expectEqual(@as(usize, 1), lacking.len);
    try t.expectEqualStrings("action \"z.zip\": Buck2 has it (zip), the engine has not", lacking[0]);
    // An attribute only the engine's action has.
    const named = [_]listing.Attr{ .{ .name = "kind", .value = "copy" }, .{ .name = "identifier", .value = "i" } };
    const extra = try listing.compare(a, &.{act(&kind, &.{"c"})}, buck2_dir, &.{act(&named, &.{"c"})}, engine_dir);
    try t.expectEqual(@as(usize, 1), extra.len);
    try t.expectEqualStrings("action \"c\" identifier: Buck2 none, the engine \"i\"", extra[0]);
}

fn comparesExecGroups(a: Allocator) !void {
    const copy = [_]listing.Attr{.{ .name = "kind", .value = "copy" }};
    const link = [_]listing.Attr{ .{ .name = "buck.exec_group", .value = "Link" }, .{ .name = "kind", .value = "copy" } };
    const default = [_]listing.Attr{ .{ .name = "buck.exec_group", .value = "DefaultExecGroup" }, .{ .name = "kind", .value = "copy" } };
    // The same group on both sides, and none on both, match.
    try t.expectEqual(@as(usize, 0), (try listing.compare(a, &.{act(&link, &.{"c"})}, buck2_dir, &.{act(&link, &.{"c"})}, engine_dir)).len);
    try t.expectEqual(@as(usize, 0), (try listing.compare(a, &.{act(&copy, &.{"c"})}, buck2_dir, &.{act(&copy, &.{"c"})}, engine_dir)).len);
    // Another group, and a group one side alone gives, differ.
    const other = try listing.compare(a, &.{act(&link, &.{"c"})}, buck2_dir, &.{act(&default, &.{"c"})}, engine_dir);
    try t.expectEqual(@as(usize, 1), other.len);
    try t.expectEqualStrings("action \"c\" buck.exec_group: Buck2 \"Link\", the engine \"DefaultExecGroup\"", other[0]);
    const lacking = try listing.compare(a, &.{act(&default, &.{"c"})}, buck2_dir, &.{act(&copy, &.{"c"})}, engine_dir);
    try t.expectEqual(@as(usize, 1), lacking.len);
    try t.expectEqualStrings("action \"c\" buck.exec_group: Buck2 \"DefaultExecGroup\", the engine none", lacking[0]);
}

test "listing: an action's execution group is compared: the same group, or none on both sides, matches; another, or one side's alone, differs" {
    try sweep(comparesExecGroups);
}

test "listing: an action only one side has, or whose outputs differ, is named by its outputs" {
    try sweep(namesActionsByTheirOutputs);
}

fn comparesPathsRelativeToAnotherOutput(a: Allocator) !void {
    // A script writes a path relative to the directory `d/e`, an output of another action of its target; relative to the script's own
    // directory it is no output path in either layout.
    const write = [_]listing.Attr{ .{ .name = "kind", .value = "write" }, .{ .name = "contents", .value = "tar -f ../../a.tar" } };
    const dir_kind = [_]listing.Attr{.{ .name = "kind", .value = "copy" }};
    const actions_of = [_]listing.Action{ act(&write, &.{"s.sh"}), act(&dir_kind, &.{"d/e"}) };
    try t.expectEqual(@as(usize, 0), (try listing.compare(a, &actions_of, buck2_dir, &actions_of, engine_dir)).len);
    const other = [_]listing.Attr{ .{ .name = "kind", .value = "write" }, .{ .name = "contents", .value = "tar -f $OUT(root//pkg:t)/a.tar" } };
    const same = [_]listing.Action{ act(&other, &.{"s.sh"}), act(&dir_kind, &.{"d/e"}) };
    try t.expectEqual(@as(usize, 0), (try listing.compare(a, &actions_of, buck2_dir, &same, engine_dir)).len);
}

test "listing: a path a script writes relative to another output of its target matches in both layouts" {
    try sweep(comparesPathsRelativeToAnotherOutput);
}

fn comparesPathsRelativeToAnOutputsDirectory(a: Allocator) !void {
    // zig_distribution: a link from the directory of its output `zig` (`relative_to = (zig, 1)`) to an output of the target `d` beside it.
    const buck2_ln = [_]listing.Attr{ .{ .name = "kind", .value = "run" }, .{ .name = "cmd", .value = "[ln, -sf, ../__d__/dist/zig, " ++ buck2_dir ++ "/zig]" } };
    const engine_ln = [_]listing.Attr{ .{ .name = "kind", .value = "run" }, .{ .name = "cmd", .value = "[ln, -sf, ../d__0123456789abcdef/dist/zig, " ++ engine_dir ++ "/zig]" } };
    try t.expectEqual(@as(usize, 0), (try listing.compare(a, &.{act(&buck2_ln, &.{"zig"})}, buck2_dir, &.{act(&engine_ln, &.{"zig"})}, engine_dir)).len);
    // Another target's output is a difference that names both, each as the output of the target beside it.
    const other_ln = [_]listing.Attr{ .{ .name = "kind", .value = "run" }, .{ .name = "cmd", .value = "[ln, -sf, ../e__0123456789abcdef/dist/zig, " ++ engine_dir ++ "/zig]" } };
    const lines = try listing.compare(a, &.{act(&buck2_ln, &.{"zig"})}, buck2_dir, &.{act(&other_ln, &.{"zig"})}, engine_dir);
    try t.expectEqual(@as(usize, 1), lines.len);
    try t.expectEqualStrings("action \"zig\" cmd: Buck2 \"[ln, -sf, $OUT(root//pkg:d)/dist/zig, $OUT(root//pkg:t)/zig]\", the engine \"[ln, -sf, $OUT(root//pkg:e)/dist/zig, $OUT(root//pkg:t)/zig]\"", lines[0]);
    // From the output taken as a directory, the path to the target beside it lands inside the target's own directory: that base is
    // passed over for the directory of the output, in each layout.
    try t.expectEqualStrings("[buck-out/v2/art/root/0123456789abcdef/pkg/__s__/x]", try listing.resolveRelative(a, "[../__s__/x]", &.{ buck2_dir ++ "/o", buck2_dir }));
    try t.expectEqualStrings("[out/root/pkg/s__0123456789abcdef/x]", try listing.resolveRelative(a, "[../s__0123456789abcdef/x]", &.{ engine_dir ++ "/o", engine_dir }));
    try t.expectEqualStrings("[out/root/pkg/s__0123456789abcdef-0123456789abcdef/x]", try listing.resolveRelative(a, "[../s__0123456789abcdef-0123456789abcdef/x]", &.{ engine_dir ++ "/o", engine_dir }));
    // A directory of the target named as a target's is taken when no base gives a plain output path, from the first that gives it.
    try t.expectEqualStrings("[" ++ buck2_dir ++ "/__pycache__/m.pyc]", try listing.resolveRelative(a, "[../__pycache__/m.pyc]", &.{ "p", buck2_dir ++ "/o", buck2_dir ++ "/q" }));
    // The target's own directory, with nothing below it, is an output path.
    try t.expectEqualStrings("[" ++ buck2_dir ++ "]", try listing.resolveRelative(a, "[../__t__]", &.{ "p", buck2_dir }));
}

test "listing: a command line's path relative to an output's directory, to an output of the target beside it, matches in both layouts" {
    try sweep(comparesPathsRelativeToAnOutputsDirectory);
}

fn normalizesAbsolutePathsBelowBuck2sProject(a: Allocator) !void {
    const cases = [_][2][]const u8{
        // Below a project staged in another buck-out: from the last `/buck-out/v2/`, after a `/`, as the engine's.
        .{ "/w/buck-out/v2/art/b/0123456789abcdef/x/__y__/y.work/project/buck-out/v2/art/root/pkg/__t__/aquery_placeholder/a.go", "/$OUT(root//pkg:t)/a.go" },
        .{ "@/w/buck-out/v2/art/root/0123456789abcdef/pkg/__t__/f.argsfile", "@/$OUT(root//pkg:t)/f.argsfile" },
        .{ "/out/root/pkg/t__0123456789abcdef/a.go", "/$OUT(root//pkg:t)/a.go" },
        // No output path after the last `/buck-out/v2/`: the earlier one found by a `/` is normalized, as before.
        .{ "/w/buck-out/v2/art/root/0123456789abcdef/pkg/__t__/buck-out/v2/x", "/w/$OUT(root//pkg:t)/buck-out/v2/x" },
        // A path that begins with `/buck-out/v2/` has no root before it: normalized after the `/` like any other.
        .{ "/buck-out/v2/art/root/0123456789abcdef/pkg/__t__/a", "/$OUT(root//pkg:t)/a" },
        .{ "/w/buck-out/v2/none", "/w/buck-out/v2/none" },
    };
    for (cases) |c| try t.expectEqualStrings(c[1], try listing.normalize(a, c[0]));
}

test "listing: an absolute path below Buck2's project, itself staged below another buck-out, is written as the engine's is" {
    try sweep(normalizesAbsolutePathsBelowBuck2sProject);
}

fn comparesCommandLineRelativePaths(a: Allocator) !void {
    // go_bootstrap_binary: `-o` relative to the directory of its sources, which Buck2's aquery prints as a content-based output.
    const srcs = [_]listing.Attr{.{ .name = "kind", .value = "symlinkeddir" }};
    const buck2_run = [_]listing.Attr{ .{ .name = "kind", .value = "run" }, .{ .name = "cmd", .value = "[go, --workdir, " ++ buck2_dir ++ "/__srcs__, -o, ../../output_artifacts/b]" } };
    const engine_run = [_]listing.Attr{ .{ .name = "kind", .value = "run" }, .{ .name = "cmd", .value = "[go, --workdir, " ++ engine_dir ++ "/__srcs__, -o, ../b]" } };
    const want = [_]listing.Action{ act(&buck2_run, &.{"b"}), act(&srcs, &.{"__srcs__"}) };
    const got = [_]listing.Action{ act(&engine_run, &.{"b"}), act(&srcs, &.{"__srcs__"}) };
    try t.expectEqual(@as(usize, 0), (try listing.compare(a, &want, buck2_dir, &got, engine_dir)).len);
    // Another output named in the engine's command line is a difference that names it.
    const other = [_]listing.Attr{ .{ .name = "kind", .value = "run" }, .{ .name = "cmd", .value = "[go, --workdir, " ++ engine_dir ++ "/__srcs__, -o, ../c]" } };
    const lines = try listing.compare(a, &want, buck2_dir, &.{ act(&other, &.{"b"}), act(&srcs, &.{"__srcs__"}) }, engine_dir);
    try t.expectEqual(@as(usize, 1), lines.len);
    try t.expectEqualStrings("action \"b\" cmd: Buck2 \"[go, --workdir, $OUT(root//pkg:t)/__srcs__, -o, $OUT(root//pkg:t)/b]\", the engine \"[go, --workdir, $OUT(root//pkg:t)/__srcs__, -o, $OUT(root//pkg:t)/c]\"", lines[0]);
    // A relative path glued to a flag is left as it is on both sides. A directory of Buck2's layout with nothing below its cell, or
    // nothing below its configuration, has no content-based directory to try: the actions still compare.
    const plain = [_]listing.Attr{ .{ .name = "kind", .value = "run" }, .{ .name = "cmd", .value = "[cc, -I../include]" } };
    try t.expectEqual(@as(usize, 0), (try listing.compare(a, &.{act(&plain, &.{"o"})}, buck2_dir, &.{act(&plain, &.{"o"})}, engine_dir)).len);
    for ([_][]const u8{ "buck-out/v2/art/root", "buck-out/v2/art/root/0123456789abcdef" }) |short| {
        try t.expectEqual(@as(usize, 0), (try listing.compare(a, &.{act(&buck2_run, &.{"b"})}, short, &.{act(&buck2_run, &.{"b"})}, short)).len);
    }
}

test "listing: a command line's path relative to another output of its target matches in both layouts, and another output differs" {
    try sweep(comparesCommandLineRelativePaths);
}
