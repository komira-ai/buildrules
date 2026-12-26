//! What the tests of the harness share: trees in memory (`memTree`, `vendored`: files with a PINS.tsv pinning each), an engine that
//! answers as it is told and keeps what it was given (`Scripted`), the program's machine as a map of trees (`FakeSys`), a group run with
//! its report and refusal (`runGroup`), the staged data of the test target (`staged`), and the loop over allocation failures (`Failing`).

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const runner = @import("runner.zig");
const tree = runner.tree;
const engine = runner.engine;

/// A tree in memory holding `files` (path, bytes).
pub fn memTree(a: Allocator, files: []const [2][]const u8) !*tree.MemTree {
    const m = try a.create(tree.MemTree);
    m.* = try tree.MemTree.init(a);
    for (files) |f| try m.addFile(f[0], f[1]);
    return m;
}

/// The PINS.tsv row of the file `file` holding `bytes`.
pub fn pinRow(a: Allocator, file: []const u8, bytes: []const u8) ![]const u8 {
    const hex = std.fmt.bytesToHex(tree.sha256(bytes), .lower);
    return std.fmt.allocPrint(a, "{s}\ttest/fixture:{s}\t{s}\t{s}\t{d}\n", .{ file, file, "0" ** 40, &hex, bytes.len });
}

/// A vendored tree: `files`, and PINS.tsv pinning each of them.
pub fn vendored(a: Allocator, files: []const [2][]const u8) !*tree.MemTree {
    var pins: std.ArrayList(u8) = .empty;
    try pins.appendSlice(a, "# file\tupstream\tcommit\tsha256\tsize\n");
    for (files) |f| try pins.appendSlice(a, try pinRow(a, f[0], f[1]));
    const m = try memTree(a, files);
    try m.addFile("PINS.tsv", pins.items);
    return m;
}

/// The `.buckconfig` of most fixtures: the root cell `root` and Buck2's test build file name.
pub const buckconfig = "[cells]\n  root = .\n\n[buildfile]\n  name = TARGETS.fixture\n";

/// The files of the group `g` most tests run: one data directory `d`.
pub const group_files = [_][2][]const u8{
    .{ "g/d/.buckconfig", buckconfig },
    .{ "g/d/TARGETS.fixture", "print(\"print me\")\n" },
    .{ "g/d/golden/out.golden.txt", "# This file is " ++ "@" ++ "generated, regenerate by re-running test with `-- --env BUCK2_UPDATE_GOLDEN=1` appended to the test command\n\nprint me\n" },
};

/// The tables of a group: `cases` and `exclusions` are the rows after a header comment.
pub fn tablesTree(a: Allocator, cases: []const u8, exclusions: []const u8) !*tree.MemTree {
    return memTree(a, &.{
        .{ "cases.tsv", try std.mem.concat(a, u8, &.{ "# id\tdir\targv\tsetup\texit\tstream\tmatch\ttext\tsource\n", cases }) },
        .{ "exclusions.tsv", try std.mem.concat(a, u8, &.{ "# id\tsource\treason\twhy\n", exclusions }) },
    });
}

/// An engine that answers every command with `code`, `out` and `err` (`stored_out` for a command over the stored graph, when given), and
/// keeps how often it ran, the graph of each of its first runs, the last command, the RULES.toml and listing of the root of the last tree
/// it was given, and the bytes of the file `probe` of that tree (or why it could not be read).
pub const Scripted = struct {
    a: Allocator,
    code: u8 = 0,
    out: []const u8 = "",
    stored_out: ?[]const u8 = null,
    overs: [4]engine.Over = undefined,
    /// The sandbox of each of its first runs.
    sandboxes: [4]engine.Sandbox = undefined,
    /// When set, each build writes this as the one default output of `//:t`.
    output: ?runner.build.Output = null,
    err: []const u8 = "",
    probe: []const u8 = "RULES.toml",
    runs: usize = 0,
    args: []const []const u8 = &.{},
    rules_toml: []const u8 = "",
    root: []const tree.Entry = &.{},
    probed: []const u8 = "",
    probed_failure: []const u8 = "",

    pub fn engine_(s: *Scripted) engine.Engine {
        return .{ .ctx = s, .runFn = run };
    }

    fn run(ctx: *anyopaque, _: Allocator, repo: tree.Tree, command: engine.Command, out: *Writer, err: *Writer) u8 {
        const s: *Scripted = @ptrCast(@alignCast(ctx));
        if (s.runs < s.overs.len) {
            s.overs[s.runs] = command.over;
            s.sandboxes[s.runs] = command.sandbox;
        }
        if (s.output) |o| if (command.built) |b| {
            b.root = "root";
            b.made.append(b.a, .{ .label = "root//:t", .outputs = b.a.dupe(runner.build.Output, &.{o}) catch &.{} }) catch {};
        };
        s.runs += 1;
        s.args = command.args;
        var tf: tree.Failure = .{};
        s.rules_toml = repo.read(s.a, "RULES.toml", &tf) catch "";
        s.root = repo.list(s.a, "", &tf) catch &.{};
        s.probed = repo.read(s.a, s.probe, &tf) catch blk: {
            s.probed_failure = tf.message;
            break :blk "";
        };
        out.writeAll(if (command.over == .stored) s.stored_out orelse s.out else s.out) catch {};
        err.writeAll(s.err) catch {};
        return s.code;
    }
};

/// The program's machine: the trees it can open by path, and the file it wrote.
pub const FakeSys = struct {
    a: Allocator,
    paths: []const []const u8,
    trees: []const tree.Tree,
    fail_write: bool = false,
    /// What `linux` answers instead of an opener.
    linux_error: ?anyerror = null,
    written_path: []const u8 = "",
    written: []const u8 = "",
    /// What `linux` was given.
    toolbox: []const u8 = "",
    scratch: []const u8 = "",

    pub fn sys(f: *FakeSys) runner.Sys {
        return .{ .ctx = f, .openTree = openTree, .writeFile = writeFile, .linux = linux };
    }

    /// The fake sandbox stands in for the Linux one: a test of the runner judges a build twice without a kernel.
    fn linux(ctx: *anyopaque, _: Allocator, toolbox: []const u8, scratch: []const u8) anyerror!runner.build.Opener {
        const f: *FakeSys = @ptrCast(@alignCast(ctx));
        if (f.linux_error) |e| return e;
        f.toolbox = try f.a.dupe(u8, toolbox);
        f.scratch = try f.a.dupe(u8, scratch);
        return engine.fake_opener;
    }

    fn openTree(ctx: *anyopaque, _: Allocator, path: []const u8) anyerror!tree.Tree {
        const f: *FakeSys = @ptrCast(@alignCast(ctx));
        for (f.paths, f.trees) |p, tr| {
            if (std.mem.eql(u8, p, path)) return tr;
        }
        return error.FileNotFound;
    }

    fn writeFile(ctx: *anyopaque, path: []const u8, bytes: []const u8) anyerror!void {
        const f: *FakeSys = @ptrCast(@alignCast(ctx));
        if (f.fail_write) return error.AccessDenied;
        f.written_path = try f.a.dupe(u8, path);
        f.written = try f.a.dupe(u8, bytes);
    }
};

/// A group run: its summary (null when refused), its report and its refusal.
pub const Ran = struct { summary: ?runner.Summary, report: []const u8, refusal: []const u8 };

/// Runs the group `g` of `vendored_tree` with the tables of `tables_tree` on `eng`.
pub fn runGroup(a: Allocator, vendored_tree: tree.Tree, tables_tree: tree.Tree, eng: engine.Engine) !Ran {
    return runGroupWith(a, vendored_tree, tables_tree, eng, engine.fake_opener);
}

/// `runGroup` with `linux` opening the Linux sandbox of a build.
pub fn runGroupWith(a: Allocator, vendored_tree: tree.Tree, tables_tree: tree.Tree, eng: engine.Engine, linux: ?runner.build.Opener) !Ran {
    var report: Writer.Allocating = .init(a);
    var d: runner.tables.Diag = .{ .a = a };
    const o: runner.Options = .{ .gpa = t.allocator, .vendored = vendored_tree, .tables = tables_tree, .group = "g", .engine = eng, .linux = linux };
    const s = runner.run(a, o, &report.writer, &d) catch |e| switch (e) {
        error.Refused => return .{ .summary = null, .report = report.written(), .refusal = d.message },
        else => return e,
    };
    return .{ .summary = s, .report = report.written(), .refusal = "" };
}

/// An allocator for a sweep over every allocation's failure, over an arena of its own; each `allocator()` call starts the next run. A
/// run refuses one allocation and every one after it, and every resize (so a list that grows allocates, and that allocation can fail):
/// the first allocation, at or after the one the last run refused, made from a call stack no earlier run refused (as engine/job's
/// sweep does: the return addresses on the stack, by its frame pointers, hashed). A run that meets no new stack refuses nothing. A test
/// calls the code under test with `allocator()` until a call no longer fails for want of memory: each place an allocation is made from,
/// by each path, failed once, at the cost of one run each rather than one per allocation. Before each run the coverage counters of the
/// last are saturated (`saturateCounters`), so a block a sweep runs 256 times is not read as one that never ran.
pub const Failing = struct {
    arena: std.heap.ArenaAllocator,
    /// The stack hash of each allocation, by its index in a run, as far as a run has reached; the runs make the same allocations.
    stacks: std.ArrayList(u64) = .empty,
    /// The stacks some run refused.
    refused: std.AutoHashMapUnmanaged(u64, void) = .empty,
    /// The index this run's search for a stack to refuse starts at.
    from: usize = 0,
    /// The allocations this run made, and whether it refuses every one from now on.
    count: usize = 0,
    refusing: bool = false,
    /// The runs started.
    i: usize = 0,

    pub fn init() Failing {
        return .{ .arena = std.heap.ArenaAllocator.init(t.allocator) };
    }

    pub fn deinit(f: *Failing) void {
        f.stacks.deinit(t.allocator);
        f.refused.deinit(t.allocator);
        f.arena.deinit();
    }

    /// The allocator of the next run, over a fresh arena.
    pub fn allocator(f: *Failing) Allocator {
        saturateCounters();
        _ = f.arena.reset(.free_all);
        f.count = 0;
        f.refusing = false;
        f.i += 1;
        return .{ .ptr = f, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const f: *Failing = @ptrCast(@alignCast(ptr));
        if (f.refusing) return null;
        const k = f.count;
        f.count += 1;
        if (k == f.stacks.items.len) f.stacks.append(t.allocator, stackHash()) catch @panic("the sweep's own memory ran out");
        if (k >= f.from) {
            const got = f.refused.getOrPut(t.allocator, f.stacks.items[k]) catch @panic("the sweep's own memory ran out");
            if (!got.found_existing) {
                f.from = k + 1;
                f.refusing = true;
                return null;
            }
        }
        return f.arena.allocator().rawAlloc(len, alignment, ret);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const f: *Failing = @ptrCast(@alignCast(ptr));
        f.arena.allocator().rawFree(memory, alignment, ret);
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

/// A coverage build counts how often each block ran in one byte that wraps, so a block a sweep runs 256 times reads as one that did not
/// run. A counter that is not zero is set to one here, before each run of a sweep (as engine/job's kit does). In a build without the
/// counters this does nothing.
pub fn saturateCounters() void {
    @disableInstrumentation();
    if (!@import("builtin").fuzz) return;
    const cs = @extern([*]u8, .{ .name = "__start___sancov_cntrs", .linkage = .weak }) orelse return;
    const ce = @extern([*]u8, .{ .name = "__stop___sancov_cntrs", .linkage = .weak }) orelse return;
    for (cs[0 .. ce - cs]) |*b| {
        if (b.* != 0) b.* = 1;
    }
}

/// A tree that answers as `inner` but fails a read or a listing of the path `broken` (`unreadable`, "cannot be read").
pub const Broken = struct {
    inner: tree.Tree,
    broken: []const u8,

    pub fn tree_(b: *Broken) tree.Tree {
        return .{ .ptr = b, .vtable = &.{ .read = read, .list = list, .stat = stat, .digest = digest } };
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        const b: *Broken = @ptrCast(@alignCast(ptr));
        if (std.mem.eql(u8, path, b.broken)) return tree.fail(a, failure, .unreadable, path, &.{ path, " cannot be read" });
        return b.inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        const b: *Broken = @ptrCast(@alignCast(ptr));
        if (std.mem.eql(u8, path, b.broken)) return tree.fail(a, failure, .unreadable, path, &.{ path, " cannot be read" });
        return b.inner.list(a, path, failure);
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        const b: *Broken = @ptrCast(@alignCast(ptr));
        return b.inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        const b: *Broken = @ptrCast(@alignCast(ptr));
        return b.inner.digest(a, path, failure);
    }
};

/// A path of the test target's staged data (`data` of the zig_test): `name` under BUILDRULES_TEST_WORK.
pub fn staged(a: Allocator, name: []const u8) ![]const u8 {
    const work = std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK") catch {
        std.debug.print("the test target does not set BUILDRULES_TEST_WORK\n", .{});
        return error.TestEnvMissing;
    };
    return std.fs.path.join(a, &.{ work, name });
}
