//! The version check and the header: every open refuses a caller of another version before anything else is read, and farmrunner.h agrees
//! with the library, number for number and function for function.
const std = @import("std");
const capi = @import("capi.zig");
const run = @import("run.zig");
const t = std.testing;

const header = @embedFile("farmrunner.h");

test "farmrunner abi: a caller of another version is refused by every open before anything else is read, and no handle is made" {
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    const root: [32]u8 = @splat(0);
    for ([_]u32{ 0, capi.abi_version + 1, std.math.maxInt(u32) }) |v| {
        var h: u64 = 7;
        const refused = @intFromEnum(capi.Code.abi_version);
        try t.expectEqual(refused, api.runOpen(v, null));
        try t.expectEqual(refused, api.runOpen(v, &h));
        try t.expectEqual(refused, api.treeOpen(v, null, 3, null, null));
        try t.expectEqual(refused, api.treeOpen(v, ".", 1, &root, &h));
        // A graph open reads neither its store nor its digest first: neither is there.
        const nowhere: capi.Api.Where = .{ .store = null, .store_len = 5, .space = null, .space_len = 4, .cell = null, .cell_len = 4 };
        try t.expectEqual(refused, api.graphOpen(v, nowhere, .head, &h));
        try t.expectEqual(refused, api.graphOpen(v, nowhere, .{ .trunk = 1 }, null));
        try t.expectEqual(refused, api.graphOpenDigest(v, nowhere, null, &h));
        try t.expectEqualStrings("AbiVersion", std.mem.span(capi.lastError()));
        try t.expectEqual(@as(u64, 7), h);
    }
    try t.expectEqual(@as(usize, 0), api.handles.live);
    try t.expectEqual(capi.abi_version, capi.fr_abi_version());
}

/// The value of `#define <name> <number>` in `text`, or null.
fn define(text: []const u8, name: []const u8) ?i64 {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        var words = std.mem.tokenizeAny(u8, l, " \t");
        if (!std.mem.eql(u8, words.next() orelse continue, "#define")) continue;
        if (!std.mem.eql(u8, words.next() orelse continue, name)) continue;
        return std.fmt.parseInt(i64, words.next() orelse return null, 10) catch null;
    }
    return null;
}

/// `text` without its `/* ... */` comments.
fn stripComments(gpa: std.mem.Allocator, text: []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    var rest = text;
    while (std.mem.indexOf(u8, rest, "/*")) |open| {
        try out.appendSlice(gpa, rest[0..open]);
        const close = std.mem.indexOfPos(u8, rest, open + 2, "*/") orelse return error.UnclosedComment;
        rest = rest[close + 2 ..];
    }
    try out.appendSlice(gpa, rest);
    return out.toOwnedSlice(gpa);
}

/// The names of the functions `text` declares: each `fr_<name>(` outside comments.
fn declared(gpa: std.mem.Allocator, text: []const u8, names: *std.ArrayList([]const u8)) !void {
    const code = try stripComments(gpa, text);
    defer gpa.free(code);
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, code, i, "fr_")) |at| {
        var end = at;
        while (end < code.len and (std.ascii.isAlphanumeric(code[end]) or code[end] == '_')) end += 1;
        const before_ok = at == 0 or !(std.ascii.isAlphanumeric(code[at - 1]) or code[at - 1] == '_');
        if (before_ok and end < code.len and code[end] == '(') {
            try names.append(gpa, try gpa.dupe(u8, code[at..end]));
        }
        i = end;
    }
}

/// The exported functions of the library: its public declarations named `fr_...`.
const exported = blk: {
    var names: []const []const u8 = &.{};
    for (@typeInfo(capi).@"struct".decls) |d| {
        if (std.mem.startsWith(u8, d.name, "fr_")) names = names ++ &[_][]const u8{d.name};
    }
    break :blk names;
};

/// The header name of a code: `FR_<NAME>` for an answer, `FR_E_<NAME>` for a failure.
fn codeName(buf: []u8, c: capi.Code) []const u8 {
    const prefix = if (@intFromEnum(c) >= 10) "FR_E_" else "FR_";
    @memcpy(buf[0..prefix.len], prefix);
    const tag = @tagName(c);
    for (tag, buf[prefix.len..][0..tag.len]) |ch, *o| o.* = std.ascii.toUpper(ch);
    return buf[0 .. prefix.len + tag.len];
}

/// The header name of a way rule files mark targets.
fn ruleFilesName(buf: []u8, r: capi.RuleFiles) []const u8 {
    return std.ascii.upperString(buf, std.fmt.bufPrint(buf[32..], "fr_rule_files_{s}", .{@tagName(r)}) catch unreachable);
}

/// The header's `FR_` constant that is no code and no option, and its value.
const digest_len = "FR_DIGEST_LEN";

/// The header name of an option.
fn optionName(buf: []u8, o: run.Option) []const u8 {
    return std.ascii.upperString(buf, std.fmt.bufPrint(buf[32..], "fr_opt_{s}", .{@tagName(o)}) catch unreachable);
}

/// What differs between `text` (a header) and the library, one line each, in `out`.
fn problems(gpa: std.mem.Allocator, text: []const u8, out: *std.ArrayList(u8)) !void {
    if (define(text, "FARMRUNNER_ABI_VERSION") != capi.abi_version) try out.print(gpa, "FARMRUNNER_ABI_VERSION is not {d}\n", .{capi.abi_version});
    // Each code has its #define with its number...
    var buf: [64]u8 = undefined;
    for (std.enums.values(capi.Code)) |c| {
        const name = codeName(&buf, c);
        if (define(text, name) != @intFromEnum(c)) try out.print(gpa, "{s} is not {d}\n", .{ name, @intFromEnum(c) });
    }
    // ...and each option its own...
    for (std.enums.values(run.Option)) |x| {
        const name = optionName(&buf, x);
        if (define(text, name) != @intFromEnum(x)) try out.print(gpa, "{s} is not {d}\n", .{ name, @intFromEnum(x) });
    }
    // ...and each way rule files mark targets its own...
    for (std.enums.values(capi.RuleFiles)) |x| {
        const name = ruleFilesName(&buf, x);
        if (define(text, name) != @intFromEnum(x)) try out.print(gpa, "{s} is not {d}\n", .{ name, @intFromEnum(x) });
    }
    // ...and every other FR_ #define is the length of a digest.
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        var words = std.mem.tokenizeAny(u8, l, " \t");
        if (!std.mem.eql(u8, words.next() orelse continue, "#define")) continue;
        const name = words.next() orelse continue;
        if (!std.mem.startsWith(u8, name, "FR_")) continue;
        const known = std.mem.eql(u8, name, digest_len) or for (std.enums.values(capi.Code)) |c| {
            if (std.mem.eql(u8, codeName(&buf, c), name)) break true;
        } else for (std.enums.values(run.Option)) |x| {
            if (std.mem.eql(u8, optionName(&buf, x), name)) break true;
        } else for (std.enums.values(capi.RuleFiles)) |x| {
            if (std.mem.eql(u8, ruleFilesName(&buf, x), name)) break true;
        } else false;
        if (!known) try out.print(gpa, "{s} is no number of the library\n", .{name});
    }
    if (define(text, digest_len) != 32) try out.print(gpa, "{s} is not 32\n", .{digest_len});

    var names: std.ArrayList([]const u8) = .empty;
    defer {
        for (names.items) |n| gpa.free(n);
        names.deinit(gpa);
    }
    try declared(gpa, text, &names);
    for (exported) |e| {
        var count: usize = 0;
        for (names.items) |d| count += @intFromBool(std.mem.eql(u8, d, e));
        if (count != 1) try out.print(gpa, "{s} is declared {d} times\n", .{ e, count });
    }
    for (names.items) |d| {
        const known = for (exported) |e| {
            if (std.mem.eql(u8, d, e)) break true;
        } else false;
        if (!known) try out.print(gpa, "{s} is not exported by the library\n", .{d});
    }
}

test "farmrunner abi: farmrunner.h has the library's version, codes, options and functions" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try problems(t.allocator, header, &out);
    try t.expectEqualStrings("", out.items);
    // The list the check compares is the library's: the first and the last function of capi.zig are in it.
    try t.expectEqualStrings("fr_abi_version", exported[0]);
    try t.expectEqualStrings("fr_close", exported[exported.len - 1]);
}

test "farmrunner abi: the header check reports a moved version, a renumbered code and option, a number of no use, and a missing and an extra function" {
    var edited: std.ArrayList(u8) = .empty;
    defer edited.deinit(t.allocator);
    try edited.appendSlice(t.allocator, header);
    const edits = [_][2][]const u8{
        .{ "#define FARMRUNNER_ABI_VERSION 1\n", "#define FARMRUNNER_ABI_VERSION 2\n" },
        .{ "#define FR_E_BAD_FILE 41\n", "#define FR_E_BAD_FILE 47\n" },
        .{ "#define FR_OPT_TOKEN 4\n", "#define FR_OPT_TOKEN 5\n" },
        .{ "#define FR_RULE_FILES_UNRECORDED 2\n", "#define FR_RULE_FILES_UNRECORDED 3\n" },
        .{ "#define FR_DIGEST_LEN 32\n", "#define FR_DIGEST_LEN 20\n" },
        .{ "#define FR_E_OTHER 99\n", "#define FR_E_OTHER 99\n#define FR_E_NEW 98\n" },
        .{ "int32_t fr_run_tree(", "int32_t fr_run_tree_v2(" },
        .{ "int32_t fr_close(uint64_t handle);", "int32_t fr_close(uint64_t handle);\nint32_t fr_reopen(uint64_t handle); /* fr_comment(x) */" },
    };
    for (edits) |e| {
        const at = std.mem.indexOf(u8, edited.items, e[0]) orelse return error.EditNotFound;
        try edited.replaceRange(t.allocator, at, e[0].len, e[1]);
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try problems(t.allocator, edited.items, &out);
    try t.expectEqualStrings(
        \\FARMRUNNER_ABI_VERSION is not 1
        \\FR_E_BAD_FILE is not 41
        \\FR_OPT_TOKEN is not 4
        \\FR_RULE_FILES_UNRECORDED is not 2
        \\FR_E_NEW is no number of the library
        \\FR_DIGEST_LEN is not 32
        \\fr_run_tree is declared 0 times
        \\fr_run_tree_v2 is not exported by the library
        \\fr_reopen is not exported by the library
        \\
    , out.items);
    try t.expectError(error.UnclosedComment, stripComments(t.allocator, "a /* b"));
}

const symbols = @import("symbols_kit.zig");

test "symbols.txt lists every exported function of capi.zig, sorted, and nothing else" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try symbols.problems(t.allocator, symbols.listed_text, exported, &out);
    try t.expectEqualStrings("", out.items);
}

test "the symbol list check reports a symbol not listed, one listed and not exported, and a line out of order or given twice" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    const listed =
        \\# a comment, and an empty line
        \\
        \\fr_b
        \\fr_a
        \\fr_c
        \\fr_c
        \\fr_gone
        \\
    ;
    try symbols.problems(t.allocator, listed, &.{ "fr_c", "fr_new", "fr_a", "fr_b" }, &out);
    try t.expectEqualStrings(
        \\fr_a is not after fr_b: the list is sorted, each once
        \\fr_c is not after fr_c: the list is sorted, each once
        \\fr_new is exported and not listed
        \\fr_gone is listed and not exported
        \\
    , out.items);
}
