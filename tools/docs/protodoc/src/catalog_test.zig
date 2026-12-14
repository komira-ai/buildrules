// SPDX-License-Identifier: Apache-2.0
//! catalog.zig: the catalog of the real Releases.Converge against its hand-written golden file, and each rule of the catalog on a set
//! written in code: the access option read from the bytes, unclassified methods, streams, secret fields and non-objects, the comment
//! checks (secret names, addresses, length, the class lint), tool names, exclusions, the hints, the `instructions` key, and every allocation
//! failing.
//!
//! The sets below stand for:
//!
//!     // acme/v1/types.proto
//!     package acme.v1;
//!     message Req { string name = 1; }
//!     message Reply { string text = 1; }
//!     message Login { string user = 1; string password = 2 [(hostkeeper.secret) = true]; string api_token = 3 [(hostkeeper.secret) = true]; }
//!
//!     // google/protobuf/timestamp.proto
//!     package google.protobuf;
//!     message Timestamp {}
//!
//!     // acme/v1/ops.proto
//!     package acme.v1;
//!     service Ops { ... }     // the methods each test gives, with their options and comments
//!
//! A method takes Req and returns Reply unless a test says otherwise.

const std = @import("std");
const catalog = @import("catalog.zig");
const pool = @import("pool.zig");
const descriptor = @import("descriptor.zig");
const E = @import("encode_test.zig");
const C = @import("converge_test.zig");
const R = @import("render_md_test.zig");
const S = @import("set_test.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const t = std.testing;

const secret_option: u32 = 50000;
const opt = S.optional_label;

/// A method of the service of a test.
const M = struct {
    name: []const u8,
    access: ?u64 = null,
    idempotency: ?u64 = null,
    comment: ?[]const u8 = null,
    input: []const u8 = ".acme.v1.Req",
    output: []const u8 = ".acme.v1.Reply",
    /// More fields of the MethodDescriptorProto (client_streaming 5, server_streaming 6).
    extra: []const []const u8 = &.{},
    /// More fields of its MethodOptions, after the access option and the idempotency level.
    options: []const []const u8 = &.{},
};

fn secretMark(a: Allocator) ![]u8 {
    return E.msg(a, 8, &.{try E.int(a, secret_option, 1)});
}

/// The files every set holds: acme/v1/types.proto and google/protobuf/timestamp.proto.
fn types(a: Allocator) ![]u8 {
    return E.cat(a, &.{
        try R.file(a, "acme/v1/types.proto", "acme.v1", &.{
            try R.message(a, "Req", &.{try R.field(a, "name", 1, opt, S.string_type, "", &.{})}),
            try R.message(a, "Reply", &.{try R.field(a, "text", 1, opt, S.string_type, "", &.{})}),
            try R.message(a, "Login", &.{
                try R.field(a, "user", 1, opt, S.string_type, "", &.{}),
                try R.field(a, "password", 2, opt, S.string_type, "", &.{try secretMark(a)}),
                try R.field(a, "api_token", 3, opt, S.string_type, "", &.{try secretMark(a)}),
            }),
        }),
        try R.file(a, "google/protobuf/timestamp.proto", "google.protobuf", &.{try R.message(a, "Timestamp", &.{})}),
    });
}

/// A file `name` of package `pkg` holding the service `service` of `methods`, their options and comments.
fn serviceFile(a: Allocator, name: []const u8, pkg: []const u8, service: []const u8, methods: []const M) ![]u8 {
    var rpcs: std.ArrayList([]const u8) = .empty;
    var docs: std.ArrayList([]const u8) = .empty;
    for (methods, 0..) |m, j| {
        var options: std.ArrayList([]const u8) = .empty;
        if (m.access) |v| try options.append(a, try E.int(a, catalog.access_option, v));
        if (m.idempotency) |v| try options.append(a, try E.int(a, catalog.idempotency_field, v));
        try options.appendSlice(a, m.options);
        const opts = if (options.items.len != 0) try E.msg(a, 4, options.items) else "";
        try rpcs.append(a, try R.rpc(a, m.name, m.input, m.output, &.{ try E.cat(a, m.extra), opts }));
        if (m.comment) |text| try docs.append(a, try R.doc(a, &.{ 6, 0, 2, @intCast(j) }, text));
    }
    return R.file(a, name, pkg, &.{ try R.service(a, service, rpcs.items), try E.msg(a, 9, docs.items) });
}

/// The set of the types and the service Ops of `methods`.
fn ops(a: Allocator, methods: []const M) ![]u8 {
    return E.cat(a, &.{ try types(a), try serviceFile(a, "acme/v1/ops.proto", "acme.v1", "Ops", methods) });
}

/// The catalog of the set `bytes`, of the services `selected` marks (every one when null).
fn run(a: Allocator, bytes: []const u8, opts: catalog.Options, selected: ?[]const bool) !catalog.Result {
    var diag: pool.Diagnostic = .{};
    const p = try a.create(pool.Pool);
    p.* = try pool.build(a, try descriptor.decodeSet(a, bytes), &diag);
    const all = try a.alloc(bool, p.services.len);
    @memset(all, true);
    return catalog.build(a, p, selected orelse all, opts);
}

/// The refusals of the catalog of `bytes`; a catalog is a failure of the test.
fn refused(a: Allocator, bytes: []const u8, opts: catalog.Options) ![]const u8 {
    return switch (try run(a, bytes, opts, null)) {
        .refused => |r| r,
        .catalog => |c| {
            std.debug.print("not refused:\n{s}", .{c.json});
            return error.NotRefused;
        },
    };
}

/// The catalog of `bytes`, parsed; a refusal is a failure of the test.
fn parsed(a: Allocator, bytes: []const u8, opts: catalog.Options) !Value {
    return switch (try run(a, bytes, opts, null)) {
        .catalog => |c| try std.json.parseFromSliceLeaky(Value, a, c.json, .{}),
        .refused => |r| {
            std.debug.print("refused:\n{s}", .{r});
            return error.Refused;
        },
    };
}

/// The tools of the catalog of `bytes`.
fn toolsOf(a: Allocator, bytes: []const u8, opts: catalog.Options) ![]const Value {
    return (try parsed(a, bytes, opts)).object.get("tools").?.array.items;
}

fn get(v: Value, key: []const u8) Value {
    return v.object.get(key).?;
}

const o: catalog.Options = .{ .server = "acme" };
const read_doc = " Lists things. Changes nothing.\n";
const write_doc = " Sets things.\n";

test "golden: the catalog of Releases.Converge equals its hand-written file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try run(a, try C.bytes(a), .{ .server = "hostkeeper" }, null);
    try t.expectEqualStrings(@embedFile("testdata/releases_converge.catalog.json"), got.catalog.json);
    try t.expectEqual(@as(usize, 1), got.catalog.tools);
    // The call style names the method by its full path; nothing else changes.
    const call = try toolsOf(a, try C.bytes(a), .{ .server = "hostkeeper", .argv_style = .call });
    const argv = get(call[0], "argv").array.items;
    try t.expectEqual(@as(usize, 2), argv.len);
    try t.expectEqualStrings("call", argv[0].string);
    try t.expectEqualStrings("hostkeeper.operator.v1.Releases/Converge", argv[1].string);
}

test "unclassified_fails_and_names_method" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try ops(a, &.{
        .{ .name = "Get", .access = 1, .comment = read_doc },
        .{ .name = "Put", .comment = write_doc },
        .{ .name = "Zero", .access = 0, .comment = write_doc },
        // protobuf's own NO_SIDE_EFFECTS classifies nothing.
        .{ .name = "Peek", .idempotency = 1, .comment = read_doc },
    });
    const why = ": no access class: set (buildrules.mcp.access) to ACCESS_READ, ACCESS_WRITE or ACCESS_HIDDEN, or list ";
    try t.expectEqualStrings("protodoc: acme.v1.Ops.Peek" ++ why ++ "Ops/Peek in [api.excluded]\n" ++
        "protodoc: acme.v1.Ops.Put" ++ why ++ "Ops/Put in [api.excluded]\n" ++
        "protodoc: acme.v1.Ops.Zero" ++ why ++ "Ops/Zero in [api.excluded]\n", try refused(a, set, o));
    // Excluded by name, they are out of the catalog and nothing is refused.
    const tools = try toolsOf(a, set, .{ .server = "acme", .excluded = &.{ "Ops/Put", "Ops/Zero", "Ops/Peek" } });
    try t.expectEqual(@as(usize, 1), tools.len);
    try t.expectEqualStrings("ops_get", get(tools[0], "name").string);
}

test "option_50300_survives_decode" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try ops(a, &.{
        .{ .name = "Put", .access = 2, .comment = write_doc },
        // Given twice, the last value counts, as protobuf reads a field given twice.
        .{ .name = "Twice", .access = 1, .options = &.{try E.int(a, catalog.access_option, 2)}, .comment = write_doc },
        .{ .name = "Gone", .access = 3, .comment = write_doc },
    });
    const decoded = try descriptor.decodeSet(a, set);
    const methods = decoded.files[2].services[0].methods;
    try t.expectEqual(@as(u64, 2), methods[0].options.get(catalog.access_option).?.value.varint);
    try t.expectEqual(catalog.Access.write, catalog.accessOf(&methods[0]).?);
    try t.expectEqual(catalog.Access.write, catalog.accessOf(&methods[1]).?);
    try t.expectEqual(catalog.Access.hidden, catalog.accessOf(&methods[2]).?);
    // ACCESS_HIDDEN is no tool and no refusal.
    const tools = try toolsOf(a, set, o);
    try t.expectEqual(@as(usize, 2), tools.len);
    try t.expectEqualStrings("ops_put", get(tools[0], "name").string);
    try t.expectEqualStrings("write", get(tools[0], "access").string);
    try t.expectEqualStrings("acme.v1.Ops/Put", get(tools[0], "method").string);
    try t.expectEqualStrings("ops_twice", get(tools[1], "name").string);
    try t.expectEqualStrings("write", get(tools[1], "access").string);
    // A value the enum does not define, and a value of the wrong wire type, are refused.
    const bad = try ops(a, &.{
        .{ .name = "Four", .access = 4, .comment = write_doc },
        .{ .name = "Text", .options = &.{try E.str(a, catalog.access_option, "ACCESS_READ")}, .comment = read_doc },
    });
    const why = ": (buildrules.mcp.access) holds a value that is not ACCESS_READ, ACCESS_WRITE or ACCESS_HIDDEN\n";
    try t.expectEqualStrings("protodoc: acme.v1.Ops.Four" ++ why ++ "protodoc: acme.v1.Ops.Text" ++ why, try refused(a, bad, o));
    const bad_methods = (try descriptor.decodeSet(a, bad)).files[2].services[0].methods;
    try t.expect(catalog.accessOf(&bad_methods[0]) == null);
    try t.expect(catalog.accessOf(&bad_methods[1]) == null);
}

test "duplicate_tool_name_fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // GetX and Get_X are both ops_get_x.
    const one = try ops(a, &.{ .{ .name = "GetX", .access = 1, .comment = read_doc }, .{ .name = "Get_X", .access = 1, .comment = read_doc } });
    try t.expectEqualStrings("protodoc: acme.v1.Ops.Get_X: the tool name ops_get_x is also that of acme.v1.Ops.GetX\n", try refused(a, one, o));
    // Two services of one name in two packages give one name too.
    const two = try E.cat(a, &.{
        try ops(a, &.{.{ .name = "GetX", .access = 1, .comment = read_doc }}),
        try serviceFile(a, "beta/v1/ops.proto", "beta.v1", "Ops", &.{.{ .name = "GetX", .access = 1, .comment = read_doc }}),
    });
    try t.expectEqualStrings("protodoc: beta.v1.Ops.GetX: the tool name ops_get_x is also that of acme.v1.Ops.GetX\n", try refused(a, two, o));
    // With one of them out, the other is a tool.
    var selected = [_]bool{ true, false };
    const kept = try run(a, two, o, &selected);
    try t.expectEqual(@as(usize, 1), kept.catalog.tools);
}

test "description_with_secret_field_name_refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const secret: catalog.Options = .{ .server = "acme", .secret_option = secret_option };
    // By its name or its JSON name, case ignored, as a whole word.
    const set = try ops(a, &.{.{ .name = "Get", .access = 1, .comment = " Changes nothing. Checks the Password and the apiToken.\n" }});
    const why = "protodoc: acme.v1.Ops.Get: the comment names the secret field acme.v1.Login.";
    try t.expectEqualStrings(why ++ "api_token: a tool description names no secret\n" ++ why ++ "password: a tool description names no secret\n", try refused(a, set, secret));
    // Without the option no field is secret.
    try t.expectEqual(@as(usize, 1), (try toolsOf(a, set, o)).len);
    // A longer word that holds the name is not the name.
    const words = try ops(a, &.{.{ .name = "Get", .access = 1, .comment = " Changes nothing. Counts passwords and password_hashes; no_api_tokens.\n" }});
    try t.expectEqual(@as(usize, 1), (try toolsOf(a, words, secret)).len);
    // The option set to false marks no secret; of the wrong wire type it is an error, never guessed at.
    const unmarked = try E.cat(a, &.{
        try ops(a, &.{.{ .name = "Get", .access = 1, .comment = " Changes nothing. Shows the pin.\n" }}),
        try R.file(a, "acme/v1/more.proto", "acme.v1", &.{
            try R.message(a, "Shown", &.{try R.field(a, "pin", 1, opt, S.string_type, "", &.{try E.msg(a, 8, &.{try E.int(a, secret_option, 0)})})}),
        }),
    });
    try t.expectEqual(@as(usize, 1), (try toolsOf(a, unmarked, secret)).len);
    const wrong = try E.cat(a, &.{
        try ops(a, &.{.{ .name = "Get", .access = 1, .comment = read_doc }}),
        try R.file(a, "acme/v1/more.proto", "acme.v1", &.{
            try R.message(a, "Shown", &.{try R.field(a, "pin", 1, opt, S.string_type, "", &.{try E.msg(a, 8, &.{try E.str(a, secret_option, "yes")})})}),
        }),
    });
    try t.expectError(error.WrongWireType, run(a, wrong, secret, null));
}

test "a description holding an address or a private key is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try ops(a, &.{
        .{ .name = "A", .access = 1, .comment = " Changes nothing. See https://example.com/x.\n" },
        .{ .name = "B", .access = 1, .comment = " Changes nothing. Asks 192.0.2.10 first.\n" },
        .{ .name = "C", .access = 1, .comment = " Changes nothing. Asks localhost.\n" },
        .{ .name = "D", .access = 1, .comment = " Changes nothing. Holds a PRIVATE KEY.\n" },
        .{ .name = "F", .access = 1, .comment = " Changes nothing. Asks 192.0.2.10\n" },
    });
    const p = "protodoc: acme.v1.Ops.";
    const no = ": a tool description holds no address\n";
    try t.expectEqualStrings(p ++ "A: the comment holds a URL" ++ no ++
        p ++ "B: the comment holds an IPv4 address" ++ no ++
        p ++ "C: the comment holds localhost" ++ no ++
        p ++ "D: the comment holds a private key\n" ++
        p ++ "F: the comment holds an IPv4 address" ++ no, try refused(a, set, o));
    // Numbers that are not an address: three parts, five, a group of four digits first or last, an empty group, a word that holds
    // localhost, and two parts at the end of the text.
    const fine = try ops(a, &.{.{ .name = "E", .access = 1, .comment = " Changes nothing. Versions 1.2.3, 1.2.3.4.5, 1234.1.1.1, 1.2.3.4567, " ++
        "3..4, v.1.2.3.4x, localhosts, 1.2\n" }});
    try t.expectEqual(@as(usize, 1), (try toolsOf(a, fine, o)).len);
}

test "class_comment_disagreement_reported" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try ops(a, &.{
        .{ .name = "List", .access = 1, .comment = " Lists things.\n" },
        .{ .name = "Lower", .access = 1, .comment = " It changes nothing.\n" },
        .{ .name = "Set", .access = 2, .comment = " Sets things. Changes\n   nothing that was read.\n" },
        // White space between the words is one space, however it is written.
        .{ .name = "Wrapped", .access = 1, .comment = " Lists things. Changes\n nothing.\n" },
        .{ .name = "Write", .access = 2, .comment = " Writes things.\n" },
    });
    const p = "protodoc: acme.v1.Ops.";
    const decide = ": correct the class or the comment (a person decides which)\n";
    try t.expectEqualStrings(p ++ "List: ACCESS_READ, but the comment does not say \"Changes nothing\"" ++ decide ++
        p ++ "Lower: ACCESS_READ, but the comment does not say \"Changes nothing\"" ++ decide ++
        p ++ "Set: ACCESS_WRITE, but the comment says \"Changes nothing\"" ++ decide, try refused(a, set, o));
}

test "idempotent_maps_to_idempotent_hint" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try ops(a, &.{
        .{ .name = "Get", .access = 1, .idempotency = 2, .comment = read_doc },
        .{ .name = "Mark", .access = 2, .idempotency = 1, .comment = write_doc },
        .{ .name = "Set", .access = 2, .idempotency = 2, .comment = write_doc },
    });
    const tools = try toolsOf(a, set, o);
    try t.expectEqual(@as(usize, 3), tools.len);
    // A read tool says only that it reads: MCP reads the other hints of a tool that may write.
    const get_hints = get(tools[0], "annotations").object;
    try t.expectEqual(@as(usize, 1), get_hints.count());
    try t.expect(get_hints.get("readOnlyHint").?.bool);
    // IDEMPOTENT, and NO_SIDE_EFFECTS (which implies it), are idempotentHint; neither makes destructiveHint false.
    for (tools[1..]) |tool| {
        const hints = get(tool, "annotations").object;
        try t.expectEqual(@as(usize, 3), hints.count());
        try t.expect(!hints.get("readOnlyHint").?.bool);
        try t.expect(hints.get("destructiveHint").?.bool);
        try t.expect(hints.get("idempotentHint").?.bool);
    }
    try t.expectEqual(catalog.Idempotency.idempotent, catalog.idempotencyOf(&(try descriptor.decodeSet(a, set)).files[2].services[0].methods[2]).?);
    // A level protobuf does not define, or of the wrong wire type, is refused.
    const bad = try ops(a, &.{
        .{ .name = "Nine", .access = 2, .idempotency = 9, .comment = write_doc },
        .{ .name = "Text", .access = 2, .options = &.{try E.str(a, catalog.idempotency_field, "IDEMPOTENT")}, .comment = write_doc },
    });
    const why = ": idempotency_level holds a value protobuf does not define\n";
    try t.expectEqualStrings("protodoc: acme.v1.Ops.Nine" ++ why ++ "protodoc: acme.v1.Ops.Text" ++ why, try refused(a, bad, o));
}

test "unmarked_method_is_write_gated" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // ACCESS_WRITE with no idempotency_level (or IDEMPOTENCY_UNKNOWN): a write tool with MCP's defaults for one that may destroy, which
    // the server serves only when writes are allowed.
    const set = try ops(a, &.{ .{ .name = "Put", .access = 2, .comment = write_doc }, .{ .name = "Zap", .access = 2, .idempotency = 0, .comment = write_doc } });
    for (try toolsOf(a, set, o)) |tool| {
        try t.expectEqualStrings("write", get(tool, "access").string);
        const hints = get(tool, "annotations").object;
        try t.expect(!hints.get("readOnlyHint").?.bool);
        try t.expect(hints.get("destructiveHint").?.bool);
        try t.expect(!hints.get("idempotentHint").?.bool);
    }
    try t.expectEqual(catalog.Idempotency.unknown, catalog.idempotencyOf(&(try descriptor.decodeSet(a, set)).files[2].services[0].methods[0]).?);
    // A method with neither option is never a tool, read or write: it is refused until a person classifies it.
    const bare = try ops(a, &.{.{ .name = "Bare", .comment = read_doc }});
    try t.expectEqualStrings("protodoc: acme.v1.Ops.Bare: no access class: set (buildrules.mcp.access) to ACCESS_READ, ACCESS_WRITE or " ++
        "ACCESS_HIDDEN, or list Ops/Bare in [api.excluded]\n", try refused(a, bare, o));
}

test "streams, secret fields and messages that are not objects are hidden or excluded, never tools" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const secret: catalog.Options = .{ .server = "acme", .secret_option = secret_option };
    const client_streaming = [_][]const u8{try E.int(a, 5, 1)};
    const server_streaming = [_][]const u8{try E.int(a, 6, 1)};
    const methods = [_]M{
        .{ .name = "Clock", .access = 1, .output = ".google.protobuf.Timestamp", .comment = read_doc },
        .{ .name = "Login", .access = 2, .input = ".acme.v1.Login", .comment = write_doc },
        .{ .name = "Push", .access = 2, .extra = &client_streaming, .comment = write_doc },
        .{ .name = "Watch", .access = 1, .extra = &server_streaming, .comment = read_doc },
    };
    const p = "protodoc: acme.v1.Ops.";
    try t.expectEqualStrings(p ++ "Clock: ACCESS_READ, but it takes or gives a message whose JSON is not an object, google.protobuf.Timestamp: " ++
        "make it ACCESS_HIDDEN or list Ops/Clock in [api.excluded] (not_an_object)\n" ++
        p ++ "Login: ACCESS_WRITE, but it reaches the secret field acme.v1.Login.password: make it ACCESS_HIDDEN or list Ops/Login in " ++
        "[api.excluded] (secret_field)\n" ++
        p ++ "Push: ACCESS_WRITE, but a stream is no tool (a tool is one call): make it ACCESS_HIDDEN or list Ops/Push in [api.excluded]\n" ++
        p ++ "Watch: ACCESS_READ, but a stream is no tool (a tool is one call): make it ACCESS_HIDDEN or list Ops/Watch in [api.excluded]\n", try refused(a, try ops(a, &methods), secret));
    // Hidden, or excluded, each is out of the catalog.
    var hidden = methods;
    for (&hidden) |*m| m.access = 3;
    try t.expectEqual(@as(usize, 0), (try toolsOf(a, try ops(a, &hidden), secret)).len);
    const out = try parsed(a, try ops(a, &methods), .{ .server = "acme", .secret_option = secret_option, .excluded = &.{ "Ops/Clock", "Ops/Login", "Ops/Push", "Ops/Watch" } });
    try t.expectEqual(@as(usize, 0), get(out, "tools").array.items.len);
    try t.expectEqual(@as(i64, 1), get(out, "schema").integer);
    try t.expectEqualStrings("acme", get(out, "server").string);
}

test "tool names are snake case, at most 100 characters of A-Z, a-z, 0-9, _ and -" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("mdm_status_get_x", try catalog.toolName(a, "MDMStatus", "GetX"));
    try t.expectEqualStrings("releases_set_desired", try catalog.toolName(a, "Releases", "SetDesired"));
    // "ops_" and 96 letters is 100 characters: a tool; 97 letters is one too many.
    const at_cap = "a" ** 96;
    const over = "b" ** 97;
    const set = try ops(a, &.{
        .{ .name = at_cap, .access = 1, .comment = read_doc },
        .{ .name = over, .access = 1, .comment = read_doc },
        .{ .name = "Get$", .access = 1, .comment = read_doc },
    });
    const p = "protodoc: acme.v1.Ops.";
    try t.expectEqualStrings(p ++ "Get$: the tool name ops_get$ holds a character other than A-Z, a-z, 0-9, _ and -\n" ++
        p ++ over ++ ": the tool name ops_" ++ over ++ " is 101 characters, over the 100 of a tool name\n", try refused(a, set, o));
    const tools = try toolsOf(a, set, .{ .server = "acme", .excluded = &.{ "Ops/" ++ over, "Ops/Get$" } });
    try t.expectEqual(@as(usize, 100), get(tools[0], "name").string.len);
}

test "a comment is the description: none, over 4096 characters, or not UTF-8 is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // "Changes nothing." is 16 characters; each "é" is one character of two bytes.
    const at_cap = " Changes nothing." ++ "é" ** 4080 ++ "\n";
    const over = " Changes nothing." ++ "é" ** 4081 ++ "\n";
    const set = try ops(a, &.{
        .{ .name = "AtCap", .access = 1, .comment = at_cap },
        .{ .name = "Bytes", .access = 1, .comment = " Changes nothing. \xff\n" },
        .{ .name = "None", .access = 1 },
        .{ .name = "Over", .access = 1, .comment = over },
    });
    const p = "protodoc: acme.v1.Ops.";
    try t.expectEqualStrings(p ++ "Bytes: the comment is not UTF-8\n" ++
        p ++ "None: no comment: a tool's description is its method's comment\n" ++
        p ++ "Over: the comment is 4097 characters, over the 4096 of a tool description\n", try refused(a, set, o));
    const tools = try toolsOf(a, set, .{ .server = "acme", .excluded = &.{ "Ops/Bytes", "Ops/None", "Ops/Over" } });
    try t.expectEqualStrings(at_cap[1 .. at_cap.len - 1], get(tools[0], "description").string);
}

test "an excluded name that is no method of the services listed is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try E.cat(a, &.{
        try ops(a, &.{.{ .name = "Get", .access = 1, .comment = read_doc }}),
        try serviceFile(a, "acme/v1/other.proto", "acme.v1", "Other", &.{.{ .name = "Put", .access = 2, .comment = write_doc }}),
    });
    const excluded = [_][]const u8{ "Ops/Get", "Ops/Get", "Ops/Gone", "Other/Put", "Nope/Get" };
    // Other is not listed: its method is no method of the services listed.
    var selected = [_]bool{ true, false };
    const got = try run(a, set, .{ .server = "acme", .excluded = &excluded }, &selected);
    const no = ": excluded, but it is no method of the services listed\n";
    try t.expectEqualStrings("protodoc: Nope/Get" ++ no ++ "protodoc: Ops/Gone" ++ no ++ "protodoc: Other/Put" ++ no, got.refused);
    // Named twice is one exclusion; with Other listed too, both methods are out.
    const both = try run(a, set, .{ .server = "acme", .excluded = &.{ "Ops/Get", "Ops/Get", "Other/Put" } }, null);
    try t.expectEqual(@as(usize, 0), both.catalog.tools);
}

test "a schema the request or reply cannot have is an error, never guessed at" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try E.cat(a, &.{
        try ops(a, &.{.{ .name = "Get", .access = 1, .input = ".acme.v1.Twin", .comment = read_doc }}),
        try R.file(a, "acme/v1/twin.proto", "acme.v1", &.{try R.message(a, "Twin", &.{
            try R.field(a, "a_b", 1, opt, S.string_type, "", &.{}),
            try R.field(a, "aB", 2, opt, S.string_type, "", &.{}),
        })}),
    });
    try t.expectError(error.DuplicateJsonName, run(a, set, o, null));
}

test "tools are sorted by name, and two runs write the same bytes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try ops(a, &.{ .{ .name = "Zeta", .access = 1, .comment = read_doc }, .{ .name = "Alpha", .access = 2, .comment = write_doc } });
    const one = try run(a, set, o, null);
    const two = try run(a, set, o, null);
    try t.expectEqualStrings(one.catalog.json, two.catalog.json);
    const tools = try toolsOf(a, set, o);
    try t.expectEqualStrings("ops_alpha", get(tools[0], "name").string);
    try t.expectEqualStrings("ops_zeta", get(tools[1], "name").string);
    const argv = get(tools[0], "argv").array.items;
    try t.expectEqualStrings("ops", argv[0].string);
    try t.expectEqualStrings("alpha", argv[1].string);
    try t.expectEqualStrings("Sets things.", get(tools[0], "description").string);
}

test "catalog: instructions are the key after server, JSON-escaped, and absent when there are none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const excluded: []const []const u8 = &.{"Releases/Converge"};
    const none = try run(a, try C.bytes(a), .{ .server = "hk", .excluded = excluded }, null);
    try t.expectEqualStrings("{\n  \"schema\": 1,\n  \"server\": \"hk\",\n  \"tools\": []\n}\n", none.catalog.json);
    const text = "Say \"hi\" \\ then\nline two\t\x01 \xc3\xa9";
    const got = try run(a, try C.bytes(a), .{ .server = "hk", .excluded = excluded, .instructions = text }, null);
    try t.expectEqualStrings("{\n  \"schema\": 1,\n  \"server\": \"hk\",\n" ++
        "  \"instructions\": \"Say \\\"hi\\\" \\\\ then\\nline two\\t\\u0001 \xc3\xa9\",\n  \"tools\": []\n}\n", got.catalog.json);
    try t.expectEqual(@as(usize, 0), got.catalog.tools);
    // With tools the key still sits between `server` and `tools`, and the tool is what it is without it.
    const full = try run(a, try C.bytes(a), .{ .server = "hostkeeper", .instructions = "Use it.\n" }, null);
    const golden = @embedFile("testdata/releases_converge.catalog.json");
    const at = std.mem.indexOf(u8, golden, "  \"tools\": [").?;
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ golden[0..at], "  \"instructions\": \"Use it.\\n\",\n", golden[at..] }), full.catalog.json);
    try t.expectEqual(@as(usize, 1), full.catalog.tools);
    // Its length is a bound of cli.zig, not of the writer: a catalog of the longest text is written whole.
    const longest = try run(a, try C.bytes(a), .{ .server = "hk", .excluded = excluded, .instructions = "y" ** catalog.max_instructions }, null);
    try t.expect(std.mem.indexOf(u8, longest.catalog.json, "\"instructions\": \"" ++ "y" ** 4096 ++ "\",\n") != null);
}

fn buildAll(alloc: Allocator, bytes: []const u8, opts: catalog.Options) !void {
    _ = try run(alloc, bytes, opts, null);
}

test "catalog: each allocation failing returns error.OutOfMemory, with every refusal made" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const secret: catalog.Options = .{ .server = "acme", .secret_option = secret_option, .excluded = &.{"Ops/Gone"} };
    try E.everyAllocationFails(buildAll, .{ try C.bytes(a), catalog.Options{ .server = "hostkeeper" } });
    try E.everyAllocationFails(buildAll, .{ try C.bytes(a), catalog.Options{ .server = "hostkeeper", .instructions = "Use it.\n" } });
    // One method for each refusal; a secret name first in a comment and an address last in one.
    const stream = [_][]const u8{try E.int(a, 6, 1)};
    const refusing = try ops(a, &.{
        .{ .name = "A", .access = 1, .comment = " Changes nothing. The password at https://example.com.\n" },
        .{ .name = "B", .access = 2, .idempotency = 2, .comment = write_doc },
        .{ .name = "C" },
        .{ .name = "D", .access = 1, .extra = &stream },
        .{ .name = "Four", .access = 4, .comment = read_doc },
        .{ .name = "GetX", .access = 1, .comment = read_doc },
        .{ .name = "Get_X", .access = 1, .comment = read_doc },
        .{ .name = "Clock", .access = 1, .output = ".google.protobuf.Timestamp", .comment = read_doc },
        .{ .name = "Nine", .access = 2, .idempotency = 9, .comment = write_doc },
        .{ .name = "b" ** 97, .access = 1, .comment = read_doc },
        .{ .name = "Get$", .access = 1, .comment = read_doc },
        .{ .name = "Over", .access = 1, .comment = " Changes nothing." ++ "x" ** 4081 ++ "\n" },
        .{ .name = "Bytes", .access = 1, .comment = " Changes nothing. \xff\n" },
        .{ .name = "Key", .access = 1, .comment = " Changes nothing. A PRIVATE KEY.\n" },
        .{ .name = "List", .access = 1, .comment = " Lists things.\n" },
        .{ .name = "Set", .access = 2, .comment = " Changes nothing.\n" },
        .{ .name = "Pw", .access = 1, .comment = " Password first. Changes nothing.\n" },
        .{ .name = "Host", .access = 1, .comment = " Changes nothing. Asks localhost\n" },
    });
    const all = try refused(a, refusing, secret);
    // Every kind of refusal is in the run whose allocations fail one by one.
    for ([_][]const u8{
        "Ops.A: the comment names the secret field",            "Ops.A: the comment holds a URL",
        "Ops.C: no access class",                                "Ops.D: ACCESS_READ, but a stream",
        "Ops.D: no comment",                                     "Ops.Four: (buildrules.mcp.access) holds a value",
        "Ops.Get_X: the tool name ops_get_x is also",            "Ops.Clock: ACCESS_READ, but it takes or gives",
        "Ops.Nine: idempotency_level holds",                     "is 101 characters",
        "Ops.Get$: the tool name ops_get$ holds",                "Ops.Over: the comment is 4097 characters",
        "Ops.Bytes: the comment is not UTF-8",                   "Ops.Key: the comment holds a private key",
        "Ops.List: ACCESS_READ, but the comment does not say",   "Ops.Set: ACCESS_WRITE, but the comment says",
        "Ops.Pw: the comment names the secret field",            "Ops.Host: the comment holds localhost",
        "protodoc: Ops/Gone: excluded, but it is no method",
    }) |part| {
        if (std.mem.indexOf(u8, all, part) == null) {
            std.debug.print("no refusal holds {s}:\n{s}", .{ part, all });
            return error.MissingRefusal;
        }
    }
    try E.everyAllocationFails(buildAll, .{ refusing, secret });
}
