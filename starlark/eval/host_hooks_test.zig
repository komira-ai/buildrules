//! The hooks a host kind may have past its name and `repr` (value.zig, `HostKind`): its attributes (`v.name`, `getattr`, `hasattr`,
//! `dir`), its index (`v[i]`), its length (`len(v)`), the values iterating over it gives, its `in`, its equality with other values, its key (a dict's or a set's) and what `json.encode` writes for it; and a kind with none of
//! them, which keeps the evaluator's refusals. Then `Session.call`: the host calls a function of a module after the module ran and froze.

const std = @import("std");
const kit = @import("testkit.zig");
const eval = kit.eval;
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Writer = std.Io.Writer;
const t = std.testing;

/// A point: attributes `x` and `y`, indexed by 0 and 1, holding the ints it is made of, iterated as those two, equal to a point of the
/// same two ints and to the string of its key (`"1,2"`, as a `ResolvedStringWithMacros` is to its one literal), written to JSON as an
/// object of its two attributes.
const Point = struct { x: i64, y: i64, key: []const u8, coords: [2]Value };

fn pointOf(ptr: *const anyopaque) *const Point {
    return @ptrCast(@alignCast(ptr));
}

fn writePoint(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const p = pointOf(ptr);
    try w.print("point({d}, {d})", .{ p.x, p.y });
}

fn pointAttr(_: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    const p = pointOf(ptr);
    if (std.mem.eql(u8, name, "x")) return Value.of(p.x);
    if (std.mem.eql(u8, name, "y")) return Value.of(p.y);
    return null;
}

fn pointAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &.{ "y", "x" };
}

fn pointIndex(ev: *Eval, ptr: *const anyopaque, index: Value) Error!Value {
    const p = pointOf(ptr);
    if (try eval.value.equals(ev, index, Value.of(0))) return Value.of(p.x);
    if (try eval.value.equals(ev, index, Value.of(1))) return Value.of(p.y);
    return ev.fail("a point has 0 and 1, not {}", &.{.{ .v = index }});
}

fn pointLen(_: *Eval, _: *const anyopaque) Error!u64 {
    return 2;
}

fn pointItems(ptr: *const anyopaque) []const Value {
    return &pointOf(ptr).coords;
}

fn pointContains(ev: *Eval, ptr: *const anyopaque, x: Value) Error!bool {
    const p = pointOf(ptr);
    return try eval.value.equals(ev, x, Value.of(p.x)) or try eval.value.equals(ev, x, Value.of(p.y));
}

fn pointEquals(_: *Eval, ptr: *const anyopaque, other: Value) Error!bool {
    const p = pointOf(ptr);
    if (other == .string) return std.mem.eql(u8, other.string, p.key);
    if (other != .host or other.host.kind != &point_kind) return false;
    const q = pointOf(other.host.ptr);
    return p.x == q.x and p.y == q.y;
}

fn pointKey(ptr: *const anyopaque) []const u8 {
    return pointOf(ptr).key;
}

fn pointJson(ev: *Eval, ptr: *const anyopaque) Error!Value {
    const p = pointOf(ptr);
    const s = try ev.arena.create(eval.value.Struct);
    s.* = .{ .names = &.{ "x", "y" }, .values = try ev.arena.dupe(Value, &.{ Value.of(p.x), Value.of(p.y) }) };
    return .{ .structure = s };
}

const point_kind: eval.value.HostKind = .{
    .name = "Point",
    .repr = writePoint,
    .attr = pointAttr,
    .attr_names = pointAttrNames,
    .index = pointIndex,
    .len = pointLen,
    .items = pointItems,
    .contains = pointContains,
    .equals = pointEquals,
    .key = pointKey,
    .json = pointJson,
};

fn pointFn(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
    try args.count(ev, "point", 2, 2);
    const p = try ev.arena.create(Point);
    const x = eval.int.toI64(args.positional[0].int).?;
    const y = eval.int.toI64(args.positional[1].int).?;
    p.* = .{ .x = x, .y = y, .key = try std.fmt.allocPrint(ev.arena, "{d},{d}", .{ x, y }), .coords = .{ args.positional[0], args.positional[1] } };
    return .{ .host = .{ .kind = &point_kind, .ptr = p } };
}

fn writeBare(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    try w.writeAll("bare");
}

/// A kind with no hook but its name and `repr`.
const bare_kind: eval.value.HostKind = .{ .name = "Bare", .repr = writeBare };
const bare_one: u8 = 1;
const bare_two: u8 = 2;

/// A tag: a key and no `equals`, so two tags of one text are equal and one key.
const Tag = struct { text: []const u8 };

fn writeTag(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const g: *const Tag = @ptrCast(@alignCast(ptr));
    try w.print("tag({s})", .{g.text});
}

fn tagKey(ptr: *const anyopaque) []const u8 {
    const g: *const Tag = @ptrCast(@alignCast(ptr));
    return g.text;
}

const tag_kind: eval.value.HostKind = .{ .name = "Tag", .repr = writeTag, .key = tagKey };

/// A second kind named `Tag`, as a second host makes values of a type the first has too; and a kind of another name with the same keys,
/// and one named `Tag` with no key.
const other_tag_kind: eval.value.HostKind = .{ .name = "Tag", .repr = writeTag, .key = tagKey };
const label_kind: eval.value.HostKind = .{ .name = "Label", .repr = writeTag, .key = tagKey };
const keyless_tag_kind: eval.value.HostKind = .{ .name = "Tag", .repr = writeTag };

fn tagOf(comptime k: *const eval.value.HostKind) fn (*Eval, ?Value, eval.value.Args) Error!Value {
    return struct {
        fn call(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
            try args.count(ev, "tag", 1, 1);
            const g = try ev.arena.create(Tag);
            g.* = .{ .text = args.positional[0].string };
            return .{ .host = .{ .kind = k, .ptr = g } };
        }
    }.call;
}

fn tagFn(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
    try args.count(ev, "tag", 1, 1);
    const g = try ev.arena.create(Tag);
    g.* = .{ .text = args.positional[0].string };
    return .{ .host = .{ .kind = &tag_kind, .ptr = g } };
}

const b_point: eval.value.Builtin = .{ .name = "point", .call = pointFn };
const b_tag: eval.value.Builtin = .{ .name = "tag", .call = tagFn };
const b_other_tag: eval.value.Builtin = .{ .name = "other_tag", .call = tagOf(&other_tag_kind) };
const b_label: eval.value.Builtin = .{ .name = "label", .call = tagOf(&label_kind) };
const b_keyless_tag: eval.value.Builtin = .{ .name = "keyless_tag", .call = tagOf(&keyless_tag_kind) };

const extra: eval.resolve.Predeclared = .{
    .names = &.{ "bare", "bare2", "keyless_tag", "label", "other_tag", "point", "tag" },
    .values = &.{ .{ .host = .{ .kind = &bare_kind, .ptr = &bare_one } }, .{ .host = .{ .kind = &bare_kind, .ptr = &bare_two } }, .{ .builtin = &b_keyless_tag }, .{ .builtin = &b_label }, .{ .builtin = &b_other_tag }, .{ .builtin = &b_point }, .{ .builtin = &b_tag } },
};

fn runs(src: []const u8) !void {
    try kit.expectRunsWith(src, .{ .extra = extra });
}

fn refused(src: []const u8, message: []const u8) !void {
    try kit.expectErrorWith(src, message, .{ .extra = extra });
}

test "a host kind's attributes are read by a field, getattr and hasattr, and listed by dir" {
    try runs(
        \\p = point(1, 2)
        \\assert_eq(p.x, 1)
        \\assert_eq(p.y, 2)
        \\assert_eq(getattr(p, "y"), 2)
        \\assert_eq(getattr(p, "colour", 7), 7)
        \\assert_eq(hasattr(p, "x"), True)
        \\assert_eq(hasattr(p, "colour"), False)
        \\assert_eq(dir(p), ["x", "y"])
    );
    try refused("point(1, 2).colour", "Object of type `Point` has no attribute `colour`");
}

test "a host kind's index is read by v[i], and its refusal is its own" {
    try runs(
        \\p = point(3, 4)
        \\assert_eq(p[0], 3)
        \\assert_eq(p[1], 4)
    );
    try refused("point(3, 4)[2]", "a point has 0 and 1, not 2");
}

test "a host kind's len is what len(v) gives" {
    try runs(
        \\assert_eq(len(point(3, 4)), 2)
        \\assert_eq([len(x) for x in [point(0, 0), "abc"]], [2, 3])
    );
}

test "a host kind's items are what a for loop, a comprehension and the builtins that take an iterable go over, in order" {
    try runs(
        \\p = point(3, 4)
        \\seen = []
        \\for v in p:
        \\    seen.append(v)
        \\assert_eq(seen, [3, 4])
        \\assert_eq([v * 2 for v in p], [6, 8])
        \\assert_eq(list(p), [3, 4])
        \\assert_eq(tuple(p), (3, 4))
        \\assert_eq(sorted(point(5, 1)), [1, 5])
        \\assert_eq(list(enumerate(p)), [(0, 3), (1, 4)])
    );
}

test "a host kind's in answers x in v and x not in v" {
    try runs(
        \\p = point(3, 4)
        \\assert_eq(3 in p, True)
        \\assert_eq(4 in p, True)
        \\assert_eq(5 in p, False)
        \\assert_eq(5 not in p, True)
    );
}

test "a host kind's equality makes two values equal, alone and in containers, and != its negation" {
    try runs(
        \\assert_eq(point(1, 2) == point(1, 2), True)
        \\assert_eq(point(1, 2) != point(1, 2), False)
        \\assert_eq(point(1, 2) == point(2, 1), False)
        \\assert_eq(point(1, 2) == 1, False)
        \\assert_eq(point(1, 2) == bare, False)
        \\assert_eq([point(1, 2), (point(3, 4),)] == [point(1, 2), (point(3, 4),)], True)
        \\assert_eq(point(1, 2) in [point(0, 0), point(1, 2)], True)
        \\p = point(5, 6)
        \\assert_eq(p == p, True)
    );
}

test "x in a list or a tuple asks each element whether it equals x, as starlark-rust's is_in does" {
    // A point equals the string of its key; a string equals only a string. Asked the other way round, `in` would be False.
    try runs(
        \\assert_eq(point(1, 2) == "1,2", True)
        \\assert_eq("1,2" == point(1, 2), False)
        \\assert_eq("1,2" in [point(0, 0), point(1, 2)], True)
        \\assert_eq("1,2" in (point(1, 2),), True)
        \\assert_eq("2,1" in [point(1, 2)], False)
        \\assert_eq("1,2" not in [point(1, 2)], False)
    );
}

test "a host kind's key makes its values keys of a dict and members of a set, one key for equal values" {
    try runs(
        \\d = {point(1, 2): "a", point(3, 4): "b"}
        \\assert_eq(d[point(1, 2)], "a")
        \\assert_eq(point(3, 4) in d, True)
        \\assert_eq(len(set([point(1, 2), point(1, 2)])), 1)
        \\assert_eq(tag("a") == tag("a"), True)
        \\assert_eq(tag("a") == tag("b"), False)
        \\assert_eq(tag("a") == "a", False)
        \\assert_eq({tag("a"): 1}[tag("a")], 1)
        \\assert_eq(tag("b") in {tag("a"): 1}, False)
    );
    try refused("{bare: 1}", "Value of type `Bare` is not hashable");
}

test "two host kinds of one name are one kind for keys: a value of one finds, replaces and pops the other's in a dict, and equals it" {
    try runs(
        \\assert_eq(tag("a") == other_tag("a"), True)
        \\assert_eq(other_tag("a") == tag("a"), True)
        \\assert_eq(tag("a") == other_tag("b"), False)
        \\d = {tag("a"): 1, tag("b"): 2}
        \\assert_eq(d[other_tag("a")], 1)
        \\assert_eq(d.pop(other_tag("b")), 2)
        \\d[other_tag("a")] = 3
        \\assert_eq(len(d), 1)
        \\assert_eq(d[tag("a")], 3)
        \\assert_eq(len(d | {other_tag("a"): 4}), 1)
    );
}

test "host kinds of two names are two kinds for keys, as is a kind of one name with no key" {
    try runs(
        \\assert_eq(tag("a") == label("a"), False)
        \\assert_eq(label("a") in {tag("a"): 1}, False)
        \\assert_eq(tag("a") == keyless_tag("a"), False)
        \\assert_eq(keyless_tag("a") in [tag("a")], False)
        \\assert_eq(tag("a") in [keyless_tag("a")], False)
    );
}

test "json.encode writes the value a host kind gives in the place of its value" {
    try runs(
        \\assert_eq(json.encode(point(1, 2)), '{"x":1,"y":2}')
        \\assert_eq(json.encode([point(1, 2), {"p": point(3, 4)}]), '[{"x":1,"y":2},{"p":{"x":3,"y":4}}]')
    );
}

test "a host kind with none of the hooks keeps the evaluator's refusals, and is equal only to itself" {
    try refused("bare.x", "Object of type `Bare` has no attribute `x`");
    try refused("bare[0]", "unhandled index operation Bare[int]");
    try refused("len(bare)", "len: value of type Bare has no len");
    try refused("[x for x in bare]", "Bare value is not iterable");
    try refused("list(bare)", "list: got Bare, want iterable");
    try refused("1 in bare", "unknown binary op: int in Bare");
    try refused("1 not in bare", "unknown binary op: int not in Bare");
    try refused("json.encode(bare)", "Operation `serde::serialize` not supported on type `Bare`");
    try runs(
        \\assert_eq(dir(bare), [])
        \\assert_eq(bare == bare, True)
        \\assert_eq(bare == bare2, False)
        \\assert_eq(bare != bare2, True)
    );
}

/// A session over `gpa` whose files see the universe, `lib.star` evaluated in it: `twice(x)` gives `[x, x]`, `boom()` fails.
fn libSession(s: *eval.module.Session, gpa: std.mem.Allocator) Error!*eval.module.Module {
    s.init(gpa, .{ .kinds = kit.bzlKinds(eval.builtins.universe) });
    errdefer s.deinit();
    return s.run(.{ .path = "lib.star", .text = "def twice(x):\n    return [x, x]\n\ndef boom():\n    fail(\"no\")\n" });
}

fn exported(m: *eval.module.Module, name: []const u8) !Value {
    return switch (m.symbol(name)) {
        .exported => |v| v,
        else => error.TestUnexpectedResult,
    };
}

test "Session.call calls a function of a frozen module, its values made in the arena it is given and not frozen" {
    var s: eval.module.Session = undefined;
    const m = try libSession(&s, t.allocator);
    defer s.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expect(m.frozen);
    const got = try s.call(m, arena.allocator(), try exported(m, "twice"), .{ .positional = &.{Value.of(3)} });
    try t.expect(got == .list);
    try t.expect(!got.list.frozen);
    try t.expect(try eval.value.equals(&s.ev, got.list.items.items[0], Value.of(3)));
    try t.expectEqual(@as(usize, 2), got.list.items.items.len);
    // A failure of the call is the session's failure, located in the function's module.
    try t.expectError(error.Starlark, s.call(m, arena.allocator(), try exported(m, "boom"), .{ .positional = &.{} }));
    try t.expectEqualStrings("fail: no", s.failure().message);
    try t.expect(s.failure().module.? == m);
}

test "Session.call refuses an allocation the budget refuses as out of memory" {
    var s: eval.module.Session = undefined;
    const m = try libSession(&s, t.allocator);
    defer s.deinit();
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    s.budget.fail_after = 0;
    try t.expectError(error.OutOfMemory, s.call(m, arena.allocator(), try exported(m, "twice"), .{ .positional = &.{Value.of(3)} }));
}
