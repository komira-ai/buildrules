//! The syntactic indexer (indexer.zig) end to end in a temporary directory: what it prints, the index it writes for each source (one
//! of them in exact bytes, derived by hand), the public.syms it writes, that the same inputs give the same bytes, and the cases of its inputs.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const common = @import("common.zig");
const kgfi = @import("kgfi.zig");
const syms = @import("syms.zig");
const indexer = @import("indexer.zig");

fn args(c: *kit.Case, language: []const u8, tail: []const []const u8) ![]const []const u8 {
    var all: std.ArrayList([]const u8) = .empty;
    try all.appendSlice(c.a(), &.{ "--language", language, "--package", "//pkg:lib", "--files-out", "out/files", "--syms-out", "out/public.syms" });
    try all.appendSlice(c.a(), tail);
    return all.items;
}

test "one source: the bytes of its index, derived by hand" {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("src/m.zig", "pub fn f() void {}\n");
    const r = kit.runIndexer(&c, &.{ "--language", "zig", "--package", "p", "--files-out", "out/files", "--syms-out", "out/public.syms", "--", "m.zig=src/m.zig" });
    try t.expectEqual(@as(u8, 0), r.status);
    try t.expectEqualStrings("read src/m.zig\n", r.out);
    try t.expectEqualStrings("", r.err);
    // The header: field 1 is the sha256 of the source's bytes; field 2 the id `buildrules-syntactic` (20 bytes, 0x14); field 3 the version `1`;
    // field 4 the sha256 of `language zig\n`; field 5 the set digest (the sha256 of 0a 19 0a 14 <id> 12 01 31). 34 + 22 + 3 + 34 + 34 = 127 = 0x7f.
    // The document: the path `m.zig`; one occurrence of 5 + 25 + 2 = 32 bytes (0x20): the range 0, 7, 8 (`f` is at line 0, bytes 7 to 8), the symbol
    // `buildrules . p . m/f().` (23 bytes, 0x17) and the role 1; one symbol information of 2 + 23 + 3 = 28 bytes (0x1c); the language `zig`; the encoding.
    const blob = comptime kit.fromHex("78bff562362630b7d64fc57e67fec15c7b7e6af44fbf25b571f336c2426640cf");
    const lang = comptime kit.fromHex("8daa988056c2d157a70ebad5ca641c63d824e12a6b8ff8d0e239bef26ed6c342");
    const set = comptime kit.fromHex("874b4478da882959fad218297d01c84125f7a24d9c004f964ded4c19cde1af8a");
    const symbol = "buildrules . p . m/f().";
    const want = "KGFI\x01" ++ "\x7f" ++
        "\x0a\x20" ++ blob ++
        "\x12\x14buildrules-syntactic" ++
        "\x1a\x011" ++
        "\x22\x20" ++ lang ++
        "\x2a\x20" ++ set ++
        "\x0a\x05m.zig" ++
        "\x12\x20" ++ "\x0a\x03\x00\x07\x08" ++ "\x12\x17" ++ symbol ++ "\x18\x01" ++
        "\x1a\x1c" ++ "\x0a\x17" ++ symbol ++ "\x32\x01f" ++
        "\x22\x03zig" ++
        "\x30\x01";
    try t.expectEqualSlices(u8, want, try c.get("out/files/m.zig.kgfi"));
    try t.expectEqualStrings("public.syms 1\n" ++ symbol ++ "\n", try c.get("out/public.syms"));
}

const lib_a =
    \\pub fn public() void {}
    \\fn private() void {}
    \\const Local = struct {};
    \\pub const dup = 1;
    \\pub const dup = 2;
    \\
;

test "several sources: private definitions are indexed and not public, a repeated public name is listed once" {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("src/a.zig", lib_a);
    try c.put("src/deep/b.zig", "pub const X = 1;\n");
    const r = kit.runIndexer(&c, try args(&c, "zig", &.{ "--", "graphstore/b.zig=src/deep/b.zig", "graphstore/a.zig=src/a.zig" }));
    try t.expectEqual(@as(u8, 0), r.status);
    // the read lines are in the order the sources were given
    try t.expectEqualStrings("read src/deep/b.zig\nread src/a.zig\n", r.out);
    try t.expectEqualStrings(
        "public.syms 1\n" ++
            "buildrules . //pkg:lib . graphstore/a/dup.\n" ++
            "buildrules . //pkg:lib . graphstore/a/public().\n" ++
            "buildrules . //pkg:lib . graphstore/b/X.\n",
        try c.get("out/public.syms"),
    );
    const index = try c.get("out/files/graphstore/a.zig.kgfi");
    try t.expect(std.mem.startsWith(u8, index, kgfi.magic));
    try t.expect(std.mem.indexOf(u8, index, "buildrules . //pkg:lib . graphstore/a/private().") != null);
    try t.expect(std.mem.indexOf(u8, index, "buildrules . //pkg:lib . graphstore/a/Local#") != null);
    // defined twice: an occurrence and a symbol information for each definition
    try t.expectEqual(@as(usize, 4), std.mem.count(u8, index, "buildrules . //pkg:lib . graphstore/a/dup."));
    try t.expect(c.exists("out/files/graphstore/b.zig.kgfi"));
}

test "the same inputs give the same bytes, in the same directory and in another" {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("src/a.zig", lib_a);
    try c.put("src/b.zig", "pub const X = 1;\n");
    const tail = [_][]const u8{ "--", "a.zig=src/a.zig", "d/b.zig=src/b.zig" };
    const first = kit.runIndexer(&c, try args(&c, "zig", &tail));
    try t.expectEqual(@as(u8, 0), first.status);
    const index_a = try c.get("out/files/a.zig.kgfi");
    const index_b = try c.get("out/files/d/b.zig.kgfi");
    const public = try c.get("out/public.syms");
    const again = kit.runIndexer(&c, try args(&c, "zig", &tail));
    try t.expectEqual(@as(u8, 0), again.status);
    try t.expectEqualStrings(first.out, again.out);
    try t.expectEqualSlices(u8, index_a, try c.get("out/files/a.zig.kgfi"));
    try t.expectEqualSlices(u8, index_b, try c.get("out/files/d/b.zig.kgfi"));
    try t.expectEqualSlices(u8, public, try c.get("out/public.syms"));
    const other = kit.runIndexer(&c, &.{ "--language", "zig", "--package", "//pkg:lib", "--files-out", "other/files", "--syms-out", "other/public.syms", "--", "a.zig=src/a.zig", "d/b.zig=src/b.zig" });
    try t.expectEqual(@as(u8, 0), other.status);
    try t.expectEqualSlices(u8, index_a, try c.get("other/files/a.zig.kgfi"));
    try t.expectEqualSlices(u8, index_b, try c.get("other/files/d/b.zig.kgfi"));
    try t.expectEqualSlices(u8, public, try c.get("other/public.syms"));
}

test "--dep-syms and --doc-json are accepted and not read: no read line, and they need not be there" {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("src/a.zig", "pub fn f() void {}\n");
    const r = kit.runIndexer(&c, try args(&c, "zig", &.{ "--dep-syms", "no/such/dep.syms", "--doc-json", "no/such/doc.json", "--dep-syms", "second", "--", "a.zig=src/a.zig" }));
    try t.expectEqual(@as(u8, 0), r.status);
    try t.expectEqualStrings("read src/a.zig\n", r.out);
}

test "no sources: no index, and a public.syms with only its header" {
    var c = kit.Case.init();
    defer c.deinit();
    for ([_][]const []const u8{ &.{"--"}, &.{} }) |tail| {
        const r = kit.runIndexer(&c, try args(&c, "rust", tail));
        try t.expectEqual(@as(u8, 0), r.status);
        try t.expectEqualStrings("", r.out);
        try t.expectEqualStrings("public.syms 1\n", try c.get("out/public.syms"));
    }
    try t.expect(!c.exists("out/files"));
}

test "each language: its scanner, its language field and its symbol ids" {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("s/lib.rs", "pub fn f() {}\nfn g() {}\n");
    try c.put("s/lib.mojo", "fn f():\n    pass\nfn _g():\n    pass\n");
    try c.put("s/lib.h", "int f(void);\nstatic int g(void) { return 0; }\n#define M 1\n");
    try c.put("s/lib.c", "int f(void) { return 0; }\n");
    const cases = [_]struct { language: []const u8, name: []const u8, path: []const u8, syms: []const u8, field: []const u8 }{
        .{ .language = "rust", .name = "x/lib.rs", .path = "s/lib.rs", .syms = "buildrules . //pkg:lib . x/lib/f().\n", .field = "\x22\x04rust" },
        .{ .language = "mojo", .name = "x/lib.mojo", .path = "s/lib.mojo", .syms = "buildrules . //pkg:lib . x/lib/f().\n", .field = "\x22\x04mojo" },
        .{ .language = "c", .name = "x/lib.h", .path = "s/lib.h", .syms = "buildrules . //pkg:lib . x/lib/M!\nbuildrules . //pkg:lib . x/lib/f().\n", .field = "\x22\x01c" },
        .{ .language = "c", .name = "x/lib.c", .path = "s/lib.c", .syms = "", .field = "\x22\x01c" },
    };
    for (cases) |case| {
        const name_path = try std.fmt.allocPrint(c.a(), "{s}={s}", .{ case.name, case.path });
        const r = kit.runIndexer(&c, try args(&c, case.language, &.{ "--", name_path }));
        try t.expectEqual(@as(u8, 0), r.status);
        try t.expectEqualStrings(try std.fmt.allocPrint(c.a(), "public.syms 1\n{s}", .{case.syms}), try c.get("out/public.syms"));
        const index = try c.get(try std.fmt.allocPrint(c.a(), "out/files/{s}.kgfi", .{case.name}));
        try t.expect(std.mem.endsWith(u8, index, try std.mem.concat(c.a(), u8, &.{ case.field, "\x30\x01" })));
    }
}

test "a source that cannot be read is refused after its read line, and an index that cannot be written is refused" {
    var c = kit.Case.init();
    defer c.deinit();
    const missing = kit.runIndexer(&c, try args(&c, "zig", &.{ "--", "a.zig=src/nope.zig" }));
    try t.expectEqual(@as(u8, 1), missing.status);
    try t.expectEqualStrings("read src/nope.zig\n", missing.out);
    try t.expectEqualStrings("syntactic: cannot read the source src/nope.zig: FileNotFound\n", missing.err);
    try c.put("src/a.zig", "pub fn f() void {}\n");
    try c.put("blocked", "a file where a directory is wanted");
    const no_dir = kit.runIndexer(&c, &.{ "--language", "zig", "--package", "p", "--files-out", "blocked/files", "--syms-out", "out/public.syms", "--", "a.zig=src/a.zig" });
    try t.expectEqual(@as(u8, 1), no_dir.status);
    try t.expectEqualStrings("syntactic: cannot make the directory blocked/files: NotDir\n", no_dir.err);
    const no_syms = kit.runIndexer(&c, &.{ "--language", "zig", "--package", "p", "--files-out", "out/files", "--syms-out", "blocked/public.syms", "--", "a.zig=src/a.zig" });
    try t.expectEqual(@as(u8, 1), no_syms.status);
    try t.expectEqualStrings("syntactic: cannot make the directory blocked: NotDir\n", no_syms.err);
}

test "stdout that cannot be written ends the run: a write that fails, and a flush that fails" {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("src/a.zig", "pub fn f() void {}\n");
    const tail = [_][]const u8{ "--", "a.zig=src/a.zig" };
    var err = std.Io.Writer.Allocating.init(c.a());
    var closed = kit.failingWriter(&.{});
    try t.expectEqual(@as(u8, 1), kit.runIndexerOn(&c, &closed, &err.writer, try args(&c, "zig", &tail)));
    try t.expectEqualStrings("syntactic: cannot write to stdout\n", err.written());
    var buffer: [64]u8 = undefined;
    var full = kit.failingWriter(&buffer);
    var err2 = std.Io.Writer.Allocating.init(c.a());
    try t.expectEqual(@as(u8, 1), kit.runIndexerOn(&c, &full, &err2.writer, try args(&c, "zig", &tail)));
    try t.expectEqualStrings("syntactic: cannot write to stdout\n", err2.written());
}

test "the process entry point takes its streams as files and its arguments from the caller" {
    var c = kit.Case.init();
    defer c.deinit();
    var out_file = try c.tmp.dir.createFile("stdout", .{});
    defer out_file.close();
    var err_file = try c.tmp.dir.createFile("stderr", .{ .read = true });
    defer err_file.close();
    const status = indexer.process(c.a(), &.{"--bogus"}, out_file, err_file);
    try t.expectEqual(@as(u8, 1), status);
    try t.expectEqualStrings("syntactic: unknown option --bogus\n", try c.get("stderr"));
    try t.expectEqualStrings("", try c.get("stdout"));
}

test "a public.syms the indexer wrote is one the parser accepts" {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("src/a.zig", lib_a);
    const r = kit.runIndexer(&c, try args(&c, "zig", &.{ "--", "a.zig=src/a.zig" }));
    try t.expectEqual(@as(u8, 0), r.status);
    var d = common.Diag{ .a = c.a(), .prefix = "x" };
    const ids = try syms.parse(&d, "public.syms", try c.get("out/public.syms"));
    try t.expectEqual(@as(usize, 2), ids.len);
}
