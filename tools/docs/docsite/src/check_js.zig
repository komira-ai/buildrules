// SPDX-License-Identifier: Apache-2.0
//! The scripts of a dist, for check-dist (check_dist.zig): the modules a script imports, and what no script may use. Pure: no I/O.
//!
//! The policy has no `connect-src` and runs no string as code, and the site writes no markup from a string, so a script may not use
//! (`script-api`) a word of `forbidden` (a fetch, a string run as code, markup from a string), each a whole word (no letter, digit, `_`
//! or `$` next to it), anywhere in its text, comments and strings among it; nor a dynamic `import(`, whose target cannot be checked.
//! The text is not parsed: a word in a comment is refused as one in code is.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// What no script may use.
pub const forbidden = [_][]const u8{
    "fetch",
    "XMLHttpRequest",
    "WebSocket",
    "EventSource",
    "sendBeacon",
    "eval",
    "Function",
    "innerHTML",
    "outerHTML",
    "insertAdjacentHTML",
    "document.write",
    "importScripts",
};

/// A use of what no script may use: the word, or `import(`, and its line.
pub const Use = struct { what: []const u8, line: usize };

/// Every use in `text` of a word of `forbidden` or of a dynamic `import(`, in the order of the text.
pub fn uses(alloc: Allocator, text: []const u8) Allocator.Error![]const Use {
    var found: std.ArrayList(Use) = .empty;
    var line: usize = 1;
    for (text, 0..) |c, i| {
        line += @intFromBool(c == '\n');
        if (i > 0 and isWordByte(text[i - 1])) continue;
        for (forbidden) |w| {
            if (wordAt(text, i, w)) try found.append(alloc, .{ .what = w, .line = line });
        }
        if (wordAt(text, i, "import") and std.mem.startsWith(u8, std.mem.trimLeft(u8, text[i + "import".len ..], " \t\r\n"), "(")) {
            try found.append(alloc, .{ .what = "import(", .line = line });
        }
    }
    return found.items;
}

/// The modules `text`, the script at `path` (from the dist root), imports by a relative path: each `from '<path>'`, `import '<path>'`
/// and `import('<path>')` whose path starts with `./` or `../`, joined to the script's directory, `.` and `..` taken out. A path that
/// climbs above the dist root is kept with its `..`, so it names no file of dist.
pub fn imports(alloc: Allocator, path: []const u8, text: []const u8) Allocator.Error![]const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    for (text, 0..) |_, i| {
        if (i > 0 and isWordByte(text[i - 1])) continue;
        const after = if (wordAt(text, i, "from")) i + "from".len else if (wordAt(text, i, "import")) i + "import".len else continue;
        var rest = std.mem.trimLeft(u8, text[after..], " \t\r\n");
        if (rest.len > 0 and rest[0] == '(') rest = std.mem.trimLeft(u8, rest[1..], " \t\r\n");
        if (rest.len == 0 or (rest[0] != '\'' and rest[0] != '"')) continue;
        const end = std.mem.indexOfScalarPos(u8, rest, 1, rest[0]) orelse continue;
        const target = rest[1..end];
        if (!std.mem.startsWith(u8, target, "./") and !std.mem.startsWith(u8, target, "../")) continue;
        try found.append(alloc, try join(alloc, std.fs.path.dirnamePosix(path) orelse "", target));
    }
    return found.items;
}

/// `rel` from the directory `dir`, `/`-separated, each `.` and each `..` with the segment before it taken out; a `..` with no segment
/// before it is kept.
pub fn join(alloc: Allocator, dir: []const u8, rel: []const u8) Allocator.Error![]const u8 {
    var segs: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, try std.mem.concat(alloc, u8, &.{ dir, "/", rel }), '/');
    while (it.next()) |seg| {
        if (seg.len == 0 or std.mem.eql(u8, seg, ".")) continue;
        const back = std.mem.eql(u8, seg, "..") and segs.items.len > 0 and !std.mem.eql(u8, segs.items[segs.items.len - 1], "..");
        if (back) {
            _ = segs.pop();
        } else {
            try segs.append(alloc, seg);
        }
    }
    return std.mem.join(alloc, "/", segs.items);
}

fn isWordByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '$';
}

/// Whether `word` stands at `i` of `text` with no word byte after it (the caller has looked before it).
fn wordAt(text: []const u8, i: usize, word: []const u8) bool {
    if (!std.mem.startsWith(u8, text[i..], word)) return false;
    const after = i + word.len;
    return after == text.len or !isWordByte(text[after]);
}
