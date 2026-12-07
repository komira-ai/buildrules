//! `:sync_patch` end to end on the farm, against a workspace that gained a member the table does not list yet (examples/gitcrates as two pull
//! requests leave it; gitcrates//:new_member_patch and gitcrates//:new_member_unlocked_patch, each declared by the macro of every workspace's
//! own `:sync_patch`). The data:
//!   locked/            what `sync_patch make` wrote for the workspace that gained crates/glocked, whose dependency Cargo.lock pins;
//!   locked_stale/      the workspace that sync started from (the target's `[workspace]`);
//!   locked_sources/    the files its Cargo.lock pins, fetched by hash (`[sources]`);
//!   unlocked_stale/    the workspace that gained crates/gunlocked, which brings a crate Cargo.lock does not pin (fnv);
//!   unlocked_sources/  the files its Cargo.lock pins, which fnv is not among;
//!   glocked/           crates/glocked's package as the tree holds it (its `:sources`).
//! The test holds that the new member is staged from its own package, that the sync adds it to the table (the generated files alone, and a
//! patch that applies and makes `buildrules check` pass, after which a second sync offers nothing), and that the sync of the workspace whose
//! member brings an unpinned crate is refused naming the crate, with no patch.

const std = @import("std");
const P = @import("sync_patch_lib");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn getenv(a: Allocator, name: []const u8) ![]u8 {
    return std.process.getEnvVarOwned(a, name) catch |e| {
        std.debug.print("{s} is not in the environment (the zig_test's data / exec_tools)\n", .{name});
        return e;
    };
}

const Ran = struct { code: u8, out: []const u8 };

fn run(a: Allocator, argv: []const []const u8, cwd: []const u8) !Ran {
    const r = try std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = cwd, .max_output_bytes = 64 << 20 });
    const code: u8 = switch (r.term) {
        .Exited => |c| c,
        else => 255,
    };
    return .{ .code = code, .out = try std.fmt.allocPrint(a, "{s}{s}", .{ r.stdout, r.stderr }) };
}

fn expectRan(r: Ran, code: u8, what: []const u8) !void {
    if (r.code != code) {
        std.debug.print("{s} exited {d} (want {d}):\n{s}\n", .{ what, r.code, code, r.out });
        return error.TestUnexpectedResult;
    }
}

fn expectSays(out: []const u8, want: []const u8) !void {
    if (std.mem.indexOf(u8, out, want) == null) {
        std.debug.print("the output does not say {s}:\n{s}\n", .{ want, out });
        return error.TestUnexpectedResult;
    }
}

fn report(a: Allocator, dir: std.fs.Dir, path: []const u8) !P.Report {
    const text = try dir.readFileAlloc(a, path, 1 << 20);
    return (try P.parseVerdict(a, text)) orelse {
        std.debug.print("{s} is not a verdict:\n{s}\n", .{ path, text });
        return error.NotAVerdict;
    };
}

/// `sync_patch make` of the workspace `src` against the fetched files `sources` (both under `work_path`), into `out`.
fn make(a: Allocator, work_path: []const u8, src: []const u8, sources: []const u8, out: []const u8) !Ran {
    return run(a, &.{
        try getenv(a, "BR_SYNC_PATCH"), "make",
        "--src",                         try std.fs.path.join(a, &.{ work_path, src }),
        "--out",                         try std.fs.path.join(a, &.{ work_path, out }),
        "--buildrules",                  try getenv(a, "BR_BUILDRULES"),
        "--cargo",                       try getenv(a, "BR_CARGO"),
        "--sysroot",                     try getenv(a, "BR_SYSROOT"),
        "--pins",                        try getenv(a, "BR_PINS"),
        "--sources",                     try std.fs.path.join(a, &.{ work_path, sources }),
    }, work_path);
}

test "a member the table does not list, whose dependencies Cargo.lock pins: staged from its package, added to the table by the patch" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const work_path = try getenv(a, "BUILDRULES_TEST_WORK");
    const buildrules = try getenv(a, "BR_BUILDRULES");
    var work = try std.fs.cwd().openDir(work_path, .{ .iterate = true });
    defer work.close();
    const stale_path = try std.fs.path.join(a, &.{ work_path, "locked_stale" });

    // The new member is in the workspace the sync started from, as its package holds it.
    try t.expectEqualStrings(
        try work.readFileAlloc(a, "glocked/Cargo.toml", 1 << 20),
        try work.readFileAlloc(a, "locked_stale/crates/glocked/Cargo.toml", 1 << 20),
    );

    // The verdict: the generated files alone (Cargo.lock already pins what the member needs), and the table now lists the member.
    const first = try report(a, work, "locked/verdict.txt");
    try t.expectEqual(P.Verdict.tables, first.verdict);
    for (first.entries) |e| {
        if (std.mem.eql(u8, std.fs.path.basename(e.path), "Cargo.toml") or std.mem.eql(u8, e.path, "Cargo.lock")) {
            std.debug.print("the patch changes {s}, which the pull request wrote\n", .{e.path});
            return error.TestUnexpectedResult;
        }
    }
    try t.expect(std.mem.indexOf(u8, try work.readFileAlloc(a, "locked_stale/buildrules.lock.bzl", 1 << 24), "\"crates/glocked\"") == null);
    try t.expect(std.mem.indexOf(u8, try work.readFileAlloc(a, "locked/offer/files/buildrules.lock.bzl", 1 << 24), "\"crates/glocked\"") != null);

    // Before the patch the table check is red; the patch applies, and after it the table check passes.
    const before = try run(a, &.{ buildrules, "check", "--dir", stale_path }, work_path);
    try expectRan(before, 1, "buildrules check before the patch");
    try expectSays(before.out, "STALE");
    var stale = try work.openDir("locked_stale", .{ .iterate = true });
    defer stale.close();
    var failed: []const u8 = "";
    P.apply(a, stale, try work.readFileAlloc(a, "locked/offer/sync.patch", 1 << 28), &failed) catch |e| {
        std.debug.print("the patch does not apply ({s}) at {s}\n", .{ @errorName(e), failed });
        return e;
    };
    try expectRan(try run(a, &.{ buildrules, "check", "--dir", stale_path }, work_path), 0, "buildrules check after the patch");

    // A second sync of the patched workspace offers nothing.
    try expectRan(try make(a, work_path, "locked_stale", "locked_sources", "second"), 0, "sync_patch make of the patched workspace");
    try t.expectEqual(P.Verdict.none, (try report(a, work, "second/verdict.txt")).verdict);
    try t.expectError(error.FileNotFound, work.access("second/offer/sync.patch", .{}));
}

test "a member the table does not list, with a crate Cargo.lock does not pin: the sync is refused naming the crate, and there is no patch" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const work_path = try getenv(a, "BUILDRULES_TEST_WORK");
    var work = try std.fs.cwd().openDir(work_path, .{ .iterate = true });
    defer work.close();

    // The member is staged (so it is the crate, not its manifest, that the sync cannot resolve).
    try work.access("unlocked_stale/crates/gunlocked/Cargo.toml", .{});

    const r = try make(a, work_path, "unlocked_stale", "unlocked_sources", "refused");
    try expectRan(r, 1, "sync_patch make of the workspace whose new member brings fnv");
    try expectSays(r.out, "`fnv`");
    try expectSays(r.out, "sync_patch: `buildrules sync` exited 1: there is no patch to offer (its message is above)\n");
    try t.expectError(error.FileNotFound, work.access("refused/verdict.txt", .{}));
}
