//! `rule()` and the rules it makes, as Buck2 has them at the commit attrs.zig names (app/buck2_interpreter_for_build/src/rule.rs, and the
//! attribute spec of app/buck2_node/src/attrs/spec.rs and spec/internal.rs), with Buck2's texts.
//!
//! `rule()` takes only named parameters: `impl` and `attrs` (required), `cfg`, `supports_incoming_transition`, `doc` (`""`),
//! `is_configuration_rule` and `is_toolchain_rule` (`False`) and `uses_plugins` (`[]`). Once its arguments are bound and of their types
//! (as starlark-rust binds a typed signature before the body runs), it checks, in Buck2's order:
//!
//! 1. that it runs while a `.bzl` file is evaluated: ``` `rule` can only be declared in bzl files ```;
//! 2. the attributes, sorted by name byte for byte (Buck2 sorts them; the dict's order is not kept), none named `name`:
//!    ``` `name` is not a valid attribute name ```;
//! 3. `cfg` and `supports_incoming_transition` not both given; `is_configuration_rule` and `is_toolchain_rule` not both true; no `cfg` on
//!    a configuration or toolchain rule (``Configuration rules do not support incoming transitions``);
//! 4. no attribute named as an implicit one: ``User provided attribute `x` overrides internal attribute``.
//!
//! A rule's attributes (`Rule.spec`) are the implicit ones every rule has, in Buck2's order (`implicit`): `name`,
//! `default_target_platform`, `target_compatible_with`, `compatible_with`, `exec_compatible_with`, `visibility`, `within_view`,
//! `metadata`, `tests` and `modifiers`; then `incoming_transition` when `supports_incoming_transition = True`; then the rule's own,
//! sorted by name. `labels`, `contacts` and `default_host_platform` are not implicit at that commit: Buck2's prelude declares them on
//! its rules, as any rule may.
//!
//! Of the implicit ones, `name`, `default_target_platform`, `visibility`, `within_view`, `metadata`, `modifiers` and
//! `incoming_transition` are not configurable (`Entry.configurable`, Buck2's `AttrIsConfigurable::No`): a `select()` in them is refused.
//!
//! A rule is named by the global it is assigned to while its file is evaluated (Buck2's `export_as`, through the evaluator's
//! `HostKind.export_as`): `my_rule = rule(...)` names it `my_rule`, and a later global assignment in the same file renames it. Its
//! `repr` is `my_rule()`, `<unbound rule>` before it is named; its type is `Rule`. Its place is the file being evaluated when `rule()`
//! ran, `cell//path.bzl`.
//!
//! `cfg` is a transition object (transition.zig) a global names, the rule's incoming transition (Buck2's `RuleIncomingTransition::Fixed`),
//! which engine/config applies to each target of the rule; another value is refused (``cfg parameter is not a transition object: 1``)
//! when the arguments are bound. `supports_incoming_transition` is recorded and read by nothing yet; `uses_plugins`, a list or a tuple of
//! plugin kinds (plugins.zig), is what engine/config gives the rule's targets as execution dependencies and engine/analysis as
//! `ctx.plugins`. A rule is called
//! by package.zig (`call`).
//!
//! `anon_rule(*, impl, attrs, doc = "", artifact_promise_mappings)` (Buck2's `anon_rule`) makes a rule for `anon_target` (engine/anon):
//! `artifact_promise_mappings` is a dict of names to functions, each of which picks an artifact from the providers the implementation
//! returned (`Rule.mappings`). It checks as `rule()` does, without the checks of `cfg` and the rule kinds; and, before step 4, each
//! attribute's type, in the sorted order, refusing one an anon target cannot be given (`anonCheck`): ``Attr type `attrs.query()` is not
//! supported for anon rules``. Outside a `.bzl` file it is refused with `rule()`'s words (Buck2 has no refusal of its own for a
//! `BUCK` file there).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const labels = @import("labels");
const attrs = @import("attrs");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Param = eval.args.Param;
const AttrType = attrs.AttrType;
const Attr = attrs.Attr;
const NodeValue = attrs.NodeValue;
const package = @import("package.zig");
const Transition = attrs.transition.Transition;

/// How a target's value for an implicit attribute is coerced, besides as its type says.
pub const Special = enum {
    none,
    /// `name`: a target name Buck2 accepts.
    name,
    /// `visibility` and `within_view`: a list of target patterns, or `"PUBLIC"`; the package's value when not given.
    visibility,
    within_view,
    /// `metadata`: a dict whose keys hold exactly one dot.
    metadata,
};

/// One attribute of a rule: its name, the attribute, and how a target's value for it is coerced.
pub const Entry = struct {
    name: []const u8,
    attr: *const Attr,
    special: Special = .none,
    /// Whether a target's value may be a `select()` (Buck2's `AttrIsConfigurable`): every attribute a rule declares is, and of the implicit
    /// ones `target_compatible_with`, `compatible_with`, `exec_compatible_with` and `tests`.
    configurable: bool = true,
};

const string_ty: AttrType = .string;
const label_ty: AttrType = .label;
const any_ty: AttrType = .any;
const labels_ty: AttrType = .{ .list = &label_ty };
const option_label_ty: AttrType = .{ .option = &label_ty };
const strings_ty: AttrType = .{ .list = &string_ty };
const metadata_ty: AttrType = .{ .dict = .{ .key = &string_ty, .value = &any_ty, .sorted = false } };
const empty_list: NodeValue = .{ .list = &.{} };
/// `["PUBLIC"]`: a visibility of every target.
pub const public_list: NodeValue = .{ .list = &.{.{ .string = public }} };

/// The text of the visibility pattern that is every target.
pub const public = "PUBLIC";

/// The defaults the attributes `visibility` and `within_view` declare (their `repr`): no pattern (Buck2's
/// `VisibilitySpecification::DEFAULT`) and `PUBLIC`. A target that gives neither takes its package's (package_file.zig).
pub const default_visibility = empty_list;
pub const default_within_view = public_list;

// A configuration dependency (`default_target_platform`, `*compatible_with`, `incoming_transition`) is held as a label: it is not a
// dependency of the target (it is in no `buck.deps`), and its text is a label's.
const name_attr: Attr = .{ .ty = &string_ty, .default = null, .doc = "name of the target" };
const default_target_platform_attr: Attr = .{ .ty = &option_label_ty, .default = .none, .doc = "specifies the default target platform, used when no platforms are specified on the command line" };
const target_compatible_with_attr: Attr = .{ .ty = &labels_ty, .default = empty_list, .doc = "a list of constraints that are required to be satisfied for this target to be compatible with a configuration" };
const compatible_with_attr: Attr = .{ .ty = &labels_ty, .default = empty_list, .doc = "a list of constraints that are required to be satisfied for this target to be compatible with a configuration" };
const exec_compatible_with_attr: Attr = .{ .ty = &labels_ty, .default = empty_list, .doc = "a list of constraints that are required to be satisfied for this target to be compatible with an execution platform" };
const visibility_attr: Attr = .{ .ty = &strings_ty, .default = default_visibility, .doc = "a list of visibility patterns restricting what targets can depend on this one" };
const within_view_attr: Attr = .{ .ty = &strings_ty, .default = default_within_view, .doc = "a list of visibility patterns restricting what this target can depend on" };
const metadata_attr: Attr = .{ .ty = &metadata_ty, .default = .{ .dict = &.{} }, .doc = "a key-value map of metadata associated with this target" };
const tests_attr: Attr = .{ .ty = &labels_ty, .default = empty_list, .doc = "a list of targets that provide tests for this one" };
const modifiers_attr: Attr = .{ .ty = &any_ty, .default = empty_list, .doc = "an array of modifiers associated with this target" };
const incoming_transition_attr: Attr = .{ .ty = &option_label_ty, .default = .none, .doc = "the transition applied to the target when it is built" };

/// The implicit attributes of every rule, in Buck2's order (`INTERNAL_ATTRS`).
pub const implicit = [_]Entry{
    .{ .name = "name", .attr = &name_attr, .special = .name, .configurable = false },
    .{ .name = "default_target_platform", .attr = &default_target_platform_attr, .configurable = false },
    .{ .name = "target_compatible_with", .attr = &target_compatible_with_attr },
    .{ .name = "compatible_with", .attr = &compatible_with_attr },
    .{ .name = "exec_compatible_with", .attr = &exec_compatible_with_attr },
    .{ .name = "visibility", .attr = &visibility_attr, .special = .visibility, .configurable = false },
    .{ .name = "within_view", .attr = &within_view_attr, .special = .within_view, .configurable = false },
    .{ .name = "metadata", .attr = &metadata_attr, .special = .metadata, .configurable = false },
    .{ .name = "tests", .attr = &tests_attr },
    .{ .name = "modifiers", .attr = &modifiers_attr, .configurable = false },
};

/// The attribute a rule with `supports_incoming_transition = True` has after the implicit ones.
pub const incoming_transition: Entry = .{ .name = "incoming_transition", .attr = &incoming_transition_attr, .configurable = false };

pub const Kind = enum { normal, configuration, toolchain };

pub const Rule = struct {
    impl: Value,
    /// The file `rule()` ran in, `cell//path` (the place of the module being evaluated).
    path: []const u8,
    /// The global it was last assigned to while its file was evaluated; null until then.
    name: ?[]const u8 = null,
    /// The implicit attributes, then the rule's own (the module comment says in which order).
    spec: []const Entry,
    doc: []const u8,
    kind: Kind,
    /// The incoming transition `cfg` gives; null when none was given.
    cfg: ?*const Transition,
    supports_incoming_transition: bool,
    uses_plugins: []const attrs.types.PluginKind,
    /// The evaluation of the package that made it.
    host: *package.Host,
    /// The module of the file it is in.
    module: *const eval.module.Module,
    /// Made by `anon_rule` (engine/anon calls it with `anon_target`): its `artifact_promise_mappings`, in the order of the dict. Null
    /// for a rule `rule()` made.
    mappings: ?[]const Mapping = null,

    /// The cell of the file the rule is in.
    pub fn cell(r: *const Rule) []const u8 {
        return r.path[0..std.mem.indexOf(u8, r.path, "//").?];
    }

    /// Whether the file the rule is in has been evaluated (and frozen): only then may the rule be called.
    pub fn loaded(r: *const Rule) bool {
        return r.module.frozen;
    }

    /// The index in `spec` of the attribute `name`, or null.
    pub fn index(r: *const Rule, name: []const u8) ?usize {
        for (r.spec, 0..) |e, i| if (std.mem.eql(u8, e.name, name)) return i;
        return null;
    }

    pub fn toValue(r: *const Rule) Value {
        return .{ .host = .{ .kind = &kind, .ptr = r } };
    }
};

/// The type of a rule as a value of the interpreter: `type(my_rule)` is `Rule`, as in Buck2.
pub const kind: eval.value.HostKind = .{ .name = "Rule", .repr = writeRule, .call = callRule, .export_as = exportRule };

fn writeRule(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    const r: *const Rule = @ptrCast(@alignCast(ptr));
    if (r.name) |n| return w.print("{s}()", .{n});
    try w.writeAll("<unbound rule>");
}

fn exportRule(ptr: *const anyopaque, name: []const u8) void {
    const r: *Rule = @ptrCast(@alignCast(@constCast(ptr)));
    if (!r.loaded()) r.name = name;
}

fn callRule(ev: *Eval, ptr: *const anyopaque, args: Args) Error!Value {
    const r: *const Rule = @ptrCast(@alignCast(ptr));
    return package.call(ev, r, args);
}

const doc_param: Param = .{ .name = "doc", .named_only = true };

/// `rule(*, impl, attrs, cfg, supports_incoming_transition, doc, is_configuration_rule, is_toolchain_rule, uses_plugins)`, bound to the
/// evaluation of the package (its receiver).
pub fn ruleFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const host = package.Host.of(self);
    var out: [8]?Value = undefined;
    try eval.args.bind(ev, "rule", args, &.{
        .{ .name = "impl", .required = true, .named_only = true },
        .{ .name = "attrs", .required = true, .named_only = true },
        .{ .name = "cfg", .named_only = true },
        .{ .name = "supports_incoming_transition", .named_only = true },
        doc_param,
        .{ .name = "is_configuration_rule", .named_only = true },
        .{ .name = "is_toolchain_rule", .named_only = true },
        .{ .name = "uses_plugins", .named_only = true },
    }, &out);
    const impl = out[0].?;
    if (!callable(impl)) return paramType(ev, "impl", "typing.Callable", impl);
    const given = try attrsOf(ev, out[1].?);
    const supports = try optionalBool(ev, "supports_incoming_transition", out[3]);
    const doc = if (out[4]) |d| (if (d == .string) d.string else return paramType(ev, "doc", "str", d)) else "";
    const is_configuration = (try optionalBool(ev, "is_configuration_rule", out[5])) orelse false;
    const is_toolchain = (try optionalBool(ev, "is_toolchain_rule", out[6])) orelse false;
    const plugins = try pluginKinds(ev, host, out[7]);
    // `cfg` is checked with the types of the other arguments, before Buck2's checks below.
    const cfg: ?*const Transition = if (out[2]) |c| try transitionOf(ev, c) else null;
    if (host.context(ev) != .bzl) return ev.fail("`rule` can only be declared in bzl files", &.{});

    std.mem.sort(Named, given, {}, byName);
    for (given) |g| if (std.mem.eql(u8, g.name, "name")) return ev.fail("`{}` is not a valid attribute name", &.{.{ .s = g.name }});

    if (cfg != null and supports != null) return ev.fail("Cannot specify `cfg` and `supports_incoming_transition` at the same time", &.{});
    if (is_configuration and is_toolchain) return ev.fail("Rule defined with both `is_configuration_rule` and `is_toolchain_rule`, these options are mutually exclusive", &.{});
    const rule_kind: Kind = if (is_configuration) .configuration else if (is_toolchain) .toolchain else .normal;
    if (cfg != null and rule_kind != .normal) {
        return ev.fail("{} rules do not support incoming transitions", &.{.{ .s = if (rule_kind == .configuration) "Configuration" else "Toolchain" }});
    }
    const from_attribute = supports orelse false;

    const spec = try ev.arena.alloc(Entry, implicit.len + @intFromBool(from_attribute) + given.len);
    @memcpy(spec[0..implicit.len], &implicit);
    var n: usize = implicit.len;
    if (from_attribute) {
        spec[n] = incoming_transition;
        n += 1;
    }
    for (given) |g| {
        if (isImplicit(g.name)) return ev.fail("User provided attribute `{}` overrides internal attribute", &.{.{ .s = g.name }});
        spec[n] = .{ .name = try ev.arena.dupe(u8, g.name), .attr = g.attr };
        n += 1;
    }
    const r = try ev.arena.create(Rule);
    r.* = .{
        .impl = impl,
        .path = try ev.arena.dupe(u8, ev.session.stack.items[ev.session.stack.items.len - 1]),
        .spec = spec,
        .doc = doc,
        .kind = rule_kind,
        .cfg = cfg,
        .supports_incoming_transition = from_attribute,
        .uses_plugins = plugins,
        .host = host,
        .module = package.running(ev),
    };
    try host.made.append(host.a, r);
    return r.toValue();
}

/// An artifact an anon rule promises: its name, and the function that picks it from the providers the rule's implementation returned.
pub const Mapping = struct {
    name: []const u8,
    func: Value,
};

/// `anon_rule(*, impl, attrs, doc = "", artifact_promise_mappings)` (the module comment).
pub fn anonRuleFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const host = package.Host.of(self);
    var out: [4]?Value = undefined;
    try eval.args.bind(ev, "anon_rule", args, &.{
        .{ .name = "impl", .required = true, .named_only = true },
        .{ .name = "attrs", .required = true, .named_only = true },
        doc_param,
        .{ .name = "artifact_promise_mappings", .required = true, .named_only = true },
    }, &out);
    const impl = out[0].?;
    if (!callable(impl)) return paramType(ev, "impl", "typing.Callable", impl);
    const given = try attrsOf(ev, out[1].?);
    const doc = if (out[2]) |d| (if (d == .string) d.string else return paramType(ev, "doc", "str", d)) else "";
    const mappings = try mappingsOf(ev, out[3].?);
    if (host.context(ev) != .bzl) return ev.fail("`rule` can only be declared in bzl files", &.{});

    std.mem.sort(Named, given, {}, byName);
    for (given) |g| if (std.mem.eql(u8, g.name, "name")) return ev.fail("`{}` is not a valid attribute name", &.{.{ .s = g.name }});
    const spec = try ev.arena.alloc(Entry, implicit.len + given.len);
    @memcpy(spec[0..implicit.len], &implicit);
    for (given, spec[implicit.len..]) |g, *e| {
        try anonCheck(ev, g.attr.ty);
        if (isImplicit(g.name)) return ev.fail("User provided attribute `{}` overrides internal attribute", &.{.{ .s = g.name }});
        e.* = .{ .name = try ev.arena.dupe(u8, g.name), .attr = g.attr };
    }
    const r = try ev.arena.create(Rule);
    r.* = .{
        .impl = impl,
        .path = try ev.arena.dupe(u8, ev.session.stack.items[ev.session.stack.items.len - 1]),
        .spec = spec,
        .doc = doc,
        .kind = .normal,
        .cfg = null,
        .supports_incoming_transition = false,
        .uses_plugins = &.{},
        .host = host,
        .module = package.running(ev),
        .mappings = mappings,
    };
    try host.made.append(host.a, r);
    return r.toValue();
}

/// The entries of `artifact_promise_mappings`: a dict of strings to callables, in its order.
fn mappingsOf(ev: *Eval, v: Value) Error![]const Mapping {
    const want = "dict[str, typing.Callable]";
    if (v != .dict) return paramType(ev, "artifact_promise_mappings", want, v);
    const out = try ev.arena.alloc(Mapping, v.dict.map.count());
    for (out, v.dict.map.keys(), v.dict.map.values()) |*o, k, x| {
        if (k.value != .string or !callable(x)) return paramType(ev, "artifact_promise_mappings", want, v);
        o.* = .{ .name = k.value.string, .func = x };
    }
    return out;
}

/// Refuses an attribute type an anon rule may not have (Buck2's `validate_for_anon_rule`): what is not `any`, `bool`, `int`, `string`,
/// `enum`, `dep` (of each kind), `source`, `arg`, `label`, or a `dict`, `list`, `tuple`, `one_of` or `option` of such. The type named
/// is the innermost one refused.
fn anonCheck(ev: *Eval, ty: *const AttrType) Error!void {
    switch (ty.*) {
        .any, .bool, .int, .string, .enumeration, .dep, .source, .arg, .label => {},
        .list, .option => |inner| try anonCheck(ev, inner),
        .dict => |d| {
            try anonCheck(ev, d.key);
            try anonCheck(ev, d.value);
        },
        .tuple, .one_of => |xs| for (xs) |x| try anonCheck(ev, x),
        .transition_dep, .query, .plugin_dep => return ev.fail("Attr type `{}` is not supported for anon rules", &.{.{ .s = try std.fmt.allocPrint(ev.arena, "{f}", .{ty.*}) }}),
    }
}

/// Whether `name` is the name of an implicit attribute or `incoming_transition` (Buck2's `is_internal_attr`).
pub fn isImplicit(name: []const u8) bool {
    for (implicit) |e| if (std.mem.eql(u8, e.name, name)) return true;
    return std.mem.eql(u8, name, incoming_transition.name);
}

/// Whether `v` can be called (starlark-rust's `typing.Callable`).
pub fn callable(v: Value) bool {
    return switch (v) {
        .function, .builtin, .bound, .partial, .record_type, .enum_type => true,
        .host => |h| h.kind.call != null,
        else => false,
    };
}

const Named = struct { name: []const u8, attr: *const Attr };

fn byName(_: void, x: Named, y: Named) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// The entries of the `attrs` argument: a dict of strings to attributes (starlark-rust's `UnpackDictEntries`).
fn attrsOf(ev: *Eval, v: Value) Error![]Named {
    const want = "dict[str, Attr]";
    if (v != .dict) return paramType(ev, "attrs", want, v);
    const out = try ev.arena.alloc(Named, v.dict.map.count());
    for (out, v.dict.map.keys(), v.dict.map.values()) |*o, k, x| {
        if (k.value != .string) return paramType(ev, "attrs", want, v);
        o.* = .{ .name = k.value.string, .attr = Attr.fromValue(x) orelse return paramType(ev, "attrs", want, v) };
    }
    return out;
}

fn optionalBool(ev: *Eval, param: []const u8, v: ?Value) Error!?bool {
    const b = v orelse return null;
    if (b != .bool) return paramType(ev, param, "bool", b);
    return b.bool;
}

fn pluginKinds(ev: *Eval, host: *package.Host, v: ?Value) Error![]const attrs.types.PluginKind {
    const want = "list[PluginKind] | tuple[PluginKind, ...]";
    const given = v orelse return &.{};
    const items: []const Value = switch (given) {
        .list => |l| l.items.items,
        .tuple => |t| t,
        else => return paramType(ev, "uses_plugins", want, given),
    };
    const out = try ev.arena.alloc(attrs.types.PluginKind, items.len);
    for (out, items) |*o, x| o.* = try host.env.plugin_kind(ev, x) orelse return paramType(ev, "uses_plugins", want, given);
    return out;
}

/// The transition object `cfg` is, named (Buck2's `ValueAsTransition` and `transition_id()`): another value is refused with the text
/// `attrs.transition_dep` refuses one with.
fn transitionOf(ev: *Eval, c: Value) Error!*const Transition {
    return try Transition.named(ev, c) orelse ev.fail("cfg parameter is not a transition object: {}", &.{.{ .v = c }});
}

/// starlark-rust's refusal of an argument of the wrong type.
pub fn paramType(ev: *Eval, param: []const u8, want: []const u8, v: Value) Error {
    const actual = try attrs.coerce.typeError(ev, ev.arena, v);
    return ev.fail("Type of parameter `{}` doesn't match, expected `{}`, actual `{}`", &.{ .{ .s = param }, .{ .s = want }, .{ .s = actual } });
}
