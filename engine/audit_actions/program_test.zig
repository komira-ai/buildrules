//! The program (program.zig) over kit_test.zig's checkout written to a scratch directory: it opens the directories and reads the files its
//! arguments name, under the working directory it is given, and hands them to the command (command.zig, whose own tests hold its report);
//! here its output, the summary file it appends to, each refusal of a directory or file it cannot open by its exact words, and the exit
//! codes. The runs that succeed are also run with each allocation refused in turn (kit_test.zig's `sweepRuns`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const program = @import("program.zig");
const command = @import("command.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// The kit's checkout under `repo/` of a scratch directory, and beside it Buck2's listing of it, a sample of its two targets, Buck2's
/// uquery output for them and a page whose one row is of a target the listing does not hold.
fn scratch() !std.testing.TmpDir {
    var tmp = t.tmpDir(.{});
    errdefer tmp.cleanup();
    try tmp.dir.makePath("repo");
    var repo = try tmp.dir.openDir("repo", .{});
    defer repo.close();
    try repo.writeFile(.{ .sub_path = "RULES.toml", .data = kit.rules_src });
    for (kit.files) |f| {
        if (std.fs.path.dirname(f[0])) |d| try repo.makePath(d);
        try repo.writeFile(.{ .sub_path = f[0], .data = f[1] });
    }
    try tmp.dir.makePath("cell");
    for ([_][2][]const u8{
        .{ "l.txt", kit.listing_text },
        .{ "s.txt", "root//pkg:t\nroot//pkg:h\n" },
        .{ "k.json", "{\"root//pkg:t\": {\"buck.type\": \"cc\"}, \"root//pkg:h\": {\"buck.type\": \"hdr\"}}\n" },
        .{ "p.md", "|---|\n| argv | `root//pkg:f` | `$OUT(root//pkg:f)/f.o` | the daily run's |\n" },
    }) |f| try tmp.dir.writeFile(.{ .sub_path = f[0], .data = f[1] });
    return tmp;
}

const Run = struct { code: u8, out: []const u8, err: []const u8 };

/// Buffers of the two streams of `run`, which allocate nothing.
const Buffers = [2][1 << 14]u8;

/// The program over `dir` with `argv`, every allocation made from `a`, its sessions' too.
fn run(a: Allocator, b: *Buffers, dir: std.fs.Dir, argv: []const []const u8) Run {
    var out = std.Io.Writer.fixed(&b[0]);
    var err = std.Io.Writer.fixed(&b[1]);
    const code = program.run(.{ .gpa = a, .dir = dir, .out = &out, .err = &err, .sessions = a }, argv);
    return .{ .code = code, .out = out.buffered(), .err = err.buffered() };
}

/// A run with an allocation refused fails, exit 1: the program says `out of memory` or a file it could not read, or the engine's
/// analysis failed, which the command reports as such (command_test.zig's sweeps hold each).
fn refusedRun(r: Run) !void {
    try t.expectEqual(command.exit_fail, r.code);
}

const t_line =
    \\{"target":"root//pkg:t","category":"cc","identifier":"t.o","argv":"[cc, -c, -O2, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]","contents":null,"inputs":["$OUT(root//pkg:h)/h.h"],"outputs":["$OUT(root//pkg:t)/t.o"]}
    \\
;

const h_line =
    \\{"target":"root//pkg:h","category":"write","identifier":"h.h","argv":null,"contents":"#define H 1\n","inputs":[],"outputs":["$OUT(root//pkg:h)/h.h"]}
    \\
;

const equal_counts = "targets 2 (failed in both 0), actions 2/2 equal, differences 0 (listed 0, unlisted 0, stale 0)\n";

fn printsTargets(dir: std.fs.Dir, a: Allocator, refused: bool) !void {
    var b: Buffers = undefined;
    const r = run(a, &b, dir, &.{ "--repo", "repo", "root//pkg:t", "root//pkg:h" });
    if (refused) return refusedRun(r);
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(t_line ++ h_line, r.out);
    try t.expectEqual(command.exit_ok, r.code);
}

test "audit_actions program: each TARGET of the checkout on disk prints its canonical lines; a refused allocation fails the run" {
    var tmp = try scratch();
    defer tmp.cleanup();
    try kit.sweepRuns(tmp.dir, printsTargets);
}

/// The comparison's flags, each file beside the checkout in the scratch directory.
const compare_argv = [_][]const u8{ "--repo", "repo", "--against", "l.txt", "--listed", "p.md", "--sample", "s.txt", "--kinds", "k.json", "--summary", "sum.md", "--name", "owner/repo" };

fn compares(dir: std.fs.Dir, a: Allocator, refused: bool) !void {
    // What a step before this one wrote to the summary: the program appends after it.
    try dir.writeFile(.{ .sub_path = "sum.md", .data = "what a step before wrote\n" });
    var b: Buffers = undefined;
    const r = run(a, &b, dir, &compare_argv);
    if (refused) return refusedRun(r);
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(equal_counts, r.out);
    try t.expectEqual(command.exit_ok, r.code);
    var got: [1 << 12]u8 = undefined;
    try t.expectEqualStrings("what a step before wrote\n### The actions of owner/repo: the build engine's against Buck2's\n\n" ++ equal_counts ++ "\n", try dir.readFile("sum.md", &got));
}

test "audit_actions program: --against with the files its flags name compares, and --summary appends to its file under --name" {
    var tmp = try scratch();
    defer tmp.cleanup();
    try kit.sweepRuns(tmp.dir, compares);
}

fn refusesCell(dir: std.fs.Dir, a: Allocator, refused: bool) !void {
    var b: Buffers = undefined;
    const r = run(a, &b, dir, &(compare_argv ++ [_][]const u8{ "--cell-dir", "root=cell", "--cell-dir", "other=cell" }));
    if (refused) return refusedRun(r);
    try t.expectEqualStrings("audit-actions: --cell-dir names `root`, which is not an external cell of RULES.toml\n", r.err);
    try t.expectEqual(command.exit_fail, r.code);
}

test "audit_actions program: a --cell-dir whose directory opens, of a cell that is not an external one, is refused by the command, exit 1" {
    var tmp = try scratch();
    defer tmp.cleanup();
    try kit.sweepRuns(tmp.dir, refusesCell);
}

test "audit_actions program: --summary without --name names the repository by the --repo DIR as written" {
    var tmp = try scratch();
    defer tmp.cleanup();
    var b: Buffers = undefined;
    const r = run(t.allocator, &b, tmp.dir, &.{ "--repo", "repo", "--against", "l.txt", "--summary", "new.md" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(command.exit_ok, r.code);
    var got: [1 << 12]u8 = undefined;
    try t.expectEqualStrings("### The actions of repo: the build engine's against Buck2's\n\n" ++ equal_counts ++ "\n", try tmp.dir.readFile("new.md", &got));
}

test "audit_actions program: a directory it cannot open, a file it cannot read or a summary it cannot open is refused by name, exit 1" {
    var tmp = try scratch();
    defer tmp.cleanup();
    var b: Buffers = undefined;
    const cases = [_]struct { argv: []const []const u8, err: []const u8 }{
        .{ .argv = &.{ "--repo", "missing", "root//pkg:t" }, .err = "cannot open the directory missing: FileNotFound" },
        .{ .argv = &.{ "--repo", "repo", "--cell-dir", "ext=missing", "root//pkg:t" }, .err = "cannot open the directory missing: FileNotFound" },
        .{ .argv = &.{ "--repo", "repo", "--against", "missing.txt" }, .err = "cannot read missing.txt: FileNotFound" },
        .{ .argv = &.{ "--repo", "repo", "--against", "l.txt", "--listed", "missing.md" }, .err = "cannot read missing.md: FileNotFound" },
        .{ .argv = &.{ "--repo", "repo", "--against", "l.txt", "--summary", "nodir/s.md" }, .err = "cannot open nodir/s.md: FileNotFound" },
    };
    for (cases) |c| {
        const r = run(t.allocator, &b, tmp.dir, c.argv);
        try t.expectEqualStrings("", r.out);
        var want: [256]u8 = undefined;
        try t.expectEqualStrings(try std.fmt.bufPrint(&want, "audit-actions: {s}\n", .{c.err}), r.err);
        try t.expectEqual(command.exit_fail, r.code);
    }
}

test "audit_actions program: out of memory before anything is opened is said on the error stream, exit 1" {
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var tmp = try scratch();
    defer tmp.cleanup();
    var b: Buffers = undefined;
    const r = run(failing.allocator(), &b, tmp.dir, &.{"--bxl"});
    try t.expectEqualStrings("audit-actions: out of memory\n", r.err);
    try t.expectEqual(command.exit_fail, r.code);
}

test "audit_actions program: --bxl prints the script over the targets of the sample file it reads" {
    var tmp = try scratch();
    defer tmp.cleanup();
    var b: Buffers = undefined;
    const r = run(t.allocator, &b, tmp.dir, &.{ "--bxl", "--sample", "s.txt" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(command.exit_ok, r.code);
    try t.expect(std.mem.indexOf(u8, r.out, "TARGETS = [\n    (\"root//pkg:t\", None),\n    (\"root//pkg:h\", None),\n]\n") != null);
}

test "audit_actions program: an argument it does not take is a usage error naming it, then the usage, exit 2" {
    var tmp = try scratch();
    defer tmp.cleanup();
    var b: Buffers = undefined;
    const r = run(t.allocator, &b, tmp.dir, &.{"--x"});
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("audit-actions: unknown argument --x\n" ++ command.usage_text, r.err);
    try t.expectEqual(command.exit_usage, r.code);
}

test "audit_actions program: the machine it was built for is the one Buck2 names this test's host" {
    try t.expectEqual(.linux, program.this_machine.system);
    try t.expectEqual(.x86_64, program.this_machine.arch);
}
