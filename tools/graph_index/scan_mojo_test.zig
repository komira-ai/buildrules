//! The Mojo scanner (scan_mojo.zig): declarations that start in column 0, their kind, a name starting with `_` being private, and what is not
//! a declaration (indented ones, strings, comments, `comptime if`).

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const scan = @import("scan.zig");

fn found(c: *kit.Case, text: []const u8, positions: bool) ![]const u8 {
    return kit.showDefs(c, try scan.scan(c.a(), .mojo, "pkg/lib.mojo", text), positions);
}

test "functions, types and aliases at column 0" {
    var c = kit.Case.init();
    defer c.deinit();
    const text =
        \\from memory import UnsafePointer
        \\alias Count = 3
        \\alias Typed: Int = 4
        \\alias Param[T: AnyType] = List[T]
        \\comptime Limit = 10
        \\comptime if True:
        \\    pass
        \\comptime assert True
        \\comptime for i in range(2):
        \\    pass
        \\fn top(x: Int) -> Int:
        \\    return x
        \\def py(x):
        \\    return x
        \\fn _private() -> None:
        \\    pass
        \\struct Foo[T: AnyType](Copyable):
        \\    var x: Int
        \\    fn method(self):
        \\        pass
        \\    alias Inner = 1
        \\trait Bar:
        \\    fn m(self): ...
        \\@value
        \\struct _Hidden:
        \\    pass
        \\"""docstring
        \\fn not_a_def()
        \\"""
        \\# fn commented()
        \\x = foo(
        \\fn)
        \\fn
        \\late
        \\alias Last
    ;
    try t.expectEqualStrings(
        \\Count term pub
        \\Typed term pub
        \\Param term pub
        \\Limit term pub
        \\top fn pub
        \\py fn pub
        \\_private fn priv
        \\Foo type pub
        \\Bar type pub
        \\_Hidden type priv
        \\
    , try found(&c, text, false));
}

test "the position of a name is its line and byte column" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("f fn pub 0:3\nT type pub 2:7\nN term pub 4:6\n", try found(&c, "fn f():\n    pass\nstruct T:\n    pass\nalias N = 1", true));
}

test "tokens that do not make a declaration are not definitions" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("", try found(&c, "", false));
    try t.expectEqualStrings("", try found(&c, "fn", false));
    try t.expectEqualStrings("", try found(&c, "fn 1", false));
    try t.expectEqualStrings("", try found(&c, "alias X", false));
    try t.expectEqualStrings("", try found(&c, "alias X x", false));
    try t.expectEqualStrings("", try found(&c, "  fn indented():", false));
}

test "a failed allocation ends the scan as out of memory" {
    var c = kit.Case.init();
    defer c.deinit();
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = index, .resize_fail_index = 0 });
        if (scan.scan(failing.allocator(), .mojo, "f.mojo", "fn a():\n    pass\nalias B = 1\n")) |defs| {
            try t.expect(!failing.has_induced_failure);
            try t.expectEqual(@as(usize, 2), defs.len);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
        if (index > 100) return error.NeverSucceeded;
    }
    try t.expect(index > 0);
}
