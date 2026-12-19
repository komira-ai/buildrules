//! The key of an anon target (anon_key.zig): its encoding, held to an example computed apart from the code; the anon target's name in no
//! key; what changes it; each reference written by its content, or by what names it in the job, which makes it predicted; and its one
//! failure. The anon targets are made by hand, over a rule of a package the kit evaluates: the key reads their rule, attributes and
//! references, which engine/anon makes in an analysis (its own tests hold that).

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const analysis = @import("analysis");
const anon = @import("anon");
const key = @import("key.zig");
const kit = @import("kit_test.zig");
const anon_key = key.anon_key;
const t = std.testing;

test "anon key: the example's key, its encoding laid out as docs/target-key.md says" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const in: anon_key.Inputs = .{
        .rule = "root//defs.bzl:u",
        .attributes = "1:vS0;1:x",
        .sources = &.{.{ .path = "p/a.c", .seen = .{ .file = [_]u8{1} ** 32 } }},
        .modules = &.{.{ .path = "defs.bzl", .seen = .{ .file = [_]u8{4} ** 32 } }},
        .config_keys = [_]u8{6} ** 32,
        .engine = "engine 1",
        .execution = .{ .name = "root//cfg:exec", .hash = "fedcba9876543210" },
    };
    const bytes = try anon_key.encode(a, in);
    try t.expectEqual(@as(usize, 275), bytes.len);
    try t.expectEqualSlices(u8, &.{ 21, 0, 0, 0, 0, 0, 0, 0 }, bytes[0..8]);
    try t.expectEqualStrings("buildrules-anon-key-1", bytes[8..29]);
    try t.expectEqualStrings("b109aaff71fff865c549ce55044989f06184e83f5cd0b03c1127d011c9e2abba", &std.fmt.bytesToHex(kit.sha256(bytes), .lower));
}

const defs_bzl =
    \\def _lib(ctx):
    \\    return [DefaultInfo()]
    \\lib = rule(impl = _lib, attrs = {})
    \\
;

/// A repository whose package `p` loads `defs.bzl` and declares `//p:x`, with the source `p/a.c` holding `src`.
fn repoFiles(comptime src: []const u8) [6][2][]const u8 {
    return kit.files(kit.rules_src, &.{
        .{ "defs.bzl", defs_bzl },
        .{ "p/RULES", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"x\")\n" },
        .{ "p/a.c", src },
    });
}

/// What the tests of one repository share: its fixture, the rule of `//p:x`, an empty anon cache and the digests of dependencies.
const World = struct {
    a: Allocator,
    f: kit.Fixture,
    rule: *const @import("rule").spec.Rule,
    cache: anon.Cache = .{ .options = undefined },
    deps: []const Named = &.{},
    failure: key.Failure = .{},

    const Named = struct { label: []const u8, digest: key.Digest };

    fn init(w: *World, a: Allocator, fs: []const [2][]const u8) !void {
        w.* = .{ .a = a, .f = undefined, .rule = undefined };
        try w.f.init(a, (try kit.memTree(a, fs)).tree(), .{});
        w.rule = (try w.f.node("//p:x")).node.rule;
    }

    fn depResults(w: *World) anon_key.DepResults {
        return .{ .ctx = w, .get = get };
    }

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) ?key.Digest {
        const w: *World = @ptrCast(@alignCast(ctx));
        for (w.deps) |d| if (std.mem.eql(u8, d.label, l.label.name)) return d.digest;
        return null;
    }

    /// An anon target named `name` of the rule of `//p:x`, its attributes `encoding` with `refs`, asked for in the execution configuration
    /// `exec`.
    fn entry(w: *World, name: []const u8, encoding: []const u8, refs: []const anon.attr.Reference, exec: labels.Configuration) !*anon.Entry {
        const e = try w.a.create(anon.Entry);
        var digest: [64]u8 = undefined;
        @memcpy(&digest, &std.fmt.bytesToHex(kit.sha256(name), .lower));
        e.* = .{
            .rule = w.rule,
            .coerced = .{ .name = .{ .cell = "anon", .package = "", .name = name }, .names = &.{}, .values = &.{}, .encoding = encoding, .promised = &.{}, .references = refs },
            .id = name,
            .digest = digest,
            .digits = digest[0..16].*,
            .text = try std.fmt.allocPrint(w.a, "anon//:{s} (anon: {s}) (<unspecified>)", .{ name, digest[0..16] }),
            .exec = exec,
        };
        try w.cache.entries.append(w.a, e);
        return e;
    }

    fn keyOf(w: *World, e: *const anon.Entry) !anon_key.AnonKey {
        return anon_key.of(w.a, w.f.context(), &w.cache, e, w.depResults(), &w.failure);
    }
};

const exec_cfg: labels.Configuration = .{ .name = "root//cfg:exec", .hash = "fedcba9876543210" };

test "anon key: the anon target's name is in no key: two that differ in name alone, and so in their key in the job, have one key" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var w: World = undefined;
    try w.init(arena.allocator(), &repoFiles("int a;"));
    defer w.f.deinit();

    const one = try w.keyOf(try w.entry("serde-1.0.0-build-target", "1:vS0;1:x", &.{}, exec_cfg));
    const two = try w.keyOf(try w.entry("serde-1.0.0-test-target", "1:vS0;1:x", &.{}, exec_cfg));
    try t.expect(one.key.final);
    try t.expectEqualSlices(u8, &one.key.digest, &two.key.digest);
    try t.expect(!std.mem.eql(u8, &w.cache.entries.items[0].digest, &w.cache.entries.items[1].digest));
    // Its validity set: no call of a package, and the reads of the modules its rule's session loaded (RULES.toml's `globals` file too).
    try t.expectEqual(@as(usize, 0), one.validity.package.len);
    try t.expectEqual(@as(usize, 2), one.validity.reads.len);
    try t.expectEqualStrings("defs.bzl", one.validity.reads[0].path);
    try t.expectEqualStrings("prelude/prelude.bzl", one.validity.reads[1].path);
}

test "anon key: a changed attribute byte, execution configuration, config key, engine or rule module changes the key" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: World = undefined;
    try w.init(a, &repoFiles("int a;"));
    defer w.f.deinit();
    const base = try w.keyOf(try w.entry("n", "1:vS0;1:x", &.{}, exec_cfg));

    var seen: std.ArrayList(key.Digest) = .empty;
    try seen.append(a, base.key.digest);
    try seen.append(a, (try w.keyOf(try w.entry("n", "1:vS0;1:y", &.{}, exec_cfg))).key.digest);
    try seen.append(a, (try w.keyOf(try w.entry("n", "1:vS0;1:x", &.{}, .{ .name = "root//cfg:exec", .hash = "0000000000000000" }))).key.digest);
    var other_engine = w.f.context();
    other_engine.engine = "engine 2";
    const e = try w.entry("n", "1:vS0;1:x", &.{}, exec_cfg);
    try seen.append(a, (try anon_key.of(a, other_engine, &w.cache, e, w.depResults(), &w.failure)).key.digest);
    var other_keys = w.f.context();
    other_keys.config_keys = [_]u8{9} ** 32;
    try seen.append(a, (try anon_key.of(a, other_keys, &w.cache, e, w.depResults(), &w.failure)).key.digest);

    var edited: World = undefined;
    const fs = repoFiles("int a;");
    try edited.init(a, try kit.edited(a, &fs, "defs.bzl", defs_bzl ++ "# edited\n"));
    defer edited.f.deinit();
    try seen.append(a, (try edited.keyOf(try edited.entry("n", "1:vS0;1:x", &.{}, exec_cfg))).key.digest);

    for (seen.items, 0..) |x, i| for (seen.items[i + 1 ..]) |y| try t.expect(!std.mem.eql(u8, &x, &y));
}

/// A dependency on the configured target `//p:<name>`.
fn dependency(a: Allocator, name: []const u8) !*const analysis.collection.Dependency {
    const l = try analysis.label.make(a, .providers, .{ .label = .{ .cell = "root", .package = "p", .name = name }, .cfg = .{ .name = "root//cfg:linux" } });
    const d = try a.create(analysis.collection.Dependency);
    const none = try a.create(analysis.Collection);
    none.* = .{ .providers = &.{} };
    d.* = .{ .label = analysis.label.Label.fromValue(l).?, .collection = none };
    return d;
}

/// The source artifact `<cell>//p/<path>`.
fn source(a: Allocator, cell: []const u8, path: []const u8) !*const analysis.Artifact {
    const s = try a.create(analysis.artifact.Source);
    s.* = .{ .package = .{ .cell = cell, .path = "p" }, .path = path };
    const x = try a.create(analysis.Artifact);
    x.* = .{ .base = .{ .source = s }, .projected = "", .hidden = 0, .short = path, .full = try std.mem.concat(a, u8, &.{ "p/", path }), .key = try std.mem.concat(a, u8, &.{ "src ", cell, "//p/", path }) };
    return x;
}

/// A bound output artifact of identity `id`: the key never reads its owner or its path.
fn output(a: Allocator, id: []const u8) !*const analysis.Artifact {
    const o = try a.create(analysis.artifact.Output);
    const x = try a.create(analysis.Artifact);
    x.* = .{ .base = .{ .output = o }, .projected = "", .hidden = 0, .short = "o", .full = "o", .key = id };
    return x;
}

/// The attributes `parts` joined, each reference written as its name in the job (`<length>:<name>`), and the references.
const Built = struct { encoding: []const u8, refs: []const anon.attr.Reference };

const Part = union(enum) { text: []const u8, ref: struct { name: []const u8, what: anon.attr.Reference.What } };

fn build(a: Allocator, parts: []const Part) !Built {
    var enc: std.ArrayList(u8) = .empty;
    var refs: std.ArrayList(anon.attr.Reference) = .empty;
    for (parts) |p| switch (p) {
        .text => |s| try enc.appendSlice(a, s),
        .ref => |r| {
            const start = enc.items.len;
            try enc.print(a, "{d}:{s}", .{ r.name.len, r.name });
            try refs.append(a, .{ .start = start, .end = enc.items.len, .what = r.what });
        },
    };
    return .{ .encoding = enc.items, .refs = refs.items };
}

test "anon key: each reference is written by its content: a request and a promise by the stored result of their anon target, a dependency by its record, a source by its path and its read; the key is final" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: World = undefined;
    try w.init(a, &repoFiles("int a;"));
    defer w.f.deinit();

    const req = try w.entry("dep", "", &.{}, exec_cfg);
    req.result = [_]u8{0xab} ** 32;
    var promise: analysis.artifact.Promise = .{ .id = "anon//:dep (anon: x) (<unspecified>)#0" };
    const promises = try a.dupe(*analysis.artifact.Promise, &.{ try a.create(analysis.artifact.Promise), &promise });
    req.promises = promises;
    const promised: analysis.artifact.Promised = .{ .promise = &promise, .declared_at = null };
    w.deps = &.{.{ .label = "tool", .digest = [_]u8{0xcd} ** 32 }};
    const tool = try dependency(a, "tool");
    const b = try build(a, &.{
        .{ .text = "Q0;" },
        .{ .ref = .{ .name = &req.digest, .what = .{ .request = req } } },
        .{ .text = "P0;" },
        .{ .ref = .{ .name = tool.label.text, .what = .{ .dependency = tool } } },
        .{ .text = "A0;" },
        .{ .ref = .{ .name = "src root//p/a.c", .what = .{ .artifact = try source(a, "root", "a.c") } } },
        .{ .text = "R0;" },
        .{ .ref = .{ .name = promise.id, .what = .{ .promise = &promised } } },
        .{ .text = "1:\x00" },
    });
    const k = try w.keyOf(try w.entry("top", b.encoding, b.refs, exec_cfg));
    try t.expect(k.key.final);
    const ab = "ab" ** 32;
    const cd = "cd" ** 32;
    try t.expectEqualStrings("Q0;65:r" ++ ab ++ "P0;65:r" ++ cd ++ "A0;6:sp/a.cR0;67:r" ++ ab ++ "#11:\x00", k.attributes);
    // The source's read, then the modules'.
    try t.expectEqual(@as(usize, 3), k.validity.reads.len);
    try t.expectEqualStrings("p/a.c", k.validity.reads[0].path);
    try t.expectEqualSlices(u8, &kit.sha256("int a;"), &k.validity.reads[0].seen.file);
}

test "anon key: a reference with no content to write is written by what names it in the job, and the key is predicted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: World = undefined;
    try w.init(a, &repoFiles("int a;"));
    defer w.f.deinit();

    const req = try w.entry("dep", "", &.{}, exec_cfg);
    var promise: analysis.artifact.Promise = .{ .id = "anon//:dep#0" };
    req.promises = try a.dupe(*analysis.artifact.Promise, &.{&promise});
    const promised: analysis.artifact.Promised = .{ .promise = &promise, .declared_at = null };
    var stray: analysis.artifact.Promise = .{ .id = "anon//:gone#0" };
    const unpromised: analysis.artifact.Promised = .{ .promise = &stray, .declared_at = null };
    const tool = try dependency(a, "tool");
    const cases = [_]struct { name: []const u8, what: anon.attr.Reference.What, written: []const u8 }{
        .{ .name = &req.digest, .what = .{ .request = req }, .written = try std.mem.concat(a, u8, &.{ "k", &req.digest }) },
        .{ .name = tool.label.text, .what = .{ .dependency = tool }, .written = try std.mem.concat(a, u8, &.{ "k", tool.label.text }) },
        .{ .name = "out p/o", .what = .{ .artifact = try output(a, "out p/o") }, .written = "kout p/o" },
        .{ .name = promise.id, .what = .{ .promise = &promised }, .written = "kanon//:dep#0" },
        .{ .name = stray.id, .what = .{ .promise = &unpromised }, .written = "kanon//:gone#0" },
    };
    for (cases) |c| {
        const b = try build(a, &.{.{ .ref = .{ .name = c.name, .what = c.what } }});
        const k = try w.keyOf(try w.entry("top", b.encoding, b.refs, exec_cfg));
        try t.expect(!k.key.final);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "{d}:{s}", .{ c.written.len, c.written }), k.attributes);
    }
}

test "anon key: a source's bytes are in the key: an edit changes it, the same bytes at another checkout do not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var digests: [3]key.Digest = undefined;
    for (&digests, [_][]const u8{ "int a;", "int b;", "int a;" }) |*d, content| {
        var w: World = undefined;
        const fs = repoFiles("");
        try w.init(a, try kit.edited(a, &fs, "p/a.c", content));
        defer w.f.deinit();
        const b = try build(a, &.{.{ .ref = .{ .name = "src root//p/a.c", .what = .{ .artifact = try source(a, "root", "a.c") } } }});
        d.* = (try w.keyOf(try w.entry("n", b.encoding, b.refs, exec_cfg))).key.digest;
    }
    try t.expect(!std.mem.eql(u8, &digests[0], &digests[1]));
    try t.expectEqualSlices(u8, &digests[0], &digests[2]);
}

test "anon key: a source or a module of a cell RULES.toml does not declare fails the key, naming the anon target" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var w: World = undefined;
    try w.init(a, &repoFiles("int a;"));
    defer w.f.deinit();

    const b = try build(a, &.{.{ .ref = .{ .name = "src nocell//p/a.c", .what = .{ .artifact = try source(a, "nocell", "a.c") } } }});
    const e = try w.entry("n", b.encoding, b.refs, exec_cfg);
    try t.expectError(error.KeyFailed, w.keyOf(e));
    try t.expect(std.mem.startsWith(u8, w.failure.message, try std.fmt.allocPrint(a, "{s}: ", .{e.text})));

    w.failure = .{};
    try w.rule.host.loaded.append(a, "nocell//x.bzl");
    try t.expectError(error.KeyFailed, w.keyOf(try w.entry("m", "", &.{}, exec_cfg)));
    try t.expect(std.mem.indexOf(u8, w.failure.message, "anon//:m (anon: ") != null);
}

test "anon key: with each allocation refused in turn, the key fails with OutOfMemory or is the same" {
    const Run = struct {
        fn run(_: void, a: Allocator, refused: bool) !void {
            body(a, refused) catch |e| if (!(refused and e == error.Refused)) return e;
        }
        fn body(a: Allocator, refused: bool) !void {
            var w: World = undefined;
            try w.init(a, &repoFiles("int a;"));
            defer w.f.deinit();
            const req = try w.entry("dep", "", &.{}, exec_cfg);
            req.result = [_]u8{1} ** 32;
            var promise: analysis.artifact.Promise = .{ .id = "p#0" };
            req.promises = try a.dupe(*analysis.artifact.Promise, &.{&promise});
            const promised: analysis.artifact.Promised = .{ .promise = &promise, .declared_at = null };
            w.deps = &.{.{ .label = "tool", .digest = [_]u8{2} ** 32 }};
            const unstored = try w.entry("later", "", &.{}, exec_cfg);
            var later: analysis.artifact.Promise = .{ .id = "q#0" };
            unstored.promises = try a.dupe(*analysis.artifact.Promise, &.{&later});
            const later_promised: analysis.artifact.Promised = .{ .promise = &later, .declared_at = null };
            var stray: analysis.artifact.Promise = .{ .id = "gone#0" };
            const unpromised: analysis.artifact.Promised = .{ .promise = &stray, .declared_at = null };
            const tool = try dependency(a, "tool");
            const other = try dependency(a, "other");
            // Each kind of reference, written by its content, then each written by its name in the job.
            const b = try build(a, &.{
                .{ .ref = .{ .name = &req.digest, .what = .{ .request = req } } },
                .{ .ref = .{ .name = tool.label.text, .what = .{ .dependency = tool } } },
                .{ .ref = .{ .name = "src root//p/a.c", .what = .{ .artifact = try source(a, "root", "a.c") } } },
                .{ .ref = .{ .name = promise.id, .what = .{ .promise = &promised } } },
                .{ .ref = .{ .name = &unstored.digest, .what = .{ .request = unstored } } },
                .{ .ref = .{ .name = other.label.text, .what = .{ .dependency = other } } },
                .{ .ref = .{ .name = "out", .what = .{ .artifact = try output(a, "out") } } },
                .{ .ref = .{ .name = later.id, .what = .{ .promise = &later_promised } } },
                .{ .ref = .{ .name = stray.id, .what = .{ .promise = &unpromised } } },
            });
            const k = try w.keyOf(try w.entry("n", b.encoding, b.refs, exec_cfg));
            if (!refused) try t.expect(!k.key.final);
        }
    };
    try kit.sweepRuns({}, Run.run);
}
