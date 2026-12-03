//! slug.zig: the text of a heading as GitHub renders it, the anchor it gives, the number a repeated heading gets, the case and category
//! tables, the final sigma, bytes that are not UTF-8, and an allocation that fails.
//!
//! Every expected value is written by hand from the rule of github-slugger: lower case, every character dropped but letters, marks,
//! digits, `_`, `-` and the space, each space a `-`.

const std = @import("std");
const slug = @import("slug.zig");
const t = std.testing;

fn expectSlug(a: std.mem.Allocator, plain: []const u8, want: []const u8) !void {
    try t.expectEqualStrings(want, try slug.slug(a, plain));
}

fn expectText(a: std.mem.Allocator, heading: []const u8, want: []const u8) !void {
    try t.expectEqualStrings(want, try slug.text(a, heading));
}

/// The anchor of a heading that is alone on its page.
fn anchorOf(a: std.mem.Allocator, heading: []const u8) ![]const u8 {
    var g: slug.Slugger = .{};
    return g.next(a, heading);
}

/// `a`, the code point, `b`: the slug is `ab` when the slug drops the code point.
fn expectDropped(a: std.mem.Allocator, cp: u21) !void {
    var buf: [8]u8 = undefined;
    buf[0] = 'a';
    const n: usize = try std.unicode.utf8Encode(cp, buf[1..]);
    buf[n + 1] = 'b';
    try t.expectEqualStrings("ab", try slug.slug(a, buf[0 .. n + 2]));
}

/// `a`, the code point, `b`: the slug is the same when the slug keeps the code point and has no lower case for it.
fn expectKept(a: std.mem.Allocator, cp: u21) !void {
    var buf: [8]u8 = undefined;
    buf[0] = 'a';
    const n: usize = try std.unicode.utf8Encode(cp, buf[1..]);
    buf[n + 1] = 'b';
    try t.expectEqualStrings(buf[0 .. n + 2], try slug.slug(a, buf[0 .. n + 2]));
}

test "slug_rule_table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // One page: the first two repeats of "Hello World" get -1 and -2.
    const rows = [_][2][]const u8{
        .{ "Hello World", "hello-world" },
        .{ "Hello World", "hello-world-1" },
        .{ "Hello World", "hello-world-2" },
        .{ "What's new?", "whats-new" },
        .{ "snake_case_name", "snake_case_name" },
        .{ "`code` span", "code-span" },
        .{ "Ünïcode Çafé", "ünïcode-çafé" },
        // Greek capitals with the sigma that ends a word (the last of each word) and the one that starts one.
        .{ "\u{39F}\u{394}\u{39F}\u{3A3} \u{3A3}\u{39F}\u{3A6}\u{39F}\u{3A3}", "\u{3BF}\u{3B4}\u{3BF}\u{3C2}-\u{3C3}\u{3BF}\u{3C6}\u{3BF}\u{3C2}" },
        .{ "Привет Мир", "привет-мир" },
        .{ "日本語 見出し", "日本語-見出し" },
        .{ "Rocket 🚀 launch", "rocket--launch" },
        .{ "A & B", "a--b" },
        .{ "C++ and C#", "c-and-c" },
        .{ "Multi *word* **bold**", "multi-word-bold" },
        .{ "[link text](https://example.com/x) tail", "link-text-tail" },
        .{ "![alt](img.png) Figure", "-figure" },
        .{ "Café Crème", "café-crème" },
        .{ "ÀÉÎÕÜ", "àéîõü" },
        .{ "__init__ module", "init-module" },
        .{ "Version 1.2.3-beta_1", "version-123-beta_1" },
    };
    var g: slug.Slugger = .{};
    for (rows) |row| try t.expectEqualStrings(row[1], try g.next(a, row[0]));
}

test "slug_equals_github_for_real_headings" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Each heading is a line of a page of this repository, with the anchor GitHub gives it; each is the only one of its page here.
    const rows = [_][2][]const u8{
        // README.md
        .{ "The front door (`cargo_workspace`, `cargo_package`)", "the-front-door-cargo_workspace-cargo_package" },
        // docs/contract.md
        .{ "12.10 `mojo_sync`: the sync as a build action", "1210-mojo_sync-the-sync-as-a-build-action" },
        .{
            "12.12 `native_library`: a static library from the package's files and a pinned tarball",
            "1212-native_library-a-static-library-from-the-packages-files-and-a-pinned-tarball",
        },
        .{ "12.3 The table: `buildrules.mojo.lock.bzl`, schema 1", "123-the-table-buildrulesmojolockbzl-schema-1" },
        .{ "12.13 Package names: unit graph format 6", "1213-package-names-unit-graph-format-6" },
        .{ "13. npm packages: `npm_package(path = \".\")` **[chosen]**", "13-npm-packages-npm_packagepath---chosen" },
        .{
            "Policy: the `\"buildrules\"` key of package.json (npm ignores it)",
            "policy-the-buildrules-key-of-packagejson-npm-ignores-it",
        },
        .{ "What `npm check` and `:check` refuse", "what-npm-check-and-check-refuse" },
        .{ "12. Mojo **[chosen]**", "12-mojo-chosen" },
        // docs/how.md
        .{ "2.2 `.buckconfig`", "22-buckconfig" },
        .{ "2.4 The Rust toolchain: `rust-toolchain.toml`", "24-the-rust-toolchain-rust-toolchaintoml" },
        .{ "2.6 Cargo policy: `[*.metadata.buildrules]`", "26-cargo-policy-metadatabuildrules" },
        .{ "2.7 npm policy: the `\"buildrules\"` key of `package.json`", "27-npm-policy-the-buildrules-key-of-packagejson" },
        .{ "After editing `Cargo.toml` or `Cargo.lock`", "after-editing-cargotoml-or-cargolock" },
        .{ "buildrules: how to use it", "buildrules-how-to-use-it" },
        // docs/why.md
        .{ "5.6 The Zig family and C/C++", "56-the-zig-family-and-cc" },
        // docs/pins.md
        .{
            "Pins (linux-x86_64; the other hosts are the last section)",
            "pins-linux-x86_64-the-other-hosts-are-the-last-section",
        },
        .{ "Other hosts (linux-aarch64, macos-aarch64)", "other-hosts-linux-aarch64-macos-aarch64" },
        .{ "mopm 0.0.138", "mopm-00138" },
        // rules/blackbox/README.md
        .{ "A Mac job: `platform = \"macos-arm64\"`", "a-mac-job-platform--macos-arm64" },
    };
    try t.expectEqual(@as(usize, 20), rows.len);
    for (rows) |row| try t.expectEqualStrings(row[1], try anchorOf(a, row[0]));
}

test "anchor_to_repeated_heading_gets_suffix" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    {
        // The second "A" is a-1, so the heading "A-1" that follows is already taken and becomes a-1-1.
        var g: slug.Slugger = .{};
        try t.expectEqualStrings("a", try g.next(a, "A"));
        try t.expectEqualStrings("a-1", try g.next(a, "A"));
        try t.expectEqualStrings("a-1-1", try g.next(a, "A-1"));
    }
    {
        var g: slug.Slugger = .{};
        try t.expectEqualStrings("x", try g.next(a, "x"));
        try t.expectEqualStrings("x-1", try g.next(a, "x"));
        try t.expectEqualStrings("x-2", try g.next(a, "x"));
    }
    {
        // A third "A" after a heading that took a-1 skips it and takes the next number.
        var g: slug.Slugger = .{};
        try t.expectEqualStrings("a", try g.next(a, "A"));
        try t.expectEqualStrings("a-1", try g.next(a, "A-1"));
        try t.expectEqualStrings("a-2", try g.next(a, "A"));
    }
    {
        // A heading with no slug repeats like any other.
        var g: slug.Slugger = .{};
        try t.expectEqualStrings("", try g.next(a, ""));
        try t.expectEqualStrings("-1", try g.next(a, "!!"));
    }
}

test "text_backslash_escapes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectText(a, "\\*x\\*", "*x*");
    try expectText(a, "\\\\", "\\");
    try expectText(a, "\\q", "\\q");
    try expectText(a, "a\\", "a\\");
    try expectText(a, "\\`a`", "`a`");
}

test "text_code_spans" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectText(a, "`x` y", "x y");
    try expectText(a, "`` a`b ``", "a`b");
    try expectText(a, "` a `", "a");
    try expectText(a, "`  `", "  ");
    try expectText(a, "`a\nb`", "a b");
    try expectText(a, "`snake_case_`", "snake_case_");
    // No closing run of the same length: the backticks are text.
    try expectText(a, "`a", "`a");
    try expectText(a, "``a`", "``a`");
    try expectText(a, "a ` b", "a ` b");
}

test "text_links_and_images" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectText(a, "[a](b) c", "a c");
    try expectText(a, "[a *b*](u) z", "a *b* z");
    try expectText(a, "[a][b] z", "a z");
    try expectText(a, "[[a]](b)", "[a]");
    try expectText(a, "[a\\]b](c)", "a]b");
    try expectText(a, "[`]`](u)", "]");
    try expectText(a, "[`a](b)", "`a");
    try expectText(a, "![alt](a.png) x", " x");
    try expectText(a, "![alt][ref] y", " y");
    // A code span that opens inside the link text and closes after it is skipped only as far as the text goes.
    try expectText(a, "[<a `>[x `y](u) `", "[x `y `");
}

test "text_brackets_that_are_not_links" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectText(a, "[a][b", "[a][b");
    try expectText(a, "[a]", "[a]");
    try expectText(a, "[a] b", "[a] b");
    try expectText(a, "[a", "[a");
    try expectText(a, "[a]x", "[a]x");
    try expectText(a, "[a](", "[a](");
    try expectText(a, "![a]", "![a]");
    try expectText(a, "a ![b", "a ![b");
    try expectText(a, "!x", "!x");
    try expectText(a, "wow!", "wow!");
}

test "text_autolinks_and_html" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectText(a, "<https://example.com/Docs>", "https://example.com/Docs");
    try expectText(a, "<mailto:me@b.c>", "mailto:me@b.c");
    try expectText(a, "a <b>bold</b> c", "a bold c");
    try expectText(a, "</b>", "");
    try expectText(a, "<x-y z>text", "text");
    try expectText(a, "x <!-- hi --> y", "x  y");
    // Not a tag, and not a comment that closes: the `<` is text.
    try expectText(a, "x <!-- hi", "x <!-- hi");
    try expectText(a, "a < b", "a < b");
    try expectText(a, "1<2", "1<2");
    try expectText(a, "a <", "a <");
    try expectText(a, "</", "</");
    try expectText(a, "<b", "<b");
    try expectText(a, "<b unclosed", "<b unclosed");
}

test "text_character_references" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectText(a, "&#233;", "\u{E9}");
    try expectText(a, "&#xE9;", "\u{E9}");
    try expectText(a, "&#X41;", "A");
    try expectText(a, "&#x1F600;", "\u{1F600}");
    try expectText(a, "&#0;", "\u{FFFD}");
    // A named reference gives nothing; one that is not a reference stays as written.
    try expectText(a, "a&amp;b", "ab");
    const named32 = "&" ++ ("a" ** 32) ++ ";";
    try expectText(a, named32, "");
    const not_references = [_][]const u8{
        "&#;",
        "&#x;",
        "&#12345678;",
        "&#12a;",
        "&#xD800;",
        "&#x110000;",
        "&#1234567;",
        "&#9999999;",
        "&" ++ ("a" ** 33) ++ ";",
        "&a-b;",
        "&;",
        "&nosemi",
        "a & b; c",
    };
    for (not_references) |s| try expectText(a, s, s);
}

test "text_underscore_emphasis" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][2][]const u8{
        .{ "_em_", "em" },
        .{ "__strong__", "strong" },
        .{ "___a___", "a" },
        .{ "(_a_)", "(a)" },
        .{ "snake_case_name", "snake_case_name" },
        .{ "__init__ module", "init module" },
        .{ "_", "_" },
        .{ "a _ b", "a _ b" },
        // Unmatched: an opener with no closer, a closer with no opener.
        .{ "_a", "_a" },
        .{ "a_", "a_" },
        // Two underscores open and one closes: one is left; one opens and two close: one is left.
        .{ "__a_", "_a" },
        .{ "_a__", "a_" },
        // A run between the pair cannot pair any more, and a closer-only run in the way is passed over.
        .{ "_a b_c_", "a b_c" },
        // The rule of 3: 1 and 2 do not pair when a run can both open and close; 1 and 1 do; 3 and 3 do.
        .{ "_a._.", "a.." },
        .{ "_a.__.", "_a.__." },
        .{ "___a.___.", "a.." },
        .{ "._.a_", "..a" },
        // `*` and `~` are text.
        .{ "*a* ~b~", "*a* ~b~" },
        // The lines of a setext heading.
        .{ "Two\nlines", "Two\nlines" },
    };
    for (rows) |row| try expectText(a, row[0], row[1]);
}

test "slug_ascii_rules" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectSlug(a, "Hello, World!", "hello-world");
    try expectSlug(a, "A_B-C", "a_b-c");
    try expectSlug(a, "UPPER lower 123", "upper-lower-123");
    try expectSlug(a, "  lead", "--lead");
    try expectSlug(a, "tab\there", "tabhere");
    try expectSlug(a, "Two\nlines", "twolines");
    try expectSlug(a, "x\x01y\x7Fz", "xyz");
    try expectSlug(a, "a~!@#$%^&*()+={}|:;\"'<>,.?/\\`b", "ab");
    try expectSlug(a, "", "");
}

test "slug_lower_case_folds" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rows = [_][2][]const u8{
        .{ "A", "a" },
        .{ "Z", "z" },
        .{ "\u{C0}", "\u{E0}" },
        .{ "\u{D6}", "\u{F6}" },
        .{ "\u{D8}", "\u{F8}" },
        .{ "\u{DE}", "\u{FE}" },
        .{ "\u{DF}", "\u{DF}" },
        // Latin Extended-A and -B: every other code point of a range, from its first.
        .{ "\u{100}", "\u{101}" },
        .{ "\u{101}", "\u{101}" },
        .{ "\u{12E}", "\u{12F}" },
        .{ "\u{132}", "\u{133}" },
        .{ "\u{136}", "\u{137}" },
        .{ "\u{139}", "\u{13A}" },
        .{ "\u{147}", "\u{148}" },
        .{ "\u{14A}", "\u{14B}" },
        .{ "\u{176}", "\u{177}" },
        .{ "\u{178}", "\u{FF}" },
        .{ "\u{179}", "\u{17A}" },
        .{ "\u{17D}", "\u{17E}" },
        .{ "\u{1CD}", "\u{1CE}" },
        .{ "\u{1CE}", "\u{1CE}" },
        .{ "\u{1DB}", "\u{1DC}" },
        .{ "\u{1DE}", "\u{1DF}" },
        .{ "\u{1EE}", "\u{1EF}" },
        .{ "\u{1F8}", "\u{1F9}" },
        .{ "\u{21E}", "\u{21F}" },
        .{ "\u{222}", "\u{223}" },
        .{ "\u{232}", "\u{233}" },
        // Greek.
        .{ "\u{386}", "\u{3AC}" },
        .{ "\u{388}", "\u{3AD}" },
        .{ "\u{38A}", "\u{3AF}" },
        .{ "\u{38C}", "\u{3CC}" },
        .{ "\u{38E}", "\u{3CD}" },
        .{ "\u{38F}", "\u{3CE}" },
        .{ "\u{391}", "\u{3B1}" },
        .{ "\u{3A1}", "\u{3C1}" },
        .{ "\u{3A4}", "\u{3C4}" },
        .{ "\u{3AB}", "\u{3CB}" },
        // Cyrillic.
        .{ "\u{400}", "\u{450}" },
        .{ "\u{40F}", "\u{45F}" },
        .{ "\u{410}", "\u{430}" },
        .{ "\u{42F}", "\u{44F}" },
        .{ "\u{460}", "\u{461}" },
        .{ "\u{480}", "\u{481}" },
        .{ "\u{48A}", "\u{48B}" },
        .{ "\u{4BE}", "\u{4BF}" },
        .{ "\u{4C0}", "\u{4CF}" },
        .{ "\u{4C1}", "\u{4C2}" },
        .{ "\u{4C2}", "\u{4C2}" },
        .{ "\u{4CD}", "\u{4CE}" },
        .{ "\u{4D0}", "\u{4D1}" },
        .{ "\u{52E}", "\u{52F}" },
        // Armenian, Georgian, Latin Extended Additional, full-width Latin.
        .{ "\u{531}", "\u{561}" },
        .{ "\u{556}", "\u{586}" },
        .{ "\u{10A0}", "\u{2D00}" },
        .{ "\u{10C5}", "\u{2D25}" },
        .{ "\u{1E00}", "\u{1E01}" },
        .{ "\u{1E94}", "\u{1E95}" },
        .{ "\u{1E9E}", "\u{DF}" },
        .{ "\u{1EA0}", "\u{1EA1}" },
        .{ "\u{1EFE}", "\u{1EFF}" },
        .{ "\u{FF21}", "\u{FF41}" },
        .{ "\u{FF3A}", "\u{FF5A}" },
        // Outside the tables: kept, not lowered.
        .{ "\u{13A0}", "\u{13A0}" },
        .{ "\u{1F08}", "\u{1F08}" },
        // JavaScript lowers the dotted capital I to an `i` and a combining dot above.
        .{ "\u{130}", "i\u{307}" },
        .{ "\u{130}stanbul", "i\u{307}stanbul" },
    };
    for (rows) |row| try expectSlug(a, row[0], row[1]);
}

test "slug_dropped_and_kept_ranges" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const dropped = [_]u21{
        0x80,    0xA9,    0xAB,    0xB4,    0xB6,   0xB9,   0xBB,   0xBF,    0xD7,   0xF7,   0x2C2,   0x2D2,
        0x2E5,   0x2ED,   0x2EF,   0x375,   0x37E,  0x384,  0x387,  0x3F6,   0x482,  0x55A,  0x589,   0x58D,
        0x5BE,   0x600,   0x61B,   0x66A,   0x964,  0xE3F,  0x2000, 0x2041,  0x2074, 0x2080, 0x20A0,  0x20CF,
        0x2100,  0x2189,  0x2BFF,  0x2CF9,  0x2E00, 0x3000, 0x3008, 0x3020,  0x3030, 0x30FB, 0xE000,  0xFE10,
        0xFEFF,  0xFF01,  0xFF1A,  0xFF3B,  0xFF40, 0xFF5B, 0xFFE0, 0xFFFF,  0x1F000, 0x1F680, 0x1FAFF, 0xE0000,
        0xE007F,
    };
    for (dropped) |cp| try expectDropped(a, cp);
    const kept = [_]u21{
        0xAA,   0xB5,   0xBA,   0xDF,   0xFF,   0x2C6,  0x2E4,  0x2EC,  0x2EE,   0x370,   0x3B1,  0x5D0,
        0x627,  0x905,  0xE01,  0x20D0, 0x2C00, 0x3021, 0x3042, 0x4E00, 0xAC00,  0xFF41,  0x10000, 0x1FB00,
        0xE0080, 0x20000, 0x1D400,
    };
    for (kept) |cp| try expectKept(a, cp);
}

test "slug_final_sigma" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Capital alpha U+391, capital sigma U+3A3, capital beta U+392 in; alpha U+3B1, sigma U+3C3, final sigma U+3C2, beta U+3B2 out.
    const rows = [_][2][]const u8{
        // After a letter and at the end of the text, or before something that is not a letter: final.
        .{ "\u{391}\u{3A3}", "\u{3B1}\u{3C2}" },
        .{ "A\u{3A3}", "a\u{3C2}" },
        .{ "\u{391}\u{3A3} \u{392}", "\u{3B1}\u{3C2}-\u{3B2}" },
        .{ "\u{391}\u{3A3}1", "\u{3B1}\u{3C2}1" },
        .{ "\u{391}\u{3A3}\xFF", "\u{3B1}\u{3C2}" },
        .{ "\u{3A3}\u{3A3}", "\u{3C3}\u{3C2}" },
        // Before a letter: not final.
        .{ "\u{391}\u{3A3}\u{391}", "\u{3B1}\u{3C3}\u{3B1}" },
        // Alone, at the start, or after something that is not a letter: not final.
        .{ "\u{3A3}", "\u{3C3}" },
        .{ "1\u{3A3}", "1\u{3C3}" },
        .{ "-\u{3A3}", "-\u{3C3}" },
        .{ "_\u{3A3}", "_\u{3C3}" },
        .{ "\u{391} \u{3A3}", "\u{3B1}-\u{3C3}" },
        .{ ".\u{3A3}", "\u{3C3}" },
        .{ "\u{391}\xFF\u{3A3}", "\u{3B1}\u{3C3}" },
    };
    for (rows) |row| try expectSlug(a, row[0], row[1]);
}

test "slug_drops_bytes_that_are_not_utf8" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // A lead byte that is not one, a character cut short at the end, a continuation byte that is not one, a surrogate, a cut 2-byte one.
    try expectSlug(a, "a\xFFb", "ab");
    try expectSlug(a, "a\xE2\x82", "a");
    try expectSlug(a, "a\xE2\x82b", "ab");
    try expectSlug(a, "\xED\xA0\x80", "");
    try expectSlug(a, "a\xC3", "a");
}

test "slug_writes_characters_of_each_length" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectSlug(a, "a", "a");
    try expectSlug(a, "\u{E9}", "\u{E9}");
    try expectSlug(a, "\u{4E00}", "\u{4E00}");
    try expectSlug(a, "\u{20000}", "\u{20000}");
    try expectSlug(a, "\u{1D400}x", "\u{1D400}x");
    // A capital that lowers to a character of another length: U+1E9E (3 bytes) gives U+DF (2 bytes).
    try expectSlug(a, "\u{1E9E}", "\u{DF}");
}

/// Gives each heading to one Slugger with the n-th allocation failing, for every n until the run succeeds: each failure is returned as
/// `error.OutOfMemory`.
fn everyAllocationFails(headings: []const []const u8) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        var g: slug.Slugger = .{};
        if (giveAll(&g, failing.allocator(), headings)) {
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}

fn giveAll(g: *slug.Slugger, a: std.mem.Allocator, headings: []const []const u8) !void {
    for (headings) |h| _ = try g.next(a, h);
}

test "slugger_every_allocation_that_fails_is_returned_as_OutOfMemory" {
    const singles = [_][]const u8{
        "abc",
        "ab_",
        "_a_",
        "x_",
        "_",
        "\\*",
        "\\a",
        "`a`",
        "`a\nb`",
        "``a",
        "<https://example.com>",
        "<b>x",
        "<",
        "[a](b)",
        "[a",
        "![a](b)",
        "!",
        "&#233;",
        "&amp;x",
        "&",
        "\u{130}",
        "\u{3A3}",
        "\u{3A3}\u{3A3}",
        "a _b_ `c` [d](e) &amp; \u{3A3} \u{130} \u{1F680}",
    };
    for (singles) |h| {
        const one = [_][]const u8{h};
        try everyAllocationFails(&one);
    }
    // A repeat is numbered with an allocation of its own.
    const repeats = [_][]const u8{ "x", "x", "x" };
    try everyAllocationFails(&repeats);
}
