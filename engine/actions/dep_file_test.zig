//! Artifact tags in `ctx.actions` (registry.zig, `artifact_tag`), the dep files of a run (run.zig, `dep_files`) as their record holds
//! them (record.zig, `DepFile`), and a dep file read (dep_file.zig): the line refused with its number, and the inputs the key keeps.

const std = @import("std");
const kit = @import("kit_test.zig");
const record = @import("record.zig");
const dep_file = @import("dep_file.zig");
const t = std.testing;

/// `a.c` and `h.h` source artifacts, `o` and `d` outputs, `t` and `u` tags: the lines before each body.
const head =
    \\    a = test_artifact("a.c")
    \\    h = test_artifact("h.h")
    \\    o = ctx.actions.declare_output("o")
    \\    d = ctx.actions.declare_output("d")
    \\    t = ctx.actions.artifact_tag()
    \\    u = ctx.actions.artifact_tag()
    \\
;

test "artifact_tag: each call makes a new tag, written ArtifactTag(...); it takes no argument" {
    try kit.expectBody("    t = ctx.actions.artifact_tag()\n    u = ctx.actions.artifact_tag()\n    out = [repr(t), type(t), t == u, t == t, len({t: 1, u: 2})]\n", "[\"ArtifactTag(...)\", \"ArtifactTag\", False, True, 2]");
    try kit.expectBodyRefused("    ctx.actions.artifact_tag(1)\n", "artifact_tag: got 1 arguments, want at most 0");
}

test "artifact_tag: a tag a dynamic step makes is its step's, keyed below its target's (defect: two steps' tags of one number equal)" {
    try kit.expectBody("    a = ctx.actions.artifact_tag()\n    test_in_step(ctx.actions, 1)\n    b = ctx.actions.artifact_tag()\n    out = [test_tag_id(a).endswith(\"#0\"), \"/__dynamic_\" in test_tag_id(a), test_tag_id(b).endswith(\"/__dynamic_1__#1\"), test_tag_id(b).startswith(test_tag_id(a)[:-2])]\n", "[True, False, True, True]");
}

test "run: a dep file's record names the output its tag tags and the inputs it tags, by their indexes (defect: the dep file reads untagged inputs)" {
    try kit.expectBody(head ++
        \\    ctx.actions.run(cmd_args("cc", a, u.tag_inputs(h), t.tag_inputs(cmd_args(h, hidden = [a])), "-MF", t.tag_artifacts(d.as_output()), o.as_output()), category = "cc", dep_files = {"deps": t})
    , "ok\ncc - [src root//a.c, src root//h.h] -> [{t}/d file_or_directory, {t}/o file_or_directory]: [\"cc\", \"./a.c\", \"./h.h\", \"./h.h\", \"-MF\", \"{t}/d\", \"{t}/o\"] dep_file deps #0 [0 1]");
    // Two dep files, the output of the second listed first; an input tagged by both is in each.
    try kit.expectBody(head ++
        \\    ctx.actions.run(cmd_args(u.tag_artifacts(o.as_output()), t.tag_inputs(a), u.tag_inputs(a), t.tag_artifacts(d.as_output()), h), category = "cc", dep_files = {"x": t, "y": u})
    , "ok\ncc - [src root//a.c, src root//h.h] -> [{t}/o file_or_directory, {t}/d file_or_directory]: [\"{t}/o\", \"./a.c\", \"./a.c\", \"{t}/d\", \"./h.h\"] dep_file x #1 [0] dep_file y #0 [0]");
}

test "run: dep_files refused as Buck2 refuses them: a tag of no output or two, one tag under two keys, an input met with two dep files' tags at once" {
    try kit.expectBodyRefused(head ++ "    ctx.actions.run(cmd_args(t.tag_inputs(a), o.as_output()), category = \"c\", dep_files = {\"deps\": t})\n", "`dep_files` value with key `deps` has an invalid count of associated outputs. Expected 1, got 0.");
    try kit.expectBodyRefused(head ++ "    ctx.actions.run(t.tag_artifacts(cmd_args(o.as_output(), d.as_output())), category = \"c\", dep_files = {\"deps\": t})\n", "`dep_files` value with key `deps` has an invalid count of associated outputs. Expected 1, got 2.");
    // An output tagged by `tag_inputs` only is not the dep file.
    try kit.expectBodyRefused(head ++ "    ctx.actions.run(t.tag_inputs(cmd_args(a, o.as_output())), category = \"c\", dep_files = {\"deps\": t})\n", "`dep_files` value with key `deps` has an invalid count of associated outputs. Expected 1, got 0.");
    try kit.expectBodyRefused(head ++ "    ctx.actions.run(t.tag_artifacts(o.as_output()), category = \"c\", dep_files = {\"a\": t, \"b\": t})\n", "`dep_files` with keys `a` and `b` are using the same tag");
    try kit.expectBodyRefused(head ++ "    ctx.actions.run(cmd_args(t.tag_artifacts(o.as_output()), u.tag_artifacts(d.as_output()), t.tag_inputs(u.tag_inputs(h))), category = \"c\", dep_files = {\"a\": t, \"b\": u})\n", "Dep-files input `<source artifact h.h>` is tagged with multiple tags relevant for dep-files: `b` and `a`");
    // One dep file's tag met twice around an input counts twice, as Buck2 counts it.
    try kit.expectBodyRefused(head ++ "    ctx.actions.run(cmd_args(t.tag_artifacts(o.as_output()), t.tag_inputs(t.tag_artifacts(h))), category = \"c\", dep_files = {\"a\": t})\n", "Dep-files input `<source artifact h.h>` is tagged with multiple tags relevant for dep-files: `a` and `a`");
    // A tag that is no dep file's does not count; nor do two dep files' tags met apart.
    try kit.expectBody(head ++ "    ctx.actions.run(cmd_args(t.tag_artifacts(o.as_output()), u.tag_inputs(t.tag_inputs(h)), d.as_output()), category = \"c\", dep_files = {\"a\": t})\n", "ok\nc - [src root//h.h] -> [{t}/o file_or_directory, {t}/d file_or_directory]: [\"{t}/o\", \"./h.h\", \"{t}/d\"] dep_file a #0 [0]");
    try kit.expectBodyRefused(head ++ "    ctx.actions.run([o.as_output()], category = \"c\", incremental_metadata_ignore_tags = [t])\n", "ctx.actions.run: `incremental_metadata_ignore_tags` is not supported by the engine yet");
}

/// A run of three inputs, the paths `paths`; the dep file `deps` (output 0) tags inputs 0 and 2, `more` (output 1) tags input 2.
const run: record.Run = .{ .arguments = &.{"cc"}, .dep_files = &.{ .{ .key = "deps", .output = 0, .inputs = &.{ 0, 2 } }, .{ .key = "more", .output = 1, .inputs = &.{2} } } };
const paths = [_][]const u8{ "inc/a.h", "src/b.c", "gen/dir" };

fn kept(contents: []const ?[]const u8) ![3]bool {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var refusal: dep_file.Refusal = .{};
    var key: []const u8 = "";
    const flags = try dep_file.narrow(arena.allocator(), run, &paths, contents, &refusal, &key);
    return flags[0..3].*;
}

test "dep file: an input every dep file that tags it leaves unnamed is left out; an untagged input and a named one are kept, and every input when a dep file is missing" {
    // `more` was not written: nothing narrows, though `deps` names nothing (Buck2 reads no dep file when one is missing).
    try t.expectEqual([3]bool{ true, true, true }, try kept(&.{ "", null }));
    try t.expectEqual([3]bool{ true, true, true }, try kept(&.{ null, "" }));
    // Both written, naming nothing: both tagged inputs are left out.
    try t.expectEqual([3]bool{ false, true, false }, try kept(&.{ "", "" }));
    // Both written, neither names input 2 (a directory) nor anything below it: left out.
    try t.expectEqual([3]bool{ false, true, false }, try kept(&.{ "src/b.c\n", "gen" ++ "x/y\n" }));
    // A path below the directory input keeps it; `inc` above input 0 keeps it; lines trimmed, blank ones skipped.
    try t.expectEqual([3]bool{ true, true, true }, try kept(&.{ "\n  inc \r\n\t\n", "gen/dir/x.h" }));
    // The exact path, in the second dep file only, keeps input 2.
    try t.expectEqual([3]bool{ false, true, true }, try kept(&.{ "inc/a.hh\nin", "gen/dir" }));
}

test "dep file: a line that is not a forward relative path is refused with its line number and its dep file's key (defect: a bad line read as a path, narrowing the key)" {
    const Case = struct { []const u8, []const u8 };
    const cases = [_]Case{
        .{ "a.h\n\n/abs/b.h\n", "Invalid line 3 in dep file `deps`: expected a relative path but got an absolute path instead: `/abs/b.h`" },
        .{ "  ../up.h  ", "Invalid line 1 in dep file `deps`: expected a normalized path but got an un-normalized path instead: `../up.h`" },
        .{ "a\nb\n./c", "Invalid line 3 in dep file `deps`: expected a normalized path but got an un-normalized path instead: `./c`" },
        .{ "a//b", "Invalid line 1 in dep file `deps`: Relative path contains an empty path component: `a//b`" },
        .{ "x\ndir/", "Invalid line 2 in dep file `deps`: Relative path contains an empty path component: `dir/`" },
        .{ "a\\b", "Invalid line 1 in dep file `deps`: Relative path contains a backslash: `a\\b`" },
    };
    for (cases) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var refusal: dep_file.Refusal = .{};
        var key: []const u8 = "";
        try t.expectError(error.BadLine, dep_file.narrow(arena.allocator(), run, &paths, &.{ c[0], "gen/dir" }, &refusal, &key));
        try t.expectEqualStrings(c[1], try refusal.message(arena.allocator(), key));
    }
    // In the second dep file: its key.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var refusal: dep_file.Refusal = .{};
    var key: []const u8 = "";
    try t.expectError(error.BadLine, dep_file.narrow(arena.allocator(), run, &paths, &.{ "", "ok\n/x" }, &refusal, &key));
    try t.expectEqualStrings("Invalid line 2 in dep file `more`: expected a relative path but got an absolute path instead: `/x`", try refusal.message(arena.allocator(), key));
    // Parsing alone: the paths in order.
    var r2: dep_file.Refusal = .{};
    const got = try dep_file.parse(arena.allocator(), " b \n\na/c\n", &r2);
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualStrings("b", got[0]);
    try t.expectEqualStrings("a/c", got[1]);
}

test "dep file: narrowing runs out of memory cleanly" {
    try kit.sweep({}, struct {
        fn f(_: void, a: std.mem.Allocator) !void {
            var refusal: dep_file.Refusal = .{};
            var key: []const u8 = "";
            _ = try dep_file.narrow(a, run, &paths, &.{ "inc/a.h\nx", "gen" }, &refusal, &key);
            _ = try dep_file.narrow(a, run, &paths, &.{ "inc/a.h", null }, &refusal, &key);
            _ = try refusal.message(a, "k");
        }
    }.f);
}

/// A run's record with two dep files, one with inputs and one with none.
const with_dep_files: record.Record = .{
    .category = "run",
    .identifier = null,
    .inputs = &.{ .{ .base = .{ .source = .{ .cell = "root", .path = "a.h" } } }, .{ .base = .{ .source = .{ .cell = "root", .path = "b.h" } } } },
    .outputs = &.{ .{ .path = "out/d", .type = .file, .content_based = true }, .{ .path = "out/o", .type = .file, .content_based = true } },
    .payload = .{ .run = .{ .arguments = &.{"cc"}, .dep_files = &.{ .{ .key = "deps", .output = 1, .inputs = &.{ 0, 1 } }, .{ .key = "e", .output = 0, .inputs = &.{} } } } },
};

test "record: writing and reading a run's dep files runs out of memory cleanly" {
    try kit.sweep({}, struct {
        fn f(_: void, a: std.mem.Allocator) !void {
            const back = try record.decode(a, try record.encode(a, with_dep_files));
            try t.expectEqual(@as(usize, 2), back.payload.run.dep_files.len);
        }
    }.f);
}

test "record: a run's dep files are written after expect_eligible_for_dedupe, only when there is one, and read back (defect: a run without dep files written in new bytes)" {
    const a = t.allocator;
    const outs = &[_]record.Output{ .{ .path = "out/d", .type = .file, .content_based = true }, .{ .path = "out/o", .type = .file, .content_based = true } };
    const ins = &[_]record.Input{ .{ .base = .{ .source = .{ .cell = "root", .path = "a.h" } } }, .{ .base = .{ .source = .{ .cell = "root", .path = "b.h" } } } };
    const without: record.Record = .{ .category = "run", .identifier = null, .inputs = ins, .outputs = outs, .payload = .{ .run = .{ .arguments = &.{"cc"} } } };
    var with = without;
    with.payload.run.dep_files = &.{ .{ .key = "deps", .output = 1, .inputs = &.{ 0, 1 } }, .{ .key = "e", .output = 0, .inputs = &.{} } };
    const plain = try record.encode(a, without);
    defer a.free(plain);
    const tagged = try record.encode(a, with);
    defer a.free(tagged);
    try t.expectEqualSlices(u8, plain, tagged[0..plain.len]);
    try t.expectEqualSlices(u8, "\x02" ++ "\x04deps\x01\x02\x00\x01" ++ "\x01e\x00\x00", tagged[plain.len..]);
    var arena = std.heap.ArenaAllocator.init(a);
    defer arena.deinit();
    const back = try record.decode(arena.allocator(), tagged);
    try t.expectEqual(@as(usize, 2), back.payload.run.dep_files.len);
    try t.expectEqualStrings("deps", back.payload.run.dep_files[0].key);
    try t.expectEqualSlices(u32, &.{ 0, 1 }, back.payload.run.dep_files[0].inputs);
    try t.expectEqual(@as(u32, 0), back.payload.run.dep_files[1].output);
    try t.expectEqualSlices(u8, tagged, try record.encode(arena.allocator(), back));
    // A count of 0 is not the one encoding of no dep file; each strict prefix of the trailer ends inside a field.
    try t.expectError(error.Inconsistent, record.decode(arena.allocator(), try std.mem.concat(arena.allocator(), u8, &.{ plain, "\x00" })));
    for (plain.len + 1..tagged.len) |n| try t.expectError(error.Truncated, record.decode(arena.allocator(), tagged[0..n]));
    // Out of range, repeated or unordered values are neither written nor read.
    const bad = [_][]const record.DepFile{
        &.{.{ .key = "d", .output = 2, .inputs = &.{} }},
        &.{.{ .key = "d", .output = 0, .inputs = &.{2} }},
        &.{.{ .key = "d", .output = 0, .inputs = &.{ 1, 0 } }},
        &.{.{ .key = "d", .output = 0, .inputs = &.{ 1, 1 } }},
        &.{ .{ .key = "d", .output = 0, .inputs = &.{} }, .{ .key = "d", .output = 1, .inputs = &.{} } },
    };
    for (bad) |deps| {
        var r = without;
        r.payload.run.dep_files = deps;
        try t.expectError(error.Inconsistent, record.encode(arena.allocator(), r));
        var ok = without;
        ok.payload.run.dep_files = &.{.{ .key = "d", .output = 0, .inputs = &.{} }};
        // The same bytes with the bad dep files spliced in are refused by decode.
        const good_bytes = try record.encode(arena.allocator(), ok);
        var w: std.Io.Writer.Allocating = .init(arena.allocator());
        try w.writer.writeAll(good_bytes[0..plain.len]);
        try w.writer.writeByte(@intCast(deps.len));
        for (deps) |dp| {
            try w.writer.writeByte(@intCast(dp.key.len));
            try w.writer.writeAll(dp.key);
            try w.writer.writeByte(@intCast(dp.output));
            try w.writer.writeByte(@intCast(dp.inputs.len));
            for (dp.inputs) |i| try w.writer.writeByte(@intCast(i));
        }
        try t.expectError(error.Inconsistent, record.decode(arena.allocator(), w.written()));
    }
}
