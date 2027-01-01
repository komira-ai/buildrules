//! A transition applied to a configuration (Buck2's `do_apply_transition` and `call_transition_function`,
//! app/buck2_transition/src/transition/calculation_apply_transition.rs at the commit config.zig names), with Buck2's texts.
//!
//! The transition's `impl` (engine/attrs's transition.zig) is called, in the session of the package that made the transition, with:
//!
//! - `platform`: the configuration as a `PlatformInfo` (Buck2's `PlatformInfo::from_configuration`): its `label`, and a
//!   `ConfigurationInfo` whose `constraints` map each setting's label to its `ConstraintValueInfo(setting = ConstraintSettingInfo(label),
//!   label)`, `values` and `root_values` empty. A built-in configuration has no data: ``Attempted to access the configuration data for
//!   the <unspecified> platform. ...``, Buck2's words;
//! - `refs` (not for a transition a target defines, whose `impl` takes no `refs`: Buck2 passes it only to a transition object): a struct
//!   of the providers of each target `refs` names (`refs.cpu[ConstraintSettingInfo]`): a `constraint_setting`'s
//!   `ConstraintSettingInfo`, a `constraint_value`'s `ConstraintValueInfo` and `ConfigurationInfo`, a `config_setting`'s
//!   `ConfigurationInfo`, a `platform`'s `PlatformInfo`; the providers of another target come from an analysis, which the engine does
//!   not run, and are refused;
//! - `attrs`, when the transition names attributes: a struct of the target's value for each, resolved for the configuration (`None` for
//!   an attribute its rule does not have): `None`, a bool, an int, a string (an enum's variant, an `attrs.arg`'s text, a label's text),
//!   a list, a tuple or a dict of them. A source file is refused, ``Source path `<path>` cannot be used in attributes referenced in
//!   transition``, Buck2's words.
//!
//! A label is a value of type `TargetLabel`, one per label in a graph (`labelValue`), so that two of the same label are equal and the
//! same key of a dict; it has `cell`, `package` and `name`, and its `repr` is its text.
//!
//! What `impl` returns: a `PlatformInfo`, or, for a split transition, a dict of `str` to `PlatformInfo` (one configuration each, sorted
//! by key); else ``transition function not marked as `split` must return a `PlatformInfo` `` or ``transition function marked `split`
//! must return a dict of `str` to `PlatformInfo` ``. A `PlatformInfo` is read as a configuration: its `label` (a string Buck2 takes as a
//! configuration's label, data.zig's `check`) and its `ConfigurationInfo`, each key of whose `constraints` must be the label of its
//! value's setting (``key `<k>` in constraints dict does not match constraint value `<v>` ``) and whose `values` and `root_values` must
//! be empty (`` `ConfigurationInfo` cannot have buckconfigs or root buckconfigs when it is used to create a platform ``).
//!
//! When the host's own providers are in the files' globals (engine/analysis's natives replace providers.zig's), the `platform` given
//! is still providers.zig's instance, which that module's `PlatformInfo` annotation admits, and a provider of that module indexes a
//! target's providers by the type it names; what `impl` returns made by that module's `PlatformInfo(...)` is read as providers.zig's
//! (`adopt`: a `PlatformInfo`, `ConfigurationInfo`, `ConstraintSettingInfo` or `ConstraintValueInfo` of another module, and the keys
//! and values of a dict, are made again as providers.zig's, each dict and instance once however many times it is reached; one that
//! lacks a field of its provider is refused, ``The `<provider>` another module made has no field `<field>` ``). A `TargetLabel` or a
//! `ProvidersLabel` another module made (the labels of the providers a transition target's analysis gives, which the `impl` of its
//! `TransitionInfo` holds) is read as this module's label of its `cell`, `package`, `name` and `sub_target`; inside the `impl`, the
//! evaluator already takes it for this module's label of the same text as a key of a dict, as Buck2 has one `TargetLabel`.
//!
//! A transition that is not split is applied again to what it returned, and must return the same configuration (Buck2's check that it
//! is idempotent): else ``transition applied again to transition output did not produce identical `PlatformInfo`, the diff:``, then
//! Buck2's diff, a line `- label: <a>` and `+ label: <b>` when the labels differ, then for each setting in Buck2's order whose value
//! differs `- constraint: <setting> -> <value>` and `+ constraint: ...` (one side only when the other has none). A transition that
//! returns its input is applied as a no-op by configured.zig.
//!
//! A refusal is ``Error computing transition `<id> (<configuration>)` ``, then a line with the cause (the interpreter's error as it
//! renders it). What a transition gives is computed once per graph for each transition (by its id: every package that loads its file
//! makes an object of its own), configuration and attribute values (Buck2's `TransitionKey`): a second edge asking for it calls no
//! `impl` (`Graph.impl_calls` counts the calls).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const labels = @import("labels");
const attrs = @import("attrs");
const data = @import("data.zig");
const rules = @import("rules.zig");
const graph = @import("graph.zig");
const providers = @import("providers.zig");
const Graph = graph.Graph;
const Error = graph.Error;
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const EvalError = eval.interp.Error;
const NodeValue = attrs.NodeValue;
const Transition = attrs.transition.Transition;
const Session = eval.module.Session;

/// What a transition gives for a configuration.
pub const Applied = union(enum) {
    one: *const data.Configuration,
    split: []const Split,
};

/// One configuration of a split transition: its key, and the configuration.
pub const Split = struct { key: []const u8, cfg: *const data.Configuration };

/// `tr` applied to `cfg`, `values` the target's resolved value of each attribute the transition names (null for one its rule does not
/// have), in the order it names them: computed once per graph for each transition, configuration and values (the file comment).
pub fn apply(g: *Graph, tr: *const Transition, cfg: *const data.Configuration, values: []const ?NodeValue) Error!Applied {
    const a = g.a;
    var key: std.Io.Writer.Allocating = .init(a);
    key.writer.print("{f}\x00{s}", .{ tr, try cfg.text(a) }) catch return error.OutOfMemory;
    for (values) |v| {
        key.writer.writeByte(0) catch return error.OutOfMemory;
        if (v) |x| x.writeCanonical(&key.writer) catch return error.OutOfMemory;
    }
    if (g.transitions.get(key.written())) |known| return known;
    const got = try compute(g, tr, cfg, values);
    try g.transitions.put(a, key.written(), got);
    return got;
}

fn compute(g: *Graph, tr: *const Transition, cfg: *const data.Configuration, values: []const ?NodeValue) Error!Applied {
    const a = g.a;
    const header = try std.fmt.allocPrint(a, "Error computing transition `{f} ({s})`", .{ tr, try cfg.text(a) });
    const bound = switch (cfg.*) {
        .bound => cfg,
        .builtin => |b| return g.refuse("{s}\nAttempted to access the configuration data for the {s} platform. This platform is used when the global default platform is unspecified and in that case configuration features (like `select()`) are unsupported.", &.{ header, b.label() }),
    };
    var c: Call = .{ .g = g, .tr = tr, .header = header, .session = tr.session };
    const ev = c.session.host(@constCast(tr.module)) catch |e| return c.lift(e);
    const refs: ?Value = if (tr.target == null) (c.refsValue(ev) catch |e| return c.lift(e)) else null;
    const attrs_value: ?Value = if (tr.attrs) |names| (c.attrsValue(ev, names, values) catch |e| return c.lift(e)) else null;
    const first = adopt(g, ev, try c.call(bound, refs, attrs_value, "")) catch |e| return c.lift(e);
    if (tr.split) {
        const d = if (first == .dict) first.dict else return g.refuse("{s}\n{s}", &.{ header, "transition function marked `split` must return a dict of `str` to `PlatformInfo`" });
        const out = try a.alloc(Split, d.map.count());
        for (d.map.keys(), d.map.values(), out) |k, v, *o| {
            if (k.value != .string or providers.Instance.of(v, providers.named("PlatformInfo")) == null) return g.refuse("{s}\n{s}", &.{ header, "transition function marked `split` must return a dict of `str` to `PlatformInfo`" });
            const held = try a.create(data.Configuration);
            held.* = try platformConfiguration(g, header, v);
            o.* = .{ .key = try a.dupe(u8, k.value.string), .cfg = held };
        }
        std.mem.sort(Split, out, {}, splitLess);
        return .{ .split = out };
    }
    if (providers.Instance.of(first, providers.named("PlatformInfo")) == null) return g.refuse("{s}\n{s}", &.{ header, "transition function not marked as `split` must return a `PlatformInfo`" });
    const new = try a.create(data.Configuration);
    new.* = try platformConfiguration(g, header, first);
    const again = adopt(g, ev, try c.call(new, refs, attrs_value, "applying transition again on transition output: ")) catch |e| return c.liftWith(e, "applying transition again on transition output: ");
    if (providers.Instance.of(again, providers.named("PlatformInfo")) == null) return g.refuse("{s}\napplying transition again on transition output: {s}", &.{ header, "transition function not marked as `split` must return a `PlatformInfo`" });
    const second = try platformConfiguration(g, header, again);
    if (!new.eql(second)) {
        return g.refuse("{s}\ntransition applied again to transition output did not produce identical `PlatformInfo`, the diff:\n{s}", &.{ header, try diff(a, new, &second) });
    }
    return .{ .one = new };
}

/// The providers `adopt` reads from another module's instances: a `PlatformInfo` and what it holds.
const adoptable = [_]*const providers.Provider{ providers.named("ConfigurationInfo"), providers.named("ConstraintSettingInfo"), providers.named("ConstraintValueInfo"), providers.named("PlatformInfo") };

/// `v`, with each instance of a provider of `adoptable` that another module made (engine/analysis's: a host value whose type is named
/// as the provider and whose attributes are its fields) made again as providers.zig's instance of it, and each label another module made
/// (`foreignLabel`) this module's label of the graph `g` (`labelValue`), so that what an `impl` returns is read the one way whichever
/// module's `PlatformInfo(...)` it called and whichever module's labels it holds; the keys and values of a dict are adopted, to
/// `max_nesting` levels, and any other value is `v`. A dict or instance reached again (a dict whose entries share a child, or one that
/// holds itself) is adopted once (`Adopted`), so the walk reads each value `v` holds once. An instance of another module that lacks a
/// field of its provider is refused.
fn adopt(g: *Graph, ev: *Eval, v: Value) EvalError!Value {
    var seen: Adopted = .{};
    return adoptIn(g, ev, &seen, v, 0);
}

/// What `adopt` made of each dict and instance of another module it reached, by the address of the value it read (and, for an
/// instance, of its kind). A copy is kept before what it holds is adopted, so a dict that holds itself is adopted as a dict that holds
/// itself.
const Adopted = std.AutoHashMapUnmanaged(AdoptKey, Value);

/// The address of a dict and 0, or of an instance and of its kind.
const AdoptKey = struct { usize, usize };

fn adoptIn(g: *Graph, ev: *Eval, seen: *Adopted, v: Value, depth: usize) EvalError!Value {
    if (depth == eval.value.max_nesting) return v;
    if (try foreignLabel(g, ev, v)) |l| return labelValue(g, l);
    const p = foreignProvider(v);
    if (v != .dict and p == null) return v;
    const key: AdoptKey = if (p == null) .{ @intFromPtr(v.dict), 0 } else .{ @intFromPtr(v.host.ptr), @intFromPtr(v.host.kind) };
    if (seen.get(key)) |known| return known;
    if (p) |provider| return adoptInstance(g, ev, seen, key, v, provider, depth);
    return adoptDict(g, ev, seen, key, v.dict, depth);
}

fn adoptDict(g: *Graph, ev: *Eval, seen: *Adopted, key: AdoptKey, d: *eval.value.Dict, depth: usize) EvalError!Value {
    const out = try emptyDict(ev);
    try seen.put(ev.arena, key, out);
    for (d.map.keys(), d.map.values()) |k, x| try out.dict.put(ev, try adoptIn(g, ev, seen, k.value, depth + 1), try adoptIn(g, ev, seen, x, depth + 1));
    return out;
}

/// providers.zig's instance of `p` made from `v`, another module's: its fields read by name, adopted in turn.
fn adoptInstance(g: *Graph, ev: *Eval, seen: *Adopted, key: AdoptKey, v: Value, p: *const providers.Provider, depth: usize) EvalError!Value {
    const names = providers.fieldNames(p);
    const values = try ev.arena.alloc(Value, names.len);
    const i = try ev.arena.create(providers.Instance);
    i.* = .{ .provider = p, .fields = .{ .names = names, .values = values } };
    try seen.put(ev.arena, key, i.toValue());
    for (names, values) |n, *o| {
        const field = (try v.host.kind.attr.?(ev, v.host.ptr, n)) orelse
            return ev.fail("The `{}` another module made has no field `{}`", &.{ .{ .s = p.name }, .{ .s = n } });
        o.* = try adoptIn(g, ev, seen, field, depth + 1);
    }
    return i.toValue();
}

/// The label `v` is when another module made it: a host value of a kind named `TargetLabel` or `ProvidersLabel` that is not this
/// module's, whose attributes `cell`, `package` and `name` are strings and whose `sub_target`, if it has one, is None or a list of
/// strings; else null.
fn foreignLabel(g: *Graph, ev: *Eval, v: Value) EvalError!?labels.Label {
    if (v != .host or v.host.kind == &label_kind) return null;
    const k = v.host.kind;
    const attr = k.attr orelse return null;
    if (!std.mem.eql(u8, k.name, "TargetLabel") and !std.mem.eql(u8, k.name, "ProvidersLabel")) return null;
    var parts: [3][]const u8 = undefined;
    for ([_][]const u8{ "cell", "package", "name" }, &parts) |name, *o| {
        const x = (try attr(ev, v.host.ptr, name)) orelse return null;
        if (x != .string) return null;
        o.* = x.string;
    }
    var sub: []const []const u8 = &.{};
    if (try attr(ev, v.host.ptr, "sub_target")) |x| switch (x) {
        .none => {},
        .list => |l| {
            const names = try g.a.alloc([]const u8, l.items.items.len);
            for (l.items.items, names) |y, *o| o.* = if (y == .string) y.string else return null;
            sub = names;
        },
        else => return null,
    };
    return .{ .cell = parts[0], .package = parts[1], .name = parts[2], .sub = sub };
}

/// The provider of `adoptable` that `v` is an instance of when another module made it, else null.
fn foreignProvider(v: Value) ?*const providers.Provider {
    if (v != .host or v.host.kind.attr == null or providers.Instance.fromValue(v) != null) return null;
    for (adoptable) |p| {
        if (std.mem.eql(u8, p.name, v.host.kind.name)) return p;
    }
    return null;
}

fn splitLess(_: void, x: Split, y: Split) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}

/// One application: the graph, the transition, the header of a refusal and the session its `impl` is called in.
const Call = struct {
    g: *Graph,
    tr: *const Transition,
    header: []const u8,
    session: *Session,

    /// The refusal of an error of the interpreter: the header, then the error as the interpreter renders it.
    fn lift(c: *Call, e: EvalError) Error {
        return c.liftWith(e, "");
    }

    fn liftWith(c: *Call, e: EvalError, context: []const u8) Error {
        return liftError(c.g, c.session, c.header, e, context);
    }

    /// Calls the `impl` with `cfg` as its `platform`, and `refs` and `attrs` when given; what it returns.
    fn call(c: *Call, cfg: *const data.Configuration, refs: ?Value, attrs_value: ?Value, context: []const u8) Error!Value {
        const ev = c.session.host(@constCast(c.tr.module)) catch |e| return c.liftWith(e, context);
        const platform = platformValue(c.g, ev, cfg) catch |e| return c.liftWith(e, context);
        var named: [3]eval.value.Named = undefined;
        named[0] = .{ .name = "platform", .value = platform };
        var n: usize = 1;
        for ([_]?eval.value.Named{ if (refs) |v| .{ .name = "refs", .value = v } else null, if (attrs_value) |v| .{ .name = "attrs", .value = v } else null }) |x| {
            named[n] = x orelse continue;
            n += 1;
        }
        c.g.impl_calls += 1;
        // What the call makes lives in the session's arena, as what `host` made does, until the session ends.
        return c.session.call(@constCast(c.tr.module), c.session.arena.allocator(), c.tr.impl, .{ .positional = &.{}, .named = named[0..n] }) catch |e| c.liftWith(e, context);
    }

    /// The struct of the providers of each target of the transition's `refs`.
    fn refsValue(c: *Call, ev: *Eval) EvalError!Value {
        const refs = c.tr.refs;
        const names = try ev.arena.alloc([]const u8, refs.len);
        const values = try ev.arena.alloc(Value, refs.len);
        for (refs, names, values) |r, *n, *v| {
            n.* = r.name;
            v.* = try collection(c.g, ev, r.label);
        }
        return structOf(ev, names, values);
    }

    /// The struct of the target's value of each attribute in `names`.
    fn attrsValue(c: *Call, ev: *Eval, names: []const []const u8, values: []const ?NodeValue) EvalError!Value {
        const out = try ev.arena.alloc(Value, names.len);
        for (values, out) |v, *o| o.* = if (v) |x| try starlark(c.g, ev, x) else .none;
        return structOf(ev, names, out);
    }
};

/// The refusal of an error `e` of the interpreter in `session`: `header`, then `context` and the error as the interpreter renders it.
pub fn liftError(g: *Graph, session: *Session, header: []const u8, e: EvalError, context: []const u8) Error {
    if (e == error.OutOfMemory) return error.OutOfMemory;
    var out: std.Io.Writer.Allocating = .init(g.a);
    session.render(&out.writer, e) catch return error.OutOfMemory;
    return g.refuse("{s}\n{s}{s}", &.{ header, context, std.mem.trimEnd(u8, out.written(), "\n") });
}

/// The configuration the `PlatformInfo` `v` makes (the file comment); a refusal starts with `header`.
pub fn platformConfiguration(g: *Graph, header: []const u8, v: Value) Error!data.Configuration {
    const c: Refusing = .{ .g = g, .header = header };
    const a = g.a;
    const fields = providers.Instance.of(v, providers.named("PlatformInfo")).?;
    const label_value = fields.field("label").?;
    if (label_value != .string) return c.refuseValue("the `label` of a `PlatformInfo` must be a string, not {s}", label_value);
    const label = label_value.string;
    const conf = providers.Instance.of(fields.field("configuration").?, providers.named("ConfigurationInfo")) orelse
        return c.refuseValue("the `configuration` of a `PlatformInfo` must be a `ConfigurationInfo`, not {s}", fields.field("configuration").?);
    const constraints = conf.field("constraints").?;
    if (constraints != .dict) return c.refuseValue("the `constraints` of a `ConfigurationInfo` must be a dict, not {s}", constraints);
    for ([_][]const u8{ "values", "root_values" }) |name| {
        const x = conf.field(name).?;
        if (x != .dict or x.dict.map.count() != 0) return g.refuse("{s}\n{s}", &.{ c.header, "`ConfigurationInfo` cannot have buckconfigs or root buckconfigs when it is used to create a platform" });
    }
    const out = try a.alloc(data.Constraint, constraints.dict.map.count());
    for (constraints.dict.map.keys(), constraints.dict.map.values(), out) |k, x, *o| {
        const key = labelOf(k.value) orelse return c.refuseValue("a key of the `constraints` of a `ConfigurationInfo` must be a `TargetLabel`, not {s}", k.value);
        const value = providers.Instance.of(x, providers.named("ConstraintValueInfo")) orelse return c.refuseValue("a value of the `constraints` of a `ConfigurationInfo` must be a `ConstraintValueInfo`, not {s}", x);
        const setting = providers.Instance.of(value.field("setting").?, providers.named("ConstraintSettingInfo")) orelse return c.refuseValue("the `setting` of a `ConstraintValueInfo` must be a `ConstraintSettingInfo`, not {s}", value.field("setting").?);
        const setting_label = labelOf(setting.field("label").?) orelse return c.refuseValue("the `label` of a `ConstraintSettingInfo` must be a `TargetLabel`, not {s}", setting.field("label").?);
        const value_label = labelOf(value.field("label").?) orelse return c.refuseValue("the `label` of a `ConstraintValueInfo` must be a `TargetLabel`, not {s}", value.field("label").?);
        if (!key.label.eql(setting_label.label)) return g.refuse("{s}\nkey `{s}` in constraints dict does not match constraint value `{s}`", &.{ c.header, key.text, value_label.text });
        const default_value = setting.field("default").?;
        const default: ?labels.Label = if (default_value == .none) null else (labelOf(default_value) orelse return c.refuseValue("the `default` of a `ConstraintSettingInfo` must be a `ProvidersLabel`, not {s}", default_value)).label;
        o.* = .{ .setting = key.label, .value = value_label.label, .default = default };
    }
    if (data.check(label)) |why| return g.refuse("{s}\n`{s}`: {s}", &.{ c.header, label, why });
    return data.Configuration.of(a, label, out);
}

const Refusing = struct {
    g: *Graph,
    header: []const u8,

    fn refuseValue(c: Refusing, comptime fmt: []const u8, v: Value) Error {
        var out: std.Io.Writer.Allocating = .init(c.g.a);
        eval.value.writeRepr(&out.writer, v, 0) catch return error.OutOfMemory;
        const why = try std.fmt.allocPrint(c.g.a, fmt, .{out.written()});
        return c.g.refuse("{s}\n{s}", &.{ c.header, why });
    }
};

/// Buck2's `cfg_diff` of two bound configurations that differ (the file comment).
pub fn diff(a: Allocator, x: *const data.Configuration, y: *const data.Configuration) Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    writeDiff(a, w, x.bound, y.bound) catch return error.OutOfMemory;
    return out.written();
}

fn writeDiff(a: Allocator, w: *Writer, x: data.Bound, y: data.Bound) (Allocator.Error || Writer.Error)!void {
    if (!std.mem.eql(u8, x.label, y.label)) try w.print("- label: {s}\n+ label: {s}\n", .{ x.label, y.label });
    var i: usize = 0;
    var j: usize = 0;
    while (i < x.constraints.len or j < y.constraints.len) {
        const order: std.math.Order = if (i == x.constraints.len) .gt else if (j == y.constraints.len) .lt else data.labelOrder(x.constraints[i].setting, y.constraints[j].setting);
        switch (order) {
            .eq => {
                if (!x.constraints[i].value.eql(y.constraints[j].value)) {
                    try constraintLine(a, w, '-', x.constraints[i]);
                    try constraintLine(a, w, '+', y.constraints[j]);
                }
                i += 1;
                j += 1;
            },
            .lt => {
                try constraintLine(a, w, '-', x.constraints[i]);
                i += 1;
            },
            .gt => {
                try constraintLine(a, w, '+', y.constraints[j]);
                j += 1;
            },
        }
    }
}

fn constraintLine(a: Allocator, w: *Writer, sign: u8, c: data.Constraint) (Allocator.Error || Writer.Error)!void {
    try w.print("{c} constraint: {s} -> {s}\n", .{ sign, try c.setting.text(a), try c.value.text(a) });
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Values given to an `impl`.

/// A target label as a value of the interpreter.
pub const LabelValue = struct {
    label: labels.Label,
    text: []const u8,
};

pub const label_kind: eval.value.HostKind = .{
    .name = "TargetLabel",
    .repr = writeLabel,
    .attr = labelAttr,
    .attr_names = labelAttrNames,
    .key = labelKey,
};

fn labelAttrNames(_: *Eval, _: *const anyopaque) EvalError![]const []const u8 {
    return &.{ "cell", "name", "package" };
}

/// A label's text: one value per label in a graph, so two values of one key are the same value.
fn labelKey(ptr: *const anyopaque) []const u8 {
    const l: *const LabelValue = @ptrCast(@alignCast(ptr));
    return l.text;
}

fn writeLabel(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const l: *const LabelValue = @ptrCast(@alignCast(ptr));
    try w.writeAll(l.text);
}

fn labelAttr(_: *Eval, ptr: *const anyopaque, name: []const u8) EvalError!?Value {
    const l: *const LabelValue = @ptrCast(@alignCast(ptr));
    if (std.mem.eql(u8, name, "cell")) return .{ .string = l.label.cell };
    if (std.mem.eql(u8, name, "name")) return .{ .string = l.label.name };
    if (std.mem.eql(u8, name, "package")) return .{ .string = l.label.package };
    return null;
}

/// The label `v` is, or null.
pub fn labelOf(v: Value) ?*const LabelValue {
    if (v != .host or v.host.kind != &label_kind) return null;
    return @ptrCast(@alignCast(v.host.ptr));
}

/// The value of the label `l`: one per label in the graph.
pub fn labelValue(g: *Graph, l: labels.Label) Allocator.Error!Value {
    const text = try l.text(g.a);
    if (g.label_values.get(text)) |v| return v;
    const held = try g.a.create(LabelValue);
    held.* = .{ .label = l, .text = text };
    const v: Value = .{ .host = .{ .kind = &label_kind, .ptr = held } };
    try g.label_values.put(g.a, text, v);
    return v;
}

/// An instance of the provider `name` with `values` for its fields, in their order.
pub fn instance(ev: *Eval, comptime name: []const u8, values: []const Value) EvalError!Value {
    const p = providers.named(name);
    const i = try ev.arena.create(providers.Instance);
    i.* = .{ .provider = p, .fields = .{ .names = providers.fieldNames(p), .values = try ev.arena.dupe(Value, values) } };
    return i.toValue();
}

pub fn structOf(ev: *Eval, names: []const []const u8, values: []const Value) EvalError!Value {
    const s = try ev.arena.create(eval.value.Struct);
    s.* = .{ .names = names, .values = values };
    return .{ .structure = s };
}

pub fn emptyDict(ev: *Eval) EvalError!Value {
    const d = try ev.arena.create(eval.value.Dict);
    d.* = .{};
    return .{ .dict = d };
}

/// `ConstraintSettingInfo(label, default)`.
pub fn settingValue(g: *Graph, ev: *Eval, setting: labels.Label, default: ?labels.Label) EvalError!Value {
    const default_value: Value = if (default) |d| try labelValue(g, d) else .none;
    return instance(ev, "ConstraintSettingInfo", &.{ try labelValue(g, setting), default_value });
}

/// `ConstraintValueInfo(setting, label)`.
pub fn constraintValue(g: *Graph, ev: *Eval, c: data.Constraint) EvalError!Value {
    return instance(ev, "ConstraintValueInfo", &.{ try settingValue(g, ev, c.setting, c.default), try labelValue(g, c.value) });
}

/// `ConfigurationInfo` of `constraints`, and of `values` (a config key and the value it must have).
pub fn configurationValue(g: *Graph, ev: *Eval, constraints: []const data.Constraint, values: []const rules.KeyValue) EvalError!Value {
    const cs = try emptyDict(ev);
    for (constraints) |c| try cs.dict.put(ev, try labelValue(g, c.setting), try constraintValue(g, ev, c));
    const vs = try emptyDict(ev);
    for (values) |kv| try vs.dict.put(ev, .{ .string = kv.key }, .{ .string = kv.value });
    return instance(ev, "ConfigurationInfo", &.{ cs, vs, try emptyDict(ev) });
}

/// The configuration `cfg` (bound) as a `PlatformInfo`.
pub fn platformValue(g: *Graph, ev: *Eval, cfg: *const data.Configuration) EvalError!Value {
    const b = cfg.bound;
    return instance(ev, "PlatformInfo", &.{ .{ .string = b.label }, try configurationValue(g, ev, b.constraints, &.{}) });
}

/// The providers of the configuration target `l`, as a value indexed by provider (`refs.cpu[ConstraintSettingInfo]`).
pub fn collection(g: *Graph, ev: *Eval, l: labels.Label) EvalError!Value {
    const info = rules.info(g, l) catch |e| return switch (e) {
        error.OutOfMemory => ev.oom(),
        error.Refused => ev.fail("{}", &.{.{ .s = g.message }}),
    };
    var items: [2]Value = undefined;
    var n: usize = 1;
    switch (info) {
        .constraint_setting => |s| items[0] = try settingValue(g, ev, s.label, s.default),
        .constraint_value => |c| {
            items[0] = try constraintValue(g, ev, c);
            items[1] = try configurationValue(g, ev, &.{c}, &.{});
            n = 2;
        },
        .config_setting => |s| items[0] = try configurationValue(g, ev, s.constraints, s.values),
        .platform => |p| items[0] = try platformValue(g, ev, &p.configuration),
        .execution_platform, .execution_platforms => return ev.fail("`{}` is an execution platform target: the engine gives a transition the providers of a `constraint_setting`, `constraint_value`, `config_setting` or `platform` target", &.{.{ .s = try l.text(ev.arena) }}),
    }
    const c = try ev.arena.create(Collection);
    c.* = .{ .label = try l.text(ev.arena), .items = try ev.arena.dupe(Value, items[0..n]) };
    return .{ .host = .{ .kind = &collection_kind, .ptr = c } };
}

/// The providers of a target, indexed by provider.
pub const Collection = struct {
    label: []const u8,
    items: []const Value,
};

pub const collection_kind: eval.value.HostKind = .{ .name = "ProviderCollection", .repr = writeCollection, .index = collectionIndex };

fn writeCollection(ptr: *const anyopaque, w: *Writer, depth: usize) Writer.Error!void {
    const c: *const Collection = @ptrCast(@alignCast(ptr));
    try w.writeAll("Providers([");
    for (c.items, 0..) |v, i| {
        if (i != 0) try w.writeAll(", ");
        try eval.value.writeRepr(w, v, depth + 1);
    }
    try w.writeAll("])");
}

fn collectionIndex(ev: *Eval, ptr: *const anyopaque, index: Value) EvalError!Value {
    const c: *const Collection = @ptrCast(@alignCast(ptr));
    if (providers.Provider.fromValue(index)) |p| {
        for (c.items) |v| if (providers.Instance.of(v, p) != null) return v;
        return ev.fail("The target `{}` has no provider `{}`", &.{ .{ .s = c.label }, .{ .s = p.name } });
    }
    // A provider another module made (engine/analysis's): the type it names in an annotation says which item it indexes.
    const ty = annotationType(index) orelse return ev.fail("The providers of `{}` are indexed by a provider, not {}", &.{ .{ .s = c.label }, .{ .v = index } });
    for (c.items) |v| if (ty.matches(v)) return v;
    return ev.fail("The target `{}` has no provider `{}`", &.{ .{ .s = c.label }, .{ .v = index } });
}

/// The type the value `v` names in a type annotation, or null when it names none.
fn annotationType(v: Value) ?*const eval.types.Type {
    if (v != .host) return null;
    const as_type = v.host.kind.as_type orelse return null;
    return as_type(v.host.ptr);
}

/// The resolved value `v` as a value of the interpreter (the file comment).
pub fn starlark(g: *Graph, ev: *Eval, v: NodeValue) EvalError!Value {
    return switch (v) {
        // A resolved value holds no `select()`: resolve.zig took a branch of each, and refused a `select_fail`.
        .none, .select, .concat, .select_fail, .select_incompatible => .none,
        .bool => |b| .{ .bool = b },
        .int => |i| Value.of(i),
        .string, .enum_variant => |s| .{ .string = s },
        .query => |q| .{ .string = q.text },
        .arg => |x| .{ .string = x.text },
        .list, .tuple => |xs| {
            const out = try ev.arena.alloc(Value, xs.len);
            for (xs, out) |x, *o| o.* = try starlark(g, ev, x);
            if (v == .tuple) return .{ .tuple = out };
            const l = try ev.arena.create(eval.value.List);
            l.* = .{ .items = .{ .items = out, .capacity = out.len } };
            return .{ .list = l };
        },
        .dict => |es| {
            const d = try emptyDict(ev);
            for (es) |e| try d.dict.put(ev, try starlark(g, ev, e.key), try starlark(g, ev, e.value));
            return d;
        },
        .one_of => |o| starlark(g, ev, o.value.*),
        .dep => |d| .{ .string = d.target.text },
        .transition_dep => |d| .{ .string = d.target.text },
        .configured_dep => |d| .{ .string = d.target.text },
        .label, .source_label, .plugin_dep => |l| .{ .string = l.text },
        .source_file => |f| ev.fail("Source path `{}` cannot be used in attributes referenced in transition", &.{.{ .s = f.path }}),
    };
}
