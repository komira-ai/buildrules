//! The key of a configured target (gather.zig's `of`) over a repository: what changes it, what does not, what a dependency contributes
//! before and after it has a result, and its two failures.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const labels = @import("labels");
const attrs = @import("attrs");
const key = @import("key.zig");
const kit = @import("kit_test.zig");
const NodeValue = attrs.NodeValue;
const t = std.testing;

/// `defs.bzl`'s rules: `lib` copies its source; `app` copies its source and the first output of each dependency; `group` gives its
/// sources as its outputs and runs no action; `dirs` copies a source directory; `dyn` reads, in a dynamic step, its dependency's first output and an output of its own; `tool` is a
/// toolchain, two of which `with_tool` takes; `kv` holds a sorted dict and a list.
const defs_bzl =
    \\def _lib(ctx):
    \\    return [DefaultInfo(default_outputs = [ctx.actions.copy_file(ctx.label.name + ".o", ctx.attrs.src)])]
    \\lib = rule(impl = _lib, attrs = {"src": attrs.source(), "deps": attrs.list(attrs.dep(), default = [])})
    \\def _app(ctx):
    \\    outs = [ctx.actions.copy_file("main.o", ctx.attrs.src)]
    \\    for i, d in enumerate(ctx.attrs.deps):
    \\        outs.append(ctx.actions.copy_file("dep{}.o".format(i), d[DefaultInfo].default_outputs[0]))
    \\    return [DefaultInfo(default_outputs = outs)]
    \\app = rule(impl = _app, attrs = {"src": attrs.source(), "deps": attrs.list(attrs.dep(), default = [])})
    \\def _group(ctx):
    \\    return [DefaultInfo(default_outputs = ctx.attrs.srcs)]
    \\group = rule(impl = _group, attrs = {"srcs": attrs.list(attrs.source())})
    \\def _dirs(ctx):
    \\    return [DefaultInfo(default_outputs = [ctx.actions.copy_dir("out", ctx.attrs.dir)])]
    \\dirs = rule(impl = _dirs, attrs = {"dir": attrs.source(allow_directory = True)})
    \\def _dyn(ctx):
    \\    src = ctx.attrs.dep[DefaultInfo].default_outputs[0]
    \\    out = ctx.actions.declare_output("out.txt")
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[out].as_output(), artifacts[src].read_string())
    \\    mid = ctx.actions.write("mid.txt", "m")
    \\    ctx.actions.dynamic_output(dynamic = [src, mid], outputs = [out.as_output()], f = f)
    \\    return [DefaultInfo(default_outputs = [out])]
    \\dyn = rule(impl = _dyn, attrs = {"dep": attrs.dep()})
    \\def _tool(ctx):
    \\    return [DefaultInfo()]
    \\tool = rule(impl = _tool, attrs = {}, is_toolchain_rule = True)
    \\def _with_tool(ctx):
    \\    return [DefaultInfo()]
    \\with_tool = rule(impl = _with_tool, attrs = {"tc2": attrs.toolchain_dep(default = "//p:tc2"), "tc": attrs.toolchain_dep(default = "//p:tc")})
    \\def _kv(ctx):
    \\    return [DefaultInfo()]
    \\kv = rule(impl = _kv, attrs = {"env": attrs.dict(attrs.string(), attrs.string(), sorted = True), "args": attrs.list(attrs.string(), default = [])})
    \\
;

/// `other.bzl`'s rules, which only the package `q` loads: `solo` copies its source; `use` copies the outputs of its dependencies.
const other_bzl =
    \\def _solo(ctx):
    \\    return [DefaultInfo(default_outputs = [ctx.actions.copy_file("s.o", ctx.attrs.src)])]
    \\solo = rule(impl = _solo, attrs = {"src": attrs.source()})
    \\def _use(ctx):
    \\    outs = []
    \\    for i, d in enumerate(ctx.attrs.deps):
    \\        for j, o in enumerate(d[DefaultInfo].default_outputs):
    \\            outs.append(ctx.actions.copy_file("u{}_{}".format(i, j), o))
    \\    return [DefaultInfo(default_outputs = outs)]
    \\use = rule(impl = _use, attrs = {"deps": attrs.list(attrs.dep())})
    \\
;

const p_build =
    \\load("//:defs.bzl", "app", "dirs", "dyn", "group", "kv", "lib", "tool", "with_tool")
    \\lib(name = "lib", src = "lib.c")
    \\app(name = "app", src = "main.c", deps = [":lib"])
    \\lib(name = "other", src = "other.c")
    \\group(name = "g", srcs = ["g.txt"], visibility = ["PUBLIC"])
    \\dirs(name = "d", dir = "data")
    \\dyn(name = "dy", dep = ":g")
    \\tool(name = "tc")
    \\tool(name = "tc2")
    \\with_tool(name = "wt")
    \\kv(name = "m", env = {"b": "2", "a": "1"}, args = ["x", "y"])
    \\
;

const q_build =
    \\load("//:other.bzl", "solo", "use")
    \\solo(name = "s", src = "s.c")
    \\use(name = "u", deps = ["//p:g"])
    \\
;

const repo = kit.files(kit.rules_src, &.{
    .{ "defs.bzl", defs_bzl },
    .{ "other.bzl", other_bzl },
    .{ "p/RULES", p_build },
    .{ "p/lib.c", "int lib = 1;\n" },
    .{ "p/main.c", "int main;\n" },
    .{ "p/other.c", "int other;\n" },
    .{ "p/g.txt", "group 1\n" },
    .{ "p/data/x.txt", "x\n" },
    .{ "p/data/sub/y.txt", "y 1\n" },
    .{ "q/RULES", q_build },
    .{ "q/s.c", "int s;\n" },
    .{ "sub/RULES", "load(\":leaf.bzl\", \"leaf\")\nleaf(name = \"t\", src = \"t.c\")\n" },
    .{ "sub/leaf.bzl", "def _leaf(ctx):\n    return [DefaultInfo(default_outputs = [ctx.actions.copy_file(\"t.o\", ctx.attrs.src)])]\nleaf = rule(impl = _leaf, attrs = {\"src\": attrs.source()})\n" },
    .{ "sub/t.c", "int t;\n" },
});

const all = [_][]const u8{ "//p:lib", "//p:app", "//p:other", "//p:g", "//p:d", "//p:dy", "//p:wt", "//p:m", "//q:s", "//q:u" };

/// Which of `targets` have a different key in `x` and `y`, as a text: `//p:lib //p:app`.
fn changed(a: Allocator, targets: []const []const u8, x: []const key.Digest, y: []const key.Digest) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (targets, x, y) |name, p, q| {
        if (std.mem.eql(u8, &p, &q)) continue;
        if (out.items.len != 0) try out.append(a, ' ');
        try out.appendSlice(a, name);
    }
    return out.items;
}

/// The targets of `all` whose keys differ between `repo` keyed with `before` and `fs` keyed with `after`.
fn changedBy(a: Allocator, fs: []const [2][]const u8, before: kit.Options, after: kit.Options) ![]const u8 {
    return changed(a, &all, try kit.digestsIn(a, &repo, &all, before), try kit.digestsIn(a, fs, &all, after));
}

test "key: one repository at two absolute paths of the machine gives each target the same key, as it does in memory (defect: an absolute path in the encoding)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var keys: [3][all.len]key.Gathered = undefined;
    for ([_][]const u8{ "one", "elsewhere/two" }, 0..) |at, i| {
        try tmp.dir.makePath(at);
        var dir = try tmp.dir.openDir(at, .{ .iterate = true });
        defer dir.close();
        try kit.writeFiles(dir, &repo);
        var dt = tree.DirTree.init(dir);
        var f: kit.Fixture = undefined;
        // The project's root each checkout renders an absolute path with is its own directory.
        try f.init(a, dt.tree(), .{ .project_root = try dir.realpathAlloc(a, ".") });
        defer f.deinit();
        for (all, &keys[i]) |x, *k| k.* = try f.keyOf(x);
    }
    const m = try kit.memTree(a, &repo);
    var f: kit.Fixture = undefined;
    try f.init(a, m.tree(), .{});
    defer f.deinit();
    for (all, &keys[2]) |x, *k| k.* = try f.keyOf(x);
    for (keys[0], keys[1], keys[2]) |x, y, z| {
        try t.expect(x.key.final);
        try t.expectEqualSlices(u8, &x.key.digest, &y.key.digest);
        try t.expectEqualSlices(u8, &x.key.digest, &z.key.digest);
        for (x.validity.reads) |r| try t.expect(r.path.len != 0 and r.path[0] != '/');
    }
}

test "key: a source edited (its size kept) changes the predicted key of its target and of each target that depends on it, and no other (defect: a source left out, or every source of the package in each key)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = try kit.edited(a, &repo, "p/lib.c", "int lib = 2;\n");
    try t.expectEqualStrings("//p:lib //p:app", try changedBy(a, fs, .{ .mode = .predicted }, .{ .mode = .predicted }));
    // Every key of the predicted mode is predicted.
    const m = try kit.memTree(a, &repo);
    var f: kit.Fixture = undefined;
    try f.init(a, m.tree(), .{ .mode = .predicted });
    defer f.deinit();
    for (all) |x| try t.expect(!(try f.keyOf(x)).key.final);
}

test "key: a dependency built again to the same result leaves its dependent's final key the same; to another result, it changes it (defect: a dependency's key in place of its result: no early cutoff)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `//p:lib` reads its source: its key changes. Its result (the record of a copy of `lib.c`, which names the file, not its bytes) is
    // the same, so `//p:app`, which reads `//p:lib`'s output and not `lib.c`, keeps its final key.
    const fs = try kit.edited(a, &repo, "p/lib.c", "int lib = 2;\n");
    try t.expectEqualStrings("//p:lib", try changedBy(a, fs, .{}, .{}));
    // Built to another result: `//p:app` changes, and nothing else does.
    const other: kit.Options = .{ .results = &.{.{ .label = "root//p:lib", .digest = @splat(0xee) }} };
    try t.expectEqualStrings("//p:app", try changedBy(a, &repo, .{}, other));
}

test "key: a source another target's action reads through a dependency's providers is in that target's key (defect: only the target's own attributes read)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `//p:g` runs no action and gives `g.txt` as its output; `//q:u` copies it (and `//p:dy`'s dynamic step reads it). `//p:g`'s result names the file, not its bytes, but
    // `//q:u`'s action reads it.
    const fs = try kit.edited(a, &repo, "p/g.txt", "group 2\n");
    try t.expectEqualStrings("//p:g //p:dy //q:u", try changedBy(a, fs, .{}, .{}));
    const m = try kit.memTree(a, &repo);
    var f: kit.Fixture = undefined;
    try f.init(a, m.tree(), .{});
    defer f.deinit();
    const u = try f.keyOf("//q:u");
    try t.expectEqual(@as(usize, 1), u.inputs.sources.len);
    try t.expectEqualStrings("p/g.txt", u.inputs.sources[0].path);
}

test "key: a source directory is read whole: a file below it edited or added changes the key (defect: a directory read by its name alone)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("//p:d", try changedBy(a, try kit.edited(a, &repo, "p/data/sub/y.txt", "y 2\n"), .{}, .{}));
    const more = repo ++ [_][2][]const u8{.{ "p/data/sub/z.txt", "z\n" }};
    try t.expectEqualStrings("//p:d", try changedBy(a, &more, .{}, .{}));
    try t.expectEqualStrings("//p:d", try changedBy(a, &more, .{ .mode = .predicted }, .{ .mode = .predicted }));
    const m = try kit.memTree(a, &repo);
    var f: kit.Fixture = undefined;
    try f.init(a, m.tree(), .{});
    defer f.deinit();
    var paths: std.ArrayList(u8) = .empty;
    for ((try f.keyOf("//p:d")).inputs.sources) |r| try paths.appendSlice(a, try std.fmt.allocPrint(a, "{s}:{s} ", .{ r.path, @tagName(r.seen) }));
    try t.expectEqualStrings("p/data:directory p/data/sub:directory p/data/sub/y.txt:file p/data/x.txt:file ", paths.items);
}

test "key: a source a dynamic step reads is in the key (defect: the pending steps' reads left out)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `//p:dy` has no source of its own and no action that reads one: only its step reads `//p:g`'s `g.txt`.
    try t.expectEqualStrings("//p:g //p:dy //q:u", try changedBy(a, try kit.edited(a, &repo, "p/g.txt", "group 2\n"), .{}, .{}));
    // The step also reads an output of the target's own action: an output is no source.
    const m = try kit.memTree(a, &repo);
    var f: kit.Fixture = undefined;
    try f.init(a, m.tree(), .{});
    defer f.deinit();
    const dy = try f.keyOf("//p:dy");
    try t.expectEqual(@as(usize, 1), dy.inputs.sources.len);
    try t.expectEqualStrings("p/g.txt", dy.inputs.sources[0].path);
}

test "key: a .bzl file edited changes the key of every target of a package that loaded it, and no other's (defect: rule files left out)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `//q:u` depends on `//p:g`, whose result (its providers and actions) is the same: early cutoff keeps `//q:u`'s key.
    try t.expectEqualStrings("//p:lib //p:app //p:other //p:g //p:d //p:dy //p:wt //p:m", try changedBy(a, try kit.edited(a, &repo, "defs.bzl", defs_bzl ++ "# a comment\n"), .{}, .{}));
    try t.expectEqualStrings("//q:s //q:u", try changedBy(a, try kit.edited(a, &repo, "other.bzl", other_bzl ++ "# a comment\n"), .{}, .{}));
}

test "key: the digest of a toolchain's record is in the key of each target that takes it (defect: toolchains left out)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const other: kit.Options = .{ .results = &.{.{ .label = "root//p:tc", .digest = @splat(0xcc) }} };
    try t.expectEqualStrings("//p:wt", try changedBy(a, &repo, .{}, other));
    const m = try kit.memTree(a, &repo);
    var f: kit.Fixture = undefined;
    try f.init(a, m.tree(), other);
    defer f.deinit();
    const wt = try f.keyOf("//p:wt");
    // Both toolchains, by label whatever the order of the rule's attributes: `//p:tc` before `//p:tc2`.
    try t.expectEqual(@as(usize, 2), wt.inputs.toolchains.len);
    try t.expect(std.mem.startsWith(u8, wt.inputs.toolchains[0].label, "root//p:tc ("));
    try t.expect(std.mem.startsWith(u8, wt.inputs.toolchains[1].label, "root//p:tc2 ("));
    try t.expectEqualSlices(u8, &@as(key.Digest, @splat(0xcc)), &wt.inputs.toolchains[0].digest);
    try t.expectEqualStrings("exec", wt.inputs.execution.?.name);
    // Before an analysis there are no toolchains' digests: the toolchain's key stands for it among the dependencies.
    var g: kit.Fixture = undefined;
    try g.init(a, m.tree(), .{ .mode = .predicted });
    defer g.deinit();
    try t.expectEqual(@as(usize, 0), (try g.keyOf("//p:wt")).inputs.toolchains.len);
}

test "key: a config key's default changed in RULES.toml changes every key; its doc does not (defect: the declared config keys left out)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const opt = "mode = { type = \"string\", default = \"opt\", doc = \"mode\" }";
    const dbg = try std.mem.replaceOwned(u8, a, kit.rules_src, opt, "mode = { type = \"string\", default = \"dbg\", doc = \"mode\" }");
    try t.expectEqualStrings("//p:lib //p:app //p:other //p:g //p:d //p:dy //p:wt //p:m //q:s //q:u", try changedBy(a, try kit.edited(a, &repo, "RULES.toml", dbg), .{}, .{}));
    const doc = try std.mem.replaceOwned(u8, a, kit.rules_src, opt, "mode = { type = \"string\", default = \"opt\", doc = \"the mode\" }");
    try t.expectEqualStrings("", try changedBy(a, try kit.edited(a, &repo, "RULES.toml", doc), .{}, .{}));
}

test "key: another version of the engine changes every key (defect: the engine's version left out)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("//p:lib //p:app //p:other //p:g //p:d //p:dy //p:wt //p:m //q:s //q:u", try changedBy(a, &repo, .{}, .{ .engine = "engine 2" }));
}

test "key: the order of a target's arguments in its build file, and of a sorted dict's entries, leave the key the same; a list's order does not (defect: the build file's bytes in the key)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const swap = struct {
        fn f(x: std.mem.Allocator, from: []const u8, to: []const u8) ![]const [2][]const u8 {
            return kit.edited(x, &repo, "p/RULES", try std.mem.replaceOwned(u8, x, p_build, from, to));
        }
    }.f;
    try t.expectEqualStrings("", try changedBy(a, try swap(a, "lib(name = \"lib\", src = \"lib.c\")", "lib(src = \"lib.c\", name = \"lib\")"), .{}, .{}));
    try t.expectEqualStrings("", try changedBy(a, try swap(a, "env = {\"b\": \"2\", \"a\": \"1\"}, args = [\"x\", \"y\"]", "args = [\"x\", \"y\"], env = {\"a\": \"1\", \"b\": \"2\"}"), .{}, .{}));
    try t.expectEqualStrings("//p:m", try changedBy(a, try swap(a, "args = [\"x\", \"y\"]", "args = [\"y\", \"x\"]"), .{}, .{}));
}

/// Whether `e`, from a run of a sweep that refused memory, is the graph's or the analysis's own failure of it, which names it.
fn refusedElsewhere(e: anyerror, refused: bool) bool {
    return refused and (e == error.Refused or e == error.AnalysisFailed);
}

test "key: a dependency with no key fails the key, naming the target and the dependency, at any allocation too (defect: a dependency left out of the key)" {
    const Run = struct {
        fn run(_: void, a: Allocator, refused: bool) !void {
            body(a, refused) catch |e| if (!refusedElsewhere(e, refused)) return e;
        }
        fn body(a: Allocator, refused: bool) !void {
            const m = try kit.memTree(a, &repo);
            var f: kit.Fixture = undefined;
            try f.init(a, m.tree(), .{ .mode = .predicted, .withheld = &.{"root//p:lib"} });
            defer f.deinit();
            if (f.keyOf("//p:app")) |_| return error.TestUnexpectedResult else |e| if (e != error.KeyFailed) return e;
            // Made in every run, so that each run allocates as the first did up to the allocation it refuses.
            const cfg = try f.cfg.text(a);
            const want = try std.fmt.allocPrint(a, "root//p:app ({0s}): the key of its dependency `root//p:lib ({0s})` is missing", .{cfg});
            if (!refused) try t.expectEqualStrings(want, f.key_failure.message);
        }
    };
    try kit.sweepRuns({}, Run.run);
}

test "key: a path of a cell RULES.toml does not declare fails, naming the target and the cell, at any allocation too (defect: a path read below the wrong root)" {
    const Run = struct {
        fn run(_: void, a: Allocator, refused: bool) !void {
            body(a, refused) catch |e| if (!refusedElsewhere(e, refused)) return e;
        }
        fn body(a: Allocator, refused: bool) !void {
            const m = try kit.memTree(a, &repo);
            var f: kit.Fixture = undefined;
            try f.init(a, m.tree(), .{});
            defer f.deinit();
            var failure: key.Failure = .{};
            if (key.gather.projectPath(a, f.resolver, "root//p:t", .{ .cell = "nope", .path = "a.c" }, &failure)) |_| return error.TestUnexpectedResult else |e| if (e != error.KeyFailed) return e;
            const message = failure.message;
            const sub = try key.gather.projectPath(a, f.resolver, "root//p:t", .{ .cell = "sub", .path = "t.c" }, &failure);
            const root = try key.gather.projectPath(a, f.resolver, "root//p:t", .{ .cell = "root", .path = "p/a.c" }, &failure);
            if (refused) return;
            try t.expectEqualStrings("root//p:t: unknown cell name: `nope`. known cell names are `root, sub`", message);
            try t.expectEqualStrings("p/a.c", root);
            try t.expectEqualStrings("sub/t.c", sub);
        }
    };
    try kit.sweepRuns({}, Run.run);
}

test "key: a configuration with no hash is encoded with an empty hash, one with a hash with it (defect: a builtin configuration refused or a hash dropped)" {
    const none = key.gather.configurationOf(.{ .name = "<unbound>" });
    try t.expectEqualStrings("<unbound>", none.name);
    try t.expectEqualStrings("", none.hash);
    const bound = key.gather.configurationOf(.{ .name = "root//cfg:linux", .hash = "0123456789abcdef" });
    try t.expectEqualStrings("0123456789abcdef", bound.hash);
}

test "key: the sources of a value are found at any depth: lists, tuples, dicts, one_of, select, concat, a directory's files and an arg's source macros (defect: a source nested in a value left out)" {
    const src = struct {
        fn f(comptime path: []const u8) attrs.node_value.SourceFile {
            return .{ .package = .{ .cell = "root", .path = "p" }, .path = path };
        }
    }.f;
    const s1 = src("a.c");
    const s2 = src("b.c");
    const s3 = src("c.c");
    const s4 = src("d.c");
    const s5 = src("e.c");
    const s6 = src("f.c");
    const s7 = src("g.c");
    const s8 = src("h.c");
    const dir: attrs.node_value.SourceFile = .{ .package = .{ .cell = "root", .path = "" }, .path = "data", .files = &.{ "data/x", "data/y" } };
    const d5: NodeValue = .{ .source_file = &s5 };
    const o: NodeValue = .{ .source_file = &s4 };
    const sel: attrs.node_value.Select = .{ .branches = &.{.{ .condition = "root//cfg:linux", .value = .{ .source_file = &s3 } }}, .default = &d5 };
    const no_default: attrs.node_value.Select = .{ .branches = &.{.{ .condition = "root//cfg:linux", .value = .{ .int = 1 } }}, .default = null };
    const arg: attrs.macros.Arg = .{ .text = "", .parts = &.{
        .{ .literal = "x " },
        .{ .macro = .{ .what = .{ .source = &s7 } } },
        .{ .macro = .{ .what = .{ .unkeyed = "v" } } },
    } };
    const value: NodeValue = .{ .list = &.{
        .{ .source_file = &s1 },
        .{ .tuple = &.{.{ .string = "s" }} },
        .{ .dict = &.{.{ .key = .{ .source_file = &s8 }, .value = .{ .source_file = &s2 } }} },
        .{ .one_of = .{ .value = &o, .index = 1 } },
        .{ .select = &sel },
        .{ .select = &no_default },
        .{ .concat = &.{.{ .source_file = &s6 }} },
        .{ .source_file = &dir },
        .{ .arg = &arg },
    } };
    // Each allocation refused in turn: OutOfMemory, never fewer sources.
    const Run = struct {
        fn run(v: NodeValue, x: Allocator, refused: bool) !void {
            var out: std.ArrayList(labels.CellPath) = .empty;
            try key.gather.sourcesOf(x, &out, v);
            var text: std.ArrayList(u8) = .empty;
            for (out.items) |cp| try text.appendSlice(x, try std.fmt.allocPrint(x, "{s}//{s} ", .{ cp.cell, cp.path }));
            if (!refused) try t.expectEqualStrings("root//p/a.c root//p/h.c root//p/b.c root//p/d.c root//p/c.c root//p/e.c root//p/f.c root//data/x root//data/y root//p/g.c ", text.items);
        }
    };
    try kit.sweepRuns(value, Run.run);
}

test "key: the key of a target and its validity set: it holds at the tree it was made at, and not once a file it read is edited (defect: a read missing from the validity set)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try kit.memTree(a, &repo);
    var f: kit.Fixture = undefined;
    try f.init(a, m.tree(), .{});
    defer f.deinit();
    const app = try f.keyOf("//p:app");
    try t.expect(try key.validAt(a, app.validity, m.tree()));
    // `//p:app` reads `main.c`, not `lib.c` (whose stat its package made: its size is kept).
    try t.expect(try key.validAt(a, app.validity, (try kit.memTree(a, try kit.edited(a, &repo, "p/lib.c", "int lib = 2;\n"))).tree()));
    try t.expect(!try key.validAt(a, app.validity, (try kit.memTree(a, try kit.edited(a, &repo, "p/main.c", "int mainx;\n"))).tree()));
    try t.expect(!try key.validAt(a, app.validity, (try kit.memTree(a, try kit.edited(a, &repo, "defs.bzl", defs_bzl ++ "#\n"))).tree()));
    // Before an analysis, the validity set is the package's own calls and the key's reads.
    var g: kit.Fixture = undefined;
    try g.init(a, m.tree(), .{ .mode = .predicted });
    defer g.deinit();
    const predicted = try g.keyOf("//p:app");
    try t.expect(try key.validAt(a, predicted.validity, m.tree()));
    try t.expect(predicted.validity.package.len != 0);
    var paths: std.ArrayList(u8) = .empty;
    for (predicted.validity.reads) |r| try paths.appendSlice(a, try std.fmt.allocPrint(a, "{s} ", .{r.path}));
    try t.expectEqualStrings("p/main.c defs.bzl prelude/prelude.bzl ", paths.items);
}

/// The keys of a repository in a directory, made with each allocation of one of two shares refused (`share`, from 1; kit `sweepShare`).
fn sweepDirectory(share: usize) !void {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try kit.writeFiles(tmp.dir, &repo);
    const Run = struct {
        fn run(dir: std.fs.Dir, a: Allocator, refused: bool) !void {
            body(dir, a, refused) catch |e| if (!refusedElsewhere(e, refused)) return e;
        }
        fn body(dir: std.fs.Dir, a: Allocator, refused: bool) !void {
            // A directory of this machine reads a file's bytes, through the allocator, where a tree in memory knows its digest.
            var dt = tree.DirTree.init(dir);
            var f: kit.Fixture = undefined;
            try f.init(a, dt.tree(), .{});
            defer f.deinit();
            for ([_][]const u8{ "//p:app", "//p:d", "//p:dy", "//p:wt", "//q:u", "sub//:t" }) |x| {
                const k = try f.keyOf(x);
                if (!refused) try t.expect(k.key.final);
            }
            var g: kit.Fixture = undefined;
            try g.init(a, dt.tree(), .{ .mode = .predicted });
            defer g.deinit();
            _ = try g.keyOf("//p:app");
            const sub = try g.keyOf("sub//:t");
            var paths: std.ArrayList(u8) = .empty;
            for (sub.validity.reads) |r| try paths.appendSlice(a, try std.fmt.allocPrint(a, "{s} ", .{r.path}));
            if (!refused) try t.expectEqualStrings("sub/t.c prelude/prelude.bzl sub/leaf.bzl ", paths.items);
        }
    };
    try kit.sweepShare(tmp.dir, Run.run, share, 2);
}

test "key: a key is made whole, or fails with OutOfMemory, at any allocation, over a directory and a target of a second cell (allocations 1 of 2) (defect: a part cut short when memory runs out)" {
    try sweepDirectory(1);
}

test "key: a key is made whole, or fails with OutOfMemory, at any allocation, over a directory and a target of a second cell (allocations 2 of 2) (defect: a part cut short when memory runs out)" {
    try sweepDirectory(2);
}
