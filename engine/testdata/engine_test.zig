//! Buck2's command as the engine's: `targets` with `--json` once (`--json-lines` dropped), `cquery`, `ctargets` and `uquery` (`query` too)
//! as written, `build` as the engine's `build` (`analyze --build`) and `audit providers` as `analyze`, every other argument as written, every other verb
//! refused; and the real engine run over a tree.

const std = @import("std");
const t = std.testing;
const runner = @import("runner.zig");
const harness_build = @import("build.zig");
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

test "a verb the engine has no command for over a tree is refused, naming it; so is an audit but `audit providers`, and the engine's own `analyze`" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "uqueryx", "run", "ctargetsx", "cqueryx", "buildx" }) |verb| {
        const got = try engine.translate(a, &.{ verb, "//:" });
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "the engine has no `{s}` over a tree", .{verb}), got.refused);
    }
    try t.expectEqualStrings("the engine has no `audit visibility` over a tree", (try engine.translate(a, &.{ "audit", "visibility", "//:" })).refused);
    try t.expectEqualStrings("the engine has no `audit` over a tree", (try engine.translate(a, &.{"audit"})).refused);
    try t.expectEqualStrings("the engine has no `analyze` over a tree: Buck2 has no such command", (try engine.translate(a, &.{ "analyze", "//:" })).refused);
}

test "build is the engine's build (analyze --build), and audit providers its analyze, each other argument as written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const build = try engine.translate(a, &.{ "build", "//:t", "--target-platforms", "//:p" });
    try t.expectEqual(engine.Verb.build, build.command.verb);
    const want = [_][]const u8{ "//:t", "--target-platforms", "//:p" };
    try t.expectEqual(want.len, build.command.args.len);
    for (want, build.command.args) |w, g| try t.expectEqualStrings(w, g);
    const audit = try engine.translate(a, &.{ "audit", "providers", "//:t" });
    try t.expectEqual(engine.Verb.analyze, audit.command.verb);
    try t.expectEqual(@as(usize, 1), audit.command.args.len);
    try t.expectEqualStrings("//:t", audit.command.args[0]);
}

test "the real engine's analyze is engine/analyze's: providers printed, a failing rule its exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try kit.memTree(a, &.{
        .{ "RULES.toml", "build_file_name = \"BUCK\"\nglobals = \"defs.bzl\"\n\n[cells]\n\"root\" = \".\"\n" },
        .{ "defs.bzl", "def _i(ctx):\n    return [DefaultInfo()]\n\ns = rule(impl = _i, attrs = {})\n\ndef _f(ctx):\n    fail(\"no\")\n\nf = rule(impl = _f, attrs = {})\n" },
        .{ "BUCK", "s(name = \"s\")\nf(name = \"f\")\n" },
    });
    const e = engine.real();
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 0), e.run(t.allocator, m.tree(), .{ .verb = .analyze, .args = &.{"root//:s"} }, &out.writer, &err.writer));
    try t.expectStringStartsWith(out.written(), "root//:s (<unspecified>): ");
    try t.expectEqualStrings("", err.written());
    var out3: std.Io.Writer.Allocating = .init(a);
    var err3: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 1), e.run(t.allocator, m.tree(), .{ .verb = .analyze, .args = &.{"root//:f"} }, &out3.writer, &err3.writer));
    try t.expect(std.mem.indexOf(u8, err3.written(), "error: fail: no") != null);
}

test "the real engine's build runs its actions in the fake sandbox and keeps the outputs; in the Linux one with no opener it cannot run, exit 4" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try kit.memTree(a, &.{
        .{ "RULES.toml", "build_file_name = \"BUCK\"\nglobals = \"defs.bzl\"\n\n[cells]\n\"root\" = \".\"\n" },
        .{ "defs.bzl", "def _o(ctx):\n    return [DefaultInfo(default_output = ctx.actions.write(\"o\", \"made\"))]\n\no = rule(impl = _o, attrs = {})\n" },
        .{ "BUCK", "o(name = \"o\")\n" },
    });
    const e = engine.real();
    var built: harness_build.Built = .{ .a = a };
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 0), e.run(t.allocator, m.tree(), .{ .verb = .build, .args = &.{"root//:o"}, .built = &built }, &out.writer, &err.writer));
    try t.expectEqualStrings("", err.written());
    try t.expectEqualStrings("made", (try built.find(a, "//:o")).?.outputs[0].what.file.bytes);
    var err2: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(engine.exit_error, e.run(t.allocator, m.tree(), .{ .verb = .build, .args = &.{"root//:o"}, .sandbox = .linux }, &out.writer, &err2.writer));
    try t.expectEqualStrings("cannot open the sandbox: NoLinuxSandbox\n", err2.written());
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
        const got = engine.translate(fb.allocator(), &.{"run"}) catch continue;
        try t.expectEqualStrings("the engine has no `run` over a tree", got.refused);
        break;
    }
    var fd = kit.Failing.init();
    defer fd.deinit();
    while (true) {
        const got = engine.translate(fd.allocator(), &.{ "audit", "cells" }) catch continue;
        try t.expectEqualStrings("the engine has no `audit cells` over a tree", got.refused);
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

test "the real engine's build in the Linux sandbox runs its actions in the sandbox the program gives; the fake sandbox's opener out of memory is the build's error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try kit.memTree(a, &.{
        .{ "RULES.toml", "build_file_name = \"BUCK\"\nglobals = \"defs.bzl\"\n\n[cells]\n\"root\" = \".\"\n" },
        .{ "defs.bzl", "def _o(ctx):\n    return [DefaultInfo(default_output = ctx.actions.write(\"o\", \"made\"))]\n\no = rule(impl = _o, attrs = {})\n" },
        .{ "BUCK", "o(name = \"o\")\n" },
    });
    var built: harness_build.Built = .{ .a = a };
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 0), engine.real().run(t.allocator, m.tree(), .{ .verb = .build, .args = &.{"root//:o"}, .sandbox = .linux, .linux = engine.fake_opener, .built = &built }, &out.writer, &err.writer));
    try t.expectEqualStrings("made", (try built.find(a, "//:o")).?.outputs[0].what.file.bytes);
    var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = 0 });
    var ms: runner.MemoryStore = .{ .a = a };
    try t.expectError(error.OutOfMemory, engine.fake_opener.open(engine.fake_opener.ctx, failing.allocator(), ms.store()));
}
