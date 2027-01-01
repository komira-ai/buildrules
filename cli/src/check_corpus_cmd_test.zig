//! check_corpus_cmd: `buildrules check-corpus` (check_corpus_cmd.zig) opens the directories and reads the files its arguments name and hands
//! them to the engine's command (engine/check_corpus/command.zig, whose own tests hold its report); here the command line is run on a
//! checkout in a scratch directory, and the summary file of `--summary` read back from it.

const std = @import("std");
const kit = @import("testkit.zig");
const check_corpus_cmd = @import("check_corpus_cmd.zig");
const t = std.testing;

const page = "| kind | node | attribute | Buck2 | engine | question |\n|---|---|---|---|---|---|\n";

/// A checkout of one package with no target, Buck2's output for it, the page of listed differences and a directory.
fn checkout(h: *kit.Harness) !void {
    try h.tmp.dir.makePath("repo/pkg");
    try h.tmp.dir.makePath("cell");
    try h.tmp.dir.writeFile(.{ .sub_path = "repo/RULES.toml", .data = "[cells]\nroot = \".\"\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "repo/pkg/BUCK", .data = "x = read_config(\"buildrules_re\", \"mode\", \"remote\")\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "q.json", .data = "{}\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "p.md", .data = page });
}

test "check_corpus_cmd: a checkout whose targets equal Buck2's output but that compares no node is refused with the counts, and exits 1" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json", "--listed", "p.md", "--config", "buildrules_re.mode=local" });
    try t.expectEqualStrings("buildrules: check-corpus: the run compared no node (packages 1, nodes 0, differences 0): Buck2's output names no target; give --allow-empty when the checkout is meant to have none\n", r.err);
    try t.expectEqualStrings("packages 1, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)\n", r.out);
    try t.expectEqual(@as(u8, 1), r.code);
}

test "check_corpus_cmd: --allow-empty is handed to the command: a checkout meant to have no target gives the counts and exits 0" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json", "--listed", "p.md", "--config", "buildrules_re.mode=local", "--allow-empty" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings("packages 1, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)\n", r.out);
    try t.expectEqual(@as(u8, 0), r.code);
}

test "check_corpus_cmd: a target of Buck2's output the checkout lacks is an unlisted difference, and exits 1" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    try h.tmp.dir.writeFile(.{ .sub_path = "q.json", .data = "{\"root//pkg:a\": {}}\n" });
    const r = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json" });
    try t.expectEqualStrings("unlisted: | missing node | `root//pkg:a` |  | `present` | `absent` |\npackages 1, nodes 1, differences 1 (listed 0, unlisted 1, stale 0)\n", r.out);
    try t.expectEqual(@as(u8, 1), r.code);
}

test "check_corpus_cmd: a --cell-dir is opened and handed to the command, which refuses a cell that is not external" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json", "--cell-dir", "root=cell" });
    try t.expectEqualStrings("buildrules: check-corpus: --cell-dir names `root`, which is not an external cell of RULES.toml\n", r.err);
    try t.expectEqual(@as(u8, 1), r.code);
}

test "check_corpus_cmd: a directory that cannot be opened or a file that cannot be read is refused by name" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const p = "buildrules: check-corpus: ";
    const repo = h.run(&.{ "check-corpus", "--repo", "missing", "--against", "q.json" });
    try t.expectEqualStrings(p ++ "cannot open the directory missing: FileNotFound\n", repo.err);
    try t.expectEqual(@as(u8, 1), repo.code);
    const cell = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json", "--cell-dir", "ext=missing" });
    try t.expectEqualStrings(p ++ "cannot open the directory missing: FileNotFound\n", cell.err);
    const against = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "missing.json" });
    try t.expectEqualStrings(p ++ "cannot read missing.json: FileNotFound\n", against.err);
    const listed = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json", "--listed", "missing.md" });
    try t.expectEqualStrings(p ++ "cannot read missing.md: FileNotFound\n", listed.err);
    try t.expectEqual(@as(u8, 1), listed.code);
}

test "check_corpus_cmd: --summary appends the summary to its file, naming the repository --name gives" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    try h.tmp.dir.writeFile(.{ .sub_path = "q.json", .data = "{\"root//pkg:a\": {}}\n" });
    try h.tmp.dir.writeFile(.{ .sub_path = "s.md", .data = "what a step before wrote\n" });
    const r = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json", "--summary", "s.md", "--name", "owner/repo" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("unlisted: | missing node | `root//pkg:a` |  | `present` | `absent` |\npackages 1, nodes 1, differences 1 (listed 0, unlisted 1, stale 0)\n", r.out);
    const got = try h.tmp.dir.readFileAlloc(t.allocator, "s.md", 1 << 20);
    defer t.allocator.free(got);
    try t.expectEqualStrings("what a step before wrote\n### Target nodes of `owner/repo`: the build engine against Buck2\n\n" ++
        "packages 1, nodes 1, differences 1 (listed 0, unlisted 1, stale 0)\n\n" ++
        "| repo | package | node | kind | attribute | Buck2 | engine | status |\n|---|---|---|---|---|---|---|---|\n" ++
        "| `owner/repo` | `root//pkg` | `root//pkg:a` | missing node |  | `present` | `absent` | unlisted |\n\n", got);
}

test "check_corpus_cmd: a summary file that does not exist is created, and without --name names the --repo directory" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    // The checkout has no target: --allow-empty lets the run that compares none pass.
    const r = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json", "--summary", "new.md", "--allow-empty" });
    try t.expectEqual(@as(u8, 0), r.code);
    const got = try h.tmp.dir.readFileAlloc(t.allocator, "new.md", 1 << 20);
    defer t.allocator.free(got);
    try t.expectEqualStrings("### Target nodes of `repo`: the build engine against Buck2\n\npackages 1, nodes 0, differences 0 (listed 0, unlisted 0, stale 0)\n\nNo differences.\n\n", got);
}

test "check_corpus_cmd: a summary file that cannot be opened is refused by name, and nothing is compared" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    const r = h.run(&.{ "check-corpus", "--repo", "repo", "--against", "q.json", "--summary", "nodir/s.md" });
    try t.expectEqualStrings("buildrules: check-corpus: cannot open nodir/s.md: FileNotFound\n", r.err);
    try t.expectEqualStrings("", r.out);
    try t.expectEqual(@as(u8, 1), r.code);
}

test "check_corpus_cmd: an argument the command does not take is a usage error, and exits 2" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = h.run(&.{ "check-corpus", "--repo", "repo", "-x" });
    try t.expectEqual(@as(u8, 2), r.code);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: check-corpus: unknown argument -x\nusage: buildrules check-corpus --repo DIR --against FILE"));
}

test "check_corpus_cmd: --help prints the command's usage" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const r = h.run(&.{ "check-corpus", "--help" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(std.mem.startsWith(u8, r.out, "usage: buildrules check-corpus --repo DIR --against FILE [--listed FILE] [--config SECTION.KEY=VALUE]... [--cell-dir CELL=DIR]... [--allow-empty]\n"));
}

/// An allocator over `under` that keeps the bytes it holds and the most it held at once.
const Peak = struct {
    under: std.mem.Allocator,
    live: usize = 0,
    most: usize = 0,

    fn allocator(p: *Peak) std.mem.Allocator {
        return .{ .ptr = p, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn grew(p: *Peak, from: usize, to: usize) void {
        p.live = p.live - from + to;
        p.most = @max(p.most, p.live);
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const p: *Peak = @ptrCast(@alignCast(ctx));
        const m = p.under.rawAlloc(len, alignment, ret) orelse return null;
        p.grew(0, len);
        return m;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) bool {
        const p: *Peak = @ptrCast(@alignCast(ctx));
        if (!p.under.rawResize(memory, alignment, len, ret)) return false;
        p.grew(memory.len, len);
        return true;
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, ret: usize) ?[*]u8 {
        const p: *Peak = @ptrCast(@alignCast(ctx));
        const m = p.under.rawRemap(memory, alignment, len, ret) orelse return null;
        p.grew(memory.len, len);
        return m;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const p: *Peak = @ptrCast(@alignCast(ctx));
        p.under.rawFree(memory, alignment, ret);
        p.grew(memory.len, 0);
    }
};

/// The most bytes `sessions` holds at once while the command runs over the checkout of `checkout` with `extra` more packages (none declares
/// a target, so the run says `--allow-empty`); every byte is given back by the end.
fn sessionsPeak(extra: usize) !usize {
    const h = try kit.Harness.create();
    defer h.destroy();
    try checkout(h);
    var path: [32]u8 = undefined;
    for (0..extra) |i| {
        const dir = try std.fmt.bufPrint(&path, "repo/more{d}", .{i});
        try h.tmp.dir.makePath(dir);
        var sub = try h.tmp.dir.openDir(dir, .{});
        defer sub.close();
        try sub.writeFile(.{ .sub_path = "BUCK", .data = "x = read_config(\"buildrules_re\", \"mode\", \"remote\")\n" });
    }
    var peak: Peak = .{ .under = t.allocator };
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    var err: std.Io.Writer.Allocating = .init(t.allocator);
    defer err.deinit();
    const code = check_corpus_cmd.run(.{ .gpa = t.allocator, .dir = h.tmp.dir, .out = &out.writer, .err = &err.writer, .sessions = peak.allocator() }, &.{ "--repo", "repo", "--against", "q.json", "--allow-empty" });
    try t.expectEqualStrings("", err.written());
    try t.expectEqual(@as(u8, 0), code);
    try t.expectEqual(@as(usize, 0), peak.live);
    return peak.most;
}

test "check_corpus_cmd: the packages are evaluated over an allocator that frees, so more packages hold no more at once" {
    // The program's context gives an arena, which would keep every package's evaluation to the end.
    const io: check_corpus_cmd.Io = .{ .gpa = t.allocator, .dir = std.fs.cwd(), .out = undefined, .err = undefined };
    try t.expectEqual(std.heap.smp_allocator.vtable, io.sessions.vtable);
    const few = try sessionsPeak(1);
    const many = try sessionsPeak(13);
    try t.expect(many < 2 * few);
}
