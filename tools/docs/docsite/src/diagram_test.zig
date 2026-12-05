//! diagram.zig: the SVG of the tierstore site's three diagrams equals the TypeScript's, byte for byte, in both forms; every refusal with its
//! exact message; the size and contrast limits; the same bytes from two runs; and every write and allocation that fails.
//!
//! The expected files of testdata/diagrams are written by hand from the TypeScript's output (testdata/diagrams/README.md); no tool writes
//! or updates them.

const std = @import("std");
const diagram = @import("diagram.zig");
const t = std.testing;

/// The three diagrams of the tierstore site's examples.
const tierstore = [_][]const u8{ "cache-hot-cold", "cache-in-front-of-s3", "directory-as-bucket" };

/// The picture of `src` in `form`, in `arena`'s memory; a refusal fails the test with its message.
fn drawn(arena: std.mem.Allocator, src: []const u8, form: diagram.Form) ![]const u8 {
    const d = switch (try diagram.parse(arena, src, "x.md")) {
        .diagram => |ok| ok,
        .refused => |why| {
            std.debug.print("refused: {s}\n", .{why});
            return error.Refused;
        },
    };
    var out = std.Io.Writer.Allocating.init(arena);
    try diagram.write(&out.writer, d, form);
    return out.written();
}

fn expectDrawn(src: []const u8, form: diagram.Form, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try drawn(arena.allocator(), src, form));
}

/// `src` is refused with exactly `why` after `diagram: x.md: `.
fn expectRefused(src: []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    switch (try diagram.parse(arena.allocator(), src, "x.md")) {
        .diagram => {
            std.debug.print("not refused: {s}\n", .{src});
            return error.NotRefused;
        },
        .refused => |got| try t.expectEqualStrings(try std.mem.concat(arena.allocator(), u8, &.{ "diagram: x.md: ", why }), got),
    }
}

test "svg_equals_ts_output_for_3_diagrams" {
    // The page form and the card's icon of each, as the TypeScript draws them: a box, an arrow, a head, a label or a number that moved by
    // a tenth, a class or an attribute out of order, or a byte of the figure around the SVG fails here, by diagram.
    inline for (tierstore) |name| {
        const src = @embedFile("testdata/diagrams/" ++ name ++ ".diagram");
        errdefer std.debug.print("diagram {s}\n", .{name});
        try expectDrawn(src, .page, @embedFile("testdata/diagrams/" ++ name ++ ".html"));
        try expectDrawn(src, .icon, @embedFile("testdata/diagrams/" ++ name ++ ".icon.html"));
    }
}

test "every way an arrow goes, and the words escaped" {
    // compass.diagram: an arrow to the left, up, down, across two columns, with a head at both ends, dashed; a ghost box at both ends
    // of an arrow, which the icon leaves out with the arrows to it; `&`, `<`, `>` and `"` in the caption, a name, a second line and a label.
    const src = @embedFile("testdata/diagrams/compass.diagram");
    try expectDrawn(src, .page, @embedFile("testdata/diagrams/compass.html"));
    try expectDrawn(src, .icon, @embedFile("testdata/diagrams/compass.icon.html"));
}

test "an icon of ghosts only is as tall as one row" {
    try expectDrawn("alt: x\nnode g 0 3 \"G\" \"g\" ghost\n", .icon, "<figure class=\"diagram diagram-icon\">\n" ++
        "<svg class=\"diagram-svg\" viewBox=\"0 0 656 78\" aria-hidden=\"true\" focusable=\"false\">\n</svg>\n</figure>");
}

/// The TypeScript test's description: three nodes, a two-way arrow and a dashed one.
const good = "alt: A client reads from tierstore, which reads from a store.\nnode c 0 1 \"Client\" \"any client\"\n" ++
    "node t 1 1 \"tierstore\" \"S3\" main\nnode s 2 0 \"store\" \"disk\" hot\nedge c t \"read\" both\nedge t s \"read\" dashed\n";

test "the description: words, quotes, white space, blank lines and halves" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Blank lines and lines of white space are skipped; a line may start and end with JavaScript's white space (a tab, a no-break space,
    // an ideographic space, a byte order mark, a carriage return) and words are split at it; "a quoted string" is one word, a `"` with no
    // closing one is a character of a word, and a word may run into a quoted one.
    const src = "\n  \t\n\u{feff}alt:\u{3000} The caption.\r\n\r\n" ++
        "node one-2 0 0.50 \"a b\"\u{a0}x\"y\" plain\r\n" ++
        "\tnode two 1 1.0 \"two\" \"\" main\u{2028}\n" ++
        "node three 2 100 \"\u{1f600}\u{1f600}\u{1f600}\u{1f600}\u{1f600}\u{e9}\" \"\u{20ac}\" remote\n" ++
        "edge one-2 two \"go\" dashed both\nedge \"two\" three x\n";
    const d = (try diagram.parse(a, src, "x.md")).diagram;
    try t.expectEqualStrings("The caption.", d.alt);
    try t.expectEqual(@as(usize, 3), d.nodes.len);
    try t.expectEqualDeep(diagram.Node{ .id = "one-2", .col = 0, .halves = 1, .label = "a b", .sub = "x\"y\"", .kind = .plain }, d.nodes[0]);
    try t.expectEqualDeep(diagram.Node{ .id = "two", .col = 1, .halves = 2, .label = "two", .sub = "", .kind = .main }, d.nodes[1]);
    try t.expectEqual(@as(u32, 200), d.nodes[2].halves);
    try t.expectEqualDeep(diagram.Edge{ .from = "one-2", .to = "two", .label = "go", .both = true, .dashed = true }, d.edges[0]);
    try t.expectEqualDeep(diagram.Edge{ .from = "two", .to = "three", .label = "x", .both = false, .dashed = false }, d.edges[1]);
    // A node of six words is plain; `"y` with no closing quote is the word `"y`, and a quote is closed by the next quote, space or not.
    const plain = (try diagram.parse(a, "alt: a\nnode n 0 0 x \"y\nnode m 1 0 \"a \"b\"\n", "x.md")).diagram;
    try t.expectEqualDeep(diagram.Node{ .id = "n", .col = 0, .halves = 0, .label = "x", .sub = "\"y", .kind = .plain }, plain.nodes[0]);
    try t.expectEqualDeep(diagram.Node{ .id = "m", .col = 1, .halves = 0, .label = "a ", .sub = "b\"", .kind = .plain }, plain.nodes[1]);
}

test "size_limit_refused" {
    // The words of a box and of an arrow, counted in UTF-16 units as the TypeScript counts them: at the limit they are drawn, one more is
    // refused. A character outside the Basic Multilingual Plane is two units; one of two or three bytes of UTF-8 is one.
    const box = "node c 0 1 \"{s}\" \"{s}\"";
    const too_long = "node c has words too long for its box (11 and 15 characters)";
    var buf: [256]u8 = undefined;
    for ([_]struct { []const u8, []const u8, bool }{
        .{ "a" ** 11, "b" ** 15, true },
        .{ "\u{1f600}" ** 5 ++ "\u{e9}", "\u{20ac}" ** 15, true },
        .{ "a" ** 12, "b", false },
        .{ "\u{1f600}" ** 6, "b", false },
        .{ "a", "b" ** 16, false },
        .{ "a", "\u{1f600}" ** 7 ++ "bc", false },
    }) |case| {
        const src = try std.fmt.bufPrint(&buf, "alt: x\n" ++ box ++ "\n", .{ case[0], case[1] });
        if (case[2]) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            try t.expect((try diagram.parse(arena.allocator(), src, "x.md")) == .diagram);
        } else try expectRefused(src, too_long);
    }
    try expectRefused("alt: x\nnode a 0 0 \"A\" \"a\"\nnode b 1 0 \"B\" \"b\"\nedge a b \"" ++ "x" ** 11 ++ "\"\n", "the label \"" ++ "x" ** 11 ++
        "\" is longer than 10 characters");
    try expectRefused("alt: x\nnode a 0 0 \"A\" \"a\"\nnode b 1 0 \"B\" \"b\"\nedge a b \"" ++ "\u{1f600}" ** 5 ++ "x\"\n", "the label \"" ++
        "\u{1f600}" ** 5 ++ "x\" is longer than 10 characters");
    // The grid: three columns, rows from 0 to 100 in halves.
    try expectRefused("alt: x\nnode c 3 1 \"C\" \"c\"\n", "node c is in column 3, not 0 to 2");
    try expectRefused("alt: x\nnode c 100000000000 1 \"C\" \"c\"\n", "node c is in column 100000000000, not 0 to 2");
    try expectRefused("alt: x\nnode c 0.5 1 \"C\" \"c\"\n", "node c is in column 0.5, not 0 to 2");
    try expectRefused("alt: x\nnode c 100.5 0 \"C\" \"c\"\n", "node c is in column 100.5, not 0 to 2");
    try expectRefused("alt: x\nnode c 0 100.5 \"C\" \"c\"\n", "node c is in row 100.5, past the last row, 100");
    try expectRefused("alt: x\nnode c 0 99999999999 \"C\" \"c\"\n", "node c is in row 99999999999, past the last row, 100");
}

test "a description that cannot be drawn is refused, and says why" {
    // The TypeScript test's cases, each with the message the TypeScript gives.
    try expectRefused(good ++ "node c 0 1 \"C\" \"c\"\n", "node name c is not a lower-case word or is used twice");
    try expectRefused("alt: x\nnode c 0 1.3 \"C\" \"c\"\n", "node c is in row 1.3, not a number of halves from 0");
    try expectRefused(good ++ "node u 1 1 \"U\" \"u\"\n", "node u is on the place of another");
    try expectRefused("alt: x\nnode c 0 1 \"C\" \"c\" huge\n", "node c is of kind huge, not one of plain, main, hot, remote, ghost");
    try expectRefused(good ++ "edge t nothing \"read\"\n", "an edge names nothing, which is no node");
    try expectRefused(good ++ "edge nothing t \"read\"\n", "an edge names nothing, which is no node");
    try expectRefused(good ++ "edge t t \"read\"\n", "an edge from t to itself");
    try expectRefused(good ++ "edge t s \"read\" dotted\n", "an edge flag is both or dashed, not dotted");
    try expectRefused("node c 0 1 \"C\" \"c\"\n", "no alt line");
    try expectRefused(good ++ "box x\n", "cannot read \"box x\"");
    // And the rest: the number of words, a second alt line, no node, names, numbers, and text that is not UTF-8.
    try expectRefused("alt: x\nnode c 0 1 \"C\"\n", "a node is: node id column row \"label\" \"second line\" [kind], not \"node c 0 1 \"C\"\"");
    try expectRefused("alt: x\nnode c 0 1 \"C\" \"c\" hot x\n", "a node is: node id column row \"label\" \"second line\" [kind], not " ++
        "\"node c 0 1 \"C\" \"c\" hot x\"");
    try expectRefused(good ++ "edge c t\n", "an edge is: edge from to \"label\" [both] [dashed], not \"edge c t\"");
    try expectRefused(good ++ "alt: again\n", "two alt lines");
    try expectRefused("alt: x\n", "no nodes");
    for ([_][]const u8{ "C", "1c", "c_d", "\"\"", "c\u{e9}" }) |id| {
        var buf: [128]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf, "alt: x\nnode {s} 0 1 \"C\" \"c\"\n", .{id});
        var why: [128]u8 = undefined;
        const shown = if (std.mem.eql(u8, id, "\"\"")) "" else id;
        try expectRefused(src, try std.fmt.bufPrint(&why, "node name {s} is not a lower-case word or is used twice", .{shown}));
    }
    for ([_][]const u8{ "x", "-1", ".5", "5.", "1.x", "1e0", "0x1", "\"\"" }) |row| {
        var buf: [128]u8 = undefined;
        const src = try std.fmt.bufPrint(&buf, "alt: x\nnode c 0 {s} \"C\" \"c\"\n", .{row});
        var why: [128]u8 = undefined;
        const shown = if (std.mem.eql(u8, row, "\"\"")) "" else row;
        try expectRefused(src, try std.fmt.bufPrint(&why, "node c is in row {s}, not a number of halves from 0", .{shown}));
    }
    try expectRefused("alt: x\nnode c -0 1 \"C\" \"c\"\n", "node c is in column -0, not 0 to 2");
    // `alt:` with nothing after it, or with a line terminator inside its text, is no alt line (the TypeScript's `.` stops there), so the
    // line is read as words.
    try expectRefused("alt:\u{3000}\n", "cannot read \"alt:\"");
    try expectRefused("alt: a\rb\n", "cannot read \"alt: a\rb\"");
    try expectRefused("alt: a\u{2028}b\n", "cannot read \"alt: a\u{2028}b\"");
    try expectRefused("alt: a\u{2029}b\n", "cannot read \"alt: a\u{2029}b\"");
    try expectRefused("alt: a\xffb\n", "the text is not UTF-8");
}

test "deterministic_two_runs" {
    // Each diagram drawn twice, in fresh memory, with the others drawn between: the same bytes. Nothing of a run (memory, the order of a
    // map, a diagram drawn before) reaches the picture.
    var first: [tierstore.len][]const u8 = undefined;
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    inline for (tierstore, 0..) |name, i| {
        first[i] = try drawn(arena.allocator(), @embedFile("testdata/diagrams/" ++ name ++ ".diagram"), .page);
    }
    inline for (tierstore, 0..) |name, i| {
        var again = std.heap.ArenaAllocator.init(t.allocator);
        defer again.deinit();
        try t.expectEqualStrings(first[i], try drawn(again.allocator(), @embedFile("testdata/diagrams/" ++ name ++ ".diagram"), .page));
    }
}

test "contrast_limit_refused" {
    // The pairs of the site's theme are each at least 4.5:1; a pair under it is refused, by name, and the first such pair is the one named.
    try t.expectEqual(@as(?diagram.Pair, null), diagram.belowContrast(&diagram.theme));
    const grey = diagram.Pair{ .what = "grey on white", .fg = 0x777777, .bg = 0xffffff };
    const black = diagram.Pair{ .what = "black on white", .fg = 0x000000, .bg = 0xffffff };
    try t.expectEqualStrings("grey on white", diagram.belowContrast(&.{ black, grey, .{ .what = "later", .fg = 0xffffff, .bg = 0xffffff } }).?.what);
    // WCAG's figures: black on white is 21:1, a colour on itself 1:1, #777777 on white 4.48:1 (just under), #767676 on white 4.54:1.
    try t.expectApproxEqAbs(@as(f64, 21), diagram.contrast(0x000000, 0xffffff), 1e-9);
    try t.expectApproxEqAbs(@as(f64, 21), diagram.contrast(0xffffff, 0x000000), 1e-9);
    try t.expectApproxEqAbs(@as(f64, 1), diagram.contrast(0x14283a, 0x14283a), 1e-9);
    try t.expectApproxEqAbs(@as(f64, 4.48), diagram.contrast(0x777777, 0xffffff), 0.005);
    try t.expectEqual(@as(?diagram.Pair, null), diagram.belowContrast(&.{.{ .what = "#767676", .fg = 0x767676, .bg = 0xffffff }}));
}

/// Every description the tests read, drawn or refused.
const corpus = [_][]const u8{
    @embedFile("testdata/diagrams/cache-hot-cold.diagram"),
    @embedFile("testdata/diagrams/cache-in-front-of-s3.diagram"),
    @embedFile("testdata/diagrams/directory-as-bucket.diagram"),
    @embedFile("testdata/diagrams/compass.diagram"),
    good,
    "alt: a\xffb\n",
    good ++ "alt: again\n",
    "alt: x\nnode c 0 1 \"C\"\n",
    "alt: x\nnode c 3 1 \"C\" \"c\"\n",
    "alt: x\nnode c 0 x \"C\" \"c\"\n",
    "alt: x\nnode c 0 101 \"C\" \"c\"\n",
    "alt: x\nnode C 0 1 \"C\" \"c\"\n",
    "alt: x\nnode c 0 1 \"C\" \"c\" huge\n",
    "alt: x\nnode c 0 1 \"" ++ "a" ** 12 ++ "\" \"c\"\n",
    good ++ "node u 1 1 \"U\" \"u\"\n",
    good ++ "edge c t\n",
    good ++ "edge t s \"read\" dotted\n",
    good ++ "edge c t \"" ++ "x" ** 11 ++ "\"\n",
    good ++ "box x\n",
    "node c 0 1 \"C\" \"c\"\n",
    "alt: x\n",
    good ++ "edge t nothing \"read\"\n",
    good ++ "edge t t \"read\"\n",
};

test "every allocation that fails is returned as OutOfMemory" {
    // Allocation n fails, for each n until the description is read with no failure; the failing allocator sits over a fresh arena, so
    // every allocation reaches it.
    for (corpus) |src| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (diagram.parse(failing.allocator(), src, "x.md")) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}

test "every write that fails is returned as WriteFailed" {
    // A writer that takes k bytes and fails on the next, for each k until the picture fits: every write of the picture is, for one k, the
    // write that fails, and its error reaches the caller.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for (corpus[0..4]) |src| {
        const d = (try diagram.parse(arena.allocator(), src, "x.md")).diagram;
        for ([_]diagram.Form{ .page, .icon }) |form| {
            var k: usize = 0;
            while (true) : (k += 1) {
                const buf = try arena.allocator().alloc(u8, k);
                var w = std.Io.Writer.fixed(buf);
                if (diagram.write(&w, d, form)) |_| {
                    try t.expectEqual(k, w.end);
                    break;
                } else |err| try t.expectEqual(error.WriteFailed, err);
            }
        }
    }
}
