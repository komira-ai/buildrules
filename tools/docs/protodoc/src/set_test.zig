// SPDX-License-Identifier: Apache-2.0
//! The descriptor set of the tests, written in code with the encoder (encode_test.zig), and its counts written by hand.
//!
//! It stands for two files of one package, as a compiler would describe them:
//!
//!     // acme/v1/greet.proto
//!     // Licence header.
//!
//!     // Conventions: names are snake_case.
//!     // Times are UTC.
//!     syntax = "proto3";
//!     package acme.v1;
//!     // Not documentation.
//!
//!     message HelloRequest {
//!       // The name | to greet.
//!       string name = 1;
//!       Mood mood = 2;
//!       repeated string tags = 3;
//!     }
//!     message HelloReply {
//!       string text = 1;
//!       Page page = 2;
//!       message Page {
//!         int32 number = 1;
//!         int32 size = 2;
//!         Order order = 3;
//!         enum Order { ORDER_UNSPECIFIED = 0; ORDER_ASC = 1; }
//!       }
//!     }
//!     enum Mood { MOOD_UNSPECIFIED = 0; MOOD_HAPPY = 1; }
//!     // Greets people.
//!     service Greeter {
//!       // Says hello.   (CRLF line ends, a second line indented by two)
//!       rpc Hello(HelloRequest) returns (HelloReply) {
//!         option deprecated = true;
//!         option (acme.http) = "GET /v1/hello";   // the custom option, extension 50300 of MethodOptions
//!       }  // Not used: there is a leading comment.
//!       rpc HelloStream(HelloRequest) returns (stream HelloReply);  // Streams | hellos.
//!       rpc Ping(stream HelloRequest) returns (HelloReply);
//!     }
//!
//!     // acme/v1/admin.proto
//!     syntax = "proto3";
//!     // Admin conventions.
//!     package acme.v1;
//!     import "acme/v1/greet.proto";
//!     message Empty {}
//!     message User { string id = 1; Role role = 2; HelloReply.Page page = 3; }
//!     message ListUsersRequest { int32 page_size = 1; }
//!     enum Role { ROLE_UNSPECIFIED = 0; ROLE_ADMIN = 1; }
//!     service Admin {
//!       rpc GetUser(Empty) returns (User);
//!       rpc ListUsers(ListUsersRequest) returns (stream User);
//!     }
//!
//! Every message of greet.proto, the set itself, every field and the SourceCodeInfo of greet.proto also hold a field the decoder does not
//! read (number 99, or a field's json_name), to be kept raw; admin.proto's messages, services and the file itself hold none, so an
//! element without one is decoded too.

const std = @import("std");
const E = @import("encode_test.zig");
const descriptor = @import("descriptor.zig");
const pool = @import("pool.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// The counts of the set above, by hand: messages HelloRequest, HelloReply, HelloReply.Page, Empty, User, ListUsersRequest; fields 3 +
/// 2 + 3 + 0 + 3 + 1; enums Mood, HelloReply.Page.Order, Role, of two values each; services Greeter (Hello, HelloStream, Ping) and Admin
/// (GetUser, ListUsers).
pub const counts: pool.Counts = .{
    .files = 2,
    .messages = 6,
    .fields = 12,
    .extensions = 0,
    .enums = 3,
    .enum_values = 6,
    .services = 2,
    .methods = 5,
};

/// The number of the custom option, and its value on Greeter.Hello.
pub const http_option: u32 = 50300;
pub const http_value = "GET /v1/hello";

pub const string_type = 9;
pub const int32_type = 5;
pub const message_type = 11;
pub const enum_type = 14;
pub const optional_label = 1;
pub const repeated_label = 3;

/// The unknown field every message holds.
pub fn unknown(a: Allocator) ![]u8 {
    return E.int(a, 99, 7);
}

/// A FieldDescriptorProto's body, with its json_name (field 10, which the decoder keeps raw).
pub fn field(a: Allocator, name: []const u8, number: i32, label: i32, ty: i32, type_name: []const u8) ![]u8 {
    return E.cat(a, &.{
        try E.str(a, 1, name),
        try E.int32(a, 3, number),
        try E.int32(a, 4, label),
        try E.int32(a, 5, ty),
        if (type_name.len != 0) try E.str(a, 6, type_name) else "",
        try E.str(a, 10, name),
    });
}

/// An EnumDescriptorProto's body with the values `names`, numbered from 0.
pub fn enumOf(a: Allocator, name: []const u8, names: []const []const u8) ![]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    try parts.append(a, try E.str(a, 1, name));
    for (names, 0..) |v, i| try parts.append(a, try E.msg(a, 2, &.{ try E.str(a, 1, v), try E.int32(a, 2, @intCast(i)), try unknown(a) }));
    try parts.append(a, try unknown(a));
    return E.cat(a, parts.items);
}

/// A MethodDescriptorProto's body.
pub fn method(a: Allocator, name: []const u8, input: []const u8, output: []const u8, extra: []const []const u8) ![]u8 {
    return E.cat(a, &.{ try E.str(a, 1, name), try E.str(a, 2, input), try E.str(a, 3, output), try E.cat(a, extra), try unknown(a) });
}

/// A SourceCodeInfo.Location's body; `path` packed (as compilers write it) or one varint field per element.
pub fn location(a: Allocator, path: []const i32, as_packed: bool, comments: []const []const u8) ![]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    if (as_packed) {
        try parts.append(a, try E.packed32(a, 1, path));
    } else {
        for (path) |p| try parts.append(a, try E.int32(a, 1, p));
    }
    try parts.append(a, try E.packed32(a, 2, &.{ 3, 0, 20 }));
    try parts.appendSlice(a, comments);
    try parts.append(a, try unknown(a));
    return E.cat(a, parts.items);
}

fn greet(a: Allocator) ![]u8 {
    const hello_request = try E.cat(a, &.{
        try E.str(a, 1, "HelloRequest"),
        try E.msg(a, 2, &.{try field(a, "name", 1, optional_label, string_type, "")}),
        try E.msg(a, 2, &.{try field(a, "mood", 2, optional_label, enum_type, ".acme.v1.Mood")}),
        try E.msg(a, 2, &.{try field(a, "tags", 3, repeated_label, string_type, "")}),
        try unknown(a),
    });
    const page = try E.cat(a, &.{
        try E.str(a, 1, "Page"),
        try E.msg(a, 2, &.{try field(a, "number", 1, optional_label, int32_type, "")}),
        try E.msg(a, 2, &.{try field(a, "size", 2, optional_label, int32_type, "")}),
        try E.msg(a, 2, &.{try field(a, "order", 3, optional_label, enum_type, ".acme.v1.HelloReply.Page.Order")}),
        try E.msg(a, 4, &.{try enumOf(a, "Order", &.{ "ORDER_UNSPECIFIED", "ORDER_ASC" })}),
        try unknown(a),
    });
    const hello_reply = try E.cat(a, &.{
        try E.str(a, 1, "HelloReply"),
        try E.msg(a, 2, &.{try field(a, "text", 1, optional_label, string_type, "")}),
        try E.msg(a, 2, &.{try field(a, "page", 2, optional_label, message_type, ".acme.v1.HelloReply.Page")}),
        try E.msg(a, 3, &.{page}),
        try unknown(a),
    });
    const hello_options = try E.msg(a, 4, &.{ try E.int(a, 33, 1), try E.str(a, http_option, http_value) });
    const greeter = try E.cat(a, &.{
        try E.str(a, 1, "Greeter"),
        try E.msg(a, 2, &.{try method(a, "Hello", ".acme.v1.HelloRequest", ".acme.v1.HelloReply", &.{hello_options})}),
        try E.msg(a, 2, &.{try method(a, "HelloStream", ".acme.v1.HelloRequest", ".acme.v1.HelloReply", &.{try E.int(a, 6, 1)})}),
        try E.msg(a, 2, &.{try method(a, "Ping", ".acme.v1.HelloRequest", ".acme.v1.HelloReply", &.{try E.int(a, 5, 1)})}),
        try unknown(a),
    });
    const info = try E.cat(a, &.{
        try E.msg(a, 1, &.{try location(a, &.{12}, true, &.{
            try E.str(a, 3, " Conventions: names are snake_case.\n Times are UTC.\n"),
            try E.str(a, 6, " Licence header.\n"),
        })}),
        try E.msg(a, 1, &.{try location(a, &.{ 4, 0 }, true, &.{try E.str(a, 6, " Not documentation.\n")})}),
        try E.msg(a, 1, &.{try location(a, &.{ 4, 0, 2, 0 }, false, &.{try E.str(a, 3, " The name | to greet.\n")})}),
        try E.msg(a, 1, &.{try location(a, &.{ 6, 0 }, true, &.{try E.str(a, 3, " Greets people.\n")})}),
        try E.msg(a, 1, &.{try location(a, &.{ 6, 0, 2, 0 }, true, &.{
            try E.str(a, 3, " Says hello.\r\n   Indented by two.\r\n\r\n"),
            try E.str(a, 4, " Not used: there is a leading comment.\n"),
        })}),
        try E.msg(a, 1, &.{try location(a, &.{ 6, 0, 2, 1 }, true, &.{try E.str(a, 4, " Streams | hellos.\n")})}),
        try unknown(a),
    });
    return E.cat(a, &.{
        try E.str(a, 1, "acme/v1/greet.proto"),
        try E.str(a, 2, "acme.v1"),
        try E.msg(a, 4, &.{hello_request}),
        try E.msg(a, 4, &.{hello_reply}),
        try E.msg(a, 5, &.{try enumOf(a, "Mood", &.{ "MOOD_UNSPECIFIED", "MOOD_HAPPY" })}),
        try E.msg(a, 6, &.{greeter}),
        try E.msg(a, 9, &.{info}),
        try E.str(a, 12, "proto3"),
        try unknown(a),
    });
}

fn admin(a: Allocator) ![]u8 {
    const user = try E.cat(a, &.{
        try E.str(a, 1, "User"),
        try E.msg(a, 2, &.{try field(a, "id", 1, optional_label, string_type, "")}),
        try E.msg(a, 2, &.{try field(a, "role", 2, optional_label, enum_type, ".acme.v1.Role")}),
        try E.msg(a, 2, &.{try field(a, "page", 3, optional_label, message_type, ".acme.v1.HelloReply.Page")}),
    });
    const list_users = try E.cat(a, &.{
        try E.str(a, 1, "ListUsersRequest"),
        try E.msg(a, 2, &.{try field(a, "page_size", 1, optional_label, int32_type, "")}),
    });
    const service = try E.cat(a, &.{
        try E.str(a, 1, "Admin"),
        try E.msg(a, 2, &.{try method(a, "GetUser", ".acme.v1.Empty", ".acme.v1.User", &.{})}),
        try E.msg(a, 2, &.{try method(a, "ListUsers", ".acme.v1.ListUsersRequest", ".acme.v1.User", &.{try E.int(a, 6, 1)})}),
    });
    return E.cat(a, &.{
        try E.str(a, 1, "acme/v1/admin.proto"),
        try E.str(a, 2, "acme.v1"),
        try E.str(a, 3, "acme/v1/greet.proto"),
        try E.msg(a, 4, &.{try E.str(a, 1, "Empty")}),
        try E.msg(a, 4, &.{user}),
        try E.msg(a, 4, &.{list_users}),
        try E.msg(a, 5, &.{try enumOf(a, "Role", &.{ "ROLE_UNSPECIFIED", "ROLE_ADMIN" })}),
        try E.msg(a, 6, &.{service}),
        try E.msg(a, 9, &.{try E.msg(a, 1, &.{try location(a, &.{2}, true, &.{try E.str(a, 3, " Admin conventions.\n")})})}),
        try E.str(a, 12, "proto3"),
    });
}

/// The bytes of the set: FileDescriptorSet { file: greet.proto, file: admin.proto }, and an unknown field of the set itself.
pub fn bytes(a: Allocator) ![]u8 {
    return E.cat(a, &.{ try E.msg(a, 1, &.{try greet(a)}), try E.msg(a, 1, &.{try admin(a)}), try unknown(a) });
}

test "set_counts_equal_hand_written_table" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const set = try descriptor.decodeSet(a, try bytes(a));
    var diag: pool.Diagnostic = .{};
    const p = try pool.build(a, set, &diag);
    try t.expectEqual(counts, p.counts());
    try t.expectEqualStrings("", diag.message);
}
