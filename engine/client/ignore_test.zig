//! What a capture leaves out: the globs and paths of RULES.toml's `ignore`, refused when they are not of the schema's form, and the
//! patterns of `.gitignore` files as git reads them, the deeper file and the later line deciding.
const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const ignore = @import("ignore.zig");

/// The names of `path`.
fn split(a: Allocator, path: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |n| try out.append(a, n);
    return out.items;
}

/// Whether the RULES.toml entry `entry` leaves out `path`.
fn rulesMatch(a: Allocator, entry: []const u8, path: []const u8) !bool {
    var bad: []const u8 = "";
    const x = try ignore.Ignores.init(a, &.{entry}, &bad);
    return x.ignored(try split(a, path), false);
}

test "ignore: one name's pattern: stars, question marks, classes, ranges and escapes" {
    const Case = struct { pat: []const u8, name: []const u8, git: bool, rules: bool };
    const cases = [_]Case{
        .{ .pat = "", .name = "", .git = true, .rules = true },
        .{ .pat = "", .name = "a", .git = false, .rules = false },
        .{ .pat = "*", .name = "", .git = true, .rules = true },
        .{ .pat = "*.o", .name = "main.o", .git = true, .rules = true },
        .{ .pat = "*.o", .name = "main.c", .git = false, .rules = false },
        .{ .pat = "a*b*c", .name = "aXbYbZc", .git = true, .rules = true },
        .{ .pat = "a*b*c", .name = "aXbYbZ", .git = false, .rules = false },
        .{ .pat = "*a", .name = "bbb", .git = false, .rules = false },
        .{ .pat = "a**", .name = "abc", .git = true, .rules = true },
        .{ .pat = "?", .name = "x", .git = true, .rules = true },
        .{ .pat = "?", .name = "", .git = false, .rules = false },
        .{ .pat = "ab", .name = "a", .git = false, .rules = false },
        .{ .pat = "[ab]", .name = "b", .git = true, .rules = true },
        .{ .pat = "[ab]", .name = "c", .git = false, .rules = false },
        .{ .pat = "[a-c]x", .name = "bx", .git = true, .rules = true },
        .{ .pat = "[a-c]x", .name = "dx", .git = false, .rules = false },
        .{ .pat = "[!a]", .name = "b", .git = true, .rules = true },
        .{ .pat = "[!a]", .name = "a", .git = false, .rules = false },
        .{ .pat = "[^a]", .name = "b", .git = true, .rules = false },
        .{ .pat = "[^a]", .name = "^", .git = true, .rules = true },
        .{ .pat = "[^a]", .name = "a", .git = false, .rules = true },
        .{ .pat = "[]]", .name = "]", .git = true, .rules = true },
        .{ .pat = "[!]]", .name = "]", .git = false, .rules = false },
        .{ .pat = "[a-]", .name = "-", .git = true, .rules = true },
        .{ .pat = "[-a]", .name = "-", .git = true, .rules = true },
        .{ .pat = "[\\]]", .name = "]", .git = true, .rules = true },
        .{ .pat = "[0-\\9]", .name = "5", .git = true, .rules = true },
        .{ .pat = "[ab", .name = "a", .git = false, .rules = false },
        .{ .pat = "[a\\", .name = "a", .git = false, .rules = false },
        .{ .pat = "[a-\\", .name = "a", .git = false, .rules = false },
        .{ .pat = "\\*", .name = "*", .git = true, .rules = true },
        .{ .pat = "\\*", .name = "x", .git = false, .rules = false },
        .{ .pat = "a\\", .name = "a\\", .git = false, .rules = false },
        .{ .pat = "*[0-9]", .name = "v10", .git = true, .rules = true },
    };
    for (cases) |c| {
        const git = ignore.matchName(c.pat, c.name, .git);
        const rules = ignore.matchName(c.pat, c.name, .rules);
        if (git != c.git or rules != c.rules) std.debug.print("pattern `{s}`, name `{s}`: git {}, rules {}\n", .{ c.pat, c.name, git, rules });
        try t.expectEqual(c.git, git);
        try t.expectEqual(c.rules, rules);
    }
}

test "ignore: git's POSIX classes name their characters, and an unknown or unclosed one matches nothing" {
    const Case = struct { class: []const u8, in: u8, out: u8 };
    const cases = [_]Case{
        .{ .class = "alnum", .in = '7', .out = '_' },
        .{ .class = "alpha", .in = 'q', .out = '7' },
        .{ .class = "blank", .in = '\t', .out = 'x' },
        .{ .class = "blank", .in = ' ', .out = '\n' },
        .{ .class = "cntrl", .in = 0x07, .out = 'a' },
        .{ .class = "digit", .in = '5', .out = 'a' },
        .{ .class = "graph", .in = '!', .out = ' ' },
        .{ .class = "graph", .in = 'a', .out = 0x7f },
        .{ .class = "lower", .in = 'a', .out = 'A' },
        .{ .class = "print", .in = ' ', .out = 0x7f },
        .{ .class = "punct", .in = '.', .out = 'a' },
        .{ .class = "punct", .in = '~', .out = ' ' },
        .{ .class = "space", .in = '\n', .out = 'a' },
        .{ .class = "upper", .in = 'Z', .out = 'z' },
        .{ .class = "xdigit", .in = 'f', .out = 'g' },
    };
    var buf: [32]u8 = undefined;
    for (cases) |c| {
        const pat = try std.fmt.bufPrint(&buf, "[[:{s}:]]", .{c.class});
        try t.expect(ignore.matchName(pat, &.{c.in}, .git));
        try t.expect(!ignore.matchName(pat, &.{c.out}, .git));
    }
    try t.expect(ignore.matchName("[x[:digit:]]", "x", .git));
    try t.expect(!ignore.matchName("[[:digits:]]", "1", .git));
    try t.expect(!ignore.matchName("[[:digit", "1", .git));
    // Not a class for the globs of RULES.toml: `[[:digit:]` is a class of `[`, `:`, `d`, `i`, `g` and `t`, then `]`.
    try t.expect(ignore.matchName("[[:digit:]]", ":]", .rules));
}

test "ignore: a path of RULES.toml leaves out that path and what is below it, a glob what it matches, and `.` everything" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { entry: []const u8, path: []const u8, out: bool };
    const cases = [_]Case{
        .{ .entry = "third_party/big", .path = "third_party/big", .out = true },
        .{ .entry = "third_party/big", .path = "third_party/bigger", .out = false },
        .{ .entry = "third_party/big", .path = "third_party", .out = false },
        .{ .entry = "a\\b", .path = "a\\b", .out = true },
        .{ .entry = ".", .path = "anything", .out = true },
        .{ .entry = "*.o", .path = "x.o", .out = true },
        .{ .entry = "*.o", .path = "src/x.o", .out = false },
        .{ .entry = "**/*.o", .path = "src/deep/x.o", .out = true },
        .{ .entry = "**/*.o", .path = "x.o", .out = true },
        .{ .entry = "x/**/y", .path = "x/y", .out = true },
        .{ .entry = "x/**/y", .path = "x/a/b/y", .out = true },
        .{ .entry = "x/**/y", .path = "x/a/b/z", .out = false },
        .{ .entry = "x/**/**/y", .path = "x/a/y", .out = true },
        .{ .entry = "x/**", .path = "x/a", .out = true },
        .{ .entry = "x/**", .path = "x", .out = false },
        .{ .entry = "**", .path = "x", .out = true },
        .{ .entry = "{out,build}/*", .path = "build/x", .out = true },
        .{ .entry = "{out,build}/*", .path = "src/x", .out = false },
        .{ .entry = "a/{b/c,d}", .path = "a/b/c", .out = true },
        .{ .entry = "{a,b}{1,2}", .path = "b2", .out = true },
        .{ .entry = "[{]x}", .path = "{x}", .out = true },
        .{ .entry = "\\{x}", .path = "{x}", .out = true },
        .{ .entry = "{a\\,b,c}", .path = "a,b", .out = true },
        .{ .entry = "{[ab],c}", .path = "b", .out = true },
        .{ .entry = "\\*\\*", .path = "**", .out = true },
        .{ .entry = "x}*", .path = "x}y", .out = true },
    };
    for (cases) |c| {
        const got = try rulesMatch(a, c.entry, c.path);
        if (got != c.out) std.debug.print("entry `{s}`, path `{s}`: {}\n", .{ c.entry, c.path, got });
        try t.expectEqual(c.out, got);
    }
}

test "ignore: an entry of RULES.toml not of the schema's form is refused with the fault and the entry" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { entry: []const u8, err: ignore.GlobError };
    const many = "{a,b}" ** 13;
    const cases = [_]Case{
        .{ .entry = "*\\", .err = error.EndsWithEscape },
        .{ .entry = "*[ab", .err = error.UnclosedClass },
        .{ .entry = "[\\]", .err = error.UnclosedClass },
        .{ .entry = "{a,b", .err = error.UnclosedGroup },
        .{ .entry = "{a[,b}", .err = error.UnclosedClass },
        .{ .entry = "{a,{b}}", .err = error.NestedGroup },
        .{ .entry = "a**/b", .err = error.StarsInPart },
        .{ .entry = "**.o", .err = error.StarsInPart },
        .{ .entry = "*//x", .err = error.EmptyPart },
        .{ .entry = "/*", .err = error.EmptyPart },
        .{ .entry = "x//y", .err = error.EmptyPart },
        .{ .entry = many, .err = error.TooManyAlternatives },
    };
    for (cases) |c| {
        var bad: []const u8 = "";
        try t.expectError(c.err, ignore.Ignores.init(a, &.{ "fine", c.entry }, &bad));
        try t.expectEqualStrings(c.entry, bad);
    }
    var bad: []const u8 = "";
    const fits = try ignore.Ignores.init(a, &.{"{a,b}" ** 12}, &bad);
    try t.expectEqual(@as(usize, 4096), fits.entries.len);
}

/// Whether `path` (a directory when `is_dir`) is left out by `.gitignore` files: `files` are (directory, text), the root's first.
fn gitMatch(a: Allocator, files: []const [2][]const u8, path: []const u8, is_dir: bool) !bool {
    var x: ignore.Ignores = .{};
    for (files) |f| {
        const depth = if (f[0].len == 0) 0 else (try split(a, f[0])).len;
        try x.frames.append(a, .{ .depth = depth, .rules = try ignore.parseGitignore(a, f[1]) });
    }
    return x.ignored(try split(a, path), is_dir);
}

test "ignore: .gitignore patterns as git reads them: anchors, directories only, negation, depth and the lines that hold none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = "\xef\xbb\xbf# comment\r\n\n   \n*.log\r\n!keep.log\nbuild/\n/out\ndoc/*.html\nspace\\ \ntrail   \n!\n/\n**/gen\nlib/**\nx/**/y\n**\n!**/*.c\n!**/\n";
    const Case = struct { path: []const u8, dir: bool, out: bool };
    const cases = [_]Case{
        .{ .path = "a.log", .dir = false, .out = true },
        .{ .path = "deep/er/a.log", .dir = false, .out = true },
        .{ .path = "keep.log", .dir = false, .out = true },
        .{ .path = "build", .dir = true, .out = false },
        .{ .path = "x.c", .dir = false, .out = false },
        .{ .path = "any", .dir = true, .out = false },
    };
    for (cases) |c| try t.expectEqual(c.out, try gitMatch(a, &.{.{ "", root }}, c.path, c.dir));

    const plain_rules = "*.log\n!keep.log\nbuild/\n/out\ndoc/*.html\nspace\\ \ntrail   \n**/gen\nlib/**\nx/**/y\n# not/a/pattern\n";
    const more = [_]Case{
        .{ .path = "keep.log", .dir = false, .out = false },
        .{ .path = "build", .dir = false, .out = false },
        .{ .path = "src/build", .dir = true, .out = true },
        .{ .path = "out", .dir = true, .out = true },
        .{ .path = "src/out", .dir = true, .out = false },
        .{ .path = "doc/a.html", .dir = false, .out = true },
        .{ .path = "src/doc/a.html", .dir = false, .out = false },
        .{ .path = "space ", .dir = false, .out = true },
        .{ .path = "trail", .dir = false, .out = true },
        .{ .path = "trail ", .dir = false, .out = false },
        .{ .path = "a/b/gen", .dir = true, .out = true },
        .{ .path = "lib", .dir = true, .out = false },
        .{ .path = "lib/z", .dir = false, .out = true },
        .{ .path = "x/m/n/y", .dir = false, .out = true },
        .{ .path = "#", .dir = false, .out = false },
    };
    for (more) |c| {
        const got = try gitMatch(a, &.{.{ "", plain_rules }}, c.path, c.dir);
        if (got != c.out) std.debug.print("path `{s}`: {}\n", .{ c.path, got });
        try t.expectEqual(c.out, got);
    }

    // The deeper file decides over the one above it, and its patterns are read from its own directory.
    const files = [_][2][]const u8{ .{ "", "*.log\n" }, .{ "sub", "!*.log\n/top\n" } };
    try t.expect(!try gitMatch(a, &files, "sub/x.log", false));
    try t.expect(try gitMatch(a, files[0..1], "other/x.log", false));
    try t.expect(try gitMatch(a, &files, "sub/top", false));
    try t.expect(!try gitMatch(a, &files, "sub/deeper/top", false));

    // The lines that hold no pattern give none.
    try t.expectEqual(@as(usize, 0), (try ignore.parseGitignore(a, "\xef\xbb\xbf\n# x\n   \n/\n!/\n")).len);
}

/// The globs of RULES.toml and a `.gitignore`, compiled with an allocator that fails at `ctx.index`.
const Sweep = struct {
    fn go(_: Sweep, alloc: Allocator) !void {
        var bad: []const u8 = "";
        _ = try ignore.Ignores.init(alloc, &.{ "lit/path", "{a,b}/**/x/*.o", "c", "p/q/**/r", "**/s" }, &bad);
        _ = try ignore.parseGitignore(alloc, "*.log\n/a/**/b/\n**/c\n/a/b/**/c\n");
    }
};

test "ignore: every allocation that fails, of an entry or of a .gitignore, fails with OutOfMemory" {
    var index: usize = 0;
    while (true) : (index += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = t.FailingAllocator.init(backing.allocator(), .{ .fail_index = index });
        (Sweep{}).go(failing.allocator()) catch |e| {
            try t.expect(e == error.OutOfMemory);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        break;
    }
}
