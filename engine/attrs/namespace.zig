//! The `attrs` namespace of a `.bzl` file: the constructors of the attributes of the value kinds and the dependency kinds, each taking
//! Buck2's parameters
//! (`attr_module` in app/buck2_interpreter_for_build/src/attrs/attrs_global.rs, at the commit attrs.zig names):
//!
//! | constructor | parameters | makes |
//! |---|---|---|
//! | `any` | `*, doc="", default` | `attrs.any()` |
//! | `arg` | `*, json=False, default, doc="", anon_target_compatible=False, exec_group=None` | `attrs.arg()`: a string read into its literals and macros (macros.zig; `json` is checked and not used, `anon_target_compatible` kept in the type for engine/anon, `exec_group` the group of the tools its macros name) |
//! | `bool` | `*, default, doc=""` | `attrs.bool()` |
//! | `configuration_label` | `*, doc=""` | `attrs.dep()` with no providers, and no default (as Buck2 makes it) |
//! | `configured_dep` | `*, providers=[], default, doc=""` | `attrs.tuple(attrs.dep(), attrs.label())`: a pair `(dep, platform)`, the dependency built for the platform (Buck2 coerces the same pair of strings) |
//! | `default_only` | `inner, /, *, doc=""` | `inner` with its default, which a target may not set |
//! | `dep` | `*, providers=[], pulls_plugins=[], pulls_and_pushes_plugins=[], default, doc=""` | `attrs.dep()`: a label, built in the target's configuration |
//! | `dict` | `key, value, *, sorted=False, default, doc=""` | `attrs.dict(key, value, sorted=...)` |
//! | `enum` | `variants, /, *, default, doc=""` | `attrs.enum([...])`: the variants a list or tuple of distinct lowercase strings |
//! | `exec_compatible_with` | `*, exec_group, default, doc=""` | `attrs.list(attrs.label())`: the constraints the execution platform of `exec_group` must satisfy, held as the implicit `exec_compatible_with` is; Buck2 writes its type `attrs.list(attrs.configuration_dep())` |
//! | `exec_dep` | `*, providers=[], default, doc="", exec_group=None` | `attrs.dep()`: a label, built for the execution platform (of `exec_group`) |
//! | `int` | `*, default, doc=""` | `attrs.int()` |
//! | `label` | `*, default, doc=""` | `attrs.label()`: a label that is not a dependency |
//! | `list` | `inner, /, *, default, doc=""` | `attrs.list(inner)` |
//! | `named_set` | `value_type, /, *, sorted=False, default, doc=""` | `attrs.one_of(attrs.dict(attrs.string(), value_type, sorted=...), attrs.list(value_type))` |
//! | `one_of` | `*args, default, doc=""` | `attrs.one_of(args...)` |
//! | `option` | `inner, /, *, default, doc=""` | `attrs.option(inner)`; its default must be `None` |
//! | `plugin_dep` | `*, kind, default, doc=""` | `attrs.plugin_dep()`: the label of a target, a plugin of the kind |
//! | `query` | `*, doc=""` | `attrs.query()`: a query, its target literals read as labels |
//! | `regex` | `*, default, doc=""` | `attrs.string()` |
//! | `set` | `value_type, /, *, sorted=False, default, doc=""` | `attrs.list(value_type)` (`sorted` is checked and not used) |
//! | `source` | `*, allow_directory=False, default, doc=""` | `attrs.source()`: a file of the package, or a label |
//! | `string` | `*, default, validate, doc=""` | `attrs.string()` (`validate` is not used) |
//! | `toolchain_dep` | `*, providers=[], default, doc="", exec_group=None` | `attrs.dep()`: a label, built in the toolchain's configuration (with the execution platform of `exec_group`) |
//! | `split_transition_dep` | `*, providers=[], cfg, default, doc=""` | `attrs.split_transition_dep()`: a label, built in each configuration the split transition `cfg` returns |
//! | `transition_dep` | `*, providers=[], cfg, default, doc=""` | `attrs.transition_dep()`: a label, or a pair `(dep, transition)` when `cfg` is not given |
//! | `tuple` | `*args, default, doc=""` | `attrs.tuple(args...)` |
//! | `versioned` | `value_type, *, doc=""` | `attrs.list(attrs.tuple(attrs.dict(attrs.string(), attrs.string(), sorted=False), value_type))`, default `[]` |
//!
//! `exec_group` is None or a value of type `ExecGroup` (exec_group.zig): a group no global names is refused when the constructor reads it
//! (``Execution group has not yet been assigned to a global``), and another value as a parameter of the wrong type. A named group is kept in
//! the type of the dependency or the arg (`AttrType.Dep.group`, `AttrType.Arg.group`); `DefaultExecGroup` makes the type none makes. What the
//! type cannot say, an attribute keeps in `Attr.marks` (types.zig, `Marks`), which a container's constructor takes from what it holds, and an
//! `attrs.exec_compatible_with` attribute is `Attr.exec_compatible_with`, which may not be put inside another attribute (``
//! `attrs.exec_compatible_with()` cannot be used in nested attributes ``) nor wrapped by `attrs.default_only` (``
//! `attrs.default_only()` cannot wrap `attrs.exec_compatible_with()` ``). spec.zig of engine/rule holds a rule's attributes to the groups
//! it declares.
//!
//! A default is coerced once, when the attribute is made (coerce.zig), its refusal under the context `Error coercing attribute default`;
//! a `select()` in it is read by the environment's `selector` (engine/select), so `attrs.option`'s default may be a `select()` one of
//! whose values is `None` (Buck2's `may_return_none`);
//! a refusal is the Starlark error of the call, the chain's alternate text. An argument of the wrong type is refused with starlark-rust's
//! words, ``Type of parameter `doc` doesn't match, expected `str`, actual `int (repr: 1)` ``; a missing, extra or repeated argument with
//! the evaluator's (starlark_eval's args.zig), the function named `attrs.<name>`. An `attrs.default_only` attribute inside another is
//! refused.
//!
//! Every constructor is bound to the host's environment (`Env`), its receiver: a default, a dependency inside a container's default
//! too, is read in the cell of the `.bzl` file that makes the attribute (deps.zig), and `providers`, `pulls_plugins`,
//! `pulls_and_pushes_plugins` and `kind` name what the host says are providers and plugin kinds (a plugin kind the host has not bound to
//! a name yet is refused with the host's words). A value in `providers` that is not a provider is refused with
//! ``Type of parameter `providers` doesn't match``. `transition_dep`'s `cfg` is a transition object (transition.zig) or the label of a
//! target giving `TransitionInfo` (read as a default is), or `None`, as if not given; `split_transition_dep`'s is a transition object.
//! A transition object no global names is refused (Buck2's `transition_id()`). A `cfg` of another type is refused, for
//! `split_transition_dep`, with ``Type of parameter `cfg` doesn't match, expected `Transition`, actual `<type> (repr: <repr>)` ``, and for
//! `transition_dep` with ``cfg parameter is not a transition object: <repr>`` (Buck2's own text for the union type is not reproduced).
//! `transition_dep`'s default is read in the file's cell too, but its refusal has no `Error coercing attribute default` context, as in
//! Buck2. `pulls_and_pushes_plugins` takes a list or a tuple of plugin kinds, or the value the host says is `plugins.All` (every kind
//! pulled and pushed: `pulls_plugins` is then checked and not kept, as in Buck2).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const labels = @import("labels");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Builtin = eval.value.Builtin;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Param = eval.args.Param;
const types = @import("types.zig");
const AttrType = types.AttrType;
const Attr = types.Attr;
const attrs = @import("attrs.zig");
const coerce = @import("coerce.zig");
const deps = @import("deps.zig");
const NodeValue = @import("node_value.zig").NodeValue;
const Transition = @import("transition.zig").Transition;
const exec_group = @import("exec_group.zig");

/// What the constructors of the dependency kinds read from the host: the cell resolver (an attribute's default is read in the cell of
/// the `.bzl` file that makes it, as Buck2's `RequireAbsolute`), and which values are providers and plugin kinds (the values the rules of
/// the host make: `attrs.dep(providers = [RunInfo])` names the provider `RunInfo` is).
pub const Env = struct {
    resolver: *const labels.Resolver,
    /// The provider `v` is, or null when it is not one.
    provider: *const fn (v: Value) ?types.ProviderId,
    /// The plugin kind `v` is, or null when it is not one; a kind the host cannot name yet is refused there.
    plugin_kind: *const fn (ev: *Eval, v: Value) Error!?types.PluginKind,
    /// Whether `v` is `plugins.All`.
    all_plugins: *const fn (v: Value) bool = noAll,
    /// What reads a `select()` in a default (engine/select's coercion); null: a default holds none, and a `select()` in one is refused as
    /// a value of the wrong type.
    selector: ?*const coerce.Selector = null,
};

fn noAll(_: Value) bool {
    return false;
}

/// The type of the environment as a value: the receiver of the constructors, so `repr(attrs.dep)` is
/// `<built-in method dep of attrs value>`.
const env_kind: eval.value.HostKind = .{ .name = "attrs", .repr = writeEnv };

fn writeEnv(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("attrs");
}


/// The constructors, sorted by name.
const constructors = [_]Builtin{
    .{ .name = "any", .call = anyFn },
    .{ .name = "arg", .call = argFn },
    .{ .name = "bool", .call = boolFn },
    .{ .name = "configuration_label", .call = configurationLabelFn },
    .{ .name = "configured_dep", .call = configuredDepFn },
    .{ .name = "default_only", .call = defaultOnlyFn },
    .{ .name = "dep", .call = depFn },
    .{ .name = "dict", .call = dictFn },
    .{ .name = "enum", .call = enumFn },
    .{ .name = "exec_compatible_with", .call = execCompatibleWithFn },
    .{ .name = "exec_dep", .call = execDepFn },
    .{ .name = "int", .call = intFn },
    .{ .name = "label", .call = labelFn },
    .{ .name = "list", .call = listFn },
    .{ .name = "named_set", .call = namedSetFn },
    .{ .name = "one_of", .call = oneOfFn },
    .{ .name = "option", .call = optionFn },
    .{ .name = "plugin_dep", .call = pluginDepFn },
    .{ .name = "query", .call = queryFn },
    .{ .name = "regex", .call = regexFn },
    .{ .name = "set", .call = setFn },
    .{ .name = "source", .call = sourceFn },
    .{ .name = "split_transition_dep", .call = splitTransitionDepFn },
    .{ .name = "string", .call = stringFn },
    .{ .name = "toolchain_dep", .call = toolchainDepFn },
    .{ .name = "transition_dep", .call = transitionDepFn },
    .{ .name = "tuple", .call = tupleFn },
    .{ .name = "versioned", .call = versionedFn },
};

/// The names of the constructors, sorted.
pub const names = blk: {
    var ns: [constructors.len][]const u8 = undefined;
    for (&ns, &constructors) |*n, *c| n.* = c.name;
    break :blk ns;
};

/// The names a `.bzl` file of the build engine predeclares from this module, `attrs`, its namespace (`type(attrs)` is `namespace`) made
/// in `a` for `env`, which must outlive it: each constructor is bound to the environment, its receiver.
pub fn predeclared(a: Allocator, env: *const Env) Allocator.Error!eval.resolve.Predeclared {
    const receiver: Value = .{ .host = .{ .kind = &env_kind, .ptr = env } };
    const vs = try a.alloc(Value, constructors.len);
    for (vs, &constructors) |*v, *c| {
        const bound = try a.create(eval.value.Bound);
        bound.* = .{ .receiver = receiver, .method = c };
        v.* = .{ .bound = bound };
    }
    const namespace = try a.create(eval.value.Struct);
    namespace.* = .{ .names = &names, .values = vs, .kind = .namespace };
    const values = try a.alloc(Value, 1);
    values[0] = .{ .structure = namespace };
    return .{ .names = &.{"attrs"}, .values = values };
}

/// The environment a constructor bound to it was called with.
fn envOf(self: ?Value) *const Env {
    return @ptrCast(@alignCast(self.?.host.ptr));
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The constructors.

const default_param: Param = .{ .name = "default", .named_only = true };
const doc_param: Param = .{ .name = "doc", .named_only = true };
const sorted_param: Param = .{ .name = "sorted", .named_only = true };

fn anyFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "attrs.any", args, &.{ doc_param, default_param }, &out);
    return make(ev, envOf(self), .any, out[1], try docOf(ev, out[0]));
}

fn boolFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return simple(ev, self, "attrs.bool", args, .bool);
}

fn intFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return simple(ev, self, "attrs.int", args, .int);
}

fn regexFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return simple(ev, self, "attrs.regex", args, .string);
}

fn stringFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "attrs.string", args, &.{ default_param, .{ .name = "validate", .named_only = true }, doc_param }, &out);
    return make(ev, envOf(self), .string, out[0], try docOf(ev, out[2]));
}

/// A constructor of `default` and `doc` only.
fn simple(ev: *Eval, self: ?Value, func: []const u8, args: Args, ty: AttrType) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, func, args, &.{ default_param, doc_param }, &out);
    return make(ev, envOf(self), ty, out[0], try docOf(ev, out[1]));
}

// The constructors below unpack every argument in the order of their parameters, as starlark-rust does before the body runs, and only
// then check that an attribute put inside another is not an `attrs.default_only` one.

fn listFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "attrs.list", args, &.{ .{ .name = "inner", .required = true, .positional_only = true }, default_param, doc_param }, &out);
    const inner = try attrOf(ev, "inner", out[0].?);
    const doc = try docOf(ev, out[2]);
    return makeMarked(ev, envOf(self), .{ .list = try nested(ev, inner) }, out[1], doc, inner.marks);
}

fn setFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [4]?Value = undefined;
    try eval.args.bind(ev, "attrs.set", args, &.{ .{ .name = "value_type", .required = true, .positional_only = true }, sorted_param, default_param, doc_param }, &out);
    const inner = try attrOf(ev, "value_type", out[0].?);
    _ = try boolOf(ev, "sorted", out[1]);
    const doc = try docOf(ev, out[3]);
    return asSet(ev, try build(ev, envOf(self), .{ .list = try nested(ev, inner) }, out[2], doc, inner.marks));
}

/// `attr`, a copy marked as made by `attrs.set` or `attrs.named_set` (`Attr.set`), as a value.
fn asSet(ev: *Eval, attr: *const Attr) Error!Value {
    const marked = try ev.arena.create(Attr);
    marked.* = attr.*;
    marked.set = true;
    return marked.toValue();
}

fn namedSetFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [4]?Value = undefined;
    try eval.args.bind(ev, "attrs.named_set", args, &.{ .{ .name = "value_type", .required = true, .positional_only = true }, sorted_param, default_param, doc_param }, &out);
    const value_type = try attrOf(ev, "value_type", out[0].?);
    const sorted = try boolOf(ev, "sorted", out[1]);
    const doc = try docOf(ev, out[3]);
    const inner = try nested(ev, value_type);
    const alternatives = try ev.arena.alloc(*const AttrType, 2);
    alternatives[0] = try new(ev, .{ .dict = .{ .key = try new(ev, .string), .value = inner, .sorted = sorted } });
    alternatives[1] = try new(ev, .{ .list = inner });
    return asSet(ev, try build(ev, envOf(self), .{ .one_of = alternatives }, out[2], doc, value_type.marks));
}

fn optionFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "attrs.option", args, &.{ .{ .name = "inner", .required = true, .positional_only = true }, default_param, doc_param }, &out);
    const inner = try attrOf(ev, "inner", out[0].?);
    const doc = try docOf(ev, out[2]);
    const attr = try build(ev, envOf(self), .{ .option = try nested(ev, inner) }, out[1], doc, inner.marks);
    // Buck2's `may_return_none`: `None`, or a `select()` one of whose values is.
    if (attr.default) |d| if (!d.mayReturnNone()) {
        var shown: Writer.Allocating = .init(ev.arena);
        d.writeDisplay(&shown.writer) catch return ev.oom();
        return ev.fail("`attrs.option` `default` parameter must be `None` or absent, got `{}`.\n`None` as an attribute value always picks the default. For `attrs.option`, if the default isn't `None`, there is no way to express `None`.", &.{.{ .s = shown.written() }});
    };
    return attr.toValue();
}

fn defaultOnlyFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "attrs.default_only", args, &.{ .{ .name = "inner", .required = true, .positional_only = true }, doc_param }, &out);
    const inner = try attrOf(ev, "inner", out[0].?);
    const doc = try docOf(ev, out[1]);
    const default = inner.default orelse return ev.fail("`attrs.default_only` argument must have a default", &.{});
    if (inner.exec_compatible_with != null) return ev.fail("`attrs.default_only()` cannot wrap `attrs.exec_compatible_with()`", &.{});
    const attr = try ev.arena.create(Attr);
    attr.* = .{ .ty = inner.ty, .default = default, .doc = doc, .default_only = true, .marks = inner.marks };
    return attr.toValue();
}

fn dictFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [5]?Value = undefined;
    try eval.args.bind(ev, "attrs.dict", args, &.{ .{ .name = "key", .required = true }, .{ .name = "value", .required = true }, sorted_param, default_param, doc_param }, &out);
    const key = try attrOf(ev, "key", out[0].?);
    const value = try attrOf(ev, "value", out[1].?);
    const sorted = try boolOf(ev, "sorted", out[2]);
    const doc = try docOf(ev, out[4]);
    return makeMarked(ev, envOf(self), .{ .dict = .{ .key = try nested(ev, key), .value = try nested(ev, value), .sorted = sorted } }, out[3], doc, key.marks | value.marks);
}

fn versionedFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "attrs.versioned", args, &.{ .{ .name = "value_type", .required = true }, doc_param }, &out);
    const value_type = try attrOf(ev, "value_type", out[0].?);
    const doc = try docOf(ev, out[1]);
    const string = try new(ev, .string);
    const elements = try ev.arena.alloc(*const AttrType, 2);
    elements[0] = try new(ev, .{ .dict = .{ .key = string, .value = string, .sorted = false } });
    elements[1] = try nested(ev, value_type);
    const attr = try ev.arena.create(Attr);
    attr.* = .{ .ty = try new(ev, .{ .list = try new(ev, .{ .tuple = elements }) }), .default = .{ .list = &.{} }, .doc = doc, .marks = value_type.marks };
    return attr.toValue();
}

fn oneOfFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    const got = try argsOf(ev, "attrs.one_of", args, &out);
    return makeMarked(ev, envOf(self), .{ .one_of = got.elements }, out[0], got.doc, got.marks);
}

fn tupleFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    const got = try argsOf(ev, "attrs.tuple", args, &out);
    return makeMarked(ev, envOf(self), .{ .tuple = got.elements }, out[0], got.doc, got.marks);
}

/// The attribute types of `*args` and the `doc`, with `default` in `out`: a positional argument that is not an attribute refuses the
/// tuple of all of them (starlark-rust's `UnpackTuple<&StarlarkAttribute>`), and `doc` is checked before any of them is put inside.
fn argsOf(ev: *Eval, func: []const u8, args: Args, out: *[2]?Value) Error!struct { elements: []const *const AttrType, doc: []const u8, marks: u8 } {
    try eval.args.bind(ev, func, .{ .positional = &.{}, .named = args.named }, &.{ default_param, doc_param }, out);
    for (args.positional) |v| if (Attr.fromValue(v) == null) return paramType(ev, "args", "tuple[Attr, ...]", .{ .tuple = args.positional });
    const doc = try docOf(ev, out[1]);
    const elements = try ev.arena.alloc(*const AttrType, args.positional.len);
    var marks: u8 = 0;
    for (elements, args.positional) |*e, v| {
        const inner = Attr.fromValue(v).?;
        e.* = try nested(ev, inner);
        marks |= inner.marks;
    }
    return .{ .elements = elements, .doc = doc, .marks = marks };
}

fn enumFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "attrs.enum", args, &.{ .{ .name = "variants", .required = true, .positional_only = true }, default_param, doc_param }, &out);
    const given = out[0].?;
    const items: []const Value = switch (given) {
        .list => |l| l.items.items,
        .tuple => |t| t,
        else => return paramType(ev, "variants", "list[str] | tuple[str, ...]", given),
    };
    for (items) |x| if (x != .string) return paramType(ev, "variants", "list[str] | tuple[str, ...]", given);
    if (out[1]) |d| if (d != .string) return paramType(ev, "default", "str | Select", d);
    const doc = try docOf(ev, out[2]);
    const variants = try ev.arena.alloc([]const u8, items.len);
    for (variants, items, 0..) |*v, x, i| {
        const lower = try coerce.lowercase(ev, x.string);
        if (!std.mem.eql(u8, lower, x.string)) return ev.fail("enum.attr() variant names must all be lowercase, got `{}`", &.{.{ .s = x.string }});
        for (variants[0..i]) |earlier| {
            if (std.mem.eql(u8, earlier, x.string)) return ev.fail("enum.attr() variant names must all be distinct, got repeated `{}`", &.{.{ .s = x.string }});
        }
        v.* = try ev.arena.dupe(u8, x.string);
    }
    return make(ev, envOf(self), .{ .enumeration = variants }, out[1], doc);
}

// The constructors of the dependency kinds. Each unpacks its arguments in the order of its parameters, as starlark-rust does before the
// body runs, then reads the providers and the plugin kinds (Buck2's `dep_like_attr_handle_providers_arg`), then coerces the default.

const providers_param: Param = .{ .name = "providers", .named_only = true };
const exec_group_param: Param = .{ .name = "exec_group", .named_only = true };

fn depFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [5]?Value = undefined;
    try eval.args.bind(ev, "attrs.dep", args, &.{ providers_param, .{ .name = "pulls_plugins", .named_only = true }, .{ .name = "pulls_and_pushes_plugins", .named_only = true }, default_param, doc_param }, &out);
    const env = envOf(self);
    const providers = try sequenceOf(ev, "providers", "list | tuple", out[0]);
    const pulls = try pluginKinds(ev, env, "pulls_plugins", "list[PluginKind] | tuple[PluginKind, ...]", out[1]);
    const all = if (out[2]) |v| env.all_plugins(v) else false;
    var d: AttrType.Dep = .{ .kind = .dep, .pushes_all = all };
    if (!all) {
        d.pulls_plugins = pulls;
        d.pulls_and_pushes_plugins = try pluginKinds(ev, env, "pulls_and_pushes_plugins", "list[PluginKind] | tuple[PluginKind, ...] | AllPlugins", out[2]);
    }
    const doc = try docOf(ev, out[4]);
    d.providers = try providerIds(ev, env, providers);
    return make(ev, env, .{ .dep = d }, out[3], doc);
}

/// `attrs.configuration_label(*, doc="")`: Buck2 makes it `AttrType::dep` with no providers, no plugins and no default.
fn configurationLabelFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "attrs.configuration_label", args, &.{doc_param}, &out);
    const env = envOf(self);
    const doc = try docOf(ev, out[0]);
    return make(ev, env, .{ .dep = .{ .kind = .dep } }, null, doc);
}

fn execDepFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return depLike(ev, self, args, "attrs.exec_dep", .exec_dep);
}

fn toolchainDepFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return depLike(ev, self, args, "attrs.toolchain_dep", .toolchain_dep);
}

/// `attrs.exec_dep` and `attrs.toolchain_dep`: `providers`, `default`, `doc` and `exec_group`. A dependency in a named group has it in
/// its type; one in `DefaultExecGroup` has the type of one in none, and none of the marks (types.zig, `Marks`) of one in none.
fn depLike(ev: *Eval, self: ?Value, args: Args, func: []const u8, kind: types.DepKind) Error!Value {
    var out: [4]?Value = undefined;
    try eval.args.bind(ev, func, args, &.{ providers_param, default_param, doc_param, exec_group_param }, &out);
    const env = envOf(self);
    const providers = try sequenceOf(ev, "providers", "list | tuple", out[0]);
    const doc = try docOf(ev, out[2]);
    const given = try groupArg(ev, out[3]);
    const ids = try providerIds(ev, env, providers);
    const group = try groupOf(ev, given);
    var d: AttrType.Dep = .{ .kind = kind, .providers = ids };
    var marks: u8 = if (kind == .exec_dep) types.Marks.exec_dep else types.Marks.toolchain_dep;
    if (group) |g| {
        marks = 0;
        if (g == .named) d.group = g.named;
    }
    return makeMarked(ev, env, .{ .dep = d }, out[1], doc, marks);
}

/// `attrs.configured_dep`: a pair of the dependency (with its providers) and the label of the platform it is built for.
fn configuredDepFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "attrs.configured_dep", args, &.{ providers_param, default_param, doc_param }, &out);
    const env = envOf(self);
    const providers = try sequenceOf(ev, "providers", "list | tuple", out[0]);
    const doc = try docOf(ev, out[2]);
    const ids = try providerIds(ev, env, providers);
    const pair = try ev.arena.alloc(*const AttrType, 2);
    pair[0] = try new(ev, .{ .dep = .{ .kind = .dep, .providers = ids } });
    pair[1] = try new(ev, .label);
    return make(ev, env, .{ .tuple = pair }, out[1], doc);
}

fn transitionDepFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return transitionDepLike(ev, self, args, false);
}

fn splitTransitionDepFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return transitionDepLike(ev, self, args, true);
}

/// `attrs.transition_dep` (`cfg` a transition object, the label of a target giving `TransitionInfo`, or not given) and
/// `attrs.split_transition_dep` (`cfg` a split transition object, required).
fn transitionDepLike(ev: *Eval, self: ?Value, args: Args, split: bool) Error!Value {
    const func = if (split) "attrs.split_transition_dep" else "attrs.transition_dep";
    var out: [4]?Value = undefined;
    try eval.args.bind(ev, func, args, &.{ providers_param, .{ .name = "cfg", .required = split, .named_only = true }, default_param, doc_param }, &out);
    const env = envOf(self);
    const providers = try sequenceOf(ev, "providers", "list | tuple", out[0]);
    const doc = try docOf(ev, out[3]);
    const ids = try providerIds(ev, env, providers);
    var where = bzlLabels(ev, env);
    var ctx: coerce.Ctx = .{ .ev = ev, .arena = ev.arena, .labels = &where, .selector = env.selector };
    var cfg: ?labels.Label = null;
    var object: ?*const Transition = null;
    // `transition_dep`'s `cfg` is optional, so `None` is as if it was not given; `split_transition_dep`'s is a `Transition`.
    if (out[1]) |c| {
        if (split or c != .none) {
            if (try Transition.named(ev, c)) |tr| {
                object = tr;
            } else if (c == .string and !split) {
                cfg = (deps.parse(&ctx, c.string) catch |e| return attrs.raise(&ctx, e)).label;
            } else if (split) {
                return paramType(ev, "cfg", "Transition", c);
            } else return ev.fail("cfg parameter is not a transition object: {}", &.{.{ .v = c }});
        }
    }
    const t = try new(ev, .{ .transition_dep = .{ .providers = ids, .cfg = cfg, .transition = object, .split = split } });
    var coerced: ?NodeValue = null;
    if (out[2]) |d| coerced = coerce.coerce(&ctx, t, d) catch |e| return attrs.raise(&ctx, e);
    const attr = try ev.arena.create(Attr);
    attr.* = .{ .ty = t, .default = coerced, .doc = doc };
    return attr.toValue();
}

fn pluginDepFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "attrs.plugin_dep", args, &.{ .{ .name = "kind", .required = true, .named_only = true }, default_param, doc_param }, &out);
    const env = envOf(self);
    const kind = try env.plugin_kind(ev, out[0].?) orelse return paramType(ev, "kind", "PluginKind", out[0].?);
    const doc = try docOf(ev, out[2]);
    return make(ev, env, .{ .plugin_dep = kind }, out[1], doc);
}

fn sourceFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "attrs.source", args, &.{ .{ .name = "allow_directory", .named_only = true }, default_param, doc_param }, &out);
    const allow_directory = try boolOf(ev, "allow_directory", out[0]);
    const doc = try docOf(ev, out[2]);
    return make(ev, envOf(self), .{ .source = .{ .allow_directory = allow_directory } }, out[1], doc);
}

fn labelFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "attrs.label", args, &.{ default_param, doc_param }, &out);
    return make(ev, envOf(self), .label, out[0], try docOf(ev, out[1]));
}

/// `attrs.arg`: with `exec_group`, the tools its macros name are in that group; an arg in `DefaultExecGroup` is not one with no group
/// (types.zig, `Marks`).
fn argFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [5]?Value = undefined;
    try eval.args.bind(ev, "attrs.arg", args, &.{ .{ .name = "json", .named_only = true }, default_param, doc_param, .{ .name = "anon_target_compatible", .named_only = true }, exec_group_param }, &out);
    _ = try boolOf(ev, "json", out[0]);
    const doc = try docOf(ev, out[2]);
    const compatible = try boolOf(ev, "anon_target_compatible", out[3]);
    const given = try groupArg(ev, out[4]);
    const group = try groupOf(ev, given);
    var x: AttrType.Arg = .{ .anon_target_compatible = compatible };
    var marks: u8 = types.Marks.arg;
    if (group) |g| {
        x.ungrouped = false;
        switch (g) {
            .default => marks = types.Marks.default_group_arg,
            .named => |n| {
                x.group = n;
                marks = 0;
            },
        }
    }
    return makeMarked(ev, envOf(self), .{ .arg = x }, out[1], doc, marks);
}

/// `attrs.exec_compatible_with(*, exec_group, default, doc = "")`: a list of constraints the execution platform of `exec_group` must
/// satisfy, held as a list of labels as the implicit `exec_compatible_with` is (spec.zig). Its default is coerced before the group is
/// read, as Buck2 makes the attribute before it reads the group.
fn execCompatibleWithFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, "attrs.exec_compatible_with", args, &.{ .{ .name = "exec_group", .required = true, .named_only = true }, default_param, doc_param }, &out);
    const group_value = out[0].?;
    if (!exec_group.isGroup(group_value)) return paramType(ev, "exec_group", "ExecGroup", group_value);
    const doc = try docOf(ev, out[2]);
    const attr = try build(ev, envOf(self), .{ .list = try new(ev, .label) }, out[1], doc, 0);
    attr.exec_compatible_with = (try exec_group.ref(ev, group_value)).?;
    return attr.toValue();
}

fn queryFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "attrs.query", args, &.{doc_param}, &out);
    return make(ev, envOf(self), .query, null, try docOf(ev, out[0]));
}

/// The elements of a list or tuple argument, none when it is not given; another value is refused with the type `want`.
fn sequenceOf(ev: *Eval, param: []const u8, want: []const u8, v: ?Value) Error![]const Value {
    const given = v orelse return &.{};
    return switch (given) {
        .list => |l| l.items.items,
        .tuple => |t| t,
        else => paramType(ev, param, want, given),
    };
}

/// The provider each of `vs` is (Buck2 refuses one that is not with `IncorrectParameterTypeNamed`).
fn providerIds(ev: *Eval, env: *const Env, vs: []const Value) Error![]const types.ProviderId {
    const ids = try ev.arena.alloc(types.ProviderId, vs.len);
    for (ids, vs) |*id, v| id.* = env.provider(v) orelse return ev.fail("Type of parameter `providers` doesn't match", &.{});
    return ids;
}

/// The plugin kinds of a list or tuple argument: one element that is not a plugin kind refuses the whole argument, as starlark-rust's
/// unpacking of the list does.
fn pluginKinds(ev: *Eval, env: *const Env, param: []const u8, want: []const u8, v: ?Value) Error![]const types.PluginKind {
    const items = try sequenceOf(ev, param, want, v);
    const kinds = try ev.arena.alloc(types.PluginKind, items.len);
    for (kinds, items) |*k, x| k.* = try env.plugin_kind(ev, x) orelse return paramType(ev, param, want, v.?);
    return kinds;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Parts.

/// The attribute of `ty`, its default coerced where `env` says (in the cell of the file the call is in), as a value.
fn make(ev: *Eval, env: *const Env, ty: AttrType, default: ?Value, doc: []const u8) Error!Value {
    return makeMarked(ev, env, ty, default, doc, 0);
}

/// `make`, the attribute holding the marks `marks` (types.zig, `Marks`).
fn makeMarked(ev: *Eval, env: *const Env, ty: AttrType, default: ?Value, doc: []const u8, marks: u8) Error!Value {
    return (try build(ev, env, ty, default, doc, marks)).toValue();
}

/// The `exec_group` argument `v` of a constructor, null when it is not given or None; a value that is not a group is refused.
fn groupArg(ev: *Eval, v: ?Value) Error!?Value {
    const given = v orelse return null;
    if (given == .none) return null;
    if (!exec_group.isGroup(given)) return paramType(ev, "exec_group", "ExecGroup | None", given);
    return given;
}

/// The group the argument `v` (`groupArg`'s) names: a group no global names is refused.
fn groupOf(ev: *Eval, v: ?Value) Error!?types.GroupRef {
    const given = v orelse return null;
    return try exec_group.ref(ev, given);
}

/// Where a `.bzl` file reads a label: in its cell, with no package.
fn bzlLabels(ev: *Eval, env: *const Env) deps.Labels {
    return .{ .resolver = env.resolver, .cell = ev.module.at.cell };
}

/// The attribute of `ty` with `default` coerced to it (Buck2's `Attribute::attr`), a label read in the cell of the file the call is in,
/// and a `select()` read by the environment's `selector`.
fn build(ev: *Eval, env: *const Env, ty: AttrType, default: ?Value, doc: []const u8, marks: u8) Error!*Attr {
    const t = try new(ev, ty);
    var coerced: ?NodeValue = null;
    if (default) |d| {
        var where = bzlLabels(ev, env);
        var ctx: coerce.Ctx = .{ .ev = ev, .arena = ev.arena, .labels = &where, .selector = env.selector };
        coerced = coerce.coerce(&ctx, t, d) catch |e| return attrs.raise(&ctx, switch (e) {
            error.Coerce => ctx.context("Error coercing attribute default", &.{}),
            else => e,
        });
    }
    const attr = try ev.arena.create(Attr);
    attr.* = .{ .ty = t, .default = coerced, .doc = doc, .marks = marks };
    return attr;
}

fn new(ev: *Eval, ty: AttrType) Error!*const AttrType {
    const t = try ev.arena.create(AttrType);
    t.* = ty;
    return t;
}

/// The attribute the argument `v` of `param` is.
fn attrOf(ev: *Eval, param: []const u8, v: Value) Error!*const Attr {
    return Attr.fromValue(v) orelse paramType(ev, param, "Attr", v);
}

/// The type of the attribute `a`, to be put inside another (Buck2's `coercer_for_inner`): not an `attrs.default_only` one, nor an
/// `attrs.exec_compatible_with` one.
fn nested(ev: *Eval, a: *const Attr) Error!*const AttrType {
    if (a.default_only) return ev.fail("`attrs.default_only()` cannot be used in nested attributes", &.{});
    if (a.exec_compatible_with != null) return ev.fail("`attrs.exec_compatible_with()` cannot be used in nested attributes", &.{});
    return a.ty;
}

/// The `doc` argument: `""` when not given.
fn docOf(ev: *Eval, v: ?Value) Error![]const u8 {
    const d = v orelse return "";
    if (d != .string) return paramType(ev, "doc", "str", d);
    return d.string;
}

/// A `bool` argument: `False` when not given.
fn boolOf(ev: *Eval, param: []const u8, v: ?Value) Error!bool {
    const b = v orelse return false;
    if (b != .bool) return paramType(ev, param, "bool", b);
    return b.bool;
}

/// starlark-rust's refusal of an argument of the wrong type (`unpack_named_param`).
fn paramType(ev: *Eval, param: []const u8, want: []const u8, v: Value) Error {
    const actual = try coerce.typeError(ev, ev.arena, v);
    return ev.fail("Type of parameter `{}` doesn't match, expected `{}`, actual `{}`", &.{ .{ .s = param }, .{ .s = want }, .{ .s = actual } });
}

