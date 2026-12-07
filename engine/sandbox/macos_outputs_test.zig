//! The tests of macos_outputs.zig on the fake libSystem (macos_fake_test.zig): every verdict of outputs.zig reached by the walk macOS
//! has, and each call of the walk failing in turn.

const std = @import("std");
const check = @import("macos_outputs.zig").check;
const spec = @import("spec.zig");
const outputs = @import("outputs.zig");
const sys = @import("os.zig");
const m = sys.mac;
const fake = @import("macos_fake_test.zig");
const Fake = fake.Fake;
const Node = fake.Node;
const t = std.testing;

const dir = m.S_IFDIR | 0o755;
const reg = m.S_IFREG | 0o644;
const lnk = m.S_IFLNK | 0o777;

const tree = [_]Node{
    .{ .path = "/o", .mode = dir },
    .{ .path = "/o/f", .mode = reg },
    .{ .path = "/o/d", .mode = dir },
    .{ .path = "/o/d/a", .mode = reg },
    .{ .path = "/o/d/e", .mode = dir },
    .{ .path = "/o/d/e/in", .mode = lnk, .link = "../a" },
    .{ .path = "/o/up", .mode = lnk, .link = "../x" },
    .{ .path = "/o/near", .mode = lnk, .link = "f" },
    .{ .path = "/o/fifo", .mode = m.S_IFIFO | 0o644 },
    .{ .path = "/o/bad", .mode = dir },
    .{ .path = "/o/bad/out", .mode = lnk, .link = "/etc" },
    .{ .path = "/o/odd", .mode = dir },
    .{ .path = "/o/odd/p", .mode = m.S_IFIFO | 0o644 },
    .{ .path = "/o/via", .mode = lnk, .link = "d" },
    .{ .path = "/o/full", .mode = lnk, .link = "a" ** 4096 },
};

fn judge(f: *Fake, outs: []const spec.Output, states: []spec.OutputState) ?outputs.Failure {
    return check(f.mac(), "/o", outs, states);
}

fn one(f: *Fake, out: spec.Output) !spec.OutputState {
    var s: [1]spec.OutputState = undefined;
    if (judge(f, &.{out}, &s)) |e| {
        std.debug.print("failed: {any}\n", .{e});
        return error.TestUnexpectedResult;
    }
    try t.expectEqual(@as(usize, 0), f.open.items.len);
    return s[0];
}

test "macos outputs: each output is judged as outputs.zig judges it" {
    const cases = [_]struct { spec.Output, spec.OutputState }{
        .{ .{ .path = "f", .kind = .file }, .present },
        .{ .{ .path = "f", .kind = .directory }, .wrong_kind },
        .{ .{ .path = "d", .kind = .directory }, .present },
        .{ .{ .path = "d", .kind = .file }, .wrong_kind },
        .{ .{ .path = "d/a", .kind = .file }, .present },
        // A link in a directory output may take as many `..` as it is deep below the output's top: ../a from d/e stays in d,
        // and leaves d/e.
        .{ .{ .path = "d/e", .kind = .directory }, .escapes },
        .{ .{ .path = "none", .kind = .file }, .missing },
        .{ .{ .path = "d/none", .kind = .file }, .missing },
        .{ .{ .path = "none/a", .kind = .file }, .missing },
        // A file on the way is not a directory: there is nothing below it.
        .{ .{ .path = "f/a", .kind = .file }, .missing },
        // A link on the way is never followed, even one that stays inside.
        .{ .{ .path = "via/a", .kind = .file }, .escapes },
        .{ .{ .path = "up", .kind = .file }, .escapes },
        .{ .{ .path = "near", .kind = .file }, .wrong_kind },
        // A link one level down may take one `..`.
        .{ .{ .path = "d/e/in", .kind = .file }, .wrong_kind },
        // A link text that fills the buffer may have been cut: it is not judged on a part.
        .{ .{ .path = "full", .kind = .file }, .escapes },
        .{ .{ .path = "fifo", .kind = .file }, .special },
        .{ .{ .path = "bad", .kind = .directory }, .escapes },
        .{ .{ .path = "odd", .kind = .directory }, .special },
    };
    for (cases) |c| {
        var f: Fake = .{ .gpa = t.allocator, .tree = &tree };
        defer f.deinit();
        t.expectEqual(c[1], try one(&f, c[0])) catch |e| {
            std.debug.print("output {s}\n", .{c[0].path});
            return e;
        };
    }
}

test "macos outputs: a directory output deeper than outputs.max_depth is too deep, and one at it is present" {
    var nodes: std.ArrayList(Node) = .empty;
    defer {
        for (nodes.items[1..]) |n| t.allocator.free(n.path);
        nodes.deinit(t.allocator);
    }
    try nodes.append(t.allocator, .{ .path = "/o", .mode = dir });
    var p: std.ArrayList(u8) = .empty;
    defer p.deinit(t.allocator);
    try p.appendSlice(t.allocator, "/o/t");
    try nodes.append(t.allocator, .{ .path = try t.allocator.dupe(u8, p.items), .mode = dir });
    for (0..outputs.max_depth + 1) |_| {
        try p.appendSlice(t.allocator, "/s");
        try nodes.append(t.allocator, .{ .path = try t.allocator.dupe(u8, p.items), .mode = dir });
    }
    // max_depth + 1 levels below t: the deepest is past the limit.
    var f: Fake = .{ .gpa = t.allocator, .tree = nodes.items };
    defer f.deinit();
    try t.expectEqual(spec.OutputState.too_deep, try one(&f, .{ .path = "t", .kind = .directory }));
    // Without the deepest: max_depth levels are walked.
    var g: Fake = .{ .gpa = t.allocator, .tree = nodes.items[0 .. nodes.items.len - 1] };
    defer g.deinit();
    try t.expectEqual(spec.OutputState.present, try one(&g, .{ .path = "t", .kind = .directory }));
}

test "macos outputs: a name longer than a name can be fails as too long" {
    var f: Fake = .{ .gpa = t.allocator, .tree = &tree };
    defer f.deinit();
    var s: [1]spec.OutputState = undefined;
    const long = "n" ** 256;
    for ([_][]const u8{ long, long ++ "/a" }) |path| {
        const e = judge(&f, &.{.{ .path = path, .kind = .file }}, &s).?;
        try t.expectEqual(outputs.Failure{ .what = .open, .errno = @intFromEnum(m.E.NAMETOOLONG) }, e);
    }
    try t.expectEqual(spec.OutputState.missing, try one(&f, .{ .path = "n" ** 255, .kind = .file }));
}

test "macos outputs: each call of the walk that fails is named, the outputs before it are judged and no descriptor is left open" {
    const all = [_]spec.Output{
        .{ .path = "f", .kind = .file },
        .{ .path = "d", .kind = .directory },
        .{ .path = "bad", .kind = .directory },
        .{ .path = "up", .kind = .file },
    };
    // The calls in order: the open of the outputs directory; f's mode; d's mode, its open and listing, a's mode, e's mode, open and
    // listing, in's mode and link; bad's mode, open and listing, out's mode and link; up's mode and link.
    const cases = [_]struct { sys.MacFn, usize, outputs.Failure.What }{
        .{ .open, 0, .open_out_dir },
        .{ .mode, 0, .stat },
        .{ .mode, 1, .stat },
        .{ .openat, 0, .open_dir },
        .{ .getdirentries, 0, .read_dir },
        .{ .mode, 2, .stat },
        .{ .mode, 3, .stat },
        .{ .openat, 1, .open_dir },
        .{ .getdirentries, 1, .read_dir },
        .{ .mode, 4, .stat },
        .{ .readlinkat, 0, .read_link },
        .{ .mode, 5, .stat },
        .{ .openat, 2, .open_dir },
        .{ .mode, 6, .stat },
        .{ .readlinkat, 1, .read_link },
        .{ .mode, 7, .stat },
        .{ .readlinkat, 2, .read_link },
    };
    for (cases) |c| {
        var f: Fake = .{ .gpa = t.allocator, .tree = &tree };
        defer f.deinit();
        f.fail_fn = c[0];
        f.fail_nth = c[1];
        var s: [all.len]spec.OutputState = undefined;
        const e = judge(&f, &all, &s) orelse return error.TestUnexpectedResult;
        try t.expectEqual(outputs.Failure{ .what = c[2], .errno = @intFromEnum(m.E.IO) }, e);
        try t.expectEqual(@as(usize, 0), f.open.items.len);
    }
    var f: Fake = .{ .gpa = t.allocator, .tree = &tree };
    defer f.deinit();
    var s: [all.len]spec.OutputState = undefined;
    try t.expectEqual(@as(?outputs.Failure, null), judge(&f, &all, &s));
    try t.expectEqualSlices(spec.OutputState, &.{ .present, .present, .escapes, .escapes }, &s);
    try t.expectEqual(@as(usize, 0), f.open.items.len);
}

test "macos outputs: a stat that fails on the way is a stat failure, and one that finds nothing is missing" {
    var f: Fake = .{ .gpa = t.allocator, .tree = &tree };
    defer f.deinit();
    f.fail_fn = .mode;
    f.fail_nth = 0;
    f.fail_errno = .NOENT;
    try t.expectEqual(spec.OutputState.missing, try one(&f, .{ .path = "d/a", .kind = .file }));
    var g: Fake = .{ .gpa = t.allocator, .tree = &tree };
    defer g.deinit();
    g.fail_fn = .mode;
    g.fail_nth = 0;
    var s: [1]spec.OutputState = undefined;
    try t.expectEqual(outputs.Failure{ .what = .stat, .errno = @intFromEnum(m.E.IO) }, judge(&g, &.{.{ .path = "d/a", .kind = .file }}, &s).?);
    // The open of a directory on the way.
    var h: Fake = .{ .gpa = t.allocator, .tree = &tree };
    defer h.deinit();
    h.fail_fn = .openat;
    try t.expectEqual(outputs.Failure{ .what = .open, .errno = @intFromEnum(m.E.IO) }, judge(&h, &.{.{ .path = "d/a", .kind = .file }}, &s).?);
    try t.expectEqual(@as(usize, 0), h.open.items.len);
}
