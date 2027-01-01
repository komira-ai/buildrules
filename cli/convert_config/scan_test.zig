//! The scan (scan.zig): which files it reads (build files, the globals file, the `.bzl` files their loads reach), the reads it finds in
//! every place a call can stand, how it binds their arguments and reads their defaults, and the files it cannot read.
const std = @import("std");
const scan = @import("scan.zig");
const kit = @import("kit_test.zig");
const tree = @import("tree");
const labels = @import("labels");
const t = std.testing;

const Fixture = struct {
    ar: std.heap.ArenaAllocator,
    mem: tree.MemTree,
    fail: kit.FailTree,

    fn create() !*Fixture {
        const f = try t.allocator.create(Fixture);
        f.ar = .init(t.allocator);
        f.mem = try tree.MemTree.init(f.ar.allocator());
        f.fail = .{ .inner = f.mem.tree() };
        return f;
    }

    fn destroy(f: *Fixture) void {
        f.ar.deinit();
        t.allocator.destroy(f);
    }

    fn run(f: *Fixture, o: scan.Options) !scan.Scanned {
        return kit.sweep(f.ar.allocator(), scan.scan, .{ f.fail.tree_(), o });
    }

    /// `KEY@LINE` for each read, `?` for a key that is not a literal, joined by spaces.
    fn keys(f: *Fixture, s: scan.Scanned) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (s.reads, 0..) |r, i| try out.print(f.ar.allocator(), "{s}{s}@{d}", .{ if (i == 0) "" else " ", r.key orelse "?", r.line });
        return out.items;
    }

    /// `PATH: WHY` for each skipped file, a line each.
    fn skipped(f: *Fixture, s: scan.Scanned) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (s.skipped) |k| try out.print(f.ar.allocator(), "{s}: {s}\n", .{ k.path, k.why });
        return out.items;
    }
};

const root_cell = [_]scan.Named{.{ .name = "root", .value = "." }};
const buck = [_][]const u8{"BUCK"};

const everywhere =
    \\load(":other.bzl", "x")
    \\A = read_config("s", "a", "x")
    \\def f(p = read_root_config("s", "b", 3), *args, **kwargs):
    \\    if read_config("s", "c", True):
    \\        return native.read_config("s", "d", ["p", "q"])
    \\    elif read_config("s", "e", None):
    \\        pass
    \\    else:
    \\        return int(read_config("s", "f"))
    \\    for (i, j) in read_config("s", "g", -2):
    \\        if i:
    \\            break
    \\        continue
    \\    x = {read_config("s", "h", False): read_config("s", "i", 1.5)}
    \\    y = [read_config(section = "s", key = "j") for z in read_config("s", "k", "") if read_config("s", "l", "")]
    \\    w = lambda q = read_config("s", "m", ""): (q, read_config(*p), read_config("s", "n", 1, 2))
    \\    v = {k: read_config("s", "o", "") for k in [] if k}
    \\    u = f"{p}"
    \\    t = not read_config("s", "q", "") or -read_config("s", "r", 0) + (+read_config("s", "s", 0)) + ~read_config("s", "t", 0)
    \\    r = read_config("s", "u", "") if read_config("s", "v", "") else read_config("s", "w", "")
    \\    a2 = x[read_config("s", "x", "")]
    \\    a3 = x[1:read_config("s", "y", 2):1]
    \\    a4 = x.get(read_config("s", "z", ""))
    \\    x[read_config("s", "aa", "")] = 1
    \\    x.field = read_config("s", "ab", "")
    \\    (a, b) = (1, read_config("s", "ac", ""))
    \\    a += read_config("s", "ad", 0)
    \\    read_config(key = "ae", section = "s", default = "d")
    \\    read_config("s", "af", 10000000000000000000000)
    \\    read_config("s", "ag", x)
    \\    read_config("s", key, "")
    \\    read_config("s", "ah", [1])
    \\    g2 = x[1, read_config("s", "ai", "")]
    \\    read_config("s", "ak", -x)
    \\    return
    \\def g(*, k = read_config("s", "aj", "")):
    \\    pass
    \\read_config("s", "al", -1.5)
    \\read_config("s", "am", -100000000000000000000)
    \\def h(a, b):
    \\    return a[:read_config("s", "an", "")] + int(read_config("s", "ao"), 10)
    \\read_config(key = "ap")
    \\
;

test "scan: a read is found wherever a call can stand in a .bzl file a build file loads, with its line, in the order of the file (defect: a read in a default, a comprehension or a lambda missed)" {
    const f = try Fixture.create();
    defer f.destroy();
    try f.mem.addFile("BUCK", "load(\"//:defs.bzl\", \"f\")\n");
    try f.mem.addFile("defs.bzl", everywhere);
    try f.mem.addFile("other.bzl", "B = read_config(\"o\", \"other\", \"\")\n");
    const s = try f.run(.{ .build_files = &buck, .cells = &root_cell });
    try t.expectEqualStrings(
        "a@2 b@3 c@4 d@5 e@6 f@9 g@10 h@14 i@14 j@15 k@15 l@15 m@16 ?@16 ?@16 o@17 q@19 r@19 s@19 t@19 v@20 u@20 w@20 x@21 y@22 z@23 aa@24 ab@25 ac@26 ad@27 ae@28 af@29 ag@30 ?@31 ah@32 ai@33 ak@34 aj@36 al@38 am@39 an@41 ao@41 ap@42 other@1",
        try f.keys(s),
    );
    try t.expectEqualStrings("", try f.skipped(s));
    try t.expectEqual(@as(usize, 3), s.files);
    const r = s.reads;
    try t.expectEqualStrings("defs.bzl", r[0].file);
    try t.expectEqualStrings("read_config", r[0].func);
    try t.expectEqualStrings("s", r[0].section.?);
    try t.expectEqualStrings("x", r[0].default.string);
    try t.expectEqualStrings("read_root_config", r[1].func);
    try t.expectEqual(@as(i64, 3), r[1].default.int);
    try t.expectEqual(true, r[2].default.bool);
    try t.expectEqualStrings("read_config", r[3].func);
    try t.expectEqual(@as(usize, 2), r[3].default.list.len);
    try t.expectEqualStrings("q", r[3].default.list[1]);
    try t.expect(r[4].default == .none);
    try t.expect(r[5].default == .absent);
    try t.expect(r[5].int_use);
    try t.expect(!r[4].int_use);
    try t.expectEqual(@as(i64, -2), r[6].default.int);
    try t.expectEqual(false, r[7].default.bool);
    // A float is no literal of a config type.
    try t.expect(r[8].default == .other);
    // Bound by name.
    try t.expectEqualStrings("s", r[9].section.?);
    try t.expect(r[9].default == .absent);
    // `*p` and a fourth positional argument leave the read unbound.
    try t.expect(r[13].section == null and r[13].default == .other);
    try t.expect(r[14].section == null and r[14].key == null);
    try t.expectEqualStrings("d", r[30].default.string);
    // An int too big for 32 bits, a name, a list holding no string, a negated name: no literal.
    try t.expect(r[31].default == .other);
    try t.expect(r[32].default == .other);
    try t.expect(r[33].key == null and r[33].section != null);
    try t.expect(r[34].default == .other);
    try t.expect(r[36].default == .other);
    // A negated float and a negated int too big for 32 bits: no literal.
    try t.expect(r[38].default == .other);
    try t.expect(r[39].default == .other);
    // A read in a slice with no start; int(...) of two arguments is no int use; a read with no section.
    try t.expectEqualStrings("an", r[40].key.?);
    try t.expect(!r[41].int_use and r[41].default == .absent);
    try t.expect(r[42].section == null);
    try t.expectEqualStrings("ap", r[42].key.?);
    try t.expectEqualStrings("other.bzl", r[43].file);
}

test "scan: a read inside each part of a statement or expression that holds others is found (defect: a read below a target, a callee, an argument or a clause missed)" {
    const f = try Fixture.create();
    defer f.destroy();
    try f.mem.addFile("BUCK", "load(\"//:more.bzl\", \"i\")\n");
    try f.mem.addFile("more.bzl",
        \\def i(x, f):
        \\    if read_config("s", "a1", ""):
        \\        read_config("s", "a2", "")
        \\    for x[read_config("s", "a3", "")] in []:
        \\        read_config("s", "a4", "")
        \\    x[read_config("s", "a5", "")] += 1
        \\    (f, x[read_config("s", "a6", "")]) = (1, 2)
        \\    read_config("s", "a7", "").field = 1
        \\    read_config("s", "a8", "")[0] = 1
        \\    y = [z for z in [] for w in read_config("s", "a9", "")]
        \\    read_config("s", "b1", "").upper()
        \\    f(k = read_config("s", "b2", ""))
        \\    f(*read_config("s", "b3", ""))
        \\    y = read_config("s", "b4", "")[0]
        \\    y = read_config("s", "b5", "")[read_config("s", "b6", ""), 1]
        \\    y = read_config("s", "b7", "")[1:]
        \\    y = {read_config("s", "b8", ""): 1 for k in []}
        \\    y = {k: 1 for k in read_config("s", "b9", "")}
        \\
    );
    const s = try f.run(.{ .build_files = &buck, .cells = &root_cell });
    try t.expectEqualStrings("", try f.skipped(s));
    try t.expectEqualStrings("a1@2 a2@3 a3@4 a4@5 a5@6 a6@7 a7@8 a8@9 a9@10 b1@11 b2@12 b3@13 b4@14 b5@15 b6@15 b7@16 b8@17 b9@18", try f.keys(s));
}

test "scan: only build files and the .bzl files they reach are read; .git, buck-out, ignored paths and symbolic links are not entered (defect: a .bzl no build loads declares keys)" {
    const f = try Fixture.create();
    defer f.destroy();
    try f.mem.addFile("BUCK", "x = read_config(\"s\", \"top\", \"\")\n");
    try f.mem.addFile("a/PACKAGE", "x = read_config(\"s\", \"package\", \"\")\n");
    try f.mem.addFile("a/b/BUCK.v2", "x = read_config(\"s\", \"v2\", \"\")\n");
    try f.mem.addFile("a/unloaded.bzl", "x = read_config(\"s\", \"unloaded\", \"\")\n");
    try f.mem.addFile("a/TARGETS.fixture", "x = read_config(\"s\", \"fixture\", \"\")\n");
    try f.mem.addFile(".git/BUCK", "x = read_config(\"s\", \"git\", \"\")\n");
    try f.mem.addFile("sub/buck-out/BUCK", "x = read_config(\"s\", \"out\", \"\")\n");
    try f.mem.addFile("gen/cache/BUCK", "x = read_config(\"s\", \"ignored\", \"\")\n");
    try f.mem.addFile("tmp.d/BUCK", "x = read_config(\"s\", \"globbed\", \"\")\n");
    try f.mem.addSymlink("link", "a");
    try f.mem.addSymlink("a/BUCK", "../BUCK");
    var failure: labels.Failure = .{};
    const ignore = try labels.glob.compile(f.ar.allocator(), &.{ "gen", "*.d" }, &failure);
    const s = try f.run(.{ .build_files = &.{ "BUCK.v2", "BUCK" }, .cells = &root_cell, .ignore = ignore });
    try t.expectEqualStrings("top@1 package@1 v2@1", try f.keys(s));
    try t.expectEqualStrings("BUCK", s.reads[0].file);
    try t.expectEqualStrings("a/PACKAGE", s.reads[1].file);
    try t.expectEqualStrings("a/b/BUCK.v2", s.reads[2].file);
}

test "scan: each form of a load label reaches its file: `:f`, `//p:f`, `cell//p:f`, `@cell//p:f`, an alias, `//p/f`, a cell's own `//`; an external cell's file is not in the tree" {
    const f = try Fixture.create();
    defer f.destroy();
    try f.mem.addFile("BUCK",
        \\load(":one.bzl", "a")
        \\load("//p:two.bzl", "a")
        \\load("sub//q:three.bzl", "a")
        \\load("@sub//q:four.bzl", "a")
        \\load("al//:five.bzl", "a")
        \\load("//p/six.bzl", "a")
        \\load("prelude//prelude.bzl", "a")
        \\load("pre//x.bzl", "a")
        \\load("al2//:nine.bzl", "a")
        \\load("//p:two.bzl", "b")
        \\
    );
    try f.mem.addFile("nested/nine.bzl", "x = read_config(\"s\", \"nine\", \"\")\n");
    try f.mem.addFile("nested/BUCK", "load(\"//:seven.bzl\", \"a\")\n");
    try f.mem.addFile("nested/inner/BUCK", "load(\"//:eight.bzl\", \"a\")\n");
    try f.mem.addFile("nested/inner/eight.bzl", "x = read_config(\"s\", \"eight\", \"\")\n");
    try f.mem.addFile("one.bzl", "x = read_config(\"s\", \"one\", \"\")\n");
    try f.mem.addFile("p/two.bzl", "load(\":one.bzl\", \"a\")\nx = read_config(\"s\", \"two\", \"\")\n");
    try f.mem.addFile("p/one.bzl", "x = read_config(\"s\", \"p_one\", \"\")\n");
    try f.mem.addFile("nested/q/three.bzl", "x = read_config(\"s\", \"three\", \"\")\n");
    try f.mem.addFile("nested/q/four.bzl", "x = read_config(\"s\", \"four\", \"\")\n");
    try f.mem.addFile("nested/five.bzl", "x = read_config(\"s\", \"five\", \"\")\n");
    try f.mem.addFile("p/six.bzl", "x = read_config(\"s\", \"six\", \"\")\n");
    try f.mem.addFile("nested/seven.bzl", "x = read_config(\"s\", \"seven\", \"\")\n");
    const s = try f.run(.{
        .build_files = &buck,
        // Not in the order of their depth: the cell of a file is the deepest that holds it, wherever it is listed.
        .cells = &.{ .{ .name = "sub", .value = "nested" }, .{ .name = "root", .value = "." }, .{ .name = "inner", .value = "nested/inner" } },
        // An alias of an alias: `al2` is `al`, which is `sub`.
        .aliases = &.{ .{ .name = "al", .value = "sub" }, .{ .name = "pre", .value = "prelude" }, .{ .name = "al2", .value = "al" } },
        .external = &.{"prelude"},
    });
    // One line for the external cell, at its first load.
    try t.expectEqualStrings("prelude//: an external cell, whose files are not in the tree: the read_config calls of the files loaded from it (first BUCK line 7) are not known\n", try f.skipped(s));
    try t.expectEqualStrings("five@1 eight@1 nine@1 four@1 three@1 seven@1 one@1 p_one@1 six@1 two@2", try f.keys(s));
    // Each read knows the cell of its file, the deepest that holds it.
    try t.expectEqualStrings("sub", s.reads[0].cell.?);
    try t.expectEqualStrings("inner", s.reads[1].cell.?);
    try t.expectEqualStrings("root", s.reads[6].cell.?);
    try t.expectEqualStrings("nested/five.bzl", s.reads[0].file);
    try t.expectEqualStrings("nested/inner/eight.bzl", s.reads[1].file);
    try t.expectEqualStrings("one.bzl", s.reads[6].file);
    try t.expectEqualStrings("p/one.bzl", s.reads[7].file);
    try t.expectEqual(@as(usize, 13), s.files);
}

test "scan: a load of no cell, a load climbing out, a missing file, a file that is not Starlark, and a listing or read that fails are kept as skipped with the reason (defect: reads lost with no word)" {
    const f = try Fixture.create();
    defer f.destroy();
    try f.mem.addFile("BUCK",
        \\load("nocell//p:x.bzl", "a")
        \\load("//../x.bzl", "a")
        \\load("//:missing.bzl", "a")
        \\load("//:broken.bzl", "a")
        \\load("//:locked.bzl", "a")
        \\load("//p:", "a")
        \\load("//:", "a")
        \\
    );
    try f.mem.addFile("broken.bzl", "x = 'open\n");
    try f.mem.addFile("locked.bzl", "x = 1\n");
    try f.mem.addFile("closed/BUCK", "x = 1\n");
    try f.mem.addFile("bad/BUCK", "def f():\n    pass\n");
    f.fail.fail_read = &.{"locked.bzl"};
    f.fail.fail_list = &.{"closed"};
    const s = try f.run(.{ .build_files = &buck, .cells = &root_cell });
    try t.expectEqualStrings(
        \\closed: cannot be listed: `closed`: AccessDenied
        \\BUCK: line 1: `load("nocell//p:x.bzl")` names no file of the repository; the reads of that file are not known
        \\BUCK: line 2: `load("//../x.bzl")` names no file of the repository; the reads of that file are not known
        \\BUCK: line 6: `load("//p:")` names no file of the repository; the reads of that file are not known
        \\BUCK: line 7: `load("//:")` names no file of the repository; the reads of that file are not known
        \\bad/BUCK: is not Starlark: line 1: `def` is not allowed in this dialect
        \\missing.bzl: cannot be read: `missing.bzl` does not exist in the tree
        \\broken.bzl: is not Starlark: line 1: Parse error: unfinished string literal
        \\locked.bzl: cannot be read: `locked.bzl`: AccessDenied
        \\
    , try f.skipped(s));
    try t.expectEqual(@as(usize, 1), s.files);
}

test "scan: the root's listing that fails is skipped as `.`; a file outside every cell cannot load with `//`" {
    const f = try Fixture.create();
    defer f.destroy();
    try f.mem.addFile("BUCK", "load(\"//:x.bzl\", \"a\")\ny = read_config(\"s\", \"k\", \"\")\n");
    f.fail.fail_list = &.{""};
    const none = try f.run(.{ .build_files = &buck, .cells = &root_cell });
    try t.expectEqualStrings(".: cannot be listed: ``: AccessDenied\n", try f.skipped(none));
    f.fail.fail_list = &.{};
    const outside = try f.run(.{ .build_files = &buck, .cells = &.{.{ .name = "c", .value = "c" }} });
    try t.expectEqualStrings("BUCK: line 1: `load(\"//:x.bzl\")` names no file of the repository; the reads of that file are not known\n", try f.skipped(outside));
    // A read of a file no cell holds has no cell.
    try t.expectEqualStrings("k@2", try f.keys(outside));
    try t.expect(outside.reads[0].cell == null);
}

test "scan: the globals file is read when it is a file of the tree, not when it is an external cell's, and one of no cell is skipped" {
    const f = try Fixture.create();
    defer f.destroy();
    try f.mem.addFile("rules/globals.bzl", "x = read_config(\"s\", \"g\", \"\")\n");
    const in_tree = try f.run(.{ .build_files = &buck, .cells = &root_cell, .globals = "rules/globals.bzl" });
    try t.expectEqualStrings("g@1", try f.keys(in_tree));
    const by_cell = try f.run(.{ .build_files = &buck, .cells = &root_cell, .globals = "root//rules/globals.bzl" });
    try t.expectEqualStrings("g@1", try f.keys(by_cell));
    const external = try f.run(.{ .build_files = &buck, .cells = &root_cell, .external = &.{"prelude"}, .globals = "prelude//prelude.bzl" });
    try t.expectEqualStrings("", try f.keys(external));
    try t.expectEqualStrings("prelude//: an external cell, whose files are not in the tree: the read_config calls of the files loaded from it (first as the globals file) are not known\n", try f.skipped(external));
    const lost = try f.run(.{ .build_files = &buck, .cells = &root_cell, .globals = "gone//x.bzl" });
    try t.expectEqualStrings("gone//x.bzl: the globals file names no file of the repository; its reads are not known\n", try f.skipped(lost));
}

test "scan: depth counts the parts of a path, `.` none" {
    try t.expectEqual(@as(usize, 0), scan.depth("."));
    try t.expectEqual(@as(usize, 1), scan.depth("a"));
    try t.expectEqual(@as(usize, 3), scan.depth("a/b/c"));
}
