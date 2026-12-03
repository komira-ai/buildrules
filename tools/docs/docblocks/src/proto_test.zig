//! proto.zig: the methods of a .proto, past comments, strings and nested braces, and none where a name only looks like one.

const std = @import("std");
const proto = @import("proto.zig");
const t = std.testing;

fn expectMethods(text: []const u8, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try proto.methods(arena.allocator(), text);
    errdefer for (got) |g| std.debug.print("got {s}\n", .{g});
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "each rpc of each service, in the order declared, as Service/Method" {
    try expectMethods(
        \\syntax = "proto3";
        \\package hostkeeper.operator.v1;
        \\// service Commented { rpc Line(A) returns (B); }
        \\/* service Block { rpc Block(A) returns (B); } */
        \\service Releases {
        \\  option (x) = "service Fake { rpc InString }";
        \\  option (y) = 'rpc \' Quoted';
        \\  rpc Converge(ConvergeRequest) returns (ConvergeResponse) {
        \\    option idempotency_level = IDEMPOTENT;
        \\  }
        \\  rpc List(ListRequest) returns (stream ListResponse);
        \\}
        \\message rpc { string service = 1; }
        \\service Hosts { rpc Get(GetRequest) returns (Host); }
    , &.{ "Releases/Converge", "Releases/List", "Hosts/Get" });
}

test "an rpc outside a service, or nested deeper than the service's braces, is no method" {
    try expectMethods("rpc Loose(A) returns (B);", &.{});
    try expectMethods("service S { message M { rpc Deep(A) returns (B); } }", &.{});
    // `service` with no name before its brace opens no service.
    try expectMethods("service { rpc Nameless(A) returns (B); }", &.{});
    // A stray close brace at the top does not take the depth below zero.
    try expectMethods("} service S { rpc Ok(A) returns (B); }", &.{"S/Ok"});
}

test "a file cut short: an open comment, string or service yields what was found before it" {
    try expectMethods("service S { rpc A(X) returns (Y); /* rpc B", &.{"S/A"});
    try expectMethods("service S { rpc A(X) returns (Y); \"rpc B", &.{"S/A"});
    try expectMethods("service S { rpc A(X) returns (Y); // rpc B", &.{"S/A"});
    try expectMethods("service S { rpc", &.{});
    try expectMethods("", &.{});
}

test "every allocation that fails is returned as OutOfMemory" {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (proto.methods(failing.allocator(), "service S { rpc A(X) returns (Y); rpc B(X) returns (Y); }")) |got| {
            try t.expectEqual(@as(usize, 2), got.len);
            return;
        } else |e| {
            try t.expectEqual(error.OutOfMemory, e);
        }
    }
}
