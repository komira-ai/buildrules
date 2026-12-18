//! The validity set of an analysis, from its package's evaluation: the files read, the `.bzl` modules loaded, and the config keys read,
//! sorted and each once.

const std = @import("std");
const kit = @import("kit_test.zig");
const t = std.testing;

test "validity: every call of the package's tree is a file, in order, with what it saw, a file looked for and not found too (defect: a read left out)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = comptime kit.pkg("def _r(ctx):\n    return [DefaultInfo()]\nr = rule(impl = _r, attrs = {})\n", "r(name = \"t\", )\nglob([\"*.txt\"])\n") ++ [_][2][]const u8{.{ "a.txt", "a" }};
    var f: kit.Fixture = undefined;
    try f.init(a, &files, .{});
    defer f.deinit();
    const r = try f.analyse("//:t");
    const records = r.validity.files;
    var ops: std.ArrayList(u8) = .empty;
    for (records) |x| try ops.appendSlice(a, @tagName(x.op)[0..1]);
    var saw = [_]bool{ false, false, false };
    for (records) |x| switch (x.seen) {
        .digest => saw[0] = true,
        .unknown => saw[1] = true,
        .failed => saw[2] = true,
    };
    // The build file and the `.bzl` files read, the listing of `glob()`, and the package files looked for and not there.
    try t.expect(std.mem.indexOfScalar(u8, ops.items, 'r') != null);
    try t.expect(std.mem.indexOfScalar(u8, ops.items, 'l') != null);
    try t.expect(saw[0] and saw[2]);
    try t.expectEqualStrings("RULES", records[0].path);
    const text = try f.shown(r);
    try t.expect(std.mem.indexOf(u8, text, "\nfile read RULES <digest>\n") != null);
    try t.expect(std.mem.indexOf(u8, text, "\nfile list ") != null);
    try t.expect(std.mem.indexOf(u8, text, " failed not_found\n") != null);
}

test "validity: modules and config keys are sorted, each once, however often they were read (defect: a set that depends on the order of reads)" {
    const files = comptime kit.pkg(
        \\A = read_config("x", "mode") + read_config("x", "mode")
        \\def _r(ctx):
        \\    read_config("x", "level")
        \\    read_config("x", "jobs")
        \\    read_config("x", "level")
        \\    return [DefaultInfo()]
        \\r = rule(impl = _r, attrs = {})
        \\
    , "load(\"//z:z.bzl\", \"Z\")\nload(\"//a:a.bzl\", \"A\")\nr(name = \"t\")\n") ++ [_][2][]const u8{ .{ "z/z.bzl", "Z = 1\n" }, .{ "a/a.bzl", "load(\"//z:z.bzl\", \"Z\")\nA = Z\n" } };
    try kit.expectOutcome(&files, "//:t", .{},
        \\target root//:t ({L})
        \\execution -
        \\providers Providers([DefaultInfo(sub_targets={}, default_outputs=[], other_outputs=[])])
        \\module root//a/a.bzl
        \\module root//defs.bzl
        \\module root//prelude/prelude.bzl
        \\module root//z/z.bzl
        \\config jobs
        \\config level
        \\config mode
        \\
    );
}
