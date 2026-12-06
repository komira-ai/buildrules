//! highlight.zig: the language an info string names, the HTML of a block (its spans, its escapes, and plain text for a language it does
//! not know), that the HTML with its tags taken out is the block byte for byte, and an allocation that fails.

const std = @import("std");
const highlight = @import("highlight.zig");
const scan = @import("scan.zig");
const marks = @import("marks_test.zig");
const samples = @import("samples_test.zig");
const t = std.testing;

test "lang: the first word of the info string, compared exactly" {
    // Each other name of sh, by its field name, and with words after it.
    for (std.enums.values(highlight.ShellAlias)) |alias| {
        try t.expectEqual(highlight.Lang.sh, highlight.lang(@tagName(alias)).?);
    }
    try t.expectEqual(highlight.Lang.sh, highlight.lang(@tagName(highlight.ShellAlias.shell) ++ " no_run").?);
    try t.expectEqual(highlight.Lang.rust, highlight.lang("rust ignore (it needs a network)").?);
    try t.expectEqual(highlight.Lang.zig, highlight.lang("zig\tfile=a.zig").?);
    inline for (std.meta.fields(highlight.Lang)) |f| {
        try t.expectEqual(@field(highlight.Lang, f.name), highlight.lang(f.name).?);
    }
    for ([_][]const u8{ "", " rust", "Rust", "text", "rs", "ts", "py", "toml5", "output" }) |info| {
        try t.expectEqual(null, highlight.lang(info));
    }
}

/// The text of `html` with its spans' tags taken out and its four entities read back; refuses a `<`, `>` or `"` that is not part of a
/// tag, an entity it does not write, a span of a kind scan.zig does not have, a span inside a span, and a close with no open.
fn strip(alloc: std.mem.Allocator, html: []const u8) ![]u8 {
    var out = std.ArrayList(u8).empty;
    var open = false;
    var i: usize = 0;
    while (i < html.len) {
        const rest = html[i..];
        if (std.mem.startsWith(u8, rest, "<span class=\"hl-")) {
            const end = std.mem.indexOfScalarPos(u8, html, i, '>') orelse return error.Unclosed;
            const class = html[i + "<span class=\"hl-".len .. end];
            try t.expect(class.len > 1 and class[class.len - 1] == '"');
            _ = std.meta.stringToEnum(scan.Kind, class[0 .. class.len - 1]) orelse return error.NoSuchKind;
            if (open) return error.Nested;
            open = true;
            i = end + 1;
        } else if (std.mem.startsWith(u8, rest, "</span>")) {
            if (!open) return error.CloseWithoutOpen;
            open = false;
            i += "</span>".len;
        } else if (rest[0] == '&') {
            const entities = [_]struct { []const u8, u8 }{ .{ "&amp;", '&' }, .{ "&lt;", '<' }, .{ "&gt;", '>' }, .{ "&quot;", '"' } };
            for (entities) |e| {
                if (std.mem.startsWith(u8, rest, e[0])) {
                    try out.append(alloc, e[1]);
                    i += e[0].len;
                    break;
                }
            } else return error.Entity;
        } else if (rest[0] == '<' or rest[0] == '>' or rest[0] == '"') {
            return error.Unescaped;
        } else {
            try out.append(alloc, rest[0]);
            i += 1;
        }
    }
    if (open) return error.Unclosed;
    return out.items;
}

/// One line of each kind a tokenizer could stop on, or that breaks the rules of some language: strings and comments of every
/// delimiter left open, escapes at the end, NUL, CR, bytes that are not UTF-8, HTML, and brackets nested past what toml.zig keeps.
const nasty = [_][]const u8{
    "\"never closed",
    "'never closed",
    "`never closed ${ x",
    "\"\"\"three quotes never closed",
    "'''three quotes never closed",
    "r##\"raw never closed\"#",
    "/* block never closed /* nested",
    "*/ close with no open */",
    "\\\\ multiline zig line with \"quote",
    "${never closed",
    "$ $( $$ $1 ${} ${",
    "#[derive( #![ #x # comment",
    "@decorator @\"quoted @ @0 @$",
    "'a 'é' '\x80' '\\ b'\\",
    "<script>alert(\"x\") & </script> &amp; &lt;",
    "nul \x00 in \x00\x00 the middle\x00",
    "lone cr \r in a line",
    "not utf-8 \xff\xfe\xc3 \xe2\x82 end",
    "[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[{{{{a = 1, b = 2",
    "]]]]]]]]}}}}}}}} = , = , [ { \" ' #",
    "0x 0x1p- 1e+ 1.. .5 -1 +inf nan 1_000n 07:32:00Z",
    "-- sql comment ' \" /* */",
    "\t  @x.y.\t\\",
    "if then fi done SELECT select True None nil fn let const",
    "\\",
};

/// 100 lines of `nasty`, each line ending CR LF where the line's number is odd and LF where it is even; the last line has none.
const adversarial = blk: {
    @setEvalBranchQuota(100_000);
    var text: []const u8 = "";
    for (0..100) |i| {
        text = text ++ nasty[(i * 7) % nasty.len];
        if (i == 99) break;
        if (i % 2 == 1) {
            text = text ++ "\r\n";
        } else {
            text = text ++ "\n";
        }
    }
    break :blk text;
};

fn expectStripEquals(info: []const u8, code: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const html = try highlight.html(a, info, code);
    const back = strip(a, html) catch |e| {
        std.debug.print("info {s}, block:\n{s}\n", .{ info, code });
        return e;
    };
    try t.expectEqualSlices(u8, code, back);
    if (highlight.lang(info)) |l| try marks.ordered(code, try highlight.spans(a, l, code));
}

test "the adversarial text is 100 lines, with NUL, CR LF and a string never closed" {
    try t.expectEqual(99, std.mem.count(u8, adversarial, "\n"));
    try t.expectEqual(49, std.mem.count(u8, adversarial, "\r\n"));
    try t.expect(std.mem.indexOfScalar(u8, adversarial, 0) != null);
    try t.expect(!std.mem.endsWith(u8, adversarial, "\n"));
}

test "strip_spans_equals_input" {
    // Every sample and the adversarial text under every language and under none; then every prefix of every line of `nasty`, so a block
    // that ends inside any construct is read to its end too.
    var infos: [std.enums.values(highlight.Lang).len + 1][]const u8 = undefined;
    for (std.enums.values(highlight.Lang), 0..) |l, i| infos[i] = @tagName(l);
    infos[infos.len - 1] = "text";
    for (infos) |info| {
        for (samples.all) |sample| try expectStripEquals(info, sample.src);
        try expectStripEquals(info, adversarial);
        for (nasty) |line| {
            for (0..line.len + 1) |n| try expectStripEquals(info, line[0..n]);
        }
    }
}

test "strip refuses what the HTML must not hold" {
    const a = t.allocator;
    const bad = [_][]const u8{
        "<", ">", "\"", "&", "&nbsp;", "</span>", "<span class=\"hl-keyword\">", "<span class=\"hl-bogus\">x</span>",
        "<span class=\"hl-keyword\"><span class=\"hl-type\">x</span></span>", "<span class=\"hl-keyword",
    };
    for (bad) |html| {
        if (strip(a, html)) |got| {
            a.free(got);
            std.debug.print("accepted: {s}\n", .{html});
            return error.TestUnexpectedResult;
        } else |_| {}
    }
}

test "escapes_html" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A <script> in a block is text, in a block of no language and in a string of one.
    try t.expectEqualStrings(
        "&lt;script&gt;alert(&quot;x&quot;) &amp;&amp; y&lt;/script&gt;'",
        try highlight.html(a, "text", "<script>alert(\"x\") && y</script>'"),
    );
    try t.expectEqualStrings(
        "echo <span class=\"hl-string\">&quot;&lt;script&gt;&quot;</span> &amp;&amp; x &gt; <span class=\"hl-variable\">$y</span>",
        try highlight.html(a, @tagName(highlight.Lang.sh), "echo \"<script>\" && x > $y"),
    );
    try t.expectEqualStrings("", try highlight.html(a, "rust", ""));
    try t.expectEqualStrings("", try highlight.html(a, "", ""));
}

test "each kind is written as the class hl- and its name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(
        "<span class=\"hl-keyword\">fn</span> <span class=\"hl-meta\">m!</span>(<span class=\"hl-string\">'c'</span>, " ++
            "<span class=\"hl-number\">1</span>, <span class=\"hl-literal\">true</span>, <span class=\"hl-type\">Ty</span>) " ++
            "<span class=\"hl-comment\">// c</span>",
        try highlight.html(a, "rust", "fn m!('c', 1, true, Ty) // c"),
    );
    try t.expectEqualStrings(
        "<span class=\"hl-key\">a</span> = <span class=\"hl-number\">1</span>",
        try highlight.html(a, "toml", "a = 1"),
    );
}

test "a block of a language it does not know, or of none, is its escaped text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("fn main() {}", try highlight.html(a, "text", "fn main() {}"));
    try t.expectEqualStrings("fn main() {}", try highlight.html(a, "", "fn main() {}"));
    try t.expectEqualStrings("fn main() {}", try highlight.html(a, "Rust", "fn main() {}"));
}

test "the spans of each language are its tokenizer's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const blocks = [_]struct { highlight.Lang, samples.Sample }{
        .{ .sh, samples.sh },         .{ .toml, samples.toml }, .{ .json, samples.json },   .{ .python, samples.python },
        .{ .rust, samples.rust },     .{ .zig, samples.zig },   .{ .mojo, samples.mojo },   .{ .sql, samples.sql },
        .{ .proto, samples.proto },   .{ .typescript, samples.typescript },
    };
    for (blocks) |b| {
        const spans = try highlight.spans(a, b[0], b[1].src);
        try t.expectEqualStrings(b[1].want, try marks.render(a, b[1].src, spans));
    }
}

test "every allocation that fails is returned as OutOfMemory" {
    for ([_][]const u8{ "rust", "text" }) |info| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (highlight.html(failing.allocator(), info, "fn <a>")) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}
