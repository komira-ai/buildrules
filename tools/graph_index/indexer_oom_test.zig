//! The syntactic indexer when an allocation fails (indexer.zig): each run is replayed with the allocator failing at its first allocation, then its
//! second, and so on to the last; every run in which one failed ends with status 1, and the run in which none did is the plain one.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");

const Ctx = struct {
    c: *kit.Case,
    args: []const []const u8,
};

fn step(ctx: *const Ctx, alloc: std.mem.Allocator) u8 {
    return kit.runIndexerWith(ctx.c, alloc, ctx.args).status;
}

fn sweepOf(c: *kit.Case, args: []const []const u8, want_status: u8) !void {
    const ctx = Ctx{ .c = c, .args = args };
    const result = try kit.sweep(&ctx, step);
    try t.expectEqual(want_status, result.status);
}

test "every allocation of a run on each language, failed in turn" {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("s/a.zig", "pub fn f() void {}\nfn g() void {}\nconst T = struct {};\n");
    try c.put("s/lib.rs", "pub fn f() {}\nfn g() {}\n");
    try c.put("s/lib.mojo", "fn f():\n    pass\n");
    try c.put("s/lib.h", "int f(void);\n#define M 1\nextern \"C\" { typedef int t; }\n");
    const flags = [_][]const u8{ "--package", "//pkg:lib", "--files-out", "out/files", "--syms-out", "out/public.syms" };
    const runs = [_]struct { language: []const u8, source: []const u8 }{
        .{ .language = "zig", .source = "d/a.zig=s/a.zig" },
        .{ .language = "rust", .source = "d/lib.rs=s/lib.rs" },
        .{ .language = "mojo", .source = "d/lib.mojo=s/lib.mojo" },
        .{ .language = "c", .source = "d/lib.h=s/lib.h" },
    };
    for (runs) |run| {
        var all: std.ArrayList([]const u8) = .empty;
        try all.appendSlice(c.a(), &.{ "--language", run.language });
        try all.appendSlice(c.a(), &flags);
        try all.appendSlice(c.a(), &.{ "--dep-syms", "dep", "--doc-json", "doc", "--", run.source, "other.zig=s/a.zig" });
        try sweepOf(&c, all.items, 0);
    }
}

test "every allocation of a run that is refused, failed in turn" {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("blocked", "x");
    try sweepOf(&c, &.{ "--language", "zig", "--package", "p", "--files-out", "out/files", "--syms-out", "out/public.syms", "--", "a.zig=nope.zig" }, 1);
    try sweepOf(&c, &.{ "--language", "zig", "--package", "p", "--files-out", "blocked/x", "--syms-out", "out/public.syms", "--", "a.zig=blocked" }, 1);
    try sweepOf(&c, &.{ "--language", "go", "--package", "p", "--files-out", "f", "--syms-out", "s" }, 1);
    try sweepOf(&c, &.{ "--language", "zig", "--package", "p", "--files-out", "f", "--syms-out", "s", "--", "a=b", "a=c" }, 1);
    try sweepOf(&c, &.{ "--language", "zig", "--package", "p", "--files-out", "f", "--syms-out", "s", "--", "bad" }, 1);
}
