//! Names (resolve.zig and interp.zig): module globals, function locals, the builtins; a name read before its assignment ran; a name that
//! is nowhere, with the closest visible name suggested as starlark-rust suggests it.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const eval = kit.eval;

test "a global or a local read before it is assigned fails at run time, naming it" {
    try kit.expectError("print(x)\nx = 1", "global variable x referenced before assignment");
    try kit.expectError("def f():\n    print(y)\n    y = 1\nf()", "local variable y referenced before assignment");
    try kit.expectError("def f():\n    if False:\n        z = 1\n    return z\nf()", "local variable z referenced before assignment");
}

test "an assignment anywhere in a function makes the name local to all of it; a global shadows a builtin everywhere" {
    try kit.expectRuns(
        \\x = "global"
        \\def f():
        \\    return x
        \\assert_eq(f(), "global")
        \\def g():
        \\    for x in [1]:
        \\        pass
        \\    return x
        \\assert_eq(g(), 1)
        \\def h(len):
        \\    return len
        \\assert_eq(h(3), 3)
        \\def k():
        \\    x = 1
        \\    x += 1
        \\    return x
        \\assert_eq(k(), 2)
    );
    try kit.expectError("def f():\n    return len\nf()\nlen = 1", "global variable len referenced before assignment");
}

test "a name that is nowhere fails before the module runs, with the closest name when one is near enough" {
    try kit.expectError("print('ran')\nundefined_name", "Variable `undefined_name` not found");
    try kit.expectError("lenn([])", "Variable `lenn` not found, did you mean `len`?");
    try kit.expectError("def f(value):\n    return valeu", "Variable `valeu` not found, did you mean `value`?");
    try kit.expectError("alpha = 1\nalpah", "Variable `alpah` not found, did you mean `alpha`?");
    try kit.expectError("ab = 1\nxy", "Variable `xy` not found");
    try kit.expectError("ab = 1\nac", "Variable `ac` not found, did you mean `ab`?");
    try kit.expectError("[q for qq in []]", "Variable `q` not found, did you mean `qq`?");
}

test "a module that fails to resolve runs none of its statements" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try kit.run(arena.allocator(), "print('ran')\nmissing", .{});
    try t.expectEqualStrings("", r.out);
    try t.expectEqual(@as(u64, 0), r.steps);
}

test "didYouMean and levenshtein: distances in characters, the first nearest wins, none past the limit" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(@as(usize, 0), try eval.resolve.levenshtein(a, "", ""));
    try t.expectEqual(@as(usize, 3), try eval.resolve.levenshtein(a, "abc", ""));
    try t.expectEqual(@as(usize, 3), try eval.resolve.levenshtein(a, "kitten", "sitting"));
    try t.expectEqual(@as(usize, 1), try eval.resolve.levenshtein(a, "é", "e"));
    try t.expectEqual(@as(?[]const u8, null), try eval.resolve.didYouMean(a, "", &.{"a"}));
    try t.expectEqualStrings("ab", (try eval.resolve.didYouMean(a, "abc", &.{ "xyz", "ab", "abd" })).?);
    try t.expectEqual(@as(?[]const u8, null), try eval.resolve.didYouMean(a, "abcdef", &.{"uvwxyz"}));
    try t.expectEqual(@as(?[]const u8, null), try eval.resolve.didYouMean(a, "ab", &.{"cd"}));
}

test "Predeclared.find: a binary search of the sorted names" {
    const p = eval.builtins.universe;
    try t.expectEqual(@as(?u32, 0), p.find("False"));
    try t.expectEqual(@as(?u32, @intCast(p.names.len - 1)), p.find("typing"));
    try t.expectEqual(@as(?u32, null), p.find("A"));
    try t.expectEqual(@as(?u32, null), p.find("zzz"));
    try t.expectEqual(@as(?u32, null), p.find("lem"));
}
