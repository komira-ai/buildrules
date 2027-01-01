//! What the tests of `buildrules convert-config` share: a tree held in memory (engine/tree's `MemTree`) that fails the reads and listings
//! a test names, and a harness that runs the command over it.
//!
//! Every command line `run` is given is run more ways: with output streams that fail on every write (the exit code must not change,
//! as for every command of the CLI); with
//! the allocator failing at its first allocation, then its second, and so on until a run meets no failure, each run that meets one
//! ending 1 with `out of memory` and nothing on standard output; and the last of those, which must give what the first gave. A result
//! printed with exit 0 must load with the engine's reader of RULES.toml. `sweep` runs a function with the same failing allocations.
const std = @import("std");
const cc = @import("convert_config.zig");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// A tree over a `MemTree` that fails, with the class `unreadable`, the read of each path in `fail_read` and the listing of each in
/// `fail_list`.
pub const FailTree = struct {
    inner: tree.Tree,
    fail_read: []const []const u8 = &.{},
    fail_list: []const []const u8 = &.{},

    pub fn tree_(self: *FailTree) tree.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: tree.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    fn of(ptr: *anyopaque) *FailTree {
        return @ptrCast(@alignCast(ptr));
    }

    fn named(paths: []const []const u8, path: []const u8) bool {
        for (paths) |p| if (std.mem.eql(u8, p, path)) return true;
        return false;
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        const self = of(ptr);
        if (named(self.fail_read, path)) return tree.fail(a, failure, .unreadable, path, &.{ "`", path, "`: AccessDenied" });
        return self.inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        const self = of(ptr);
        if (named(self.fail_list, path)) return tree.fail(a, failure, .unreadable, path, &.{ "`", path, "`: AccessDenied" });
        return self.inner.list(a, path, failure);
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        return of(ptr).inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        return of(ptr).inner.digest(a, path, failure);
    }
};

pub const Run = struct { code: u8, out: []const u8, err: []const u8 };

pub const Harness = struct {
    ar: std.heap.ArenaAllocator,
    mem: tree.MemTree,
    fail: FailTree,

    /// A harness with an empty tree; `destroy` frees it.
    pub fn create() !*Harness {
        const h = try t.allocator.create(Harness);
        h.ar = .init(t.allocator);
        h.mem = try tree.MemTree.init(h.ar.allocator());
        h.fail = .{ .inner = h.mem.tree() };
        return h;
    }

    pub fn destroy(h: *Harness) void {
        h.ar.deinit();
        t.allocator.destroy(h);
    }

    pub fn a(h: *Harness) Allocator {
        return h.ar.allocator();
    }

    pub fn put(h: *Harness, path: []const u8, bytes: []const u8) !void {
        try h.mem.addFile(path, bytes);
    }

    fn once(h: *Harness, arena: Allocator, out: *std.Io.Writer, err: *std.Io.Writer, argv: []const []const u8) u8 {
        return cc.run(.{ .arena = arena, .dir = std.fs.cwd(), .out = out, .err = err, .tree = h.fail.tree_() }, argv);
    }

    /// Runs `argv` and returns what it gave; then the runs of the file comment.
    pub fn run(h: *Harness, argv: []const []const u8) !Run {
        var out = std.Io.Writer.Allocating.init(h.a());
        var err = std.Io.Writer.Allocating.init(h.a());
        const code = h.once(h.a(), &out.writer, &err.writer, argv);
        const r: Run = .{ .code = code, .out = out.written(), .err = err.written() };
        betweenRuns();
        if (r.code == cc.exit_ok and r.out.len > 0) {
            var refusal: rules_toml.Refusal = .{};
            _ = rules_toml.load(h.a(), "RULES.toml", r.out, &refusal) catch |e| {
                std.debug.print("the result does not load ({s}): {s}\n", .{ @errorName(e), refusal.message });
                return error.TestUnexpectedResult;
            };
        }
        {
            var fo = std.Io.Writer.failing;
            var fe = std.Io.Writer.failing;
            try t.expectEqual(r.code, h.once(h.a(), &fo, &fe, argv));
            betweenRuns();
        }
        var index: usize = 0;
        while (true) : (index += 1) {
            defer betweenRuns();
            var scratch = std.heap.ArenaAllocator.init(t.allocator);
            defer scratch.deinit();
            var failing = t.FailingAllocator.init(scratch.allocator(), .{ .fail_index = index });
            var o = std.Io.Writer.Allocating.init(scratch.allocator());
            var e = std.Io.Writer.Allocating.init(scratch.allocator());
            const got = h.once(failing.allocator(), &o.writer, &e.writer, argv);
            if (!failing.has_induced_failure) {
                try t.expectEqual(r.code, got);
                try t.expectEqualStrings(r.out, o.written());
                try t.expectEqualStrings(r.err, e.written());
                break;
            }
            if (got != cc.exit_fail or !std.mem.endsWith(u8, e.written(), "out of memory\n") or o.written().len != 0) {
                std.debug.print("allocation {d} failed: exit {d}, stderr:\n{s}\n", .{ index, got, e.written() });
                return error.TestUnexpectedResult;
            }
        }
        return r;
    }
};

/// `call` with the allocator `a` in front of `args`, after it has been run with the allocator failing at its first allocation, then its
/// second, and so on until a run meets no failure: each run that meets one must give `OutOfMemory`.
pub fn sweep(a: Allocator, comptime call: anytype, args: anytype) !Payload(@TypeOf(call)) {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer betweenRuns();
        var scratch = std.heap.ArenaAllocator.init(t.allocator);
        defer scratch.deinit();
        var failing = t.FailingAllocator.init(scratch.allocator(), .{ .fail_index = index });
        const got = @call(.auto, call, .{failing.allocator()} ++ args);
        if (!failing.has_induced_failure) break;
        try t.expectError(error.OutOfMemory, got);
    }
    return @call(.auto, call, .{a} ++ args);
}

fn Payload(comptime F: type) type {
    return @typeInfo(@typeInfo(F).@"fn".return_type.?).error_union.payload;
}

/// The coverage runner's step between the runs of a test (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`), so a block one
/// test runs 256 times does not read as one it never ran; nothing under zig's own test runner.
pub fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

pub fn contains(haystack: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, haystack, needle) != null;
}

/// The lines of `text` that start with `prefix`, joined by newlines.
pub fn linesWith(a: Allocator, text: []const u8, prefix: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| if (std.mem.startsWith(u8, l, prefix)) {
        try out.appendSlice(a, l);
        try out.append(a, '\n');
    };
    return out.items;
}
