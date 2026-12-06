//! What the driver and the indexer share (common.zig): the refusal line, digests and numbers as text, the rule for a source's name, reading and
//! writing files with their messages, the command line reader, and how a run's end is said.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const common = @import("common.zig");

fn diag(c: *kit.Case) common.Diag {
    return .{ .a = c.a(), .prefix = "tool" };
}

/// The refusal text of a step that must be refused.
fn said(d: *common.Diag, result: anytype) ![]const u8 {
    if (result) |_| {
        return error.NotRefused;
    } else |e| {
        try t.expectEqual(error.Refused, e);
        return d.message;
    }
}

test "a refusal is the prefix, a colon and the parts, and an allocation that fails is out of memory" {
    var c = kit.Case.init();
    defer c.deinit();
    var d = diag(&c);
    try t.expectEqual(error.Refused, d.fail(&.{ "a", " ", "b" }));
    try t.expectEqualStrings("tool: a b", d.message);
    try t.expectEqual(error.Refused, d.fail(&.{}));
    try t.expectEqualStrings("tool: ", d.message);
    var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = 0 });
    var broken = common.Diag{ .a = failing.allocator(), .prefix = "tool" };
    try t.expectEqual(error.OutOfMemory, broken.fail(&.{"x"}));
}

test "digests and their hex" {
    const abc = common.hex(common.sha256("abc"));
    try t.expectEqualStrings("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", &abc);
    const empty = common.hex(common.sha256(""));
    try t.expectEqualStrings("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855", &empty);
}

test "a number in decimal, up to the largest" {
    var buf: [20]u8 = undefined;
    try t.expectEqualStrings("0", common.decimal(0, &buf));
    try t.expectEqualStrings("9", common.decimal(9, &buf));
    try t.expectEqualStrings("10", common.decimal(10, &buf));
    try t.expectEqualStrings("1234567890", common.decimal(1234567890, &buf));
    try t.expectEqualStrings("18446744073709551615", common.decimal(std.math.maxInt(u64), &buf));
}

test "bytes in order" {
    try t.expect(common.lessBytes({}, "a", "b"));
    try t.expect(!common.lessBytes({}, "b", "a"));
    try t.expect(!common.lessBytes({}, "a", "a"));
    try t.expect(common.lessBytes({}, "a", "ab"));
}

test "a name is a relative path of plain segments" {
    for ([_][]const u8{ "a", "a/b", "a/b.zig", ".hidden", "a..b", "a/.b", "a b" }) |name| try t.expect(common.validName(name));
    for ([_][]const u8{ "", "/", "/a", "a/", "a//b", ".", "..", "./a", "a/./b", "../a", "a/..", "a/../b" }) |name| try t.expect(!common.validName(name));
}

test "an extension is looked for in a list, with its dot" {
    try t.expect(common.hasExt("a/b.zig", &.{ ".c", ".zig" }));
    try t.expect(!common.hasExt("a/b.zig", &.{ ".c", ".h" }));
    try t.expect(!common.hasExt("a/zig", &.{".zig"}));
    try t.expect(!common.hasExt("a/b.zig", &.{}));
    try t.expect(!common.hasExt("a/b.ZIG", &.{".zig"}));
}

test "a file is read whole, and a refusal names what it is, the path and the reason" {
    var c = kit.Case.init();
    defer c.deinit();
    var d = diag(&c);
    try c.put("dir/f.txt", "text");
    try t.expectEqualStrings("text", try common.readAll(&d, c.tmp.dir, "dir/f.txt", "the thing"));
    try t.expectEqualStrings("tool: cannot read the thing nope.txt: FileNotFound", try said(&d, common.readAll(&d, c.tmp.dir, "nope.txt", "the thing")));
    try t.expectEqualStrings("tool: cannot read the thing dir: IsDir", try said(&d, common.readAll(&d, c.tmp.dir, "dir", "the thing")));
    var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = 0 });
    var broken = common.Diag{ .a = failing.allocator(), .prefix = "tool" };
    try t.expectError(error.OutOfMemory, common.readAll(&broken, c.tmp.dir, "dir/f.txt", "the thing"));
}

test "a directory is made with its parents, and the one that is a file is refused" {
    var c = kit.Case.init();
    defer c.deinit();
    var d = diag(&c);
    try common.makeDir(&d, c.tmp.dir, "a/b/c");
    try common.makeDir(&d, c.tmp.dir, "a/b/c");
    try t.expect(c.exists("a/b/c"));
    try c.put("f", "x");
    try t.expectEqualStrings("tool: cannot make the directory f/sub: NotDir", try said(&d, common.makeDir(&d, c.tmp.dir, "f/sub")));
}

test "a file is written with its directories, whole, replacing the one there" {
    var c = kit.Case.init();
    defer c.deinit();
    var d = diag(&c);
    try common.writeFile(&d, c.tmp.dir, "x/y/f", "one");
    try t.expectEqualStrings("one", try c.get("x/y/f"));
    try common.writeFile(&d, c.tmp.dir, "x/y/f", "two");
    try t.expectEqualStrings("two", try c.get("x/y/f"));
    try common.writeFile(&d, c.tmp.dir, "top", "t");
    try t.expectEqualStrings("t", try c.get("top"));
    try t.expectEqualStrings("tool: cannot write x: IsDir", try said(&d, common.writeFile(&d, c.tmp.dir, "x", "z")));
    try t.expectEqualStrings("tool: cannot make the directory top: NotDir", try said(&d, common.writeFile(&d, c.tmp.dir, "top/g", "z")));
}

test "NAME=PATH is split at the first =, and the name must be a plain relative path" {
    var c = kit.Case.init();
    defer c.deinit();
    var d = diag(&c);
    const ok = try common.splitNamed(&d, "--src", "a/b.zig=out/dir/b.zig");
    try t.expectEqualStrings("a/b.zig", ok.name);
    try t.expectEqualStrings("out/dir/b.zig", ok.path);
    const eq = try common.splitNamed(&d, "--src", "a=b=c");
    try t.expectEqualStrings("a", eq.name);
    try t.expectEqualStrings("b=c", eq.path);
    try t.expectEqualStrings("tool: --src needs NAME=PATH, got nothing", try said(&d, common.splitNamed(&d, "--src", "nothing")));
    try t.expectEqualStrings("tool: the name ../x (--src) is not a relative path of plain segments", try said(&d, common.splitNamed(&d, "--src", "../x=p")));
    try t.expectEqualStrings("tool: the name  (--src-tree) is not a relative path of plain segments", try said(&d, common.splitNamed(&d, "--src-tree", "=p")));
    try t.expectEqualStrings("tool: --src a= has no path", try said(&d, common.splitNamed(&d, "--src", "a=")));
}

test "a name given twice is refused, and sorted copies leave the list as it was" {
    var c = kit.Case.init();
    defer c.deinit();
    var d = diag(&c);
    try common.checkUnique(&d, &.{});
    try common.checkUnique(&d, &.{"a"});
    try common.checkUnique(&d, &.{ "b", "a", "c" });
    try t.expectEqualStrings("tool: the source name a is given twice", try said(&d, common.checkUnique(&d, &.{ "a", "b", "a" })));
    const names = [_][]const u8{ "b", "a" };
    try common.checkUnique(&d, &names);
    try t.expectEqualStrings("b", names[0]);
}

test "a required option that is missing is refused by name" {
    var c = kit.Case.init();
    defer c.deinit();
    var d = diag(&c);
    try t.expectEqualStrings("v", try common.need(&d, "v", "--x"));
    try t.expectEqualStrings("tool: missing --x", try said(&d, common.need(&d, null, "--x")));
}

fn parseThem(d: *common.Diag, args: []const []const u8, rest_allowed: bool) common.Error!common.Parsed {
    return common.parseOptions(d, args, &.{ "--a", "--b" }, &.{"--r"}, rest_allowed);
}

test "the options are read: single ones once, repeated ones in order, and what follows -- as it is" {
    var c = kit.Case.init();
    defer c.deinit();
    var d = diag(&c);
    const p = try parseThem(&d, &.{ "--r", "1", "--b", "B", "--r", "2", "--a", "A", "--r", "--x", "--", "--a", "x=y" }, true);
    try t.expectEqualStrings("A", p.single[0].?);
    try t.expectEqualStrings("B", p.single[1].?);
    try t.expectEqual(@as(usize, 3), p.repeated[0].len);
    try t.expectEqualStrings("1", p.repeated[0][0]);
    try t.expectEqualStrings("2", p.repeated[0][1]);
    try t.expectEqualStrings("--x", p.repeated[0][2]);
    try t.expectEqual(@as(usize, 2), p.rest.len);
    try t.expectEqualStrings("--a", p.rest[0]);
    const none = try parseThem(&d, &.{}, true);
    try t.expect(none.single[0] == null and none.single[1] == null);
    try t.expectEqual(@as(usize, 0), none.repeated[0].len);
    try t.expectEqual(@as(usize, 0), none.rest.len);
}

test "an option that is not known, has no value, or is given twice is refused" {
    var c = kit.Case.init();
    defer c.deinit();
    var d = diag(&c);
    try t.expectEqualStrings("tool: unknown option --z", try said(&d, parseThem(&d, &.{ "--a", "1", "--z" }, true)));
    try t.expectEqualStrings("tool: unknown option positional", try said(&d, parseThem(&d, &.{"positional"}, true)));
    try t.expectEqualStrings("tool: unknown option --", try said(&d, parseThem(&d, &.{ "--a", "1", "--" }, false)));
    try t.expectEqualStrings("tool: --b needs a value", try said(&d, parseThem(&d, &.{"--b"}, true)));
    try t.expectEqualStrings("tool: --r needs a value", try said(&d, parseThem(&d, &.{ "--a", "x", "--r" }, true)));
    try t.expectEqualStrings("tool: --a is given twice", try said(&d, parseThem(&d, &.{ "--a", "1", "--a", "2" }, true)));
}

test "a failed allocation ends the option reading as out of memory" {
    var c = kit.Case.init();
    defer c.deinit();
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = index, .resize_fail_index = 0 });
        var d = common.Diag{ .a = failing.allocator(), .prefix = "tool" };
        if (parseThem(&d, &.{ "--a", "1", "--r", "2", "--r", "3" }, true)) |_| {
            try t.expect(!failing.has_induced_failure);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
        if (index > 100) return error.NeverSucceeded;
    }
    try t.expect(index > 0);
}

test "the end of a run is said on stderr: the refusal's line, or out of memory, and a stderr that fails changes nothing" {
    var c = kit.Case.init();
    defer c.deinit();
    var d = diag(&c);
    try t.expectEqual(error.Refused, d.fail(&.{"it broke"}));
    var out = std.Io.Writer.Allocating.init(c.a());
    var err = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqual(@as(u8, 1), common.report(c.io(c.a(), &out.writer, &err.writer), &d, error.Refused));
    try t.expectEqualStrings("tool: it broke\n", err.written());
    try t.expectEqual(@as(u8, 1), common.report(c.io(c.a(), &out.writer, &err.writer), &d, error.OutOfMemory));
    try t.expectEqualStrings("tool: it broke\ntool: out of memory\n", err.written());
    try t.expectEqualStrings("", out.written());
    var broken = kit.failingWriter(&.{});
    try t.expectEqual(@as(u8, 1), common.report(c.io(c.a(), &out.writer, &broken), &d, error.Refused));
    try t.expectEqual(@as(u8, 1), common.report(c.io(c.a(), &out.writer, &broken), &d, error.OutOfMemory));
}

fn emitHello(name: []const u8, o: *common.Out) void {
    o.put("hello ");
    o.put(name);
    o.byte('!');
    o.varint(300);
    o.varint(5);
}

test "a result built in two runs is exactly what was written, in one allocation, and a failed allocation is out of memory" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualSlices(u8, "hello you!\xac\x02\x05", try common.built(c.a(), @as([]const u8, "you"), emitHello));
    try t.expectEqualSlices(u8, "hello !\xac\x02\x05", try common.built(c.a(), @as([]const u8, ""), emitHello));
    var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, common.built(failing.allocator(), @as([]const u8, "you"), emitHello));
}

test "a varint is seven bits at a time, low bits first, with the high bit set on every byte but the last" {
    var c = kit.Case.init();
    defer c.deinit();
    const Case = struct {
        fn emit(v: u64, o: *common.Out) void {
            o.varint(v);
        }
    };
    try t.expectEqualSlices(u8, "\x00", try common.built(c.a(), @as(u64, 0), Case.emit));
    try t.expectEqualSlices(u8, "\x7f", try common.built(c.a(), @as(u64, 127), Case.emit));
    try t.expectEqualSlices(u8, "\x80\x01", try common.built(c.a(), @as(u64, 128), Case.emit));
    try t.expectEqualSlices(u8, "\xff\xff\xff\xff\x0f", try common.built(c.a(), @as(u64, 0xffffffff), Case.emit));
    var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, common.built(failing.allocator(), @as(u64, 128), Case.emit));
}
