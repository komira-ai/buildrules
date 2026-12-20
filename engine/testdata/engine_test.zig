//! Buck2's command as the engine's: `targets` with `--json` once (`--json-lines` dropped), `cquery`, `ctargets` and `uquery` (`query` too)
//! as written, every other argument as written, every other verb refused; and the real engine run over a tree.

const std = @import("std");
const t = std.testing;
const runner = @import("runner.zig");
const engine = runner.engine;
const tree = runner.tree;
const kit = @import("kit_test.zig");

test "targets is the engine's targets --json, each other argument kept in its place, a second --json and --json-lines dropped" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try engine.translate(a, &.{ "targets", "root//:", "--json", "--output-attribute", "name", "--json-lines" });
    try t.expectEqual(engine.Verb.targets, got.command.verb);
    const want = [_][]const u8{ "--json", "root//:", "--output-attribute", "name" };
    try t.expectEqual(want.len, got.command.args.len);
    for (want, got.command.args) |w, g| try t.expectEqualStrings(w, g);
    const bare = try engine.translate(a, &.{"targets"});
    try t.expectEqual(@as(usize, 1), bare.command.args.len);
}

test "cquery is the engine's cquery with its arguments exactly as written, even a --json" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try engine.translate(a, &.{ "cquery", "--target-platforms=//:p", "-a=labels", "--json", "//:t" });
    try t.expectEqual(engine.Verb.cquery, got.command.verb);
    const want = [_][]const u8{ "--target-platforms=//:p", "-a=labels", "--json", "//:t" };
    try t.expectEqual(want.len, got.command.args.len);
    for (want, got.command.args) |w, g| try t.expectEqualStrings(w, g);
    const bare = try engine.translate(a, &.{"cquery"});
    try t.expectEqual(@as(usize, 0), bare.command.args.len);
}

test "ctargets is the engine's ctargets with its arguments exactly as written, even a --json" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try engine.translate(a, &.{ "ctargets", "root//:gum", "--json", "--target-platforms=root//:p" });
    try t.expectEqual(engine.Verb.ctargets, got.command.verb);
    const want = [_][]const u8{ "root//:gum", "--json", "--target-platforms=root//:p" };
    try t.expectEqual(want.len, got.command.args.len);
    for (want, got.command.args) |w, g| try t.expectEqualStrings(w, g);
}

test "uquery and Buck2's other name for it, query, are the engine's uquery over the graph in memory, the arguments exactly as written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "uquery", "query" }) |verb| {
        const got = try engine.translate(arena.allocator(), &.{ verb, "--json", "deps(//:t)" });
        try t.expectEqual(engine.Verb.uquery, got.command.verb);
        try t.expectEqual(engine.Over.memory, got.command.over);
        try t.expectEqual(@as(usize, 2), got.command.args.len);
        try t.expectEqualStrings("--json", got.command.args[0]);
        try t.expectEqualStrings("deps(//:t)", got.command.args[1]);
    }
}

test "a verb the engine has no command for over a tree is refused, naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "uqueryx", "build", "audit", "ctargetsx", "cqueryx" }) |verb| {
        const got = try engine.translate(arena.allocator(), &.{ verb, "//:" });
        try t.expectEqualStrings(try std.fmt.allocPrint(arena.allocator(), "the engine has no `{s}` over a tree", .{verb}), got.refused);
    }
}

test "the real engine evaluates the tree's build files, prints the JSON of its targets and what print() prints to stderr; an unknown flag is its exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try kit.memTree(a, &.{
        .{ "RULES.toml", "build_file_name = \"BUCK\"\n\n[cells]\n\"root\" = \".\"\n" },
        .{ "BUCK", "print(\"print me\")\n" },
    });
    const e = engine.real();
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = e.run(t.allocator, m.tree(), .{ .verb = .targets, .args = &.{ "--json", "root//:" } }, &out.writer, &err.writer);
    try t.expectEqualStrings("print me\n", err.written());
    try t.expectEqual(@as(u8, 0), code);
    try t.expectEqualStrings("[\n\n]\n", out.written());
    var out2: std.Io.Writer.Allocating = .init(a);
    var err2: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 2), e.run(t.allocator, m.tree(), .{ .verb = .targets, .args = &.{ "--json", "--nope", "root//:" } }, &out2.writer, &err2.writer));
    try t.expect(std.mem.indexOf(u8, err2.written(), "--nope") != null);
}

test "the real engine's cquery is engine/config's: an unknown flag is its exit 2, and the tree is the one it reads" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try kit.memTree(a, &.{
        .{ "RULES.toml", "build_file_name = \"BUCK\"\n\n[cells]\n\"root\" = \".\"\n" },
        .{ "BUCK", "" },
    });
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = engine.real().run(t.allocator, m.tree(), .{ .verb = .cquery, .args = &.{ "--nope", "root//:" } }, &out.writer, &err.writer);
    try t.expectEqual(@as(u8, 2), code);
    try t.expect(std.mem.indexOf(u8, err.written(), "--nope") != null);
    try t.expectEqualStrings("", out.written());
}

test "the real engine's ctargets is engine/config's: the targets of the tree by name, and --json its exit 2" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try kit.memTree(a, &.{
        .{ "RULES.toml", "build_file_name = \"BUCK\"\nglobals = \"defs.bzl\"\n\n[cells]\n\"root\" = \".\"\n" },
        .{ "defs.bzl", "def _i(ctx):\n    return []\n\ns = rule(impl = _i, attrs = {})\n" },
        .{ "BUCK", "s(name = \"z\")\ns(name = \"a\")\n" },
    });
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 0), engine.real().run(t.allocator, m.tree(), .{ .verb = .ctargets, .args = &.{"root//:"} }, &out.writer, &err.writer));
    try t.expectEqualStrings("root//:a (<unspecified>)\nroot//:z (<unspecified>)\n", out.written());
    try t.expectEqualStrings("", err.written());
    var out2: std.Io.Writer.Allocating = .init(a);
    var err2: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 2), engine.real().run(t.allocator, m.tree(), .{ .verb = .ctargets, .args = &.{ "--json", "root//:" } }, &out2.writer, &err2.writer));
    try t.expect(std.mem.indexOf(u8, err2.written(), "--json") != null);
}

test "the real engine's targets answers exit 1 and says so when the globals cannot be made for want of memory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try kit.memTree(a, &.{
        .{ "RULES.toml", "build_file_name = \"BUCK\"\n\n[cells]\n\"root\" = \".\"\n" },
        .{ "BUCK", "" },
    });
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = engine.real().run(failing.allocator(), m.tree(), .{ .verb = .targets, .args = &.{ "--json", "root//:" } }, &out.writer, &err.writer);
    try t.expectEqual(@as(u8, 1), code);
    try t.expectEqualStrings("out of memory\n", err.written());
}

test "the real engine's targets still answers exit 1 for want of memory when its error stream cannot be written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try kit.memTree(a, &.{
        .{ "RULES.toml", "build_file_name = \"BUCK\"\n\n[cells]\n\"root\" = \".\"\n" },
        .{ "BUCK", "" },
    });
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var out: std.Io.Writer.Allocating = .init(a);
    var err_fails = std.Io.Writer.failing;
    const code = engine.real().run(failing.allocator(), m.tree(), .{ .verb = .targets, .args = &.{ "--json", "root//:" } }, &out.writer, &err_fails);
    try t.expectEqual(@as(u8, 1), code);
    try t.expectEqualStrings("", out.written());
}

test "a translation answers OutOfMemory when an allocation fails" {
    var fa = kit.Failing.init();
    defer fa.deinit();
    while (true) {
        const got = engine.translate(fa.allocator(), &.{ "targets", "--json", "x" }) catch continue;
        try t.expectEqual(@as(usize, 2), got.command.args.len);
        break;
    }
    var fb = kit.Failing.init();
    defer fb.deinit();
    while (true) {
        const got = engine.translate(fb.allocator(), &.{"build"}) catch continue;
        try t.expectEqualStrings("the engine has no `build` over a tree", got.refused);
        break;
    }
}

test "the real engine's cquery sends a query expression and a recursive pattern to engine/cquery and a list of target patterns to engine/config" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try kit.memTree(a, &.{
        .{ "RULES.toml", "build_file_name = \"BUCK\"\nglobals = \"defs.bzl\"\n\n[cells]\n\"root\" = \".\"\n" },
        .{ "defs.bzl", "def _i(ctx):\n    return []\n\ns = rule(impl = _i, attrs = {})\n" },
        .{ "BUCK", "s(name = \"z\")\ns(name = \"a\")\n" },
    });
    const e = engine.real();
    // An expression is engine/cquery's, which refuses a target the package does not have in its own words.
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 1), e.run(t.allocator, m.tree(), .{ .verb = .cquery, .args = &.{"set(root//:nope)"} }, &out.writer, &err.writer));
    try t.expectEqualStrings("Unknown target `nope` from package `root//`.\n", err.written());
    try t.expectEqualStrings("", out.written());
    // A set of the targets that exist prints them, one configured label to a line.
    var out2: std.Io.Writer.Allocating = .init(a);
    var err2: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 0), e.run(t.allocator, m.tree(), .{ .verb = .cquery, .args = &.{"set(root//:a root//:z)"} }, &out2.writer, &err2.writer));
    try t.expectEqualStrings("root//:a (<unspecified>)\nroot//:z (<unspecified>)\n", out2.written());
    try t.expectEqualStrings("", err2.written());
    // A recursive pattern is engine/cquery's too: engine/config's cquery does not take one.
    var out3: std.Io.Writer.Allocating = .init(a);
    var err3: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 0), e.run(t.allocator, m.tree(), .{ .verb = .cquery, .args = &.{"//..."} }, &out3.writer, &err3.writer));
    try t.expectEqualStrings("root//:a (<unspecified>)\nroot//:z (<unspecified>)\n", out3.written());
    // A list of target patterns is engine/config's.
    var out4: std.Io.Writer.Allocating = .init(a);
    var err4: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 1), e.run(t.allocator, m.tree(), .{ .verb = .cquery, .args = &.{ "root//:a", "//..." } }, &out4.writer, &err4.writer));
    try t.expectEqualStrings("", out4.written());
    try t.expectEqualStrings("cquery: the recursive pattern `//...` is not taken: give a target or a package\n", err4.written());
}

test "the real engine's uquery is engine/cquery's, over the graph in memory and over the stored graph alike" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try kit.memTree(a, &.{
        .{ "RULES.toml", "build_file_name = \"BUCK\"\nglobals = \"defs.bzl\"\n\n[cells]\n\"root\" = \".\"\n" },
        .{ "defs.bzl", "def _i(ctx):\n    return []\n\ns = rule(impl = _i, attrs = {\"deps\": attrs.list(attrs.dep(), default = [])})\n" },
        .{ "BUCK", "s(name = \"z\", deps = [\":a\"])\ns(name = \"a\")\n" },
    });
    const e = engine.real();
    for ([_]engine.Over{ .memory, .stored }) |over| {
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        try t.expectEqual(@as(u8, 0), e.run(t.allocator, m.tree(), .{ .verb = .uquery, .args = &.{"deps(root//:z)"}, .over = over }, &out.writer, &err.writer));
        try t.expectEqualStrings("root//:a\nroot//:z\n", out.written());
        try t.expectEqualStrings("", err.written());
    }
}
