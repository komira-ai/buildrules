//! What the target job's tests share: a repository in memory (RULES.toml, the prelude, the platforms, and the package `p` of rules that
//! compile, write and link), read through a tree that records every call; the job's inputs over the job kit's store and fake sandbox;
//! keys made as a caller makes them (`target_job.finalKey`); and a table that reads back the providers of each target the tests built, by
//! the digest of their blob, as a store's reader of the provider format would.
const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const labels = @import("labels");
const analysis = @import("analysis");
const target_job = @import("target_job.zig");
const kit = @import("kit_test.zig");

pub const Digest = target_job.Digest;

/// RULES.toml: the prelude, the cell `root`, `//cfg:exec` the one execution platform and `//cfg:linux` the target platform.
pub const rules_src =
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

/// The configuration rules, as Buck2's nano prelude declares them.
pub const prelude_bzl =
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

pub const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

/// `lib` compiles its source with one `run`; `app` writes a note and links its dependencies' objects and the note with one `run`.
pub const defs_bzl =
    \\Info = provider(fields = ["out"])
    \\def _lib(ctx):
    \\    out = ctx.actions.declare_output(ctx.label.name + ".o")
    \\    ctx.actions.run(cmd_args("cc", "-c", ctx.attrs.src, "-o", out.as_output()), category = "cc", identifier = ctx.label.name)
    \\    return [DefaultInfo(default_output = out), Info(out = out)]
    \\lib = rule(impl = _lib, attrs = {"src": attrs.source()})
    \\def _app(ctx):
    \\    note = ctx.actions.write("note.txt", "linked by " + ctx.label.name)
    \\    out = ctx.actions.declare_output("app")
    \\    ctx.actions.run(cmd_args("ld", [d[Info].out for d in ctx.attrs.deps], note, "-o", out.as_output()), category = "ld")
    \\    return [DefaultInfo(default_output = out)]
    \\app = rule(impl = _app, attrs = {"deps": attrs.list(attrs.dep())})
    \\
;

pub const p_build =
    \\load("//p:defs.bzl", "lib", "app")
    \\lib(name = "a", src = "a.c")
    \\lib(name = "b", src = "b.c")
    \\app(name = "app", deps = [":a", ":b"])
    \\
;

/// The repository of most tests.
pub const files = [_][2][]const u8{
    .{ "RULES.toml", rules_src },
    .{ "prelude/prelude.bzl", prelude_bzl },
    .{ "cfg/RULES", cfg_build },
    .{ "p/defs.bzl", defs_bzl },
    .{ "p/RULES", p_build },
    .{ "p/a.c", "int a;\n" },
    .{ "p/b.c", "int b;\n" },
};

/// A trusted job (a build of the trunk) and an untrusted one, of the principal `alice`.
pub const trusted: target_job.Who = .{ .principal = .{ .name = "ci" }, .class = .trusted };
pub const alice: target_job.Who = .{ .principal = .{ .name = "alice" }, .class = .untrusted };

/// The providers of each target built, by the SHA-256 of their blob.
pub const Table = struct {
    a: Allocator,
    entries: std.ArrayList(Entry) = .empty,

    pub const Entry = struct { sha256: Digest, collection: *const analysis.Collection };

    pub fn providers(tb: *Table) target_job.Providers {
        return .{ .ctx = tb, .read = read };
    }

    /// The collection of the blob `bytes`, made in `a` as a reader of the provider format makes what it reads (a copy of the one kept).
    fn read(ctx: *anyopaque, a: Allocator, _: labels.ConfiguredLabel, bytes: []const u8) Allocator.Error!?*const analysis.Collection {
        const tb: *Table = @ptrCast(@alignCast(ctx));
        const d = kit.sha(bytes);
        for (tb.entries.items) |e| if (std.mem.eql(u8, &e.sha256, &d)) {
            const c = try a.create(analysis.Collection);
            c.* = e.collection.*;
            return c;
        };
        return null;
    }
};

/// A repository in memory, a store, a sandbox and the keys of the targets built so far. It does not move once `init` made it.
pub const Repo = struct {
    a: Allocator,
    mem: *tree.MemTree,
    recording: *tree.Recording,
    m: *kit.MemStore,
    fake: *kit.Fake,
    table: *Table,
    /// The key of each target built, which a later job is given for its dependencies.
    keys: std.ArrayList(target_job.DepKey) = .empty,
    engine: []const u8 = "engine 1",

    pub fn init(r: *Repo, a: Allocator, fs: []const [2][]const u8) !void {
        const mem = try a.create(tree.MemTree);
        mem.* = try tree.MemTree.init(a);
        for (fs) |x| try mem.addFile(x[0], x[1]);
        const recording = try a.create(tree.Recording);
        recording.* = tree.Recording.init(a, mem.tree());
        const m = try a.create(kit.MemStore);
        m.* = .{ .a = a };
        const fake = try a.create(kit.Fake);
        fake.* = .{ .behave = kit.echo };
        const table = try a.create(Table);
        table.* = .{ .a = a };
        r.* = .{ .a = a, .mem = mem, .recording = recording, .m = m, .fake = fake, .table = table };
    }

    /// The inputs of the job of `target` for `who`, expecting `expected`, over the repository's store.
    pub fn inputs(r: *Repo, target: []const u8, who: target_job.Who, expected: Digest) target_job.Inputs {
        return .{
            .tree = r.recording.tree(),
            .store = r.m.store(),
            .target = target,
            .platform = "//cfg:linux",
            .who = who,
            .expected = expected,
            .deps = r.keys.items,
            .engine = r.engine,
            .project_root = "/project",
            .sandbox = r.fake.sandbox(),
            .providers = r.table.providers(),
        };
    }

    /// The final key of `target` for `who`, as a caller makes it.
    pub fn keyOf(r: *Repo, target: []const u8, who: target_job.Who) !Digest {
        return (try r.keyed(target, who)).digest;
    }

    pub const Keyed = struct { label: []const u8, digest: Digest };

    /// The configured label and the final key of `target` for `who`.
    pub fn keyed(r: *Repo, target: []const u8, who: target_job.Who) !Keyed {
        var failure: target_job.Failure = .{};
        const k = try target_job.finalKey(r.a, r.inputs(target, who, undefined), &failure);
        return switch (k) {
            .key => |x| .{ .label = x.label, .digest = x.digest },
            .refused => |x| {
                std.debug.print("refused: {s}\n", .{x.message});
                return error.TestUnexpectedResult;
            },
        };
    }

    /// Runs the job of `target` for `who` with the key `keyOf` gives.
    pub fn run(r: *Repo, target: []const u8, who: target_job.Who) !target_job.Outcome {
        var failure: target_job.Failure = .{};
        return target_job.run(r.a, r.inputs(target, who, try r.keyOf(target, who)), &failure);
    }

    /// Builds `target` for `who`, which must give `built`, and keeps its key and its providers for the jobs of its dependents.
    pub fn build(r: *Repo, target: []const u8, who: target_job.Who) !target_job.Built {
        const o = try r.run(target, who);
        if (o != .built) {
            if (o == .refused) std.debug.print("refused: {s}\n", .{o.refused.message});
            return error.TestUnexpectedResult;
        }
        try r.keep(o.built);
        return o.built;
    }

    /// Keeps the key and the providers of `b`.
    pub fn keep(r: *Repo, b: target_job.Built) !void {
        try r.keys.append(r.a, .{ .label = b.label, .key = b.record.key });
        try r.table.entries.append(r.a, .{ .sha256 = b.record.providers.sha256, .collection = b.providers });
    }

    /// How many calls the tree answered since the last `forget`.
    pub fn treeCalls(r: *const Repo) usize {
        return r.recording.records.items.len;
    }

    pub fn forget(r: *Repo) void {
        r.recording.records.clearRetainingCapacity();
    }

    /// The number of objects whose key has `part` in it.
    pub fn count(r: *Repo, part: []const u8) usize {
        var n: usize = 0;
        for (r.m.objects.keys()) |k| {
            if (std.mem.indexOf(u8, k, part) != null) n += 1;
        }
        return n;
    }
};

/// The lowercase hexadecimal of `d`.
pub fn hex(d: Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

pub fn expectContains(hay: []const u8, needle: []const u8) !void {
    if (std.mem.indexOf(u8, hay, needle) == null) {
        std.debug.print("`{s}` does not contain `{s}`\n", .{ hay, needle });
        return error.TestExpectedEqual;
    }
}
