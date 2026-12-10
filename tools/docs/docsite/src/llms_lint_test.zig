//! llms_lint.zig: each fixture dist of testdata/llms_lint refused with exactly its own code (and the clean one not at all), what
//! each rule takes and what it refuses at its boundaries, the messages, the order of the refusals, a dist read from disk and one
//! that cannot be read, and every allocation failing.

const std = @import("std");
const lint = @import("llms_lint.zig");
const t = std.testing;

const L = "llms.txt";
const F = "llms-full.txt";

/// A refusal expected: its code, file and line.
const W = struct { code: lint.Code, file: []const u8, line: u32 };

fn r(code: lint.Code, file: []const u8, line: u32) W {
    return .{ .code = code, .file = file, .line = line };
}

// ---- the fixtures ------------------------------------------------------------------------------------------------------------

fn fixture(comptime name: []const u8) [8]lint.File {
    const dir = "testdata/llms_lint/" ++ name ++ "/";
    return .{
        .{ .path = "llms.txt", .bytes = @embedFile(dir ++ "llms.txt") },
        .{ .path = "llms-full.txt", .bytes = @embedFile(dir ++ "llms-full.txt") },
        .{ .path = "index.md", .bytes = @embedFile(dir ++ "index.md") },
        .{ .path = "docs/a.md", .bytes = @embedFile(dir ++ "docs/a.md") },
        .{ .path = "docs/b.md", .bytes = @embedFile(dir ++ "docs/b.md") },
        .{ .path = "docs/a/index.html", .bytes = @embedFile(dir ++ "docs/a/index.html") },
        .{ .path = "examples/examples/site.toml", .bytes = @embedFile(dir ++ "examples/examples/site.toml") },
        .{ .path = "examples/examples/readme.md", .bytes = @embedFile(dir ++ "examples/examples/readme.md") },
    };
}

/// A case: its directory, which is its code (or `pass`), its files, and the refusals it must give, written by hand.
const Case = struct { name: []const u8, files: [8]lint.File, want: []const W };

const cases = [_]Case{
    .{ .name = "pass", .files = fixture("pass"), .want = &.{} },
    .{ .name = "llms-h1", .files = fixture("llms-h1"), .want = &.{r(.@"llms-h1", L, 6)} },
    .{ .name = "llms-summary", .files = fixture("llms-summary"), .want = &.{r(.@"llms-summary", L, 1)} },
    .{ .name = "llms-base-url", .files = fixture("llms-base-url"), .want = &.{r(.@"llms-base-url", L, 6)} },
    .{ .name = "llms-item", .files = fixture("llms-item"), .want = &.{r(.@"llms-item", L, 11)} },
    .{ .name = "llms-dead-url", .files = fixture("llms-dead-url"), .want = &.{r(.@"llms-dead-url", L, 15)} },
    .{ .name = "llms-unlisted", .files = fixture("llms-unlisted"), .want = &.{r(.@"llms-unlisted", "docs/b.md", 0)} },
    .{ .name = "llms-full-order", .files = fixture("llms-full-order"), .want = &.{r(.@"llms-full-order", F, 0)} },
    .{ .name = "llms-template", .files = fixture("llms-template"), .want = &.{r(.@"llms-template", L, 10)} },
};

// ---- helpers -----------------------------------------------------------------------------------------------------------------

fn expectWant(want: []const W, got: []const lint.Refusal) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try t.expectEqual(w.code, g.code);
        try t.expectEqualStrings(w.file, g.file);
        try t.expectEqual(w.line, g.line);
        try t.expect(g.message.len > 0);
    }
}

fn expectSame(a: []const lint.Refusal, b: []const lint.Refusal) !void {
    try t.expectEqual(a.len, b.len);
    for (a, b) |x, y| {
        try t.expectEqual(x.code, y.code);
        try t.expectEqualStrings(x.file, y.file);
        try t.expectEqual(x.line, y.line);
        try t.expectEqualStrings(x.message, y.message);
    }
}

/// `check` on every allocation failing in turn: each failure is `error.OutOfMemory`, and the first run that fails none is the
/// one that completes.
fn everyAllocationFails(llms: []const u8, full: []const u8, files: []const lint.File) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (lint.check(failing.allocator(), llms, full, files)) |_| {
            try t.expect(!failing.has_induced_failure);
            return;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

/// `check` gives exactly `want`, in this order, and fails cleanly on every allocation failing.
fn expect(llms: []const u8, full: []const u8, files: []const lint.File, want: []const W) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectWant(want, try lint.check(arena.allocator(), llms, full, files));
    try everyAllocationFails(llms, full, files);
}

fn expectMessages(llms: []const u8, full: []const u8, files: []const lint.File, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try lint.check(arena.allocator(), llms, full, files);
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g.message);
    try everyAllocationFails(llms, full, files);
}

const top = "# T\n\n> s\n\nBase URL: https://x.example/\n\n";
const sec = top ++ "## S\n\n";
const full_hd = "# T: the docs in one file\n\n> s\n\n";
const a_url = "https://x.example/a.md";
const b_url = "https://x.example/b.md";
const a_md = lint.File{ .path = "a.md", .bytes = "# A\n" };
const b_md = lint.File{ .path = "b.md", .bytes = "# B\n" };
const item_a = "- [A](" ++ a_url ++ ")\n";
const item_b = "- [B](" ++ b_url ++ ")\n";
/// A page as llms-full.txt writes it: its marker, its bytes, a separator.
fn mk(comptime url: []const u8, comptime bytes: []const u8) []const u8 {
    return "<!-- " ++ url ++ " -->\n" ++ bytes ++ (if (std.mem.endsWith(u8, bytes, "\n")) "" else "\n") ++ "\n---\n\n";
}
const ok_llms = sec ++ item_a;
const ok_full = full_hd ++ "<!-- " ++ a_url ++ " -->\n# A\n";

// ---- the fixtures ------------------------------------------------------------------------------------------------------------

test "llms_lint_every_code_has_a_fixture" {
    inline for (@typeInfo(lint.Code).@"enum".fields) |f| {
        var found = false;
        for (cases) |c| found = found or std.mem.eql(u8, c.name, f.name);
        try t.expect(found);
    }
    for (cases) |c| try t.expect(std.mem.eql(u8, c.name, "pass") or std.meta.stringToEnum(lint.Code, c.name) != null);
}

test "each fixture is refused with exactly its own code and no other, the clean one not at all" {
    for (cases) |c| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const got = try lint.check(arena.allocator(), c.files[0].bytes, c.files[1].bytes, &c.files);
        try expectWant(c.want, got);
        for (got) |g| try t.expectEqualStrings(c.name, @tagName(g.code));
        try everyAllocationFails(c.files[0].bytes, c.files[1].bytes, &c.files);
    }
}

test "the files in reverse order give the same refusals" {
    for (cases) |c| {
        var rev = c.files;
        std.mem.reverse(lint.File, &rev);
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const forward = try lint.check(a, c.files[0].bytes, c.files[1].bytes, &c.files);
        try expectSame(forward, try lint.check(a, c.files[0].bytes, c.files[1].bytes, &rev));
    }
}

// ---- lint(): the dist on disk ------------------------------------------------------------------------------------------------

fn writeDist(dir: std.fs.Dir, files: []const lint.File) !void {
    for (files) |f| {
        if (std.fs.path.dirname(f.path)) |d| try dir.makePath(d);
        try dir.writeFile(.{ .sub_path = f.path, .data = f.bytes });
    }
}

/// `lint` on `dir` with every allocation failing in turn.
fn lintEveryAllocationFails(dir: std.fs.Dir) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (lint.lint(failing.allocator(), dir)) |_| {
            try t.expect(!failing.has_induced_failure);
            return;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

test "lint reads a dist from disk and gives what check gives on the same files" {
    for (cases) |c| {
        var tmp = t.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        try writeDist(tmp.dir, &c.files);
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const got = (try lint.lint(arena.allocator(), tmp.dir)).refusals;
        try expectWant(c.want, got);
        try expectSame(try lint.check(arena.allocator(), c.files[0].bytes, c.files[1].bytes, &c.files), got);
        try lintEveryAllocationFails(tmp.dir);
    }
}

test "lint fails, with a reason, for a dist without llms.txt or without llms-full.txt" {
    const pass = fixture("pass");
    for ([_][]const u8{ "llms.txt", "llms-full.txt" }) |gone| {
        var tmp = t.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        try writeDist(tmp.dir, &pass);
        try tmp.dir.deleteFile(gone);
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const got = try lint.lint(arena.allocator(), tmp.dir);
        try t.expectEqualStrings(try std.fmt.allocPrint(arena.allocator(), "dist holds no {s}", .{gone}), got.failed);
        try lintEveryAllocationFails(tmp.dir);
    }
}

test "lint fails for a file that cannot be read: a link to nothing" {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try writeDist(tmp.dir, &fixture("pass"));
    try tmp.dir.symLink("nowhere.md", "docs/gone.md", .{});
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try lint.lint(arena.allocator(), tmp.dir);
    try t.expectEqualStrings("cannot read `docs/gone.md` of dist: FileNotFound", got.failed);
    try lintEveryAllocationFails(tmp.dir);
}

test "lint fails for a link to a directory, which is read as the file it names" {
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try writeDist(tmp.dir, &fixture("pass"));
    try tmp.dir.symLink("docs", "docs_link", .{ .is_directory = true });
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try lint.lint(arena.allocator(), tmp.dir);
    try t.expectEqualStrings("cannot read `docs_link` of dist: IsDir", got.failed);
    try lintEveryAllocationFails(tmp.dir);
}

test "format writes the code, the file, the line when there is one, and the message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const with_line: lint.Refusal = .{ .code = .@"llms-h1", .file = "llms.txt", .line = 3, .message = "a second H1" };
    try t.expectEqualStrings("llms-h1: llms.txt:3: a second H1", try lint.format(a, with_line));
    const whole_file: lint.Refusal = .{ .code = .@"llms-unlisted", .file = "docs/b.md", .line = 0, .message = "no item" };
    try t.expectEqualStrings("llms-unlisted: docs/b.md: no item", try lint.format(a, whole_file));
}

// ---- llms-h1 and llms-summary ------------------------------------------------------------------------------------------------

test "llms-h1: line 1 is one H1 with a title; any other line starting with an H1 is refused where it stands" {
    const rest = "\n\n> s\n\nBase URL: https://x.example/\n\n## S\n\n";
    inline for (.{ "#   ", "#\t", "#title", "# # x", "", "- [A](x)" }) |first| {
        try expect(first ++ rest, "", &.{}, &.{r(.@"llms-h1", L, 1)});
    }
    try expect("# T" ++ rest, "", &.{}, &.{});
    try expect("#  T  " ++ rest, "", &.{}, &.{});
    try expect(sec ++ "# Deep\n", "", &.{}, &.{ r(.@"llms-h1", L, 9), r(.@"llms-item", L, 9) });
    try expect("# T\n\n> s\n\n# Two\nBase URL: https://x.example/\n\n## S\n", "", &.{}, &.{r(.@"llms-h1", L, 5)});
    try expect("", "", &.{}, &.{ r(.@"llms-h1", L, 1), r(.@"llms-summary", L, 1), r(.@"llms-base-url", L, 1) });
}

test "llms-summary: the first line with text after the H1 is a blockquote with text, before the Base URL" {
    const base = "Base URL: https://x.example/\n\n## S\n";
    try expect("# T\n> s\n" ++ base, "", &.{}, &.{});
    try expect("# T\n\n\n> text with  spaces\n" ++ base, "", &.{}, &.{});
    // Only an empty line is blank here: a line of white space, a lone CR among them, is the first line with text.
    inline for (.{ "free text\n", ">s\n", ">  \n", "> \n", "> \t\n", "\n", "  \n", "\r\n" }) |sum| {
        try expect("# T\n\n" ++ sum ++ "\n" ++ base, "", &.{}, &.{r(.@"llms-summary", L, 1)});
    }
    try expect("# T\n\n" ++ base ++ "> s\n", "", &.{}, &.{ r(.@"llms-summary", L, 1), r(.@"llms-item", L, 6) });
    try expect("# T\n\nBase URL: https://x.example/\n\n> s\n\n## S\n", "", &.{}, &.{r(.@"llms-summary", L, 1)});
}

// ---- llms-base-url -----------------------------------------------------------------------------------------------------------

test "llms-base-url: one line, in the top part, an https URL of a lower case host and a slash" {
    inline for (.{ "a-b.c1.example", "x", "0.1" }) |host| {
        try expect("# T\n\n> s\n\nBase URL: https://" ++ host ++ "/\n\n## S\n", "", &.{}, &.{});
    }
    inline for (.{
        "Base URL: https://x.example/docs/",
        "Base URL: https://X.example/",
        "Base URL: https://x.example:8080/",
        "Base URL: https://x.example",
        "Base URL: http://x.example/",
        "Base URL: https:///",
        "Base URL: https://x_y/",
        "Base URL:https://x.example/",
        "Base URL: https://x.example/ ",
        "Base URL: https://x.example/\r",
        "Base URL:",
    }) |line| try expect("# T\n\n> s\n\n" ++ line ++ "\n\n## S\n", "", &.{}, &.{r(.@"llms-base-url", L, 5)});
}

test "llms-base-url: none is refused at line 1, an extra or misplaced one where it stands" {
    try expect("# T\n\n> s\n\n## S\n", "", &.{}, &.{r(.@"llms-base-url", L, 1)});
    try expect(top ++ "Base URL: https://y.example/\n## S\n", "", &.{}, &.{r(.@"llms-base-url", L, 7)});
    const two = "# T\n\n> s\n\nBase URL: https://x.example\nBase URL: https://x.example/\n## S\n";
    try expect(two, "", &.{}, &.{ r(.@"llms-base-url", L, 5), r(.@"llms-base-url", L, 6) });
    try expect("# T\n\n> s\n\n## S\n\nBase URL: https://x.example/\n", "", &.{}, &.{ r(.@"llms-base-url", L, 7), r(.@"llms-item", L, 7) });
    try expect(sec ++ "Base URL: https://x.example/\n", "", &.{}, &.{ r(.@"llms-base-url", L, 9), r(.@"llms-item", L, 9) });
}

test "llms-base-url: with no valid Base URL no URL is on the site, so none is dead" {
    const llms = "# T\n\n> s\n\n## S\n\n- [A](" ++ a_url ++ ")\n";
    try expect(llms, "", &.{a_md}, &.{ r(.@"llms-unlisted", "a.md", 0), r(.@"llms-base-url", L, 1) });
}

// ---- llms-item ---------------------------------------------------------------------------------------------------------------

test "llms-item: what an item is" {
    inline for (.{
        "- [A](https://other.example/a.md)",
        "- [A](https://other.example/a.md): a note, with (parens) and ) in it",
        "- [A \\[b\\] \\\\](https://other.example/a.md)",
        "- [A\\]](https://other.example/a.md): n",
        "",
        "## Next",
        "## Next  ",
    }) |line| try expect(sec ++ line ++ "\n", "", &.{}, &.{});
}

test "llms-item: what is refused, at its line" {
    inline for (.{
        "### Sub",
        "free text",
        "-  [A](https://other.example/a.md)",
        "- [A](http://other.example/a.md)",
        "- [A](/a.md)",
        "- [](https://other.example/a.md)",
        "- [x] (https://other.example/a.md)",
        "- [A]https://other.example/a.md",
        "- [A[b]](https://other.example/a.md)",
        "- [Ab](https://other.example/a.md",
        "- [Ab",
        "- [Ab\\",
        "- [A\\",
        "- [A](https://other.example/a b.md)",
        "- [A](https://other.example/a\tb.md)",
        "- [A](https://other.example/a\x01.md)",
        "- [A](https://other.example/a\x7f.md)",
        "- [A](https://other.example/a<b>.md)",
        "- [A](https://other.example/a(b).md)",
        "- [A](https://other.example/a.md)b",
        "- [A](https://other.example/a.md):",
        "- [A](https://other.example/a.md): ",
        "- [A](https://other.example/a.md):note",
        "- [A](https://other.example/a.md): note ",
        "- [A](https://other.example/a.md): note\t",
        "- [A](https://other.example/a.md): note\r",
        "##",
        "## ",
        "## \t",
        "   ",
        "\t",
        "\r",
    }) |line| try expect(sec ++ "- [ok](https://other.example/ok.md)\n" ++ line ++ "\n", "", &.{}, &.{r(.@"llms-item", L, 10)});
}

test "llms-item: the first H2 is checked too, one with no name is refused; `##` with no space starts no section" {
    inline for (.{ "## ", "## \t", "##  " }) |h2| try expect(top ++ h2 ++ "\n", "", &.{}, &.{r(.@"llms-item", L, 7)});
    try expect(top ++ "##\n", "", &.{}, &.{});
}

test "llms-item: the top part is not checked; a file in CR LF lines is refused, a lone CR is no blank line" {
    try expect("# T\n\n> s\n\nBase URL: https://x.example/\nfree text\n- junk\n\n## S\n", "", &.{}, &.{});
    const crlf = "# T\r\n\r\n> s\r\n\r\nBase URL: https://x.example/\r\n\r\n## S\r\n\r\n- [A](" ++ a_url ++ ")\r\n";
    try expect(crlf, "", &.{a_md}, &.{
        r(.@"llms-unlisted", "a.md", 0),
        r(.@"llms-summary", L, 1),
        r(.@"llms-base-url", L, 5),
        r(.@"llms-item", L, 8),
        r(.@"llms-item", L, 9),
    });
}

// ---- llms-dead-url -----------------------------------------------------------------------------------------------------------

test "llms-dead-url: percent-encoding of either case, a fragment, and a % that starts no escape" {
    const files = [_]lint.File{
        .{ .path = "my page.md", .bytes = "# M\n" },
        .{ .path = "docs/a.md", .bytes = "# A\n" },
        .{ .path = "docs/b.md", .bytes = "# B\n" },
        .{ .path = "a%zz.md", .bytes = "# Z\n" },
        .{ .path = "c%2z.md", .bytes = "# E\n" },
    };
    const llms = sec ++ "- [a](https://x.example/my%20page.md)\n- [b](https://x.example/docs%2Fa.md#frag)\n" ++
        "- [c](https://x.example/docs%2fb.md)\n" ++
        "- [d](https://x.example/a%zz.md)\n- [e](https://x.example/c%2z.md)\n";
    const full = full_hd ++ comptime mk("https://x.example/my%20page.md", "# M\n") ++ mk("https://x.example/docs%2Fa.md", "# A\n") ++
        mk("https://x.example/docs%2fb.md", "# B\n") ++ mk("https://x.example/a%zz.md", "# Z\n") ++
        mk("https://x.example/c%2z.md", "# E\n");
    try expect(llms, full, &files, &.{});
}

test "llms-dead-url: a path that is empty, unclean, not a file, or a URL kept on another host" {
    const llms = sec ++ "- [1](https://x.example/)\n- [2](https://x.example/#top)\n- [3](https://x.example/docs//a.md)\n" ++
        "- [4](https://x.example/docs/./a.md)\n- [5](https://x.example/%2e%2e/a.md)\n- [6](https://x.example/docs/a.md/)\n" ++
        "- [7](https://x.example/c%2)\n- [8](https://x.example/docs/a.md?x=1)\n- [9](https://x.example/docs)\n" ++
        "- [10](https://x.example/docs/a.md)\n- [11](https://other.example/gone.md)\n- [12](https://x.example.evil/a.md)\n";
    const files = [_]lint.File{.{ .path = "docs/a.md", .bytes = "# A\n" }};
    try expect(llms, full_hd ++ comptime mk("https://x.example/docs/a.md", "# A\n"), &files, &.{
        r(.@"llms-dead-url", L, 9),  r(.@"llms-dead-url", L, 10), r(.@"llms-dead-url", L, 11), r(.@"llms-dead-url", L, 12),
        r(.@"llms-dead-url", L, 13), r(.@"llms-dead-url", L, 14), r(.@"llms-dead-url", L, 15), r(.@"llms-dead-url", L, 16),
        r(.@"llms-dead-url", L, 17),
    });
}

// ---- llms-unlisted -----------------------------------------------------------------------------------------------------------

test "llms-unlisted: the raw pages of dist are the .md files outside examples/ and skills/, each named by an item" {
    const files = [_]lint.File{
        .{ .path = "docs/b.md", .bytes = "# B\n" },
        .{ .path = "examples/e.md", .bytes = "e" },
        .{ .path = "skills/x/s.md", .bytes = "s" },
        .{ .path = "a.html", .bytes = "<p>" },
        .{ .path = "README.MD", .bytes = "r" },
        .{ .path = "docs/c.md", .bytes = "# C\n" },
        .{ .path = "a.md", .bytes = "# A\n" },
    };
    const llms = sec ++ item_a ++ "- [c](https://x.example/docs%2Fc.md#x)\n";
    const full = full_hd ++ comptime mk(a_url, "# A\n") ++ mk("https://x.example/docs%2Fc.md", "# C\n");
    try expect(llms, full, &files, &.{r(.@"llms-unlisted", "docs/b.md", 0)});
}

// ---- llms-full-order ---------------------------------------------------------------------------------------------------------

test "llms-full-order: pages in the order of llms.txt, each marked by its URL and whole" {
    const llms = sec ++ item_a ++ item_b;
    const files = [_]lint.File{ a_md, b_md };
    try expect(llms, full_hd ++ comptime mk(a_url, "# A\n") ++ mk(b_url, "# B\n"), &files, &.{});
    try expect(llms, full_hd ++ comptime mk(b_url, "# B\n") ++ mk(a_url, "# A\n"), &files, &.{r(.@"llms-full-order", F, 0)});
    try expect(llms, full_hd ++ comptime mk(b_url, "# B\n"), &files, &.{r(.@"llms-full-order", F, 0)});
    try expect(llms, full_hd ++ comptime mk(a_url, "# Z\n") ++ mk(b_url, "# B\n"), &files, &.{r(.@"llms-full-order", F, 5)});
    try expect(llms, "", &files, &.{ r(.@"llms-full-order", F, 0), r(.@"llms-full-order", F, 0) });
    // A page that does not end with a newline gets one, and an empty page is whole at the end of the file.
    const open = [_]lint.File{ .{ .path = "a.md", .bytes = "# A" }, .{ .path = "b.md", .bytes = "" } };
    try expect(llms, full_hd ++ comptime mk(a_url, "# A") ++ "<!-- " ++ b_url ++ " -->", &open, &.{});
}

test "llms-full-order: each page once, a fragment cut from the marker, and only raw pages of dist are listed" {
    const llms = sec ++ item_a ++ "- [A again](" ++ a_url ++ "#again)\n- [H](https://x.example/a.html)\n" ++
        "- [E](https://x.example/examples/e.md)\n" ++
        "- [G](https://x.example/gone.md)\n";
    const files = [_]lint.File{ a_md, .{ .path = "a.html", .bytes = "<p>" }, .{ .path = "examples/e.md", .bytes = "e" } };
    try expect(llms, full_hd ++ comptime mk(a_url, "# A\n"), &files, &.{r(.@"llms-dead-url", L, 13)});
}

test "llms-full-order: a marker is its line exactly" {
    const files = [_]lint.File{a_md};
    const m = "<!-- " ++ a_url ++ " -->";
    try expect(ok_llms, full_hd ++ m ++ "\r\n# A\n", &files, &.{r(.@"llms-full-order", F, 0)});
    try expect(ok_llms, full_hd ++ " " ++ m ++ "\n# A\n", &files, &.{r(.@"llms-full-order", F, 0)});
    try expect(ok_llms, full_hd ++ "<!--\t" ++ a_url ++ " -->\n# A\n", &files, &.{r(.@"llms-full-order", F, 0)});
    try expect(ok_llms, full_hd ++ "<!-- " ++ b_url ++ " -->\n<!-- " ++ a_url ++ " --!\n" ++ m ++ "\n# A\n", &files, &.{});
}

// ---- llms-template -----------------------------------------------------------------------------------------------------------

fn expectFullLines(full: []const u8, files: []const lint.File, want: []const W) !void {
    try expect(ok_llms, full, files, want);
}

test "llms-template: a directive at the start of a line outside a code fence, in llms-full.txt" {
    inline for (.{ "{{ x }}", "{% if %}", "::: note", "<!-- include x -->", "   {{ x }}", "{{ x }}\r", "{{" }) |line| {
        try expectFullLines(ok_full ++ line ++ "\n", &.{a_md}, &.{r(.@"llms-template", F, 7)});
    }
    inline for (.{ "    {{ x }}", "a {{ x }}", "{ {", "<!-- note -->", "::", "<!-- file: x.toml -->", "{" }) |line| {
        try expectFullLines(ok_full ++ line ++ "\n", &.{a_md}, &.{});
    }
}

test "llms-template: a fence hides a directive until a fence of the same character, as long, with only white space after" {
    inline for (.{
        .{ "```\n{{ x }}\n```\n", 0 },
        .{ "~~~\n{{ x }}\n~~~\n", 0 },
        .{ "````\n{{ x }}\n```\n{{ y }}\n````\n", 0 },
        .{ "```\n``` text\n{{ x }}\n", 0 },
        .{ "```\n~~~\n{{ x }}\n", 0 },
        .{ "```\n{{ x }}\n", 0 },
        .{ "   ```\n{{ x }}\n   ```\n", 0 },
        .{ "```\n{{ x }}\n```\n{{ y }}\n", 10 },
        .{ "```\n```   \n{{ x }}\n", 9 },
        .{ "``\n{{ x }}\n", 8 },
        .{ "    ```\n{{ x }}\n", 8 },
        .{ "```\n    ```\n{{ x }}\n```\n{{ y }}\n", 11 },
    }) |c| try expectFullLines(ok_full ++ c[0], &.{a_md}, if (c[1] == 0) &.{} else &.{r(.@"llms-template", F, c[1])});
}

test "llms-template: .source.md, and front matter at the top of a file or after a page marker" {
    try expectFullLines(ok_full ++ "see a.source.md\n", &.{a_md}, &.{r(.@"llms-template", F, 7)});
    try expect(sec ++ "- [A](" ++ a_url ++ "): from a.source.md\n", ok_full, &.{a_md}, &.{r(.@"llms-template", L, 9)});
    try expectFullLines("---\n" ++ ok_full, &.{a_md}, &.{r(.@"llms-template", F, 1)});
    try expectFullLines("---\r\n" ++ ok_full, &.{a_md}, &.{});
    const front_llms = "---\n\n> s\n\nBase URL: https://x.example/\n\n## S\n\n" ++ item_a;
    try expect(front_llms, ok_full, &.{a_md}, &.{ r(.@"llms-h1", L, 1), r(.@"llms-template", L, 1) });
    const front = lint.File{ .path = "a.md", .bytes = "---\ntitle: x\n---\n# A\n" };
    try expect(ok_llms, full_hd ++ "<!-- " ++ a_url ++ " -->\n" ++ front.bytes, &.{front}, &.{r(.@"llms-template", F, 6)});
    try expectFullLines(ok_full ++ "<!-- file: x.toml -->\n---\n", &.{a_md}, &.{});
    try expectFullLines(ok_full ++ "<!-- x -->\n\n---\n", &.{a_md}, &.{});
    // Only the comment of a page's URL is a page marker: a note in a comment before a thematic break is page text.
    try expectFullLines(ok_full ++ "<!-- note -->\n---\n<!-- -->\n---\n<!-- http://x.example/ -->\n---\n", &.{a_md}, &.{});
    try expectFullLines(ok_full ++ "<!-- https://x.example/b.md -->\n---\n", &.{a_md}, &.{r(.@"llms-template", F, 8)});
    const directive_llms = "# T\n\n> s\n\nBase URL: https://x.example/\n{{ x }}\n\n## S\n\n" ++ item_a;
    try expect(directive_llms, ok_full, &.{a_md}, &.{r(.@"llms-template", L, 6)});
}

// ---- order, messages -----------------------------------------------------------------------------------------------------------

test "refusals are sorted by file, line, code, then message, whatever the order of the files" {
    const llms = sec ++ "- [A](" ++ a_url ++ ")\n- [x](http://h/)\n";
    const full = "{{ a.source.md\n";
    const want = [_]W{
        r(.@"llms-unlisted", "b.md", 0),
        r(.@"llms-unlisted", "c.md", 0),
        r(.@"llms-full-order", F, 0),
        r(.@"llms-template", F, 1),
        r(.@"llms-template", F, 1),
        r(.@"llms-item", L, 10),
    };
    const files = [_]lint.File{ .{ .path = "c.md", .bytes = "" }, a_md, .{ .path = "b.md", .bytes = "" } };
    try expect(llms, full, &files, &want);
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try lint.check(arena.allocator(), llms, full, &files);
    try t.expect(std.mem.indexOf(u8, got[3].message, "`.source.md`") != null);
    try t.expect(std.mem.indexOf(u8, got[4].message, "a template directive") != null);
    try expect(llms, full, &.{ files[2], files[1], files[0] }, &want);
}

test "the messages say what is wrong and quote what was found" {
    const broken = "#t\n\nfree\n\nBase URL: https://X/\nBase URL: https://x.example/\n# H\n## S\n\n- [a](http://h/a.md)\n";
    try expectMessages(broken, "", &.{}, &.{
        "the first line is `#t`, not one H1 (`# ` and a title)",
        "the first line with text after the H1 is `free`, not a blockquote summary (`> ` and text)",
        "the Base URL line `Base URL: https://X/` is not `Base URL: https://<host>/` with a host of a-z, 0-9, `.` and `-`",
        "an extra Base URL line `Base URL: https://x.example/`; the file has exactly one",
        "another H1 `# H` stands after the first line",
        "the line `- [a](http://h/a.md)` is not blank, an H2 or an item `- [title](https://url)` with an optional `: note`",
    });
    try expectMessages("# T\n\n> s\n\n## S\n\nBase URL: https://x.example/\n", "", &.{}, &.{
        "the Base URL line `Base URL: https://x.example/` stands in the sections, not in the top part before the first H2",
        "the line `Base URL: https://x.example/` is not blank, an H2 or an item `- [title](https://url)` with an optional `: note`",
    });
    try expectMessages("# T\n\n> s\n", "", &.{}, &.{"the file has no line starting with `Base URL:`"});
    try expectMessages("# T\n", "", &.{}, &.{
        "no line with text stands after the H1, so there is no blockquote summary (`> ` and text)",
        "the file has no line starting with `Base URL:`",
    });
    const files = [_]lint.File{ a_md, .{ .path = "docs/u.md", .bytes = "" } };
    const listed_llms = sec ++ item_a ++ "- [G](https://x.example/g%20h.md#f)\n";
    try expectMessages(listed_llms, full_hd ++ "<!-- " ++ a_url ++ " -->\n# Other\n", &files, &.{
        "the raw page `docs/u.md` has no item in llms.txt",
        "the marker of `https://x.example/a.md` is not followed by the page `a.md` whole, as dist holds it",
        "the URL `https://x.example/g%20h.md` is on the site but its path `g h.md` is not a regular file of dist",
    });
    try expectMessages(ok_llms, "", &.{a_md}, &.{
        "the page `https://x.example/a.md` is missing from llms-full.txt or stands out of the order of llms.txt",
    });
    const fm = lint.File{ .path = "a.md", .bytes = "---\n# A\n" };
    try expectMessages(ok_llms, "---\n<!-- " ++ a_url ++ " -->\n---\n# A\n{{ a.source.md\n", &.{fm}, &.{
        "the file starts with front matter `---`",
        "a page marker is followed by front matter `---`",
        "the line `{{ a.source.md` holds `.source.md`, the name of a template source",
        "the line `{{ a.source.md` holds a template directive outside a code fence",
    });
}

test "a quoted text is cut to 80 bytes at a UTF-8 boundary, with ... after it" {
    const tail = " is not blank, an H2 or an item `- [title](https://url)` with an optional `: note`";
    const long = "a" ** 80;
    try expectMessages(sec ++ "a" ** 78 ++ "é" ++ "bb\n", "", &.{}, &.{"the line `" ++ "a" ** 78 ++ "é" ++ "`..." ++ tail});
    try expectMessages(sec ++ "a" ** 79 ++ "é\n", "", &.{}, &.{"the line `" ++ "a" ** 79 ++ "`..." ++ tail});
    try expectMessages(sec ++ long ++ "\n", "", &.{}, &.{"the line `" ++ long ++ "`" ++ tail});
    try expectMessages(sec ++ long ++ "a\n", "", &.{}, &.{"the line `" ++ long ++ "`..." ++ tail});
    // Bytes that are all continuation bytes have no boundary to cut at: nothing is quoted.
    try expectMessages(sec ++ "\x80" ** 81 ++ "\n", "", &.{}, &.{"the line ``..." ++ tail});
}
