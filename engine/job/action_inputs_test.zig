//! The order of a target's actions and the executor inputs of each (action_inputs.zig): `plan` over hand-built action records (what runs
//! after what, what is deferred for a dynamic step, the cycle it refuses), and `resolve` over a tree in memory, a store in memory and the
//! results of this target and of its dependencies (a source file or directory read and stored, an output of this target or of a
//! dependency, a path below a directory output read from its folder records, and each refusal with its message), with the allocation and
//! the store-call sweeps over both.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const tree = @import("tree");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const record = @import("actions").record;
const store = @import("store");
const ac = store.ac_record;
const tstr = store.tstr;
const action_inputs = @import("action_inputs.zig");
const executor = @import("executor.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const tail = ", which the job does not read through its tree";

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Records and inputs.

fn srcIn(cell: []const u8, path: []const u8) record.Input {
    return .{ .base = .{ .source = .{ .cell = cell, .path = path } } };
}

/// An input that reads the output `path` of an action (below the directory output `below` when it is set).
fn outIn(path: []const u8, below: ?[]const u8) record.Input {
    return .{ .base = .{ .output = .{ .owner = "o", .action = 0, .path = path } }, .tree = below };
}

fn dynIn(path: []const u8) record.Input {
    return .{ .base = .{ .dynamic = .{ .owner = "o", .step = 0, .action = null, .path = path } } };
}

/// An action that writes the file `path` and reads `reads`.
fn writer(a: Allocator, path: []const u8, reads: []const record.Input) !record.Record {
    var r = try kit.runRecord(a, "c", null, &.{"x"}, 0, &.{kit.out(path, .file)});
    r.inputs = try a.dupe(record.Input, reads);
    return r;
}

fn expectPlan(a: Allocator, rs: []const record.Record, order: []const u32, deferred: []const u32) !void {
    var refusal: action_inputs.Refusal = .{};
    const p = try action_inputs.plan(a, rs, &refusal);
    try t.expectEqualSlices(u32, order, p.order);
    try t.expectEqualSlices(u32, deferred, p.deferred);
}

/// Five actions: 0 reads a dynamic step's output, 1 reads 0, 2 reads nothing, 3 reads 1, 4 reads 2.
fn dynamicRecords(a: Allocator) ![]const record.Record {
    return a.dupe(record.Record, &.{
        try writer(a, "x", &.{dynIn("dyn/y")}),
        try writer(a, "y", &.{outIn("x", null)}),
        try writer(a, "z", &.{}),
        try writer(a, "w", &.{outIn("y", null)}),
        try writer(a, "v", &.{outIn("z", null)}),
    });
}

/// Three actions, the last two reading from each other and the first reading from the second.
fn cycleRecords(a: Allocator) ![]const record.Record {
    return a.dupe(record.Record, &.{
        try writer(a, "x", &.{outIn("a", null)}),
        try writer(a, "a", &.{outIn("b", null)}),
        try writer(a, "b", &.{outIn("a", null)}),
    });
}

const cycle_message = "the actions writing `a` and what it reads read from each other";

// ---------------------------------------------------------------------------------------------------------------------------------
// plan.

test "action inputs: independent actions keep the order they were registered in (defect: actions reordered with no reason)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const rs = [_]record.Record{ try writer(a, "a", &.{}), try writer(a, "b", &.{}), try writer(a, "c", &.{}) };
    try expectPlan(a, &rs, &.{ 0, 1, 2 }, &.{});
}

test "action inputs: an action runs after the later-registered action whose output it reads, and an output no action here writes is no edge (defect: registration order taken as run order)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const rs = [_]record.Record{
        try writer(a, "a", &.{ outIn("c", null), outIn("dep/x", null), srcIn("root", "s") }),
        try writer(a, "b", &.{}),
        try writer(a, "c", &.{}),
    };
    try expectPlan(a, &rs, &.{ 2, 0, 1 }, &.{});

    const chain = [_]record.Record{
        try writer(a, "a", &.{outIn("b", null)}),
        try writer(a, "b", &.{outIn("c", null)}),
        try writer(a, "c", &.{}),
    };
    try expectPlan(a, &chain, &.{ 2, 1, 0 }, &.{});
}

test "action inputs: a path below a directory output orders its reader after the action that writes the directory (defect: the projected path looked up as an output)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const rs = [_]record.Record{
        try writer(a, "a", &.{outIn("out/d/f", "out/d")}),
        try writer(a, "out/d", &.{}),
    };
    try expectPlan(a, &rs, &.{ 1, 0 }, &.{});
}

test "action inputs: actions that read from each other are refused with the output of the first action found on the cycle (defect: a cycle looped or ordered anyway)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var refusal: action_inputs.Refusal = .{};
    const cyc = try cycleRecords(a);
    try t.expectError(error.Cycle, action_inputs.plan(a, cyc, &refusal));
    try t.expectEqualStrings(cycle_message, refusal.message);

    // An action that reads its own output is a cycle of one.
    const own = [_]record.Record{try writer(a, "q", &.{outIn("q", null)})};
    try t.expectError(error.Cycle, action_inputs.plan(a, &own, &refusal));
    try t.expectEqualStrings("the actions writing `q` and what it reads read from each other", refusal.message);
}

test "action inputs: an action reading a dynamic step's output, and each action reading from it, is deferred, in index order, while the others run (defect: a reader of a dynamic output run before the step)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const rs = try dynamicRecords(a);
    try expectPlan(a, rs, &.{ 2, 4 }, &.{ 0, 1, 3 });
}

test "action inputs: no actions, no order" {
    var refusal: action_inputs.Refusal = .{};
    const p = try action_inputs.plan(t.allocator, &.{}, &refusal);
    try t.expectEqual(@as(usize, 0), p.order.len);
    try t.expectEqual(@as(usize, 0), p.deferred.len);
}

const PlanSweep = struct {
    cyclic: bool,
    rs: []const record.Record = &.{},

    pub fn setup(c: *PlanSweep, a: Allocator, _: ObjectStore) !void {
        c.rs = if (c.cyclic) try cycleRecords(a) else try dynamicRecords(a);
    }

    pub fn run(c: *PlanSweep, a: Allocator, _: ObjectStore) !void {
        var refusal: action_inputs.Refusal = .{};
        const p = action_inputs.plan(a, c.rs, &refusal) catch |e| {
            if (e == error.Cycle and c.cyclic) {
                try t.expectEqualStrings(cycle_message, refusal.message);
                return;
            }
            return e;
        };
        try t.expect(!c.cyclic);
        try t.expectEqualSlices(u32, &.{ 2, 4 }, p.order);
        try t.expectEqualSlices(u32, &.{ 0, 1, 3 }, p.deferred);
    }
};

test "action inputs: plan, with every allocation failing in turn, gives OutOfMemory and then the plan or the cycle (defect: an allocation failure swallowed)" {
    var cyc: PlanSweep = .{ .cyclic = true };
    try kit.everyAllocationFails(&cyc);
    var dyn: PlanSweep = .{ .cyclic = false };
    try kit.everyAllocationFails(&dyn);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The world resolve reads: a tree, a resolver, a store, the results of this target and of its dependencies.

const rules_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\lib = "vendor/lib"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
;

/// One path of the tree: a file when it has bytes, a link when it has a target, else an empty directory.
const Node = struct { path: []const u8, bytes: ?[]const u8 = null, link: ?[]const u8 = null };

/// A tree that answers as its inner tree does, except that one path can fail to read, one to list, and one can be a device.
const Odd = struct {
    inner: tree.Tree,
    unreadable: ?[]const u8 = null,
    unlistable: ?[]const u8 = null,
    device: ?[]const u8 = null,

    const vtable: tree.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    fn asTree(o: *Odd) tree.Tree {
        return .{ .ptr = o, .vtable = &vtable };
    }

    fn is(at: ?[]const u8, path: []const u8) bool {
        return if (at) |p| std.mem.eql(u8, p, path) else false;
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        const o: *Odd = @ptrCast(@alignCast(ptr));
        if (is(o.unreadable, path)) return tree.fail(a, failure, .unreadable, path, &.{ "`", path, "` could not be read" });
        return o.inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        const o: *Odd = @ptrCast(@alignCast(ptr));
        if (is(o.unlistable, path)) return tree.fail(a, failure, .unreadable, path, &.{ "`", path, "` could not be listed" });
        const es = try a.dupe(tree.Entry, try o.inner.list(a, path, failure));
        for (es) |*e| {
            if (is(o.device, try tree.join(a, path, e.name))) e.kind = .other;
        }
        return es;
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        const o: *Odd = @ptrCast(@alignCast(ptr));
        if (is(o.device, path)) return .{ .kind = .other, .size = 0 };
        return o.inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        const o: *Odd = @ptrCast(@alignCast(ptr));
        return o.inner.digest(a, path, failure);
    }
};

const World = struct {
    mem: tree.MemTree,
    odd: Odd,
    rules: rules_toml.Rules,
    resolver: labels.Resolver,

    fn init(a: Allocator, nodes: []const Node) !*World {
        const w = try a.create(World);
        w.mem = try tree.MemTree.init(a);
        for (nodes) |n| {
            if (n.link) |l| {
                try w.mem.addSymlink(n.path, l);
            } else if (n.bytes) |b| {
                try w.mem.addFile(n.path, b);
            } else {
                try w.mem.addDir(n.path);
            }
        }
        w.odd = .{ .inner = w.mem.tree() };
        var refusal: rules_toml.Refusal = .{};
        w.rules = try rules_toml.load(a, "RULES.toml", rules_src, &refusal);
        var failure: labels.Failure = .{};
        w.resolver = try labels.Resolver.init(a, &w.rules, &failure);
        return w;
    }
};

/// The folder records of a directory output, written by hand (kit.folder): `leaf` holds the file `g`; `mid` holds the directory `deep`
/// (the leaf), the file `f` and the link `ln` to `f`; `root` holds the directory `sub` (the mid) and the file `top`. `bad` and `short` are
/// digests the store holds a damaged object under, and `lost` one it holds nothing under.
const Layout = struct {
    leaf: []const u8,
    mid: []const u8,
    root: []const u8,
    leaf_d: tstr.Digest,
    mid_d: tstr.Digest,
    root_d: tstr.Digest,
    bad: tstr.Digest,
    short: tstr.Digest,
    lost: tstr.Digest,
};

const damaged = "not a record";
const truncated = "TSTR";

fn layout(a: Allocator) !Layout {
    const leaf = try kit.folder(a, 0o755, &.{.{ .file = .{ .name = "g", .mode = 0o755, .bytes = "G" } }});
    const leaf_d = tstr.digestOf(leaf);
    const mid = try kit.folder(a, 0o755, &.{
        .{ .dir = .{ .name = "deep", .digest = leaf_d } },
        .{ .file = .{ .name = "f", .mode = 0o644, .bytes = "F" } },
        .{ .symlink = .{ .name = "ln", .target = "f" } },
    });
    const mid_d = tstr.digestOf(mid);
    const root = try kit.folder(a, 0o755, &.{
        .{ .dir = .{ .name = "sub", .digest = mid_d } },
        .{ .file = .{ .name = "top", .mode = 0o644, .bytes = "T" } },
    });
    return .{
        .leaf = leaf,
        .mid = mid,
        .root = root,
        .leaf_d = leaf_d,
        .mid_d = mid_d,
        .root_d = tstr.digestOf(root),
        .bad = kit.sha("bad folder"),
        .short = kit.sha("short folder"),
        .lost = kit.sha("lost folder"),
    };
}

fn putAt(s: ObjectStore, digest: tstr.Digest, bytes: []const u8) !void {
    const key = tstr.keyOf(digest);
    try s.put_create_only(&key, bytes);
}

fn stock(s: ObjectStore, l: Layout) !void {
    try putAt(s, tstr.digestOf(l.leaf), l.leaf);
    try putAt(s, l.mid_d, l.mid);
    try putAt(s, l.root_d, l.root);
    try putAt(s, l.bad, damaged);
    try putAt(s, l.short, truncated);
}

/// What the target and its dependencies gave.
const Ctx = struct {
    actions: []const record.Record,
    done: []const ?[]const ac.Output,
    deps: []const []const ac.Output,
};

fn fileOut(path: []const u8, mode: tstr.Mode, bytes: []const u8) ac.Output {
    return .{ .path = path, .what = .{ .file = .{ .mode = mode, .blob = kit.blobOf(bytes) } } };
}

fn dirOut(path: []const u8, d: tstr.Digest) ac.Output {
    return .{ .path = path, .what = .{ .directory = d } };
}

/// Action 0 gave the directory `out/d` (the layout's root), `out/bad`, `out/short` and `out/lost` (directories whose records are damaged,
/// cut short and missing), the file `out/f` (mode 0755, "F") and the link `out/l` to `target`. Action 1 declares `out/hole` and gave
/// nothing. The dependencies gave the files `dep/a.o` and `dep/b.o` ("A", "B") and the directory `dep/d` (the layout's root).
fn context(a: Allocator, l: Layout) !Ctx {
    const actions = try a.dupe(record.Record, &.{
        try kit.runRecord(a, "c", null, &.{"x"}, 0, &.{
            kit.out("out/d", .directory), kit.out("out/bad", .directory), kit.out("out/short", .directory),
            kit.out("out/lost", .directory), kit.out("out/f", .file),     kit.out("out/l", .file),
        }),
        try writer(a, "out/hole", &.{}),
    });
    const gave = try a.dupe(ac.Output, &.{
        dirOut("out/d", l.root_d),
        dirOut("out/bad", l.bad),
        dirOut("out/short", l.short),
        dirOut("out/lost", l.lost),
        fileOut("out/f", 0o755, "F"),
        .{ .path = "out/l", .what = .{ .symlink = "target" } },
    });
    const done = try a.alloc(?[]const ac.Output, 2);
    done[0] = gave;
    done[1] = &.{};
    const deps = try a.alloc([]const ac.Output, 2);
    deps[0] = try a.dupe(ac.Output, &.{ fileOut("dep/a.o", 0o644, "A"), dirOut("dep/d", l.root_d) });
    deps[1] = try a.dupe(ac.Output, &.{fileOut("dep/b.o", 0o644, "B")});
    return .{ .actions = actions, .done = done, .deps = deps };
}

fn resolveWith(a: Allocator, w: *World, s: ObjectStore, c: Ctx, ins: []const record.Input, refusal: *action_inputs.Refusal) anyerror![]const executor.Input {
    var r = try kit.runRecord(a, "c", null, &.{"x"}, 0, &.{kit.out("o", .file)});
    r.inputs = ins;
    return action_inputs.resolve(a, .{
        .tree = w.odd.asTree(),
        .resolver = &w.resolver,
        .store = s,
        .actions = c.actions,
        .done = c.done,
        .deps = c.deps,
    }, r, refusal);
}

/// A world over `nodes` with the layout's folder records stored.
const Fx = struct {
    a: Allocator,
    w: *World,
    m: *kit.MemStore,
    l: Layout,
    c: Ctx,

    fn init(a: Allocator, nodes: []const Node) !*Fx {
        const f = try a.create(Fx);
        f.a = a;
        f.w = try World.init(a, nodes);
        f.m = try a.create(kit.MemStore);
        f.m.* = .{ .a = a };
        f.l = try layout(a);
        try stock(f.m.store(), f.l);
        f.c = try context(a, f.l);
        return f;
    }

    fn all(f: *Fx, ins: []const record.Input) ![]const executor.Input {
        var refusal: action_inputs.Refusal = .{};
        return resolveWith(f.a, f.w, f.m.store(), f.c, ins, &refusal);
    }

    fn one(f: *Fx, in: record.Input) !executor.Input {
        const got = try f.all(&.{in});
        try t.expectEqual(@as(usize, 1), got.len);
        return got[0];
    }

    fn refused(f: *Fx, in: record.Input, want: []const u8) !void {
        var refusal: action_inputs.Refusal = .{};
        try t.expectError(error.InputRefused, resolveWith(f.a, f.w, f.m.store(), f.c, &.{in}, &refusal));
        try t.expectEqualStrings(want, refusal.message);
    }

    fn stored(f: *Fx, digest: tstr.Digest) ?[]const u8 {
        const key = tstr.keyOf(digest);
        return f.m.objects.get(&key);
    }

    fn blobStored(f: *Fx, bytes: []const u8) ?[]const u8 {
        const key = ac.blobKey(kit.sha(bytes));
        return f.m.objects.get(&key);
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Sources.

test "action inputs: a source file is read from the tree, stored as a blob, and given mode 0644, in its cell's path (defect: the cell's root left out of the path, or the bytes not stored)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{
        .{ .path = "p/a.c", .bytes = "int a;\n" },
        .{ .path = "vendor/lib/x.c", .bytes = "x" },
    });
    const got = try fx.one(srcIn("root", "p/a.c"));
    try t.expectEqualDeep(executor.Input{ .path = "p/a.c", .mode = 0o644, .what = .{ .file = kit.blobOf("int a;\n") } }, got);
    try t.expectEqualStrings("int a;\n", fx.blobStored("int a;\n").?);

    const lib = try fx.one(srcIn("lib", "x.c"));
    try t.expectEqualDeep(executor.Input{ .path = "vendor/lib/x.c", .mode = 0o644, .what = .{ .file = kit.blobOf("x") } }, lib);
    try t.expectEqualStrings("x", fx.blobStored("x").?);
}

test "action inputs: an empty source file is the empty blob and writes nothing to the store (defect: an object stored for no bytes)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{.{ .path = "e", .bytes = "" }});
    const calls = fx.m.calls;
    const got = try fx.one(srcIn("root", "e"));
    try t.expectEqualDeep(executor.Input{ .path = "e", .mode = 0o644, .what = .{ .file = ac.Blob.empty } }, got);
    try t.expectEqual(calls, fx.m.calls);
}

test "action inputs: a source directory is given as the digest of its folder record, its folder records and blobs stored (defect: a digest that is not the record's, or a record not stored)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{
        .{ .path = "d/a.txt", .bytes = "A" },
        .{ .path = "d/sub/b.txt", .bytes = "B" },
    });
    const sub = try kit.folder(a, 0o755, &.{.{ .file = .{ .name = "b.txt", .mode = 0o644, .bytes = "B" } }});
    const sub_d = tstr.digestOf(sub);
    const root = try kit.folder(a, 0o755, &.{
        .{ .file = .{ .name = "a.txt", .mode = 0o644, .bytes = "A" } },
        .{ .dir = .{ .name = "sub", .digest = sub_d } },
    });
    const root_d = tstr.digestOf(root);
    const got = try fx.one(srcIn("root", "d"));
    try t.expectEqualDeep(executor.Input{ .path = "d", .mode = 0o755, .what = .{ .directory = root_d } }, got);
    try t.expectEqualSlices(u8, root, fx.stored(root_d).?);
    try t.expectEqualSlices(u8, sub, fx.stored(sub_d).?);
    try t.expectEqualStrings("A", fx.blobStored("A").?);
    try t.expectEqualStrings("B", fx.blobStored("B").?);
}

test "action inputs: the directory at a cell's root is read whole, its entries at their bare names (defect: a slash put before the names of the root)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{.{ .path = "x.txt", .bytes = "X" }});
    const root = try kit.folder(a, 0o755, &.{.{ .file = .{ .name = "x.txt", .mode = 0o644, .bytes = "X" } }});
    const got = try fx.one(srcIn("root", ""));
    try t.expectEqualDeep(executor.Input{ .path = "", .mode = 0o755, .what = .{ .directory = tstr.digestOf(root) } }, got);
    try t.expectEqualStrings("X", fx.blobStored("X").?);
}

test "action inputs: a directory read twice is stored once and the second read is no error (defect: an existing record taken for a failure)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{.{ .path = "d/a", .bytes = "A" }});
    const got = try fx.all(&.{ srcIn("root", "d"), srcIn("root", "d") });
    try t.expectEqual(@as(usize, 2), got.len);
    try t.expectEqualDeep(got[0], got[1]);
}

test "action inputs: a source that is a link, in the tree or in a directory, or a device, is refused with its path (defect: a link followed or read as a file)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{
        .{ .path = "l", .link = "target" },
        .{ .path = "d/f", .bytes = "f" },
        .{ .path = "d/l", .link = "f" },
        .{ .path = "e/f", .bytes = "f" },
        .{ .path = "e/dev", .bytes = "" },
    });
    try fx.refused(srcIn("root", "l"), "`l` is a symlink" ++ tail);
    try fx.refused(srcIn("root", "d"), "`d/l` is a symlink" ++ tail);
    fx.w.odd.device = "e/dev";
    try fx.refused(srcIn("root", "e"), "`e/dev` is a special file" ++ tail);
    try fx.refused(srcIn("root", "e/dev"), "`e/dev` is a special file" ++ tail);
}

test "action inputs: a source in a cell RULES.toml does not declare is refused naming the cells there are (defect: the unknown cell read as the root cell)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{});
    try fx.refused(srcIn("nope", "x"), "`nope//x`: unknown cell name: `nope`. known cell names are `lib, root`");
}

test "action inputs: a tree that cannot answer refuses the input, naming its path and the tree's message (defect: a tree failure dropped or reported as a missing input)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{
        .{ .path = "f", .bytes = "f" },
        .{ .path = "d/sub/g", .bytes = "g" },
    });
    try fx.refused(srcIn("root", "gone"), "`gone`: `gone` does not exist in the tree");
    try fx.refused(srcIn("root", "../out"), "`../out`: `../out` has a `..` part; a path of the tree never leaves the directory it names");
    fx.w.odd.unreadable = "f";
    try fx.refused(srcIn("root", "f"), "`f`: `f` could not be read");
    fx.w.odd.unreadable = "d/sub/g";
    try fx.refused(srcIn("root", "d"), "`d/sub/g`: `d/sub/g` could not be read");
    fx.w.odd.unreadable = null;
    fx.w.odd.unlistable = "d";
    try fx.refused(srcIn("root", "d"), "`d`: `d` could not be listed");
    fx.w.odd.unlistable = "d/sub";
    try fx.refused(srcIn("root", "d"), "`d/sub`: `d/sub` could not be listed");
}

test "action inputs: a directory with an entry name a folder record cannot hold is refused with that entry's path (defect: a record written with a name it cannot read back)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{
        .{ .path = "d/a", .bytes = "1" },
        .{ .path = "d/\xff", .bytes = "2" },
    });
    try fx.refused(srcIn("root", "d"), "`d/\xff` cannot be stored: a name a folder record does not hold");
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Outputs.

test "action inputs: an output of this target is given as its action's result says, a file with its mode, a directory 0755, a link 0777 (defect: the mode of the output's kind mixed up)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{});
    try t.expectEqualDeep(
        executor.Input{ .path = "out/f", .mode = 0o755, .what = .{ .file = kit.blobOf("F") } },
        try fx.one(outIn("out/f", null)),
    );
    try t.expectEqualDeep(
        executor.Input{ .path = "out/d", .mode = 0o755, .what = .{ .directory = fx.l.root_d } },
        try fx.one(outIn("out/d", null)),
    );
    try t.expectEqualDeep(
        executor.Input{ .path = "out/l", .mode = 0o777, .what = .{ .symlink = "target" } },
        try fx.one(outIn("out/l", null)),
    );
}

test "action inputs: an output of a dependency is the output of that name in its result record, whichever dependency gave it (defect: only the first dependency searched)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{});
    try t.expectEqualDeep(
        executor.Input{ .path = "dep/a.o", .mode = 0o644, .what = .{ .file = kit.blobOf("A") } },
        try fx.one(outIn("dep/a.o", null)),
    );
    try t.expectEqualDeep(
        executor.Input{ .path = "dep/b.o", .mode = 0o644, .what = .{ .file = kit.blobOf("B") } },
        try fx.one(outIn("dep/b.o", null)),
    );
}

test "action inputs: an output that is nowhere is refused, also one an action declares and its result lacks (defect: a missing output given as an empty file)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{});
    try fx.refused(outIn("nowhere/x", null), "`nowhere/x` is an output of neither this target nor its dependencies' results");
    try fx.refused(outIn("out/hole", null), "`out/hole` is an output of neither this target nor its dependencies' results");
    try fx.refused(outIn("out/d/top", "out/zz"), "`out/zz` is an output of neither this target nor its dependencies' results");
}

test "action inputs: an input of a dynamic step's output is refused, as it has not run (defect: a dynamic input resolved to an empty file)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{});
    try fx.refused(dynIn("dyn/x"), "`dyn/x` is the output of a dynamic step, which has not run");
}

test "action inputs: one executor input is made for each input of the record, in the record's order (defect: inputs sorted or merged)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{.{ .path = "p/a.c", .bytes = "int a;\n" }});
    const got = try fx.all(&.{ outIn("dep/b.o", null), srcIn("root", "p/a.c"), outIn("out/f", null) });
    try t.expectEqual(@as(usize, 3), got.len);
    try t.expectEqualStrings("dep/b.o", got[0].path);
    try t.expectEqualStrings("p/a.c", got[1].path);
    try t.expectEqualStrings("out/f", got[2].path);
    const none = try fx.all(&.{});
    try t.expectEqual(@as(usize, 0), none.len);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// A path below a directory output.

test "action inputs: a path below a directory output is the entry at that path read from the folder records, a file with its record's mode and size, a link 0777, a directory by its digest (defect: the entry of the wrong depth, or its mode taken from the directory)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{});
    try t.expectEqualDeep(
        executor.Input{ .path = "out/d/top", .mode = 0o644, .what = .{ .file = kit.blobOf("T") } },
        try fx.one(outIn("out/d/top", "out/d")),
    );
    try t.expectEqualDeep(
        executor.Input{ .path = "out/d/sub/deep/g", .mode = 0o755, .what = .{ .file = kit.blobOf("G") } },
        try fx.one(outIn("out/d/sub/deep/g", "out/d")),
    );
    try t.expectEqualDeep(
        executor.Input{ .path = "out/d/sub/f", .mode = 0o644, .what = .{ .file = kit.blobOf("F") } },
        try fx.one(outIn("out/d/sub/f", "out/d")),
    );
    try t.expectEqualDeep(
        executor.Input{ .path = "out/d/sub/ln", .mode = 0o777, .what = .{ .symlink = "f" } },
        try fx.one(outIn("out/d/sub/ln", "out/d")),
    );
    try t.expectEqualDeep(
        executor.Input{ .path = "out/d/sub", .mode = 0o755, .what = .{ .directory = fx.l.mid_d } },
        try fx.one(outIn("out/d/sub", "out/d")),
    );
    try t.expectEqualDeep(
        executor.Input{ .path = "out/d/sub/deep", .mode = 0o755, .what = .{ .directory = fx.l.leaf_d } },
        try fx.one(outIn("out/d/sub/deep", "out/d")),
    );
    // The directory of a dependency is read alike.
    try t.expectEqualDeep(
        executor.Input{ .path = "dep/d/sub/f", .mode = 0o644, .what = .{ .file = kit.blobOf("F") } },
        try fx.one(outIn("dep/d/sub/f", "dep/d")),
    );
}

test "action inputs: a path that is not in its directory, or is below a file or a link, is refused with its path (defect: a missing entry given as an empty input, or a path walked through a file)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{});
    try fx.refused(outIn("out/d/nothing", "out/d"), "`out/d/nothing` is not in its directory");
    try fx.refused(outIn("out/d/sub/zzz", "out/d"), "`out/d/sub/zzz` is not in its directory");
    try fx.refused(outIn("out/d/top/x", "out/d"), "`out/d/top/x` is below a file");
    try fx.refused(outIn("out/d/sub/ln/x", "out/d"), "`out/d/sub/ln/x` is below a link");
}

test "action inputs: a folder record the store lacks, at the top or deeper, is refused, and one that is damaged is refused with why (defect: a lost record given as an empty directory)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{});
    try fx.refused(outIn("out/lost/x", "out/lost"), "`out/lost/x`: the store lacks the folder record above it");
    try fx.refused(outIn("out/bad/x", "out/bad"), "`out/bad/x`: the folder record above it is not one (BadMagic)");
    try fx.refused(outIn("out/short/x", "out/short"), "`out/short/x`: the folder record above it is not one (Truncated)");

    const key = tstr.keyOf(fx.l.mid_d);
    fx.m.remove(&key);
    try t.expectEqualDeep(
        executor.Input{ .path = "out/d/top", .mode = 0o644, .what = .{ .file = kit.blobOf("T") } },
        try fx.one(outIn("out/d/top", "out/d")),
    );
    try fx.refused(outIn("out/d/sub/ln", "out/d"), "`out/d/sub/ln`: the store lacks the folder record above it");
}

test "action inputs: a path read below an output that is not a directory, or not below the tree it names, is refused (defect: a path outside its directory read from the directory's records)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const fx = try Fx.init(a, &.{});
    try fx.refused(outIn("out/f/x", "out/f"), "`out/f/x` is read below `out/f`, which is not a directory");
    try fx.refused(outIn("out/l/x", "out/l"), "`out/l/x` is read below `out/l`, which is not a directory");
    try fx.refused(outIn("out/e/x", "out/d"), "`out/e/x` is not below the directory `out/d`");
    try fx.refused(outIn("out/d", "out/d"), "`out/d` is not below the directory `out/d`");
    try fx.refused(outIn("out/d/", "out/d"), "`out/d/` is not below the directory `out/d`");
    try fx.refused(outIn("out/dx/top", "out/d"), "`out/dx/top` is not below the directory `out/d`");
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Sweeps.

const Scenario = struct {
    nodes: []const Node = &.{},
    unreadable: ?[]const u8 = null,
    unlistable: ?[]const u8 = null,
    device: ?[]const u8 = null,
    inputs: []const record.Input,
    /// The refusal's message; null when the inputs resolve.
    want: ?[]const u8 = null,
};

const scenarios = [_]Scenario{
    .{
        .nodes = &.{ .{ .path = "d/a", .bytes = "A" }, .{ .path = "d/sub/b", .bytes = "B" }, .{ .path = "d/e", .bytes = "" } },
        .inputs = &.{ srcIn("root", "d"), srcIn("root", "d"), srcIn("root", "d/a") },
    },
    .{
        .inputs = &.{ outIn("out/d/sub/deep/g", "out/d"), outIn("out/d/sub/ln", "out/d"), outIn("out/d/top", "out/d"), outIn("out/f", null), outIn("dep/b.o", null) },
    },
    .{ .inputs = &.{srcIn("nope", "x")}, .want = "`nope//x`: unknown cell name: `nope`. known cell names are `lib, root`" },
    .{
        .nodes = &.{ .{ .path = "d/f", .bytes = "f" }, .{ .path = "d/l", .link = "f" } },
        .inputs = &.{srcIn("root", "d")},
        .want = "`d/l` is a symlink" ++ tail,
    },
    .{
        .nodes = &.{ .{ .path = "d/f", .bytes = "f" }, .{ .path = "d/dev", .bytes = "" } },
        .device = "d/dev",
        .inputs = &.{srcIn("root", "d")},
        .want = "`d/dev` is a special file" ++ tail,
    },
    .{
        .nodes = &.{ .{ .path = "d/a", .bytes = "1" }, .{ .path = "d/\xff", .bytes = "2" } },
        .inputs = &.{srcIn("root", "d")},
        .want = "`d/\xff` cannot be stored: a name a folder record does not hold",
    },
    .{
        .nodes = &.{.{ .path = "f", .bytes = "f" }},
        .unreadable = "f",
        .inputs = &.{srcIn("root", "f")},
        .want = "`f`: `f` could not be read",
    },
    .{
        .nodes = &.{.{ .path = "d/f", .bytes = "f" }},
        .unlistable = "d",
        .inputs = &.{srcIn("root", "d")},
        .want = "`d`: `d` could not be listed",
    },
    .{ .inputs = &.{srcIn("root", "gone")}, .want = "`gone`: `gone` does not exist in the tree" },
    .{ .inputs = &.{outIn("nowhere/x", null)}, .want = "`nowhere/x` is an output of neither this target nor its dependencies' results" },
    .{ .inputs = &.{dynIn("dyn/x")}, .want = "`dyn/x` is the output of a dynamic step, which has not run" },
    .{ .inputs = &.{outIn("out/d/top/x", "out/d")}, .want = "`out/d/top/x` is below a file" },
    .{ .inputs = &.{outIn("out/d/sub/ln/x", "out/d")}, .want = "`out/d/sub/ln/x` is below a link" },
    .{ .inputs = &.{outIn("out/d/nothing", "out/d")}, .want = "`out/d/nothing` is not in its directory" },
    .{ .inputs = &.{outIn("out/f/x", "out/f")}, .want = "`out/f/x` is read below `out/f`, which is not a directory" },
    .{ .inputs = &.{outIn("out/e/x", "out/d")}, .want = "`out/e/x` is not below the directory `out/d`" },
    .{ .inputs = &.{outIn("out/lost/x", "out/lost")}, .want = "`out/lost/x`: the store lacks the folder record above it" },
    .{ .inputs = &.{outIn("out/bad/x", "out/bad")}, .want = "`out/bad/x`: the folder record above it is not one (BadMagic)" },
};

const Sweep = struct {
    scenario: Scenario,
    w: *World = undefined,
    ctx: Ctx = undefined,

    pub fn setup(c: *Sweep, a: Allocator, s: ObjectStore) !void {
        c.w = try World.init(a, c.scenario.nodes);
        c.w.odd.unreadable = c.scenario.unreadable;
        c.w.odd.unlistable = c.scenario.unlistable;
        c.w.odd.device = c.scenario.device;
        const l = try layout(a);
        try stock(s, l);
        c.ctx = try context(a, l);
    }

    pub fn run(c: *Sweep, a: Allocator, s: ObjectStore) !void {
        var refusal: action_inputs.Refusal = .{};
        const got = resolveWith(a, c.w, s, c.ctx, c.scenario.inputs, &refusal) catch |e| {
            if (e == error.InputRefused) if (c.scenario.want) |want| {
                try t.expectEqualStrings(want, refusal.message);
                return;
            };
            return e;
        };
        try t.expect(c.scenario.want == null);
        try t.expectEqual(c.scenario.inputs.len, got.len);
    }
};

test "action inputs: resolve, with every allocation failing in turn, gives OutOfMemory and then its result or its refusal (defect: an allocation failure taken for a refusal or swallowed)" {
    for (scenarios) |sc| {
        var sweep: Sweep = .{ .scenario = sc };
        try kit.everyAllocationFails(&sweep);
    }
}

test "action inputs: resolve, with every store call failing in turn, gives the store's error unchanged and then its result or its refusal (defect: a store error taken for a missing record)" {
    for (scenarios) |sc| {
        var sweep: Sweep = .{ .scenario = sc };
        try kit.everyStoreCallFails(&sweep);
    }
}
