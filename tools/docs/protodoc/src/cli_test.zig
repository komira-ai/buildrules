// SPDX-License-Identifier: Apache-2.0
//! cli.zig: the verbs, each refusal of the flag grammar, the files read and written and the exit status of each outcome, two runs that
//! write the same bytes, `--require-comments` and its allow file (undocumented_new_method_fails, allowlist_entry_with_comment_fails,
//! allowlist_shrinks_ok), `catalog` and its flags (`--instructions` and its bounds, `--flags-file` and its lines), and every allocation
//! failing. Each test works in a directory of its
//! own (std.testing.tmpDir) and writes its descriptor set there from code (converge_test.zig).

const std = @import("std");
const cli = @import("cli.zig");
const E = @import("encode_test.zig");
const C = @import("converge_test.zig");
const R = @import("render_md_test.zig");
const S = @import("set_test.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

const usage_text = "usage: protodoc check --descriptors FILE [--out DIR] [--service PKG.SERVICE]... [--require-comments]\n" ++
    "                      [--allow-undocumented FILE] [--max-page-lines N] [--cli-style hk|call|none]\n" ++
    "       protodoc pages --descriptors FILE --out DIR [the flags of check]\n" ++
    "       protodoc catalog --descriptors FILE --server NAME --out FILE [--service PKG.SERVICE]... [--exclude SERVICE/METHOD]...\n" ++
    "                        [--secret-option N] [--cli-style hk|call] [--instructions FILE] [--flags-file FILE]\n";

/// A scratch directory holding the Converge set as `set.binpb`.
const Scratch = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,

    fn init() !Scratch {
        var s: Scratch = .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
        try s.tmp.dir.writeFile(.{ .sub_path = "set.binpb", .data = try C.bytes(s.arena.allocator()) });
        return s;
    }

    fn deinit(self: *Scratch) void {
        self.tmp.cleanup();
        self.arena.deinit();
    }

    fn run(self: *Scratch, args: []const []const u8) !cli.Outcome {
        const a = self.arena.allocator();
        const head = [_][]const u8{"protodoc"};
        return cli.run(a, self.tmp.dir, try std.mem.concat(a, []const u8, &.{ &head, args }));
    }

    fn expect(self: *Scratch, args: []const []const u8, code: u8, stdout: []const u8) !void {
        const got = try self.run(args);
        t.expectEqualStrings(stdout, got.stdout) catch |e| return e;
        try t.expectEqual(code, got.code);
    }

    /// `args` refused with exit 2, the reason `why` and the usage after it.
    fn refused(self: *Scratch, args: []const []const u8, why: []const u8) !void {
        try self.expect(args, 2, try std.mem.concat(self.arena.allocator(), u8, &.{ "protodoc: ", why, "\n", usage_text }));
    }
};

test "cli: the verbs" {
    var s = try Scratch.init();
    defer s.deinit();
    try s.refused(&.{}, "no verb");
    try s.refused(&.{"bogus"}, "unknown verb bogus");
    try s.refused(&.{"catalog"}, "--descriptors is required");
}

test "cli: catalog writes the hand-written catalog of Releases.Converge, and makes the directory of the file" {
    var s = try Scratch.init();
    defer s.deinit();
    const a = s.arena.allocator();
    const d = "--descriptors=set.binpb";
    try s.expect(&.{ "catalog", d, "--server", "hostkeeper", "--out", "mcp/catalog.json" }, 0, "protodoc: wrote mcp/catalog.json, tools: 1\n");
    const golden = @embedFile("testdata/releases_converge.catalog.json");
    try t.expectEqualStrings(golden, try s.tmp.dir.readFileAlloc(a, "mcp/catalog.json", 1 << 20));
    // Every flag of catalog: the service named, the secret option, the hk style, an exclusion of a listed method, a file in the
    // directory itself.
    try s.expect(&.{ "catalog", d, "--server=hostkeeper", "--out=again.json", "--service", "hostkeeper.operator.v1.Releases", "--secret-option", "50000", "--cli-style", "hk" }, 0, "protodoc: wrote again.json, tools: 1\n");
    try t.expectEqualStrings(golden, try s.tmp.dir.readFileAlloc(a, "again.json", 1 << 20));
    try s.expect(&.{ "catalog", d, "--server", "hk", "--out", "none.json", "--exclude", "Releases/Converge", "--exclude=Releases/Converge" }, 0, "protodoc: wrote none.json, tools: 0\n");
    try t.expectEqualStrings("{\n  \"schema\": 1,\n  \"server\": \"hk\",\n  \"tools\": []\n}\n", try s.tmp.dir.readFileAlloc(a, "none.json", 1 << 20));
    try s.expect(&.{ "catalog", d, "--server", "hk", "--out", "call.json", "--cli-style", "call" }, 0, "protodoc: wrote call.json, tools: 1\n");
    const call = try s.tmp.dir.readFileAlloc(a, "call.json", 1 << 20);
    try t.expect(std.mem.indexOf(u8, call, "\"argv\": [\n        \"call\",\n        \"hostkeeper.operator.v1.Releases/Converge\"\n      ],") != null);
}

test "cli: each refusal of catalog's flags is exit 2 with the usage" {
    var s = try Scratch.init();
    defer s.deinit();
    const d = "--descriptors=set.binpb";
    const srv = "--server=hk";
    const out = "--out=c.json";
    try s.refused(&.{ "catalog", d, out }, "--server is required");
    try s.refused(&.{ "catalog", d, srv }, "--out is required");
    try s.refused(&.{ "catalog", d, srv, out, "--cli-style", "none" }, "catalog takes --cli-style hk or call: a tool needs a command line");
    try s.refused(&.{ "catalog", d, srv, out, "--require-comments" }, "--require-comments is not a flag of catalog");
    try s.refused(&.{ "catalog", d, srv, out, "--max-page-lines=3" }, "--max-page-lines is not a flag of catalog");
    try s.refused(&.{ "catalog", d, srv, out, "--allow-undocumented=a.txt" }, "--allow-undocumented is not a flag of catalog");
    try s.refused(&.{ "check", d, srv }, "--server is not a flag of check");
    try s.refused(&.{ "pages", d, "--exclude=A/B" }, "--exclude is not a flag of pages");
    try s.refused(&.{ "check", d, "--secret-option=1" }, "--secret-option is not a flag of check");
    try s.refused(&.{ "catalog", d, srv, out, "--server=x" }, "--server given twice");
    try s.refused(&.{ "catalog", d, srv, out, "--secret-option=1", "--secret-option=2" }, "--secret-option given twice");
    const name = "--server takes a name: 1 to 64 of a-z, 0-9 and -, no - at either end or twice";
    for ([_][]const u8{ "-hk", "hk-", "h--k", "Hk", "h_k", "a" ** 65 }) |bad| {
        try s.refused(&.{ "catalog", d, out, "--server", bad }, name);
    }
    for ([_][]const u8{ "Releases", "/Converge", "Releases/", "a/b/c" }) |bad| {
        try s.refused(&.{ "catalog", d, srv, out, "--exclude", bad }, "--exclude takes SERVICE/METHOD");
    }
    for ([_][]const u8{ "0", "x", "536870912", "-1" }) |bad| {
        try s.refused(&.{ "catalog", d, srv, out, "--secret-option", bad }, "--secret-option takes a field number from 1 to 536870911");
    }
    // The largest field number and the longest name are taken.
    try s.expect(&.{ "catalog", d, out, "--secret-option", "536870911", "--server", "a" ** 64 }, 0, "protodoc: wrote c.json, tools: 1\n");
}

/// What `catalog` writes for the Converge set with no tool and the instructions `text`: the three keys of the file.
fn noToolsWith(a: Allocator, text: []const u8) ![]const u8 {
    return std.mem.concat(a, u8, &.{ "{\n  \"schema\": 1,\n  \"server\": \"hk\",\n  \"instructions\": \"", text, "\",\n  \"tools\": []\n}\n" });
}

test "cli: --instructions puts the text of its file after the server in the catalog; without it the catalog is as before" {
    var s = try Scratch.init();
    defer s.deinit();
    const a = s.arena.allocator();
    const d = "--descriptors=set.binpb";
    try s.tmp.dir.writeFile(.{ .sub_path = "i.md", .data = "Use \"hk\".\nSecond line.\n" });
    try s.expect(&.{ "catalog", d, "--server=hk", "--out=none.json", "--exclude=Releases/Converge", "--instructions", "i.md" }, 0, "protodoc: wrote none.json, tools: 0\n");
    try t.expectEqualStrings(try noToolsWith(a, "Use \\\"hk\\\".\\nSecond line.\\n"), try s.tmp.dir.readFileAlloc(a, "none.json", 1 << 20));
    // With the tool: the golden catalog with one line more, after "server".
    try s.expect(&.{ "catalog", d, "--server=hostkeeper", "--out=full.json", "--instructions=i.md" }, 0, "protodoc: wrote full.json, tools: 1\n");
    const golden = @embedFile("testdata/releases_converge.catalog.json");
    const at = std.mem.indexOf(u8, golden, "  \"tools\": [").?;
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ golden[0..at], "  \"instructions\": \"Use \\\"hk\\\".\\nSecond line.\\n\",\n", golden[at..] }), try s.tmp.dir.readFileAlloc(a, "full.json", 1 << 20));
}

test "cli: --instructions takes 1 to 4096 bytes of UTF-8; anything else is refused, exit 1, and nothing is written" {
    var s = try Scratch.init();
    defer s.deinit();
    const a = s.arena.allocator();
    const base = [_][]const u8{ "catalog", "--descriptors=set.binpb", "--server=hk", "--out=c.json", "--instructions=i.md" };
    // 4096 bytes are taken, one byte or one more is not; the bound counts bytes, not characters.
    try s.tmp.dir.writeFile(.{ .sub_path = "i.md", .data = "x" ** 4096 });
    try s.expect(&base, 0, "protodoc: wrote c.json, tools: 1\n");
    try t.expect(std.mem.indexOf(u8, try s.tmp.dir.readFileAlloc(a, "c.json", 1 << 20), "\"instructions\": \"" ++ "x" ** 4096 ++ "\",\n") != null);
    try s.tmp.dir.writeFile(.{ .sub_path = "i.md", .data = "\xc3\xa9" ** 2048 });
    try s.expect(&base, 0, "protodoc: wrote c.json, tools: 1\n");
    try s.tmp.dir.writeFile(.{ .sub_path = "i.md", .data = "x" });
    try s.expect(&base, 0, "protodoc: wrote c.json, tools: 1\n");
    try s.tmp.dir.deleteFile("c.json");
    try s.tmp.dir.writeFile(.{ .sub_path = "i.md", .data = "x" ** 4097 });
    try s.expect(&base, 1, "protodoc: i.md: the instructions are 4097 bytes; an MCP server's are at most 4096\n");
    try s.tmp.dir.writeFile(.{ .sub_path = "i.md", .data = "\xc3\xa9" ** 2048 ++ "x" });
    try s.expect(&base, 1, "protodoc: i.md: the instructions are 4097 bytes; an MCP server's are at most 4096\n");
    try s.tmp.dir.writeFile(.{ .sub_path = "i.md", .data = "" });
    try s.expect(&base, 1, "protodoc: i.md: the instructions are empty\n");
    for ([_][]const u8{ "ok \xff", "\xc3", "\xed\xa0\x80" }) |bad| {
        try s.tmp.dir.writeFile(.{ .sub_path = "i.md", .data = bad });
        try s.expect(&base, 1, "protodoc: i.md: the instructions are not UTF-8\n");
    }
    try t.expectError(error.FileNotFound, s.tmp.dir.access("c.json", .{}));
    // A file that cannot be read is exit 2, as for the other files.
    try s.expect(&.{ "catalog", "--descriptors=set.binpb", "--server=hk", "--out=c.json", "--instructions=gone.md" }, 2, "protodoc: cannot read gone.md: FileNotFound\n");
    // The flag is given once, has a value, and is a flag of catalog alone.
    try s.refused(&.{ "catalog", "--descriptors=set.binpb", "--server=hk", "--out=c.json", "--instructions=i.md", "--instructions", "j.md" }, "--instructions given twice");
    try s.refused(&.{ "catalog", "--descriptors=set.binpb", "--instructions" }, "--instructions needs a value");
    try s.refused(&.{ "check", "--descriptors=set.binpb", "--instructions=i.md" }, "--instructions is not a flag of check");
    try s.refused(&.{ "pages", "--descriptors=set.binpb", "--out=o", "--flags-file=f.txt" }, "--flags-file is not a flag of pages");
}

test "cli: --flags-file adds the flags of its file as if they were written after the others" {
    var s = try Scratch.init();
    defer s.deinit();
    const a = s.arena.allocator();
    try s.tmp.dir.writeFile(.{ .sub_path = "i.md", .data = "Hi.\n" });
    // Blank lines, CRLF line ends and white space round a line are skipped; a value keeps what is inside it.
    try s.tmp.dir.writeFile(.{ .sub_path = "f.txt", .data = "\n--server=hk\r\n\n  --out=viaflags.json \n\t--instructions=i.md\n--exclude=Releases/Converge\n\n" });
    try s.expect(&.{ "catalog", "--descriptors=set.binpb", "--flags-file=f.txt" }, 0, "protodoc: wrote viaflags.json, tools: 0\n");
    try t.expectEqualStrings(try noToolsWith(a, "Hi.\\n"), try s.tmp.dir.readFileAlloc(a, "viaflags.json", 1 << 20));
    // The file may come first, and a flag may be written in it and on the line, each once; the result is that of the line alone.
    try s.tmp.dir.writeFile(.{ .sub_path = "g.txt", .data = "--server=hostkeeper\n--service=hostkeeper.operator.v1.Releases\n" });
    try s.expect(&.{ "catalog", "--flags-file", "g.txt", "--descriptors=set.binpb", "--out=g.json" }, 0, "protodoc: wrote g.json, tools: 1\n");
    try t.expectEqualStrings(@embedFile("testdata/releases_converge.catalog.json"), try s.tmp.dir.readFileAlloc(a, "g.json", 1 << 20));
    // An empty file adds nothing: what is missing is still missing.
    try s.tmp.dir.writeFile(.{ .sub_path = "e.txt", .data = "" });
    try s.refused(&.{ "catalog", "--descriptors=set.binpb", "--out=c.json", "--flags-file=e.txt" }, "--server is required");
    try s.expect(&.{ "catalog", "--descriptors=set.binpb", "--out=c.json", "--server=hk", "--flags-file=e.txt" }, 0, "protodoc: wrote c.json, tools: 1\n");
}

test "cli: each refusal of --flags-file is exit 2: the file, a line that is not --name=value, a flag given twice or of another verb" {
    var s = try Scratch.init();
    defer s.deinit();
    const base = [_][]const u8{ "catalog", "--descriptors=set.binpb", "--out=c.json", "--flags-file=f.txt" };
    try s.expect(&base, 2, "protodoc: cannot read f.txt: FileNotFound\n");
    // The line is counted from 1, blank lines included.
    const bad = [_]struct { data: []const u8, why: []const u8 }{
        .{ .data = "--server=hk\n\nserver=hk\n", .why = "f.txt:3: a line of a flags file is --name=value" },
        .{ .data = "--server=hk\n--require-comments\n", .why = "f.txt:2: a line of a flags file is --name=value" },
        .{ .data = "-server=hk\n", .why = "f.txt:1: a line of a flags file is --name=value" },
        .{ .data = "--server hk\n", .why = "f.txt:1: a line of a flags file is --name=value" },
        .{ .data = "--server=hk\n--flags-file=g.txt\n", .why = "f.txt:2: a flags file does not name another flags file" },
        .{ .data = "--flags-file=f.txt\n", .why = "f.txt:1: a flags file does not name another flags file" },
        .{ .data = "--server=hk\n--bogus=1\n", .why = "unknown flag --bogus" },
        .{ .data = "--server=hk\n--out=d.json\n", .why = "--out given twice" },
        .{ .data = "--server=hk\n--server=hk\n", .why = "--server given twice" },
        .{ .data = "--server=hk\n--max-page-lines=3\n", .why = "--max-page-lines is not a flag of catalog" },
        .{ .data = "--server=\n", .why = "--server needs a value" },
        .{ .data = "--server=-\n", .why = "--server takes a name: 1 to 64 of a-z, 0-9 and -, no - at either end or twice" },
    };
    for (bad) |c| {
        try s.tmp.dir.writeFile(.{ .sub_path = "f.txt", .data = c.data });
        try s.refused(&base, c.why);
    }
    // A flag of the line and the same flag of the file are given twice; the flag of the file given on the line twice is too.
    try s.tmp.dir.writeFile(.{ .sub_path = "f.txt", .data = "--server=hk\n" });
    try s.refused(&.{ "catalog", "--descriptors=set.binpb", "--out=c.json", "--server=hk", "--flags-file=f.txt" }, "--server given twice");
    try s.refused(&.{ "catalog", "--descriptors=set.binpb", "--out=c.json", "--flags-file=f.txt", "--flags-file=f.txt" }, "--flags-file given twice");
    try s.refused(&.{ "catalog", "--descriptors=set.binpb", "--flags-file" }, "--flags-file needs a value");
    try s.refused(&.{ "check", "--descriptors=set.binpb", "--flags-file=f.txt" }, "--flags-file is not a flag of check");
    try t.expectError(error.FileNotFound, s.tmp.dir.access("c.json", .{}));
}

/// A set whose one method, ACCESS_READ, takes and gives a message with two fields of one JSON name (`a_b` and `aB`).
fn twinSet(a: Allocator) ![]u8 {
    return R.file(a, "a.proto", "a", &.{
        try R.message(a, "Twin", &.{
            try R.field(a, "a_b", 1, S.optional_label, S.string_type, "", &.{}),
            try R.field(a, "aB", 2, S.optional_label, S.string_type, "", &.{}),
        }),
        try R.service(a, "S", &.{try R.rpc(a, "Get", ".a.Twin", ".a.Twin", &.{try E.msg(a, 4, &.{try E.int(a, 50300, 1)})})}),
    });
}

test "cli: catalog refusals are exit 1 and write nothing; a set the schemas refuse is exit 1; a file that cannot be written is exit 2" {
    var s = try Scratch.init();
    defer s.deinit();
    const a = s.arena.allocator();
    const d = "--descriptors=set.binpb";
    try s.expect(&.{ "catalog", d, "--server=hk", "--out=c.json", "--exclude=Releases/Gone" }, 1, "protodoc: Releases/Gone: excluded, but it is no method of the services listed\n");
    try t.expectError(error.FileNotFound, s.tmp.dir.access("c.json", .{}));
    // Two fields of one JSON name in a request: the schema is refused, never guessed at.
    try s.tmp.dir.writeFile(.{ .sub_path = "twin.binpb", .data = try twinSet(a) });
    try s.expect(&.{ "catalog", "--descriptors=twin.binpb", "--server=hk", "--out=c.json" }, 1, "protodoc: twin.binpb: DuplicateJsonName\n");
    // A set that cannot be read is exit 2, as for the other verbs.
    try s.expect(&.{ "catalog", "--descriptors=gone.binpb", "--server=hk", "--out=c.json" }, 2, "protodoc: cannot read gone.binpb: FileNotFound\n");
    // The directory of the file is a file; the file is a directory.
    const parent = try s.run(&.{ "catalog", d, "--server=hk", "--out=set.binpb/c.json" });
    try t.expectEqual(@as(u8, 2), parent.code);
    try t.expect(std.mem.startsWith(u8, parent.stdout, "protodoc: cannot make set.binpb: "));
    try s.tmp.dir.makePath("taken.json");
    const file = try s.run(&.{ "catalog", d, "--server=hk", "--out=taken.json" });
    try t.expectEqual(@as(u8, 2), file.code);
    try t.expect(std.mem.startsWith(u8, file.stdout, "protodoc: cannot write taken.json: "));
}

test "cli: each refusal of the flag grammar is exit 2 with the usage" {
    var s = try Scratch.init();
    defer s.deinit();
    const d = "--descriptors=set.binpb";
    try s.refused(&.{ "check", d, "--bogus", "x" }, "unknown flag --bogus");
    try s.refused(&.{ "check", d, "--bogus=x" }, "unknown flag --bogus");
    try s.refused(&.{ "check", d, "descriptors" }, "unknown flag descriptors");
    try s.refused(&.{ "check", d, "--descriptors", "set.binpb" }, "--descriptors given twice");
    try s.refused(&.{ "check", d, "--require-comments", "--require-comments" }, "--require-comments given twice");
    try s.refused(&.{ "check", d, "--out" }, "--out needs a value");
    try s.refused(&.{ "check", d, "--out=" }, "--out needs a value");
    try s.refused(&.{ "check", d, "--require-comments=yes" }, "--require-comments takes no value");
    for ([_][]const u8{ "0", "12a", "+5", "-1", "1_200", "99999999999999999999999" }) |bad| {
        try s.refused(&.{ "check", d, "--max-page-lines", bad }, "--max-page-lines takes a whole number above 0");
    }
    try s.refused(&.{ "check", d, "--cli-style", "js" }, "--cli-style takes hk, call or none");
    try s.refused(&.{"check"}, "--descriptors is required");
    try s.refused(&.{ "pages", d }, "--out is required");
    try s.refused(&.{ "check", d, "--allow-undocumented", "allow.txt" }, "--allow-undocumented needs --require-comments");
    try s.refused(&.{ "check", d, "--service", "hostkeeper.operator.v1.Nope" }, "--service hostkeeper.operator.v1.Nope names nothing in set.binpb");
    try s.refused(&.{ "check", d, "--service", "hostkeeper.operator.v1.Convergence" }, "--service hostkeeper.operator.v1.Convergence is a message, not a service");
}

test "cli: check renders every page and writes nothing; pages writes them" {
    var s = try Scratch.init();
    defer s.deinit();
    const a = s.arena.allocator();
    try s.expect(&.{ "check", "--descriptors", "set.binpb", "--out", "out" }, 0, "protodoc: 7 pages, nothing refused\n");
    try t.expectError(error.FileNotFound, s.tmp.dir.access("out", .{}));
    try s.expect(&.{ "pages", "--descriptors", "set.binpb", "--out", "out/api", "--max-page-lines", "1200", "--cli-style", "hk" }, 0, "protodoc: wrote 7 pages\n");
    try t.expectEqualStrings(@embedFile("testdata/releases_converge.md"), try s.tmp.dir.readFileAlloc(a, "out/api/Releases/Converge.md", 1 << 20));
    try s.tmp.dir.access("out/api/Releases.md", .{});
    try s.tmp.dir.access("out/api/hostkeeper.operator.v1.md", .{});
    try t.expectEqualStrings(@embedFile("testdata/hostkeeper.operator.v1.Convergence.md"), try s.tmp.dir.readFileAlloc(a, "out/api/hostkeeper.operator.v1/Convergence.md", 1 << 20));
    // --service names the services to write; given twice it is one service.
    const svc = "--service=hostkeeper.operator.v1.Releases";
    try s.expect(&.{ "check", "--descriptors", "set.binpb", svc, svc }, 0, "protodoc: 7 pages, nothing refused\n");
}

/// Every file under `dir`, by path, with its bytes: `path\n<bytes>\n` each, by path.
fn tree(a: Allocator, dir: std.fs.Dir) ![]const u8 {
    var walker = try dir.walk(a);
    var entries: std.ArrayList([]const u8) = .empty;
    while (try walker.next()) |entry| {
        if (entry.kind != .file) continue;
        const bytes = try dir.readFileAlloc(a, entry.path, 1 << 20);
        try entries.append(a, try std.mem.concat(a, u8, &.{ entry.path, "\n", bytes, "\n" }));
    }
    std.mem.sort([]const u8, entries.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    return std.mem.concat(a, u8, entries.items);
}

test "two_run_equality" {
    var s = try Scratch.init();
    defer s.deinit();
    const a = s.arena.allocator();
    // Two runs of pages over the same set, into two directories, write the same files with the same bytes.
    try s.expect(&.{ "pages", "--descriptors", "set.binpb", "--out", "one" }, 0, "protodoc: wrote 7 pages\n");
    try s.expect(&.{ "pages", "--descriptors", "set.binpb", "--out", "two" }, 0, "protodoc: wrote 7 pages\n");
    var one = try s.tmp.dir.openDir("one", .{ .iterate = true });
    defer one.close();
    var two = try s.tmp.dir.openDir("two", .{ .iterate = true });
    defer two.close();
    const first = try tree(a, one);
    try t.expectEqualStrings(first, try tree(a, two));
    try t.expect(std.mem.startsWith(u8, first, "Releases.md\n# Releases\n"));
}

test "cli: a set that cannot be read, decoded or resolved, and a page over the cap" {
    var s = try Scratch.init();
    defer s.deinit();
    const a = s.arena.allocator();
    try s.expect(&.{ "check", "--descriptors", "missing.binpb" }, 2, "protodoc: cannot read missing.binpb: FileNotFound\n");
    try s.tmp.dir.writeFile(.{ .sub_path = "bad.binpb", .data = "\xff" });
    try s.expect(&.{ "check", "--descriptors", "bad.binpb" }, 1, "protodoc: bad.binpb: not a FileDescriptorSet: TruncatedVarint\n");
    const unresolved = try R.file(a, "a.proto", "a", &.{try R.message(a, "M", &.{try R.field(a, "x", 1, S.optional_label, S.message_type, ".a.Gone", &.{})})});
    try s.tmp.dir.writeFile(.{ .sub_path = "unresolved.binpb", .data = unresolved });
    try s.expect(&.{ "check", "--descriptors", "unresolved.binpb" }, 1, "protodoc: unresolved.binpb: a.M.x: type_name \".a.Gone\" resolves to nothing\n");
    try s.expect(&.{ "pages", "--descriptors", "set.binpb", "--out", "out", "--max-page-lines", "18" }, 1, "protodoc: Releases/Converge.md: 19 lines, over the cap of 18 (--max-page-lines)\n");
    try t.expectError(error.FileNotFound, s.tmp.dir.access("out", .{}));
}

test "cli: --require-comments refuses each element shown with no comment, unless the allow file lists it; the list only shrinks" {
    var s = try Scratch.init();
    defer s.deinit();
    const d = "--descriptors=set.binpb";
    const p = "protodoc: undocumented-new: hostkeeper.operator.v1.";
    const missing = " no comment in the proto, and not listed by --allow-undocumented (--require-comments)\n";
    try s.expect(&.{ "pages", d, "--out", "out", "--require-comments" }, 1, p ++ "CONVERGENCE_STATE_UNSPECIFIED:" ++ missing ++
        p ++ "ConvergeRequest.service:" ++ missing ++
        p ++ "ConvergeRequest:" ++ missing ++
        p ++ "ConvergeResponse.convergence:" ++ missing ++
        p ++ "ConvergeResponse:" ++ missing ++
        p ++ "Convergence.state:" ++ missing ++
        p ++ "Convergence:" ++ missing ++
        p ++ "ConvergenceState:" ++ missing);
    try t.expectError(error.FileNotFound, s.tmp.dir.access("out", .{}));
    // Every one listed (with a comment line, a blank line and a CRLF line end): nothing is refused, and the pages are written.
    const all = "# Elements with no comment yet.\n\n" ++
        "hostkeeper.operator.v1.CONVERGENCE_STATE_UNSPECIFIED\r\nhostkeeper.operator.v1.ConvergeRequest\n" ++
        "hostkeeper.operator.v1.ConvergeRequest.service\nhostkeeper.operator.v1.ConvergeResponse\n" ++
        "hostkeeper.operator.v1.ConvergeResponse.convergence\nhostkeeper.operator.v1.Convergence\n" ++
        "hostkeeper.operator.v1.Convergence.state\n  hostkeeper.operator.v1.ConvergenceState  \n";
    try s.tmp.dir.writeFile(.{ .sub_path = "allow.txt", .data = all });
    try s.expect(&.{ "pages", d, "--out", "out", "--require-comments", "--allow-undocumented", "allow.txt" }, 0, "protodoc: wrote 7 pages\n");
    // A listed name that has a comment, or that names nothing, is refused: the list only shrinks.
    try s.tmp.dir.writeFile(.{ .sub_path = "allow.txt", .data = all ++ "hostkeeper.operator.v1.ConvergeRequest.host_group\nacme.Gone\n" });
    try s.expect(&.{ "check", d, "--require-comments", "--allow-undocumented", "allow.txt" }, 1, "protodoc: allowlist-stale: acme.Gone: listed in allow.txt but names nothing in the descriptor set\n" ++
        "protodoc: allowlist-stale: hostkeeper.operator.v1.ConvergeRequest.host_group: listed in allow.txt but is not shown without a comment: take it off the list\n");
    try s.expect(&.{ "check", d, "--require-comments", "--allow-undocumented", "gone.txt" }, 2, "protodoc: cannot read gone.txt: FileNotFound\n");
}

/// A set of one service, `acme.v1.Greeter`, with the methods Hello and Wave and their two messages: every element has a comment but
/// Wave, which has one only when `wave_documented`.
fn greeterSet(a: Allocator, wave_documented: bool) ![]u8 {
    return R.file(a, "greeter.proto", "acme.v1", &.{
        try R.message(a, "Req", &.{try R.field(a, "name", 1, S.optional_label, S.string_type, "", &.{})}),
        try R.message(a, "Reply", &.{try R.field(a, "text", 1, S.optional_label, S.string_type, "", &.{})}),
        try R.service(a, "Greeter", &.{
            try R.rpc(a, "Hello", ".acme.v1.Req", ".acme.v1.Reply", &.{}),
            try R.rpc(a, "Wave", ".acme.v1.Req", ".acme.v1.Reply", &.{}),
        }),
        try E.msg(a, 9, &.{
            try R.doc(a, &.{ 4, 0 }, " A request.\n"),
            try R.doc(a, &.{ 4, 0, 2, 0 }, " Who.\n"),
            try R.doc(a, &.{ 4, 1 }, " A reply.\n"),
            try R.doc(a, &.{ 4, 1, 2, 0 }, " What.\n"),
            try R.doc(a, &.{ 6, 0 }, " Greets.\n"),
            try R.doc(a, &.{ 6, 0, 2, 0 }, " Says hello.\n"),
            if (wave_documented) try R.doc(a, &.{ 6, 0, 2, 1 }, " Waves.\n") else "",
        }),
    });
}

const wave_missing = "protodoc: undocumented-new: acme.v1.Greeter.Wave: no comment in the proto, and not listed by --allow-undocumented " ++
    "(--require-comments)\n";

test "undocumented_new_method_fails" {
    var s = try Scratch.init();
    defer s.deinit();
    try s.tmp.dir.writeFile(.{ .sub_path = "greeter.binpb", .data = try greeterSet(s.arena.allocator(), false) });
    // A method added with no comment is refused, with no allow file and with one that does not list it; nothing is written.
    try s.expect(&.{ "pages", "--descriptors=greeter.binpb", "--out=out", "--require-comments" }, 1, wave_missing);
    try s.tmp.dir.writeFile(.{ .sub_path = "allow.txt", .data = "# Nothing is left undocumented.\n" });
    try s.expect(&.{ "pages", "--descriptors=greeter.binpb", "--out=out", "--require-comments", "--allow-undocumented=allow.txt" }, 1, wave_missing);
    try t.expectError(error.FileNotFound, s.tmp.dir.access("out", .{}));
    // Without --require-comments the same set is written, the method shown with no comment.
    try s.expect(&.{ "pages", "--descriptors=greeter.binpb", "--out=out" }, 0, "protodoc: wrote 6 pages\n");
}

test "allowlist_entry_with_comment_fails" {
    var s = try Scratch.init();
    defer s.deinit();
    try s.tmp.dir.writeFile(.{ .sub_path = "greeter.binpb", .data = try greeterSet(s.arena.allocator(), true) });
    // Wave has its comment now, and the allow file still lists it: the list must shrink with it.
    try s.tmp.dir.writeFile(.{ .sub_path = "allow.txt", .data = "acme.v1.Greeter.Wave\n" });
    try s.expect(&.{ "pages", "--descriptors=greeter.binpb", "--out=out", "--require-comments", "--allow-undocumented=allow.txt" }, 1, "protodoc: allowlist-stale: " ++
        "acme.v1.Greeter.Wave: listed in allow.txt but is not shown without a comment: take it off the list\n");
    try t.expectError(error.FileNotFound, s.tmp.dir.access("out", .{}));
}

test "allowlist_shrinks_ok" {
    var s = try Scratch.init();
    defer s.deinit();
    const a = s.arena.allocator();
    // Wave has no comment and the allow file lists it: nothing is refused.
    try s.tmp.dir.writeFile(.{ .sub_path = "greeter.binpb", .data = try greeterSet(a, false) });
    try s.tmp.dir.writeFile(.{ .sub_path = "allow.txt", .data = "acme.v1.Greeter.Wave\n" });
    try s.expect(&.{ "check", "--descriptors=greeter.binpb", "--require-comments", "--allow-undocumented=allow.txt" }, 0, "protodoc: 6 pages, nothing refused\n");
    // Wave gets its comment and its line leaves the file: the shorter list passes, and the pages are written.
    try s.tmp.dir.writeFile(.{ .sub_path = "greeter.binpb", .data = try greeterSet(a, true) });
    try s.tmp.dir.writeFile(.{ .sub_path = "allow.txt", .data = "# Nothing is left undocumented.\n" });
    try s.expect(&.{ "pages", "--descriptors=greeter.binpb", "--out=out", "--require-comments", "--allow-undocumented=allow.txt" }, 0, "protodoc: wrote 6 pages\n");
    try s.tmp.dir.access("out/Greeter/Wave.md", .{});
}

test "cli: an output directory, a page directory or a page that cannot be written is exit 2" {
    var s = try Scratch.init();
    defer s.deinit();
    const d = "--descriptors=set.binpb";
    try s.tmp.dir.writeFile(.{ .sub_path = "file", .data = "" });
    const out_file = try s.run(&.{ "pages", d, "--out", "file/out" });
    try t.expectEqual(@as(u8, 2), out_file.code);
    try t.expect(std.mem.startsWith(u8, out_file.stdout, "protodoc: cannot make file/out: "));
    try s.tmp.dir.makePath("blocked");
    try s.tmp.dir.writeFile(.{ .sub_path = "blocked/Releases", .data = "" });
    const sub = try s.run(&.{ "pages", d, "--out", "blocked" });
    try t.expectEqual(@as(u8, 2), sub.code);
    try t.expect(std.mem.startsWith(u8, sub.stdout, "protodoc: cannot make blocked/Releases: "));
    try s.tmp.dir.makePath("taken/Releases.md");
    const page = try s.run(&.{ "pages", d, "--out", "taken" });
    try t.expectEqual(@as(u8, 2), page.code);
    try t.expect(std.mem.startsWith(u8, page.stdout, "protodoc: cannot write taken/Releases.md: "));
}

fn runIn(alloc: Allocator, dir: std.fs.Dir, args: []const []const u8, code: u8) !void {
    const got = try cli.run(alloc, dir, args);
    try t.expectEqual(code, got.code);
}

test "cli: each allocation failing returns error.OutOfMemory, on every path" {
    var s = try Scratch.init();
    defer s.deinit();
    const dir = s.tmp.dir;
    try dir.writeFile(.{ .sub_path = "allow.txt", .data = "hostkeeper.operator.v1.Convergence\n# x\n\nacme.Gone\n" });
    try dir.writeFile(.{ .sub_path = "bad.binpb", .data = "\xff" });
    try dir.writeFile(.{ .sub_path = "i.md", .data = "Use it.\n" });
    try dir.writeFile(.{ .sub_path = "i_empty.md", .data = "" });
    try dir.writeFile(.{ .sub_path = "i_over.md", .data = "x" ** 4097 });
    try dir.writeFile(.{ .sub_path = "i_bad.md", .data = "\xff" });
    try dir.writeFile(.{ .sub_path = "f_ok.txt", .data = "--server=hk\n\n--instructions=i.md\n" });
    try dir.writeFile(.{ .sub_path = "f_line.txt", .data = "--server=hk\nserver\n" });
    try dir.writeFile(.{ .sub_path = "f_nest.txt", .data = "--flags-file=f_ok.txt\n" });
    try dir.writeFile(.{ .sub_path = "f_dup.txt", .data = "--server=hk\n" });
    try dir.makePath("blocked");
    try dir.writeFile(.{ .sub_path = "blocked/Releases", .data = "" });
    try dir.makePath("taken/Releases.md");
    try dir.writeFile(.{ .sub_path = "unresolved.binpb", .data = try R.file(s.arena.allocator(), "a.proto", "a", &.{try R.message(s.arena.allocator(), "M", &.{try R.field(s.arena.allocator(), "x", 1, S.optional_label, S.message_type, ".a.Gone", &.{})})}) });
    try dir.writeFile(.{ .sub_path = "twin.binpb", .data = try twinSet(s.arena.allocator()) });
    const cases = [_]struct { args: []const []const u8, code: u8 }{
        .{ .args = &.{ "protodoc", "pages", "--descriptors", "set.binpb", "--out", "oom", "--service", "hostkeeper.operator.v1.Releases" }, .code = 0 },
        .{ .args = &.{ "protodoc", "check", "--descriptors=set.binpb", "--require-comments", "--allow-undocumented=allow.txt", "--cli-style=none", "--max-page-lines=1000" }, .code = 1 },
        .{ .args = &.{ "protodoc", "check", "--descriptors", "set.binpb", "--max-page-lines", "3" }, .code = 1 },
        .{ .args = &.{ "protodoc", "check", "--descriptors", "bad.binpb" }, .code = 1 },
        .{ .args = &.{ "protodoc", "check", "--descriptors", "unresolved.binpb" }, .code = 1 },
        .{ .args = &.{ "protodoc", "check", "--descriptors", "missing.binpb" }, .code = 2 },
        .{ .args = &.{ "protodoc", "check", "--descriptors", "set.binpb", "--service", "x.Y" }, .code = 2 },
        .{ .args = &.{ "protodoc", "check", "--descriptors", "set.binpb", "--service", "hostkeeper.operator.v1.Convergence" }, .code = 2 },
        .{ .args = &.{ "protodoc", "check", "--descriptors", "set.binpb", "--require-comments", "--allow-undocumented", "gone.txt" }, .code = 2 },
        .{ .args = &.{ "protodoc", "pages", "--descriptors", "set.binpb", "--out", "set.binpb/x" }, .code = 2 },
        .{ .args = &.{ "protodoc", "check", "--descriptors", "set.binpb" }, .code = 0 },
        .{ .args = &.{ "protodoc", "pages", "--descriptors", "set.binpb", "--out", "blocked" }, .code = 2 },
        .{ .args = &.{ "protodoc", "pages", "--descriptors", "set.binpb", "--out", "taken" }, .code = 2 },
        .{ .args = &.{ "protodoc", "check", "--bogus" }, .code = 2 },
        .{ .args = &.{ "protodoc", "check", "--out" }, .code = 2 },
        .{ .args = &.{ "protodoc", "check", "--out=" }, .code = 2 },
        .{ .args = &.{ "protodoc", "check", "--out=a", "--out=b" }, .code = 2 },
        .{ .args = &.{ "protodoc", "check", "--require-comments=x" }, .code = 2 },
        .{ .args = &.{ "protodoc", "check", "--max-page-lines=x" }, .code = 2 },
        .{ .args = &.{ "protodoc", "check", "--cli-style=x" }, .code = 2 },
        .{ .args = &.{ "protodoc", "bogus" }, .code = 2 },
        .{ .args = &.{"protodoc"}, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--server=hk", "--out=oom/c.json", "--secret-option=50000", "--cli-style=call" }, .code = 0 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--server=hk", "--out=c.json", "--exclude=Releases/Gone" }, .code = 1 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=bad.binpb", "--server=hk", "--out=c.json" }, .code = 1 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--server=hk", "--out=set.binpb/c.json" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--server=hk", "--out=taken" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--require-comments" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--server=-" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--exclude=x" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--secret-option=0" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--out=c.json" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--server=hk" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--server=hk", "--out=c.json", "--cli-style=none" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=twin.binpb", "--server=hk", "--out=c.json" }, .code = 1 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--server=hk", "--out=oom/i.json", "--instructions=i.md" }, .code = 0 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--server=hk", "--out=c.json", "--instructions=i_empty.md" }, .code = 1 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--server=hk", "--out=c.json", "--instructions=i_over.md" }, .code = 1 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--server=hk", "--out=c.json", "--instructions=i_bad.md" }, .code = 1 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--server=hk", "--out=c.json", "--instructions=gone.md" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--out=oom/f.json", "--flags-file=f_ok.txt" }, .code = 0 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--out=c.json", "--flags-file=f_line.txt" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--out=c.json", "--flags-file=f_nest.txt" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--out=c.json", "--flags-file=f_dup.txt", "--server=hk" }, .code = 2 },
        .{ .args = &.{ "protodoc", "catalog", "--descriptors=set.binpb", "--out=c.json", "--flags-file=gone.txt" }, .code = 2 },
    };
    for (cases) |c| try E.everyAllocationFails(runIn, .{ dir, c.args, c.code });
}
