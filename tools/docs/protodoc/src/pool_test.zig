// SPDX-License-Identifier: Apache-2.0
//! pool.zig: the full names of set_test.zig's set and what each reference resolves to, the comments of its elements, every refusal
//! with the exact message that names the element and the field, and every allocation failing.

const std = @import("std");
const pool = @import("pool.zig");
const descriptor = pool.descriptor;
const E = @import("encode_test.zig");
const S = @import("set_test.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

fn built(a: Allocator, bytes: []const u8) !pool.Pool {
    var diag: pool.Diagnostic = .{};
    return pool.build(a, try descriptor.decodeSet(a, bytes), &diag);
}

fn kindOf(p: *const pool.Pool, name: []const u8) ?pool.Kind {
    return if (p.lookup(name)) |s| s.kind else null;
}

test "pool: every full name is indexed, by protobuf's scoping" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try built(a, try S.bytes(a));
    try t.expectEqual(pool.Kind.package, kindOf(&p, "acme").?);
    try t.expectEqual(pool.Kind.package, kindOf(&p, "acme.v1").?);
    try t.expectEqual(pool.Kind.message, kindOf(&p, "acme.v1.HelloRequest").?);
    try t.expectEqual(pool.Kind.message, kindOf(&p, "acme.v1.HelloReply.Page").?);
    try t.expectEqual(pool.Kind.@"enum", kindOf(&p, "acme.v1.HelloReply.Page.Order").?);
    // An enum value is a sibling of its enum.
    try t.expectEqual(pool.Kind.enum_value, kindOf(&p, "acme.v1.HelloReply.Page.ORDER_ASC").?);
    try t.expectEqual(pool.Kind.enum_value, kindOf(&p, "acme.v1.MOOD_HAPPY").?);
    try t.expect(kindOf(&p, "acme.v1.Mood.MOOD_HAPPY") == null);
    try t.expectEqual(pool.Kind.service, kindOf(&p, "acme.v1.Greeter").?);
    try t.expectEqual(pool.Kind.method, kindOf(&p, "acme.v1.Admin.ListUsers").?);
    try t.expectEqual(pool.Kind.field, kindOf(&p, "acme.v1.User.page").?);
    // A name is looked up without its leading dot, and a name not defined is null.
    try t.expect(kindOf(&p, ".acme.v1.User") == null);
    try t.expect(kindOf(&p, "acme.v1.Nope") == null);
    // The lists are in the order of the set, each element before what nests in it.
    const want = [_][]const u8{ "acme.v1.HelloRequest", "acme.v1.HelloReply", "acme.v1.HelloReply.Page", "acme.v1.Empty", "acme.v1.User", "acme.v1.ListUsersRequest" };
    for (want, p.messages) |w, m| try t.expectEqualStrings(w, m.full_name);
    const user = p.lookup("acme.v1.User").?;
    try t.expectEqual(@as(u32, 1), user.file);
    try t.expectEqualStrings("acme.v1.User", p.messages[user.index].full_name);
    try t.expectEqual(@as(u32, 0), p.lookup("acme.v1").?.file);
}

test "pool: each reference resolves to the element it names, in another file too" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try built(a, try S.bytes(a));
    const hello = p.methods[p.lookup("acme.v1.Greeter.Hello").?.index];
    try t.expectEqualStrings("acme.v1.HelloRequest", p.messages[hello.input].full_name);
    try t.expectEqualStrings("acme.v1.HelloReply", p.messages[hello.output].full_name);
    try t.expectEqualStrings("acme.v1.Greeter", p.services[hello.service].full_name);
    try t.expectEqual(@as(u32, 0), hello.at.file);
    try t.expectEqualSlices(i32, &.{ 6, 0, 2, 0 }, hello.at.path);
    const get_user = p.methods[p.lookup("acme.v1.Admin.GetUser").?.index];
    try t.expectEqualStrings("acme.v1.Empty", p.messages[get_user.input].full_name);
    try t.expectEqualSlices(i32, &.{ 6, 0, 2, 0 }, get_user.at.path);
    try t.expectEqual(@as(u32, 1), get_user.at.file);
    // User.page, in admin.proto, names a message nested in greet.proto.
    const page = p.fields[p.lookup("acme.v1.User.page").?.index];
    try t.expectEqual(pool.Kind.message, page.type_ref.?.kind);
    try t.expectEqualStrings("acme.v1.HelloReply.Page", p.messages[page.type_ref.?.index].full_name);
    try t.expectEqualStrings("acme.v1.User", p.messages[page.parent.?].full_name);
    try t.expectEqualSlices(i32, &.{ 4, 1, 2, 2 }, page.at.path);
    const order = p.fields[p.lookup("acme.v1.HelloReply.Page.order").?.index];
    try t.expectEqual(pool.Kind.@"enum", order.type_ref.?.kind);
    try t.expectEqualStrings("acme.v1.HelloReply.Page.Order", p.enums[order.type_ref.?.index].full_name);
    try t.expectEqualSlices(i32, &.{ 4, 1, 3, 0, 2, 2 }, order.at.path);
    try t.expectEqualSlices(i32, &.{ 4, 1, 3, 0, 4, 0 }, p.enums[order.type_ref.?.index].at.path);
    // A scalar field resolves to nothing and is not refused.
    try t.expect(p.fields[p.lookup("acme.v1.User.id").?.index].type_ref == null);
    const asc = p.enum_values[p.lookup("acme.v1.HelloReply.Page.ORDER_ASC").?.index];
    try t.expectEqualStrings("acme.v1.HelloReply.Page.Order", p.enums[asc.parent].full_name);
    try t.expectEqualSlices(i32, &.{ 4, 1, 3, 0, 4, 0, 2, 1 }, asc.at.path);
    try t.expectEqualSlices(i32, &.{ 6, 0 }, p.services[0].at.path);
}

test "pool: the comments of each element, from the source code info" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try built(a, try S.bytes(a));
    const Doc = struct { name: []const u8, text: ?[]const u8 };
    const docs = [_]Doc{
        .{ .name = "acme.v1.Greeter", .text = "Greets people." },
        // CRLF line ends taken off, one space of three, the empty last line, and the trailing comment not used.
        .{ .name = "acme.v1.Greeter.Hello", .text = "Says hello.\n  Indented by two." },
        .{ .name = "acme.v1.Greeter.HelloStream", .text = "Streams | hellos." },
        // A detached comment only, and no location at all.
        .{ .name = "acme.v1.HelloRequest", .text = null },
        .{ .name = "acme.v1.Greeter.Ping", .text = null },
        .{ .name = "acme.v1.HelloRequest.name", .text = "The name | to greet." },
    };
    for (docs) |d| {
        const sym = p.lookup(d.name).?;
        const at = switch (sym.kind) {
            .service => p.services[sym.index].at,
            .method => p.methods[sym.index].at,
            .message => p.messages[sym.index].at,
            .field => p.fields[sym.index].at,
            else => unreachable,
        };
        const got = try p.doc(a, at);
        if (d.text) |w| try t.expectEqualStrings(w, got.?) else try t.expect(got == null);
    }
    // The block before `syntax` (greet.proto), then the block before `package` when `syntax` has none (admin.proto).
    try t.expectEqualStrings("Conventions: names are snake_case.\nTimes are UTC.", (try p.conventions(a, 0)).?);
    try t.expectEqualStrings("Admin conventions.", (try p.conventions(a, 1)).?);
}

/// A field of a message: name, number 1, the type and type name given.
fn fieldOf(a: Allocator, name: []const u8, ty: i32, type_name: []const u8) ![]u8 {
    return E.msg(a, 2, &.{try S.field(a, name, 1, S.optional_label, ty, type_name)});
}

fn message(a: Allocator, name: []const u8, parts: []const []const u8) ![]u8 {
    return E.msg(a, 4, &.{ try E.str(a, 1, name), try E.cat(a, parts) });
}

fn file(a: Allocator, name: []const u8, package: []const u8, parts: []const []const u8) ![]u8 {
    return E.msg(a, 1, &.{ try E.str(a, 1, name), if (package.len != 0) try E.str(a, 2, package) else "", try E.cat(a, parts) });
}

fn service(a: Allocator, name: []const u8, methods: []const []const u8) ![]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    try parts.append(a, try E.str(a, 1, name));
    for (methods) |m| try parts.append(a, try E.msg(a, 2, &.{m}));
    return E.msg(a, 6, &.{try E.cat(a, parts.items)});
}

fn extension(a: Allocator, number: u32, name: []const u8, extendee: []const u8, ty: i32, type_name: []const u8) ![]u8 {
    return E.msg(a, number, &.{ try S.field(a, name, 1, S.optional_label, ty, type_name), try E.str(a, 2, extendee) });
}

/// What `build` refuses `bytes` with, and the message it gives.
fn expectRefused(a: Allocator, bytes: []const u8, err: pool.Error, message_text: []const u8) !void {
    var diag: pool.Diagnostic = .{};
    if (pool.build(a, try descriptor.decodeSet(a, bytes), &diag)) |_| {
        std.debug.print("not refused; wanted: {s}\n", .{message_text});
        return error.TestUnexpectedResult;
    } else |got| {
        try t.expectEqual(err, got);
        try t.expectEqualStrings(message_text, diag.message);
    }
}

test "name_resolves_to_nothing_names_field" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const hello = try message(a, "Hello", &.{});
    // A method's input, and its output.
    try expectRefused(a, try file(a, "a.proto", "acme.v1", &.{ hello, try service(a, "Greeter", &.{try S.method(a, "Hi", ".acme.v1.Missing", ".acme.v1.Hello", &.{})}) }), error.UnresolvedName, "acme.v1.Greeter.Hi: input_type \".acme.v1.Missing\" resolves to nothing");
    try expectRefused(a, try file(a, "a.proto", "acme.v1", &.{ hello, try service(a, "Greeter", &.{try S.method(a, "Hi", ".acme.v1.Hello", ".acme.v1.Gone", &.{})}) }), error.UnresolvedName, "acme.v1.Greeter.Hi: output_type \".acme.v1.Gone\" resolves to nothing");
    // A field's type, nested; the name is full, so a name relative to the field's scope does not resolve.
    try expectRefused(a, try file(a, "a.proto", "acme.v1", &.{try message(a, "Outer", &.{
        try E.msg(a, 3, &.{ try E.str(a, 1, "Inner"), try fieldOf(a, "kind", S.enum_type, ".Kind") }),
        try E.msg(a, 4, &.{try S.enumOf(a, "Kind", &.{"KIND_UNSPECIFIED"})}),
    })}), error.UnresolvedName, "acme.v1.Outer.Inner.kind: type_name \".Kind\" resolves to nothing");
    // An extension's type, and its extendee.
    try expectRefused(a, try file(a, "a.proto", "", &.{ hello, try extension(a, 7, "x", ".Hello", S.message_type, ".Nope") }), error.UnresolvedName, "x: type_name \".Nope\" resolves to nothing");
    try expectRefused(a, try file(a, "a.proto", "", &.{ hello, try extension(a, 7, "x", ".Gone", S.string_type, "") }), error.UnresolvedName, "x: extendee \".Gone\" resolves to nothing");
}

test "pool: a name without its leading dot is refused, and so is a message or enum field with no type name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectRefused(a, try file(a, "a.proto", "p", &.{ try message(a, "Kind", &.{}), try message(a, "M", &.{try fieldOf(a, "k", S.message_type, "p.Kind")}) }), error.UnqualifiedName, "p.M.k: type_name \"p.Kind\" is not a full name (it has no leading dot)");
    try expectRefused(a, try file(a, "a.proto", "p", &.{try message(a, "M", &.{try fieldOf(a, "k", S.enum_type, "")})}), error.UnqualifiedName, "p.M.k: type_name \"\" is not a full name (it has no leading dot)");
    try expectRefused(a, try file(a, "a.proto", "p", &.{ try message(a, "M", &.{}), try service(a, "S", &.{try S.method(a, "Do", ".p.M", "", &.{})}) }), error.UnqualifiedName, "p.S.Do: output_type \"\" is not a full name (it has no leading dot)");
}

test "pool: a name of the wrong kind is refused, saying what it is and what was wanted" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const kinds = try E.msg(a, 5, &.{try S.enumOf(a, "Kind", &.{"KIND_UNSPECIFIED"})});
    const m = try message(a, "M", &.{});
    try expectRefused(a, try file(a, "a.proto", "", &.{ kinds, try message(a, "F", &.{try fieldOf(a, "k", S.message_type, ".Kind")}) }), error.WrongKind, "F.k: type_name \".Kind\" is an enum, not a message");
    try expectRefused(a, try file(a, "a.proto", "", &.{ m, try message(a, "F", &.{try fieldOf(a, "k", S.enum_type, ".M")}) }), error.WrongKind, "F.k: type_name \".M\" is a message, not an enum");
    try expectRefused(a, try file(a, "a.proto", "", &.{ try service(a, "S", &.{}), try message(a, "F", &.{try fieldOf(a, "k", 0, ".S")}) }), error.WrongKind, "F.k: type_name \".S\" is a service, not a message or an enum");
    try expectRefused(a, try file(a, "a.proto", "", &.{ kinds, m, try service(a, "S", &.{try S.method(a, "Do", ".M", ".Kind", &.{})}) }), error.WrongKind, "S.Do: output_type \".Kind\" is an enum, not a message");
    try expectRefused(a, try file(a, "a.proto", "", &.{ kinds, try extension(a, 7, "x", ".Kind", S.string_type, "") }), error.WrongKind, "x: extendee \".Kind\" is an enum, not a message");
}

test "pool: a full name defined twice is refused, naming both definitions and their files" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const Case = struct { set: []const u8, message: []const u8 };
    const field = S.string_type;
    const cases = [_]Case{
        .{ .set = try E.cat(a, &.{ try file(a, "a.proto", "", &.{try message(a, "acme", &.{})}), try file(a, "b.proto", "acme", &.{}) }), .message = "acme is defined twice: as a message in a.proto and as a package in b.proto" },
        .{ .set = try E.cat(a, &.{ try file(a, "a.proto", "acme.v1", &.{}), try file(a, "b.proto", "", &.{try message(a, "acme", &.{})}) }), .message = "acme is defined twice: as a package in a.proto and as a message in b.proto" },
        .{ .set = try file(a, "a.proto", "p", &.{ try message(a, "S", &.{}), try service(a, "S", &.{}) }), .message = "p.S is defined twice: as a message in a.proto and as a service in a.proto" },
        .{ .set = try file(a, "a.proto", "p", &.{try service(a, "S", &.{ try E.str(a, 1, "M"), try E.str(a, 1, "M") })}), .message = "p.S.M is defined twice: as a method in a.proto and as a method in a.proto" },
        .{ .set = try file(a, "a.proto", "p", &.{try message(a, "A", &.{ try fieldOf(a, "B", field, ""), try E.msg(a, 3, &.{try E.str(a, 1, "B")}) })}), .message = "p.A.B is defined twice: as a field in a.proto and as a message in a.proto" },
        .{ .set = try E.cat(a, &.{ try file(a, "a.proto", "p", &.{try message(a, "A", &.{})}), try file(a, "b.proto", "p", &.{try message(a, "A", &.{})}) }), .message = "p.A is defined twice: as a message in a.proto and as a message in b.proto" },
        .{ .set = try file(a, "a.proto", "p", &.{ try message(a, "E", &.{}), try E.msg(a, 5, &.{try E.str(a, 1, "E")}) }), .message = "p.E is defined twice: as a message in a.proto and as an enum in a.proto" },
        .{ .set = try file(a, "a.proto", "p", &.{try message(a, "M", &.{ try fieldOf(a, "E", field, ""), try E.msg(a, 4, &.{try E.str(a, 1, "E")}) })}), .message = "p.M.E is defined twice: as a field in a.proto and as an enum in a.proto" },
        .{ .set = try file(a, "a.proto", "p", &.{ try E.msg(a, 5, &.{try S.enumOf(a, "E", &.{"X"})}), try E.msg(a, 5, &.{try S.enumOf(a, "F", &.{"X"})}) }), .message = "p.X is defined twice: as an enum value in a.proto and as an enum value in a.proto" },
        .{ .set = try file(a, "a.proto", "p", &.{try message(a, "M", &.{ try fieldOf(a, "f", field, ""), try fieldOf(a, "f", field, "") })}), .message = "p.M.f is defined twice: as a field in a.proto and as a field in a.proto" },
        .{ .set = try file(a, "a.proto", "p", &.{try message(a, "M", &.{ try fieldOf(a, "x", field, ""), try extension(a, 6, "x", ".p.M", field, "") })}), .message = "p.M.x is defined twice: as a field in a.proto and as an extension in a.proto" },
        .{ .set = try file(a, "a.proto", "p", &.{ try message(a, "x", &.{}), try extension(a, 7, "x", ".p.x", field, "") }), .message = "p.x is defined twice: as a message in a.proto and as an extension in a.proto" },
    };
    for (cases) |c| try expectRefused(a, c.set, error.DuplicateName, c.message);
}

/// A set with extensions, declared in a file and in a message, and fields of each kind of type.
fn extensions(a: Allocator) ![]u8 {
    return file(a, "ext.proto", "p", &.{
        try message(a, "M", &.{
            try fieldOf(a, "group", 10, ".p.M"),
            try fieldOf(a, "untyped", 0, ".p.M"),
            try extension(a, 6, "inner", ".p.M", S.string_type, ""),
        }),
        try extension(a, 7, "outer", ".p.M", S.message_type, ".p.M"),
    });
}

test "pool: an extension's extendee and type resolve, and a group or untyped field resolves to its message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try built(a, try extensions(a));
    try t.expectEqual(@as(usize, 2), p.counts().extensions);
    try t.expectEqual(@as(usize, 2), p.counts().fields);
    const inner = p.extensions[p.lookup("p.M.inner").?.index];
    try t.expectEqual(pool.Kind.extension, p.lookup("p.M.inner").?.kind);
    try t.expectEqualStrings("p.M", p.messages[inner.extendee.?].full_name);
    try t.expectEqualStrings("p.M", p.messages[inner.parent.?].full_name);
    try t.expect(inner.type_ref == null);
    try t.expectEqualSlices(i32, &.{ 4, 0, 6, 0 }, inner.at.path);
    const outer = p.extensions[p.lookup("p.outer").?.index];
    try t.expect(outer.parent == null);
    try t.expectEqual(pool.Kind.message, outer.type_ref.?.kind);
    try t.expectEqualSlices(i32, &.{ 7, 0 }, outer.at.path);
    for (p.fields) |f| try t.expectEqualStrings("p.M", p.messages[f.type_ref.?.index].full_name);
    // A field is not an extension: it has no extendee.
    try t.expect(p.fields[0].extendee == null);
}

fn buildAll(a: Allocator, bytes: []const u8) !void {
    const p = try built(a, bytes);
    for (p.methods) |m| _ = try p.doc(a, m.at);
    for (0..p.set.files.len) |i| _ = try p.conventions(a, @intCast(i));
}

/// Builds the pool of `bytes`, which must be refused with `error.UnresolvedName`.
fn refuseAll(a: Allocator, bytes: []const u8) !void {
    var diag: pool.Diagnostic = .{};
    if (pool.build(a, try descriptor.decodeSet(a, bytes), &diag)) |_| return error.TestUnexpectedResult else |err| switch (err) {
        error.UnresolvedName => try t.expectEqualStrings("M.f: type_name \".Nope\" resolves to nothing", diag.message),
        else => return err,
    }
}

test "pool: each allocation failing returns error.OutOfMemory, while building and while writing a refusal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try E.everyAllocationFails(buildAll, .{try S.bytes(a)});
    try E.everyAllocationFails(buildAll, .{try extensions(a)});
    const bad = try file(a, "a.proto", "", &.{try message(a, "M", &.{try fieldOf(a, "f", S.message_type, ".Nope")})});
    try E.everyAllocationFails(refuseAll, .{bad});
}
