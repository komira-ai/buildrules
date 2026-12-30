//! What an analysis returned, as the bytes of the provider format (provider_format.zig, docs/provider-format.md): its providers, the
//! transitive set nodes they hold, each once, and its action records. `write` converts each value the providers hold, at any depth,
//! into the format's values, and refuses one a store cannot keep, naming where it is and the rule to change.
//!
//! **What a store keeps** is what engine/analysis/storable.zig says is storable: plain data, labels, artifacts (a promise artifact as the
//! artifact it resolved to), providers, `cmd_args` and Buck2's other values of data, transitive sets, artifact tags and the values they
//! tagged (engine/analysis/tag.zig), the project root, cell roots, `attrs.arg` values with what each macro resolved to, and definitions,
//! kept by their module and name (a function made by a `def` at the top level of its module and held by its global there, a rule, a
//! transitive set definition). A lambda, a closure (a function defined inside another function), a builtin, a bound method, a
//! `partial`, a type, a namespace, a transitive set definition no global named, a promise artifact no anon target resolved, and any
//! other value of the host are not; nor is a value nested past `provider_format.max_depth`, nor a dependency whose own providers are
//! not storable.
//! The refusal names the value by its path from the collection, written as Starlark reads it, a set's nodes by their place
//! below it:
//!
//!     the rule `r` of `root//pkg/defs.bzl` returned providers a store cannot keep: `providers[MyInfo].field.callback` holds a lambda of
//!     `root//pkg/defs.bzl`. Change `r` so that its providers hold data, or a function defined at the top level of a module, in its place
//!
//! | step | path |
//! |---|---|
//! | a provider of the collection, of a sub-target's collection | `[MyInfo]` |
//! | a field of a provider, a struct, a record or one of Buck2's values | `.name` |
//! | an element of a list, a tuple or a set; an argument of a `cmd_args` | `[0]` |
//! | the value of a dict at a key; the key itself | `["key"]`; `.keys()[0]` |
//! | a hidden argument of a `cmd_args`; its `relative_to` | `.hidden[0]`; `.relative_to` |
//! | a child of a set; its value; a projected or reduced value | `.children[0]`; `.value`; `.projections["p"]`, `.reductions["r"]` |
//! | the value a tag tagged | `.value` |
//!
//! **The nodes** are found as the providers are converted: a set met for the first time is given the next number and converted after
//! the providers, in turn (a list, not a recursion: a chain of sets is as long as the targets that made it). Their order in the bytes
//! is then the canonical one (`provider_format.place`), so equal providers give equal bytes, whatever order they were found in.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const actions = @import("actions");
const tset = @import("tset");
const dynamic = @import("dynamic");
const rule = @import("rule");
const format = @import("provider_format.zig");
const Value = eval.value.Value;

/// A rule, by its file (`cell//path`) and the global that names it there.
pub const RuleName = struct { module: []const u8, name: []const u8 };

/// What one analysis gives: the collection its implementation returned, the records of its actions, and its rule, which a refusal names.
pub const In = struct {
    providers: *const analysis.Collection,
    actions: []const actions.record.Record = &.{},
    rule: RuleName,
};

/// Why the providers were refused: the message, made in the allocator `write` was given.
pub const Refusal = struct { message: []const u8 = "" };

pub const Error = format.EncodeError || error{Unstorable};

/// What converting a value fails with.
const ConvError = Allocator.Error || error{Unstorable};

/// The bytes of what `in` holds, made in `a`; or `error.Unstorable`, with `refusal` saying which value of which provider a store
/// cannot keep.
pub fn write(a: Allocator, in: In, refusal: *Refusal) Error![]u8 {
    var c: Conv = .{ .a = a, .segs = try a.alloc(Seg, format.max_depth + 2) };
    const doc = c.document(in) catch |e| switch (e) {
        error.Unstorable => {
            refusal.message = try c.message(in.rule);
            return error.Unstorable;
        },
        error.OutOfMemory => return error.OutOfMemory,
    };
    // Every node was found from the providers, so each has its place.
    const found = try format.place(a, doc.nodes, doc.providers);
    const places = try a.alloc(u32, found.len);
    for (found, places) |p, *q| q.* = p.?;
    return format.encodePlaced(a, doc, places);
}

/// One step of the path to a value (the file comment's table).
const Seg = union(enum) {
    provider: []const u8,
    field: []const u8,
    index: usize,
    key: Value,
    key_of: usize,
    hidden: usize,
    child: usize,
    /// A set's value; the value a tag tagged.
    value,
    /// A projected or a reduced value of a node: `list` is `projections` or `reductions`.
    part: struct { list: []const u8, name: []const u8 },
};

/// Where a node was first met: in the providers (`parent` null), or in a node; the path from there.
const Origin = struct { parent: ?u32, path: []const Seg };

/// What a store cannot keep.
const Bad = union(enum) {
    lambda: []const u8,
    closure: Named,
    unheld: Named,
    builtin: []const u8,
    bound: []const u8,
    partial,
    unnamed_definition,
    dependency: []const u8,
    deep,
    unresolved: []const u8,
    other: []const u8,

    const Named = struct { name: []const u8, module: []const u8 };
};

const Conv = struct {
    a: Allocator,
    /// The path to the value being converted: `segs[0..depth]`, from the providers or from the node being converted.
    segs: []Seg,
    /// The sets found, by number, where each was first met, and the number of each.
    sets: std.ArrayList(*const tset.Set) = .empty,
    origins: std.ArrayList(Origin) = .empty,
    ids: std.AutoHashMapUnmanaged(*const tset.Set, u32) = .empty,
    /// The node whose values are being converted; null while the providers are.
    in_node: ?u32 = null,
    /// What was refused, at `segs[0..bad_depth]`.
    bad: Bad = .partial,
    bad_depth: usize = 0,

    fn document(c: *Conv, in: In) ConvError!format.Document {
        const providers = try c.collection(in.providers, 0);
        var nodes: std.ArrayList(format.Node) = .empty;
        var k: u32 = 0;
        while (k < c.sets.items.len) : (k += 1) try nodes.append(c.a, try c.node(k));
        return .{ .nodes = nodes.items, .providers = providers, .actions = in.actions };
    }

    fn refuse(c: *Conv, bad: Bad, depth: usize) ConvError {
        c.bad = bad;
        c.bad_depth = depth;
        return error.Unstorable;
    }

    fn collection(c: *Conv, col: *const analysis.Collection, depth: usize) ConvError![]const format.Instance {
        const out = try c.a.alloc(format.Instance, col.providers.len);
        for (col.providers, out) |i, *o| {
            c.segs[depth] = .{ .provider = i.provider.name.? };
            o.* = try c.instance(i, depth + 1);
        }
        return out;
    }

    fn instance(c: *Conv, i: *const analysis.Instance, depth: usize) ConvError!format.Instance {
        const p = i.provider;
        const fields = try c.a.alloc(format.Field, p.fields.len);
        for (p.fields, i.values, fields) |f, v, *o| {
            c.segs[depth] = .{ .field = f.name };
            o.* = .{ .name = f.name, .value = try c.value(v, depth + 1) };
        }
        return .{ .module = p.file, .name = p.name.?, .fields = fields };
    }

    fn node(c: *Conv, k: u32) ConvError!format.Node {
        const s = c.sets.items[k];
        c.in_node = k;
        const children = try c.a.alloc(u32, s.children.len);
        for (s.children, children, 0..) |child, *o, i| {
            c.segs[0] = .{ .child = i };
            o.* = try c.setId(child, 1);
        }
        var v: ?format.Value = null;
        if (s.value) |x| {
            c.segs[0] = .value;
            v = try c.value(x, 1);
        }
        const projections = try c.a.alloc(format.Value, s.projections.len);
        for (s.projections, projections, s.definition.projections[0..s.projections.len]) |x, *o, p| {
            c.segs[0] = .{ .part = .{ .list = "projections", .name = p.name } };
            o.* = try c.value(x, 1);
        }
        const reductions = try c.a.alloc(format.Value, s.reductions.len);
        for (s.reductions, reductions, s.definition.reductions) |x, *o, r| {
            c.segs[0] = .{ .part = .{ .list = "reductions", .name = r.name } };
            o.* = try c.value(x, 1);
        }
        // A set is made from a definition a global named only (set.zig refuses one no global has named).
        return .{
            .definition = .{ .module = s.definition.file, .name = s.definition.name.? },
            .owner = s.owner,
            .ordinal = s.ordinal,
            .children = children,
            .value = v,
            .projections = projections,
            .reductions = reductions,
        };
    }

    /// The number of the set `s`, met at `segs[0..depth]`: a new one, converted later, the first time.
    fn setId(c: *Conv, s: *const tset.Set, depth: usize) ConvError!u32 {
        if (c.ids.get(s)) |id| return id;
        const id: u32 = @intCast(c.sets.items.len);
        try c.sets.append(c.a, s);
        try c.origins.append(c.a, .{ .parent = c.in_node, .path = try c.a.dupe(Seg, c.segs[0..depth]) });
        try c.ids.put(c.a, s, id);
        return id;
    }

    fn values(c: *Conv, xs: []const Value, depth: usize) ConvError![]const format.Value {
        const out = try c.a.alloc(format.Value, xs.len);
        for (xs, out, 0..) |x, *o, i| {
            c.segs[depth] = .{ .index = i };
            o.* = try c.value(x, depth + 1);
        }
        return out;
    }

    fn named(c: *Conv, names: []const []const u8, xs: []const Value, depth: usize) ConvError![]const format.Field {
        const out = try c.a.alloc(format.Field, xs.len);
        for (names, xs, out) |n, x, *o| {
            c.segs[depth] = .{ .field = n };
            o.* = .{ .name = n, .value = try c.value(x, depth + 1) };
        }
        return out;
    }

    fn entries(c: *Conv, d: *const eval.value.Dict, depth: usize) ConvError![]const format.Entry {
        const out = try c.a.alloc(format.Entry, d.map.count());
        for (d.map.keys(), d.map.values(), out, 0..) |k, x, *o, i| {
            c.segs[depth] = .{ .key_of = i };
            const key = try c.value(k.value, depth + 1);
            c.segs[depth] = .{ .key = k.value };
            o.* = .{ .key = key, .value = try c.value(x, depth + 1) };
        }
        return out;
    }

    fn value(c: *Conv, v: Value, depth: usize) ConvError!format.Value {
        // The path holds the provider too: a value is at `depth - 1` as storable.zig and the reader count, which take less than
        // `max_depth`.
        if (depth > format.max_depth) return c.refuse(.deep, depth);
        return switch (v) {
            .none => .none,
            .bool => |b| .{ .bool = b },
            .int => |i| try int(c.a, i),
            .float => |f| .{ .float = format.floatBits(f) },
            .string => |s| .{ .string = s },
            .list => |l| .{ .list = try c.values(l.items.items, depth) },
            .tuple => |t| .{ .tuple = try c.values(t, depth) },
            .dict => |d| .{ .dict = try c.entries(d, depth) },
            .set => |s| blk: {
                const keys = try c.a.alloc(Value, s.map.count());
                for (s.map.keys(), keys) |k, *o| o.* = k.value;
                break :blk .{ .set = try c.values(keys, depth) };
            },
            .structure => |s| switch (s.kind) {
                .structure => .{ .structure = try c.named(s.names, s.values, depth) },
                .namespace => return c.refuse(.{ .other = "namespace" }, depth),
            },
            .record => |r| .{ .record = .{ .type_name = r.ty.name, .fields = try c.named(r.ty.names, r.values, depth) } },
            .enum_value => |e| .{ .enum_value = .{ .type_name = e.ty.name, .index = @intCast(e.index), .value = e.value } },
            .range => |r| .{ .range = .{ .start = r.start, .stop = r.stop, .step = r.step } },
            .function => |f| try c.function(f, depth),
            .builtin => |b| return c.refuse(.{ .builtin = b.name }, depth),
            .bound => |b| return c.refuse(.{ .bound = b.method.name }, depth),
            .partial => return c.refuse(.partial, depth),
            .type, .record_type, .field, .enum_type => return c.refuse(.{ .other = v.typeName() }, depth),
            .host => |h| try c.host(v, h, depth),
        };
    }

    fn function(c: *Conv, f: *const eval.value.Function, depth: usize) ConvError!format.Value {
        if (analysis.storable.topLevel(f)) return .{ .function = .{ .kind = .def, .module = f.module.path, .name = f.name } };
        if (std.mem.eql(u8, f.name, "lambda")) return c.refuse(.{ .lambda = f.module.path }, depth);
        const n: Bad.Named = .{ .name = f.name, .module = f.module.path };
        return c.refuse(if (analysis.storable.nested(f)) .{ .closure = n } else .{ .unheld = n }, depth);
    }

    fn host(c: *Conv, v: Value, h: eval.value.Host, depth: usize) ConvError!format.Value {
        if (analysis.Instance.fromValue(v)) |i| return .{ .provider = try c.instance(i, depth) };
        if (analysis.Collection.fromValue(v)) |col| return .{ .collection = try c.collection(col, depth) };
        if (analysis.collection.Dependency.fromValue(v)) |d| {
            if (!d.collection.storable) return c.refuse(.{ .dependency = d.label.text }, depth);
            return .{ .dependency = d.label.text };
        }
        if (analysis.label.Label.fromValue(v)) |l| return .{ .label = .{ .form = labelForm(l.form), .text = try l.of.text(c.a) } };
        if (analysis.label.CellPath.fromValue(v)) |p| return .{ .cell_path = p.text };
        if (analysis.Artifact.fromValue(v)) |x| return .{ .artifact = try c.artifact(x, depth - 1, depth) };
        if (analysis.OutputArtifact.fromValue(v)) |x| return .{ .output_artifact = try c.artifact(x.artifact, depth - 1, depth) };
        if (h.kind == &analysis.cmd_args.kind) return .{ .cmd_args = try c.cmdArgs(analysis.CmdArgs.fromValue(v).?, depth) };
        if (analysis.cmd_args.Inputs.fromValue(v)) |x| {
            // Its artifacts, then its groups (each a value of data a store keeps, as storable.zig says), as two lists.
            const artifacts = try c.a.alloc(format.Value, x.artifacts.len);
            for (x.artifacts, artifacts) |y, *o| o.* = .{ .artifact = try c.artifact(y, depth + 1, depth) };
            c.segs[depth] = .{ .field = "groups" };
            const groups = try c.values(x.groups, depth + 1);
            const fields = try c.a.dupe(format.Field, &.{ .{ .name = "artifacts", .value = .{ .list = artifacts } }, .{ .name = "groups", .value = .{ .list = groups } } });
            return .{ .object = .{ .kind = .command_line_inputs, .fields = fields } };
        }
        if (analysis.cmd_args.JsonArgs.fromValue(v)) |j| return c.object(.write_json_cli_args, &.{ "artifact", "content" }, &.{ j.artifact, j.content }, depth);
        if (h.kind == &analysis.build_info.validation_spec_kind) {
            const s = analysis.build_info.ValidationSpec.of(v);
            return c.object(.validation_spec, &.{ "name", "validation_result", "optional" }, &.{ .{ .string = s.name }, s.result, .{ .bool = s.optional } }, depth);
        }
        if (h.kind == &analysis.config_info.executor_kind) {
            const s: *const eval.value.Struct = @ptrCast(@alignCast(h.ptr));
            return .{ .object = .{ .kind = .command_executor_config, .fields = try c.named(s.names, s.values, depth) } };
        }
        if (h.kind == &analysis.test_info.resource_kind) {
            const r = analysis.test_info.Resource.of(v);
            return c.object(.required_test_local_resource, &.{ "name", "listing", "execution" }, &.{ .{ .string = r.name }, .{ .bool = r.listing }, .{ .bool = r.execution } }, depth);
        }
        if (tset.Set.fromValue(v)) |s| return .{ .tset = try c.setId(s, depth) };
        if (tset.projection.Projected.fromValue(v)) |p| return .{ .projection = .{
            .kind = if (h.kind == &tset.projection.args_kind) .args else .json,
            .node = try c.setId(p.set, depth),
            .index = @intCast(p.index),
            .ordering = ordering(p.ordering),
        } };
        if (tset.Definition.fromValue(v)) |d| {
            const n = d.name orelse return c.refuse(.unnamed_definition, depth);
            return .{ .function = .{ .kind = .transitive_set, .module = d.file, .name = n } };
        }
        if (h.kind == &rule.spec.kind) {
            const r: *const rule.Rule = @ptrCast(@alignCast(h.ptr));
            // A package that made a rule no global named is refused (engine/rule's package.zig).
            return .{ .function = .{ .kind = .rule, .module = r.path, .name = r.name.? } };
        }
        if (dynamic.values.DynamicValue.fromValue(v)) |d| return .{ .dynamic_value = .{ .owner = d.pending.owner.text, .step = d.pending.index } };
        if (analysis.label.isProjectRoot(v)) return c.object(.project_root, &.{}, &.{}, depth);
        if (analysis.label.CellRoot.fromValue(v)) |r| return c.object(.cell_root, &.{"cell"}, &.{.{ .string = r.cell }}, depth);
        if (analysis.macros.Resolved.fromValue(v)) |r| return c.resolved(r, depth);
        if (analysis.tag.Tag.fromValue(v)) |x| return .{ .artifact_tag = tagOf(x) };
        if (analysis.tag.Tagged.fromValue(v)) |x| {
            const out = try c.a.create(format.Tagged);
            c.segs[depth] = .value;
            out.* = .{
                .tag = tagOf(x.tag),
                .kind = if (analysis.tag.Tagged.fromLine(v) != null) .command_line else .value,
                .inputs_only = x.inputs_only,
                .value = try c.value(x.inner, depth + 1),
            };
            return .{ .tagged = out };
        }
        return c.refuse(.{ .other = h.kind.name }, depth);
    }

    /// The artifact `x`, at `nesting` as storable.zig and the reader count, met at `segs[0..depth]`: refused when its associated
    /// artifacts nest as deep as a reader reads (storable.zig, `within`).
    fn artifact(c: *Conv, x: *const analysis.Artifact, nesting: usize, depth: usize) ConvError!*const format.Artifact {
        // A promise artifact is kept as the artifact it resolved to; one no anon target resolved, a store cannot keep.
        const y = analysis.artifact.resolvedOf(x) orelse return c.refuse(.{ .unresolved = x.base.promise.promise.id }, depth);
        if (!analysis.storable.within(y, nesting)) return c.refuse(.deep, depth);
        return boxed(c.a, y);
    }

    /// One of Buck2's other values (`format.Object`), its fields named `names`.
    fn object(c: *Conv, kind: format.ObjectKind, names: []const []const u8, xs: []const Value, depth: usize) ConvError!format.Value {
        return .{ .object = .{ .kind = kind, .fields = try c.named(names, xs, depth) } };
    }

    /// An `attrs.arg` value: its parts, a literal as a string and a macro as a `macro` object of whether it is written to a file and
    /// what it resolved to, in a field named by its kind.
    /// Its parts are two levels below it, so one a level less deep than a value may be is refused; any macro is refused at its object
    /// where a query's outputs, four levels below it, would be deeper than a value may be (storable.zig, `resolved`).
    fn resolved(c: *Conv, r: *const analysis.macros.Resolved, depth: usize) ConvError!format.Value {
        if (depth + 2 > format.max_depth) return c.refuse(.deep, depth);
        const parts = try c.a.alloc(format.Value, r.parts.len);
        c.segs[depth] = .{ .field = "parts" };
        for (r.parts, parts, 0..) |p, *o, i| o.* = switch (p) {
            .literal => |text| .{ .string = text },
            .macro => |m| part: {
                c.segs[depth + 1] = .{ .index = i };
                break :part try c.macro(m, depth + 2);
            },
        };
        const fields = try c.a.alloc(format.Field, 2);
        fields[0] = .{ .name = "parts", .value = .{ .list = parts } };
        fields[1] = .{ .name = "anon_target_compatible", .value = .{ .bool = r.anon_target_compatible } };
        return .{ .object = .{ .kind = .resolved_string_with_macros, .fields = fields } };
    }

    /// A macro of an `attrs.arg` value, at `segs[0..depth]`.
    fn macro(c: *Conv, m: analysis.macros.Resolution, depth: usize) ConvError!format.Value {
        if (depth + 4 > format.max_depth) return c.refuse(.deep, depth);
        const name: []const u8, const v: format.Value = switch (m.value) {
            .location => |i| .{ "location", try c.fieldValue("location", i.toValue(), depth) },
            .source => |x| .{ "source", try c.fieldValue("source", x, depth) },
            .arg => |x| .{ "arg", try c.fieldValue("arg", x, depth) },
            .query => |q| .{ "query", try c.query(q, depth + 1) },
        };
        const fields = try c.a.alloc(format.Field, 2);
        fields[0] = .{ .name = "write_to_file", .value = .{ .bool = m.macro.write_to_file } };
        fields[1] = .{ .name = name, .value = v };
        return .{ .object = .{ .kind = .macro, .fields = fields } };
    }

    /// The value `x` of the field `name` of an object at `segs[0..depth]`.
    fn fieldValue(c: *Conv, name: []const u8, x: Value, depth: usize) ConvError!format.Value {
        c.segs[depth] = .{ .field = name };
        return c.value(x, depth + 1);
    }

    /// What a query macro resolved to, the value of the field `query` at `segs[0..depth]`: its expansion, its separator, the label of
    /// each result and the outputs of each.
    fn query(c: *Conv, q: *const analysis.macros.QueryValue, depth: usize) ConvError!format.Value {
        c.segs[depth - 1] = .{ .field = "query" };
        const targets = try c.a.alloc(format.Value, q.targets.len);
        for (q.targets, targets) |x, *o| o.* = .{ .string = x };
        const outputs = try c.a.alloc(format.Value, q.outputs.len);
        c.segs[depth] = .{ .field = "outputs" };
        for (q.outputs, outputs, 0..) |os, *o, i| {
            c.segs[depth + 1] = .{ .index = i };
            o.* = .{ .list = try c.values(os, depth + 2) };
        }
        const fields = try c.a.alloc(format.Field, 4);
        fields[0] = .{ .name = "expansion", .value = .{ .string = q.expansion.word() } };
        fields[1] = .{ .name = "separator", .value = .{ .string = q.separator } };
        fields[2] = .{ .name = "targets", .value = .{ .list = targets } };
        fields[3] = .{ .name = "outputs", .value = .{ .list = outputs } };
        return .{ .object = .{ .kind = .query_result, .fields = fields } };
    }

    fn cmdArgs(c: *Conv, x: *const analysis.CmdArgs, depth: usize) ConvError!*const format.CmdArgs {
        const out = try c.a.create(format.CmdArgs);
        out.* = .{ .items = try c.values(x.items.items, depth) };
        const hidden = try c.a.alloc(format.Value, x.hidden.items.len);
        for (x.hidden.items, hidden, 0..) |y, *o, i| {
            c.segs[depth] = .{ .hidden = i };
            o.* = try c.value(y, depth + 1);
        }
        out.hidden = hidden;
        const p = x.options orelse return out;
        var relative_to: ?*const format.Value = null;
        if (p.relative_to) |r| {
            c.segs[depth] = .{ .field = "relative_to" };
            const y = try c.a.create(format.Value);
            y.* = try c.value(r, depth + 1);
            relative_to = y;
        }
        const replacements = try c.a.alloc(format.Replacement, p.replacements.len);
        for (p.replacements, replacements) |r, *o| o.* = .{ .pattern = r.pattern, .replacement = r.replacement };
        out.options = .{
            .relative_to = relative_to,
            .relative_to_parent = p.relative_to_parent,
            .absolute_prefix = p.absolute_prefix,
            .absolute_suffix = p.absolute_suffix,
            .parent = p.parent,
            .ignore_artifacts = p.ignore_artifacts,
            .salt_hidden = p.salt_hidden,
            .delimiter = p.delimiter,
            .format = p.format,
            .prepend = p.prepend,
            .quote = p.quote,
            .replacements = replacements,
        };
        return out;
    }

    /// The refusal's text (the file comment): the path from the collection, through the node each node was first met in.
    fn message(c: *Conv, r: RuleName) Allocator.Error![]const u8 {
        var parts: std.ArrayList([]const Seg) = .empty;
        try parts.append(c.a, c.segs[0..c.bad_depth]);
        var at = c.in_node;
        while (at) |k| {
            try parts.append(c.a, c.origins.items[k].path);
            at = c.origins.items[k].parent;
        }
        var texts: std.ArrayList([]const u8) = .empty;
        try texts.append(c.a, "providers");
        var i = parts.items.len;
        while (i > 0) {
            i -= 1;
            for (parts.items[i]) |s| try texts.append(c.a, try segText(c.a, s));
        }
        const path = try std.mem.concat(c.a, u8, texts.items);
        return std.fmt.allocPrint(c.a, "the rule `{s}` of `{s}` returned providers a store cannot keep: `{s}` holds {s}. Change `{s}` so that its providers hold data, or a function defined at the top level of a module, in its place", .{ r.name, r.module, path, try badText(c.a, c.bad), r.name });
    }
};

fn segText(a: Allocator, s: Seg) Allocator.Error![]const u8 {
    return switch (s) {
        .provider => |n| std.fmt.allocPrint(a, "[{s}]", .{n}),
        .field => |n| std.fmt.allocPrint(a, ".{s}", .{n}),
        .index => |i| std.fmt.allocPrint(a, "[{d}]", .{i}),
        .key => |k| std.fmt.allocPrint(a, "[{f}]", .{Repr{ .v = k }}),
        .key_of => |i| std.fmt.allocPrint(a, ".keys()[{d}]", .{i}),
        .hidden => |i| std.fmt.allocPrint(a, ".hidden[{d}]", .{i}),
        .child => |i| std.fmt.allocPrint(a, ".children[{d}]", .{i}),
        .value => ".value",
        .part => |p| std.fmt.allocPrint(a, ".{s}[\"{s}\"]", .{ p.list, p.name }),
    };
}

fn badText(a: Allocator, bad: Bad) Allocator.Error![]const u8 {
    return switch (bad) {
        .lambda => |m| std.fmt.allocPrint(a, "a lambda of `{s}`", .{m}),
        .closure => |f| std.fmt.allocPrint(a, "the function `{s}` of `{s}`, defined inside another function (a closure)", .{ f.name, f.module }),
        .unheld => |f| std.fmt.allocPrint(a, "the function `{s}` of `{s}`, which no global of its module holds", .{ f.name, f.module }),
        .builtin => |n| std.fmt.allocPrint(a, "the builtin function `{s}`", .{n}),
        .bound => |n| std.fmt.allocPrint(a, "the method `{s}`, bound to a value", .{n}),
        .partial => "a `partial`",
        .unnamed_definition => "a transitive set definition no global named",
        .dependency => |l| std.fmt.allocPrint(a, "the dependency `{s}`, whose providers a store cannot keep", .{l}),
        .deep => std.fmt.allocPrint(a, "a value nested deeper than {d}", .{format.max_depth}),
        .unresolved => |id| std.fmt.allocPrint(a, "the promise artifact `{s}`, which no anon target resolved", .{id}),
        .other => |t| std.fmt.allocPrint(a, "a value of type `{s}`", .{t}),
    };
}

/// A value as `repr` writes it.
const Repr = struct {
    v: Value,
    pub fn format(r: Repr, w: *std.Io.Writer) std.Io.Writer.Error!void {
        return eval.value.writeRepr(w, r.v, 0);
    }
};

fn int(a: Allocator, i: eval.value.Int) Allocator.Error!format.Value {
    const b = switch (i) {
        .small => |n| return .{ .int = n },
        .big => |x| x,
    };
    // A big int holds no value an i64 holds (int.zig), and its last limb is not zero: the magnitude's last byte is in that limb.
    const bytes = try a.alloc(u8, b.limbs.len * 8);
    for (b.limbs, 0..) |l, k| std.mem.writeInt(u64, bytes[k * 8 ..][0..8], l, .little);
    var n = bytes.len;
    while (bytes[n - 1] == 0) n -= 1;
    return .{ .big_int = .{ .negative = !b.positive, .magnitude = bytes[0..n] } };
}

fn boxed(a: Allocator, x: *const analysis.Artifact) Allocator.Error!*const format.Artifact {
    const out = try a.create(format.Artifact);
    out.* = try artifact(a, x);
    return out;
}

fn artifact(a: Allocator, x: *const analysis.Artifact) Allocator.Error!format.Artifact {
    const associated = try a.alloc(format.Artifact, x.associated.len);
    for (x.associated, associated) |y, *o| o.* = try artifact(a, y);
    const base: format.Base = switch (x.base) {
        .source => |s| .{ .source = .{ .cell = s.package.cell, .package = s.package.path, .path = s.path } },
        .output => |o| .{
            .output = .{
                .owner = o.owner.text,
                .step = o.owner.dynamic,
                .path = o.path,
                .hidden = @intCast(o.hidden),
                .type = actions.registry.typeOf(o),
                .content_based = o.content_based,
                // An analysis is done once every output it declared is bound: to an action, or else to a dynamic step.
                .binding = if (o.action) |n| .{ .action = n } else .{ .dynamic = o.dynamic.? },
                .tree = o.tree,
            },
        },
        // An associated promise artifact was resolved with every other promise of the analysis, before the analysis was done.
        .promise => |p| return artifact(a, p.promise.resolved.?),
    };
    return .{ .base = base, .projected = x.projected, .hidden = @intCast(x.hidden), .associated = associated };
}

fn tagOf(x: *const analysis.tag.Tag) format.ArtifactTag {
    return .{ .owner = x.owner, .index = x.index };
}

fn labelForm(f: analysis.label.Form) format.LabelForm {
    return switch (f) {
        .providers => .providers,
        .configured_target => .configured_target,
        .target => .target,
        .unconfigured => .unconfigured,
    };
}

fn ordering(o: tset.order.Ordering) format.Ordering {
    return switch (o) {
        .preorder => .preorder,
        .postorder => .postorder,
        .topological => .topological,
        .bfs => .bfs,
        .dfs => .dfs,
    };
}
