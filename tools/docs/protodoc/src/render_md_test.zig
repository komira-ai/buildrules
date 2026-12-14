// SPDX-License-Identifier: Apache-2.0
//! render_md.zig: the real Releases.Converge page and the page of its type Convergence against their hand-written goldens, the service
//! and package pages and the other type pages of the same set, the line cap, the text of a missing comment, links to another package,
//! the JSON name rules, and the CLI styles. The cases each rule of the type column needs are in render_cases_test.zig.

const std = @import("std");
const render_md = @import("render_md.zig");
const pool = @import("pool.zig");
const descriptor = @import("descriptor.zig");
const E = @import("encode_test.zig");
const S = @import("set_test.zig");
const C = @import("converge_test.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// The pages of the set `bytes`, every service selected; on a refusal, `diag` says why.
pub fn renderSet(a: Allocator, bytes: []const u8, opts: render_md.Options, diag: *pool.Diagnostic) !render_md.Rendered {
    const p = try a.create(pool.Pool);
    p.* = try pool.build(a, try descriptor.decodeSet(a, bytes), diag);
    const selected = try a.alloc(bool, p.services.len);
    @memset(selected, true);
    return render_md.render(a, p, selected, opts, diag);
}

/// The text of page `path`.
pub fn pageOf(r: render_md.Rendered, path: []const u8) ![]const u8 {
    for (r.pages) |page| {
        if (std.mem.eql(u8, page.path, path)) return page.text;
    }
    std.debug.print("no page {s}\n", .{path});
    return error.NoSuchPage;
}

/// The paths of the pages, one per line.
pub fn paths(a: Allocator, r: render_md.Rendered) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (r.pages) |page| {
        try out.appendSlice(a, page.path);
        try out.append(a, '\n');
    }
    return out.items;
}

// The bodies of descriptor messages, for the sets of the tests below.

/// A FileDescriptorProto field (FileDescriptorSet.file); no package when `pkg` is empty.
pub fn file(a: Allocator, name: []const u8, pkg: []const u8, parts: []const []const u8) ![]u8 {
    return E.msg(a, 1, &.{ try E.str(a, 1, name), if (pkg.len != 0) try E.str(a, 2, pkg) else "", try E.cat(a, parts) });
}

/// A message of a file (field 4); `nested` (field 3 of a message) for one nested in a message.
pub fn message(a: Allocator, name: []const u8, parts: []const []const u8) ![]u8 {
    return E.msg(a, 4, &.{ try E.str(a, 1, name), try E.cat(a, parts) });
}

pub fn nested(a: Allocator, name: []const u8, parts: []const []const u8) ![]u8 {
    return E.msg(a, 3, &.{ try E.str(a, 1, name), try E.cat(a, parts) });
}

/// A field of a message (field 2), without a json_name.
pub fn field(a: Allocator, name: []const u8, number: i32, label: i32, ty: i32, type_name: []const u8, extra: []const []const u8) ![]u8 {
    return E.msg(a, 2, &.{
        try E.str(a, 1, name),
        try E.int32(a, 3, number),
        try E.int32(a, 4, label),
        try E.int32(a, 5, ty),
        if (type_name.len != 0) try E.str(a, 6, type_name) else "",
        try E.cat(a, extra),
    });
}

/// An enum, as field `where` (5 of a file, 4 of a message), its values numbered from 0.
pub fn enumOf(a: Allocator, where: u64, name: []const u8, values: []const []const u8) ![]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    try parts.append(a, try E.str(a, 1, name));
    for (values, 0..) |v, i| try parts.append(a, try E.msg(a, 2, &.{ try E.str(a, 1, v), try E.int32(a, 2, @intCast(i)) }));
    return E.msg(a, where, parts.items);
}

/// A service of a file (field 6).
pub fn service(a: Allocator, name: []const u8, methods: []const []const u8) ![]u8 {
    return E.msg(a, 6, &.{ try E.str(a, 1, name), try E.cat(a, methods) });
}

/// A method of a service (field 2).
pub fn rpc(a: Allocator, name: []const u8, input: []const u8, output: []const u8, extra: []const []const u8) ![]u8 {
    return E.msg(a, 2, &.{ try E.str(a, 1, name), try E.str(a, 2, input), try E.str(a, 3, output), try E.cat(a, extra) });
}

/// The comment `text` of the element at `path` (a file's field 9 holds these).
pub fn doc(a: Allocator, path: []const i32, text: []const u8) ![]u8 {
    return E.msg(a, 1, &.{ try E.packed32(a, 1, path), try E.str(a, 3, text) });
}

const opt = S.optional_label;

test "golden_releases_converge_page" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: pool.Diagnostic = .{};
    const r = try renderSet(a, try C.bytes(a), .{}, &diag);
    try t.expectEqualStrings("Releases.md\nReleases/Converge.md\nhostkeeper.operator.v1.md\nhostkeeper.operator.v1/ConvergeRequest.md\n" ++
        "hostkeeper.operator.v1/ConvergeResponse.md\nhostkeeper.operator.v1/Convergence.md\nhostkeeper.operator.v1/ConvergenceState.md\n", try paths(a, r));
    try t.expectEqualStrings(@embedFile("testdata/releases_converge.md"), try pageOf(r, "Releases/Converge.md"));
}

test "golden_convergence_type_page" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: pool.Diagnostic = .{};
    const r = try renderSet(a, try C.bytes(a), .{}, &diag);
    try t.expectEqualStrings(@embedFile("testdata/hostkeeper.operator.v1.Convergence.md"), try pageOf(r, "hostkeeper.operator.v1/Convergence.md"));
}

test "golden: the service index and the package page of the Converge set" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: pool.Diagnostic = .{};
    const r = try renderSet(a, try C.bytes(a), .{}, &diag);
    try t.expectEqualStrings(
        \\# Releases
        \\
        \\`hostkeeper.operator.v1.Releases` · package: [hostkeeper.operator.v1](hostkeeper.operator.v1.md)
        \\
        \\The desired version of each service, how far the hosts are, and the operator's overrides.
        \\
        \\| method | access | comment |
        \\|---|---|---|
        \\| [Converge](Releases/Converge.md) | read-only | How far a service's hosts are from its desired version. Changes nothing. Takes CI's OIDC token or the operator token. |
        \\
    , try pageOf(r, "Releases.md"));
    try t.expectEqualStrings(
        \\# hostkeeper.operator.v1
        \\
        \\## Conventions
        \\
        \\From `hostkeeper/operator/v1/operator.proto`:
        \\
        \\hostkeeper.operator.v1: what an operator, and CI, ask of the coordinator: the hosts it knows,
        \\the releases it rolls, the services each host runs, the hosts waiting to enroll, the audit
        \\log of every change, and the conditions that need a person.
        \\
        \\## Services
        \\
        \\- [Releases](Releases.md)
        \\
        \\## Types
        \\
        \\- [ConvergeRequest](hostkeeper.operator.v1/ConvergeRequest.md) · message · _No comment in the proto._
        \\- [ConvergeResponse](hostkeeper.operator.v1/ConvergeResponse.md) · message · _No comment in the proto._
        \\- [Convergence](hostkeeper.operator.v1/Convergence.md) · message · _No comment in the proto._
        \\- [ConvergenceState](hostkeeper.operator.v1/ConvergenceState.md) · enum · _No comment in the proto._
        \\
    , try pageOf(r, "hostkeeper.operator.v1.md"));
    // The page of each other type holds what its section on the package page held: its full name, its comment and its table.
    try t.expectEqualStrings(
        \\# ConvergeRequest
        \\
        \\`hostkeeper.operator.v1.ConvergeRequest` · message
        \\
        \\_No comment in the proto._
        \\
        \\| field | JSON name | type | no. | comment |
        \\|---|---|---|---|---|
        \\| `service` | `service` | string | 1 | _No comment in the proto._ |
        \\| `host_group` | `hostGroup` | string | 2 | The host group. From a coordinator that holds host groups: empty for every group that lists the service and has a desired version of it, converged when all are. |
        \\
    , try pageOf(r, "hostkeeper.operator.v1/ConvergeRequest.md"));
    try t.expectEqualStrings(
        \\# ConvergeResponse
        \\
        \\`hostkeeper.operator.v1.ConvergeResponse` · message
        \\
        \\_No comment in the proto._
        \\
        \\| field | JSON name | type | no. | comment |
        \\|---|---|---|---|---|
        \\| `convergence` | `convergence` | [Convergence](../hostkeeper.operator.v1/Convergence.md) | 1 | _No comment in the proto._ |
        \\
    , try pageOf(r, "hostkeeper.operator.v1/ConvergeResponse.md"));
    try t.expectEqualStrings(
        \\# ConvergenceState
        \\
        \\`hostkeeper.operator.v1.ConvergenceState` · enum; in JSON, the value's name as a string
        \\
        \\_No comment in the proto._
        \\
        \\| value | no. | comment |
        \\|---|---|---|
        \\| `CONVERGENCE_STATE_UNSPECIFIED` | 0 | _No comment in the proto._ |
        \\| `CONVERGENCE_STATE_CONVERGED` | 1 | Every live host runs the desired version, is settled, and every role has its minimum up. |
        \\| `CONVERGENCE_STATE_BLOCKED` | 2 | A host failed the desired version. |
        \\
    , try pageOf(r, "hostkeeper.operator.v1/ConvergenceState.md"));
    // Each element a page shows with no comment, once, sorted.
    try t.expectEqualStrings(
        \\hostkeeper.operator.v1.CONVERGENCE_STATE_UNSPECIFIED
        \\hostkeeper.operator.v1.ConvergeRequest
        \\hostkeeper.operator.v1.ConvergeRequest.service
        \\hostkeeper.operator.v1.ConvergeResponse
        \\hostkeeper.operator.v1.ConvergeResponse.convergence
        \\hostkeeper.operator.v1.Convergence
        \\hostkeeper.operator.v1.Convergence.state
        \\hostkeeper.operator.v1.ConvergenceState
    , try std.mem.join(a, "\n", r.undocumented));
}

/// A set of one method whose request has `n` fields: page Big/Call.md has 14 + n lines, page acme.v1/Req.md 8 + n.
fn big(a: Allocator, n: usize) ![]u8 {
    var fields: std.ArrayList([]const u8) = .empty;
    for (0..n) |i| try fields.append(a, try field(a, try std.fmt.allocPrint(a, "f{d}", .{i}), @intCast(i + 1), opt, S.string_type, "", &.{}));
    return file(a, "acme/v1/big.proto", "acme.v1", &.{
        try message(a, "Req", fields.items),
        try message(a, "Empty", &.{}),
        try service(a, "Big", &.{try rpc(a, "Call", ".acme.v1.Req", ".acme.v1.Empty", &.{})}),
    });
}

test "page_over_1200_lines_fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: pool.Diagnostic = .{};
    // 1,200 fields: the method page has 1,214 lines, over the default cap.
    try t.expectError(error.PageTooLong, renderSet(a, try big(a, 1200), .{}, &diag));
    try t.expectEqualStrings("Big/Call.md: 1214 lines, over the cap of 1200 (--max-page-lines)", diag.message);
    // 1,187 fields: the method page has 1,201 lines; 1,186, exactly the cap, and every page passes: the package page lists Req in one
    // line, and Req's own page has 1,194.
    try t.expectError(error.PageTooLong, renderSet(a, try big(a, 1187), .{}, &diag));
    try t.expectEqualStrings("Big/Call.md: 1201 lines, over the cap of 1200 (--max-page-lines)", diag.message);
    const r = try renderSet(a, try big(a, 1186), .{}, &diag);
    try t.expectEqual(@as(usize, 1200), std.mem.count(u8, try pageOf(r, "Big/Call.md"), "\n"));
    try t.expectEqual(@as(usize, 1194), std.mem.count(u8, try pageOf(r, "acme.v1/Req.md"), "\n"));
    try t.expectEqual(@as(usize, 14), std.mem.count(u8, try pageOf(r, "acme.v1.md"), "\n"));
    // The cap is a flag.
    try t.expectError(error.PageTooLong, renderSet(a, try big(a, 1186), .{ .max_page_lines = 1199 }, &diag));
    try t.expectEqualStrings("Big/Call.md: 1200 lines, over the cap of 1199 (--max-page-lines)", diag.message);
    _ = try renderSet(a, try big(a, 1300), .{ .max_page_lines = 1314 }, &diag);
}

/// A set of one method whose request has one field, of the message Inner with `n` fields: page acme.v1/Inner.md has 8 + n lines, and
/// the method page and the request's page do not grow with `n`.
fn deep(a: Allocator, n: usize) ![]u8 {
    var fields: std.ArrayList([]const u8) = .empty;
    for (0..n) |i| try fields.append(a, try field(a, try std.fmt.allocPrint(a, "f{d}", .{i}), @intCast(i + 1), opt, S.string_type, "", &.{}));
    return file(a, "acme/v1/deep.proto", "acme.v1", &.{
        try message(a, "Req", &.{try field(a, "inner", 1, opt, S.message_type, ".acme.v1.Inner", &.{})}),
        try message(a, "Inner", fields.items),
        try service(a, "Deep", &.{try rpc(a, "Call", ".acme.v1.Req", ".acme.v1.Req", &.{})}),
    });
}

test "type_page_over_1200_lines_fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: pool.Diagnostic = .{};
    // A type no method page shows the fields of: its own page is held to the cap.
    try t.expectError(error.PageTooLong, renderSet(a, try deep(a, 1193), .{}, &diag));
    try t.expectEqualStrings("acme.v1/Inner.md: 1201 lines, over the cap of 1200 (--max-page-lines)", diag.message);
    const r = try renderSet(a, try deep(a, 1192), .{}, &diag);
    try t.expectEqual(@as(usize, 1200), std.mem.count(u8, try pageOf(r, "acme.v1/Inner.md"), "\n"));
    try t.expectEqual(@as(usize, 17), std.mem.count(u8, try pageOf(r, "Deep/Call.md"), "\n"));
}

test "missing_comment_text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // Nothing in the file has a comment but the field `b`.
    const bytes = try file(a, "acme/v1/m.proto", "acme.v1", &.{
        try message(a, "Req", &.{
            try field(a, "a", 1, opt, S.string_type, "", &.{}),
            try field(a, "b", 2, opt, S.enum_type, ".acme.v1.Mood", &.{}),
        }),
        try enumOf(a, 5, "Mood", &.{"MOOD_UNSPECIFIED"}),
        try service(a, "Svc", &.{try rpc(a, "Do", ".acme.v1.Req", ".acme.v1.Req", &.{})}),
        try E.msg(a, 9, &.{try doc(a, &.{ 4, 0, 2, 1 }, " Has one.\n")}),
    });
    var diag: pool.Diagnostic = .{};
    const r = try renderSet(a, bytes, .{ .cli_style = .none }, &diag);
    try t.expectEqualStrings(
        \\# Svc.Do
        \\
        \\`acme.v1.Svc/Do` · access: unclassified · gateway: `POST /acme.v1.Svc/Do`
        \\
        \\_No comment in the proto._
        \\
        \\## Request: Req
        \\
        \\| field | JSON name | type | no. | comment |
        \\|---|---|---|---|---|
        \\| `a` | `a` | string | 1 | _No comment in the proto._ |
        \\| `b` | `b` | [Mood](../acme.v1/Mood.md) (JSON: the value's name as a string) | 2 | Has one. |
        \\
        \\## Response: Req
        \\
        \\| field | JSON name | type | no. | comment |
        \\|---|---|---|---|---|
        \\| `a` | `a` | string | 1 | _No comment in the proto._ |
        \\| `b` | `b` | [Mood](../acme.v1/Mood.md) (JSON: the value's name as a string) | 2 | Has one. |
        \\
    , try pageOf(r, "Svc/Do.md"));
    try t.expect(std.mem.startsWith(u8, try pageOf(r, "Svc.md"), "# Svc\n\n`acme.v1.Svc` · package: [acme.v1](acme.v1.md)\n\n_No comment in the proto._\n\n"));
    try t.expect(std.mem.indexOf(u8, try pageOf(r, "acme.v1.md"), "## Conventions\n\n_No comment in the proto._\n\n") != null);
    // Each one once, though Req is on two tables of the method page, on its own page and on the package page.
    try t.expectEqualStrings("acme.v1.MOOD_UNSPECIFIED acme.v1.Mood acme.v1.Req acme.v1.Req.a acme.v1.Svc acme.v1.Svc.Do", try std.mem.join(a, " ", r.undocumented));
}

test "cross_package_type_is_link" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = try E.cat(a, &.{
        try file(a, "other/v1/thing.proto", "other.v1", &.{
            try message(a, "Thing", &.{try field(a, "id", 1, opt, S.string_type, "", &.{})}),
            try enumOf(a, 5, "Kind", &.{"KIND_UNSPECIFIED"}),
        }),
        try file(a, "acme/v1/api.proto", "acme.v1", &.{
            try message(a, "GetRequest", &.{
                try field(a, "kind", 1, opt, S.enum_type, ".other.v1.Kind", &.{}),
                try field(a, "near", 2, opt, S.message_type, ".acme.v1.Near", &.{}),
            }),
            try message(a, "Near", &.{}),
            try service(a, "Api", &.{try rpc(a, "Get", ".acme.v1.GetRequest", ".other.v1.Thing", &.{})}),
        }),
    });
    var diag: pool.Diagnostic = .{};
    const r = try renderSet(a, bytes, .{}, &diag);
    try t.expectEqualStrings("Api.md\nApi/Get.md\nacme.v1.md\nacme.v1/GetRequest.md\nacme.v1/Near.md\nother.v1.md\nother.v1/Kind.md\nother.v1/Thing.md\n", try paths(a, r));
    const get = try pageOf(r, "Api/Get.md");
    // A type of the service's own package is a link with its short name; one of another package, with its full name; each to its page.
    try t.expect(std.mem.indexOf(u8, get, "| `kind` | `kind` | [other.v1.Kind](../other.v1/Kind.md) (JSON: the value's name as a string) | 1 |") != null);
    try t.expect(std.mem.indexOf(u8, get, "| `near` | `near` | [Near](../acme.v1/Near.md) | 2 |") != null);
    try t.expect(std.mem.indexOf(u8, get, "## Response: other.v1.Thing\n\n") != null);
    // On a type page, the same: the names are relative to the type's package, the links to the pages from its directory.
    const request = try pageOf(r, "acme.v1/GetRequest.md");
    try t.expect(std.mem.indexOf(u8, request, "| `kind` | `kind` | [other.v1.Kind](../other.v1/Kind.md) (JSON") != null);
    try t.expect(std.mem.indexOf(u8, request, "| `near` | `near` | [Near](../acme.v1/Near.md) | 2 |") != null);
    // The other package's page lists the types the links name, and has no Services section: it has no service.
    try t.expectEqualStrings(
        \\# other.v1
        \\
        \\## Conventions
        \\
        \\_No comment in the proto._
        \\
        \\## Types
        \\
        \\- [Thing](other.v1/Thing.md) · message · _No comment in the proto._
        \\- [Kind](other.v1/Kind.md) · enum · _No comment in the proto._
        \\
    , try pageOf(r, "other.v1.md"));
    try t.expectEqualStrings(
        \\# Kind
        \\
        \\`other.v1.Kind` · enum; in JSON, the value's name as a string
        \\
        \\_No comment in the proto._
        \\
        \\| value | no. | comment |
        \\|---|---|---|
        \\| `KIND_UNSPECIFIED` | 0 | _No comment in the proto._ |
        \\
    , try pageOf(r, "other.v1/Kind.md"));
}

test "json_name_rules_table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // One field for each rule of canonical proto3 JSON, and the row each gives.
    const Row = struct { field: []const u8, row: []const u8 };
    const json_given = try E.str(a, 10, "customName");
    const rows = [_]Row{
        // A name in lower camel case: each `_` dropped, the letter after it upper-cased.
        .{ .field = try field(a, "host_group", 1, opt, S.string_type, "", &.{}), .row = "| `host_group` | `hostGroup` | string | 1 |" },
        // A digit after `_` stays as it is, and the letter after the digit stays lower case.
        .{ .field = try field(a, "v_2name", 2, opt, S.string_type, "", &.{}), .row = "| `v_2name` | `v2name` | string | 2 |" },
        // A json_name in the descriptor is the JSON name.
        .{ .field = try field(a, "renamed", 3, opt, S.string_type, "", &.{json_given}), .row = "| `renamed` | `customName` | string | 3 |" },
        // Each 64-bit integer is a decimal string.
        .{ .field = try field(a, "i64", 4, opt, 3, "", &.{}), .row = "| `i64` | `i64` | int64 (JSON: decimal string) | 4 |" },
        .{ .field = try field(a, "u64", 5, opt, 4, "", &.{}), .row = "| `u64` | `u64` | uint64 (JSON: decimal string) | 5 |" },
        .{ .field = try field(a, "f64", 6, opt, 6, "", &.{}), .row = "| `f64` | `f64` | fixed64 (JSON: decimal string) | 6 |" },
        .{ .field = try field(a, "sf64", 7, opt, 16, "", &.{}), .row = "| `sf64` | `sf64` | sfixed64 (JSON: decimal string) | 7 |" },
        .{ .field = try field(a, "s64", 8, opt, 18, "", &.{}), .row = "| `s64` | `s64` | sint64 (JSON: decimal string) | 8 |" },
        // An enum is its value's name.
        .{ .field = try field(a, "mood", 9, opt, S.enum_type, ".acme.v1.Mood", &.{}), .row = "| `mood` | `mood` | [Mood](../acme.v1/Mood.md) (JSON: the value's name as a string) | 9 |" },
        // Bytes are base64.
        .{ .field = try field(a, "blob", 10, opt, 12, "", &.{}), .row = "| `blob` | `blob` | bytes (JSON: base64 string) | 10 |" },
        // A 32-bit integer is a JSON number: no note.
        .{ .field = try field(a, "i32", 11, opt, S.int32_type, "", &.{}), .row = "| `i32` | `i32` | int32 | 11 |" },
    };
    var fields: [rows.len][]const u8 = undefined;
    for (rows, &fields) |row, *f| f.* = row.field;
    const bytes = try file(a, "acme/v1/j.proto", "acme.v1", &.{
        try message(a, "Req", &fields),
        try enumOf(a, 5, "Mood", &.{"MOOD_UNSPECIFIED"}),
        try service(a, "Svc", &.{try rpc(a, "Do", ".acme.v1.Req", ".acme.v1.Req", &.{})}),
    });
    var diag: pool.Diagnostic = .{};
    const page = try pageOf(try renderSet(a, bytes, .{}, &diag), "Svc/Do.md");
    for (rows) |row| {
        const line = try std.mem.concat(a, u8, &.{ "\n", row.row, " _No comment in the proto._ |\n" });
        t.expect(std.mem.indexOf(u8, page, line) != null) catch |e| {
            std.debug.print("no row {s} in\n{s}\n", .{ row.row, page });
            return e;
        };
    }
}

test "cli_style_none_omits_cli" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: pool.Diagnostic = .{};
    const bytes = try C.bytes(a);
    const header = "`hostkeeper.operator.v1.Releases/Converge` · access: read-only";
    const gateway = "gateway: `POST /hostkeeper.operator.v1.Releases/Converge`\n";
    const none = try pageOf(try renderSet(a, bytes, .{ .cli_style = .none }, &diag), "Releases/Converge.md");
    try t.expect(std.mem.indexOf(u8, none, "\n" ++ header ++ " · " ++ gateway) != null);
    try t.expect(std.mem.indexOf(u8, none, "CLI") == null);
    const call = try pageOf(try renderSet(a, bytes, .{ .cli_style = .call }, &diag), "Releases/Converge.md");
    try t.expect(std.mem.indexOf(u8, call, "\n" ++ header ++ " · CLI: `js call hostkeeper.operator.v1.Releases/Converge` · " ++ gateway) != null);
    const hk = try pageOf(try renderSet(a, bytes, .{ .cli_style = .hk }, &diag), "Releases/Converge.md");
    try t.expect(std.mem.indexOf(u8, hk, "\n" ++ header ++ " · CLI: `hk releases converge` · " ++ gateway) != null);
    // Only the header line differs.
    try t.expectEqual(none.len + " · CLI: `hk releases converge`".len, hk.len);
}

test "render: the same set rendered twice, from two decodes, gives the same pages" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var diag: pool.Diagnostic = .{};
    const one = try renderSet(a, try C.bytes(a), .{}, &diag);
    const two = try renderSet(a, try C.bytes(a), .{}, &diag);
    try t.expectEqual(one.pages.len, two.pages.len);
    for (one.pages, two.pages) |x, y| {
        try t.expectEqualStrings(x.path, y.path);
        try t.expectEqualStrings(x.text, y.text);
    }
}
