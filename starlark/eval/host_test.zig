//! A value of a type the host defines (value.zig, `Host`): its type name and `repr` are its kind's, it is true, equal only to itself, not
//! hashable (starlark-rust's `Value of type ... is not hashable`), has no attribute and no ordering, and a module holding it freezes and
//! is loaded as any other.

const std = @import("std");
const kit = @import("testkit.zig");
const eval = kit.eval;
const Value = eval.value.Value;
const Writer = std.Io.Writer;

const Thing = struct { label: []const u8 };

fn writeThing(ptr: *const anyopaque, w: *Writer) Writer.Error!void {
    const thing: *const Thing = @ptrCast(@alignCast(ptr));
    try w.print("thing({s})", .{thing.label});
}

const kind: eval.value.HostKind = .{ .name = "Thing", .repr = writeThing };
const one: Thing = .{ .label = "one" };
const two: Thing = .{ .label = "two" };

/// `a` and `b`: two values of the host's type.
const extra: eval.resolve.Predeclared = .{
    .names = &.{ "a", "b" },
    .values = &.{ .{ .host = .{ .kind = &kind, .ptr = &one } }, .{ .host = .{ .kind = &kind, .ptr = &two } } },
};

fn runs(src: []const u8) !void {
    try kit.expectRunsWith(src, .{ .extra = extra });
}

fn refused(src: []const u8, message: []const u8) !void {
    try kit.expectErrorWith(src, message, .{ .extra = extra });
}

test "a host value's type, repr and str are its kind's, and it is true" {
    try runs(
        \\assert_eq(type(a), "Thing")
        \\assert_eq(repr(a), "thing(one)")
        \\assert_eq(str(b), "thing(two)")
        \\assert_eq(repr([a, (b,)]), "[thing(one), (thing(two),)]")
        \\assert_eq(bool(a), True)
        \\assert_eq("x" if a else "y", "x")
    );
}

test "a host value is equal only to itself" {
    try runs(
        \\assert_eq(a == a, True)
        \\assert_eq(a == b, False)
        \\assert_eq(a != b, True)
        \\assert_eq(a == "thing(one)", False)
        \\assert_eq([a, b] == [a, b], True)
        \\assert_eq(a in [b, a], True)
    );
}

test "a host value is not hashable, alone or in a tuple" {
    try refused("{a: 1}", "Value of type `Thing` is not hashable");
    try refused("set([(1, b)])", "Value of type `Thing` is not hashable");
}

test "a host value has no attribute and no ordering" {
    try refused("a.label", "Object of type `Thing` has no attribute `label`");
    try runs(
        \\assert_eq(dir(a), [])
        \\assert_eq(hasattr(a, "label"), False)
        \\assert_eq(getattr(a, "label", 3), 3)
    );
    try refused("a < b", "Thing < Thing not implemented");
}

test "a module holding a host value freezes, and a loader gets the same value" {
    try kit.expectRunsWith(
        \\load("lib.star", "held")
        \\assert_eq(held, [a])
        \\assert_eq(held[0] == a, True)
    , .{ .extra = extra, .modules = &.{.{ "lib.star", "held = [a]" }} });
}

/// A value of a host type that is callable and takes the name of each global it is assigned to: calling it gives that name (`None`
/// until a global names it), and `set_symbol(name, value)` sets a symbol of the module it is called in (module.zig, `setSymbol`).
const Named = struct { name: ?[]const u8 = null };

fn writeNamed(_: *const anyopaque, w: *Writer) Writer.Error!void {
    try w.writeAll("named");
}

fn callNamed(ev: *eval.interp.Eval, ptr: *const anyopaque, args: eval.value.Args) eval.interp.Error!Value {
    try args.count(ev, "named", 0, 0);
    const n: *const Named = @ptrCast(@alignCast(ptr));
    return if (n.name) |s| .{ .string = s } else .none;
}

fn exportNamed(ptr: *const anyopaque, name: []const u8) void {
    const n: *Named = @ptrCast(@alignCast(@constCast(ptr)));
    n.name = name;
}

const named_kind: eval.value.HostKind = .{ .name = "Named", .repr = writeNamed, .call = callNamed, .export_as = exportNamed };

fn newNamed(ev: *eval.interp.Eval, _: ?Value, args: eval.value.Args) eval.interp.Error!Value {
    try args.count(ev, "new_named", 0, 0);
    const n = try ev.arena.create(Named);
    n.* = .{};
    return .{ .host = .{ .kind = &named_kind, .ptr = n } };
}

fn setSymbol(ev: *eval.interp.Eval, _: ?Value, args: eval.value.Args) eval.interp.Error!Value {
    try args.count(ev, "set_symbol", 2, 2);
    try ev.module.setSymbol(args.positional[0].string, args.positional[1]);
    return .none;
}

const b_new_named: eval.value.Builtin = .{ .name = "new_named", .call = newNamed };
const b_set_symbol: eval.value.Builtin = .{ .name = "set_symbol", .call = setSymbol };

const hooks: eval.resolve.Predeclared = .{
    .names = &.{ "a", "new_named", "set_symbol" },
    .values = &.{ .{ .host = .{ .kind = &kind, .ptr = &one } }, .{ .builtin = &b_new_named }, .{ .builtin = &b_set_symbol } },
};

test "a host value whose kind calls is called as a builtin is, and one whose kind does not is refused" {
    try kit.expectRunsWith(
        \\n = new_named()
        \\assert_eq(n(), "n")
        \\assert_eq(type(n), "Named")
    , .{ .extra = hooks });
    try kit.expectErrorWith("a()", "invalid call of non-function (Thing)", .{ .extra = hooks });
    try kit.expectErrorWith("n = new_named()\nn(1)", "named: got 1 arguments, want at most 0", .{ .extra = hooks });
}

test "a host value is told the name of each global it is assigned to, and of no local" {
    try kit.expectRunsWith(
        \\def make():
        \\    local = new_named()
        \\    return local
        \\held = [make()]
        \\assert_eq(held[0](), None)
        \\first = held[0]
        \\assert_eq(first(), "first")
        \\second = first
        \\assert_eq(first(), "second")
    , .{ .extra = hooks });
}

test "a symbol a builtin sets is loaded as a global is, and a later set of the name wins" {
    try kit.expectRunsWith(
        \\load("lib.star", "x", "y")
        \\assert_eq(x, 2)
        \\assert_eq(y, [3])
    , .{ .extra = hooks, .modules = &.{.{ "lib.star", "set_symbol(\"x\", 1)\nset_symbol(\"y\", [3])\nset_symbol(\"x\", 2)" }} });
    try kit.expectErrorWith("load(\"lib.star\", \"z\")", "load: name z not found in module lib.star (did you mean x?)", .{ .extra = hooks, .modules = &.{.{ "lib.star", "set_symbol(\"x\", 1)" }} });
}

test "a symbol a builtin sets is frozen with its module" {
    try kit.expectErrorWith(
        \\load("lib.star", "y")
        \\y.append(1)
    , "cannot append to frozen list", .{ .extra = hooks, .modules = &.{.{ "lib.star", "set_symbol(\"y\", [3])" }} });
}

test "a file the loader names at another place is one module, evaluated once, whichever place the load named" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const places: []const [2][]const u8 = &.{.{ "o//lib.star", "c//lib.star" }};
    const r = try kit.run(arena.allocator(),
        \\load("@o//lib.star", x = "x")
        \\load("@c//lib.star", y = "x")
        \\assert_eq(x, y)
    , .{ .places = places, .modules = &.{.{ "c//lib.star", "x = []\nprint(\"evaluated\")" }} });
    try std.testing.expectEqual(@as(?kit.eval.interp.Error, null), r.err);
    try std.testing.expectEqualStrings("evaluated\n", r.out);
    // The second load names the module's own place: the session has it, and the loader is not asked again.
    try std.testing.expectEqual(@as(usize, 1), r.read.len);
    try std.testing.expectEqualStrings("o//lib.star", r.read[0]);
}

test "a load of a module under another place while it is evaluated is a cycle, written with the loader's place" {
    try kit.expectErrorWith("load(\"@c//lib.star\", \"x\")", "load cycle: c//lib.star -> c//lib.star", .{
        .places = &.{.{ "o//lib.star", "c//lib.star" }},
        .modules = &.{.{ "c//lib.star", "load(\"@o//lib.star\", \"y\")\nx = 1" }},
    });
}
