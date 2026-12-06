//! abi_version_symbol_changes_refused_by_reader: a caller built against another ABI version is refused by both store opens
//! (`GS_E_ABI_VERSION`, no handle made) before anything else is read, and the library reports its own version; graphstore.h agrees with the
//! library: the same `GRAPHSTORE_ABI_VERSION`, a `#define` of the same number for every code, the digest length and the layer kinds and no
//! other, and a declaration for every exported `gs_` function and no other (the header check is shown to report a renumbered code, a missing and an extra declaration). The
//! exported functions answer as the `Api` they wrap. Red if the header or the library moves without the other, or an old caller gets past
//! the version check.
const std = @import("std");
const capi = @import("capi.zig");
const C = @import("capi_testkit.zig");
const t = std.testing;

const header = @embedFile("graphstore.h");

test "abi_version_symbol_changes_refused_by_reader: another version is refused by both opens, and no handle is made" {
    var api = capi.Api{ .gpa = t.allocator };
    defer api.deinit();
    for ([_]u32{ 0, capi.abi_version - 1, capi.abi_version + 1, std.math.maxInt(u32) }) |v| {
        var h: u64 = 7;
        // The other arguments would be refused too (a NULL path with a length, a NULL out pointer): the version is checked first.
        try C.expectCode(.abi_version, api.storeOpenDir(v, null, 3, null));
        try C.expectCode(.abi_version, api.storeOpenDir(v, ".", 1, &h));
        try t.expectEqualStrings("AbiVersion", std.mem.span(capi.lastError()));
        try C.expectCode(.abi_version, api.storeOpenHttp(v, .{ null, null, null, null, null }, .{ 1, 1, 0, 0, 0 }, null));
        try C.expectCode(.abi_version, api.storeOpenHttp(v, .{ "http://h", "b", null, null, null }, .{ 8, 1, 0, 0, 0 }, &h));
        try t.expectEqual(@as(u64, 7), h);
    }
    try t.expectEqual(@as(usize, 0), api.handles.live);
    try t.expectEqual(capi.abi_version, capi.gs_abi_version());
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

/// The names of the functions `text` declares: each `gs_<name>(` outside comments.
fn declared(gpa: std.mem.Allocator, text: []const u8, names: *std.ArrayList([]const u8)) !void {
    const code = try stripComments(gpa, text);
    defer gpa.free(code);
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, code, i, "gs_")) |at| {
        var end = at;
        while (end < code.len and (std.ascii.isAlphanumeric(code[end]) or code[end] == '_')) end += 1;
        const before_ok = at == 0 or !(std.ascii.isAlphanumeric(code[at - 1]) or code[at - 1] == '_');
        if (before_ok and end < code.len and code[end] == '(') {
            try names.append(gpa, try gpa.dupe(u8, code[at..end]));
        }
        i = end;
    }
}

/// The exported functions of the library: its public declarations named `gs_...`.
const exported = blk: {
    var names: []const []const u8 = &.{};
    for (@typeInfo(capi).@"struct".decls) |d| {
        if (std.mem.startsWith(u8, d.name, "gs_")) names = names ++ &[_][]const u8{d.name};
    }
    break :blk names;
};

/// The header name of a code: `GS_<NAME>` for an answer, `GS_E_<NAME>` for a failure.
fn codeName(buf: []u8, c: capi.Code) []const u8 {
    const prefix = if (@intFromEnum(c) >= 10) "GS_E_" else "GS_";
    @memcpy(buf[0..prefix.len], prefix);
    const tag = @tagName(c);
    for (tag, buf[prefix.len..][0..tag.len]) |ch, *o| o.* = std.ascii.toUpper(ch);
    return buf[0 .. prefix.len + tag.len];
}

/// The header's `GS_` constants that are not codes, and their values in the library.
const constants = [_]struct { []const u8, i64 }{
    .{ "GS_DIGEST_LEN", 32 },
    .{ "GS_LAYER_BASE", capi.layer_base },
    .{ "GS_LAYER_DELTA", capi.layer_delta },
};

/// What differs between `text` (a header) and the library, one line each, in `out`.
fn problems(gpa: std.mem.Allocator, text: []const u8, out: *std.ArrayList(u8)) !void {
    if (define(text, "GRAPHSTORE_ABI_VERSION") != capi.abi_version) try out.print(gpa, "GRAPHSTORE_ABI_VERSION is not {d}\n", .{capi.abi_version});
    // Each code has its #define with its number...
    var buf: [64]u8 = undefined;
    for (std.enums.values(capi.Code)) |c| {
        const name = codeName(&buf, c);
        if (define(text, name) != @intFromEnum(c)) try out.print(gpa, "{s} is not {d}\n", .{ name, @intFromEnum(c) });
    }
    // ...and every other GS_ #define is one of the library's constants, with its value.
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |l| {
        var words = std.mem.tokenizeAny(u8, l, " \t");
        if (!std.mem.eql(u8, words.next() orelse continue, "#define")) continue;
        const name = words.next() orelse continue;
        if (!std.mem.startsWith(u8, name, "GS_")) continue;
        const constant = for (constants) |k| {
            if (std.mem.eql(u8, k[0], name)) break true;
        } else false;
        const known = constant or for (std.enums.values(capi.Code)) |c| {
            if (std.mem.eql(u8, codeName(&buf, c), name)) break true;
        } else false;
        if (!known) try out.print(gpa, "{s} is no code of the library\n", .{name});
    }
    for (constants) |k| {
        if (define(text, k[0]) != k[1]) try out.print(gpa, "{s} is not {d}\n", .{ k[0], k[1] });
    }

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

test "abi_version_symbol_changes_refused_by_reader: graphstore.h has the library's version, codes and functions" {
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try problems(t.allocator, header, &out);
    try t.expectEqualStrings("", out.items);
    // The list the check compares is the library's: the first and the last function of capi.zig are in it.
    try t.expectEqualStrings("gs_abi_version", exported[0]);
    try t.expectEqualStrings("gs_close", exported[exported.len - 1]);
}

test "abi_version_symbol_changes_refused_by_reader: the header check reports a moved version, a renumbered code, and a missing and an extra function" {
    var edited: std.ArrayList(u8) = .empty;
    defer edited.deinit(t.allocator);
    try edited.appendSlice(t.allocator, header);
    const edits = [_][2][]const u8{
        .{ "#define GRAPHSTORE_ABI_VERSION 1\n", "#define GRAPHSTORE_ABI_VERSION 2\n" },
        .{ "#define GS_E_BLOCK_CRC 42\n", "#define GS_E_BLOCK_CRC 47\n" },
        .{ "#define GS_LAYER_DELTA 2\n", "#define GS_LAYER_DELTA 3\n" },
        .{ "#define GS_E_OTHER 99\n", "#define GS_E_OTHER 99\n#define GS_E_NEW 98\n" },
        .{ "int32_t gs_reader_digest(", "int32_t gs_reader_digest_v2(" },
        .{ "int32_t gs_close(uint64_t handle);", "int32_t gs_close(uint64_t handle);\nint32_t gs_reopen(uint64_t handle); /* gs_comment(x) */" },
    };
    for (edits) |e| {
        const at = std.mem.indexOf(u8, edited.items, e[0]) orelse return error.EditNotFound;
        try edited.replaceRange(t.allocator, at, e[0].len, e[1]);
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try problems(t.allocator, edited.items, &out);
    try t.expectEqualStrings(
        \\GRAPHSTORE_ABI_VERSION is not 1
        \\GS_E_BLOCK_CRC is not 42
        \\GS_E_NEW is no code of the library
        \\GS_LAYER_DELTA is not 2
        \\gs_reader_digest is declared 0 times
        \\gs_reader_digest_v2 is not exported by the library
        \\gs_reopen is not exported by the library
        \\
    , out.items);
    try t.expectError(error.UnclosedComment, stripComments(t.allocator, "a /* b"));
}

test "abi_version_symbol_changes_refused_by_reader: the exported functions answer as the Api they wrap" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var store: u64 = 0;
    try C.expectCode(.ok, capi.gs_store_open_dir(capi.abi_version, s.path.ptr, s.path.len, &store));
    var http: u64 = 0;
    try C.expectCode(.bad_endpoint, capi.gs_store_open_http(capi.abi_version, "ftp://h", 7, "b", 1, null, 0, null, 0, null, 0, &http));
    try t.expectEqualStrings("BadEndpoint", std.mem.span(capi.gs_last_error()));
    var head: u64 = 0;
    try C.expectCode(.ok, capi.gs_open_head(store, C.space.ptr, C.space.len, &head));
    var old: u64 = 0;
    try C.expectCode(.ok, capi.gs_open_at_digest(store, C.space.ptr, C.space.len, &s.graph.trunk1, &old));
    var d: [32]u8 = undefined;
    try C.expectCode(.ok, capi.gs_reader_digest(head, &d));
    try t.expectEqualSlices(u8, &s.graph.trunk2, &d);

    var v: ?[*]const u8 = null;
    var n: usize = 0;
    try C.expectCode(.ok, capi.gs_get(old, "multi", 5, "key00010", 8, &v, &n));
    try t.expectEqualSlices(u8, "\x00v00010", v.?[0..n]);
    try C.expectCode(.no_row, capi.gs_get(head, "multi", 5, "key00010", 8, &v, &n));

    var rows: u64 = 0;
    try C.expectCode(.ok, capi.gs_scan(head, "multi", 5, "key00150", 8, "key00151", 8, &rows));
    var k: ?[*]const u8 = null;
    var kn: usize = 0;
    try C.expectCode(.ok, capi.gs_scan_next(rows, &k, &kn, &v, &n));
    try t.expectEqualStrings("key00150", k.?[0..kn]);
    try C.expectCode(.ok, capi.gs_scan_next(rows, &k, &kn, &v, &n));
    try t.expectEqualStrings("key00150a", k.?[0..kn]);
    try t.expectEqualSlices(u8, "\x00new", v.?[0..n]);
    try C.expectCode(.end, capi.gs_scan_next(rows, &k, &kn, &v, &n));

    try C.expectCode(.in_use, capi.gs_close(store));
    for ([_]u64{ rows, head, old, store }) |h| try C.expectCode(.ok, capi.gs_close(h));
    try C.expectCode(.invalid_handle, capi.gs_close(store));
}

test "abi_version_symbol_changes_refused_by_reader: the exported writing functions answer as the Api they wrap" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var store: u64 = 0;
    try C.expectCode(.ok, capi.gs_store_open_dir(capi.abi_version, s.path.ptr, s.path.len, &store));
    var b: u64 = 0;
    try C.expectCode(.ok, capi.gs_table_begin(store, &b));
    try C.expectCode(.ok, capi.gs_table_put(b, "key00040", 8, "\x00new", 4));
    try C.expectCode(.key_order, capi.gs_table_put(b, "key00039", 8, "\x00new", 4));
    var layer: [32]u8 = undefined;
    try C.expectCode(.ok, capi.gs_table_finish(b, &layer));

    var first: u64 = 0;
    try C.expectCode(.ok, capi.gs_manifest_begin(store, C.space.ptr, C.space.len, 1, &first));
    var d: [32]u8 = undefined;
    try C.expectCode(.stale_parent, capi.gs_manifest_commit(first, &d));
    try C.expectCode(.ok, capi.gs_close(first));

    var m: u64 = 0;
    try C.expectCode(.ok, capi.gs_manifest_begin_from(store, C.space.ptr, C.space.len, &s.graph.trunk2, &m));
    try C.expectCode(.ok, capi.gs_manifest_set_table(m, "added", 5, 1));
    try C.expectCode(.ok, capi.gs_manifest_push_layer(m, "added", 5, &layer, 1, capi.layer_base));
    try C.expectCode(.ok, capi.gs_manifest_push_layer(m, "multi", 5, &layer, 0, capi.layer_delta));
    try C.expectCode(.ok, capi.gs_manifest_commit(m, &d));

    var reader: u64 = 0;
    try C.expectCode(.ok, capi.gs_open_head(store, C.space.ptr, C.space.len, &reader));
    var head: [32]u8 = undefined;
    try C.expectCode(.ok, capi.gs_reader_digest(reader, &head));
    try t.expectEqualSlices(u8, &d, &head);
    var v: ?[*]const u8 = null;
    var n: usize = 0;
    try C.expectCode(.ok, capi.gs_get(reader, "added", 5, "key00040", 8, &v, &n));
    try t.expectEqualSlices(u8, "\x00new", v.?[0..n]);
    try C.expectCode(.ok, capi.gs_get(reader, "multi", 5, "key00040", 8, &v, &n));
    try t.expectEqualSlices(u8, "\x00new", v.?[0..n]);
    for ([_]u64{ reader, store }) |h| try C.expectCode(.ok, capi.gs_close(h));
}
