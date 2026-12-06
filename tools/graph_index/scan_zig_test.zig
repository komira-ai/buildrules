//! The Zig scanner (scan_zig.zig): which top-level declarations are definitions, their kind, whether they are public, and where the name is.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const scan = @import("scan.zig");

fn found(c: *kit.Case, text: []const u8, positions: bool) ![]const u8 {
    return kit.showDefs(c, try scan.scan(c.a(), .zig, "m/f.zig", text), positions);
}

test "functions, types and terms at the top level, public with pub" {
    var c = kit.Case.init();
    defer c.deinit();
    const text =
        \\//! doc
        \\const std = @import("std");
        \\pub const Foo = struct {
        \\    pub fn method() void {}
        \\    x: u8,
        \\};
        \\pub fn main() !void {
        \\    const inner = 1;
        \\    _ = inner;
        \\}
        \\fn helper() void {}
        \\pub inline fn fast() void {}
        \\pub extern "c" fn puts(s: [*:0]const u8) c_int;
        \\extern fn raw() void; export fn exported() void {}
        \\pub export fn both() void {}
        \\pub var counter: u32 = 0;
        \\var hidden = 1;
        \\threadlocal var tl: u8 = 0;
        \\pub const Mode = enum(u8) { a, b };
        \\const Packed = packed struct(u8) { a: u8 };
        \\pub const Ext = extern struct { a: u8 };
        \\const Un = union { a: u8 };
        \\const Op = opaque {};
        \\pub const Alias = Foo;
        \\const _ = 1;
        \\pub const @"quoted name" = 3;
        \\test "t" { _ = 1; }
        \\comptime { _ = 1; }
        \\pub const Fn = fn () void;
        \\const typed: u32 = 5;
        \\const y: struct { a: u8 = 1 } = .{ .a = 2 };
        \\const S2 = struct { a: u8 };
    ;
    try t.expectEqualStrings(
        \\std term priv
        \\Foo type pub
        \\main fn pub
        \\helper fn priv
        \\fast fn pub
        \\puts fn pub
        \\raw fn priv
        \\exported fn priv
        \\both fn pub
        \\counter term pub
        \\hidden term priv
        \\tl term priv
        \\Mode type pub
        \\Packed type priv
        \\Ext type pub
        \\Un type priv
        \\Op type priv
        \\Alias term pub
        \\Fn term pub
        \\typed term priv
        \\y term priv
        \\S2 type priv
        \\
    , try found(&c, text, false));
}

test "the position of a name is its line and byte column" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("main fn pub 0:7\nx term priv 1:7\n", try found(&c, "pub fn main() void {}\nconst  x = 1;", true));
    try t.expectEqualStrings("\xc3\xa9 fn priv 0:3\n", try found(&c, "fn \xc3\xa9() void {}", true));
}

test "a declaration inside a body, braces in strings and comments, and multi-line strings change nothing" {
    var c = kit.Case.init();
    defer c.deinit();
    const text =
        \\fn a() void {
        \\    const s = "}";
        \\    // }
        \\    const c = '}';
        \\    const m =
        \\        \\ }
        \\    ;
        \\}
        \\fn b() void {}
        \\} fn q() void {}
    ;
    try t.expectEqualStrings("a fn priv\nb fn priv\nq fn priv\n", try found(&c, text, false));
}

test "tokens that do not start a declaration are not definitions" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("", try found(&c, "", false));
    try t.expectEqualStrings("", try found(&c, "pub", false));
    try t.expectEqualStrings("", try found(&c, "pub fn", false));
    try t.expectEqualStrings("", try found(&c, "fn 1", false));
    try t.expectEqualStrings("", try found(&c, "extern \"c\"", false));
    try t.expectEqualStrings("", try found(&c, "usingnamespace foo;", false));
    try t.expectEqualStrings("", try found(&c, "x = fn f() void {};", false));
    try t.expectEqualStrings("a term priv\n", try found(&c, "const a", false));
    try t.expectEqualStrings("a term priv\n", try found(&c, "const a;", false));
    try t.expectEqualStrings("a term priv\n", try found(&c, "const a = packed", false));
    try t.expectEqualStrings("a term priv\n", try found(&c, "const a = ", false));
    try t.expectEqualStrings("a term priv\nb term priv\n", try found(&c, "const a = x == y; const b = 1;", false));
}

test "a failed allocation ends the scan as out of memory" {
    var c = kit.Case.init();
    defer c.deinit();
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = index, .resize_fail_index = 0 });
        if (scan.scan(failing.allocator(), .zig, "f.zig", "pub fn a() void {}\nconst b = 1;")) |defs| {
            try t.expect(!failing.has_induced_failure);
            try t.expectEqual(@as(usize, 2), defs.len);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
        if (index > 100) return error.NeverSucceeded;
    }
    try t.expect(index > 0);
}
