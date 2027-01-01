//! `audit-actions` (command.zig) over kit_test.zig's checkout, against kit_test.zig's listing of Buck2 changed as each test says: the
//! canonical lines of the first form, the script of `--bxl`, the report of `--against` with its listed, unlisted and stale lines and its
//! counts, the summary, the sample and kinds checks, each usage error and each refusal by its exact words, and the exit codes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const command = @import("command.zig");
const tree = @import("tree");
const kit = @import("kit_test.zig");
const t = std.testing;

const Run = struct { code: u8, out: []const u8, err: []const u8, summary: []const u8 };

/// `audit-actions ARGV` over `repo`, each file a flag names read from `files` by its name (as the command line reads it from disk), and
/// the summary, when `--summary` is given, written to an allocating writer.
fn runArgs(a: Allocator, gpa: Allocator, repo: tree.Tree, argv: []const []const u8, files: []const [2][]const u8) !Run {
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    var sum: std.Io.Writer.Allocating = .init(a);
    const args = switch (try command.parse(a, argv)) {
        .usage => |why| return .{ .code = command.usage(&err.writer, why), .out = out.written(), .err = err.written(), .summary = "" },
        .args => |x| x,
    };
    const code = command.run(.{
        .gpa = gpa,
        .out = &out.writer,
        .err = &err.writer,
        .args = args,
        .repo = repo,
        .against = fileOf(files, args.against),
        .listed = fileOf(files, args.listed),
        .sample = fileOf(files, args.sample),
        .kinds = fileOf(files, args.kinds),
        .summary = if (args.summary != null) .{ .writer = &sum.writer, .name = args.name orelse args.repo } else null,
    });
    return .{ .code = code, .out = out.written(), .err = err.written(), .summary = sum.written() };
}

fn fileOf(files: []const [2][]const u8, name: ?[]const u8) ?command.File {
    const n = name orelse return null;
    for (files) |f| if (std.mem.eql(u8, f[0], n)) return .{ .name = n, .text = f[1] };
    return .{ .name = n, .text = "" };
}

/// Buffers of the three streams of `runFixed`.
const Buffers = [3][1 << 14]u8;

/// `runArgs` with every allocation made from `a`, the command's own too (`command.runIn`), and each stream written to its buffer of `b`,
/// which allocates nothing: a refused allocation fails the run with `error.OutOfMemory` and cannot drop a line of it unseen.
fn runFixed(a: Allocator, b: *Buffers, repo: tree.Tree, cells: []const command.CellTree, argv: []const []const u8, files: []const [2][]const u8) !Run {
    var out = std.Io.Writer.fixed(&b[0]);
    var err = std.Io.Writer.fixed(&b[1]);
    var sum = std.Io.Writer.fixed(&b[2]);
    const args = switch (try command.parse(a, argv)) {
        .usage => |why| return .{ .code = command.usage(&err, why), .out = out.buffered(), .err = err.buffered(), .summary = "" },
        .args => |x| x,
    };
    const code = try command.runIn(a, .{
        .gpa = a,
        .out = &out,
        .err = &err,
        .args = args,
        .repo = repo,
        .cells = cells,
        .against = fileOf(files, args.against),
        .listed = fileOf(files, args.listed),
        .sample = fileOf(files, args.sample),
        .kinds = fileOf(files, args.kinds),
        .summary = if (args.summary != null) .{ .writer = &sum, .name = args.name orelse args.repo } else null,
    });
    return .{ .code = code, .out = out.buffered(), .err = err.buffered(), .summary = sum.buffered() };
}

/// A run the command refuses before it analyses a target: its checkout (the kit's; with `rules`, the kit's files under that RULES.toml,
/// or, without `files`, that RULES.toml alone, none when it is empty), the external cell `ext` as a `--cell-dir` tree when `cell`, the
/// arguments and the files they name; and what the error stream holds after `buildrules: audit-actions: `, its whole line (then the usage,
/// when `usage`) or, with `prefix`, its start, and the exit code.
const Refusal = struct {
    rules: ?[]const u8 = null,
    files: bool = true,
    cell: bool = false,
    argv: []const []const u8,
    named: []const [2][]const u8 = &.{},
    err: []const u8,
    prefix: bool = false,
    usage: bool = false,
};

/// Runs `c` with `a` (kit_test.zig's `sweepRuns` refuses its allocations in turn): nothing on the output stream, the refusal on the error
/// stream, exit 1, or 2 for a usage error.
fn refuses(c: Refusal, a: Allocator, _: bool) !void {
    var b: Buffers = undefined;
    const repo = if (c.rules) |rules| blk: {
        const m = try a.create(tree.MemTree);
        m.* = try tree.MemTree.init(a);
        if (rules.len != 0) try m.addFile("RULES.toml", rules);
        if (c.files) for (kit.files) |f| try m.addFile(f[0], f[1]);
        break :blk m.tree();
    } else try kit.checkout(a, null);
    var ext = try tree.MemTree.init(a);
    const one = [_]command.CellTree{.{ .cell = "ext", .tree = ext.tree() }};
    const r = try runFixed(a, &b, repo, if (c.cell) &one else &.{}, c.argv, c.named);
    const want = try std.mem.concat(a, u8, &.{ "buildrules: audit-actions: ", c.err, if (c.prefix) "" else "\n", if (c.usage) command.usage_text else "" });
    try t.expectEqualStrings("", r.out);
    if (c.prefix) try t.expect(std.mem.startsWith(u8, r.err, want)) else try t.expectEqualStrings(want, r.err);
    try t.expectEqual(if (c.usage) command.exit_usage else command.exit_fail, r.code);
}

/// `runArgs` over the kit's checkout (its `pkg/BUCK` replaced by `pkg` when given), in an arena of the testing allocator.
fn runKit(a: Allocator, pkg: ?[]const u8, argv: []const []const u8, files: []const [2][]const u8) !Run {
    return runArgs(a, t.allocator, try kit.checkout(a, pkg), argv, files);
}

const equal_counts = "targets 2 (failed in both 0), actions 2/2 equal, differences 0 (listed 0, unlisted 0, stale 0)\n";

const t_line =
    \\{"target":"root//pkg:t","category":"cc","identifier":"t.o","argv":"[cc, -c, -O2, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]","contents":null,"inputs":["$OUT(root//pkg:h)/h.h"],"outputs":["$OUT(root//pkg:t)/t.o"]}
    \\
;

const h_line =
    \\{"target":"root//pkg:h","category":"write","identifier":"h.h","argv":null,"contents":"#define H 1\n","inputs":[],"outputs":["$OUT(root//pkg:h)/h.h"]}
    \\
;

test "audit_actions command: each TARGET's actions print one canonical line each, for the platform named or the one its detector gives" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runKit(a, null, &.{ "root//pkg:t", "root//pkg:h" }, &.{});
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(t_line ++ h_line, r.out);
    try t.expectEqual(command.exit_ok, r.code);
    const named = try runKit(a, null, &.{ "--platform", "linux", "--repo", ".", "//pkg:t" }, &.{});
    try t.expectEqualStrings(t_line, named.out);
    try t.expectEqual(command.exit_ok, named.code);
}

test "audit_actions command: a TARGET whose analysis fails gives its error's first line on the error stream, the others still print, exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runKit(a, null, &.{ "root//pkg:f", "root//pkg:h", "root//pkg:nope" }, &.{});
    try t.expectEqualStrings(h_line, r.out);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: audit-actions: root//pkg:f: root//pkg:f (root//cfg:linux#"));
    try t.expect(std.mem.indexOf(u8, r.err, "\nbuildrules: audit-actions: root//pkg:nope: Unknown target `nope` from package `root//pkg`.\n") != null);
    try t.expectEqual(@as(usize, 2), std.mem.count(u8, r.err, "\n"));
    try t.expectEqual(command.exit_fail, r.code);
}

test "audit_actions command: Buck2's paths and the engine's, spelled in their own layouts, are normalised to one and compare equal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runKit(a, null, &.{ "--against", "l.txt" }, &.{.{ "l.txt", kit.listing_text }});
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(equal_counts, r.out);
    try t.expectEqual(command.exit_ok, r.code);
}

test "audit_actions command: a target Buck2 configured as `<unspecified>` is analysed for the engine's default platform, not for that name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var text: []const u8 = kit.listing_text;
    while (std.mem.indexOf(u8, text, "(root//cfg:linux#0123456789abcdef)") != null) text = try kit.replaced(a, text, "(root//cfg:linux#0123456789abcdef)", "(<unspecified>)");
    const r = try runKit(a, null, &.{ "--against", "l.txt" }, &.{.{ "l.txt", text }});
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(equal_counts, r.out);
    try t.expectEqual(command.exit_ok, r.code);
}

test "audit_actions command: out of memory in the command's own arena is said on the error stream, exit 1" {
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const args = (try command.parse(a, &.{ "--bxl", "--sample", "s.txt" })).args;
    const code = command.run(.{ .gpa = failing.allocator(), .out = &out.writer, .err = &err.writer, .args = args, .repo = try kit.checkout(a, null), .sample = .{ .name = "s.txt", .text = sample_text } });
    try t.expectEqualStrings("buildrules: audit-actions: out of memory\n", err.written());
    try t.expectEqualStrings("", out.written());
    try t.expectEqual(command.exit_fail, code);
}

test "audit_actions command: a rule whose flags are in another order than Buck2's is an argv difference (defect: only the sets of words compared)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The engine's rule gives `-O2 -c`; Buck2 printed `-c -O2`: the same words, in another order.
    const pkg = try kit.replaced(a, kit.pkg_buck, "flags = [\"-c\", \"-O2\"]", "flags = [\"-O2\", \"-c\"]");
    const r = try runKit(a, pkg, &.{ "--against", "l.txt" }, &.{.{ "l.txt", kit.listing_text }});
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(
        \\unlisted: | argv | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` | Buck2 "[cc, -c, -O2, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]" | the engine "[cc, -O2, -c, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]" |
        \\targets 2 (failed in both 0), actions 1/2 equal, differences 1 (listed 0, unlisted 1, stale 0)
        \\
    , r.out);
    try t.expectEqual(command.exit_fail, r.code);
}

test "audit_actions command: a hidden input Buck2's action reads and the engine's does not is an inputs difference naming it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The engine's `t` reads no header: its command line is the same, and only the hidden input is missing.
    const pkg = try kit.replaced(a, kit.pkg_buck, ", deps = [\":h\"]", "");
    const r = try runKit(a, pkg, &.{ "--against", "l.txt" }, &.{.{ "l.txt", kit.listing_text }});
    try t.expectEqualStrings(
        \\unlisted: | inputs | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` | Buck2 "[\"$OUT(root//pkg:h)/h.h\"]" | the engine "[]" |
        \\targets 2 (failed in both 0), actions 1/2 equal, differences 1 (listed 0, unlisted 1, stale 0)
        \\
    , r.out);
    try t.expectEqual(command.exit_fail, r.code);
}

test "audit_actions command: a listed difference passes, a row that lists none is stale and fails, and the summary has a row for each" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pkg = try kit.replaced(a, kit.pkg_buck, "flags = [\"-c\", \"-O2\"]", "flags = [\"-O2\", \"-c\"]");
    const page =
        \\| field | target | action | reason |
        \\|---|---|---|---|
        \\| argv | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` | the flags of cc are in the order of the engine's rule |
        \\
    ;
    const listed_only = try runKit(a, pkg, &.{ "--against", "l.txt", "--listed", "p.md" }, &.{ .{ "l.txt", kit.listing_text }, .{ "p.md", page } });
    try t.expectEqualStrings(
        \\listed: | argv | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` | Buck2 "[cc, -c, -O2, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]" | the engine "[cc, -O2, -c, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]" |
        \\targets 2 (failed in both 0), actions 1/2 equal, differences 1 (listed 1, unlisted 0, stale 0)
        \\
    , listed_only.out);
    try t.expectEqual(command.exit_ok, listed_only.code);

    // The same page over the checkout whose flags are Buck2's: the row lists nothing.
    const stale = try runKit(a, null, &.{ "--against", "l.txt", "--listed", "p.md", "--summary", "s.md", "--name", "owner/repo" }, &.{ .{ "l.txt", kit.listing_text }, .{ "p.md", page } });
    try t.expectEqualStrings(
        \\stale: | argv | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` | the flags of cc are in the order of the engine's rule |
        \\targets 2 (failed in both 0), actions 2/2 equal, differences 0 (listed 0, unlisted 0, stale 1)
        \\
    , stale.out);
    try t.expectEqualStrings(
        \\### The actions of owner/repo: the build engine's against Buck2's
        \\
        \\targets 2 (failed in both 0), actions 2/2 equal, differences 0 (listed 0, unlisted 0, stale 1)
        \\
        \\| field | target | action | Buck2 | engine | status |
        \\|---|---|---|---|---|---|
        \\| argv | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` | | | stale: the flags of cc are in the order of the engine's rule |
        \\
        \\
    , stale.summary);
    try t.expectEqual(command.exit_fail, stale.code);

    const listed_summary = try runKit(a, pkg, &.{ "--against", "l.txt", "--listed", "p.md", "--summary", "s.md" }, &.{ .{ "l.txt", kit.listing_text }, .{ "p.md", page } });
    try t.expectEqualStrings(
        \\### The actions of .: the build engine's against Buck2's
        \\
        \\targets 2 (failed in both 0), actions 1/2 equal, differences 1 (listed 1, unlisted 0, stale 0)
        \\
        \\| field | target | action | Buck2 | engine | status |
        \\|---|---|---|---|---|---|
        \\| argv | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` | `[cc, -c, -O2, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]` | `[cc, -O2, -c, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]` | listed |
        \\
        \\
    , listed_summary.summary);
}

test "audit_actions command: an equal run's summary has the heading and the counts, and no table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runKit(a, null, &.{ "--against", "l.txt", "--summary", "s.md" }, &.{.{ "l.txt", kit.listing_text }});
    try t.expectEqualStrings("### The actions of .: the build engine's against Buck2's\n\n" ++ equal_counts ++ "\n", r.summary);
}

test "audit_actions command: a stale row of the field analysis names no action in the report or the summary" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const page = "|---|\n| analysis | `root//pkg:t` | | it fails in the engine |\n";
    const r = try runKit(a, null, &.{ "--against", "l.txt", "--listed", "p.md", "--summary", "s.md" }, &.{ .{ "l.txt", kit.listing_text }, .{ "p.md", page } });
    const counts = "targets 2 (failed in both 0), actions 2/2 equal, differences 0 (listed 0, unlisted 0, stale 1)";
    try t.expectEqualStrings("stale: | analysis | `root//pkg:t` | | it fails in the engine |\n" ++ counts ++ "\n", r.out);
    try t.expectEqualStrings("### The actions of .: the build engine's against Buck2's\n\n" ++ counts ++ "\n" ++
        "\n| field | target | action | Buck2 | engine | status |\n|---|---|---|---|---|---|\n| analysis | `root//pkg:t` |  | | | stale: it fails in the engine |\n\n", r.summary);
    try t.expectEqual(command.exit_fail, r.code);
}

test "audit_actions command: the platform of a configured label is its configuration's label; none without one, or for one of Buck2's own" {
    try t.expectEqualStrings("root//cfg:linux", command.platformOf("root//pkg:t (root//cfg:linux#0123456789abcdef)").?);
    try t.expectEqualStrings("root//cfg:linux", command.platformOf("root//pkg:t (root//cfg:linux)").?);
    try t.expectEqual(@as(?[]const u8, null), command.platformOf("root//pkg:t"));
    try t.expectEqual(@as(?[]const u8, null), command.platformOf("root//pkg:t (root//cfg:linux"));
    try t.expectEqual(@as(?[]const u8, null), command.platformOf("root//pkg:t (<unspecified>)"));
}

test "audit_actions command: a text of the summary longer than a cell shows is cut, and a backquote or `|` in one is fenced and escaped" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const long = "x" ** 400;
    const flags = try std.fmt.allocPrint(a, "flags = [\"-c\", \"-O2\", \"{s}\", \"a`b|c\"]", .{long});
    const pkg = try kit.replaced(a, kit.pkg_buck, "flags = [\"-c\", \"-O2\"]", flags);
    const r = try runKit(a, pkg, &.{ "--against", "l.txt", "--summary", "s.md" }, &.{.{ "l.txt", kit.listing_text }});
    const engine = try std.fmt.allocPrint(a, "[cc, -c, -O2, {s}, a`b|c, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]", .{long});
    const cell = try std.fmt.allocPrint(a, "| argv | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` | `[cc, -c, -O2, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]` | `{s}` | unlisted |\n", .{engine[0..300]});
    try t.expect(std.mem.indexOf(u8, r.summary, cell) != null);
    // The log has the whole text.
    try t.expect(std.mem.indexOf(u8, r.out, engine) != null);

    const fenced = try kit.replaced(a, kit.pkg_buck, "flags = [\"-c\", \"-O2\"]", "flags = [\"`-c\", \"-O2|\"]");
    const f = try runKit(a, fenced, &.{ "--against", "l.txt", "--summary", "s.md" }, &.{.{ "l.txt", kit.listing_text }});
    try t.expect(std.mem.indexOf(u8, f.summary, "| ``[cc, `-c, -O2\\|, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]`` | unlisted |\n") != null);
    const ticked = try kit.replaced(a, kit.listing_text, "[cc, -c, -O2,", "`[cc, -c, -O2,");
    const b = try runKit(a, null, &.{ "--against", "l.txt", "--summary", "s.md" }, &.{.{ "l.txt", try kit.replaced(a, ticked, "pkg/t.c]\"", "pkg/t.c]`\"") }});
    try t.expect(std.mem.indexOf(u8, b.summary, "| `` `[cc, -c, -O2, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]` `` | `[cc, -c, -O2, -o, $OUT(root//pkg:t)/t.o, pkg/t.c]` | unlisted |\n") != null);
}

test "audit_actions command: an analysis only one side failed is a difference; one both failed is counted and compares nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text = kit.listing_text ++
        \\target "root//pkg:f (root//cfg:linux#0123456789abcdef)"
        \\failed "Error running analysis for `root//pkg:f`"
        \\
    ;
    const both = try runKit(a, null, &.{ "--against", "l.txt" }, &.{.{ "l.txt", text }});
    try t.expectEqualStrings("targets 3 (failed in both 1), actions 2/2 equal, differences 0 (listed 0, unlisted 0, stale 0)\n", both.out);
    try t.expectEqual(command.exit_ok, both.code);

    // Buck2 failed `h`, which the engine analyses; the engine fails `f`, whose actions Buck2 listed (one, taken from `h`).
    const swapped = try kit.replaced(a, text, "target \"root//pkg:h (root//cfg:linux#0123456789abcdef)\"\naction 0", "target \"root//pkg:h (root//cfg:linux#0123456789abcdef)\"\nfailed \"boom\"\ntarget \"root//pkg:f (root//cfg:linux#0123456789abcdef)\"\naction 0");
    const one = try runKit(a, null, &.{ "--against", "l.txt" }, &.{.{ "l.txt", try kit.replaced(a, swapped, "target \"root//pkg:f (root//cfg:linux#0123456789abcdef)\"\nfailed \"Error running analysis for `root//pkg:f`\"\n", "") }});
    try t.expect(std.mem.startsWith(u8, one.out, "unlisted: | analysis | `root//pkg:h` | | Buck2 \"boom\" | the engine \"analysed\" |\nunlisted: | analysis | `root//pkg:f` | | Buck2 \"analysed\" | the engine \"root//pkg:f (root//cfg:linux#"));
    try t.expect(std.mem.endsWith(u8, one.out, "targets 3 (failed in both 0), actions 1/2 equal, differences 2 (listed 0, unlisted 2, stale 0)\n"));
    try t.expectEqual(command.exit_fail, one.code);
}

test "audit_actions command: an action only one side has, and each field of a pair that differs, is its own difference" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const extra = try kit.replaced(a, kit.listing_text, "output \"h.h\"\nend\n", "output \"h.h\"\nend\naction 1\nattr \"category\" \"copy\"\noutput \"a.a\"\nend\naction 2\nattr \"category\" \"write\"\nattr \"identifier\" \"z\"\nattr \"contents\" \"y\"\noutput \"h.h\"\noutput \"z.h\"\nend\n");
    // The engine's `h` has its write; Buck2's `h` has a copy the engine lacks, and a second action whose first output is also `h.h`.
    const moved = try kit.replaced(a, extra, "attr \"category\" \"write\"\nattr \"contents\" \"#define H 1\\n\"\nattr \"identifier\" \"h.h\"\nattr \"kind\" \"write\"\nowner \"root//pkg:h (root//cfg:linux#0123456789abcdef)\"\noutput \"h.h\"\nend\n", "attr \"category\" \"writer\"\nattr \"contents\" \"#define H 2\\n\"\nattr \"identifier\" \"g.h\"\nowner \"root//pkg:h (root//cfg:linux#0123456789abcdef)\"\noutput \"g.h\"\nend\n");
    const r = try runKit(a, null, &.{ "--against", "l.txt" }, &.{.{ "l.txt", moved }});
    try t.expectEqualStrings(
        \\unlisted: | action | `root//pkg:h` | `$OUT(root//pkg:h)/a.a` | Buck2 "copy" | the engine "none" |
        \\unlisted: | action | `root//pkg:h` | `$OUT(root//pkg:h)/g.h` | Buck2 "writer" | the engine "none" |
        \\unlisted: | identifier | `root//pkg:h` | `$OUT(root//pkg:h)/h.h` | Buck2 "z" | the engine "h.h" |
        \\unlisted: | contents | `root//pkg:h` | `$OUT(root//pkg:h)/h.h` | Buck2 "y" | the engine "#define H 1\n" |
        \\unlisted: | outputs | `root//pkg:h` | `$OUT(root//pkg:h)/h.h` | Buck2 "[\"$OUT(root//pkg:h)/z.h\"]" | the engine "[]" |
        \\targets 2 (failed in both 0), actions 1/4 equal, differences 5 (listed 0, unlisted 5, stale 0)
        \\
    , r.out);
    // Buck2 has no `h`: the engine's write is an action only the engine has.
    const gone = try kit.replaced(a, kit.listing_text, "owner \"root//pkg:h (root//cfg:linux#0123456789abcdef)\"\noutput \"h.h\"", "owner \"root//pkg:h (root//cfg:linux#0123456789abcdef)\"\noutput \"zz.h\"");
    const g = try runKit(a, null, &.{ "--against", "l.txt" }, &.{.{ "l.txt", gone }});
    try t.expectEqualStrings(
        \\unlisted: | action | `root//pkg:h` | `$OUT(root//pkg:h)/h.h` | Buck2 "none" | the engine "write" |
        \\unlisted: | action | `root//pkg:h` | `$OUT(root//pkg:h)/zz.h` | Buck2 "write" | the engine "none" |
        \\targets 2 (failed in both 0), actions 1/2 equal, differences 2 (listed 0, unlisted 2, stale 0)
        \\
    , g.out);
}

const sample_text =
    \\# The sample: one target of each rule kind.
    \\root//pkg:t
    \\
    \\  root//pkg:h   root//cfg:linux
    \\
;

/// Buck2's uquery output for the checkout: the kinds of its targets, `cc` twice.
const kinds_text =
    \\{"root//pkg:t": {"buck.type": "cc"}, "root//pkg:h": {"buck.type": "hdr"}, "root//pkg:f": {"buck.type": "failing"}, "root//pkg:u": {"buck.type": "cc"}}
;

test "audit_actions command: a rule kind the sample has no target of is a difference of the field `kind`, which the page may list" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = [_][2][]const u8{ .{ "l.txt", kit.listing_text }, .{ "s.txt", sample_text }, .{ "k.json", kinds_text } };
    const r = try runKit(a, null, &.{ "--against", "l.txt", "--sample", "s.txt", "--kinds", "k.json" }, &files);
    try t.expectEqualStrings(
        \\unlisted: | kind | `failing` | | Buck2 "a kind of the checkout" | the engine "no target of the sample" |
        \\targets 2 (failed in both 0), actions 2/2 equal, differences 1 (listed 0, unlisted 1, stale 0)
        \\
    , r.out);
    try t.expectEqual(command.exit_fail, r.code);
    const page = "| field | target | action | reason |\n|---|---|---|---|\n| kind | `failing` | | its one target fails to analyse, by design |\n";
    const l = try runKit(a, null, &.{ "--against", "l.txt", "--sample", "s.txt", "--kinds", "k.json", "--listed", "p.md" }, &(files ++ [_][2][]const u8{.{ "p.md", page }}));
    try t.expectEqual(command.exit_ok, l.code);
    // Without --kinds the sample is held to the listing alone, and the page's row of a kind lists nothing this run could find: not stale.
    const s = try runKit(a, null, &.{ "--against", "l.txt", "--sample", "s.txt" }, &files);
    try t.expectEqualStrings(equal_counts, s.out);
    const k = try runKit(a, null, &.{ "--against", "l.txt", "--sample", "s.txt", "--listed", "p.md" }, &(files ++ [_][2][]const u8{.{ "p.md", page }}));
    try t.expectEqualStrings(equal_counts, k.out);
    try t.expectEqual(command.exit_ok, k.code);
}

test "audit_actions command: a row of a target the listing does not hold is passed over, neither listed nor stale" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The daily run's row: of a target the sample's run does not compare.
    const page = "|---|\n| argv | `root//pkg:f` | `$OUT(root//pkg:f)/f.o` | the daily run's |\n| analysis | `root//other:o` | | the daily run's |\n";
    const r = try runKit(a, null, &.{ "--against", "l.txt", "--listed", "p.md", "--summary", "s.md" }, &.{ .{ "l.txt", kit.listing_text }, .{ "p.md", page } });
    try t.expectEqualStrings(equal_counts, r.out);
    try t.expectEqualStrings("### The actions of .: the build engine's against Buck2's\n\n" ++ equal_counts ++ "\n", r.summary);
    try t.expectEqual(command.exit_ok, r.code);
}

test "audit_actions command: a listing that is not of the sample's targets, a sample or uquery output it cannot read, is refused by name" {
    const cases = [_]struct { sample: []const u8, kinds: []const u8, listing: []const u8, err: []const u8 }{
        .{ .sample = "root//pkg:t\nroot//pkg:h\nroot//pkg:f\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "Buck2's listing has no target `root//pkg:f` of the sample: Buck2 leaves out a target incompatible with its platform, and the sample holds only targets it lists" },
        .{ .sample = "root//pkg:f\nroot//pkg:t\nroot//pkg:h\nroot//pkg:u\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "Buck2's listing has no target `root//pkg:f`, `root//pkg:u` of the sample: Buck2 leaves out a target incompatible with its platform, and the sample holds only targets it lists" },
        .{ .sample = "root//pkg:t\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "Buck2's listing has the target `root//pkg:h`, which is not in the sample" },
        .{ .sample = "root//pkg:h\n", .kinds = kinds_text, .listing = kit.listing_text ++ "target \"root//pkg:h (root//cfg:linux#0123456789abcdef)\"\n", .err = "Buck2's listing has the target `root//pkg:h` more than once" },
        .{ .sample = "root//pkg:t\nroot//pkg:t\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "s.txt:2: `root//pkg:t` is in the sample twice" },
        .{ .sample = "root//pkg:t extra\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "s.txt:1: a line of the sample is a label `cell//pkg:name`, then the label of a target platform or nothing, not `root//pkg:t extra`" },
        .{ .sample = "pkg:t\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "s.txt:1: a line of the sample is a label `cell//pkg:name`, then the label of a target platform or nothing, not `pkg:t`" },
        .{ .sample = "//pkg:t\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "s.txt:1: a line of the sample is a label `cell//pkg:name`, then the label of a target platform or nothing, not `//pkg:t`" },
        .{ .sample = "root:x//pkg\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "s.txt:1: a line of the sample is a label `cell//pkg:name`, then the label of a target platform or nothing, not `root:x//pkg`" },
        .{ .sample = "root//pkg:\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "s.txt:1: a line of the sample is a label `cell//pkg:name`, then the label of a target platform or nothing, not `root//pkg:`" },
        .{ .sample = "root//pkg:t root//cfg:linux more\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "s.txt:1: a line of the sample is a label `cell//pkg:name`, then the label of a target platform or nothing, not `root//pkg:t root//cfg:linux more`" },
        .{ .sample = "root//pkg:t linux\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "s.txt:1: a line of the sample is a label `cell//pkg:name`, then the label of a target platform or nothing, not `root//pkg:t linux`" },
        .{ .sample = "root//pkg:t root//cfg:linux\nroot//pkg:t\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "s.txt:2: `root//pkg:t` is in the sample twice" },
        .{ .sample = "root//pkg\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "s.txt:1: a line of the sample is a label `cell//pkg:name`, then the label of a target platform or nothing, not `root//pkg`" },
        .{ .sample = "# nothing\n", .kinds = kinds_text, .listing = kit.listing_text, .err = "s.txt: the sample names no target" },
        .{ .sample = sample_text, .kinds = "{", .listing = kit.listing_text, .err = "k.json: the uquery output is not JSON: UnexpectedEndOfInput" },
        .{ .sample = sample_text, .kinds = "[]", .listing = kit.listing_text, .err = "k.json: the uquery output is not an object of targets" },
        .{ .sample = sample_text, .kinds = "{\"root//pkg:t\": 1}", .listing = kit.listing_text, .err = "k.json: the target `root//pkg:t` has no `buck.type`" },
        .{ .sample = sample_text, .kinds = "{\"root//pkg:t\": {}}", .listing = kit.listing_text, .err = "k.json: the target `root//pkg:t` has no `buck.type`" },
        .{ .sample = sample_text, .kinds = "{\"root//pkg:t\": {\"buck.type\": 1}}", .listing = kit.listing_text, .err = "k.json: the target `root//pkg:t` has no `buck.type`" },
        .{ .sample = sample_text, .kinds = "{\"root//pkg:t\": {\"buck.type\": \"cc\"}}", .listing = kit.listing_text, .err = "k.json: the sample's target `root//pkg:h` is not a target of the checkout" },
    };
    // Each with every allocation refused in turn: a refusal is said whole, or the run fails with OutOfMemory.
    for (cases) |c| try kit.sweepRuns(Refusal{
        .argv = &.{ "--against", "l.txt", "--sample", "s.txt", "--kinds", "k.json" },
        .named = &.{ .{ "l.txt", c.listing }, .{ "s.txt", c.sample }, .{ "k.json", c.kinds } },
        .err = c.err,
    }, refuses);
}

test "audit_actions command: a listing that names no target, one that does not read, a page that does not, a checkout it cannot open, and a --cell-dir of no external cell fail" {
    const cases = [_]Refusal{
        .{ .argv = &.{ "--against", "l.txt" }, .named = &.{.{ "l.txt", "# Buck2 printed nothing\n" }}, .err = "the run compared no target: l.txt names none" },
        .{ .argv = &.{ "--against", "l.txt" }, .named = &.{.{ "l.txt", "target \"x\"\nwhat\n" }}, .err = "l.txt:2: an unknown line" },
        .{ .argv = &.{ "--against", "l.txt", "--listed", "p.md" }, .named = &.{ .{ "l.txt", kit.listing_text }, .{ "p.md", "|---|\n| argv |\n" } }, .err = "p.md:2: a row has 4 cells, and this one has 1" },
        .{ .rules = "", .files = false, .argv = &.{"root//pkg:t"}, .err = "cannot read RULES.toml: ", .prefix = true },
        .{ .rules = "[cells\n", .files = false, .argv = &.{"root//pkg:t"}, .err = "RULES.toml:1: ", .prefix = true },
        .{ .rules = "[cells]\nother = \"other\"\n", .files = false, .argv = &.{"root//pkg:t"}, .err = "", .prefix = true },
        // RULES.toml pins the external cell `other`, and `--cell-dir` names another.
        .{ .rules = kit.rules_src ++ "\n[external_cells.other]\ngit = \"https://example.com/other.git\"\ncommit = \"0123456789abcdef0123456789abcdef01234567\"\nsha256 = \"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\"\n", .cell = true, .argv = &.{ "--cell-dir", "ext=dir", "root//pkg:t" }, .err = "--cell-dir names `ext`, which is not an external cell of RULES.toml" },
        // RULES.toml pins none.
        .{ .cell = true, .argv = &.{ "--cell-dir", "ext=dir", "root//pkg:t" }, .err = "--cell-dir names `ext`, which is not an external cell of RULES.toml" },
    };
    for (cases) |c| try kit.sweepRuns(c, refuses);
}

fn mounts(_: void, a: Allocator, refused: bool) !void {
    var ext = try tree.MemTree.init(a);
    try ext.addFile("BUCK", "");
    // The tree of one empty file `BUCK`; the pin names another digest, so a package of the cell is refused, and the checkout's are not.
    // RULES.toml pins two external cells, `ext` the second.
    const pin = "git = \"https://example.com/x.git\"\ncommit = \"0123456789abcdef0123456789abcdef01234567\"\nsha256 = \"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\"\n";
    const rules = kit.rules_src ++ "\n[external_cells.other]\n" ++ pin ++ "\n[external_cells.ext]\n" ++ pin;
    var repo = try tree.MemTree.init(a);
    try repo.addFile("RULES.toml", rules);
    for (kit.files) |f| try repo.addFile(f[0], f[1]);
    var b: Buffers = undefined;
    const r = try runFixed(a, &b, repo.tree(), &.{.{ .cell = "ext", .tree = ext.tree() }}, &.{ "--cell-dir", "ext=dir", "--config", "sec.key=v", "root//pkg:h" }, &.{});
    // A refused allocation of the interpreter fails the target's analysis: the refusal's outcome.
    if (refused and r.code != command.exit_ok) return error.OutOfMemory;
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(h_line, r.out);
    try t.expectEqual(command.exit_ok, r.code);
}

test "audit_actions command: an external cell of RULES.toml given with --cell-dir is mounted, checked against its pin; each allocation refused in turn" {
    try kit.sweepRuns({}, mounts);
}

test "audit_actions command: --bxl prints the script over the sample's targets, each with the platform its line names, else over every target" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try runKit(a, null, &.{ "--bxl", "--sample", "s.txt" }, &.{.{ "s.txt", sample_text }});
    try t.expect(std.mem.indexOf(u8, r.out, "TARGETS = [\n    (\"root//pkg:t\", None),\n    (\"root//pkg:h\", \"root//cfg:linux\"),\n]\n") != null);
    try t.expect(std.mem.endsWith(u8, r.out, "main = bxl_main(impl = _impl, cli_args = {})\n"));
    try t.expectEqual(command.exit_ok, r.code);
    const every = try runKit(a, null, &.{"--bxl"}, &.{});
    try t.expect(std.mem.indexOf(u8, every.out, "TARGETS = [\n    (\"//...\", None),\n]\n") != null);
    const refused = try runKit(a, null, &.{ "--bxl", "--sample", "s.txt" }, &.{.{ "s.txt", "x\n" }});
    try t.expectEqualStrings("buildrules: audit-actions: s.txt:1: a line of the sample is a label `cell//pkg:name`, then the label of a target platform or nothing, not `x`\n", refused.err);
}

test "audit_actions command: each usage error names what is wrong, then the usage, exit 2" {
    const cases = [_]struct { argv: []const []const u8, why: []const u8 }{
        .{ .argv = &.{}, .why = "give a TARGET, --bxl or --against FILE" },
        .{ .argv = &.{ "--bxl", "--bxl" }, .why = "--bxl given twice" },
        .{ .argv = &.{"--what"}, .why = "unknown argument --what" },
        .{ .argv = &.{"--repo"}, .why = "--repo needs a value" },
        .{ .argv = &.{ "--repo", "a", "--repo", "b", "x//:y" }, .why = "--repo given twice" },
        .{ .argv = &.{ "--config", "nodot=v", "x//:y" }, .why = "--config takes SECTION.KEY=VALUE, not nodot=v" },
        .{ .argv = &.{ "--config", "a.b", "x//:y" }, .why = "--config takes SECTION.KEY=VALUE, not a.b" },
        .{ .argv = &.{ "--config", ".b=v", "x//:y" }, .why = "--config takes SECTION.KEY=VALUE, not .b=v" },
        .{ .argv = &.{ "--config", "a.=v", "x//:y" }, .why = "--config takes SECTION.KEY=VALUE, not a.=v" },
        .{ .argv = &.{ "--cell-dir", "c", "x//:y" }, .why = "--cell-dir takes CELL=DIR, not c" },
        .{ .argv = &.{ "--cell-dir", "=d", "x//:y" }, .why = "--cell-dir takes CELL=DIR, not =d" },
        .{ .argv = &.{ "--cell-dir", "c=", "x//:y" }, .why = "--cell-dir takes CELL=DIR, not c=" },
        .{ .argv = &.{ "--cell-dir", "c=d", "--cell-dir", "c=e", "x//:y" }, .why = "--cell-dir names the cell c twice" },
        .{ .argv = &.{ "--bxl", "--repo", "." }, .why = "--repo is not given with --bxl" },
        .{ .argv = &.{ "--bxl", "x//:y" }, .why = "a TARGET is not given with --bxl" },
        .{ .argv = &.{ "--against", "f", "x//:y" }, .why = "a TARGET is not given with --against" },
        .{ .argv = &.{ "--against", "f", "--platform", "p" }, .why = "--platform is not given with --against" },
        .{ .argv = &.{ "--listed", "f", "x//:y" }, .why = "--listed is not given with a TARGET" },
        .{ .argv = &.{ "--against", "f", "--kinds", "k" }, .why = "--kinds is given with --sample" },
        .{ .argv = &.{ "--against", "f", "--name", "n" }, .why = "--name is given with --summary" },
    };
    for (cases) |c| try kit.sweepRuns(Refusal{ .argv = c.argv, .err = c.why, .usage = true }, refuses);
}

test "audit_actions command: a report, a summary or canonical lines that cannot be written do not change the exit code" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var b1: [8]u8 = undefined;
    var b2: [8]u8 = undefined;
    var b3: [8]u8 = undefined;
    var out = kit.failingWriter(&b1);
    var err = kit.failingWriter(&b2);
    var sum = kit.failingWriter(&b3);
    const compared = (try command.parse(a, &.{ "--against", "l.txt", "--summary", "s.md" })).args;
    const code = command.run(.{ .gpa = t.allocator, .out = &out, .err = &err, .args = compared, .repo = try kit.checkout(a, null), .against = .{ .name = "l.txt", .text = kit.listing_text }, .summary = .{ .writer = &sum, .name = "x" } });
    try t.expectEqual(command.exit_ok, code);
    const printed = (try command.parse(a, &.{ "root//pkg:t", "root//pkg:f" })).args;
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = t.allocator, .out = &out, .err = &err, .args = printed, .repo = try kit.checkout(a, null) }));
    try t.expectEqual(command.exit_usage, command.usage(&err, "x"));
    // A report with a listed, an unlisted and a stale difference, and its summary: each of its lines fails.
    const differing = (try command.parse(a, &.{ "--against", "l.txt", "--listed", "p.md", "--sample", "s.txt", "--kinds", "k.json", "--summary", "s.md" })).args;
    const page = "|---|\n| kind | `failing` | | its one target fails |\n| argv | `root//pkg:h` | `$OUT(root//pkg:h)/h.h` | stale |\n";
    const io: command.Io = .{
        .gpa = t.allocator,
        .out = &out,
        .err = &err,
        .args = differing,
        .repo = try kit.checkout(a, try kit.replaced(a, kit.pkg_buck, "\"-c\", ", "")),
        .against = .{ .name = "l.txt", .text = kit.listing_text },
        .listed = .{ .name = "p.md", .text = page },
        .sample = .{ .name = "s.txt", .text = sample_text },
        .kinds = .{ .name = "k.json", .text = kinds_text },
        .summary = .{ .writer = &sum, .name = "x" },
    };
    try t.expectEqual(command.exit_fail, command.run(io));
    // Streams that take every line into their buffers and fail when they are flushed: the same exit codes.
    var big: [3][1 << 14]u8 = undefined;
    var f_out = kit.failingWriter(&big[0]);
    var f_err = kit.failingWriter(&big[1]);
    var f_sum = kit.failingWriter(&big[2]);
    var flushed = io;
    flushed.out = &f_out;
    flushed.err = &f_err;
    flushed.summary = .{ .writer = &f_sum, .name = "x" };
    try t.expectEqual(command.exit_fail, command.run(flushed));
    try t.expect(f_out.buffered().len != 0 and f_sum.buffered().len != 0);
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = t.allocator, .out = &f_out, .err = &f_err, .args = printed, .repo = try kit.checkout(a, null) }));
    try t.expect(std.mem.indexOf(u8, f_err.buffered(), "root//pkg:f: ") != null);
    try t.expectEqual(command.exit_usage, command.usage(&f_err, "x"));
}

/// The report of a comparison with a listed, an unlisted and a stale difference, written to buffers that allocate nothing (so that a refused
/// allocation cannot drop a line of it unseen).
fn comparesWith(a: Allocator) !void {
    const args = (try command.parse(a, &.{ "--against", "l.txt", "--listed", "p.md", "--sample", "s.txt", "--kinds", "k.json", "--summary", "s.md" })).args;
    var b1: [1 << 14]u8 = undefined;
    var b2: [1 << 14]u8 = undefined;
    var b3: [1 << 14]u8 = undefined;
    var out = std.Io.Writer.fixed(&b1);
    var err = std.Io.Writer.fixed(&b2);
    var sum = std.Io.Writer.fixed(&b3);
    const page = "| field | target | action | reason |\n|---|---|---|---|\n| kind | `failing` | | its one target fails |\n| argv | `root//pkg:h` | `$OUT(root//pkg:h)/h.h` | stale |\n";
    const code = try command.runIn(a, .{
        .gpa = a,
        .out = &out,
        .err = &err,
        .args = args,
        .repo = try kit.checkout(a, try kit.replaced(a, kit.pkg_buck, "\"-c\", ", "")),
        .against = .{ .name = "l.txt", .text = kit.listing_text },
        .listed = .{ .name = "p.md", .text = page },
        .sample = .{ .name = "s.txt", .text = sample_text },
        .kinds = .{ .name = "k.json", .text = kinds_text },
        .summary = .{ .writer = &sum, .name = "x" },
    });
    const report = out.buffered();
    // A refused allocation of the interpreter is a failure of the analysis (engine/aquery's), which the report shows as a difference of
    // the field `analysis`: the refusal's outcome, as an `error.OutOfMemory` is.
    if (std.mem.indexOf(u8, report, "| analysis |") != null) return error.OutOfMemory;
    try t.expectEqualStrings("", err.buffered());
    try t.expectEqual(command.exit_fail, code);
    try t.expect(std.mem.endsWith(u8, report, "differences 2 (listed 1, unlisted 1, stale 1)\n"));
    try t.expect(std.mem.indexOf(u8, sum.buffered(), "| kind | `failing` |  | `a kind of the checkout` | `no target of the sample` | listed |\n") != null);
}

test "audit_actions command: the comparison, with every allocation refused in turn, fails with OutOfMemory or reports" {
    try kit.sweep(comparesWith);
}

fn prints(a: Allocator) !void {
    const args = (try command.parse(a, &.{ "root//pkg:t", "root//pkg:h" })).args;
    var b1: [1 << 12]u8 = undefined;
    var b2: [1 << 12]u8 = undefined;
    var out = std.Io.Writer.fixed(&b1);
    var err = std.Io.Writer.fixed(&b2);
    const code = try command.runIn(a, .{ .gpa = a, .out = &out, .err = &err, .args = args, .repo = try kit.checkout(a, null) });
    // A refused allocation of the interpreter fails the target's analysis: the refusal's outcome.
    if (code != command.exit_ok) return error.OutOfMemory;
    try t.expectEqualStrings(t_line ++ h_line, out.buffered());
}

test "audit_actions command: the canonical lines, with every allocation refused in turn, fail with OutOfMemory or print" {
    try kit.sweep(prints);
}

fn printsScript(a: Allocator) !void {
    const args = (try command.parse(a, &.{ "--bxl", "--sample", "s.txt" })).args;
    var b1: [1 << 12]u8 = undefined;
    var b2: [1 << 12]u8 = undefined;
    var out = std.Io.Writer.fixed(&b1);
    var err = std.Io.Writer.fixed(&b2);
    const code = try command.runIn(a, .{ .gpa = a, .out = &out, .err = &err, .args = args, .repo = try kit.checkout(a, null), .sample = .{ .name = "s.txt", .text = sample_text } });
    try t.expectEqual(command.exit_ok, code);
    try t.expect(std.mem.indexOf(u8, out.buffered(), "    (\"root//pkg:h\", \"root//cfg:linux\"),\n]\n") != null);
}

test "audit_actions command: the script and the argument parser, with every allocation refused in turn, fail with OutOfMemory or pass" {
    try kit.sweep(printsScript);
    try kit.sweep(parsesAll);
}

fn parsesAll(a: Allocator) !void {
    const args = (try command.parse(a, &.{ "--repo", "r", "--cell-dir", "c=d", "--config", "a.b=c", "--against", "f", "--listed", "p", "--sample", "s", "--kinds", "k", "--summary", "m", "--name", "n" })).args;
    try t.expectEqualStrings("r", args.repo);
    try t.expectEqualStrings("d", args.cell_dirs[0].dir);
    try t.expectEqualStrings("c", args.config[0].value);
    try t.expectEqualStrings("n", args.name.?);
    const usage = try command.parse(a, &.{"--nope"});
    try t.expectEqualStrings("unknown argument --nope", usage.usage);
}
