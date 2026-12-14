// SPDX-License-Identifier: Apache-2.0
//! render_md.zig, case by case: each rule of the type column (maps, oneofs, labels, every scalar type), the access option, streaming,
//! the type pages and the package page's line for each type, a service with no method, a package with no type, a file with no package,
//! the order of files, the refusals of two type pages for one path, of two other pages for one path and of two headings with one
//! anchor, a name that is not an identifier, the services a caller selects, and every allocation failing.

const std = @import("std");
const render_md = @import("render_md.zig");
const pool = @import("pool.zig");
const descriptor = @import("descriptor.zig");
const wire = @import("wire.zig");
const E = @import("encode_test.zig");
const S = @import("set_test.zig");
const R = @import("render_md_test.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

const opt = S.optional_label;
const rep = S.repeated_label;

test "render: kebab case, anchors and JSON names" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kebabs = [_][2][]const u8{
        .{ "SetDesired", "set-desired" }, .{ "HostGroups", "host-groups" }, .{ "MDMStatus", "mdm-status" },
        .{ "ListV2", "list-v2" },         .{ "Get2Fa", "get2-fa" },         .{ "ABC", "abc" },
        .{ "already", "already" },        .{ "", "" },                      .{ "a_B", "a_b" },
    };
    for (kebabs) |k| try t.expectEqualStrings(k[1], try render_md.kebab(a, k[0]));
    try t.expectEqualStrings("helloreplypage", try render_md.anchor(a, "HelloReply.Page"));
    try t.expectEqualStrings("a-b-c_d", try render_md.anchor(a, "A b-c_d!"));
    try t.expectEqualStrings("hostGroup", try render_md.jsonName(a, "host_group"));
    try t.expectEqualStrings("aB", try render_md.jsonName(a, "a__b"));
    try t.expectEqualStrings("x", try render_md.jsonName(a, "x_"));
    try t.expectEqualStrings("acme.v1.md", try render_md.packagePath(a, "acme.v1"));
    try t.expectEqualStrings("_no_package.md", try render_md.packagePath(a, ""));
    try t.expectEqualStrings("acme.v1/Req.Grp.md", try render_md.typePath(a, "acme.v1", "Req.Grp"));
    try t.expectEqualStrings("_no_package/M.md", try render_md.typePath(a, "", "M"));
}

fn accessOf(number: u32, value: wire.Value) []const u8 {
    const fields = [_]wire.Field{.{ .number = number, .value = value, .raw = "" }};
    const m: descriptor.Method = .{ .options = .{ .fields = &fields } };
    return render_md.access(&m);
}

test "render: the access option, and what is unclassified" {
    try t.expectEqualStrings("read-only", accessOf(50300, .{ .varint = 1 }));
    try t.expectEqualStrings("write", accessOf(50300, .{ .varint = 2 }));
    try t.expectEqualStrings("hidden", accessOf(50300, .{ .varint = 3 }));
    try t.expectEqualStrings("unclassified", accessOf(50300, .{ .varint = 0 }));
    try t.expectEqualStrings("unclassified", accessOf(50300, .{ .varint = 9 }));
    try t.expectEqualStrings("unclassified", accessOf(50300, .{ .len = "x" }));
    try t.expectEqualStrings("unclassified", accessOf(50301, .{ .varint = 1 }));
    const bare: descriptor.Method = .{};
    try t.expectEqualStrings("unclassified", render_md.access(&bare));
}

/// A map entry message nested in a message: `map_entry` set (MessageOptions field 7), and the fields `fields`.
fn entry(a: Allocator, name: []const u8, fields: []const []const u8) ![]u8 {
    return R.nested(a, name, &.{ try E.cat(a, fields), try E.msg(a, 7, &.{try E.int(a, 7, 1)}) });
}

/// The set of the type column's cases: one message, Req, with a field for each case, and a method that takes and returns it.
fn types(a: Allocator) ![]u8 {
    const f = R.field;
    const req = try R.message(a, "Req", &.{
        try f(a, "counts", 1, rep, S.message_type, ".acme.v1.Req.CountsEntry", &.{}),
        try f(a, "moods", 2, rep, S.message_type, ".acme.v1.Req.MoodsEntry", &.{}),
        try f(a, "bad", 3, rep, S.message_type, ".acme.v1.Req.BadEntry", &.{}),
        try f(a, "x", 4, opt, S.string_type, "", &.{try E.int32(a, 9, 0)}),
        try f(a, "y", 5, opt, S.string_type, "", &.{try E.int32(a, 9, 5)}),
        try f(a, "z", 6, opt, S.string_type, "", &.{try E.int32(a, 9, 1)}),
        try f(a, "w", 7, opt, S.string_type, "", &.{try E.int32(a, 9, 2)}),
        try f(a, "v", 8, opt, S.string_type, "", &.{try E.int32(a, 9, 3)}),
        try f(a, "must", 9, 2, S.string_type, "", &.{}),
        try f(a, "not_optional", 10, opt, S.string_type, "", &.{try E.int(a, 17, 0)}),
        try f(a, "odd_optional", 11, opt, S.string_type, "", &.{try E.str(a, 17, "x")}),
        try f(a, "odd_json", 12, opt, S.string_type, "", &.{try E.int(a, 10, 1)}),
        try f(a, "grouped", 13, opt, 10, ".acme.v1.Req.Grp", &.{}),
        try f(a, "untyped", 14, opt, 0, "", &.{}),
        try f(a, "d", 15, opt, 1, "", &.{}),
        try f(a, "fl", 16, opt, 2, "", &.{}),
        try f(a, "f32", 17, opt, 7, "", &.{}),
        try f(a, "b", 18, opt, 8, "", &.{}),
        try f(a, "u32", 19, opt, 13, "", &.{}),
        try f(a, "sf32", 20, opt, 15, "", &.{}),
        try f(a, "s32", 21, opt, 17, "", &.{}),
        try f(a, "levels", 22, rep, S.enum_type, ".acme.v1.Level", &.{}),
        try f(a, "empty_json", 23, opt, S.string_type, "", &.{try E.str(a, 10, "")}),
        try entry(a, "CountsEntry", &.{ try f(a, "key", 1, opt, S.string_type, "", &.{}), try f(a, "value", 2, opt, 3, "", &.{}) }),
        try entry(a, "MoodsEntry", &.{ try f(a, "key", 1, opt, S.int32_type, "", &.{}), try f(a, "value", 2, opt, S.enum_type, ".acme.v1.Mood", &.{}) }),
        try entry(a, "BadEntry", &.{try f(a, "key", 1, opt, S.string_type, "", &.{})}),
        try R.nested(a, "Grp", &.{}),
        // A field the decoder does not read, before the oneof declarations: `kind` (with its options, field 2); one that is a varint;
        // one that does not read; one whose name is a varint.
        try E.int(a, 99, 7),
        try E.msg(a, 8, &.{ try E.str(a, 1, "kind"), try E.msg(a, 2, &.{}) }),
        try E.int(a, 8, 1),
        try E.str(a, 8, "\xff"),
        try E.msg(a, 8, &.{try E.int(a, 1, 1)}),
    });
    return R.file(a, "acme/v1/t.proto", "acme.v1", &.{
        req,
        try R.enumOf(a, 5, "Mood", &.{"MOOD_UNSPECIFIED"}),
        try R.enumOf(a, 5, "Level", &.{ "LEVEL_UNSPECIFIED", "LEVEL_HIGH" }),
        // No field names it: it is on no page.
        try R.enumOf(a, 5, "Unused", &.{"UNUSED_UNSPECIFIED"}),
        // Comments on Req, on Mood and on a value of Level, so a type page shows a message's, an enum's and a value's comment; Req's
        // is two sentences and the package page lists it with the first; Grp's is white space only, and the package page lists it with
        // none.
        try E.msg(a, 9, &.{
            try R.doc(a, &.{ 4, 0 }, " The request. Of every method.\n"),
            try R.doc(a, &.{ 4, 0, 3, 3 }, "   \n"),
            try R.doc(a, &.{ 5, 0 }, " How one feels.\n"),
            try R.doc(a, &.{ 5, 1, 2, 1 }, " Very.\n"),
        }),
        try R.service(a, "Svc", &.{
            try R.rpc(a, "Do", ".acme.v1.Req", ".acme.v1.Req", &.{}),
            try R.rpc(a, "Watch", ".acme.v1.Req", ".acme.v1.Req", &.{ try E.int(a, 5, 1), try E.int(a, 6, 1) }),
        }),
    });
}

test "render: the type column, case by case" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: pool.Diagnostic = .{};
    const r = try R.renderSet(a, try types(a), .{}, &diag);
    const do = try R.pageOf(r, "Svc/Do.md");
    const rows = [_][]const u8{
        // A map is map<K, V>, the value with its JSON note or its link; a map entry with no value field is the repeated message.
        "| `counts` | `counts` | map<string, int64 (JSON: decimal string)> | 1 |",
        "| `moods` | `moods` | map<int32, [Mood](../acme.v1/Mood.md) (JSON: the value's name as a string)> | 2 |",
        "| `bad` | `bad` | repeated [Req.BadEntry](../acme.v1/Req.BadEntry.md) | 3 |",
        // A field of a oneof names it; a oneof the message does not declare, or whose declaration does not read, is `?`.
        "| `x` | `x` | string (oneof `kind`) | 4 |",
        "| `y` | `y` | string (oneof `?`) | 5 |",
        "| `z` | `z` | string (oneof `?`) | 6 |",
        "| `w` | `w` | string (oneof `?`) | 7 |",
        "| `v` | `v` | string (oneof `?`) | 8 |",
        "| `must` | `must` | required string | 9 |",
        // proto3_optional 0, or not a varint, is not optional; a json_name that is not a string is not one.
        "| `not_optional` | `notOptional` | string | 10 |",
        "| `odd_optional` | `oddOptional` | string | 11 |",
        "| `odd_json` | `oddJson` | string | 12 |",
        "| `grouped` | `grouped` | [Req.Grp](../acme.v1/Req.Grp.md) | 13 |",
        "| `untyped` | `untyped` | unknown type | 14 |",
        "| `d` | `d` | double | 15 |",
        "| `fl` | `fl` | float | 16 |",
        "| `f32` | `f32` | fixed32 | 17 |",
        "| `b` | `b` | bool | 18 |",
        "| `u32` | `u32` | uint32 | 19 |",
        "| `sf32` | `sf32` | sfixed32 | 20 |",
        "| `s32` | `s32` | sint32 | 21 |",
        // A repeated enum is a repeated link, not a map.
        "| `levels` | `levels` | repeated [Level](../acme.v1/Level.md) (JSON: the value's name as a string) | 22 |",
        // An empty json_name is no json_name.
        "| `empty_json` | `emptyJson` | string | 23 |",
    };
    for (rows) |row| {
        const line = try std.mem.concat(a, u8, &.{ "\n", row, " _No comment in the proto._ |\n" });
        t.expect(std.mem.indexOf(u8, do, line) != null) catch |e| {
            std.debug.print("no row {s} in\n{s}\n", .{ row, do });
            return e;
        };
    }
    try t.expect(std.mem.indexOf(u8, do, "## Request: Req\n") != null);
    const watch = try R.pageOf(r, "Svc/Watch.md");
    try t.expect(std.mem.indexOf(u8, watch, "## Request: stream of Req\n") != null);
    try t.expect(std.mem.indexOf(u8, watch, "## Response: stream of Req\n") != null);
    // The package page lists each type a page reaches, in file order, messages before enums, each with the first sentence of its comment:
    // Req, the map entry that is no map (it is shown as a message, so it has a page), Req.Grp (whose comment is white space only, so no
    // sentence), Mood and Level. No map entry a type cell writes as a map, and not Unused.
    const pkg = try R.pageOf(r, "acme.v1.md");
    try t.expect(std.mem.endsWith(u8, pkg, "\n## Types\n\n" ++
        "- [Req](acme.v1/Req.md) · message · The request.\n" ++
        "- [Req.BadEntry](acme.v1/Req.BadEntry.md) · message · _No comment in the proto._\n" ++
        "- [Req.Grp](acme.v1/Req.Grp.md) · message\n" ++
        "- [Mood](acme.v1/Mood.md) · enum · How one feels.\n" ++
        "- [Level](acme.v1/Level.md) · enum · _No comment in the proto._\n"));
    try t.expectEqualStrings("Svc.md\nSvc/Do.md\nSvc/Watch.md\nacme.v1.md\nacme.v1/Level.md\nacme.v1/Mood.md\nacme.v1/Req.BadEntry.md\n" ++
        "acme.v1/Req.Grp.md\nacme.v1/Req.md\n", try R.paths(a, r));
    // Each enum's page holds its own values only, with their comments.
    try t.expectEqualStrings("# Mood\n\n`acme.v1.Mood` · enum; in JSON, the value's name as a string\n\nHow one feels.\n\n" ++
        "| value | no. | comment |\n|---|---|---|\n| `MOOD_UNSPECIFIED` | 0 | _No comment in the proto._ |\n", try R.pageOf(r, "acme.v1/Mood.md"));
    try t.expect(std.mem.indexOf(u8, try R.pageOf(r, "acme.v1/Level.md"), "| `LEVEL_HIGH` | 1 | Very. |\n") != null);
    // A message's page holds its whole comment, its links from its package's directory, and what has no fields says so.
    const req = try R.pageOf(r, "acme.v1/Req.md");
    try t.expect(std.mem.startsWith(u8, req, "# Req\n\n`acme.v1.Req` · message\n\nThe request. Of every method.\n\n| field |"));
    try t.expect(std.mem.indexOf(u8, req, "| `grouped` | `grouped` | [Req.Grp](../acme.v1/Req.Grp.md) | 13 |") != null);
    try t.expectEqualStrings("# Req.Grp\n\n`acme.v1.Req.Grp` · message\n\n  \n\nNo fields.\n", try R.pageOf(r, "acme.v1/Req.Grp.md"));
}

test "render: a service with no method, a package with no type, a file with no package" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: pool.Diagnostic = .{};
    const idle = try R.renderSet(a, try R.file(a, "acme/v1/e.proto", "acme.v1", &.{try R.service(a, "Idle", &.{})}), .{}, &diag);
    try t.expectEqualStrings("# Idle\n\n`acme.v1.Idle` · package: [acme.v1](acme.v1.md)\n\n_No comment in the proto._\n\nNo methods.\n", try R.pageOf(idle, "Idle.md"));
    try t.expectEqualStrings(
        \\# acme.v1
        \\
        \\## Conventions
        \\
        \\_No comment in the proto._
        \\
        \\## Services
        \\
        \\- [Idle](Idle.md)
        \\
        \\## Types
        \\
        \\No types.
        \\
    , try R.pageOf(idle, "acme.v1.md"));
    const bare = try R.renderSet(a, try R.file(a, "x.proto", "", &.{
        try R.message(a, "M", &.{try R.field(a, "next", 1, opt, S.message_type, ".M", &.{})}),
        try R.service(a, "S", &.{try R.rpc(a, "R", ".M", ".M", &.{})}),
    }), .{}, &diag);
    try t.expectEqualStrings("S.md\nS/R.md\n_no_package.md\n_no_package/M.md\n", try R.paths(a, bare));
    try t.expect(std.mem.indexOf(u8, try R.pageOf(bare, "S/R.md"), "## Request: M\n\n| field | JSON name | type | no. | comment |\n|---|---|---|---|---|\n| `next` | `next` | [M](../_no_package/M.md) | 1 |") != null);
    try t.expect(std.mem.startsWith(u8, try R.pageOf(bare, "S.md"), "# S\n\n`S` · package: [(no package)](_no_package.md)\n"));
    const page = try R.pageOf(bare, "_no_package.md");
    try t.expect(std.mem.startsWith(u8, page, "# (no package)\n\n"));
    try t.expect(std.mem.endsWith(u8, page, "\n## Types\n\n- [M](_no_package/M.md) · message · _No comment in the proto._\n"));
    const m = try R.pageOf(bare, "_no_package/M.md");
    try t.expect(std.mem.startsWith(u8, m, "# M\n\n`M` · message\n"));
    try t.expect(std.mem.indexOf(u8, m, "| `next` | `next` | [M](../_no_package/M.md) | 1 |") != null);
}

test "render: the conventions of a package's files in file-name order, and services by file name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // In the set, b.proto comes before a.proto; the two same.proto files of q keep the order of the set.
    const bytes = try E.cat(a, &.{
        try R.file(a, "b.proto", "p", &.{ try R.service(a, "Beta", &.{}), try E.msg(a, 9, &.{try R.doc(a, &.{2}, " B text.\n")}) }),
        try R.file(a, "a.proto", "p", &.{ try R.service(a, "Alpha", &.{}), try E.msg(a, 9, &.{try R.doc(a, &.{12}, " A text.\n")}) }),
        try R.file(a, "same.proto", "q", &.{try R.service(a, "Two", &.{})}),
        try R.file(a, "same.proto", "q.r", &.{try R.service(a, "One", &.{})}),
    });
    var diag: pool.Diagnostic = .{};
    const r = try R.renderSet(a, bytes, .{}, &diag);
    try t.expectEqualStrings("Alpha.md\nBeta.md\nOne.md\nTwo.md\np.md\nq.md\nq.r.md\n", try R.paths(a, r));
    try t.expect(std.mem.startsWith(u8, try R.pageOf(r, "p.md"),
        \\# p
        \\
        \\## Conventions
        \\
        \\From `a.proto`:
        \\
        \\A text.
        \\
        \\From `b.proto`:
        \\
        \\B text.
        \\
        \\## Services
        \\
        \\- [Alpha](Alpha.md)
        \\- [Beta](Beta.md)
        \\
    ));
}

/// A set whose file with no package and whose package `_no_package` each have a message M a method reaches: two types for the page
/// `_no_package/M.md`.
fn noPackageTwice(a: Allocator) ![]u8 {
    return E.cat(a, &.{
        try R.file(a, "x.proto", "", &.{ try R.message(a, "M", &.{}), try R.service(a, "S", &.{try R.rpc(a, "R", ".M", ".M", &.{})}) }),
        try R.file(a, "y.proto", "_no_package", &.{ try R.message(a, "M", &.{}), try R.service(a, "T", &.{try R.rpc(a, "R", "._no_package.M", "._no_package.M", &.{})}) }),
    });
}

test "render: two type pages for one path, two other pages for one path, and two headings with one anchor, are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: pool.Diagnostic = .{};
    // Two types for one page, refused with their own message naming both (before the package pages of one path).
    try t.expectError(error.DuplicatePath, R.renderSet(a, try noPackageTwice(a), .{}, &diag));
    try t.expectEqualStrings("_no_package/M.md: two types would be written to this path: M and _no_package.M", diag.message);
    const two = try E.cat(a, &.{
        try R.file(a, "a/a.proto", "a", &.{try R.service(a, "Api", &.{})}),
        try R.file(a, "b/b.proto", "b", &.{try R.service(a, "Api", &.{})}),
    });
    try t.expectError(error.DuplicatePath, R.renderSet(a, two, .{}, &diag));
    try t.expectEqualStrings("Api.md: two pages would be written to this path (two services of one name, or a service named as a package)", diag.message);
    // A service named as a package: the service page and the package page share a path, and so do the method page and the type page.
    const named = try R.file(a, "s.proto", "Svc", &.{ try R.message(a, "Do", &.{}), try R.service(a, "Svc", &.{try R.rpc(a, "Do", ".Svc.Do", ".Svc.Do", &.{})}) });
    try t.expectError(error.DuplicatePath, R.renderSet(a, named, .{}, &diag));
    try t.expectEqualStrings("Svc.md: two pages would be written to this path (two services of one name, or a service named as a package)", diag.message);
    // A package named as a heading of its page.
    const heading = try R.file(a, "p.proto", "Types", &.{ try R.message(a, "M", &.{}), try R.service(a, "Svc", &.{try R.rpc(a, "Do", ".Types.M", ".Types.M", &.{})}) });
    try t.expectError(error.DuplicateAnchor, R.renderSet(a, heading, .{}, &diag));
    try t.expectEqualStrings("Types.md: two headings have the anchor #types", diag.message);
    // A.B and AB, which shared an anchor when the package page held a section for each, are two pages now.
    const anchors = try R.file(a, "p.proto", "p", &.{
        try R.message(a, "A", &.{try R.nested(a, "B", &.{})}),
        try R.message(a, "AB", &.{}),
        try R.message(a, "Req", &.{
            try R.field(a, "one", 1, opt, S.message_type, ".p.A.B", &.{}),
            try R.field(a, "two", 2, opt, S.message_type, ".p.AB", &.{}),
        }),
        try R.service(a, "Svc", &.{try R.rpc(a, "Do", ".p.Req", ".p.Req", &.{})}),
    });
    const r = try R.renderSet(a, anchors, .{}, &diag);
    try t.expectEqualStrings("Svc.md\nSvc/Do.md\np.md\np/A.B.md\np/AB.md\np/Req.md\n", try R.paths(a, r));
}

test "render: only the services selected have pages, and none selected is no page" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try E.cat(a, &.{
        try R.file(a, "a.proto", "a", &.{ try R.message(a, "M", &.{}), try R.service(a, "First", &.{try R.rpc(a, "Do", ".a.M", ".a.M", &.{})}) }),
        try R.file(a, "b.proto", "b", &.{ try R.message(a, "N", &.{}), try R.service(a, "Second", &.{try R.rpc(a, "Do", ".b.N", ".b.N", &.{})}) }),
    });
    var diag: pool.Diagnostic = .{};
    const p = try pool.build(a, try descriptor.decodeSet(a, bytes), &diag);
    const second = try render_md.render(a, &p, &.{ false, true }, .{}, &diag);
    try t.expectEqualStrings("Second.md\nSecond/Do.md\nb.md\nb/N.md\n", try R.paths(a, second));
    const none = try render_md.render(a, &p, &.{ false, false }, .{}, &diag);
    try t.expectEqual(@as(usize, 0), none.pages.len);
    try t.expectEqual(@as(usize, 0), none.undocumented.len);
}

test "render: a service, method, package, message or enum name that is not an identifier is refused: it would make a path outside --out" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: pool.Diagnostic = .{};
    const cases = [_]struct { pkg: []const u8, svc: []const u8, method: []const u8, message: []const u8 }{
        .{ .pkg = "p", .svc = "../x", .method = "Do", .message = "p.../x: service name \"../x\" is not a protobuf identifier, and a page path is made of it" },
        .{ .pkg = "p", .svc = "1x", .method = "Do", .message = "p.1x: service name \"1x\" is not a protobuf identifier, and a page path is made of it" },
        .{ .pkg = "p", .svc = "", .method = "Do", .message = "p.: service name \"\" is not a protobuf identifier, and a page path is made of it" },
        .{ .pkg = "p", .svc = "Svc", .method = "a/b", .message = "p.Svc: method name \"a/b\" is not a protobuf identifier, and a page path is made of it" },
        .{ .pkg = "a/b", .svc = "Svc", .method = "Do", .message = "a/b.Svc: package name \"a/b\" is not a protobuf identifier, and a page path is made of it" },
        .{ .pkg = "a..b", .svc = "Svc", .method = "Do", .message = "a..b.Svc: package name \"a..b\" is not a protobuf identifier, and a page path is made of it" },
    };
    for (cases) |c| {
        const in = try std.mem.concat(a, u8, &.{ ".", c.pkg, ".M" });
        const bytes = try R.file(a, "p.proto", c.pkg, &.{ try R.message(a, "M", &.{}), try R.service(a, c.svc, &.{try R.rpc(a, c.method, in, in, &.{})}) });
        try t.expectError(error.BadName, R.renderSet(a, bytes, .{}, &diag));
        try t.expectEqualStrings(c.message, diag.message);
    }
    // A package that only holds a type a page reaches is checked too; `a.b_2.C9` is a good package name.
    const typed = try E.cat(a, &.{
        try R.file(a, "q.proto", "q.", &.{try R.message(a, "T", &.{})}),
        try R.file(a, "p.proto", "a.b_2.C9", &.{ try R.message(a, "M", &.{try R.field(a, "t", 1, opt, S.message_type, ".q..T", &.{})}), try R.service(a, "Svc", &.{try R.rpc(a, "Do", ".a.b_2.C9.M", ".a.b_2.C9.M", &.{})}) }),
    });
    try t.expectError(error.BadName, R.renderSet(a, typed, .{}, &diag));
    try t.expectEqualStrings("q.: package name \"q.\" is not a protobuf identifier, and a page path is made of it", diag.message);
    // A message or enum a page reaches: its own name is one identifier, and its name in its package (with the messages it is nested in)
    // identifiers joined by `.`.
    const bad_types = [_]struct { parts: []const []const u8, type_name: []const u8, kind: i32, message: []const u8 }{
        .{ .parts = &.{try R.message(a, "../x", &.{})}, .type_name = ".p.../x", .kind = S.message_type, .message = "p.../x: message name \"../x\" is not a protobuf identifier, and a page path is made of it" },
        .{ .parts = &.{try R.enumOf(a, 5, "a/b", &.{"V"})}, .type_name = ".p.a/b", .kind = S.enum_type, .message = "p.a/b: enum name \"a/b\" is not a protobuf identifier, and a page path is made of it" },
        .{ .parts = &.{try R.message(a, "A.B", &.{})}, .type_name = ".p.A.B", .kind = S.message_type, .message = "p.A.B: message name \"A.B\" is not a protobuf identifier, and a page path is made of it" },
        .{ .parts = &.{try R.message(a, "Out-er", &.{try R.nested(a, "In", &.{})})}, .type_name = ".p.Out-er.In", .kind = S.message_type, .message = "p.Out-er.In: message name \"Out-er.In\" is not a protobuf identifier, and a page path is made of it" },
    };
    for (bad_types) |c| {
        const bytes = try R.file(a, "p.proto", "p", &.{
            try E.cat(a, c.parts),
            try R.message(a, "M", &.{try R.field(a, "t", 1, opt, c.kind, c.type_name, &.{})}),
            try R.service(a, "Svc", &.{try R.rpc(a, "Do", ".p.M", ".p.M", &.{})}),
        });
        try t.expectError(error.BadName, R.renderSet(a, bytes, .{}, &diag));
        try t.expectEqualStrings(c.message, diag.message);
    }
}

fn renderAll(alloc: Allocator, bytes: []const u8) !void {
    var diag: pool.Diagnostic = .{};
    _ = try R.renderSet(alloc, bytes, .{}, &diag);
}

fn refuseAll(alloc: Allocator, bytes: []const u8, opts: render_md.Options) !void {
    var diag: pool.Diagnostic = .{};
    if (R.renderSet(alloc, bytes, opts, &diag)) |_| return error.NotRefused else |e| switch (e) {
        error.PageTooLong, error.DuplicatePath, error.DuplicateAnchor, error.BadName => {},
        else => return e,
    }
}

test "render: each allocation failing returns error.OutOfMemory, while rendering and while writing a refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try E.everyAllocationFails(renderAll, .{try types(a)});
    try E.everyAllocationFails(renderAll, .{try R.file(a, "acme/v1/e.proto", "acme.v1", &.{try R.service(a, "Idle", &.{})})});
    try E.everyAllocationFails(renderAll, .{try R.file(a, "x.proto", "", &.{
        try R.message(a, "M", &.{try R.field(a, "next", 1, opt, S.message_type, ".M", &.{})}),
        try R.service(a, "S", &.{try R.rpc(a, "R", ".M", ".M", &.{})}),
        try E.msg(a, 9, &.{try R.doc(a, &.{12}, " Conventions.\n")}),
    })});
    try E.everyAllocationFails(renderAll, .{try @import("converge_test.zig").bytes(a)});
    try E.everyAllocationFails(refuseAll, .{ try @import("converge_test.zig").bytes(a), render_md.Options{ .max_page_lines = 3 } });
    try E.everyAllocationFails(refuseAll, .{ try E.cat(a, &.{
        try R.file(a, "a.proto", "a", &.{try R.service(a, "Api", &.{})}),
        try R.file(a, "b.proto", "b", &.{try R.service(a, "Api", &.{})}),
    }), render_md.Options{} });
    try E.everyAllocationFails(refuseAll, .{ try R.file(a, "p.proto", "p", &.{
        try R.message(a, "M", &.{}),
        try R.service(a, "../x", &.{try R.rpc(a, "Do", ".p.M", ".p.M", &.{})}),
    }), render_md.Options{} });
    try E.everyAllocationFails(refuseAll, .{ try R.file(a, "p.proto", "Types", &.{
        try R.message(a, "M", &.{}),
        try R.service(a, "Svc", &.{try R.rpc(a, "Do", ".Types.M", ".Types.M", &.{})}),
    }), render_md.Options{} });
    try E.everyAllocationFails(refuseAll, .{ try noPackageTwice(a), render_md.Options{} });
    try E.everyAllocationFails(refuseAll, .{ try R.file(a, "p.proto", "p", &.{
        try R.message(a, "../x", &.{}),
        try R.message(a, "M", &.{try R.field(a, "t", 1, opt, S.message_type, ".p.../x", &.{})}),
        try R.service(a, "Svc", &.{try R.rpc(a, "Do", ".p.M", ".p.M", &.{})}),
    }), render_md.Options{} });
}
