//! The driver (driver.zig) with an indexer that is the real one run in process: the command line it gives the indexer, the key file it writes (one in
//! exact text), that the key follows the four parts and nothing else, the sources of --src-tree, and what it accepts of the indexer's output.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const driver = @import("driver.zig");

fn expectOk(r: kit.Result) !void {
    try t.expectEqual(@as(u8, 0), r.status);
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings("", r.out);
}

fn expectArgv(f: *const kit.Fake, want: []const []const u8) !void {
    try t.expectEqual(want.len, f.argv.len);
    for (want, f.argv) |w, g| try t.expectEqualStrings(w, g);
}

/// The key file after a run with `tail` after the fixture's flags.
fn keyAfter(c: *kit.Case, tail: []const []const u8) ![]const u8 {
    try c.tmp.dir.deleteTree("out");
    var fake = kit.Fake{ .c = c };
    try expectOk(kit.runDriver(c, &fake, try kit.driverArgs(c, tail)));
    return c.get("out/graph.key");
}

test "the key file for a known input, and the command line the indexer is given" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    // The indexer is `abc`, a.zig is empty, b.zig is `abc`, doc.json is empty; the dependencies are `public.syms 1` and that with one id. The key
    // line is the sha256 of the text above it (printf '...' | sha256sum); the two dep digests are in hex order.
    try c.put("tool/indexer", "abc");
    try c.put("src/a.zig", "");
    try c.put("src/b.zig", "abc");
    try c.put("doc.json", "");
    var fake = kit.Fake{ .c = &c };
    try expectOk(kit.runDriver(&c, &fake, try kit.driverArgs(&c, &.{ "--src", "b.zig=src/b.zig", "--src", "a.zig=src/a.zig", "--dep-syms", "dep2.syms", "--dep-syms", "dep1.syms", "--doc-json", "doc.json" })));
    try expectArgv(&fake, &.{
        "tool/indexer",    "--language",        "zig",             "--package",         "//pkg:lib",
        "--files-out",     "out/files",         "--syms-out",      "out/public.syms",   "--dep-syms",
        "dep2.syms",       "--dep-syms",        "dep1.syms",       "--doc-json",        "doc.json",
        "--",              "a.zig=src/a.zig",   "b.zig=src/b.zig",
    });
    try t.expectEqualStrings(
        "graph.key 1\n" ++
            "indexer ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad\n" ++
            "src e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855 a.zig\n" ++
            "src ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad b.zig\n" ++
            "dep 96263e16b8da69e82c3391131f9551f8f307c847b0c752d461bdc6043813b31d\n" ++
            "dep d8537e11a0d44c64cfafd1c6fa3cab5025b4b1783f6107fe2dea674e13ff607c\n" ++
            "doc e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\n" ++
            "key 2d5123118ca7b4efa296faa76f845b952f071b9b162cb2f9826368a875abb787\n",
        try c.get("out/graph.key"),
    );
    try t.expectEqualStrings("public.syms 1\n", try c.get("out/public.syms"));
    try t.expect(c.exists("out/files/a.zig.kgfi") and c.exists("out/files/b.zig.kgfi"));
}

test "without a doc JSON the key says `doc none`, and the indexer is not given --doc-json" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    var fake = kit.Fake{ .c = &c };
    try expectOk(kit.runDriver(&c, &fake, try kit.driverArgs(&c, &.{ "--src", "a.zig=src/a.zig" })));
    try t.expect(std.mem.indexOf(u8, try c.get("out/graph.key"), "\ndoc none\nkey ") != null);
    for (fake.argv) |arg| try t.expect(!std.mem.eql(u8, arg, "--doc-json") and !std.mem.eql(u8, arg, "--dep-syms"));
    try t.expectEqual(@as(usize, 1), fake.calls);
}

test "the same inputs give the same key and the same outputs, whatever the order of --src and --dep-syms and the paths they are read from" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    const first = try keyAfter(&c, &.{ "--src", "a.zig=src/a.zig", "--src", "b.zig=src/b.zig", "--dep-syms", "dep1.syms", "--dep-syms", "dep2.syms" });
    const index_a = try c.get("out/files/a.zig.kgfi");
    const public = try c.get("out/public.syms");
    try c.put("elsewhere/dep.syms", "public.syms 1\nbuildrules . d . m/f().\n");
    try c.put("elsewhere/a.zig", "pub fn a() void {}\n");
    const second = try keyAfter(&c, &.{ "--src", "b.zig=src/b.zig", "--dep-syms", "elsewhere/dep.syms", "--src", "a.zig=elsewhere/a.zig", "--dep-syms", "dep1.syms" });
    try t.expectEqualStrings(first, second);
    try t.expectEqualSlices(u8, index_a, try c.get("out/files/a.zig.kgfi"));
    try t.expectEqualSlices(u8, public, try c.get("out/public.syms"));
}

test "each of the four parts changes the key" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    const tail = [_][]const u8{ "--src", "a.zig=src/a.zig", "--dep-syms", "dep1.syms", "--doc-json", "doc.json" };
    const base = try keyAfter(&c, &tail);
    try c.put("tool/indexer", "abd");
    const indexer_changed = try keyAfter(&c, &tail);
    try t.expect(!std.mem.eql(u8, base, indexer_changed));
    try c.put("tool/indexer", "abc");
    try c.put("src/a.zig", "pub fn a() void {}\n\n");
    const source_changed = try keyAfter(&c, &tail);
    try t.expect(!std.mem.eql(u8, base, source_changed));
    try c.put("src/a.zig", "pub fn a() void {}\n");
    try c.put("dep1.syms", "public.syms 1\nbuildrules . d . m/g().\n");
    const dep_changed = try keyAfter(&c, &tail);
    try t.expect(!std.mem.eql(u8, base, dep_changed));
    try c.put("dep1.syms", "public.syms 1\n");
    try c.put("doc.json", "{ }");
    const doc_changed = try keyAfter(&c, &tail);
    try t.expect(!std.mem.eql(u8, base, doc_changed));
    try c.put("doc.json", "{}");
    try t.expectEqualStrings(base, try keyAfter(&c, &tail));
    // each key differs from the others
    const keys = [_][]const u8{ base, indexer_changed, source_changed, dep_changed, doc_changed };
    for (keys, 0..) |x, i| for (keys[i + 1 ..]) |y| try t.expect(!std.mem.eql(u8, x, y));
}

test "a source's name is in the key and the path it is read from is not" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    const base = try keyAfter(&c, &.{ "--src", "a.zig=src/a.zig" });
    try c.put("moved/a.zig", "pub fn a() void {}\n");
    try t.expectEqualStrings(base, try keyAfter(&c, &.{ "--src", "a.zig=moved/a.zig" }));
    try t.expect(!std.mem.eql(u8, base, try keyAfter(&c, &.{ "--src", "renamed.zig=src/a.zig" })));
}

test "T21 at the key: a dependency's public.syms changes the key, equal public.syms does not, whatever the dependency's sources" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    // Two dependencies that expose the same public symbols from different bodies (their public.syms is the same text), and one that exposes another.
    try c.put("one/public.syms", "public.syms 1\nbuildrules . d . m/f().\n");
    try c.put("two/public.syms", "public.syms 1\nbuildrules . d . m/f().\n");
    try c.put("three/public.syms", "public.syms 1\nbuildrules . d . m/f().\nbuildrules . d . m/g().\n");
    const one = try keyAfter(&c, &.{ "--src", "u.zig=src/a.zig", "--dep-syms", "one/public.syms" });
    const two = try keyAfter(&c, &.{ "--src", "u.zig=src/a.zig", "--dep-syms", "two/public.syms" });
    const three = try keyAfter(&c, &.{ "--src", "u.zig=src/a.zig", "--dep-syms", "three/public.syms" });
    try t.expectEqualStrings(one, two);
    try t.expect(!std.mem.eql(u8, one, three));
}

test "the package and the language reach the indexer and are not in the key" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    try c.put("src/lib.rs", "pub fn a() {}\n");
    const base = try keyAfter(&c, &.{ "--src", "lib.rs=src/lib.rs" });
    const public = try c.get("out/public.syms");
    var fake = kit.Fake{ .c = &c };
    const other = [_][]const u8{ "--language", "rust", "--package", "//other:pkg", "--indexer", "tool/indexer", "--files-out", "out/files", "--syms-out", "out/public.syms", "--key-out", "out/graph.key", "--src", "lib.rs=src/lib.rs" };
    try expectOk(kit.runDriver(&c, &fake, &other));
    try t.expectEqualStrings(base, try c.get("out/graph.key"));
    try t.expect(!std.mem.eql(u8, public, try c.get("out/public.syms")));
    try t.expectEqualStrings("rust", fake.argv[2]);
    try t.expectEqualStrings("//other:pkg", fake.argv[4]);
}

test "a source tree: every file of the language under it, sorted, named under the tree's name; other files and directories are left out" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    try c.put("tree/x.zig", "pub fn x() void {}\n");
    try c.put("tree/sub/deeper/y.zig", "pub fn y() void {}\n");
    try c.put("tree/sub/notes.txt", "text");
    try c.put("tree/z.rs", "pub fn z() {}\n");
    try c.put("tree/noext", "x");
    try c.tmp.dir.makePath("tree/empty");
    try c.tmp.dir.makePath("tree/dir.zig");
    var fake = kit.Fake{ .c = &c };
    try expectOk(kit.runDriver(&c, &fake, try kit.driverArgs(&c, &.{ "--src-tree", "lib=tree", "--src", "main.zig=src/a.zig" })));
    try expectArgv(&fake, &.{
        "tool/indexer",     "--language",     "zig",
        "--package",        "//pkg:lib",      "--files-out",
        "out/files",        "--syms-out",     "out/public.syms",
        "--",               "lib/sub/deeper/y.zig=tree/sub/deeper/y.zig",
        "lib/x.zig=tree/x.zig",                "main.zig=src/a.zig",
    });
    const key_text = try c.get("out/graph.key");
    try t.expect(std.mem.indexOf(u8, key_text, " lib/sub/deeper/y.zig\nsrc ") != null);
    try t.expect(std.mem.indexOf(u8, key_text, " lib/x.zig\nsrc ") != null);
    try t.expectEqual(@as(usize, 3), std.mem.count(u8, key_text, "\nsrc "));
    try t.expect(c.exists("out/files/lib/sub/deeper/y.zig.kgfi"));
}

test "the extensions of the language pick the files of a tree" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    try c.put("tree/a.h", "int a(void);\n");
    try c.put("tree/a.c", "int a(void) { return 1; }\n");
    try c.put("tree/b.cpp", "int b(void) { return 1; }\n");
    try c.put("tree/c.hpp", "int c(void);\n");
    try c.put("tree/d.rs", "x");
    var fake = kit.Fake{ .c = &c };
    const args = [_][]const u8{ "--language", "c", "--package", "p", "--indexer", "tool/indexer", "--files-out", "out/files", "--syms-out", "out/public.syms", "--key-out", "out/graph.key", "--src-tree", "t=tree" };
    try expectOk(kit.runDriver(&c, &fake, &args));
    try expectArgv(&fake, &.{ "tool/indexer", "--language", "c", "--package", "p", "--files-out", "out/files", "--syms-out", "out/public.syms", "--", "t/a.c=tree/a.c", "t/a.h=tree/a.h", "t/b.cpp=tree/b.cpp", "t/c.hpp=tree/c.hpp" });
}

test "a symbolic link to a file is a source of a tree, and a link to a directory is not" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    try c.put("tree/real.zig", "pub fn r() void {}\n");
    try c.tmp.dir.symLink("real.zig", "tree/link.zig", .{});
    try c.tmp.dir.makePath("tree/d");
    try c.tmp.dir.symLink("d", "tree/dirlink.zig", .{ .is_directory = true });
    var fake = kit.Fake{ .c = &c };
    try expectOk(kit.runDriver(&c, &fake, try kit.driverArgs(&c, &.{ "--src-tree", "t=tree" })));
    try expectArgv(&fake, &.{ "tool/indexer", "--language", "zig", "--package", "//pkg:lib", "--files-out", "out/files", "--syms-out", "out/public.syms", "--", "t/link.zig=tree/link.zig", "t/real.zig=tree/real.zig" });
}

test "an indexer path with no slash is started as ./NAME" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    try c.put("bare", "abc");
    var fake = kit.Fake{ .c = &c };
    const args = [_][]const u8{ "--language", "zig", "--package", "p", "--indexer", "bare", "--files-out", "out/files", "--syms-out", "out/public.syms", "--key-out", "out/graph.key" };
    try expectOk(kit.runDriver(&c, &fake, &args));
    try t.expectEqualStrings("./bare", fake.argv[0]);
}

test "no sources: an empty --files-out, a public.syms with only its header, and a key with no src line" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    const key_text = try keyAfter(&c, &.{});
    try t.expectEqual(@as(usize, 0), std.mem.count(u8, key_text, "src "));
    try t.expectEqualStrings("public.syms 1\n", try c.get("out/public.syms"));
    var dir = try c.tmp.dir.openDir("out/files", .{ .iterate = true });
    defer dir.close();
    var it = dir.iterate();
    try t.expect((try it.next()) == null);
}

test "an indexer may read the dependencies' public.syms and the doc JSON it was given, and may print on stderr" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    var fake = kit.Fake{ .c = &c, .extra_stdout = "read dep1.syms\nread doc.json\nread src/a.zig", .extra_stderr = "a warning\n" };
    const r = kit.runDriver(&c, &fake, try kit.driverArgs(&c, &.{ "--src", "a.zig=src/a.zig", "--dep-syms", "dep1.syms", "--doc-json", "doc.json" }));
    try t.expectEqual(@as(u8, 0), r.status);
    try t.expectEqualStrings("a warning\n", r.err);
    try t.expect(c.exists("out/graph.key"));
}

test "the key is written last: after the indexer ran, not before" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    const Hook = struct {
        fn after(f: *kit.Fake) anyerror!void {
            if (f.c.exists("out/graph.key")) return error.KeyWrittenBeforeTheIndexerRan;
        }
    };
    var fake = kit.Fake{ .c = &c, .after = Hook.after };
    try expectOk(kit.runDriver(&c, &fake, try kit.driverArgs(&c, &.{ "--src", "a.zig=src/a.zig" })));
    try t.expect(c.exists("out/graph.key"));
}

test "the process entry point takes its streams as files and its arguments from the caller" {
    var c = kit.Case.init();
    defer c.deinit();
    var out_file = try c.tmp.dir.createFile("stdout", .{});
    defer out_file.close();
    var err_file = try c.tmp.dir.createFile("stderr", .{ .read = true });
    defer err_file.close();
    try t.expectEqual(@as(u8, 1), @import("driver.zig").process(c.a(), &.{"--bogus"}, out_file, err_file));
    try t.expectEqualStrings("graph_index: unknown option --bogus\n", try c.get("stderr"));
}

test "an indexer's stderr that cannot be repeated on the driver's stderr does not change the outcome" {
    var c = kit.Case.init();
    defer c.deinit();
    try kit.driverFixture(&c);
    var fake = kit.Fake{ .c = &c, .extra_stderr = "a note\n" };
    var out = std.Io.Writer.Allocating.init(c.a());
    var broken = kit.failingWriter(&.{});
    const args = try kit.driverArgs(&c, &.{ "--src", "a.zig=src/a.zig" });
    try t.expectEqual(@as(u8, 0), driver.run(c.io(c.a(), &out.writer, &broken), fake.runner(), args));
    try t.expect(c.exists("out/graph.key"));
}
