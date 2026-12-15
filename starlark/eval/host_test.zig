//! A value of a type the host defines (value.zig, `Host`): its type name and `repr` are its kind's, it is true, equal only to itself, not
//! hashable (starlark-rust's `Value of type ... is not hashable`), has no attribute and no ordering, and a module holding it freezes and
//! is loaded as any other. A kind with `add` takes part in `+` (the left value's kind first, then the right one's) and in a list's `+=`
//! (the right value's kind first, the list left as it is); a kind with `freeze` freezes what its values hold. A kind with `attr`, `index`,
//! `hashable` or `as_type` has attributes, is indexed, is a key by its identity, or names a type in an annotation. A host calls a module's
//! function once the session's evaluation ended (module.zig, `Session.call`).

const std = @import("std");
const kit = @import("testkit.zig");
const eval = kit.eval;
const Value = eval.value.Value;
const Writer = std.Io.Writer;

const Thing = struct { label: []const u8 };

fn writeThing(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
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

fn writeNamed(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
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

/// A box: a host value holding one value, which its `repr` writes nested and freezing freezes. `box(v)` makes one, `unbox(b)` gives the
/// value back. Its `+` is `("sum", lhs, rhs)`, whichever side the box is on, for any other value; a `Shy` value adds nothing.
const Box = struct { held: Value };

fn writeBox(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const b: *const Box = @ptrCast(@alignCast(ptr));
    try w.writeAll("box(");
    try eval.value.writeRepr(w, b.held, depth + 1);
    try w.writeByte(')');
}

fn addBox(ev: *eval.interp.Eval, lhs: Value, rhs: Value) eval.interp.Error!?Value {
    const sum = try ev.arena.alloc(Value, 3);
    sum[0] = .{ .string = "sum" };
    sum[1] = lhs;
    sum[2] = rhs;
    return .{ .tuple = sum };
}

fn freezeBox(ptr: *const anyopaque) void {
    const b: *const Box = @ptrCast(@alignCast(ptr));
    eval.value.freeze(b.held);
}

fn addNothing(_: *eval.interp.Eval, _: Value, _: Value) eval.interp.Error!?Value {
    return null;
}

const box_kind: eval.value.HostKind = .{ .name = "Box", .repr = writeBox, .add = addBox, .freeze = freezeBox };
const shy_kind: eval.value.HostKind = .{ .name = "Shy", .repr = writeThing, .add = addNothing };
const shy: Thing = .{ .label = "shy" };

fn boxFn(ev: *eval.interp.Eval, _: ?Value, args: eval.value.Args) eval.interp.Error!Value {
    try args.count(ev, "box", 1, 1);
    const b = try ev.arena.create(Box);
    b.* = .{ .held = args.positional[0] };
    return .{ .host = .{ .kind = &box_kind, .ptr = b } };
}

fn unboxFn(ev: *eval.interp.Eval, _: ?Value, args: eval.value.Args) eval.interp.Error!Value {
    try args.count(ev, "unbox", 1, 1);
    const v = args.positional[0];
    if (v != .host or v.host.kind != &box_kind) return ev.fail("unbox: not a box", &.{});
    const b: *const Box = @ptrCast(@alignCast(v.host.ptr));
    return b.held;
}

const b_box: eval.value.Builtin = .{ .name = "box", .call = boxFn };
const b_unbox: eval.value.Builtin = .{ .name = "unbox", .call = unboxFn };

/// `a` (a host value with no `+`), `box`, `shy` (a host value whose `+` adds nothing) and `unbox`.
const boxes: eval.resolve.Predeclared = .{
    .names = &.{ "a", "box", "shy", "unbox" },
    .values = &.{
        .{ .host = .{ .kind = &kind, .ptr = &one } },
        .{ .builtin = &b_box },
        .{ .host = .{ .kind = &shy_kind, .ptr = &shy } },
        .{ .builtin = &b_unbox },
    },
};

fn boxRuns(src: []const u8) !void {
    try kit.expectRunsWith(src, .{ .extra = boxes });
}

fn boxRefused(src: []const u8, message: []const u8) !void {
    try kit.expectErrorWith(src, message, .{ .extra = boxes });
}

test "a host value's repr writes what it holds one level deeper, so nesting past the limit is written ..." {
    try boxRuns(
        \\assert_eq(repr(box([1, "a"])), 'box([1, "a"])')
        \\assert_eq(str(box(box(None))), "box(box(None))")
    );
    // 1001 boxes, one in another: the 1000 outermost are written, and what the innermost of them holds is `...`. Not swept: the sweep
    // of the 1001 boxes would repeat the program once for each of its allocations.
    try kit.expectRunsWith(
        \\def deep(n):
        \\    v = None
        \\    for _ in range(n):
        \\        v = box(v)
        \\    return v
        \\assert_eq(repr(deep(1001)), "box(" * 1000 + "..." + ")" * 1000)
    , .{ .extra = boxes, .sweep = false });
}

test "a host kind's + adds it to any value on either side, the left value's kind asked first" {
    try boxRuns(
        \\p = box(1)
        \\assert_eq(p + 1, ("sum", p, 1))
        \\assert_eq(1 + p, ("sum", 1, p))
        \\assert_eq("s" + p, ("sum", "s", p))
        \\assert_eq([1] + p, ("sum", [1], p))
        \\assert_eq((1,) + p, ("sum", (1,), p))
        \\assert_eq({} + p, ("sum", {}, p))
        \\assert_eq(set([1]) + p, ("sum", set([1]), p))
        \\assert_eq(1.5 + p, ("sum", 1.5, p))
        \\assert_eq(p + p, ("sum", p, p))
        \\assert_eq(a + p, ("sum", a, p))
        \\assert_eq(p + a, ("sum", p, a))
        \\assert_eq(shy + p, ("sum", shy, p))
        \\assert_eq(p + shy, ("sum", p, shy))
    );
}

test "a host value with no + or a + that adds nothing is refused with the evaluator's message" {
    try boxRefused("a + 1", "unknown binary op: Thing + int");
    try boxRefused("1 + a", "unknown binary op: int + Thing");
    try boxRefused("shy + 1", "unknown binary op: Shy + int");
    try boxRefused("[] + shy", "unknown binary op: list + Shy");
    try boxRefused("shy + shy", "unknown binary op: Shy + Shy");
    try boxRefused("box(1) - 1", "unknown binary op: Box - int");
    try boxRefused("1 * box(1)", "unknown binary op: int * Box");
}

test "a list's += asks the host value on the right first, and its sum leaves the list as it is" {
    try boxRuns(
        \\x = [1]
        \\y = x
        \\p = box(2)
        \\x += p
        \\assert_eq(x, ("sum", [1], p))
        \\assert_eq(y, [1])
        \\n = 1
        \\n += p
        \\assert_eq(n, ("sum", 1, p))
        \\b = box(3)
        \\s = b
        \\s += [4]
        \\assert_eq(s, ("sum", b, [4]))
    );
    try boxRefused("x = [1]\nx += shy", "+=: got Shy, want iterable");
    try boxRefused("x = [1]\nx += a", "+=: got Thing, want iterable");
}

test "freezing a host value freezes what it holds, so a module that loads it cannot change it" {
    try kit.expectErrorWith(
        \\load("lib.star", "held")
        \\unbox(held).append(2)
    , "cannot append to frozen list", .{ .extra = boxes, .modules = &.{.{ "lib.star", "held = box([1])" }} });
    try kit.expectRunsWith(
        \\load("lib.star", "held", "plain")
        \\assert_eq(unbox(held), [1])
        \\assert_eq(plain, a)
    , .{ .extra = boxes, .modules = &.{.{ "lib.star", "held = box([1])\nplain = a" }} });
}

/// A key: a host value that has an attribute (`name`), is indexed (`k[i]` is `(name, i)`), is hashable by its identity, and names a type
/// in an annotation (`Key`, matched by every key); `nameless`, of the same kind, names none.
const Key = struct { name: []const u8 };

fn writeKey(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const k: *const Key = @ptrCast(@alignCast(ptr));
    try w.print("key({s})", .{k.name});
}

fn keyAttr(_: *eval.interp.Eval, ptr: *const anyopaque, name: []const u8) eval.interp.Error!?Value {
    const k: *const Key = @ptrCast(@alignCast(ptr));
    if (!std.mem.eql(u8, name, "name")) return null;
    return .{ .string = k.name };
}

fn keyIndex(ev: *eval.interp.Eval, ptr: *const anyopaque, index: Value) eval.interp.Error!Value {
    const k: *const Key = @ptrCast(@alignCast(ptr));
    if (index != .int) return ev.fail("a key is indexed by an int", &.{});
    const pair = try ev.arena.alloc(Value, 2);
    pair[0] = .{ .string = k.name };
    pair[1] = index;
    return .{ .tuple = pair };
}

fn isKey(_: u64, v: Value) bool {
    return v == .host and v.host.kind == &key_kind;
}

const key_custom: eval.types.Custom = .{ .name = "Key", .id = 7, .matches = isKey };
const key_type: eval.types.Type = .{ .custom = &key_custom };

fn keyType(ptr: *const anyopaque) ?*const eval.types.Type {
    return if (ptr == @as(*const anyopaque, &nameless)) null else &key_type;
}

const key_kind: eval.value.HostKind = .{
    .name = "Key",
    .repr = writeKey,
    .attr = keyAttr,
    .attr_names = &.{"name"},
    .index = keyIndex,
    .hashable = true,
    .as_type = keyType,
};
const key_one: Key = .{ .name = "one" };
const key_two: Key = .{ .name = "two" };
const nameless: Key = .{ .name = "nameless" };

/// `a` (a host value of no hook), `k` and `j` (two keys) and `nameless`.
const keys: eval.resolve.Predeclared = .{
    .names = &.{ "a", "j", "k", "nameless" },
    .values = &.{
        .{ .host = .{ .kind = &kind, .ptr = &one } },
        .{ .host = .{ .kind = &key_kind, .ptr = &key_two } },
        .{ .host = .{ .kind = &key_kind, .ptr = &key_one } },
        .{ .host = .{ .kind = &key_kind, .ptr = &nameless } },
    },
};

test "a host kind with attr answers attribute reads, getattr, hasattr and dir, and an attribute it lacks is no attribute" {
    try kit.expectRunsWith(
        \\assert_eq(k.name, "one")
        \\assert_eq(getattr(j, "name"), "two")
        \\assert_eq(hasattr(k, "name"), True)
        \\assert_eq(hasattr(k, "label"), False)
        \\assert_eq(getattr(k, "label", 3), 3)
        \\assert_eq(dir(k), ["name"])
    , .{ .extra = keys });
}

test "a host kind with index answers v[i], its refusal its own; a kind without index is refused as the evaluator refuses" {
    try kit.expectRunsWith(
        \\assert_eq(k[2], ("one", 2))
        \\assert_eq(j[-1], ("two", -1))
    , .{ .extra = keys });
    try kit.expectErrorWith("k[\"x\"]", "a key is indexed by an int", .{ .extra = keys });
    try kit.expectErrorWith("a[0]", "unhandled index operation Thing[int]", .{ .extra = keys });
}

test "a hashable host value is a key of a dict and an element of a set, found again by its identity" {
    try kit.expectRunsWith(
        \\d = {k: 1, j: 2}
        \\assert_eq(d[k], 1)
        \\assert_eq(d[j], 2)
        \\assert_eq(k in d, True)
        \\assert_eq(nameless in d, False)
        \\assert_eq(len(set([k, j, k])), 2)
        \\assert_fails(lambda: hash(k), "hash: for parameter a: got Key, want string")
        \\assert_eq({(k, 1): "pair"}[(k, 1)], "pair")
        \\d[nameless] = 3
        \\assert_eq(sorted(d.values()), [1, 2, 3])
    , .{ .extra = keys });
    // A kind that is not hashable still is not.
    try kit.expectErrorWith("{a: 1}", "Value of type `Thing` is not hashable", .{ .extra = keys });
}

test "a host value whose kind names a type is an annotation; one whose kind names none, or a kind with no type, is refused" {
    try kit.expectRunsWith(
        \\def f(x: k) -> k:
        \\    return x
        \\assert_eq(f(j), j)
        \\assert_fails(lambda: f(1), "Value `1` of type `int` does not match the type annotation `Key` for argument `x`")
        \\def g(x: k | None = None):
        \\    return x
        \\assert_eq(g(), None)
    , .{ .extra = keys });
    try kit.expectErrorWith("def f(x: nameless):\n    pass", "Type `key(nameless)` is not a valid type annotation", .{ .extra = keys });
    try kit.expectErrorWith("def f(x: a):\n    pass", "Type `thing(one)` is not a valid type annotation", .{ .extra = keys });
}

/// A dict `{"k": 1}` made through `Session.host`.
fn made(s: *eval.module.Session, m: *eval.module.Module) eval.interp.Error!Value {
    const ev = try s.host(m);
    const d = ev.arena.create(eval.value.Dict) catch return ev.oom();
    d.* = .{};
    try d.put(ev, .{ .string = "k" }, Value.of(1));
    return .{ .dict = d };
}

test "Session.call: a host calls a module's function after the evaluation ended; what it makes is new, and its failure is the session's" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lib =
        \\held = [1]
        \\def pair(x, y = 2):
        \\    return [x, y, held]
        \\def boom(why):
        \\    fail(why)
    ;
    var k: usize = 0;
    // Once with nothing refused, then with each allocation of the calls refused in turn, until a run refuses none.
    while (true) : (k += 1) {
        var s: eval.module.Session = undefined;
        s.init(std.testing.allocator, .{ .kinds = kit.bzlKinds(try kit.predeclared(a, .{ .names = &.{}, .values = &.{} })) });
        defer s.deinit();
        const m = try s.run(.{ .path = "lib.star", .text = lib });
        s.budget.fail_after = k;
        const got = s.call(m, m.symbol("pair").exported, .{ .positional = &.{Value.of(1)} }) catch |e| {
            try std.testing.expectEqual(error.OutOfMemory, e);
            continue;
        };
        // The list the call made is new and can change; what it holds of the frozen module cannot.
        try std.testing.expect(!got.list.frozen);
        try std.testing.expectEqual(@as(usize, 3), got.list.items.items.len);
        try std.testing.expect(got.list.items.items[2].list.frozen);
        if (s.budget.exhausted) continue;
        const failed = s.call(m, m.symbol("boom").exported, .{ .positional = &.{.{ .string = "no" }} });
        if (s.budget.exhausted) continue;
        try std.testing.expectError(error.Starlark, failed);
        try std.testing.expectEqualStrings("fail: no", s.failure().message);
        var out: std.Io.Writer.Allocating = .init(a);
        try s.render(&out.writer, error.Starlark);
        try std.testing.expect(std.mem.indexOf(u8, out.written(), "lib.star:5") != null);
        // A builtin is called too, from the module named.
        const n = s.call(m, eval.builtins.universe.values[eval.builtins.universe.find("len").?], .{ .positional = &.{got} });
        if (s.budget.exhausted) continue;
        try std.testing.expectEqual(@as(i64, 3), eval.int.toI64((try n).int).?);
        // A value the host makes through `host` is an argument as any other.
        const d = made(&s, m) catch |e| {
            try std.testing.expectEqual(error.OutOfMemory, e);
            continue;
        };
        const keyed = s.call(m, m.symbol("pair").exported, .{ .positional = &.{d}, .named = &.{.{ .name = "y", .value = d }} });
        if (s.budget.exhausted) continue;
        const items = (try keyed).list.items.items;
        try std.testing.expectEqual(@as(usize, 1), items[1].dict.map.count());
        break;
    }
}
