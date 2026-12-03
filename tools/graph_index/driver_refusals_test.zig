//! What the driver (driver.zig) refuses after it has read its command line: an input that cannot be read or does not parse, an indexer that cannot be
//! started, that fails, that prints what is not a `read PATH` line, that reads what the action did not declare, or that leaves outputs that are wrong.
//! Each refusal is one line, exactly; the key file is not written for any of them.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");

const tail = [_][]const u8{ "--src", "a.zig=src/a.zig", "--src", "d/b.zig=src/b.zig", "--dep-syms", "dep2.syms", "--doc-json", "doc.json" };

/// Runs the driver with the fake on `args` in a clean output directory; the run must be refused with exactly `want` and leave no key.
fn expectRefusedWith(fake: *kit.Fake, args: []const []const u8, want: []const u8) !void {
    try fake.c.tmp.dir.deleteTree("out");
    const r = kit.runDriver(fake.c, fake, args);
    try t.expectEqual(@as(u8, 1), r.status);
    try t.expectEqualStrings(want, r.err);
    try t.expect(!fake.c.exists("out/graph.key"));
}

fn refused(c: *kit.Case, fake: *kit.Fake, want: []const u8) !void {
    try expectRefusedWith(fake, try kit.driverArgs(c, &tail), want);
}

test "an indexer that cannot be started is refused with the reason" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    var fake = kit.Fake{ .c = &c, .not_started = "FileNotFound" };
    try refused(&c, &fake, "graph_index: cannot run the indexer tool/indexer: FileNotFound\n");
    try t.expectEqual(@as(usize, 1), fake.calls);
}

test "an indexer that exits with another status than 0 is refused with it, after its stderr" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    var fake = kit.Fake{ .c = &c, .status = 3 };
    try refused(&c, &fake, "graph_index: the indexer exited with status 3\n");
    fake = kit.Fake{ .c = &c, .status = 255 };
    try refused(&c, &fake, "graph_index: the indexer exited with status 255\n");
    fake = kit.Fake{ .c = &c, .status = 7, .extra_stderr = "boom\n" };
    try refused(&c, &fake, "boom\ngraph_index: the indexer exited with status 7\n");
}

test "the real indexer failing, here on a source that is gone when it reads it, is refused with its status after its own line" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    // the driver has read src/b.zig by then: the hook runs when the indexer is started
    const Late = struct {
        fn hook(f: *kit.Fake) anyerror!void {
            try f.c.tmp.dir.deleteFile("src/b.zig");
        }
    };
    var fake = kit.Fake{ .c = &c, .before = Late.hook };
    try refused(&c, &fake, "syntactic: cannot read the source src/b.zig: FileNotFound\ngraph_index: the indexer exited with status 1\n");
}

test "stdout that is not only `read PATH` lines is refused with the line" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    var fake = kit.Fake{ .c = &c, .extra_stdout = "hello\n" };
    try refused(&c, &fake, "graph_index: the indexer printed `hello`, which is not a `read PATH` line\n");
    fake = kit.Fake{ .c = &c, .extra_stdout = "\nread dep2.syms\n" };
    try refused(&c, &fake, "graph_index: the indexer printed ``, which is not a `read PATH` line\n");
    fake = kit.Fake{ .c = &c, .extra_stdout = "read" };
    try refused(&c, &fake, "graph_index: the indexer printed `read`, which is not a `read PATH` line\n");
    fake = kit.Fake{ .c = &c, .extra_stdout = "reading src/a.zig\n" };
    try refused(&c, &fake, "graph_index: the indexer printed `reading src/a.zig`, which is not a `read PATH` line\n");
}

test "a read of a path that is not a declared input is refused with the path" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    var fake = kit.Fake{ .c = &c, .extra_stdout = "read ci/faulty/undeclared_input.txt\n" };
    try refused(&c, &fake, "graph_index: the indexer read ci/faulty/undeclared_input.txt, which is not a declared input of this action\n");
    // a path the action does not name as it is written is not declared, though it is the same file
    fake = kit.Fake{ .c = &c, .extra_stdout = "read ./src/a.zig\n" };
    try refused(&c, &fake, "graph_index: the indexer read ./src/a.zig, which is not a declared input of this action\n");
    fake = kit.Fake{ .c = &c, .extra_stdout = "read dep1.syms\n" };
    try refused(&c, &fake, "graph_index: the indexer read dep1.syms, which is not a declared input of this action\n");
    fake = kit.Fake{ .c = &c, .extra_stdout = "read \n" };
    try refused(&c, &fake, "graph_index: the indexer read , which is not a declared input of this action\n");
}

test "a read of a file of a tree that is a source is declared, and a file of the tree that is not a source is not" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    try c.put("tree/x.zig", "pub fn x() void {}\n");
    try c.put("tree/notes.txt", "text");
    var fake = kit.Fake{ .c = &c, .extra_stdout = "read tree/x.zig\n" };
    const args = try kit.driverArgs(&c, &.{ "--src-tree", "t=tree" });
    const ok = kit.runDriver(&c, &fake, args);
    try t.expectEqual(@as(u8, 0), ok.status);
    fake = kit.Fake{ .c = &c, .extra_stdout = "read tree/notes.txt\n" };
    try expectRefusedWith(&fake, args, "graph_index: the indexer read tree/notes.txt, which is not a declared input of this action\n");
}

test "a --syms-out that is not public.syms is refused with the line, and one that is not there" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    var fake = kit.Fake{ .c = &c, .after = kit.writes("out/public.syms", "garbage\n") };
    try refused(&c, &fake, "graph_index: the --syms-out file out/public.syms: line 1: the first line must be `public.syms 1`\n");
    fake.after = kit.writes("out/public.syms", "public.syms 1\nbuildrules . p . b/f().\nbuildrules . p . a/f().\n");
    try refused(&c, &fake, "graph_index: the --syms-out file out/public.syms: line 3: the ids are not sorted: buildrules . p . a/f(). comes after buildrules . p . b/f().\n");
    fake.after = kit.removes("out/public.syms");
    try refused(&c, &fake, "graph_index: cannot read the --syms-out file out/public.syms: FileNotFound\n");
}

test "--files-out that is not exactly one index for each source is refused: a missing one, a stray file or directory, a wrong name" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    var fake = kit.Fake{ .c = &c, .after = kit.removes("out/files/d/b.zig.kgfi") };
    try refused(&c, &fake, "graph_index: the indexer wrote no index for d/b.zig\n");
    fake.after = kit.writes("out/files/stray.txt", "x");
    try refused(&c, &fake, "graph_index: the indexer wrote stray.txt in --files-out, which is not the index of a source\n");
    fake.after = kit.writes("out/files/d/extra.kgfi", "KGFI\x01");
    try refused(&c, &fake, "graph_index: the indexer wrote d/extra.kgfi in --files-out, which is not the index of a source\n");
    const EmptyDir = struct {
        fn hook(f: *kit.Fake) anyerror!void {
            try f.c.tmp.dir.makePath("out/files/emptydir");
        }
    };
    fake.after = EmptyDir.hook;
    try refused(&c, &fake, "graph_index: the indexer wrote emptydir in --files-out, which is not the index of a source\n");
    const DirForFile = struct {
        fn hook(f: *kit.Fake) anyerror!void {
            try f.c.tmp.dir.deleteFile("out/files/a.zig.kgfi");
            try f.c.tmp.dir.makePath("out/files/a.zig.kgfi");
        }
    };
    fake.after = DirForFile.hook;
    try refused(&c, &fake, "graph_index: the indexer wrote a.zig.kgfi in --files-out, which is not the index of a source\n");
    fake.after = kit.removes("out/files");
    try refused(&c, &fake, "graph_index: cannot read --files-out out/files: FileNotFound\n");
}

test "an index that does not start with the KGFI bytes is refused" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    const want = "graph_index: the index a.zig.kgfi does not start with the KGFI header\n";
    var fake = kit.Fake{ .c = &c, .after = kit.writes("out/files/a.zig.kgfi", "") };
    try refused(&c, &fake, want);
    fake.after = kit.writes("out/files/a.zig.kgfi", "KGF");
    try refused(&c, &fake, want);
    fake.after = kit.writes("out/files/a.zig.kgfi", "KGFI\x02rest");
    try refused(&c, &fake, want);
    fake.after = kit.writes("out/files/a.zig.kgfi", "not an index at all");
    try refused(&c, &fake, want);
    fake.after = kit.writes("out/files/a.zig.kgfi", "KGFI\x01");
    try c.tmp.dir.deleteTree("out");
    const ok = kit.runDriver(&c, &fake, try kit.driverArgs(&c, &tail));
    try t.expectEqual(@as(u8, 0), ok.status);
}

const flags = [_][]const u8{ "--language", "zig", "--package", "p", "--files-out", "out/files", "--syms-out", "out/public.syms", "--key-out", "out/graph.key" };

/// The flags of a run with `indexer` as its indexer, then `rest`.
fn argsWith(c: *kit.Case, indexer: []const u8, rest: []const []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    try all.appendSlice(c.a(), &.{ "--indexer", indexer });
    try all.appendSlice(c.a(), &flags);
    try all.appendSlice(c.a(), rest);
    return all.items;
}

test "an input that cannot be read or does not parse is refused naming it, before the indexer is started" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    var fake = kit.Fake{ .c = &c };
    try expectRefusedWith(&fake, try argsWith(&c, "nope", &.{}), "graph_index: cannot read the indexer nope: FileNotFound\n");
    try expectRefusedWith(&fake, try argsWith(&c, "tool/indexer", &.{ "--src", "a.zig=src/nope.zig" }), "graph_index: cannot read the source src/nope.zig: FileNotFound\n");
    try expectRefusedWith(&fake, try argsWith(&c, "tool/indexer", &.{ "--dep-syms", "nope.syms" }), "graph_index: cannot read the --dep-syms file nope.syms: FileNotFound\n");
    try c.put("bad.syms", "nonsense\n");
    try expectRefusedWith(&fake, try argsWith(&c, "tool/indexer", &.{ "--dep-syms", "dep1.syms", "--dep-syms", "bad.syms" }), "graph_index: the --dep-syms file bad.syms: line 1: the first line must be `public.syms 1`\n");
    try c.put("unsorted.syms", "public.syms 1\nbuildrules . d . m/g().\nbuildrules . d . m/f().\n");
    try expectRefusedWith(&fake, try argsWith(&c, "tool/indexer", &.{ "--dep-syms", "unsorted.syms" }), "graph_index: the --dep-syms file unsorted.syms: line 3: the ids are not sorted: buildrules . d . m/f(). comes after buildrules . d . m/g().\n");
    try expectRefusedWith(&fake, try argsWith(&c, "tool/indexer", &.{ "--doc-json", "nope.json" }), "graph_index: cannot read the --doc-json file nope.json: FileNotFound\n");
    try t.expectEqual(@as(usize, 0), fake.calls);
    try t.expect(!c.exists("out"));
}

test "a source tree that cannot be read is refused: a missing directory, a link to nothing" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    var fake = kit.Fake{ .c = &c };
    try expectRefusedWith(&fake, try kit.driverArgs(&c, &.{ "--src-tree", "t=nodir" }), "graph_index: cannot read the source tree nodir: FileNotFound\n");
    try c.put("tree/x.zig", "pub fn x() void {}\n");
    try c.tmp.dir.symLink("nowhere.zig", "tree/dangling.zig", .{});
    try expectRefusedWith(&fake, try kit.driverArgs(&c, &.{ "--src-tree", "t=tree" }), "graph_index: cannot read tree/dangling.zig: FileNotFound\n");
    try t.expectEqual(@as(usize, 0), fake.calls);
}

test "outputs that cannot be written are refused: --files-out and --key-out under a file" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    try c.put("blocked", "a file where a directory is wanted");
    var fake = kit.Fake{ .c = &c };
    const files_out = [_][]const u8{ "--language", "zig", "--package", "p", "--indexer", "tool/indexer", "--files-out", "blocked/x", "--syms-out", "out/public.syms", "--key-out", "out/graph.key" };
    try expectRefusedWith(&fake, &files_out, "graph_index: cannot make the directory blocked/x: NotDir\n");
    try t.expectEqual(@as(usize, 0), fake.calls);
    const key_out = [_][]const u8{ "--language", "zig", "--package", "p", "--indexer", "tool/indexer", "--files-out", "out/files", "--syms-out", "out/public.syms", "--key-out", "blocked/key" };
    try expectRefusedWith(&fake, &key_out, "graph_index: cannot make the directory blocked: NotDir\n");
    try t.expectEqual(@as(usize, 1), fake.calls);
}
