//! The attributes of an anon target (Buck2's app/buck2_anon_target/src/anon_targets.rs, `prepare_anon_target_data`, and
//! anon_target_attr_coerce.rs, anon_target_attr.rs and anon_target_attr_resolve.rs, at the commit engine/analysis/analysis.zig names):
//! the dict `anon_target(rule, attrs)` is given, checked against the rule's attributes, each value coerced to its attribute's type, and
//! written canonically into the bytes the anon target's digest is taken of (cache.zig).
//!
//! **The dict**, in its order: `name` is the anon target's name (`nameOf`); an implicit attribute (engine/rule's `isImplicit`) is refused,
//! ``Internal attribute `<k>` not allowed as argument to `anon_targets` ``; one the rule does not declare too, ``Unknown attribute
//! `<k>` ``. Then each attribute the rule declares that is not implicit, in the rule's order (sorted by name), takes the value given,
//! coerced (`coerce`), or else its default (`fromDefault`), or is refused: ``Missing attribute `<k>` ``. A coercion that fails is
//! refused as ``Error coercing attribute `<k>`\n\nCaused by:\n    <why>``: the attribute is named.
//!
//! **The name** is `anon//:<rule name>` when none is given. A string is read as a target label, `cell//package:name`, with the cell
//! `anon` when none is written (`//pkg:x` is `anon//pkg:x`); any other text is refused, ``\`name\` attribute must be a valid target label,
//! got `<text>` ``. A `Label` (`ctx.label`) gives its target. Any other value is refused, ``Invalid `name` attribute, must be a label or
//! a string, got `<repr>` of type `<type>` ``.
//!
//! **Coercion** (Buck2's `coerce_item`), by the attribute's type; a value of another kind is refused as ``Expected value of type `<want>`,
//! got value with type `<type>` (value was `<repr>`)``:
//!
//! | type | takes | gives |
//! |---|---|---|
//! | `any` | None, a bool, an int, a string, a list, a tuple, a dict (each item as `any`) | the same; any other value is refused, ``Cannot coerce value of type `<type>` to any: `<repr>` `` (see below) |
//! | `bool`, `int`, `string` | a value of that type | it |
//! | `enum` | a string, lowercased, one of the variants: else ``enum called with `<s>`, only allowed: `a`, `b` `` | the variant |
//! | `list` | a list or a tuple | a list |
//! | `tuple` | a list or a tuple of at most as many items as the type (``Tuple of at most length <n>``), padded with None | a tuple |
//! | `dict` | a dict, its items in its order, or sorted by key when the type says `sorted` | a dict |
//! | `one_of` | what the first alternative that takes it takes: else its error when there is one alternative, ``Used one_of with an empty list.`` for none, ``one_of fails, the errors against each alternative in turn were:\n<each>`` | that |
//! | `option` | None, or what the inner type takes | that |
//! | `dep`, `exec_dep` | a `Dependency`, or another anon target's request (an `AnonTarget` of the same job) | it; for a request, a `Dependency` on the providers of that anon target, labelled with its name in the configuration `<unspecified>`, which its analysis gives before this one's (cache.zig) |
//! | `toolchain_dep` | nothing: ``\`transition_dep\`, and \`toolchain_dep\` are not supported. By design, anon targets do not support configurations/transitions.`` | |
//! | `source` | a promise artifact (any assertion it carries kept), or a source or bound output artifact | it, without its associated artifacts (Buck2's `get_bound_artifact`) |
//! | `arg` | a `ResolvedStringWithMacros` of an `attrs.arg(anon_target_compatible = True)` (else ``Arg attribute must have `anon_target_compatible` set to `True` ``), or a string | it |
//! | `label` | a `ProvidersLabel` or a `TargetLabel` | a `ProvidersLabel` |
//! | any other (`transition_dep`, `query`, `plugin_dep`) | nothing: ``Attr value of type `<type>` not supported`` | |
//!
//! Buck2 takes any other value for `any` with a deprecation warning, as its `str()`; the engine has no warnings and refuses it: a
//! function, a provider or a struct given to an anon target would be a value its digest cannot name.
//!
//! **Defaults** (Buck2's `from_attr_ref`): a default of `any`, `bool`, `int`, `string`, `enum`, `list`, `tuple`, `dict`, `option` or
//! `one_of` holding such is the anon target's value; any other is refused, ``Anon targets do not support default values for `<type>`,
//! specify `<k>` explicitly``, the type being the innermost one refused.
//!
//! **The encoding** names each value by its kind and content, length-prefixed: equal attributes give equal bytes, and equal bytes give
//! equal `ctx.attrs` (a dependency by its label, a request by the digest of its anon target's key, an artifact by its identity, an
//! `arg` by its text). It holds each attribute's name.
//!
//! A request as an attribute is not in Buck2, whose anon target's attributes are plain values, labels and artifacts: a chain of
//! requests there takes one `map` of a promise for each link, here none (docs/design/cargo-units.md, section 3.6).
//!
//! **References.** Four kinds of value are written by what names them in this job, not by what they hold: a dependency by its configured
//! label, a request by the digest of its anon target's key (which holds that anon target's name), a source or bound output artifact by its
//! identity, a promise artifact by its promise's id. `Coerced.references` holds each, in the order written, with the bytes of `encoding`
//! that name it: the key a store keeps an anon target's result under (engine/key's anon_key.zig) writes each of them by its content in
//! their place, so that it holds no name.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const labels = @import("labels");
const analysis = @import("analysis");
const rule_mod = @import("rule");
const attrs = @import("attrs");
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const AttrType = attrs.AttrType;
const NodeValue = attrs.NodeValue;
const Artifact = analysis.Artifact;
const Promised = analysis.artifact.Promised;
const Dependency = analysis.collection.Dependency;
const Entry = @import("cache.zig").Entry;
const AnonTarget = @import("registry.zig").AnonTarget;

/// The attributes of one anon target, coerced.
pub const Coerced = struct {
    /// The anon target's name.
    name: labels.Label,
    /// The rule's attributes that are not implicit, in its order, and the value of each.
    names: []const []const u8,
    values: []const Value,
    /// The canonical bytes of the attributes (the file comment).
    encoding: []const u8,
    /// The promise artifacts given, at any depth, in order: the anon target's analysis checks each once the anon target that promised it
    /// is analysed.
    promised: []const *const Promised,
    /// The requests given as dependencies, at any depth, in order: the anon target's analysis analyses each first (cache.zig).
    requests: []const Request = &.{},
    /// Each value of `encoding` written by what names it in this job (the file comment), in order.
    references: []const Reference = &.{},
};

/// A value among the attributes written by what names it in this job (the file comment): the bytes `encoding[start..end]` that name it
/// (a string, `<length>:<bytes>`), and what it is.
pub const Reference = struct {
    start: usize,
    end: usize,
    what: What,

    pub const What = union(enum) {
        /// A configured target's providers, written by its configured label.
        dependency: *const Dependency,
        /// Another anon target's request, written by the digest of its key.
        request: *Entry,
        /// A source or a bound output artifact, written by its identity (`Artifact.key`).
        artifact: *const Artifact,
        /// A promise artifact, written by its promise's id.
        promise: *const Promised,
    };
};

/// Another anon target's request given as a dependency: its entry, and the `Dependency` among the attributes, whose providers its
/// analysis sets.
pub const Request = struct {
    entry: *Entry,
    dependency: *Dependency,
};

/// The providers of a request's `Dependency` until its anon target is analysed: none.
const unresolved: analysis.Collection = .{ .providers = &.{} };

/// The attributes `given` (a dict) of an anon target of `rule`, checked and coerced (the file comment).
pub fn coerceAll(ev: *Eval, rule: *const rule_mod.spec.Rule, given: *eval.value.Dict) Error!Coerced {
    var name: ?labels.Label = null;
    var provided: std.ArrayList(eval.value.Named) = .empty;
    for (given.map.keys(), given.map.values()) |k, v| {
        // The caller checked that each key is a string.
        const key = k.value.string;
        if (std.mem.eql(u8, key, "name")) {
            name = try nameOf(ev, v);
        } else if (rule_mod.spec.isImplicit(key)) {
            return ev.fail("Internal attribute `{}` not allowed as argument to `anon_targets`", &.{.{ .s = key }});
        } else if (rule.index(key) == null) {
            return ev.fail("Unknown attribute `{}`", &.{.{ .s = key }});
        } else try provided.append(ev.arena, .{ .name = key, .value = v });
    }
    var c: Coercer = .{ .ev = ev };
    var names: std.ArrayList([]const u8) = .empty;
    var values: std.ArrayList(Value) = .empty;
    for (rule.spec) |e| {
        if (rule_mod.spec.isImplicit(e.name)) continue;
        c.str(e.name);
        const v = for (provided.items) |p| {
            if (std.mem.eql(u8, p.name, e.name)) break c.coerce(e.attr.ty, p.value) catch |err| {
                if (err != error.Starlark) return err;
                return ev.fail("Error coercing attribute `{}`\n\nCaused by:\n    {}", &.{ .{ .s = e.name }, .{ .s = ev.failure.message } });
            };
        } else if (e.attr.default) |d| try c.fromDefault(e.name, e.attr.ty, d) else {
            return ev.fail("Missing attribute `{}`", &.{.{ .s = e.name }});
        };
        try names.append(ev.arena, e.name);
        try values.append(ev.arena, v);
    }
    if (c.refused) return error.OutOfMemory;
    return .{
        .name = name orelse .{ .cell = "anon", .package = "", .name = rule.name.? },
        .names = names.items,
        .values = values.items,
        .encoding = c.enc.items,
        .promised = c.promised.items,
        .requests = c.requests.items,
        .references = c.references.items,
    };
}

/// The name `v` gives an anon target (the file comment).
fn nameOf(ev: *Eval, v: Value) Error!labels.Label {
    if (analysis.label.Label.fromValue(v)) |l| if (l.form == .providers) {
        var t = l.of.label;
        t.sub = &.{};
        return t;
    };
    if (v != .string) {
        return ev.fail("Invalid `name` attribute, must be a label or a string, got `{}` of type `{}`", &.{ .{ .v = v }, .{ .t = v } });
    }
    var failure: labels.Failure = .{};
    const w = labels.label.parsePattern(ev.arena, v.string, .absolute, &failure) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        return badName(ev, v.string);
    };
    if (w.kind != .target or w.kind.target.sub.len != 0) return badName(ev, v.string);
    // `.absolute` refuses a pattern without `//`, so the cell is given: empty when the name starts `//`.
    const cell = w.cell.?;
    return .{ .cell = if (cell.len == 0) "anon" else cell, .package = w.package, .name = w.kind.target.name };
}

/// The refusal of `text` as the name of an anon target.
fn badName(ev: *Eval, text: []const u8) Error {
    return ev.fail("`name` attribute must be a valid target label, got `{}`", &.{.{ .s = text }});
}

/// The refusal of `v` as a value of the type Buck2 writes `want`.
fn typeError(ev: *Eval, want: []const u8, v: Value) Error {
    return ev.fail("Expected value of type `{}`, got value with type `{}` (value was `{}`)", &.{ .{ .s = want }, .{ .t = v }, .{ .v = v } });
}

/// The text of `ty`, as Buck2 displays an attribute type.
fn typeText(ev: *Eval, ty: *const AttrType) Error![]const u8 {
    return std.fmt.allocPrint(ev.arena, "{f}", .{ty.*});
}

/// `n` in decimal, in the end of `buf` (20 digits hold any `usize`).
fn decimal(buf: *[20]u8, n: usize) []const u8 {
    var i: usize = buf.len;
    var x = n;
    while (true) {
        i -= 1;
        buf[i] = '0' + @as(u8, @intCast(x % 10));
        x /= 10;
        if (x == 0) return buf[i..];
    }
}

const Coercer = struct {
    ev: *Eval,
    enc: std.ArrayList(u8) = .empty,
    promised: std.ArrayList(*const Promised) = .empty,
    requests: std.ArrayList(Request) = .empty,
    references: std.ArrayList(Reference) = .empty,
    /// Set once an append to `enc` was refused, after which `coerceAll` fails with `error.OutOfMemory`: `str` and `tag` cannot fail, so a
    /// refused append is one error arm (`put`) rather than one at each write.
    refused: bool = false,

    fn put(c: *Coercer, bytes: []const u8) void {
        c.enc.appendSlice(c.ev.arena, bytes) catch {
            c.refused = true;
        };
    }

    /// Writes the string `s`, length first: `<length>:<s>`.
    fn str(c: *Coercer, s: []const u8) void {
        var buf: [20]u8 = undefined;
        c.put(decimal(&buf, s.len));
        c.put(":");
        c.put(s);
    }

    /// Writes the string `s` (`str`) as a reference to `what`.
    fn ref(c: *Coercer, s: []const u8, what: Reference.What) Allocator.Error!void {
        const start = c.enc.items.len;
        c.str(s);
        try c.references.append(c.ev.arena, .{ .start = start, .end = c.enc.items.len, .what = what });
    }

    /// Writes the tag `t` and the count `n`: `<t><n>;`.
    fn tag(c: *Coercer, t: u8, n: usize) void {
        var buf: [20]u8 = undefined;
        c.put(&.{t});
        c.put(decimal(&buf, n));
        c.put(";");
    }

    /// The value of `v` coerced to `ty` (the file comment).
    fn coerce(c: *Coercer, ty: *const AttrType, v: Value) Error!Value {
        const ev = c.ev;
        switch (ty.*) {
            .any => return c.any(v),
            .bool => if (v == .bool) return c.plain(v),
            .int => if (v == .int) return c.plain(v),
            .string => if (v == .string) return c.plain(v),
            .enumeration => |variants| if (v == .string) {
                const lower = try std.ascii.allocLowerString(ev.arena, v.string);
                for (variants) |x| if (std.mem.eql(u8, x, lower)) {
                    c.tag('E', 0);
                    c.str(x);
                    return .{ .string = x };
                };
                var allowed: std.ArrayList(u8) = .empty;
                for (variants, 0..) |x, i| try allowed.print(ev.arena, "{s}`{s}`", .{ if (i == 0) "" else ", ", x });
                return ev.fail("enum called with `{}`, only allowed: {}", &.{ .{ .s = lower }, .{ .s = allowed.items } });
            },
            .list => |inner| if (itemsOf(v)) |xs| {
                c.tag('L', xs.len);
                const l = try eval.ops.newList(ev, xs.len);
                for (xs) |x| l.items.appendAssumeCapacity(try c.coerce(inner, x));
                return .{ .list = l };
            },
            .tuple => |types| if (itemsOf(v)) |xs| {
                if (xs.len > types.len) return typeError(ev, try std.fmt.allocPrint(ev.arena, "Tuple of at most length {d}", .{types.len}), v);
                c.tag('U', types.len);
                const out = try ev.arena.alloc(Value, types.len);
                for (types, out, 0..) |t, *o, i| o.* = try c.coerce(t, if (i < xs.len) xs[i] else .none);
                return .{ .tuple = out };
            },
            .dict => |d| if (v == .dict) {
                const keys = try ev.arena.alloc(Value, v.dict.map.count());
                const items = try ev.arena.alloc(Value, keys.len);
                for (v.dict.map.keys(), v.dict.map.values(), keys, items) |k, x, *ko, *xo| {
                    ko.* = k.value;
                    xo.* = x;
                }
                if (d.sorted) try sortByKey(ev, keys, items);
                c.tag('D', keys.len);
                const out = try eval.ops.newDict(ev);
                for (keys, items) |k, x| {
                    const key = try c.coerce(d.key, k);
                    try out.put(ev, key, try c.coerce(d.value, x));
                }
                return .{ .dict = out };
            },
            .one_of => |alternatives| return c.oneOf(alternatives, v),
            .option => |inner| {
                if (v == .none) return c.plain(v);
                return c.coerce(inner, v);
            },
            .dep => |d| {
                const dep = Dependency.fromValue(v);
                const request = AnonTarget.fromValue(v);
                if (dep == null and request == null) return typeError(ev, "dependency", v);
                if (d.kind == .toolchain_dep) return ev.fail("`transition_dep`, and `toolchain_dep` are not supported. By design, anon targets do not support configurations/transitions.", &.{});
                if (dep) |x| {
                    c.tag('P', 0);
                    try c.ref(x.label.text, .{ .dependency = x });
                    return v;
                }
                const e = request.?.entry;
                c.tag('Q', 0);
                try c.ref(&e.digest, .{ .request = e });
                const l = try analysis.label.make(ev.arena, .providers, .{ .label = e.coerced.name, .cfg = .{ .name = "<unspecified>" } });
                const y = try ev.arena.create(Dependency);
                y.* = .{ .label = analysis.label.Label.fromValue(l).?, .collection = &unresolved };
                try c.requests.append(ev.arena, .{ .entry = e, .dependency = y });
                return y.toValue();
            },
            .source => if (Artifact.fromValue(v)) |x| {
                if (x.base == .promise) {
                    const p = x.base.promise;
                    c.tag('R', @intFromBool(p.content_based));
                    try c.ref(p.promise.id, .{ .promise = p });
                    c.str(p.short_path orelse "\x00");
                    try c.promised.append(ev.arena, p);
                    return analysis.artifact.promiseValue(ev.arena, .{ .promise = p.promise, .declared_at = null, .short_path = p.short_path, .content_based = p.content_based });
                }
                const bound = (try analysis.artifact.input(ev, v)).?;
                c.tag('A', 0);
                try c.ref(bound.key, .{ .artifact = bound });
                // Buck2 gives it without its associated artifacts (`get_bound_artifact`).
                if (bound.associated.len == 0) return bound.toValue();
                return (try analysis.artifact.withAssociated(ev.arena, bound, &.{})).toValue();
            },
            .arg => if (analysis.macros.Resolved.fromValue(v)) |r| {
                if (!r.anon_target_compatible) return ev.fail("Arg attribute must have `anon_target_compatible` set to `True`", &.{});
                c.tag('G', 0);
                c.str(try eval.value.toRepr(ev, v));
                return v;
            } else if (v == .string) return c.plain(v),
            .label => if (analysis.label.Label.fromValue(v)) |l| if (l.form == .unconfigured or l.form == .target) {
                const made = try analysis.label.make(ev.arena, .unconfigured, l.of);
                c.tag('B', 0);
                c.str(analysis.label.Label.fromValue(made).?.text);
                return made;
            },
            .transition_dep, .query, .plugin_dep => return ev.fail("Attr value of type `{}` not supported", &.{.{ .s = try typeText(ev, ty) }}),
        }
        return typeError(ev, switch (ty.*) {
            .bool => "bool",
            .int => "int",
            .string, .enumeration => "string",
            .list => "list",
            .tuple => "tuple",
            .dict => "dict",
            .source => "artifact",
            .arg => "resolved_macro",
            else => "providers_label or target_label",
        }, v);
    }

    /// A value written as itself: None, a bool, an int or a string.
    fn plain(c: *Coercer, v: Value) Error!Value {
        switch (v) {
            .none => c.tag('N', 0),
            .bool => |b| c.tag(if (b) 'T' else 'F', 0),
            .int => {
                c.tag('I', 0);
                c.str(try eval.value.toRepr(c.ev, v));
            },
            else => {
                c.tag('S', 0);
                c.str(v.string);
            },
        }
        return v;
    }

    /// `v` coerced to `any` (Buck2's `to_anon_target_any`).
    fn any(c: *Coercer, v: Value) Error!Value {
        const ev = c.ev;
        switch (v) {
            .none, .bool, .int, .string => return c.plain(v),
            .dict => |d| {
                c.tag('D', d.map.count());
                const out = try eval.ops.newDict(ev);
                for (d.map.keys(), d.map.values()) |k, x| {
                    const key = try c.any(k.value);
                    try out.put(ev, key, try c.any(x));
                }
                return .{ .dict = out };
            },
            .tuple => |xs| {
                c.tag('U', xs.len);
                const out = try ev.arena.alloc(Value, xs.len);
                for (xs, out) |x, *o| o.* = try c.any(x);
                return .{ .tuple = out };
            },
            .list => |l| {
                const xs = l.items.items;
                c.tag('L', xs.len);
                const out = try eval.ops.newList(ev, xs.len);
                for (xs) |x| out.items.appendAssumeCapacity(try c.any(x));
                return .{ .list = out };
            },
            else => return ev.fail("Cannot coerce value of type `{}` to any: `{}`", &.{ .{ .t = v }, .{ .v = v } }),
        }
    }

    /// `v` coerced to the first of `alternatives` that takes it (Buck2's `to_anon_target_one_of`); what a refused alternative wrote is
    /// taken back.
    fn oneOf(c: *Coercer, alternatives: []const *const AttrType, v: Value) Error!Value {
        const ev = c.ev;
        const written = c.enc.items.len;
        const given = c.promised.items.len;
        const asked = c.requests.items.len;
        const named = c.references.items.len;
        var errors: std.ArrayList([]const u8) = .empty;
        for (alternatives, 0..) |t, i| {
            c.tag('O', i);
            if (c.coerce(t, v)) |x| return x else |e| if (e != error.Starlark) return e;
            try errors.append(ev.arena, ev.failure.message);
            c.enc.shrinkRetainingCapacity(written);
            c.promised.shrinkRetainingCapacity(given);
            c.requests.shrinkRetainingCapacity(asked);
            c.references.shrinkRetainingCapacity(named);
        }
        if (errors.items.len == 0) return ev.fail("Used one_of with an empty list.", &.{});
        if (errors.items.len == 1) return ev.fail("{}", &.{.{ .s = errors.items[0] }});
        return ev.fail("one_of fails, the errors against each alternative in turn were:\n{}", &.{.{ .s = try std.mem.join(ev.arena, "\n", errors.items) }});
    }

    /// The value of the default `d` of the attribute `name` of type `ty` (the file comment).
    fn fromDefault(c: *Coercer, name: []const u8, ty: *const AttrType, d: NodeValue) Error!Value {
        const ev = c.ev;
        switch (ty.*) {
            .any => switch (d) {
                .none => return c.plain(.none),
                .bool => |b| return c.plain(.{ .bool = b }),
                .int => |i| return c.plain(Value.of(i)),
                .string => |s| return c.plain(.{ .string = s }),
                .list, .tuple => |xs| {
                    c.tag(if (d == .list) 'L' else 'U', xs.len);
                    const out = try ev.arena.alloc(Value, xs.len);
                    for (xs, out) |x, *o| o.* = try c.fromDefault(name, ty, x);
                    return listOrTuple(ev, d == .list, out);
                },
                .dict => |es| return c.defaultDict(name, ty, ty, es),
                else => {},
            },
            .bool => if (d == .bool) return c.plain(.{ .bool = d.bool }),
            .int => if (d == .int) return c.plain(Value.of(d.int)),
            .string => if (d == .string) return c.plain(.{ .string = d.string }),
            .enumeration => if (d == .enum_variant) {
                c.tag('E', 0);
                c.str(d.enum_variant);
                return .{ .string = d.enum_variant };
            },
            .list => |inner| if (d == .list) {
                c.tag('L', d.list.len);
                const out = try ev.arena.alloc(Value, d.list.len);
                for (d.list, out) |x, *o| o.* = try c.fromDefault(name, inner, x);
                return listOrTuple(ev, true, out);
            },
            // A default of a tuple has as many items as its type (engine/attrs pads a shorter one).
            .tuple => |types| if (d == .tuple) {
                c.tag('U', d.tuple.len);
                const out = try ev.arena.alloc(Value, d.tuple.len);
                for (d.tuple, types, out) |x, t, *o| o.* = try c.fromDefault(name, t, x);
                return .{ .tuple = out };
            },
            .dict => |t| if (d == .dict) return c.defaultDict(name, t.key, t.value, d.dict),
            // engine/attrs takes no default of an option but None.
            .option => return c.plain(.none),
            .one_of => |alternatives| if (d == .one_of) {
                c.tag('O', d.one_of.index);
                return c.fromDefault(name, alternatives[d.one_of.index], d.one_of.value.*);
            },
            else => {},
        }
        return ev.fail("Anon targets do not support default values for `{}`, specify `{}` explicitly", &.{ .{ .s = try typeText(ev, ty) }, .{ .s = name } });
    }

    fn defaultDict(c: *Coercer, name: []const u8, key: *const AttrType, value: *const AttrType, es: []const attrs.node_value.Entry) Error!Value {
        const ev = c.ev;
        c.tag('D', es.len);
        const out = try eval.ops.newDict(ev);
        for (es) |e| {
            const k = try c.fromDefault(name, key, e.key);
            try out.put(ev, k, try c.fromDefault(name, value, e.value));
        }
        return .{ .dict = out };
    }
};

/// The items of `v` when it is a list or a tuple, else null.
fn itemsOf(v: Value) ?[]const Value {
    return switch (v) {
        .list => |l| l.items.items,
        .tuple => |t| t,
        else => null,
    };
}

/// A list (`list`) or a tuple of `xs`.
fn listOrTuple(ev: *Eval, list: bool, xs: []const Value) Error!Value {
    if (!list) return .{ .tuple = xs };
    const l = try eval.ops.newList(ev, xs.len);
    l.items.appendSliceAssumeCapacity(xs);
    return .{ .list = l };
}

/// Sorts `keys`, and `items` with them, by Starlark's order of the keys; two keys that have no order keep theirs (Buck2: they compare
/// equal).
fn sortByKey(ev: *Eval, keys: []Value, items: []Value) Error!void {
    var i: usize = 1;
    while (i < keys.len) : (i += 1) {
        var j = i;
        while (j > 0) : (j -= 1) {
            const order = eval.value.compare(ev, keys[j - 1], keys[j], "<") catch |e| if (e == error.Starlark) std.math.Order.eq else return e;
            if (order != .gt) break;
            std.mem.swap(Value, &keys[j - 1], &keys[j]);
            std.mem.swap(Value, &items[j - 1], &items[j]);
        }
    }
}
