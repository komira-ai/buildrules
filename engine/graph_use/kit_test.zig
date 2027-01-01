//! What the tests of the module share: a checkout in memory (`Fixture`) of the packages `root//`, `root//cfg`, `root//p` and `root//q`, whose
//! RULES.toml declares the cells `root` (`.`) and `other` (`other`), ignores `skip`, names one execution platform and pins the external
//! cell `ext` to the tree of `ext_files`; the files of the checkout as a list, and the edits of it the tests make (`replacing`, `adding`,
//! `removing`); a base graph and a delta on it written to a store in memory, and the graph a full run writes of the same checkout
//! (`scenario`), read back whole (`dump`); a writer that fails; trees that fail; and `sweep`, which runs a test again with each allocation of
//! it refused.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const query = @import("query");
const bg = @import("buck2_graph");
const base = @import("base.zig");
const delta = @import("delta.zig");
const produce = @import("produce.zig");
const gs = bg.graph;
const fb = bg.from_buck2;
const t = std.testing;

pub const File = [2][]const u8;

/// The tree of the external cell `ext`, which the tests mount; `p:viaext` depends on its target.
pub const ext_files = [_]File{
    .{ "defs.bzl", "def _impl(ctx):\n    return []\n\next_lib = rule(impl = _impl, attrs = {})\n" },
    .{ "pkg/BUCK", "load(\"//:defs.bzl\", \"ext_lib\")\next_lib(name = \"e\", visibility = [\"PUBLIC\"])\n" },
};

/// The configuration rules the checkout's RULES.toml names as its `globals`.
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
    \\constraint_value(name = "mac_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

/// The rules `lib` (a `mode`, sources and dependencies) and `gen` (an execution dependency).
pub const defs_bzl =
    \\def _none(ctx):
    \\    return [DefaultInfo()]
    \\lib = rule(impl = _none, attrs = {
    \\    "mode": attrs.string(default = "a"),
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\})
    \\gen = rule(impl = _none, attrs = {"runner": attrs.exec_dep(default = "//p:base")})
    \\
;

/// `p`: `base` (a source), `lib` (on `base`), `gen` (an execution dependency on `base`), `never` (compatible with `mac_os` only), `own` (its
/// own `default_target_platform`), `bad` (on `never`, so its configuration is refused), `viaext` (on a target of the external cell) and
/// `globbed` (the sources of its directory). The targets other packages depend on (`base`, `lib`, here and in `q`, `top`) are public: a
/// target that another package's names is configured only when its `visibility` holds that package.
pub const p_build =
    \\load("//:defs.bzl", "gen", "lib")
    \\lib(name = "base", srcs = ["base.c"], visibility = ["PUBLIC"])
    \\lib(name = "lib", deps = [":base"], visibility = ["PUBLIC"])
    \\gen(name = "gen")
    \\lib(name = "never", target_compatible_with = ["//cfg:mac_os"])
    \\lib(name = "own", default_target_platform = "//cfg:linux")
    \\lib(name = "bad", deps = [":never"])
    \\lib(name = "viaext", deps = ["ext//pkg:e"])
    \\lib(name = "globbed", srcs = glob(["*.c"]))
    \\
;

pub const q_build =
    \\load("//:defs.bzl", "lib")
    \\lib(name = "top", deps = ["//p:lib"], visibility = ["PUBLIC"])
    \\lib(name = "solo")
    \\
;

pub const root_build =
    \\load("//:defs.bzl", "lib")
    \\lib(name = "all", deps = ["//p:lib", "//q:top"])
    \\
;

/// A build file of the cell `other`, which the graph holds no package of, with a target the packages of the root cell may depend on.
pub const other_build =
    \\load("@root//:defs.bzl", "lib")
    \\lib(name = "o", visibility = ["PUBLIC"])
    \\
;

/// The RULES.toml of the checkout.
pub fn rulesText(a: Allocator) ![]const u8 {
    var listed: [ext_files.len]rules_toml.TreeFile = undefined;
    for (ext_files, &listed) |x, *l| l.* = .{ .path = x[0], .sha256 = tree.sha256(x[1]) };
    const digest = std.fmt.bytesToHex(rules_toml.treeDigest(&listed), .lower);
    return std.fmt.allocPrint(a,
        \\ignore = ["skip"]
        \\execution_platforms = ["exec"]
        \\globals = "prelude/prelude.bzl"
        \\
        \\[cells]
        \\root = "."
        \\other = "other"
        \\
        \\[platforms]
        \\exec = "root//cfg:exec"
        \\
        \\[external_cells.ext]
        \\git = "https://github.com/example/ext.git"
        \\commit = "0123456789abcdef0123456789abcdef01234567"
        \\sha256 = "{s}"
        \\
    , .{&digest});
}

/// The files of the checkout most tests start from: the packages `root//`, `cfg`, `p` and `q`; `other/BUCK` is another cell's, `skip/BUCK` is
/// ignored, and `docs/notes.txt` is in no package.
pub fn world(a: Allocator) ![]const File {
    const files = [_]File{
        .{ "RULES.toml", try rulesText(a) },
        .{ "BUCK", root_build },
        .{ "cfg/BUCK", cfg_build },
        .{ "defs.bzl", defs_bzl },
        .{ "docs/notes.txt", "notes\n" },
        .{ "other/BUCK", "fail(\"another cell\")\n" },
        .{ "p/BUCK", p_build },
        .{ "p/base.c", "int base;\n" },
        .{ "prelude/prelude.bzl", prelude_bzl },
        .{ "q/BUCK", q_build },
        .{ "skip/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"s\")\n" },
    };
    return a.dupe(File, &files);
}

/// A small checkout, for the runs a test makes once for each allocation it can refuse: the packages `cfg` and `m` (two targets, one with a
/// source), and `x`, which fails to evaluate.
pub fn mini(a: Allocator) ![]const File {
    const files = [_]File{
        .{ "RULES.toml", try rulesText(a) },
        .{ "cfg/BUCK", cfg_build },
        .{ "defs.bzl", defs_bzl },
        .{ "m/BUCK", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"a\", srcs = [\"a.c\"])\nlib(name = \"b\", deps = [\":a\"], visibility = [\"PUBLIC\"])\n" },
        .{ "m/a.c", "int a;\n" },
        .{ "prelude/prelude.bzl", prelude_bzl },
        .{ "x/BUCK", "fail(\"boom\")\n" },
    };
    return a.dupe(File, &files);
}

/// The text of `path` among `files`; null when there is none.
pub fn textOf(files: []const File, path: []const u8) ?[]const u8 {
    for (files) |f| {
        if (std.mem.eql(u8, f[0], path)) return f[1];
    }
    return null;
}

/// `files` with the text of `path` replaced.
pub fn replacing(a: Allocator, files: []const File, path: []const u8, text: []const u8) ![]const File {
    const out = try a.dupe(File, files);
    for (out) |*f| {
        if (std.mem.eql(u8, f[0], path)) {
            f[1] = text;
            return out;
        }
    }
    return error.TestUnexpectedResult;
}

/// `files` with the file `path` added.
pub fn adding(a: Allocator, files: []const File, path: []const u8, text: []const u8) ![]const File {
    try t.expect(textOf(files, path) == null);
    return std.mem.concat(a, File, &.{ files, &.{.{ path, text }} });
}

/// `files` without the file `path`.
pub fn removing(a: Allocator, files: []const File, path: []const u8) ![]const File {
    var out: std.ArrayList(File) = .empty;
    for (files) |f| {
        if (!std.mem.eql(u8, f[0], path)) try out.append(a, f);
    }
    try t.expectEqual(files.len - 1, out.items.len);
    return out.items;
}

pub const linux: labels.Label = .{ .cell = "root", .package = "cfg", .name = "linux" };

/// Table `configured` for `linux`.
pub const configure: produce.Configure = .{ .platform = linux, .engine = "engine 1" };

pub const Fixture = struct {
    repo: tree.MemTree,
    ext: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    external: tree.ExternalTree,
    mounts: [1]tree.loader.Mount,

    /// The checkout of `files`, RULES.toml among them; its build files are `BUCK`.
    pub fn init(f: *Fixture, a: Allocator, files: []const File) !void {
        f.ext = try tree.MemTree.init(a);
        for (ext_files) |x| try f.ext.addFile(x[0], x[1]);
        f.repo = try tree.MemTree.init(a);
        for (files) |x| try f.repo.addFile(x[0], x[1]);
        var refusal: rules_toml.Refusal = .{};
        f.rules = try a.create(rules_toml.Rules);
        f.rules.* = try rules_toml.load(a, "RULES.toml", textOf(files, "RULES.toml").?, &refusal);
        f.rules.build_file_name = .BUCK;
        var lf: labels.Failure = .{};
        f.resolver = try a.create(labels.Resolver);
        f.resolver.* = try labels.Resolver.init(a, f.rules, &lf);
        f.external = tree.ExternalTree.init(a, f.ext.tree(), f.rules, &f.rules.external_cells[0]);
        f.mounts = .{.{ .cell = "ext", .tree = f.external.tree() }};
    }

    /// The options of a run over the checkout, its sessions from `gpa`.
    pub fn options(f: *Fixture, gpa: Allocator, cfg: ?produce.Configure) produce.Options {
        return .{ .gpa = gpa, .rules = f.rules, .resolver = f.resolver, .repository = f.repo.tree(), .external = &f.mounts, .configure = cfg };
    }
};

/// What a run made of a graph, which it freed.
pub const Stats = struct {
    digest: gs.Digest,
    packages: usize,
    evaluated: usize,
    reused: usize,
    failed: []const produce.Failed,
};

/// The graph of the checkout `f` made in full, written to `space` of `store` as the base of `trunk`.
pub fn writeFull(a: Allocator, f: *Fixture, store: gs.ObjectStore, space: []const u8, trunk: u64, cfg: ?produce.Configure) !Stats {
    var why: []const u8 = "";
    var made = try produce.full(a, f.options(t.allocator, cfg), &why);
    defer made.graph.deinit();
    const w = try bg.from_buck2.writeBase(t.allocator, store, space, trunk, &made.graph);
    return .{ .digest = w.digest, .packages = made.packages, .evaluated = made.evaluated, .reused = made.reused, .failed = made.failed };
}

/// The base graph of the manifest `digest` of `space`, read whole into `a`.
pub fn readBase(a: Allocator, store: gs.ObjectStore, space: []const u8, digest: gs.Digest) !base.Base {
    var why: []const u8 = "";
    var reader = try gs.GraphReader.open(t.allocator, store, space, .{ .manifest = digest });
    defer reader.deinit();
    return base.read(a, &reader, &why);
}

/// The graph of the checkout `f` made from the base of `digest` in `space` and the paths `edited`, written there as the delta of `trunk`.
pub fn writeDelta(a: Allocator, f: *Fixture, store: gs.ObjectStore, space: []const u8, trunk: u64, digest: gs.Digest, edited: []const []const u8, cfg: ?produce.Configure) !Stats {
    var why: []const u8 = "";
    const held = try readBase(a, store, space, digest);
    var made = try delta.delta(a, f.options(t.allocator, cfg), held, edited, &why);
    defer made.graph.deinit();
    const w = try bg.from_buck2.writeDelta(t.allocator, store, space, trunk, &made.graph, digest);
    return .{ .digest = w.digest, .packages = made.packages, .evaluated = made.evaluated, .reused = made.reused, .failed = made.failed };
}

/// Every live row of table `name` of the graph of the manifest `digest` of `space`, in key order, copied into `a`.
pub fn tableRows(a: Allocator, store: gs.ObjectStore, space: []const u8, digest: gs.Digest, name: []const u8) ![]const gs.table.Entry {
    var r = try gs.GraphReader.open(t.allocator, store, space, .{ .manifest = digest });
    defer r.deinit();
    var s = try r.scan(name, "", null);
    defer s.deinit();
    var out: std.ArrayList(gs.table.Entry) = .empty;
    while (try s.next()) |e| try out.append(a, .{ .key = try a.dupe(u8, e.key), .value = try a.dupe(u8, e.value) });
    return out.items;
}

/// Every table of the graph of the manifest `digest` of `space`, as text: the tables and their versions, and each live row, its key and value in
/// hex.
pub fn dump(a: Allocator, store: gs.ObjectStore, space: []const u8, digest: gs.Digest) ![]const u8 {
    var r = try gs.GraphReader.open(t.allocator, store, space, .{ .manifest = digest });
    defer r.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    for (r.manifest().schema) |s| {
        try out.writer.print("table {s} {d}\n", .{ s.table, s.version });
        var scan = try r.scan(s.table, "", null);
        defer scan.deinit();
        while (try scan.next()) |e| try out.writer.print("{s} {x} {x}\n", .{ s.table, e.key, e.value });
    }
    return out.written();
}

/// The base graph of the checkout of `before` at trunk 1; then the delta on it at trunk 2 for the checkout of `after` and the paths `edited`;
/// and the graph of `after` made in full at trunk 2 in a space of its own. Every table of the delta's graph must equal the full graph's, row for
/// row, and both must list the same tables. Answers what the delta's run made.
pub fn scenario(a: Allocator, before: []const File, after: []const File, edited: []const []const u8, cfg: ?produce.Configure) !Stats {
    return scenarioFrom(a, before, cfg, after, edited, cfg);
}

/// `scenario` with the base graph made with `base_cfg` (the table `configured` of it, or none) and the delta and the full graph with `cfg`.
pub fn scenarioFrom(a: Allocator, before: []const File, base_cfg: ?produce.Configure, after: []const File, edited: []const []const u8, cfg: ?produce.Configure) !Stats {
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var old: Fixture = undefined;
    try old.init(a, before);
    const first = try writeFull(a, &old, store.store(), "delta", 1, base_cfg);
    var new: Fixture = undefined;
    try new.init(a, after);
    const second = try writeDelta(a, &new, store.store(), "delta", 2, first.digest, edited, cfg);
    const full = try writeFull(a, &new, store.store(), "full", 2, cfg);
    try t.expectEqualStrings(try dump(a, store.store(), "full", full.digest), try dump(a, store.store(), "delta", second.digest));
    try t.expectEqual(full.packages, second.packages);
    try t.expectEqual(full.failed.len, second.failed.len);
    return second;
}

/// The base graph of the first of `checkouts` at trunk 1; then a delta on each graph for the next checkout and the paths `edited` of that step
/// (one list for each checkout after the first), at the trunks 2, 3, and so on; and the graph of the last checkout made in full. The graph of
/// the last delta must equal the full graph, row for row: a delta is made on the graph of a delta as well as on a base. Answers what the last
/// delta's run made.
pub fn chain(a: Allocator, checkouts: []const []const File, edited: []const []const []const u8, cfg: ?produce.Configure) !Stats {
    try t.expectEqual(checkouts.len - 1, edited.len);
    var store: query.write_graph.MemoryStore = .{ .a = a };
    var first: Fixture = undefined;
    try first.init(a, checkouts[0]);
    var last = try writeFull(a, &first, store.store(), "chain", 1, cfg);
    for (checkouts[1..], edited, 2..) |files, paths, trunk| {
        var f: Fixture = undefined;
        try f.init(a, files);
        last = try writeDelta(a, &f, store.store(), "chain", trunk, last.digest, paths, cfg);
    }
    var final: Fixture = undefined;
    try final.init(a, checkouts[checkouts.len - 1]);
    const full = try writeFull(a, &final, store.store(), "full", checkouts.len, cfg);
    try t.expectEqualStrings(try dump(a, store.store(), "full", full.digest), try dump(a, store.store(), "chain", last.digest));
    try t.expectEqual(full.packages, last.packages);
    try t.expectEqual(full.failed.len, last.failed.len);
    return last;
}

/// The base graph of the checkout `f` made in full at trunk 1 and read back whole.
pub fn baseOf(a: Allocator, f: *Fixture, cfg: ?produce.Configure) !base.Base {
    var store: query.write_graph.MemoryStore = .{ .a = a };
    const w = try writeFull(a, f, store.store(), "main", 1, cfg);
    return readBase(a, store.store(), "main", w.digest);
}

/// `rows` with the value of the row of `key` replaced by `value`, or the row removed when `value` is null; the row must be there.
pub fn tampered(a: Allocator, rows: []const gs.table.Entry, key: []const u8, value: ?[]const u8) ![]const gs.table.Entry {
    var out: std.ArrayList(gs.table.Entry) = .empty;
    var found = false;
    for (rows) |e| {
        if (!std.mem.eql(u8, e.key, key)) {
            try out.append(a, e);
            continue;
        }
        found = true;
        if (value) |v| try out.append(a, .{ .key = e.key, .value = v });
    }
    try t.expect(found);
    return out.items;
}

/// Passes when the rows `x` and `y` are the same, key and value each.
pub fn expectSameRows(x: []const gs.table.Entry, y: []const gs.table.Entry) !void {
    try t.expectEqual(x.len, y.len);
    for (x, y) |p, q| {
        try t.expectEqualSlices(u8, p.key, q.key);
        try t.expectEqualSlices(u8, p.value, q.value);
    }
}

/// Passes when the graphs `x` and `y` hold the same rows, table by table, and list the same optional tables.
pub fn expectSameGraph(x: *const fb.Graph, y: *const fb.Graph) !void {
    for (x.rows, y.rows) |p, q| try expectSameRows(p, q);
    inline for (.{ "configured", "loads", "validity" }) |name| {
        const p = @field(x, name);
        const q = @field(y, name);
        try t.expectEqual(p == null, q == null);
        if (p) |rows| try expectSameRows(rows, q.?);
    }
}

/// A writer whose every drain fails: what fits in `buffer` is accepted until it is flushed.
pub fn failingWriter(buffer: []u8) std.Io.Writer {
    return .{ .vtable = &failing_vtable, .buffer = buffer };
}

const failing_vtable: std.Io.Writer.VTable = .{ .drain = failDrain };

fn failDrain(_: *std.Io.Writer, _: []const []const u8, _: usize) std.Io.Writer.Error!usize {
    return error.WriteFailed;
}

/// A tree whose calls fail as each field says, with the class `class`; every other call is its `inner`'s.
pub const Fault = struct {
    inner: tree.Tree,
    /// Every listing fails.
    list: bool = false,
    /// Every read, stat and digest fails.
    all: bool = false,
    /// The path whose stat, digest or read fails.
    stat: ?[]const u8 = null,
    digest: ?[]const u8 = null,
    read: ?[]const u8 = null,
    /// The path whose stat runs out of memory.
    oom: ?[]const u8 = null,
    class: tree.Class = .unreadable,

    pub fn asTree(self: *Fault) tree.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: tree.Tree.VTable = .{ .read = readFn, .list = listFn, .stat = statFn, .digest = digestFn };

    fn faulty(self: *const Fault, only: ?[]const u8, path: []const u8) bool {
        if (self.all) return true;
        const p = only orelse return false;
        return std.mem.eql(u8, p, path);
    }

    fn readFn(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        const self: *Fault = @ptrCast(@alignCast(ptr));
        if (self.faulty(self.read, path)) return tree.fail(a, failure, self.class, path, &.{"refused by the test"});
        return self.inner.read(a, path, failure);
    }

    fn listFn(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        const self: *Fault = @ptrCast(@alignCast(ptr));
        if (self.list) return tree.fail(a, failure, self.class, path, &.{"the directory cannot be listed"});
        return self.inner.list(a, path, failure);
    }

    fn statFn(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        const self: *Fault = @ptrCast(@alignCast(ptr));
        if (self.oom) |p| {
            if (std.mem.eql(u8, p, path)) return error.OutOfMemory;
        }
        if (self.faulty(self.stat, path)) return tree.fail(a, failure, self.class, path, &.{"refused by the test"});
        return self.inner.stat(a, path, failure);
    }

    fn digestFn(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        const self: *Fault = @ptrCast(@alignCast(ptr));
        if (self.faulty(self.digest, path)) return tree.fail(a, failure, self.class, path, &.{"refused by the test"});
        return self.inner.digest(a, path, failure);
    }
};

/// Runs `f(ctx, a, refused)` with `a` an allocator over an arena of the testing allocator: once refusing nothing, then once for each
/// allocation that run made from a call stack no earlier allocation had, refusing that allocation and every one after it. Every resize
/// is refused, so a growing buffer allocates anew and that allocation is counted. A run that hits a refused allocation fails with
/// `error.OutOfMemory` (or `error.WriteFailed`, a text writer that could not grow) or passes; any other error fails the test.
pub fn sweep(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator, bool) anyerror!void) !void {
    var plan = std.heap.ArenaAllocator.init(t.allocator);
    defer plan.deinit();
    var stacks: std.ArrayList(u64) = .empty;
    {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .stacks = &stacks, .stacks_a = plan.allocator() };
        try f(ctx, r.allocator(), false);
        if (r.failed) return error.OutOfMemory;
    }
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    for (stacks.items, 0..) |stack, i| {
        if ((try seen.getOrPut(plan.allocator(), stack)).found_existing) continue;
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .refuse_from = i };
        f(ctx, r.allocator(), true) catch |e| {
            if (!r.refused) return e;
            if (e != error.OutOfMemory and e != error.WriteFailed) return e;
            continue;
        };
        try t.expect(r.refused);
    }
}

/// An allocator over `under` that counts its allocations and refuses each from the `refuse_from`th on, and every resize and remap. With
/// `stacks`, it appends there (in `stacks_a`) a hash of the call stack of each allocation it makes.
const Refuser = struct {
    under: Allocator,
    refuse_from: ?usize = null,
    stacks: ?*std.ArrayList(u64) = null,
    stacks_a: Allocator = undefined,
    count: usize = 0,
    refused: bool = false,
    /// The record of a call stack could not be kept.
    failed: bool = false,

    fn allocator(r: *Refuser) Allocator {
        return .{ .ptr = r, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        if (r.refuse_from) |from| if (r.count >= from) {
            r.refused = true;
            return null;
        };
        if (r.stacks) |s| s.append(r.stacks_a, stackHash()) catch {
            r.failed = true;
        };
        r.count += 1;
        return r.under.rawAlloc(len, alignment, ret);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        r.under.rawFree(memory, alignment, ret);
    }
};

/// A hash of the return addresses of the calls on the stack, by its frame pointers (the tests are built in Debug, which keeps them).
fn stackHash() u64 {
    var h = std.hash.Wyhash.init(0);
    var it = std.debug.StackIterator.init(null, null);
    defer it.deinit();
    while (it.next()) |address| h.update(std.mem.asBytes(&address));
    return h.final();
}

/// The coverage runner's step between the runs of a sweep (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`); nothing under
/// zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
