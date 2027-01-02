//! project.zig over a project in memory: a target analysed after its dependencies for a platform named or given by its label, the paths
//! of its records in each kind of cell, and each refusal; each again with every allocation refused in turn (kit_test.zig's `sweepRuns`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const project = @import("project.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const rules_src =
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\other = "other_dir"
    \\
    \\[external_cells.ext]
    \\git = "https://example.com/ext.git"
    \\commit = "0123456789abcdef0123456789abcdef01234567"
    \\sha256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
    \\[[platform_detectors]]
    \\path = "."
    \\platform = "linux"
    \\
    \\# `root//pkg:rc` reads it: with no Buck2 settings the engine gives this default, as with settings it gives theirs, or the read's.
    \\[config.key]
    \\type = "string"
    \\default = "dflt"
    \\doc = "The text the rule `said` writes."
    \\
;

const prelude_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\constraint_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {})
    \\constraint_value = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_setting": attrs.dep(providers = [ConstraintSettingInfo]),
    \\})
    \\platform = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),
    \\})
    \\
;

/// `files` writes its sources and those its dependencies give, then gives its sources; `failing` fails.
const defs_bzl =
    \\def _files(ctx):
    \\    srcs = list(ctx.attrs.srcs)
    \\    for d in ctx.attrs.deps:
    \\        srcs += d[DefaultInfo].default_outputs
    \\    ctx.actions.write("o.txt", cmd_args(srcs))
    \\    return [DefaultInfo(default_outputs = ctx.attrs.srcs)]
    \\
    \\files = rule(impl = _files, attrs = {
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\})
    \\
    \\def _fail(ctx):
    \\    fail("boom")
    \\
    \\failing = rule(impl = _fail, attrs = {})
    \\
    \\def _gen(ctx):
    \\    o = ctx.actions.declare_output("g.txt")
    \\    ctx.actions.write(o, "g")
    \\    return [DefaultInfo(default_outputs = [o])]
    \\
    \\gen = rule(impl = _gen, attrs = {})
    \\
    \\def _fwd(ctx):
    \\    ctx.actions.write("w.txt", "w")
    \\    return [DefaultInfo(default_outputs = ctx.attrs.dep[DefaultInfo].default_outputs)]
    \\
    \\fwd = rule(impl = _fwd, attrs = {"dep": attrs.dep()})
    \\
    \\def _proj(ctx):
    \\    o = ctx.actions.declare_output("p.txt")
    \\    ctx.actions.write(o, "p")
    \\    return [DefaultInfo(default_outputs = [o.project("x")])]
    \\
    \\proj = rule(impl = _proj, attrs = {})
    \\
    \\def _an(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.write("a.txt", "an", has_content_based_path = False))]
    \\
    \\an = anon_rule(impl = _an, attrs = {}, artifact_promise_mappings = {"out": lambda p: p[DefaultInfo].default_outputs[0]})
    \\
    \\def _uses(ctx):
    \\    x = ctx.actions.anon_target(an, {})
    \\    ctx.actions.write("u.txt", ctx.actions.assert_short_path(x.artifact("out"), short_path = "a.txt"))
    \\    return [DefaultInfo()]
    \\
    \\uses = rule(impl = _uses, attrs = {})
    \\
    \\def _two(ctx):
    \\    x = ctx.actions.declare_output("x.txt")
    \\    y = ctx.actions.declare_output("y.txt")
    \\    ctx.actions.run(cmd_args("make", x.as_output(), y.as_output()), category = "two")
    \\    return [DefaultInfo(default_outputs = [x], other_outputs = [y])]
    \\
    \\two = rule(impl = _two, attrs = {})
    \\
    \\def _d(ctx, artifacts, outputs):
    \\    ctx.actions.write(list(outputs.values())[0], "d")
    \\
    \\def _reads(ctx):
    \\    o = ctx.actions.declare_output("r.txt")
    \\    d = ctx.actions.declare_output("d.txt")
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [d.as_output()], f = _d)
    \\    hidden = ctx.attrs.dep[DefaultInfo].default_outputs + ctx.attrs.dep[DefaultInfo].other_outputs + ctx.attrs.srcs + [d, ctx.actions.anon_target(an, {}).artifact("out")]
    \\    ctx.actions.run(cmd_args("tool", o.as_output(), hidden = hidden), category = "reads")
    \\    return [DefaultInfo(default_outputs = [o])]
    \\
    \\reads = rule(impl = _reads, attrs = {"dep": attrs.dep(), "srcs": attrs.list(attrs.source(), default = [])})
    \\
    \\def _said(ctx):
    \\    ctx.actions.write("s.txt", ctx.attrs.text)
    \\    return [DefaultInfo()]
    \\
    \\said = rule(impl = _said, attrs = {"text": attrs.string()})
    \\
;

const repository = [_][2][]const u8{
    .{ "prelude/prelude.bzl", prelude_bzl },
    .{ "defs.bzl", defs_bzl },
    .{ "cfg/RULES", "constraint_setting(name = \"os\")\nconstraint_value(name = \"linux_os\", constraint_setting = \":os\")\nconstraint_value(name = \"exec_os\", constraint_setting = \":os\")\nplatform(name = \"linux\", constraint_values = [\":linux_os\"])\nplatform(name = \"exec\", constraint_values = [\":exec_os\"])\n" },
    .{ "pkg/RULES", "load(\"//:defs.bzl\", \"failing\", \"files\", \"fwd\", \"gen\", \"proj\", \"reads\", \"said\", \"two\", \"uses\")\ntwo(name = \"tw\")\nreads(name = \"rd\", dep = \":tw\", srcs = [\"a.txt\"])\nsaid(name = \"rc\", text = read_config(\"sec\", \"key\", \"dflt\"))\ngen(name = \"g\")\nfwd(name = \"fw\", dep = \":g\")\nproj(name = \"pj\")\nfiles(name = \"t\", srcs = [\"a.txt\"], deps = [\"ext//:x\", \"other//:y\"])\nfiles(name = \"u\", deps = [\"ext//:x\"])\nfailing(name = \"f\")\nfiles(name = \"c\", target_compatible_with = [\"//cfg:exec_os\"])\nfiles(name = \"v\", deps = [\":g\"])\nuses(name = \"an\")\n" },
    .{ "pkg/a.txt", "a" },
    .{ "other_dir/RULES", "load(\"@root//:defs.bzl\", \"files\")\nfiles(name = \"y\", srcs = [\"c.txt\"], visibility = [\"PUBLIC\"])\n" },
    .{ "other_dir/c.txt", "c" },
    .{ "broken/RULES", "files(\n" },
};

/// The external cell `ext`, mounted as it is (no pin is checked).
const ext_files = [_][2][]const u8{
    .{ "RULES", "load(\"@root//:defs.bzl\", \"files\")\nfiles(name = \"x\", srcs = [\"e.txt\"], visibility = [\"PUBLIC\"])\n" },
    .{ "e.txt", "e" },
};

/// The project, made in `a`, its sessions from `a` too.
fn open(a: Allocator, p: *project.Project) !void {
    return openWith(a, p, null);
}

/// `open`, with `read_config` answering `config` (null: RULES.toml's `[config]`).
fn openWith(a: Allocator, p: *project.Project, config: ?[]const rule.buck2_config.Setting) !void {
    var refusal: rules_toml.Refusal = .{};
    const rules = try a.create(rules_toml.Rules);
    rules.* = try rules_toml.load(a, "RULES.toml", rules_src, &refusal);
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = try labels.Resolver.init(a, rules, &lf);
    const repo = try a.create(tree.MemTree);
    repo.* = try tree.MemTree.init(a);
    try repo.addFile("RULES.toml", rules_src);
    for (repository) |f| try repo.addFile(f[0], f[1]);
    const ext = try a.create(tree.MemTree);
    ext.* = try tree.MemTree.init(a);
    for (ext_files) |f| try ext.addFile(f[0], f[1]);
    const mounts = try a.alloc(tree.loader.Mount, 1);
    mounts[0] = .{ .cell = "ext", .tree = ext.tree() };
    p.init(a, .{ .gpa = a, .rules = rules, .resolver = resolver, .repository = repo.tree(), .external = mounts, .natives = try project.natives(a), .buck2_config = config });
}

/// What `target` for `platform` gives: `label`, a line, then the contents of each write, a line each; or `failed: ` and the message.
fn analysed(a: Allocator, target: []const u8, platform: []const u8) ![]const u8 {
    var p: project.Project = undefined;
    try open(a, &p);
    defer p.deinit();
    return show(a, &p, target, platform);
}

fn show(a: Allocator, p: *project.Project, target: []const u8, platform: []const u8) ![]const u8 {
    var failure: project.Failure = .{};
    const r = p.analyse(target, platform, &failure) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Failed => return std.mem.concat(a, u8, &.{ "failed: ", failure.message }),
    };
    var out: std.Io.Writer.Allocating = .init(a);
    try out.writer.print("{s}\n", .{r.label});
    for (r.actions) |x| try out.writer.print("{s} {s}: {s}\n", .{ x.category, x.outputs[0].path, x.payload.write.content });
    return out.written();
}

/// Expects `analysed(target, platform)` to hold each of `parts`, in order; with allocations refused, to fail with `error.OutOfMemory`, to
/// fail with a message (an allocation the interpreter or the graph turned into a refusal), or to hold them.
fn expect(target: []const u8, platform: []const u8, parts: []const []const u8) !void {
    const Run = struct {
        target: []const u8,
        platform: []const u8,
        parts: []const []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = try analysed(a, r.target, r.platform);
            if (holds(got, r.parts)) return;
            if (refused and std.mem.startsWith(u8, got, "failed: ")) return;
            std.debug.print("got:\n{s}\n", .{got});
            return error.TestUnexpectedResult;
        }
    };
    try kit.sweepRuns(Run{ .target = target, .platform = platform, .parts = parts }, Run.run);
}

fn holds(got: []const u8, parts: []const []const u8) bool {
    var at: usize = 0;
    for (parts) |p| at = (std.mem.indexOfPos(u8, got, at, p) orelse return false) + p.len;
    return true;
}

test "project: a target is analysed after its dependencies; a source is below its cell's directory, an external cell's below its name" {
    try expect("root//pkg:t", "linux", &.{ "root//pkg:t (root//cfg:linux#", ")\nwrite out/root/pkg/t__", "/o.txt: pkg/a.txt\next/e.txt\nother_dir/c.txt\n" });
}

test "project: a target whose default output a dependency's action produced lists that action before its own" {
    try expect("root//pkg:fw", "linux", &.{ "root//pkg:fw (root//cfg:linux#", ")\nwrite out/root/pkg/g__", "/g.txt: g\nwrite out/root/pkg/fw__", "/w.txt: w\n" });
}

test "project: an action that produced a default output of its own target is listed once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try analysed(a, "root//pkg:g", "linux");
    try t.expect(holds(got, &.{ ")\nwrite out/root/pkg/g__", "/g.txt: g\n" }));
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, got, "write out/"));
}

test "project: a default output that is a projection of an output lists no action for it, only the target's own" {
    try expect("root//pkg:pj", "linux", &.{ "root//pkg:pj (root//cfg:linux#", ")\nwrite out/root/pkg/pj__", "/p.txt: p\n" });
}

test "project: an anon target the target asks for is analysed; its action is not listed, only the target's own, which names its output" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try analysed(a, "root//pkg:an", "linux");
    try t.expect(holds(got, &.{ "root//pkg:an (root//cfg:linux#", ")\nwrite out/root/pkg/an__", "/u.txt: out/anon/an__", "/a.txt\n" }));
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, got, "write out/"));
    try expect("root//pkg:an", "linux", &.{ "/u.txt: out/anon/an__", "/a.txt\n" });
}

test "project: a command line that names an output of a dependency gives its path below the project's root" {
    try expect("root//pkg:v", "linux", &.{ "root//pkg:v (root//cfg:linux#", ")\nwrite out/root/pkg/v__", "/o.txt: out/root/pkg/g__", "/g.txt\n" });
}

test "project: a platform is a name of RULES.toml's [platforms] or a label, and a target is given as `root//` or `//`" {
    try expect("//pkg:u", "root//cfg:linux", &.{ "root//pkg:u (root//cfg:linux#", ")\nwrite out/root/pkg/u__", "/o.txt: ext/e.txt\n" });
}

test "project: two targets of one project share a dependency, analysed once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p: project.Project = undefined;
    try open(a, &p);
    defer p.deinit();
    try t.expect(holds(try show(a, &p, "root//pkg:t", "linux"), &.{"pkg/a.txt\next/e.txt\nother_dir/c.txt"}));
    const before = p.done.count();
    try t.expect(holds(try show(a, &p, "root//pkg:u", "linux"), &.{"/o.txt: ext/e.txt\n"}));
    // Only `u` itself is new: `ext//:x` was analysed for `t`.
    try t.expectEqual(before + 1, p.done.count());
}

test "project: a target, a platform or a package it cannot read, a failing analysis and an incompatible target are refused with their message" {
    try expect("nocell//pkg:t", "linux", &.{"failed: `nocell//pkg:t`: "});
    try expect("root//pkg:t", "nocell//cfg:linux", &.{"failed: the platform `nocell//cfg:linux`: "});
    try expect("root//pkg:nope", "linux", &.{"failed: Unknown target `nope` from package `root//pkg`."});
    try expect("root//pkg:f", "linux", &.{ "failed: root//pkg:f (root//cfg:linux#", "fail: boom\n" });
    try expect("root//pkg:c", "linux", &.{ "failed: root//pkg:c\n    is incompatible with root//cfg:linux#", " (root//cfg:exec_os unsatisfied)" });
}

fn packageFailures(a: Allocator) !void {
    var p: project.Project = undefined;
    try open(a, &p);
    defer p.deinit();
    try t.expectEqual(@as(?[]const u8, null), try p.packageFailure("pkg"));
    const message = (try p.packageFailure("broken")) orelse return error.TestUnexpectedResult;
    try t.expect(std.mem.startsWith(u8, message, "Error evaluating build file: `root//broken/RULES`"));
}

test "project: a package that loads has no failure; one that does not gives its message" {
    const Run = struct {
        fn run(_: void, a: Allocator, refused: bool) !void {
            // A refused allocation the interpreter turned into a failure of the package changes what it gives.
            packageFailures(a) catch |e| {
                if (refused) return;
                return e;
            };
        }
    };
    try kit.sweepRuns({}, Run.run);
}

/// The outputs each record of `target` (configured for `platform`, null for the one its detector gives) reads from, a line per record: its
/// category, then each path, a space before each.
fn readsOf(a: Allocator, target: []const u8, platform: ?[]const u8, config: ?[]const rule.buck2_config.Setting) ![]const u8 {
    var p: project.Project = undefined;
    try openWith(a, &p, config);
    defer p.deinit();
    var failure: project.Failure = .{};
    const r = p.analyseFor(target, platform, &failure) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Failed => return std.mem.concat(a, u8, &.{ "failed: ", failure.message }),
    };
    var out: std.Io.Writer.Allocating = .init(a);
    try out.writer.print("{s}\n", .{r.label});
    for (r.actions) |x| {
        try out.writer.print("{s}", .{x.category});
        for (try p.inputOutputs(x)) |path| try out.writer.print(" {s}", .{path});
        if (x.payload == .write) try out.writer.print(" = {s}", .{x.payload.write.content});
        try out.writer.print("\n", .{});
    }
    return out.written();
}

/// Expects `readsOf(target, platform, config)` to hold each of `parts`, in order, as `expect` does.
fn expectReads(target: []const u8, platform: ?[]const u8, config: ?[]const rule.buck2_config.Setting, parts: []const []const u8) !void {
    const Run = struct {
        target: []const u8,
        platform: ?[]const u8,
        config: ?[]const rule.buck2_config.Setting,
        parts: []const []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = try readsOf(a, r.target, r.platform, r.config);
            if (holds(got, r.parts)) return;
            if (refused and std.mem.startsWith(u8, got, "failed: ")) return;
            std.debug.print("got:\n{s}\n", .{got});
            return error.TestUnexpectedResult;
        }
    };
    try kit.sweepRuns(Run{ .target = target, .platform = platform, .config = config, .parts = parts }, Run.run);
}

test "project: an action reads every output of each action whose output it reads, hidden ones too; a dynamic step's and an anon target's output by its own path; no source" {
    // `rd` reads `x.txt` of `tw`, whose one action also writes `y.txt`, and `y.txt` itself (`tw` hands it on too); `a.txt` is a source;
    // `d.txt` a dynamic step's; the anon target's `a.txt`.
    try expectReads("root//pkg:rd", "linux", null, &.{
        // In the order of the run action's inputs, which are sorted by path.
        "root//pkg:rd (root//cfg:linux#",
        ")\nreads out/anon/an__",
        "/a.txt out/root/pkg/rd__",
        "/d.txt out/root/pkg/tw__",
        "/x.txt out/root/pkg/tw__",
        "/y.txt\n",
    });
    // `tw`'s one action is met through both of its outputs, and its outputs are listed once.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, try readsOf(arena.allocator(), "root//pkg:rd", "linux", null), "/y.txt"));
}

test "project: with no platform named, a target is configured for the platform of RULES.toml's detector of its package" {
    try expectReads("root//pkg:tw", null, null, &.{ "root//pkg:tw (root//cfg:linux#", ")\ntwo\n" });
}

test "project: read_config answers the Buck2 settings the project is given, else the default" {
    const given = [_]rule.buck2_config.Setting{.{ .section = "sec", .key = "key", .value = "given" }};
    try expectReads("root//pkg:rc", "linux", &given, &.{"write = given\n"});
    try expectReads("root//pkg:rc", "linux", &.{}, &.{"write = dflt\n"});
}
