//! The tests of local_graph.zig: a repository of three packages in memory is loaded and its graph read through the query commands
//! (engine/query's `command`), as the program reads it with no graph store; a tree RULES.toml does not describe, a package that fails to
//! evaluate and an allocation that fails each end the load with the reason.
const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const query = @import("query");
const local_graph = @import("local_graph.zig");
const t = std.testing;

const rules_text = "[cells]\nroot = \".\"\n";

const defs_bzl =
    \\node = rule(impl = len, attrs = {
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\})
    \\
;

const app_build =
    \\load("//rules:defs.bzl", "node")
    \\node(name = "app", deps = ["//lib:lib"], srcs = ["main.txt"])
    \\
;

const lib_build =
    \\load("//rules:defs.bzl", "node")
    \\node(name = "lib", srcs = ["lib.txt"])
    \\node(name = "extra", deps = [":lib"])
    \\
;

/// RULES.toml, a rule file, and packages `app` (which depends on `lib:lib`) and `lib` (`lib:lib` and `lib:extra`, which depends on it).
const repo = [_][2][]const u8{
    .{ "RULES.toml", rules_text },
    .{ "rules/defs.bzl", defs_bzl },
    .{ "app/RULES", app_build },
    .{ "app/main.txt", "main" },
    .{ "lib/RULES", lib_build },
    .{ "lib/lib.txt", "lib" },
};

fn memTree(a: Allocator, files: []const [2][]const u8) !*tree.MemTree {
    const m = try a.create(tree.MemTree);
    m.* = try tree.MemTree.init(a);
    for (files) |f| try m.addFile(f[0], f[1]);
    return m;
}

/// What a query command answered: its exit code, its output and its error stream.
const Answer = struct { code: u8, out: []const u8, err: []const u8 };

/// Runs command `verb` with `argv` and `--cell` the loaded graph's cell, over the graph and the tree it was loaded from.
fn ask(a: Allocator, loaded: local_graph.Loaded, files: tree.Tree, verb: []const u8, argv: []const []const u8) !Answer {
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const full = try std.mem.concat(a, []const u8, &.{ argv, &.{ "--cell", loaded.cell } });
    const code = query.command.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .store = loaded.store(), .tree = files }, verb, full);
    return .{ .code = code, .out = out.written(), .err = err.written() };
}

/// The lines of `text`, sorted and joined again: an answer whose order the test does not pin.
fn sortedLines(a: Allocator, text: []const u8) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| if (l.len > 0) try lines.append(a, l);
    std.mem.sort([]const u8, lines.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    return std.mem.join(a, "\n", lines.items);
}

/// Fails, printing `text`, unless it starts with `prefix`.
fn expectStartsWith(text: []const u8, prefix: []const u8) !void {
    if (std.mem.startsWith(u8, text, prefix)) return;
    std.debug.print("`{s}` does not start with `{s}`\n", .{ text, prefix });
    return error.TestUnexpectedResult;
}

fn loadRepo(a: Allocator, files: []const [2][]const u8) !struct { loaded: local_graph.Loaded, mem: *tree.MemTree } {
    const mem = try memTree(a, files);
    var why: []const u8 = "";
    const loaded = try local_graph.load(a, t.allocator, mem.tree(), &why);
    return .{ .loaded = loaded, .mem = mem };
}

test "local_graph: targets and rdeps read every package of the tree, though no pattern names the package of the dependent (defect: rdeps misses a target of a package nobody asked for)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try loadRepo(a, &repo);
    try t.expectEqualStrings("root", r.loaded.cell);

    const targets = try ask(a, r.loaded, r.mem.tree(), "targets", &.{"//..."});
    try t.expectEqual(@as(u8, 0), targets.code);
    try t.expectEqualStrings("", targets.err);
    try t.expectEqualStrings("root//app:app\nroot//lib:extra\nroot//lib:lib", try sortedLines(a, targets.out));

    // `lib:lib` is depended on by `app:app` (another package) and by `lib:extra`.
    const rdeps = try ask(a, r.loaded, r.mem.tree(), "rdeps", &.{"//lib:lib"});
    try t.expectEqual(@as(u8, 0), rdeps.code);
    try t.expectEqualStrings("root//app:app\nroot//lib:extra\nroot//lib:lib", try sortedLines(a, rdeps.out));

    const deps = try ask(a, r.loaded, r.mem.tree(), "deps", &.{"//app:app"});
    try t.expectEqual(@as(u8, 0), deps.code);
    try t.expectEqualStrings("root//app:app\nroot//lib:lib", try sortedLines(a, deps.out));
}

test "local_graph: a file is owned by the targets of its package that list it, and a file no target lists has no owner (defect: owners answers from a package that was not evaluated)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try loadRepo(a, &repo);
    const owned = try ask(a, r.loaded, r.mem.tree(), "owners", &.{"lib/lib.txt"});
    try t.expectEqual(@as(u8, 0), owned.code);
    try t.expectEqualStrings("root//lib:lib\n", owned.out);
    const loose = try ask(a, r.loaded, r.mem.tree(), "owners", &.{"app/other.txt"});
    try t.expectEqual(@as(u8, 0), loose.code);
    try t.expectEqualStrings("", loose.out);
}

test "local_graph: the targets an edit affects are the owners of the path and everything that depends on them, in waves (defect: affected stops at the package of the edited file)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try loadRepo(a, &repo);
    const edited = try ask(a, r.loaded, r.mem.tree(), "affected", &.{ "--paths", "lib/lib.txt" });
    try t.expectEqual(@as(u8, 0), edited.code);
    try t.expectEqualStrings("0 root//lib:lib root//rules/defs.bzl:node\n1 root//app:app root//rules/defs.bzl:node\n1 root//lib:extra root//rules/defs.bzl:node\n", edited.out);
    // A file the tree lacks marks every target of the package above it (`app:app`), and nothing depends on that.
    const deleted = try ask(a, r.loaded, r.mem.tree(), "affected", &.{ "--paths", "app/gone.txt" });
    try t.expectEqual(@as(u8, 0), deleted.code);
    try t.expectEqualStrings("0 root//app:app root//rules/defs.bzl:node\n", deleted.out);
}

test "local_graph: a package that fails to evaluate refuses the load with the evaluator's message (defect: the graph lacks the package and rdeps answers without its targets)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const mem = try memTree(a, &(repo ++ [_][2][]const u8{.{ "bad/RULES", "fail(\"boom\")\n" }}));
    var why: []const u8 = "";
    try t.expectError(error.Refused, local_graph.load(a, t.allocator, mem.tree(), &why));
    try expectStartsWith(why, "Error evaluating build file: ");
    if (std.mem.indexOf(u8, why, "boom") == null) {
        std.debug.print("`{s}` does not name the failure `boom`\n", .{why});
        return error.TestUnexpectedResult;
    }
}

test "local_graph: a directory RULES.toml ignores is not evaluated, so a package that would fail in it does not refuse the load (defect: an ignored directory's build file is evaluated)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const files = [_][2][]const u8{
        .{ "RULES.toml", "ignore = [\"gen\"]\n" ++ rules_text },
        .{ "rules/defs.bzl", defs_bzl },
        .{ "lib/RULES", lib_build },
        .{ "gen/RULES", "fail(\"generated\")\n" },
    };
    const r = try loadRepo(a, &files);
    const targets = try ask(a, r.loaded, r.mem.tree(), "targets", &.{"//..."});
    try t.expectEqual(@as(u8, 0), targets.code);
    try t.expectEqualStrings("root//lib:extra\nroot//lib:lib", try sortedLines(a, targets.out));
}

test "local_graph: a tree with no RULES.toml, an invalid one, and one with no root cell are refused with the reason (defect: a repository RULES.toml does not describe loads as an empty graph)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const cases = [_]struct { files: []const [2][]const u8, why: []const u8 }{
        .{ .files = &.{.{ "lib/RULES", lib_build }}, .why = "cannot read RULES.toml: " },
        .{ .files = &.{.{ "RULES.toml", "[cells\n" }}, .why = "" },
        .{ .files = &.{.{ "RULES.toml", "[cells]\nother = \"other\"\n" }}, .why = "No cell name for the root path, add an entry for `.`" },
    };
    for (cases) |c| {
        const mem = try memTree(a, c.files);
        var why: []const u8 = "";
        try t.expectError(error.Refused, local_graph.load(a, t.allocator, mem.tree(), &why));
        if (why.len == 0) {
            std.debug.print("the load was refused with no reason\n", .{});
            return error.TestUnexpectedResult;
        }
        try expectStartsWith(why, c.why);
    }
}

test "local_graph: a repository with no package is a graph with no target (defect: an empty repository is refused for a graph that has no rows)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try loadRepo(a, &.{.{ "RULES.toml", rules_text }});
    const targets = try ask(a, r.loaded, r.mem.tree(), "targets", &.{"//..."});
    try t.expectEqual(@as(u8, 0), targets.code);
    try t.expectEqualStrings("", targets.out);
}

// ---- allocation failures ----------------------------------------------------------------------------------------------------------------

/// The coverage runner's step between the runs of a sweep (a block's counter is one byte, which a sweep could bring round to zero);
/// nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

/// A hash of the return addresses of the calls on the stack.
fn stackHash() u64 {
    var h = std.hash.Wyhash.init(0);
    var it = std.debug.StackIterator.init(null, null);
    defer it.deinit();
    while (it.next()) |address| h.update(std.mem.asBytes(&address));
    return h.final();
}

/// An allocator over `under` that counts its allocations and refuses each from the `refuse_from`th on, and every resize and remap. With
/// `stacks`, it appends there a hash of the call stack of each allocation it makes.
const Refuser = struct {
    under: Allocator,
    refuse_from: ?usize = null,
    stacks: ?*std.ArrayList(u64) = null,
    stacks_a: Allocator = undefined,
    count: usize = 0,
    refused: bool = false,

    fn allocator(r: *Refuser) Allocator {
        return .{ .ptr = r, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        if (r.refuse_from) |from| if (r.count >= from) {
            r.refused = true;
            return null;
        };
        if (r.stacks) |s| s.append(r.stacks_a, stackHash()) catch return null;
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

/// One load of `files` with `a` for the result and for the sessions, which gives the graph of `repo` or fails.
fn loadOnce(files: tree.Tree, a: Allocator) !void {
    var why: []const u8 = "";
    const loaded = try local_graph.load(a, a, files, &why);
    try t.expectEqualStrings("root", loaded.cell);
    try t.expect(loaded.memory.objects.count() > 0);
}

test "local_graph: an allocation that fails ends the load in out of memory or in a refusal that is not a crash, and the load that fails none gives the graph (defect: an allocation failure is swallowed into a graph that lacks a package)" {
    var files_arena = std.heap.ArenaAllocator.init(t.allocator);
    defer files_arena.deinit();
    const mem = try memTree(files_arena.allocator(), &repo);
    var plan = std.heap.ArenaAllocator.init(t.allocator);
    defer plan.deinit();
    var stacks: std.ArrayList(u64) = .empty;
    {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .stacks = &stacks, .stacks_a = plan.allocator() };
        try loadOnce(mem.tree(), r.allocator());
    }
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    var refusals: usize = 0;
    for (stacks.items, 0..) |stack, i| {
        if ((try seen.getOrPut(plan.allocator(), stack)).found_existing) continue;
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .refuse_from = i };
        if (loadOnce(mem.tree(), r.allocator())) |_| {
            std.debug.print("the load gave a graph though the allocation from {d} on was refused\n", .{i});
            return error.TestUnexpectedResult;
        } else |e| switch (e) {
            error.OutOfMemory, error.Refused => refusals += 1,
            else => {
                std.debug.print("the allocation from {d} on was refused and the load ended in {s}\n", .{ i, @errorName(e) });
                return e;
            },
        }
        if (!r.refused) {
            std.debug.print("the load failed with no allocation refused (from {d} on)\n", .{i});
            return error.TestUnexpectedResult;
        }
    }
    try t.expect(refusals > 0);
}
