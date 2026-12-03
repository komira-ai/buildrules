// SPDX-License-Identifier: Apache-2.0
//! cli.zig: the verbs, each refusal of the flag grammar, the files read and written and the exit status of each outcome, two runs that
//! write the same bytes, `--require-comments` and its allow file, and every allocation failing. Each test works in a directory of its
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
    "       protodoc catalog\n";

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

test "cli: the verbs; catalog is not implemented" {
    var s = try Scratch.init();
    defer s.deinit();
    try s.refused(&.{}, "no verb");
    try s.refused(&.{"bogus"}, "unknown verb bogus");
    try s.expect(&.{ "catalog", "--descriptors", "set.binpb" }, 2, "protodoc: catalog is not implemented\n");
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
    try s.expect(&.{ "check", "--descriptors", "set.binpb", "--out", "out" }, 0, "protodoc: 3 pages, nothing refused\n");
    try t.expectError(error.FileNotFound, s.tmp.dir.access("out", .{}));
    try s.expect(&.{ "pages", "--descriptors", "set.binpb", "--out", "out/api", "--max-page-lines", "1200", "--cli-style", "hk" }, 0, "protodoc: wrote 3 pages\n");
    try t.expectEqualStrings(@embedFile("testdata/releases_converge.md"), try s.tmp.dir.readFileAlloc(a, "out/api/Releases/Converge.md", 1 << 20));
    try s.tmp.dir.access("out/api/Releases.md", .{});
    try s.tmp.dir.access("out/api/hostkeeper.operator.v1.md", .{});
    // --service names the services to write; given twice it is one service.
    const svc = "--service=hostkeeper.operator.v1.Releases";
    try s.expect(&.{ "check", "--descriptors", "set.binpb", svc, svc }, 0, "protodoc: 3 pages, nothing refused\n");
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
    try s.expect(&.{ "pages", "--descriptors", "set.binpb", "--out", "one" }, 0, "protodoc: wrote 3 pages\n");
    try s.expect(&.{ "pages", "--descriptors", "set.binpb", "--out", "two" }, 0, "protodoc: wrote 3 pages\n");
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
    const p = "protodoc: hostkeeper.operator.v1.";
    const missing = " no comment in the proto (--require-comments)\n";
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
    try s.expect(&.{ "pages", d, "--out", "out", "--require-comments", "--allow-undocumented", "allow.txt" }, 0, "protodoc: wrote 3 pages\n");
    // A listed name that has a comment, or that names nothing, is refused: the list only shrinks.
    try s.tmp.dir.writeFile(.{ .sub_path = "allow.txt", .data = all ++ "hostkeeper.operator.v1.ConvergeRequest.host_group\nacme.Gone\n" });
    try s.expect(&.{ "check", d, "--require-comments", "--allow-undocumented", "allow.txt" }, 1, "protodoc: acme.Gone: listed in allow.txt but names nothing in the descriptor set\n" ++
        p ++ "ConvergeRequest.host_group: listed in allow.txt but is not shown without a comment: take it off the list\n");
    try s.expect(&.{ "check", d, "--require-comments", "--allow-undocumented", "gone.txt" }, 2, "protodoc: cannot read gone.txt: FileNotFound\n");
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
    try dir.makePath("blocked");
    try dir.writeFile(.{ .sub_path = "blocked/Releases", .data = "" });
    try dir.makePath("taken/Releases.md");
    try dir.writeFile(.{ .sub_path = "unresolved.binpb", .data = try R.file(s.arena.allocator(), "a.proto", "a", &.{try R.message(s.arena.allocator(), "M", &.{try R.field(s.arena.allocator(), "x", 1, S.optional_label, S.message_type, ".a.Gone", &.{})})}) });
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
    };
    for (cases) |c| try E.everyAllocationFails(runIn, .{ dir, c.args, c.code });
}
