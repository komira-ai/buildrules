//! What `finalKey` says a target's job reads (target_job.zig, `Reads`): a tree of those files alone, with the outputs of the dependencies,
//! gives the job the same key and it builds, though the build files it evaluates name sources of other targets; and a source of the
//! target itself that such a tree lacks refuses the job.
const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const target_job = @import("target_job.zig");
const input_paths = @import("input_paths.zig");
const rk = @import("repo_kit_test.zig");
const t = std.testing;

/// `a` and `b` read a source each; `app` depends on both; `picked` reads the branch of a select() its platform chooses; `headers` reads the
/// sources of a glob, which does not reach into the package `p/lib` below it, whose defs2.bzl the build file loads; `either` names a
/// string that is no file.
const files = [_][2][]const u8{
    .{ "RULES.toml", rk.rules_src },
    .{ "prelude/prelude.bzl", rk.prelude_bzl },
    .{ "cfg/RULES", rk.cfg_build },
    .{ "p/defs.bzl", rk.defs_bzl },
    .{ "p/lib/RULES", "" },
    .{ "p/lib/defs2.bzl",
    \\def _many(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.write("names.txt", str(len(ctx.attrs.srcs)) + ctx.attrs.either))]
    \\many = rule(impl = _many, attrs = {
    \\    "either": attrs.one_of(attrs.source(), attrs.string(), default = "none"),
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\})
    \\
    },
    .{ "p/RULES",
    \\load("//p:defs.bzl", "lib", "app")
    \\load("//p/lib:defs2.bzl", "many")
    \\lib(name = "a", src = "a.c")
    \\lib(name = "b", src = "b.c")
    \\app(name = "app", deps = [":a", ":b"])
    \\lib(name = "picked", src = select({"//cfg:linux_os": "a.c", "DEFAULT": "b.c"}))
    \\many(name = "headers", srcs = glob(["**/*.bzl"]))
    \\many(name = "either", either = "a word")
    \\
    },
    .{ "p/a.c", "int a;\n" },
    .{ "p/b.c", "int b;\n" },
};

fn finalKey(r: *rk.Repo, target: []const u8) !@FieldType(target_job.Keyed, "key") {
    var failure: target_job.Failure = .{};
    const k = try target_job.finalKey(r.a, r.inputs(target, rk.trusted, undefined), &failure);
    if (k == .refused) std.debug.print("refused: {s}\n", .{k.refused.message});
    try t.expect(k == .key);
    return k.key;
}

/// The files the job of `target` reads, by the paths its input tree has.
fn pathsOf(r: *rk.Repo, reads: target_job.Reads) !input_paths.Paths {
    var refusal: input_paths.Refusal = .{};
    return input_paths.of(r.a, r.m.store(), reads.validity, reads.outputs, &refusal);
}

fn has(paths: []const []const u8, path: []const u8) bool {
    for (paths) |p| if (std.mem.eql(u8, p, path)) return true;
    return false;
}

/// The job of `target`, with the key the whole repository `repo` gives it, over a tree of `paths` alone.
fn runOver(r: *rk.Repo, repo: []const [2][]const u8, target: []const u8, digest: target_job.Digest, paths: []const []const u8) !target_job.Outcome {
    var mem = try tree.MemTree.init(r.a);
    for (repo) |f| if (has(paths, f[0])) try mem.addFile(f[0], f[1]);
    var in = r.inputs(target, rk.trusted, digest);
    in.tree = mem.tree();
    var failure: target_job.Failure = .{};
    return target_job.run(r.a, in, &failure);
}

test "target job reads: over the files its key read alone, the job of each target makes the same key and builds" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var r: rk.Repo = undefined;
    try r.init(ar.allocator(), &files);
    const cases = [_]struct { target: []const u8, with: []const []const u8, without: []const []const u8, extras: usize }{
        .{ .target = "//p:a", .with = &.{"p/a.c"}, .without = &.{"p/b.c"}, .extras = 0 },
        .{ .target = "//p:b", .with = &.{"p/b.c"}, .without = &.{"p/a.c"}, .extras = 0 },
        .{ .target = "//p:app", .with = &.{}, .without = &.{ "p/a.c", "p/b.c" }, .extras = 2 },
        .{ .target = "//p:picked", .with = &.{"p/a.c"}, .without = &.{"p/b.c"}, .extras = 0 },
        .{ .target = "//p:headers", .with = &.{ "p/lib/RULES", "p/lib/defs2.bzl" }, .without = &.{ "p/a.c", "p/b.c" }, .extras = 0 },
        .{ .target = "//p:either", .with = &.{}, .without = &.{ "p/a.c", "p/b.c" }, .extras = 0 },
    };
    for (cases) |c| {
        const k = try finalKey(&r, c.target);
        const inputs = try pathsOf(&r, k.reads);
        for ([_][]const u8{ "RULES.toml", "cfg/RULES", "p/RULES", "p/defs.bzl", "prelude/prelude.bzl" }) |x| try t.expect(has(inputs.paths, x));
        for (c.with) |x| try t.expect(has(inputs.paths, x));
        for (c.without) |x| try t.expect(!has(inputs.paths, x));
        try t.expectEqual(c.extras, inputs.extras.len);
        const o = try runOver(&r, &files, c.target, k.digest, inputs.paths);
        if (o == .refused) std.debug.print("refused: {s}\n", .{o.refused.message});
        try t.expect(o == .built);
        try t.expectEqualSlices(u8, &k.digest, &o.built.record.key);
        try r.keep(o.built);
    }
}

/// `//m:a` runs the tool `//m:tool`, whose configuration the constructor of the root package file gives: its execution platform's.
pub const tool_files = [_][2][]const u8{
    .{ "RULES.defaults", "load(\"//ctor:ctor.bzl\", \"s0\", \"s1\")\nset_cfg_constructor(stage0 = s0, stage1 = s1, key = \"buck.cfg_modifiers\")\n" },
    .{ "ctor/ctor.bzl",
    \\def s0(legacy_platform, package_modifiers, target_modifiers, cli_modifiers, rule_name, aliases, extra_data, configuring_exec_dep):
    \\    return ([], struct(platform = legacy_platform))
    \\
    \\def s1(refs, params):
    \\    return params.platform
    \\
    },
    .{ "m/defs.bzl",
    \\def _uses(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.write("o.txt", ctx.attrs.tool.label.name))]
    \\uses = rule(impl = _uses, attrs = {"tool": attrs.exec_dep()})
    \\
    },
    .{ "m/RULES",
    \\load("//m:defs.bzl", "uses")
    \\load("//p:defs.bzl", "lib")
    \\lib(name = "tool", src = "tool.c")
    \\uses(name = "a", tool = ":tool")
    \\
    },
    .{ "m/tool.c", "int tool;\n" },
};

/// Builds `//m:tool` and keeps its key as that of the exec dep of `//m:a`, whose configured label the refusal without a key names.
pub fn keepTool(r: *rk.Repo) anyerror!void {
    var failure: target_job.Failure = .{};
    const k = try target_job.finalKey(r.a, r.inputs("//m:a", rk.trusted, undefined), &failure);
    try t.expect(k == .refused);
    const before = "no key was given for its dependency `";
    try rk.expectContains(k.refused.message, before);
    const at = (std.mem.indexOf(u8, k.refused.message, before) orelse return error.TestUnexpectedResult) + before.len;
    _ = try r.build("//m:tool", rk.trusted);
    r.keys.items[r.keys.items.len - 1].label = std.mem.sliceTo(k.refused.message[at..], '`');
}

test "target job reads: a target with a tool reads the root package file, which configures the tool, and what that file loads" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const repo = files ++ tool_files;
    var r: rk.Repo = undefined;
    try r.init(ar.allocator(), &repo);
    try keepTool(&r);
    try rk.expectContains(r.keys.items[0].label, "root//m:tool (root//cfg:exec#");
    const k = try finalKey(&r, "//m:a");
    const inputs = try pathsOf(&r, k.reads);
    for ([_][]const u8{ "RULES.defaults", "ctor/ctor.bzl", "m/RULES", "m/defs.bzl" }) |x| try t.expect(has(inputs.paths, x));
    for ([_][]const u8{ "p/a.c", "p/b.c", "m/tool.c" }) |x| try t.expect(!has(inputs.paths, x));
    try t.expectEqual(@as(usize, 1), inputs.extras.len);
    const o = try runOver(&r, &repo, "//m:a", k.digest, inputs.paths);
    if (o == .refused) std.debug.print("refused: {s}\n", .{o.refused.message});
    try t.expect(o == .built);
    try t.expectEqualSlices(u8, &k.digest, &o.built.record.key);
}

test "target job reads: a source of the target that the tree lacks refuses the job, naming it, and nothing runs" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var r: rk.Repo = undefined;
    try r.init(ar.allocator(), &files);
    const k = try finalKey(&r, "//p:a");
    const inputs = try pathsOf(&r, k.reads);
    var fewer: std.ArrayList([]const u8) = .empty;
    for (inputs.paths) |p| if (!std.mem.eql(u8, p, "p/a.c")) try fewer.append(r.a, p);
    const o = try runOver(&r, &files, "//p:a", k.digest, fewer.items);
    try t.expect(o == .refused);
    try t.expectEqual(target_job.Refusal.graph, o.refused.kind);
    try rk.expectContains(o.refused.message, ": its source file `root//p/a.c` cannot be read: ");
    try t.expectEqual(@as(usize, 0), r.fake.runs);
}

test "target job reads: a key asked at a tree that lacks a source of another target is refused, for a caller's tree is the whole repository" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var r: rk.Repo = undefined;
    try r.init(ar.allocator(), files[0 .. files.len - 1]);
    var failure: target_job.Failure = .{};
    const k = try target_job.finalKey(r.a, r.inputs("//p:a", rk.trusted, undefined), &failure);
    try t.expect(k == .refused);
    try rk.expectContains(k.refused.message, "Source file `b.c` does not exist as a member of package `root//p`.");
}
