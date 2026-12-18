//! The action key of one action analysed in two checkouts of one repository, at two different directories: the analysis reads each
//! checkout through a `DirTree`, with the checkout's own directory as the project's root, and the job lays the run's inputs out by
//! their paths below the checkout, each with the digest and the mode of its file there.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const analysis = @import("analysis");
const actions = @import("actions");
const action_key = @import("action_key.zig");
const record = actions.record;
const t = std.testing;

const rules_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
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
    \\    "deps": attrs.list(attrs.dep(providers = [PlatformInfo]), default = []),
    \\})
    \\
;

const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

/// A rule that compiles `src` with the tool `tool`, its environment given in no order.
const defs_bzl =
    \\def _impl(ctx):
    \\    out = ctx.actions.declare_output("a.o")
    \\    ctx.actions.run(
    \\        cmd_args(ctx.attrs.tool, "-c", ctx.attrs.src, "-o", out.as_output()),
    \\        category = "cc",
    \\        identifier = "a.c",
    \\        env = {"PATH": "/usr/bin", "LANG": "C"},
    \\    )
    \\    return [DefaultInfo(default_output = out)]
    \\
    \\r = rule(impl = _impl, attrs = {"src": attrs.source(), "tool": attrs.source()})
    \\
;

const files = [_][2][]const u8{
    .{ "RULES.toml", rules_src },
    .{ "prelude/prelude.bzl", prelude_bzl },
    .{ "cfg/RULES", cfg_build },
    .{ "pkg/defs.bzl", defs_bzl },
    .{ "pkg/RULES", "load(\":defs.bzl\", \"r\")\nr(name = \"t\", src = \"a.c\", tool = \"cc.sh\")\n" },
    .{ "pkg/a.c", "int main(void) { return 0; }\n" },
    .{ "pkg/cc.sh", "#!/bin/sh\nexec cc \"$@\"\n" },
};

var no_ctx: u8 = 0;

/// A source below its cell's directory (the one cell, `root`, at the project's root), an output at its path below the project's
/// root. Nothing names the checkout's directory.
const resolver: analysis.Resolver = .{ .ctx = &no_ctx, .artifact = artifactPath, .cell = cellPath };

fn cellPath(_: *anyopaque, _: []const u8) []const u8 {
    return "";
}

fn artifactPath(_: *anyopaque, a: Allocator, x: *const analysis.Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| s.path,
        .output => |p| p,
    };
}

/// The record of the one action of `//pkg:t`, analysed from the checkout `dir`, the directory `root` its project's root.
fn analysed(a: Allocator, dir: std.fs.Dir, root: []const u8) !record.Record {
    var dt = tree.DirTree.init(dir);
    const rules = try a.create(rules_toml.Rules);
    var refusal: rules_toml.Refusal = .{};
    rules.* = try rules_toml.load(a, "RULES.toml", rules_src, &refusal);
    var lf: labels.Failure = .{};
    const res = try a.create(labels.Resolver);
    res.* = try labels.Resolver.init(a, rules, &lf);
    var graph = config.Graph.init(a, .{ .gpa = a, .rules = rules, .resolver = res, .repository = dt.tree(), .natives = try analysis.natives(a) });
    defer graph.deinit();
    var targets = config.configured.Targets.init(&graph);
    const cfg = try a.create(config.Configuration);
    cfg.* = try config.platform.configurationOf(&graph, try res.label(a, "//cfg:linux", .absolute, .{ .cell = "root" }, &lf));
    const n = (try targets.requested(try graph.node(try res.label(a, "//pkg:t", .absolute, .{ .cell = "root" }, &lf)), cfg, .named)).?;
    const o = try a.create(analysis.Outputs);
    o.* = try analysis.Outputs.init(a, n.label);
    const x = try actions.Actions.make(a, o, .{ .resolver = resolver, .project_root = root });
    var failure: analysis.Failure = .{};
    _ = try analysis.run(a, .{ .node = n, .deps = .{ .ctx = &no_ctx, .get = noDeps }, .actions = x.value(), .outputs = o, .finish = x.finishHook() }, &failure);
    try t.expectEqual(1, x.records.len);
    return x.records[0];
}

fn noDeps(_: *anyopaque, _: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
    return null;
}

/// The key of `r` with each input laid out at its path below the project's root, its digest and mode those of its file in `dir`.
fn keyIn(a: Allocator, dir: std.fs.Dir, r: record.Record) !action_key.Key {
    var d: action_key.Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(try bytesIn(a, dir, r), &d, .{});
    return .{ .digest = d };
}

/// The bytes the key of `r` hashes, its inputs laid out as `keyIn` says.
fn bytesIn(a: Allocator, dir: std.fs.Dir, r: record.Record) ![]const u8 {
    const inputs = try a.alloc(?action_key.Input, r.inputs.len);
    for (r.inputs, inputs) |in, *out| {
        const path = in.base.source.path;
        const bytes = try dir.readFileAlloc(a, path, 1 << 20);
        var d: action_key.Digest = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
        const st = try dir.statFile(path);
        out.* = .{ .path = path, .kind = .file, .mode = @truncate(st.mode), .digest = d };
    }
    var refusal: action_key.Refusal = .{};
    return action_key.encode(a, r, .{ .inputs = inputs, .platform = &.{.{ .key = "OSFamily", .value = "linux" }} }, &refusal);
}

/// Makes the checkout `path` below `root`: the repository's files, `pkg/cc.sh` executable.
fn checkout(root: std.fs.Dir, path: []const u8) !std.fs.Dir {
    var dir = try root.makeOpenPath(path, .{});
    for (files) |f| {
        if (std.fs.path.dirname(f[0])) |parent| try dir.makePath(parent);
        try dir.writeFile(.{ .sub_path = f[0], .data = f[1] });
    }
    const tool = try dir.openFile("pkg/cc.sh", .{});
    defer tool.close();
    try tool.chmod(0o755);
    return dir;
}

test "action key: the same action analysed in two checkouts at two directories has one key (defect: a checkout's directory in the key)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    var one = try checkout(tmp.dir, "one/repo");
    defer one.close();
    var two = try checkout(tmp.dir, "two/elsewhere/repo");
    defer two.close();

    const root1 = try one.realpathAlloc(a, ".");
    const root2 = try two.realpathAlloc(a, ".");
    try t.expect(!std.mem.eql(u8, root1, root2));

    const r1 = try analysed(a, one, root1);
    const r2 = try analysed(a, two, root2);
    try t.expectEqual(2, r1.inputs.len);
    const k1 = try keyIn(a, one, r1);
    const k2 = try keyIn(a, two, r2);
    try t.expectEqualSlices(u8, &k1.digest, &k2.digest);
    // Neither checkout's directory is in the command, nor in the bytes the key hashes.
    for ([_]record.Record{ r1, r2 }, [_][]const u8{ root1, root2 }, [_]std.fs.Dir{ one, two }) |r, root, dir| {
        for (r.payload.run.arguments) |arg| try t.expect(std.mem.indexOf(u8, arg, root) == null);
        try t.expect(std.mem.indexOf(u8, try bytesIn(a, dir, r), root) == null);
    }

    // One byte of the source changed in the second checkout: another key.
    try two.writeFile(.{ .sub_path = "pkg/a.c", .data = "int main(void) { return 1; }\n" });
    const k3 = try keyIn(a, two, try analysed(a, two, root2));
    try t.expect(!std.mem.eql(u8, &k1.digest, &k3.digest));
}
