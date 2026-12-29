//! What the tests of the module share: a checkout in memory (`Fixture`) whose RULES.toml declares the cells `root` (`.`) and `lib`
//! (`lib`), ignores `skip`, names `RULES` its build file (check-corpus reads `BUCK` all the same), and pins the external cell `ext` to the
//! tree of `ext_files`; its `defs.bzl` defines the rule `thing`; a writer that fails; a tree whose listing fails; and `sweep`, which runs a
//! test again with each allocation of it refused.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const t = std.testing;

/// The tree of the external cell, which the command is given with `--cell-dir` and no package of the checkout loads.
pub const ext_files = [_][2][]const u8{.{ "ext.bzl", "x = 1\n" }};

/// The rule `thing`, with a string `out`, a list `srcs` and a set `names`.
pub const defs_bzl =
    \\def _impl(ctx):
    \\    return []
    \\
    \\thing = rule(impl = _impl, attrs = {
    \\    "names": attrs.set(attrs.string(), default = []),
    \\    "out": attrs.string(default = ""),
    \\    "srcs": attrs.list(attrs.string(), default = []),
    \\})
    \\
;

/// The checkout most tests compare: the packages `root//` and `root//pkg` (BUCK files); `pkg/RULES`, `skip/BUCK` and `lib/BUCK` fail
/// when they are evaluated, and none is: the first is not a BUCK file, the second ignored, the third in another cell.
pub const files = [_][2][]const u8{
    .{ "BUCK", "load(\"//:defs.bzl\", \"thing\")\nthing(name = \"a\", out = \"x\", names = [\"b\", \"a\"], srcs = [\"2\", \"1\"])\n" },
    .{ "defs.bzl", defs_bzl },
    .{ "lib/BUCK", "fail(\"another cell\")\n" },
    .{ "pkg/BUCK", "load(\"//:defs.bzl\", \"thing\")\nthing(name = \"b\", out = read_config(\"sec\", \"key\", \"dflt\"))\n" },
    .{ "pkg/RULES", "fail(\"not a BUCK file\")\n" },
    .{ "skip/BUCK", "fail(\"ignored\")\n" },
};

pub const Fixture = struct {
    repo: tree.MemTree,
    ext: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    external: tree.ExternalTree,
    mounts: [1]tree.loader.Mount,

    /// The checkout of `repo_files` and the RULES.toml of the file comment.
    pub fn init(f: *Fixture, a: Allocator, repo_files: []const [2][]const u8) !void {
        f.ext = try tree.MemTree.init(a);
        for (ext_files) |x| try f.ext.addFile(x[0], x[1]);
        const text = try rulesText(a);
        f.repo = try tree.MemTree.init(a);
        try f.repo.addFile("RULES.toml", text);
        for (repo_files) |x| try f.repo.addFile(x[0], x[1]);
        var refusal: rules_toml.Refusal = .{};
        f.rules = try a.create(rules_toml.Rules);
        f.rules.* = try rules_toml.load(a, "RULES.toml", text, &refusal);
        f.rules.build_file_name = .BUCK;
        var lf: labels.Failure = .{};
        f.resolver = try a.create(labels.Resolver);
        f.resolver.* = try labels.Resolver.init(a, f.rules, &lf);
        f.external = tree.ExternalTree.init(a, f.ext.tree(), f.rules, &f.rules.external_cells[0]);
        f.mounts = .{.{ .cell = "ext", .tree = f.external.tree() }};
    }
};

/// The RULES.toml of the fixture.
pub fn rulesText(a: Allocator) ![]const u8 {
    var listed: [ext_files.len]rules_toml.TreeFile = undefined;
    for (ext_files, &listed) |x, *l| l.* = .{ .path = x[0], .sha256 = tree.sha256(x[1]) };
    const digest = std.fmt.bytesToHex(rules_toml.treeDigest(&listed), .lower);
    return std.fmt.allocPrint(a,
        \\ignore = ["skip"]
        \\build_file_name = "RULES"
        \\
        \\[cells]
        \\root = "."
        \\lib = "lib"
        \\
        \\[external_cells.ext]
        \\git = "https://github.com/example/ext.git"
        \\commit = "0123456789abcdef0123456789abcdef01234567"
        \\sha256 = "{s}"
        \\
    , .{&digest});
}

/// A writer whose every drain fails: what fits in `buffer` is accepted until it is flushed.
pub fn failingWriter(buffer: []u8) std.Io.Writer {
    return .{ .vtable = &failing_vtable, .buffer = buffer };
}

const failing_vtable: std.Io.Writer.VTable = .{ .drain = failDrain };

fn failDrain(_: *std.Io.Writer, _: []const []const u8, _: usize) std.Io.Writer.Error!usize {
    return error.WriteFailed;
}

/// A tree whose listing of a directory fails; every other call is its `inner`'s.
pub const ListFails = struct {
    inner: tree.Tree,

    pub fn asTree(self: *ListFails) tree.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: tree.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        const self: *ListFails = @ptrCast(@alignCast(ptr));
        return self.inner.read(a, path, failure);
    }

    fn list(_: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        return tree.fail(a, failure, .unreadable, path, &.{"the directory cannot be listed"});
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        const self: *ListFails = @ptrCast(@alignCast(ptr));
        return self.inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        const self: *ListFails = @ptrCast(@alignCast(ptr));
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
