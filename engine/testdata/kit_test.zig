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

/// An allocator that fails its `i`-th allocation and refuses every resize (so a list that grows allocates, and that allocation can fail), over an arena of its own; each `allocator()` call moves to the next index. A test calls the code under
/// test with `allocator()` for i = 0, 1, ... until a call no longer fails for want of memory, so every allocation's failure is taken once.
pub const Failing = struct {
    arena: std.heap.ArenaAllocator,
    failing: std.testing.FailingAllocator,
    i: usize = 0,

    pub fn init() Failing {
        return .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .failing = undefined };
    }

    pub fn deinit(f: *Failing) void {
        f.arena.deinit();
    }

    /// The allocator failing at the current index, over a fresh arena.
    pub fn allocator(f: *Failing) Allocator {
        _ = f.arena.reset(.free_all);
        f.failing = std.testing.FailingAllocator.init(f.arena.allocator(), .{ .fail_index = f.i, .resize_fail_index = 0 });
        f.i += 1;
        return f.failing.allocator();
    }
};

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
