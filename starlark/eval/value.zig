//! Starlark values: what an expression evaluates to, and the operations every kind of value shares (its type name, truth, equality,
//! hashing, ordering, `str` and `repr`, freezing).
//!
//! A value is a `Value`, a tagged union: `None`, booleans, integers (int.zig), floats and strings are held inline (a string is a slice of
//! bytes that never changes); tuples are slices of values; lists, dicts and sets are objects that can change until they are frozen;
//! functions, builtins, methods bound to their receiver, structs, ranges, records, fields, enum values and partial applications are
//! objects that never change, and so are the values of a type the host defines (`Host`); a record type and an enum type change once, when the first global they are assigned to names them
//! (record.zig, `exportAs`). A struct's `writing` flag is the one other change: `repr` sets it while it writes the struct, to find the struct
//! inside itself, and clears it after; the evaluator runs on one thread. Every object lives in the arena of the module that made it (heap.zig) and is never freed before the
//! evaluation ends, so a value is copied freely.
//!
//! Where starlark-rust and the Starlark spec differ, this follows starlark-rust (the commit starlark/conformance/data/PINS.tsv pins):
//!
//! - `1 == 1.0` and `hash(1) == hash(1.0)`: an int and a float are equal when they are the same number, and equal numbers hash alike (a
//!   float that is a whole number hashes as that int). `True` is not a number: `True == 1` is false and `True` and `1` are different keys.
//! - Strings are sequences of Unicode code points, not bytes: `len`, indexes and slices count code points.
//! - Functions, builtins and bound methods are equal and hash only by identity. A range is equal to a range that holds the same numbers,
//!   and is not hashable.
//! - Every NaN equals every NaN, is greater than every other number (infinity too), and hashes alike (starlark-rust's `float.rs`,
//!   `compare_impl`, and `num/value.rs`, `get_hash_64`); `0.0` and `-0.0` are equal and hash alike.
//! - A struct is equal to a struct with the same fields whatever their order, and hashes alike (`structs/value.rs`); structs are
//!   ordered by their number of fields, then by their fields sorted by name. A record is equal to a record of the same record type
//!   object with equal fields (`record/instance.rs`). Record types, fields, partial applications and namespaces are equal only to
//!   themselves. An enum type is equal to itself, and to a frozen one of the same identity; an enum value to itself, and to a value of
//!   the same index of such a type (the file of an enum type loaded in two sessions gives two copies, which are one type, as Buck2's
//!   one load of it is). An enum value hashes as its string, a record type as its identity (record.zig).
//!
//! An operation that fails sets the evaluator's failure (interp.zig, `Eval.fail`) and returns `error.Starlark`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const syntax = @import("starlark_syntax");
const int = @import("int.zig");
const interp = @import("interp.zig");
const types = @import("types.zig");
const float = @import("float.zig");

pub const Int = int.Int;
pub const Eval = interp.Eval;
pub const Error = interp.Error;

pub const Value = union(enum) {
    none,
    bool: bool,
    int: Int,
    float: f64,
    string: []const u8,
    tuple: []const Value,
    list: *List,
    dict: *Dict,
    set: *Set,
    function: *Function,
    builtin: *const Builtin,
    bound: *const Bound,
    /// A struct, or a namespace (`json`, `typing`): Struct.kind.
    structure: *Struct,
    range: *const Range,
    /// A type that is only a type (`typing.Any`); a type annotation reads it (types.zig).
    type: *const types.Type,
    /// What `record(...)` makes, and what calling it makes (record.zig).
    record_type: *RecordType,
    record: *const Record,
    /// What `field(...)` makes: a field of a record type.
    field: *const Field,
    /// What `enum(...)` makes, and its values (enums.zig).
    enum_type: *EnumType,
    enum_value: *const EnumValue,
    /// What `partial(...)` makes (partial.zig).
    partial: *const Partial,
    /// A value of a type the host defines (`Host`).
    host: Host,

    pub const @"true": Value = .{ .bool = true };
    pub const @"false": Value = .{ .bool = false };

    pub fn of(v: i64) Value {
        return .{ .int = int.fromI64(v) };
    }

    /// The name `type(v)` gives.
    pub fn typeName(v: Value) []const u8 {
        return switch (v) {
            .none => "NoneType",
            .bool => "bool",
            .int => "int",
            .float => "float",
            .string => "string",
            .tuple => "tuple",
            .list => "list",
            .dict => "dict",
            .set => "set",
            .function, .builtin, .bound, .record_type, .enum_type, .partial => "function",
            .structure => |s| switch (s.kind) {
                .structure => "struct",
                .namespace => "namespace",
            },
            .range => "range",
            .type => "type",
            .record => "record",
            .field => "field",
            .enum_value => "enum",
            .host => |h| h.kind.name,
        };
    }

    /// Truth: false for `None`, `False`, zero, empty strings and collections; true for everything else.
    pub fn truth(v: Value) bool {
        return switch (v) {
            .none => false,
            .bool => |b| b,
            .int => |i| int.sign(i) != 0,
            .float => |f| f != 0,
            .string => |s| s.len != 0,
            .tuple => |t| t.len != 0,
            .list => |l| l.items.items.len != 0,
            .dict => |d| d.map.count() != 0,
            .set => |s| s.map.count() != 0,
            .range => |r| r.len() != 0,
            .function, .builtin, .bound, .structure, .type, .record_type, .record, .field, .enum_type, .enum_value, .partial, .host => true,
        };
    }
};

/// A list: its items, whether it is frozen, and how many iterations over it are running (it cannot change while one is).
pub const List = struct {
    items: std.ArrayList(Value) = .empty,
    frozen: bool = false,
    iterating: u32 = 0,

    /// The error of a change to this list, if it cannot change now: `what` names the change (`append to`, `assign to element of`).
    pub fn checkMutable(l: *const List, ev: *Eval, what: []const u8) Error!void {
        if (l.frozen) return ev.fail("cannot {} frozen list", &.{.{ .s = what }});
        if (l.iterating != 0) return ev.fail("cannot {} list during iteration", &.{.{ .s = what }});
    }
};

/// A key of a dict or a set, with its hash.
pub const Key = struct {
    value: Value,
    hash: u32,
};

pub const KeyContext = struct {
    pub fn hash(_: KeyContext, k: Key) u32 {
        return k.hash;
    }
    pub fn eql(_: KeyContext, a: Key, b: Key, _: usize) bool {
        return a.hash == b.hash and keyEql(a.value, b.value);
    }
};

pub const Map = std.ArrayHashMapUnmanaged(Key, Value, KeyContext, false);
pub const KeySet = std.ArrayHashMapUnmanaged(Key, void, KeyContext, false);

/// A dict: its entries in the order they were first inserted.
pub const Dict = struct {
    map: Map = .empty,
    frozen: bool = false,
    iterating: u32 = 0,

    pub fn checkMutable(d: *const Dict, ev: *Eval, what: []const u8) Error!void {
        if (d.frozen) return ev.fail("cannot {} frozen hash table", &.{.{ .s = what }});
        if (d.iterating != 0) return ev.fail("cannot {} hash table during iteration", &.{.{ .s = what }});
    }

    pub fn get(d: *const Dict, ev: *Eval, key: Value) Error!?Value {
        const k = try keyOf(ev, key);
        return d.map.get(k);
    }

    /// Sets `key` to `value`: a new key goes last, a key already there keeps its place.
    pub fn put(d: *Dict, ev: *Eval, key: Value, value: Value) Error!void {
        try d.checkMutable(ev, "insert into");
        const k = try keyOf(ev, key);
        try d.map.put(ev.arena, k, value);
    }
};

/// A set: its elements in the order they were first inserted. Only built (`set(...)`) here; its methods are the builtins' (starlark/README.md).
pub const Set = struct {
    map: KeySet = .empty,
    frozen: bool = false,
    iterating: u32 = 0,
};

/// A function made by `def` or `lambda`.
pub const Function = struct {
    name: []const u8,
    code: *const interp.Code,
    /// The default of each parameter (null for a parameter without one), evaluated once, when the `def` ran.
    defaults: []const ?Value,
    /// The parameter types and the return type, when the dialect checks annotations; null for an unannotated one.
    param_types: []const ?*const types.Type,
    return_type: ?*const types.Type,
    /// The frame of the function the `def` ran in, whose variables this function can read (null at the top level of a module).
    env: ?*interp.Frame,
    module: *interp.Module,
    frozen: bool = false,
};

/// A named argument: its name and value.
pub const Named = struct { name: []const u8, value: Value };

/// The arguments of a call to a builtin, after `*args` and `**kwargs` are spread.
pub const Args = struct {
    positional: []const Value,
    named: []const Named = &.{},

    /// The error of a call with named arguments to a builtin that takes none.
    pub fn noNamed(a: Args, ev: *Eval, name: []const u8) Error!void {
        if (a.named.len != 0) return ev.fail("{}: unexpected keyword argument \"{}\"", &.{ .{ .s = name }, .{ .s = a.named[0].name } });
    }

    /// The error of a call with other than `min..max` positional arguments (and no named ones).
    pub fn count(a: Args, ev: *Eval, name: []const u8, min: usize, max: usize) Error!void {
        try a.noNamed(ev, name);
        if (a.positional.len < min) return ev.fail("{}: missing argument", &.{.{ .s = name }});
        if (a.positional.len > max) return ev.fail("{}: got {} arguments, want at most {}", &.{ .{ .s = name }, .{ .u = a.positional.len }, .{ .u = max } });
    }
};

/// A function written in Zig. `self` is the receiver of a method (`"".upper`), else null.
pub const Builtin = struct {
    name: []const u8,
    call: *const fn (ev: *Eval, self: ?Value, args: Args) Error!Value,
    /// The type a type annotation naming this builtin means (`int`, `str`, `list`, ...), if any.
    as_type: ?*const types.Type = null,
};

/// A method of a value, bound to it: `"abc".upper`.
pub const Bound = struct {
    receiver: Value,
    method: *const Builtin,
};

/// A struct: names and values, in the order of the call that made it. A namespace (`json`, `typing`) is a struct of the builtins that
/// is equal only to itself.
pub const Struct = struct {
    names: []const []const u8,
    values: []const Value,
    kind: enum { structure, namespace } = .structure,
    /// Set while `writeRepr` writes this struct, so a struct met again inside itself is written `struct(...)`; set on a frozen struct too,
    /// and never on a namespace, which is shared by every session (`json`, `typing`). The evaluator runs on one thread.
    writing: bool = false,

    pub fn field(s: *const Struct, name: []const u8) ?Value {
        for (s.names, s.values) |n, v| {
            if (std.mem.eql(u8, n, name)) return v;
        }
        return null;
    }
};

/// A value of a type the host defines, such as the build engine's attribute types (`attrs.string()`): its kind and what it points at.
/// As starlark-rust treats a value type that defines neither equality nor a hash, it is equal only to itself and is not hashable. It
/// never changes itself; freezing it freezes the values it holds, when its kind holds any (`HostKind.freeze`).
pub const Host = struct {
    kind: *const HostKind,
    ptr: *const anyopaque,
};

/// A type the host defines: its name, how a value of it is written, and, when the kind has them, its `+` and what freezing it freezes.
pub const HostKind = struct {
    /// What `type(v)` gives.
    name: []const u8,
    /// Writes `repr(v)`, which is also `str(v)`. `depth` is how deep the value is nested in the value being written: a kind that writes
    /// the values it holds writes each with `writeRepr` at `depth + 1`, so a value nested past `max_nesting` is written `...`.
    repr: *const fn (ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void,
    /// `lhs + rhs`, one of them a value of this kind, when no kind of the evaluator adds the two: their sum, or null when this kind does
    /// not add them either. The left value's kind is asked first, then the right one's (starlark-rust's `add`, then `radd`); a list's
    /// `+=` asks the right value's kind first, and its sum is the result, the list left as it is (ops.zig, `augmented`). null: the kind
    /// has no `+`.
    add: ?*const fn (ev: *Eval, lhs: Value, rhs: Value) Error!?Value = null,
    /// Freezes the values a value of this kind holds (`freeze` of each); null for a kind that holds none.
    freeze: ?*const fn (ptr: *const anyopaque) void = null,
    /// Calls the value, as a builtin is called (call.zig, `callValue`); null: the value is not callable.
    call: ?*const fn (ev: *Eval, ptr: *const anyopaque, args: Args) Error!Value = null,
    /// Told the name of each global the value is assigned to, at the time of the assignment (record.zig, `exportAs`; upstream's
    /// `export_as`, which Buck2's `rule()` names a rule by); null: the value takes no name.
    export_as: ?*const fn (ptr: *const anyopaque, name: []const u8) void = null,
    /// The attribute `name` of the value (`v.name`, `getattr`, `hasattr`), or null when it has none, which `v.name` refuses with the
    /// evaluator's words (ops.zig, `getAttr`); null: the kind has no attribute.
    attr: ?*const fn (ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value = null,
    /// The names of the value's attributes, in the order `dir()` lists them before sorting; null: none.
    attr_names: ?*const fn (ev: *Eval, ptr: *const anyopaque) Error![]const []const u8 = null,
    /// `v[index]`; null: the value is not indexed (`unhandled index operation`).
    index: ?*const fn (ev: *Eval, ptr: *const anyopaque, index: Value) Error!Value = null,
    /// `len(v)`; null: the value has no length (`len: value of type T has no len`).
    len: ?*const fn (ev: *Eval, ptr: *const anyopaque) Error!u64 = null,
    /// The values iterating over the value gives, in order (a `for` loop, a comprehension, `list(v)` and every builtin that takes an
    /// iterable): values the value already holds; null: the value is not iterable (`T value is not iterable`).
    items: ?*const fn (ptr: *const anyopaque) []const Value = null,
    /// `x in v`; null: the value has no `in` (`unknown binary op`).
    contains: ?*const fn (ev: *Eval, ptr: *const anyopaque, x: Value) Error!bool = null,
    /// Whether the value equals `other`, a value that is not this one (a value is always equal to itself); null: it is equal only to
    /// itself.
    equals: ?*const fn (ev: *Eval, ptr: *const anyopaque, other: Value) Error!bool = null,
    /// The value as a key of a dict or a set: two values of the kind with the same key are one key (and must be equal, by `equals`, or,
    /// with no `equals`, by their keys alone); null: the value is not hashable.
    key: ?*const fn (ptr: *const anyopaque) []const u8 = null,
    /// The value `json.encode` writes in the place of this one; null: the value is not written (`serde::serialize` not supported).
    json: ?*const fn (ev: *Eval, ptr: *const anyopaque) Error!Value = null,
    /// The type a value of the kind names in a type annotation (Buck2's providers: `platform: PlatformInfo`), or null when it names none
    /// (types.zig, `fromValue`); null: no value of the kind names a type.
    as_type: ?*const fn (ptr: *const anyopaque) ?*const types.Type = null,
};

/// A record type: the fields of its records, in the order `record(...)` named them, each with its type and its default.
pub const RecordType = struct {
    /// The name of the first global it was assigned to (record.zig, `exportAs`); null until then.
    name: ?[]const u8 = null,
    /// Its identity as a type: the file and the span of the `record(...)` call that made it (record.zig, `siteId`). Two record types
    /// made by one call match the same annotations.
    id: u64,
    names: []const []const u8,
    fields: []const *const Field,
    frozen: bool = false,
};

/// A record: its type and the value of each field, in the order of the type's fields.
pub const Record = struct {
    ty: *RecordType,
    values: []const Value,
};

/// A field of a record type: its type, and its default when it has one.
pub const Field = struct {
    ty: *const types.Type,
    default: ?Value,
};

/// An enum type: its values (each an `enum_value`), in the order `enum(...)` was given their strings.
pub const EnumType = struct {
    /// The name of the first global it was assigned to (record.zig, `exportAs`); null until then.
    name: ?[]const u8 = null,
    /// Its identity as a type, as a record type's (enums.zig).
    id: u64,
    values: []const Value,
    frozen: bool = false,
};

/// A value of an enum type: its index among the type's values, and its string.
pub const EnumValue = struct {
    ty: *EnumType,
    index: usize,
    value: []const u8,
};

/// `partial(func, *args, **kwargs)`: a call of `func` with these arguments before the call's own (partial.zig).
pub const Partial = struct {
    func: Value,
    positional: []const Value,
    named: []const Named,
};

/// `range(start, stop, step)`: step is never 0.
pub const Range = struct {
    start: i64,
    stop: i64,
    step: i64,

    pub fn len(r: Range) u64 {
        const span: i128 = @as(i128, r.stop) - r.start;
        if (r.step > 0) return if (span <= 0) 0 else @intCast(@divFloor(span - 1, r.step) + 1);
        return if (span >= 0) 0 else @intCast(@divFloor(-span - 1, -@as(i128, r.step)) + 1);
    }

    pub fn at(r: Range, i: u64) i64 {
        return @intCast(@as(i128, r.start) + @as(i128, @intCast(i)) * r.step);
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Hashing and keys.

/// `v` as a key of a dict or a set, with its hash; an error for a value that is not hashable (a list, a dict, a set, a value of a host
/// type, or a tuple or struct holding one).
pub fn keyOf(ev: *Eval, v: Value) Error!Key {
    return .{ .value = v, .hash = @truncate(try hashOf(ev, v)) };
}

/// The hash of a hashable value; `unhashable: range` for a range and `unhashable type: <type>` for any other value that is not hashable.
pub fn hashOf(ev: *Eval, v: Value) Error!u64 {
    return switch (v) {
        .none => 0x9e3779b97f4a7c15,
        .bool => |b| if (b) 0x51 else 0x50,
        .int => |i| int.hash(i),
        .float => |f| floatHash(f),
        .string => |s| std.hash.Wyhash.hash(1, s),
        .tuple => |t| {
            var h: u64 = 0x345678;
            for (t) |x| h = (h ^ try hashOf(ev, x)) *% 1000003;
            return h ^ t.len;
        },
        // The hash of a struct does not depend on the order of its fields (upstream's `UnorderedHasher`): its equality does not either.
        .structure => |s| {
            if (s.kind == .namespace) return std.hash.int(@intFromPtr(s));
            var sum: u64 = 0;
            for (s.names, s.values) |n, x| sum +%= (std.hash.Wyhash.hash(2, n) ^ try hashOf(ev, x)) *% 1000003;
            return sum ^ s.names.len;
        },
        .record => |r| {
            var h: u64 = r.ty.id;
            for (r.values) |x| h = (h ^ try hashOf(ev, x)) *% 1000003;
            return h;
        },
        .record_type => |t| t.id,
        .enum_value => |e| std.hash.Wyhash.hash(1, e.value),
        .function, .builtin, .bound, .type, .field, .enum_type, .partial => identityHash(v),
        .range => ev.fail("unhashable: range", &.{}),
        .host => |h| if (h.kind.key) |k| std.hash.Wyhash.hash(3, k(h.ptr)) else ev.fail("Value of type `{}` is not hashable", &.{.{ .s = h.kind.name }}),
        .list, .dict, .set => ev.fail("unhashable type: {}", &.{.{ .t = v }}),
    };
}

/// The hash of a value equal only to itself: of its address.
fn identityHash(v: Value) u64 {
    return std.hash.int(switch (v) {
        .function => |p| @intFromPtr(p),
        .builtin => |p| @intFromPtr(p),
        .bound => |p| @intFromPtr(p),
        .field => |p| @intFromPtr(p),
        .enum_type => |p| @intFromPtr(p),
        .partial => |p| @intFromPtr(p),
        else => @intFromPtr(v.type),
    });
}

/// A float's hash: a whole number hashes as the int it equals, so `1.0` and `1` are the same key (and `-0.0` and `0.0`); every NaN hashes
/// alike (starlark-rust's `get_hash_64`).
fn floatHash(f: f64) u64 {
    if (std.math.isNan(f)) return 0x7ff8000000000000;
    if (std.math.isFinite(f) and @trunc(f) == f) return int.hashWhole(f);
    return std.hash.Wyhash.hash(4, std.mem.asBytes(&f));
}

/// Equality of two hashable values (keys): never fails, as a hashable value holds no list, dict or set and so no cycle.
pub fn keyEql(a: Value, b: Value) bool {
    if (scalarEql(a, b)) |e| return e;
    // A tuple, a struct or a record: no other container is hashable.
    return switch (a) {
        .tuple => |x| b == .tuple and sliceKeyEql(x, b.tuple),
        .record => |x| b == .record and x.ty == b.record.ty and sliceKeyEql(x.values, b.record.values),
        // A host value with an `equals` (the others scalarEql answered): only a hashable one is a key, and its key says.
        .host => |x| hostKeyEql(x, b),
        else => {
            if (b != .structure) return false;
            const x = a.structure;
            const y = b.structure;
            if (x.names.len != y.names.len) return false;
            for (x.names, x.values) |n, p| {
                const q = y.field(n) orelse return false;
                if (!keyEql(p, q)) return false;
            }
            return true;
        },
    };
}

/// Whether two enum types are one: the same object, or two frozen ones of one identity (the site of their `enum(...)` call). Buck2
/// loads a `.bzl` file once in a build, so an enum type of it is one object wherever it is read; the engine loads it in each package's
/// session, and the frozen copies of one file's type, which a dependency's providers hold, are that one type.
fn enumTypeEql(x: *const EnumType, y: *const EnumType) bool {
    return x == y or (x.frozen and y.frozen and x.id == y.id);
}

/// Whether the host value `x` and `b` are of one kind that has keys, with one key. Two kinds of one name are one kind here: two hosts
/// each make values of a type Buck2 has once (engine/config's `TargetLabel`, which a transition's `platform` holds, and
/// engine/analysis's, which a rule's providers hold), and a value of one finds the other's in a dict. Kinds that share a name so
/// promise one key space: the same value has the same key text in each (`hashOf` hashes a host value by its key alone, so equal
/// values hash alike).
fn hostKeyEql(x: Host, b: Value) bool {
    const k = x.kind.key orelse return false;
    if (b != .host) return false;
    const j = if (b.host.kind == x.kind) k else if (std.mem.eql(u8, b.host.kind.name, x.kind.name)) b.host.kind.key orelse return false else return false;
    return std.mem.eql(u8, k(x.ptr), j(b.host.ptr));
}

fn sliceKeyEql(x: []const Value, y: []const Value) bool {
    return x.len == y.len and for (x, y) |p, q| {
        if (!keyEql(p, q)) break false;
    } else true;
}

/// Equality of two values that are not containers: null when `a` is a tuple, list, dict, set, struct (not a namespace) or record, or a
/// host value, not `b`, whose kind has an `equals`.
fn scalarEql(a: Value, b: Value) ?bool {
    return switch (a) {
        .none => b == .none,
        .bool => |x| b == .bool and b.bool == x,
        .int => |x| switch (b) {
            .int => |y| int.eql(x, y),
            .float => |y| !std.math.isNan(y) and int.orderFloat(x, y) == .eq,
            else => false,
        },
        .float => |x| switch (b) {
            .float => |y| x == y or (std.math.isNan(x) and std.math.isNan(y)),
            .int => |y| !std.math.isNan(x) and int.orderFloat(y, x) == .eq,
            else => false,
        },
        .string => |x| b == .string and std.mem.eql(u8, x, b.string),
        .function => |x| b == .function and b.function == x,
        .builtin => |x| b == .builtin and b.builtin == x,
        .bound => |x| b == .bound and b.bound == x,
        .range => |x| b == .range and rangeEql(x.*, b.range.*),
        .type => |x| b == .type and b.type == x,
        // A host value is equal to itself; to another, when its kind's `equals` says so (`equalsAt`), or, with no `equals`, when the two
        // are of one kind (or of two of one name) and have one key.
        .host => |x| if (b == .host and b.host.kind == x.kind and b.host.ptr == x.ptr) true else if (x.kind.equals != null) null else hostKeyEql(x, b),
        .record_type => |x| b == .record_type and b.record_type == x,
        .field => |x| b == .field and b.field == x,
        .enum_type => |x| b == .enum_type and enumTypeEql(x, b.enum_type),
        .enum_value => |x| b == .enum_value and (x == b.enum_value or (x.index == b.enum_value.index and enumTypeEql(x.ty, b.enum_value.ty))),
        .partial => |x| b == .partial and b.partial == x,
        .structure => |x| if (x.kind == .namespace) b == .structure and b.structure == x else null,
        .tuple, .list, .dict, .set, .record => null,
    };
}

fn rangeEql(a: Range, b: Range) bool {
    const n = a.len();
    if (n != b.len()) return false;
    if (n == 0) return true;
    return a.start == b.start and (n == 1 or a.step == b.step);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Equality and ordering.

/// How deep `equals`, `compare` and `writeRepr` go into nested containers before they stop: a list that holds itself is refused, not
/// followed forever.
pub const max_nesting = 1000;

const too_deep = "comparison exceeded maximum recursion depth";

/// `a == b`.
pub fn equals(ev: *Eval, a: Value, b: Value) Error!bool {
    return equalsAt(ev, a, b, 0);
}

fn equalsAt(ev: *Eval, a: Value, b: Value, depth: usize) Error!bool {
    if (scalarEql(a, b)) |e| return e;
    if (depth == max_nesting) return ev.fail(too_deep, &.{});
    switch (a) {
        .tuple => |x| return b == .tuple and try sliceEql(ev, x, b.tuple, depth),
        .list => |x| return b == .list and try sliceEql(ev, x.items.items, b.list.items.items, depth),
        .dict => |x| {
            if (b != .dict) return false;
            const y = b.dict;
            if (x.map.count() != y.map.count()) return false;
            for (x.map.keys(), x.map.values()) |k, v| {
                const w = y.map.get(k) orelse return false;
                if (!try equalsAt(ev, v, w, depth + 1)) return false;
            }
            return true;
        },
        .set => |x| {
            if (b != .set) return false;
            if (x.map.count() != b.set.map.count()) return false;
            for (x.map.keys()) |k| if (!b.set.map.contains(k)) return false;
            return true;
        },
        // Equal records are of one record type object (not only of one identity: upstream's `Record::equals`).
        .record => |x| return b == .record and x.ty == b.record.ty and try sliceEql(ev, x.values, b.record.values, depth),
        .host => |x| return x.kind.equals.?(ev, x.ptr, b),
        else => {
            // A struct: scalarEql gives null for nothing else. Its fields are compared by name, in any order.
            if (b != .structure) return false;
            const x = a.structure;
            const y = b.structure;
            if (x.names.len != y.names.len) return false;
            for (x.names, x.values) |n, p| {
                const q = y.field(n) orelse return false;
                if (!try equalsAt(ev, p, q, depth + 1)) return false;
            }
            return true;
        },
    }
}

fn sliceEql(ev: *Eval, x: []const Value, y: []const Value, depth: usize) Error!bool {
    if (x.len != y.len) return false;
    for (x, y) |p, q| {
        if (!try equalsAt(ev, p, q, depth + 1)) return false;
    }
    return true;
}

/// The order of `a` and `b` for `<`, `<=`, `>` and `>=` (`op` names the operator in the error): numbers by value (a NaN is equal to a NaN
/// and greater than every other number), strings by their bytes (so by code point), booleans with `False < True`, tuples and lists
/// element by element. Any other pair is the error `<type> <op> <type> not implemented`.
pub fn compare(ev: *Eval, a: Value, b: Value, op: []const u8) Error!std.math.Order {
    return compareAt(ev, a, b, op, 0);
}

fn compareAt(ev: *Eval, a: Value, b: Value, op: []const u8, depth: usize) Error!std.math.Order {
    if (depth == max_nesting) return ev.fail(too_deep, &.{});
    switch (a) {
        .int => |x| switch (b) {
            .int => |y| return int.order(x, y),
            .float => |y| return if (std.math.isNan(y)) .lt else int.orderFloat(x, y),
            else => {},
        },
        .float => |x| switch (b) {
            .float => |y| return floatOrder(x, y),
            .int => |y| return if (std.math.isNan(x)) .gt else int.orderFloat(y, x).invert(),
            else => {},
        },
        .string => |x| if (b == .string) return std.mem.order(u8, x, b.string),
        .bool => |x| if (b == .bool) return std.math.order(@intFromBool(x), @intFromBool(b.bool)),
        .tuple => |x| if (b == .tuple) return compareSlices(ev, x, b.tuple, op, depth),
        .list => |x| if (b == .list) return compareSlices(ev, x.items.items, b.list.items.items, op, depth),
        .structure => |x| if (b == .structure and x.kind == .structure and b.structure.kind == .structure) return compareStructs(ev, x, b.structure, op, depth),
        else => {},
    }
    return ev.fail("{} {} {} not implemented", &.{ .{ .t = a }, .{ .s = op }, .{ .t = b } });
}

/// The order of two floats, a NaN being equal to a NaN and greater than every other float (upstream `StarlarkFloat::compare_impl`).
fn floatOrder(a: f64, b: f64) std.math.Order {
    if (std.math.isNan(a) or std.math.isNan(b)) return std.math.order(@intFromBool(std.math.isNan(a)), @intFromBool(std.math.isNan(b)));
    return std.math.order(a, b);
}

/// The order of two structs (upstream `Struct::compare`): the one with fewer fields first, else by their fields sorted by name: the
/// first pair of names that differ, else the first pair of values that differ.
fn compareStructs(ev: *Eval, x: *const Struct, y: *const Struct, op: []const u8, depth: usize) Error!std.math.Order {
    if (x.names.len != y.names.len) return std.math.order(x.names.len, y.names.len);
    const xs = try sortedFields(ev, x);
    const ys = try sortedFields(ev, y);
    for (xs, ys) |i, j| {
        const by_name = std.mem.order(u8, x.names[i], y.names[j]);
        if (by_name != .eq) return by_name;
        const p = x.values[i];
        const q = y.values[j];
        if (try equalsAt(ev, p, q, depth + 1)) continue;
        return compareAt(ev, p, q, op, depth + 1);
    }
    return .eq;
}

/// The indexes of the fields of `s`, sorted by their names.
fn sortedFields(ev: *Eval, s: *const Struct) Error![]usize {
    const order = try ev.arena.alloc(usize, s.names.len);
    for (order, 0..) |*o, i| o.* = i;
    std.mem.sort(usize, order, s, struct {
        fn less(c: *const Struct, i: usize, j: usize) bool {
            return std.mem.order(u8, c.names[i], c.names[j]) == .lt;
        }
    }.less);
    return order;
}

fn compareSlices(ev: *Eval, x: []const Value, y: []const Value, op: []const u8, depth: usize) Error!std.math.Order {
    for (x[0..@min(x.len, y.len)], y[0..@min(x.len, y.len)]) |p, q| {
        if (try equalsAt(ev, p, q, depth + 1)) continue;
        return compareAt(ev, p, q, op, depth + 1);
    }
    return std.math.order(x.len, y.len);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// str and repr.

/// `str(v)`: a string is itself, anything else its `repr`.
pub fn toStr(ev: *Eval, v: Value) Error![]const u8 {
    if (v == .string) return v.string;
    return toRepr(ev, v);
}

/// `repr(v)`.
pub fn toRepr(ev: *Eval, v: Value) Error![]const u8 {
    var out: Writer.Allocating = .init(ev.arena);
    writeRepr(&out.writer, v, 0) catch return ev.oom();
    return out.written();
}

/// Writes `str(v)`.
pub fn writeStr(w: *Writer, v: Value) Writer.Error!void {
    if (v == .string) return w.writeAll(v.string);
    return writeRepr(w, v, 0);
}

/// Writes `repr(v)`. A container met again inside itself, or nested past `max_nesting`, is written `...` (`[[...]]` for a list that
/// holds itself).
pub fn writeRepr(w: *Writer, v: Value, depth: usize) Writer.Error!void {
    if (depth == max_nesting) return w.writeAll("...");
    switch (v) {
        .none => try w.writeAll("None"),
        .bool => |b| try w.writeAll(if (b) "True" else "False"),
        .int => |i| try int.format(i, w),
        .float => |f| try writeFloat(w, f),
        .string => |s| try writeQuoted(w, s),
        .tuple => |t| {
            try w.writeByte('(');
            try writeItems(w, t, depth);
            if (t.len == 1) try w.writeByte(',');
            try w.writeByte(')');
        },
        .list => |l| {
            if (l.iterating == std.math.maxInt(u32)) return w.writeAll("[...]");
            try w.writeByte('[');
            // Marks the list as being written, so a list inside itself is written `[...]`.
            const saved = l.iterating;
            l.iterating = std.math.maxInt(u32);
            defer l.iterating = saved;
            try writeItems(w, l.items.items, depth);
            try w.writeByte(']');
        },
        .dict => |d| {
            if (d.iterating == std.math.maxInt(u32)) return w.writeAll("{...}");
            const saved = d.iterating;
            d.iterating = std.math.maxInt(u32);
            defer d.iterating = saved;
            try w.writeByte('{');
            for (d.map.keys(), d.map.values(), 0..) |k, x, i| {
                if (i != 0) try w.writeAll(", ");
                try writeRepr(w, k.value, depth + 1);
                try w.writeAll(": ");
                try writeRepr(w, x, depth + 1);
            }
            try w.writeByte('}');
        },
        .set => |s| {
            try w.writeAll("set([");
            for (s.map.keys(), 0..) |k, i| {
                if (i != 0) try w.writeAll(", ");
                try writeRepr(w, k.value, depth + 1);
            }
            try w.writeAll("])");
        },
        .function => |f| try w.print("<function {s}>", .{f.name}),
        .builtin => |b| try w.print("<built-in function {s}>", .{b.name}),
        .bound => |b| try w.print("<built-in method {s} of {s} value>", .{ b.method.name, b.receiver.typeName() }),
        .structure => |s| {
            const kind: []const u8 = if (s.kind == .structure) "struct" else "namespace";
            // A struct met again inside itself (through a list or a dict) is written `struct(...)`, as upstream writes it.
            if (s.writing) return w.print("{s}(...)", .{kind});
            if (s.kind == .structure) s.writing = true;
            defer s.writing = false;
            try w.print("{s}(", .{kind});
            try writeKeyed(w, s.names, s.values, depth);
            try w.writeByte(')');
        },
        .record_type => |t| {
            try w.writeAll("record(");
            for (t.names, t.fields, 0..) |n, f, i| {
                if (i != 0) try w.writeAll(", ");
                try w.print("{s}=", .{n});
                try writeField(w, f, depth);
            }
            try w.writeByte(')');
        },
        .record => |r| {
            try w.print("record[{s}](", .{r.ty.name orelse "anon"});
            try writeKeyed(w, r.ty.names, r.values, depth);
            try w.writeByte(')');
        },
        .field => |f| try writeField(w, f, depth),
        .enum_type => |t| {
            try w.writeAll("enum(");
            for (t.values, 0..) |x, i| {
                if (i != 0) try w.writeAll(", ");
                try writeQuoted(w, x.enum_value.value);
            }
            try w.writeByte(')');
        },
        .enum_value => |e| {
            // A value of an enum type no global names is written `enum()("x")`, as upstream writes it.
            try w.writeAll(e.ty.name orelse "enum()");
            try w.writeByte('(');
            try writeQuoted(w, e.value);
            try w.writeByte(')');
        },
        // As upstream's `Partial` displays itself: no space after a comma or a colon, the names unquoted.
        .partial => |p| {
            try w.writeAll("partial(");
            try writeRepr(w, p.func, depth + 1);
            try w.writeAll(", *[");
            for (p.positional, 0..) |x, i| {
                if (i != 0) try w.writeByte(',');
                try writeRepr(w, x, depth + 1);
            }
            try w.writeAll("], **{");
            for (p.named, 0..) |n, i| {
                if (i != 0) try w.writeByte(',');
                try w.print("{s}:", .{n.name});
                try writeRepr(w, n.value, depth + 1);
            }
            try w.writeAll("})");
        },
        // As upstream's `Display` for a range writes it: the start only when it is not 0, the step only when it is not 1.
        .range => |r| {
            try w.writeAll("range(");
            if (r.step != 1) {
                try w.print("{d}, {d}, {d}", .{ r.start, r.stop, r.step });
            } else if (r.start != 0) {
                try w.print("{d}, {d}", .{ r.start, r.stop });
            } else {
                try w.print("{d}", .{r.stop});
            }
            try w.writeByte(')');
        },
        .type => |t| try t.format(w),
        .host => |h| try h.kind.repr(h.ptr, w, depth),
    }
}

/// `name=value, ...`, each value by its `repr`.
fn writeKeyed(w: *Writer, names: []const []const u8, values: []const Value, depth: usize) Writer.Error!void {
    for (names, values, 0..) |n, x, i| {
        if (i != 0) try w.writeAll(", ");
        try w.print("{s}=", .{n});
        try writeRepr(w, x, depth + 1);
    }
}

/// `field(T)`, or `field(T, default)`.
fn writeField(w: *Writer, f: *const Field, depth: usize) Writer.Error!void {
    try w.writeAll("field(");
    try f.ty.format(w);
    if (f.default) |d| {
        try w.writeAll(", ");
        try writeRepr(w, d, depth + 1);
    }
    try w.writeByte(')');
}

fn writeItems(w: *Writer, xs: []const Value, depth: usize) Writer.Error!void {
    for (xs, 0..) |x, i| {
        if (i != 0) try w.writeAll(", ");
        try writeRepr(w, x, depth + 1);
    }
}

/// A float as starlark-rust writes one (float.zig).
pub fn writeFloat(w: *Writer, f: f64) Writer.Error!void {
    return float.writeCompact(w, f);
}

/// A string in double quotes, as starlark-rust's `repr` writes it: `\"`, `\\`, `\n`, `\r`, `\t`, other control characters as `\x..`.
pub fn writeQuoted(w: *Writer, s: []const u8) Writer.Error!void {
    try w.writeByte('"');
    for (s) |c| switch (c) {
        '"' => try w.writeAll("\\\""),
        '\\' => try w.writeAll("\\\\"),
        '\n' => try w.writeAll("\\n"),
        '\r' => try w.writeAll("\\r"),
        '\t' => try w.writeAll("\\t"),
        0...8, 11, 12, 14...31, 127 => try w.print("\\x{x:0>2}", .{c}),
        else => try w.writeByte(c),
    };
    try w.writeByte('"');
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Freezing.

/// Freezes `v` and everything it holds: a frozen list, dict or set refuses every change. A function's defaults and the variables it can
/// read are frozen with it, and so are the values a host's value holds (`HostKind.freeze`).
pub fn freeze(v: Value) void {
    switch (v) {
        .tuple => |t| for (t) |x| freeze(x),
        .list => |l| if (!l.frozen) {
            l.frozen = true;
            for (l.items.items) |x| freeze(x);
        },
        .dict => |d| if (!d.frozen) {
            d.frozen = true;
            for (d.map.keys(), d.map.values()) |k, x| {
                freeze(k.value);
                freeze(x);
            }
        },
        .set => |s| s.frozen = true,
        .structure => |s| for (s.values) |x| freeze(x),
        .record => |r| {
            freeze(.{ .record_type = r.ty });
            for (r.values) |x| freeze(x);
        },
        .record_type => |t| if (!t.frozen) {
            t.frozen = true;
            for (t.fields) |f| freeze(.{ .field = f });
        },
        .field => |f| if (f.default) |d| freeze(d),
        .partial => |p| {
            freeze(p.func);
            for (p.positional) |x| freeze(x);
            for (p.named) |n| freeze(n.value);
        },
        .bound => |b| freeze(b.receiver),
        .function => |f| if (!f.frozen) {
            f.frozen = true;
            for (f.defaults) |d| if (d) |x| freeze(x);
            var env = f.env;
            while (env) |e| : (env = e.parent) e.freeze();
        },
        .enum_type => |t| t.frozen = true,
        .enum_value => |e| e.ty.frozen = true,
        .host => |h| if (h.kind.freeze) |f| f(h.ptr),
        .none, .bool, .int, .float, .string, .builtin, .range, .type => {},
    }
}
