//! page.zig: the blocks of a page, the output fences each takes, and every refusal: one fixture page per refusal code
//! (testdata/refuse/<code>.md) whose report lines are written by hand beside it (<code>.txt), and refuse that code alone.

const std = @import("std");
const page = @import("page.zig");
const report = @import("report.zig");
const info = @import("info.zig");
const t = std.testing;

/// The runner table of these tests: shell runs and cannot be checked without running, mojo runs and can, text and toml are only shown.
const langs = [_]info.Lang{
    .{ .name = "shell", .runs = true, .no_run = false },
    .{ .name = "mojo", .runs = true, .no_run = true },
    .{ .name = "text", .runs = false, .no_run = false },
    .{ .name = "toml", .runs = false, .no_run = false },
};

const codes = [_][]const u8{
    "fence-attr-bad",
    "fence-exit-bad",
    "fence-file-path",
    "fence-group-single",
    "fence-ignore-reason",
    "fence-no-lang",
    "fence-no-run-unsupported",
    "fence-output-orphan",
    "fence-unclosed",
    "fence-unknown-lang",
    "hidden-layout",
    "hidden-marker",
    "hidden-orphan",
};

test "a fixture per refusal code: its report lines, and no other code" {
    inline for (codes) |code| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const got = try page.read(a, code ++ ".md", @embedFile("testdata/refuse/" ++ code ++ ".md"), &langs);
        try t.expect(got.refusals.len > 0);
        for (got.refusals) |r| try t.expectEqualStrings(code, r.code);
        t.expectEqualStrings(@embedFile("testdata/refuse/" ++ code ++ ".txt"), try report.lines(a, got.refusals)) catch |e| {
            std.debug.print("fixture {s}\n", .{code});
            return e;
        };
    }
}

fn readPage(a: std.mem.Allocator, text: []const u8) !page.Page {
    return page.read(a, "p.md", text, &langs);
}

test "output_stderr_fence_attached" {
    // The stdout fence and the stderr fence after it both belong to the block before them, each to its stream; a reader that took the
    // stderr fence for a second stdout, or left it unattached, fails here.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try readPage(arena.allocator(), "```shell\necho out; echo err >&2\n```\n\n```output stderr\nerr\n```\n```output\nout\n```\n");
    try t.expectEqual(@as(usize, 0), got.refusals.len);
    try t.expectEqual(@as(usize, 1), got.blocks.len);
    const b = got.blocks[0];
    try t.expectEqual(@as(u32, 5), b.stderr.?.line);
    try t.expectEqualStrings("err\n", b.stderr.?.text);
    try t.expectEqual(@as(u32, 8), b.stdout.?.line);
    try t.expectEqualStrings("out\n", b.stdout.?.text);
}

test "empty_output_fence_means_no_output" {
    // An empty output fence says the block prints nothing (text ""), which is not the same as no output fence (null: not compared), nor
    // as a fence holding one empty line ("\n").
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try readPage(arena.allocator(), "```shell\ntrue\n```\n```output\n```\n\n```shell\necho\n```\n```output\n\n```\n\n```shell\ntrue\n```\n");
    try t.expectEqual(@as(usize, 0), got.refusals.len);
    try t.expectEqual(@as(usize, 3), got.blocks.len);
    try t.expectEqualStrings("", got.blocks[0].stdout.?.text);
    try t.expectEqualStrings("\n", got.blocks[1].stdout.?.text);
    try t.expectEqual(@as(?page.Output, null), got.blocks[2].stdout);
    try t.expectEqual(@as(?page.Output, null), got.blocks[0].stderr);
}

test "attrs_survive_raw_text" {
    // A raw copy of the page (the raw twin of the site) is the page's bytes: each block's info string is the very bytes on its fence
    // line, spaces, tabs and the reason of ignore included, never a rewritten or normalised copy.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const text = "```shell  ignore (needs a network connection)\tgroup=net\ncurl example.com\n```\n\n" ++
        "- ```mojo   module\t no_run   \n  def main(): pass\n  ```\n\n" ++
        "> ```shell exit=3 group=net file=conf/app.toml\n> false\n> ```\n";
    const got = try readPage(arena.allocator(), text);
    try t.expectEqual(@as(usize, 0), got.refusals.len);
    const want = [_][]const u8{
        "shell  ignore (needs a network connection)\tgroup=net",
        "mojo   module\t no_run",
        "shell exit=3 group=net file=conf/app.toml",
    };
    try t.expectEqual(want.len, got.blocks.len);
    for (got.blocks, want) |b, w| {
        try t.expectEqualStrings(w, b.info);
        const at = @intFromPtr(b.info.ptr) - @intFromPtr(text.ptr);
        try t.expectEqualStrings(w, text[at..][0..w.len]);
    }
    try t.expectEqualStrings("needs a network connection", got.blocks[0].attrs.ignore.?);
    try t.expect(got.blocks[1].attrs.module and got.blocks[1].attrs.no_run);
    try t.expectEqual(@as(?u8, 3), got.blocks[2].attrs.exit);
    try t.expectEqualStrings("conf/app.toml", got.blocks[2].attrs.file.?);
}

test "line_of_fence_is_page_line" {
    // Blocks and refusals name the line of the opening fence as an editor numbers it, whatever the line endings ("\r\n", "\r", "\n")
    // and wherever the fence sits.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try readPage(a, "# t\r\n\r\n```shell\r\ntrue\r\n```\r\n\r> ```nope\r> x\r> ```\r\n- a\n\n  ```shell exit=1\n  false\n  ```\n```output\n```\n");
    try t.expectEqual(@as(usize, 2), got.blocks.len);
    try t.expectEqual(@as(u32, 3), got.blocks[0].line);
    try t.expectEqual(@as(u32, 12), got.blocks[1].line);
    try t.expectEqual(@as(usize, 4), got.blocks[0].body[0].number);
    try t.expectEqual(@as(usize, 13), got.blocks[1].body[0].number);
    try t.expectEqual(@as(u32, 15), got.blocks[1].stdout.?.line);
    // Line 6 is the lone "\r" after line 5's "\r\n".
    try t.expectEqualStrings("p.md:7:fence-unknown-lang: `nope` is not a language of the runner table\n", try report.lines(a, got.refusals));
}

test "blocks keep their language, attributes and text; a group of two is no refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try readPage(arena.allocator(), "```toml group=g file=a.toml\nk = 1\n```\n\n```shell group=g\ncat a.toml\n```\n```output\nk = 1\n```\n");
    try t.expectEqual(@as(usize, 0), got.refusals.len);
    try t.expectEqual(@as(usize, 2), got.blocks.len);
    try t.expectEqualStrings("toml", got.blocks[0].lang);
    try t.expectEqualStrings("k = 1", got.blocks[0].body[0].text);
    try t.expectEqualStrings("g", got.blocks[1].attrs.group.?);
    try t.expectEqualStrings("k = 1\n", got.blocks[1].stdout.?.text);
}

test "an output fence after a refused fence adds no refusal; an unclosed one still belongs to its block" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A refused language, then its output; a refused output fence, then another.
    const refused = try readPage(a, "```nope\nx\n```\n```output\nx\n```\n\n```shell\nx\n```\n```output bad\n```\n```output\nx\n```\n");
    try t.expectEqualStrings("p.md:1:fence-unknown-lang: `nope` is not a language of the runner table\n" ++
        "p.md:11:fence-attr-bad: an output fence is ```output (what the block before it prints) or ```output stderr\n", try report.lines(a, refused.refusals));
    try t.expectEqual(@as(?page.Output, null), refused.blocks[0].stdout);
    const open = try readPage(a, "```shell\necho y\n```\n```output\ny");
    try t.expectEqualStrings("p.md:4:fence-unclosed: the fence is never closed: it runs to the end of its container or the page\n", try report.lines(a, open.refusals));
    try t.expectEqualStrings("y\n", open.blocks[0].stdout.?.text);
}

test "a group of one is not refused while another fence's info string is" {
    // The second block names group=g too, but its exit is refused, so its group is unknown: no fence-group-single for the first.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try readPage(a, "```shell group=g\ntrue\n```\n\n```shell group=g exit=999\nfalse\n```\n");
    try t.expectEqualStrings("p.md:5:fence-exit-bad: `exit=999`: write exit=N, N from 0 to 255 in decimal without a leading zero\n", try report.lines(a, got.refusals));
}

test "a page with no fence has no block and no refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try readPage(arena.allocator(), "# t\n\ntext\n");
    try t.expectEqual(@as(usize, 0), got.blocks.len);
    try t.expectEqual(@as(usize, 0), got.refusals.len);
}

test "a Mojo block takes its hidden lines; a ```mojo block whose hidden line is line 1 has no line for def main, a module needs none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const first = try readPage(a, "<!-- mojo-hidden a -->\n```mojo\nb\n```\n");
    try t.expectEqualStrings("p.md:1:hidden-layout: the block's first line is page line 1, a mojo-hidden line, which leaves no line before it for" ++
        " `def main() raises:`\n", try report.lines(a, first.refusals));
    const module = try readPage(a, "<!-- mojo-hidden a -->\n```mojo module\nb\n```\n<!-- mojo-hidden c -->\n");
    try t.expectEqual(@as(usize, 0), module.refusals.len);
    const h = module.blocks[0].hidden;
    try t.expectEqual(@as(usize, 1), h.before[0].number);
    try t.expectEqualStrings("a", h.before[0].text);
    try t.expectEqual(@as(usize, 5), h.after[0].number);
    try t.expectEqualStrings("c", h.after[0].text);
    // What the page shows of the block is its own lines alone.
    try t.expectEqual(@as(usize, 1), module.blocks[0].body.len);
    try t.expectEqualStrings("b", module.blocks[0].body[0].text);
}

test "a hidden comment between a block and its output fence leaves the output fence orphan; refusals of both kinds in page order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const after = try readPage(a, "# P\n\n```mojo\nb\n```\n<!-- mojo-hidden c -->\n```output\nx\n```\n");
    try t.expectEqualStrings("p.md:7:fence-output-orphan: an output fence follows the code block it belongs to; no code block is just before this one\n", try report.lines(a, after.refusals));
    const both = try readPage(a, "```nope\n```\n<!-- mojo_hidden -->\n");
    try t.expectEqualStrings("p.md:1:fence-unknown-lang: `nope` is not a language of the runner table\n" ++
        "p.md:3:hidden-marker: `<!-- mojo_hidden`: the hidden-lines marker is exactly `<!-- mojo-hidden`\n", try report.lines(a, both.refusals));
}

/// Allocation n fails, for each n until `text` is read with no failure; the failing allocator sits over a fresh arena, so every
/// allocation reaches it (under an arena most would be served from a block the arena already holds).
fn failEach(text: []const u8) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (readPage(failing.allocator(), text)) |_| {
            try t.expect(!failing.has_induced_failure);
            return;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

test "every allocation that fails is returned as OutOfMemory" {
    inline for (codes) |code| try failEach(@embedFile("testdata/refuse/" ++ code ++ ".md"));
    try failEach("```shell\necho\n```\n```output\nx\n```\n");
    try failEach("<!-- mojo-hidden a -->\n```mojo\nb\n```\n<!-- mojo-hidden c -->\n");
}
