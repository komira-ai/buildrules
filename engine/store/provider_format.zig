//! The provider format (`PRV`, versions 1 and 2): what one analysis gives a store to keep, as data and as canonical bytes: the providers its
//! implementation returned, the transitive set nodes they hold (a graph, each node once), and the records of the actions it registered
//! (engine/actions/record.zig, `TACT`). Its dependents read it back to have the providers without running the analysis again.
//! docs/provider-format.md is the whole format: each tag and its bytes, the canonical order, and what a reader refuses.
//!
//! A `Document` holds nothing of the evaluator: no Starlark value, no pointer into an analysis. provider_values.zig makes the bytes of
//! what an analysis returned (and refuses a value a store cannot keep); this file writes a `Document` (`encode`) and reads one
//! (`decode`), which refuses whatever is not the canonical form, so one document has one encoding, and names where it stopped
//! (`Diagnostic`, `explain`). Nothing is skipped: an unknown version, tag or choice byte is refused, as are bytes after the end.
//! A document is written as version 1 unless it holds what version 2 adds (an artifact tag, a tagged value, or an object of the
//! project root or a cell root), so a document of version 1 has the bytes it always had.
//!
//! The nodes are written once each, every node after each node it refers to, in the order a depth-first walk from the providers
//! finishes them (`place`): the walk goes into the references of each node in the order its bytes hold them. A reference to a node is
//! its index, below the index of the node that holds it, so the graph a reader builds has no cycle and is read without recursion: a
//! chain of ten thousand sets is ten thousand nodes, each read in turn.

const std = @import("std");
const Allocator = std.mem.Allocator;
const record = @import("actions").record;

pub const magic = "PRV";
/// The newest version: version 1, the tags `artifact_tag` and `tagged`, and the object kinds `project_root` and `cell_root`. The reader
/// reads it and version 1.
pub const version: u8 = 2;

/// The deepest a value nests, as the evaluator's `max_nesting`: a reader refuses a deeper one, so reading a value never recurses past
/// it.
pub const max_depth = 1000;

// ---------------------------------------------------------------------------------------------------------------------------------
// The document.

/// What one analysis gives a store.
pub const Document = struct {
    /// The transitive set nodes, each after every node it refers to.
    nodes: []const Node = &.{},
    /// The providers, in the order the implementation returned them: the collection.
    providers: []const Instance = &.{},
    actions: []const record.Record = &.{},
};

/// A definition kept by its module (`cell//path` of its `.bzl` file) and its name there.
pub const Ref = struct { module: []const u8, name: []const u8 };

/// One transitive set node: the definition it is of, who made it (the analysis's owner and the node's number among the sets that
/// analysis made: two calls are two nodes), its children (indexes of nodes before it), its value, and the projected and reduced values
/// made when it was made, by the index of the projection or reduction in its definition.
pub const Node = struct {
    definition: Ref,
    owner: []const u8,
    ordinal: u32,
    children: []const u32 = &.{},
    value: ?Value = null,
    projections: []const Value = &.{},
    reductions: []const Value = &.{},
};

/// A provider instance: its provider type by module and name (a builtin provider's module is empty), and its fields in the type's
/// order.
pub const Instance = struct {
    module: []const u8,
    name: []const u8,
    fields: []const Field = &.{},
};

pub const Field = struct { name: []const u8, value: Value };
pub const Entry = struct { key: Value, value: Value };

/// Each tag of a value, as its byte.
pub const Tag = enum(u8) {
    none = 1,
    bool = 2,
    int = 3,
    big_int = 4,
    float = 5,
    string = 6,
    list = 7,
    tuple = 8,
    dict = 9,
    set = 10,
    structure = 11,
    record = 12,
    enum_value = 13,
    range = 14,
    provider = 15,
    collection = 16,
    label = 17,
    dependency = 18,
    cell_path = 19,
    artifact = 20,
    output_artifact = 21,
    cmd_args = 22,
    tset = 23,
    projection = 24,
    function = 25,
    dynamic_value = 26,
    object = 27,
    artifact_tag = 28,
    tagged = 29,
};

/// A value a provider holds.
pub const Value = union(Tag) {
    none,
    bool: bool,
    /// An int that fits in 64 bits.
    int: i64,
    big_int: BigInt,
    /// A float's bits; every NaN is the one quiet NaN, 0x7ff8000000000000.
    float: u64,
    string: []const u8,
    list: []const Value,
    tuple: []const Value,
    /// The entries in the dict's order (the order of first insertion), each key once.
    dict: []const Entry,
    /// The elements in the set's order, each once.
    set: []const Value,
    /// A struct's fields in the order of the call that made it.
    structure: []const Field,
    record: Record,
    enum_value: EnumValue,
    range: Range,
    provider: Instance,
    /// A collection of providers a value holds (a sub-target's, in `DefaultInfo.sub_targets`).
    collection: []const Instance,
    label: Label,
    /// A dependency, as its label's text: its providers are its target's own document.
    dependency: []const u8,
    /// A package, `cell//path`.
    cell_path: []const u8,
    artifact: *const Artifact,
    /// What `as_output()` gives: the artifact an action writes.
    output_artifact: *const Artifact,
    cmd_args: *const CmdArgs,
    /// A transitive set: the index of its node.
    tset: u32,
    projection: Projection,
    function: Function,
    dynamic_value: DynamicValue,
    object: Object,
    /// `ctx.actions.artifact_tag()`, version 2.
    artifact_tag: ArtifactTag,
    /// What a tag's `tag_artifacts` or `tag_inputs` gave, version 2.
    tagged: *const Tagged,
};

/// An int of more than 64 bits: its sign and its magnitude, little-endian, with no zero byte last.
pub const BigInt = struct { negative: bool, magnitude: []const u8 };

/// A record: the name of its type (the global that named it, if one did), and its fields in the type's order.
pub const Record = struct { type_name: ?[]const u8, fields: []const Field };

/// A value of an enum: the name of its type (if a global named it), its index among the type's values, and its string.
pub const EnumValue = struct { type_name: ?[]const u8, index: u32, value: []const u8 };

pub const Range = struct { start: i64, stop: i64, step: i64 };

/// Which of the label types a label is (engine/analysis/label.zig, `Form`).
pub const LabelForm = enum(u8) { providers = 1, configured_target = 2, target = 3, unconfigured = 4 };

/// A label: its form and the text of the configured label it was made from, whole (sub-target, configuration and execution
/// configuration), which every form is read from.
pub const Label = struct { form: LabelForm, text: []const u8 };

/// A file or directory: a source of a package, or an output an action writes, projected to a path below it.
pub const Artifact = struct {
    base: Base,
    /// Below the base; empty when the artifact is not projected.
    projected: []const u8 = "",
    /// The parts of the base's path and the projection that its short path leaves out.
    hidden: u32 = 0,
    /// What a command line that reads it reads too (engine/analysis/artifact.zig).
    associated: []const Artifact = &.{},
};

pub const Base = union(enum) {
    /// A file or directory of a package: the cell, the package's path below it, the path below the package.
    source: struct { cell: []const u8, package: []const u8, path: []const u8 },
    output: Output,
};

/// An output an analysis declared.
pub const Output = struct {
    /// The configured target that declared it, as text.
    owner: []const u8,
    /// The number of the dynamic step whose analysis declared it; null for the target's own analysis.
    step: ?u32 = null,
    /// The declared name with its prefix: the path below the owner's output directory.
    path: []const u8,
    /// The parts of `path` its short path leaves out: its prefix.
    hidden: u32 = 0,
    type: record.OutputType,
    content_based: bool,
    /// What produces it.
    binding: Binding,
    /// A directory output's tree, once the action that produces it ran: the digest the store names its folder record by.
    tree: ?[32]u8 = null,
};

/// The action that produces an output (its index among its owner's actions), or the dynamic step (its number).
pub const Binding = union(enum) { action: u32, dynamic: u32 };

/// A `cmd_args`: its arguments, its hidden arguments, and its options when it was given any.
pub const CmdArgs = struct {
    items: []const Value = &.{},
    hidden: []const Value = &.{},
    options: ?Options = null,
};

/// The options of a `cmd_args` (engine/analysis/cmd_args.zig, `Options`).
pub const Options = struct {
    relative_to: ?*const Value = null,
    relative_to_parent: u32 = 0,
    absolute_prefix: ?[]const u8 = null,
    absolute_suffix: ?[]const u8 = null,
    parent: u32 = 0,
    ignore_artifacts: bool = false,
    salt_hidden: bool = false,
    delimiter: ?[]const u8 = null,
    format: ?[]const u8 = null,
    prepend: ?[]const u8 = null,
    quote: bool = false,
    /// `replace_regex`, in order: each pattern as written and its replacement.
    replacements: []const Replacement = &.{},
};

pub const Replacement = struct { pattern: []const u8, replacement: []const u8 };

/// A transitive set's projection: of which kind, of which node, which projection of its definition, in which order.
pub const Projection = struct { kind: ProjectionKind, node: u32, index: u32, ordering: Ordering };
pub const ProjectionKind = enum(u8) { args = 1, json = 2 };
/// The orders a set is traversed in (engine/tset/order.zig).
pub const Ordering = enum(u8) { preorder = 1, postorder = 2, topological = 3, bfs = 4, dfs = 5 };

/// A definition a value holds, kept by its module and name: a function made by a `def` at the top level of its module, a rule, or a
/// transitive set definition.
pub const Function = struct { kind: FunctionKind, module: []const u8, name: []const u8 };
pub const FunctionKind = enum(u8) { def = 1, rule = 2, transitive_set = 3 };

/// What `dynamic_output_new` gave: the step of the target `owner` (its text) numbered `step`.
pub const DynamicValue = struct { owner: []const u8, step: u32 };

/// A value of one of Buck2's other types a provider may hold, as its fields: `ValidationSpec` (`name`, `validation_result`,
/// `optional`), `CommandExecutorConfig` (its fields), `RequiredTestLocalResource` (`name`, `listing`, `execution`),
/// `CommandLineInputs` (`artifacts`, `groups`), `WriteJsonCliArgs` (`artifact`, `content`), `ResolvedStringWithMacros` (`parts`:
/// provider_values.zig, `resolved`) and, in version 2, the project root (no fields) and a cell root (`cell`).
pub const Object = struct { kind: ObjectKind, fields: []const Field };
pub const ObjectKind = enum(u8) {
    validation_spec = 1,
    command_executor_config = 2,
    required_test_local_resource = 3,
    command_line_inputs = 4,
    write_json_cli_args = 5,
    resolved_string_with_macros = 6,
    /// Version 2: `ctx.label.project_root`, no fields.
    project_root = 7,
    /// Version 2: a cell's root (`ctx.label.cell_root`): `cell`, the cell's name.
    cell_root = 8,

    /// The last kind of version 1.
    const last_of_version_1: ObjectKind = .resolved_string_with_macros;

    fn newer(k: ObjectKind) bool {
        return @intFromEnum(k) > @intFromEnum(last_of_version_1);
    }
};

/// The last object kind of version `v` (1 or `version`): the kinds of a version are 1 to it.
fn lastKindOf(v: u8) u8 {
    return if (v == 1) @intFromEnum(ObjectKind.last_of_version_1) else last_object_kind;
}

/// The last kind of `ObjectKind`, whose kinds are 1 to it.
const last_object_kind: u8 = blk: {
    const kinds = std.meta.fields(ObjectKind);
    for (kinds, 1..) |k, n| std.debug.assert(k.value == n);
    break :blk kinds.len;
};

/// An artifact tag (engine/analysis/tag.zig): the analysis that made it (its owner's text, with its dynamic step's when one made it)
/// and its number there. Two tags are one tag when both are equal.
pub const ArtifactTag = struct { owner: []const u8, index: u32 };

/// A value `tag` tagged: a `TaggedValue`, or a `TaggedCommandLine` (a command-line argument), and whether only its inputs are tagged
/// (`tag_inputs`).
pub const Tagged = struct { tag: ArtifactTag, kind: TaggedKind, inputs_only: bool, value: Value };
pub const TaggedKind = enum(u8) { value = 1, command_line = 2 };

/// The bits a float is written as: its own, or, for any NaN, the one quiet NaN.
pub fn floatBits(f: f64) u64 {
    return if (std.math.isNan(f)) canonical_nan else @bitCast(f);
}

const canonical_nan: u64 = 0x7ff8000000000000;

// ---------------------------------------------------------------------------------------------------------------------------------
// Writing.

pub const EncodeError = record.EncodeError;

/// The bytes of `d`, its nodes in the order they are in. A record of `d.actions` that `record.encode` refuses is refused.
pub fn encode(a: Allocator, d: Document) EncodeError![]u8 {
    const same = try a.alloc(u32, d.nodes.len);
    for (same, 0..) |*p, k| p.* = @intCast(k);
    return encodePlaced(a, d, same);
}

/// The bytes of `d`, with each node written at the index `place` gives it, its references renumbered to match: what
/// provider_values.zig writes once `place` has ordered the nodes it found.
pub fn encodePlaced(a: Allocator, d: Document, places: []const u32) EncodeError![]u8 {
    const tacts = try a.alloc([]const u8, d.actions.len);
    for (d.actions, tacts) |r, *b| b.* = try record.encode(a, r);
    const at = try a.alloc(u32, d.nodes.len);
    for (places, 0..) |p, k| at[p] = @intCast(k);
    // Once to count the bytes and find the version, once to write them: no write can fail.
    var count: Out = .{ .place = places };
    count.document(d, at, tacts);
    var fill: Out = .{ .place = places, .buf = try a.alloc(u8, count.n), .version = if (count.newer) version else 1 };
    fill.document(d, at, tacts);
    return fill.buf.?;
}

const Out = struct {
    /// Null while counting.
    buf: ?[]u8 = null,
    n: usize = 0,
    place: []const u32,
    /// The version byte written: what counting found.
    version: u8 = 1,
    /// Whether a value of version 2 was written.
    newer: bool = false,

    fn bytes(o: *Out, b: []const u8) void {
        if (o.buf) |buf| @memcpy(buf[o.n..][0..b.len], b);
        o.n += b.len;
    }

    fn byte(o: *Out, b: u8) void {
        o.bytes(&.{b});
    }

    fn flag(o: *Out, b: bool) void {
        o.byte(@intFromBool(b));
    }

    fn uvarint(o: *Out, v: u64) void {
        var tmp: [10]u8 = undefined;
        var x = v;
        var k: usize = 0;
        while (x >= 0x80) : (k += 1) {
            tmp[k] = @as(u8, @truncate(x)) | 0x80;
            x >>= 7;
        }
        tmp[k] = @truncate(x);
        o.bytes(tmp[0 .. k + 1]);
    }

    /// Zigzag: 0, -1, 1, -2, ... are 0, 1, 2, 3, ...
    fn svarint(o: *Out, v: i64) void {
        o.uvarint(@bitCast((v << 1) ^ (v >> 63)));
    }

    fn str(o: *Out, s: []const u8) void {
        o.uvarint(s.len);
        o.bytes(s);
    }

    fn optStr(o: *Out, s: ?[]const u8) void {
        o.flag(s != null);
        if (s) |x| o.str(x);
    }

    fn ref(o: *Out, n: u32) void {
        o.uvarint(o.place[n]);
    }

    fn document(o: *Out, d: Document, at: []const u32, tacts: []const []const u8) void {
        o.bytes(magic);
        o.byte(o.version);
        o.uvarint(d.nodes.len);
        for (at) |k| o.node(d.nodes[k]);
        o.uvarint(d.providers.len);
        for (d.providers) |i| o.instance(i);
        o.uvarint(tacts.len);
        for (tacts) |b| o.str(b);
    }

    fn node(o: *Out, n: Node) void {
        o.str(n.definition.module);
        o.str(n.definition.name);
        o.str(n.owner);
        o.uvarint(n.ordinal);
        o.uvarint(n.children.len);
        for (n.children) |c| o.ref(c);
        o.flag(n.value != null);
        if (n.value) |v| o.value(v);
        o.values(n.projections);
        o.values(n.reductions);
    }

    fn instance(o: *Out, i: Instance) void {
        o.str(i.module);
        o.str(i.name);
        o.fields(i.fields);
    }

    fn fields(o: *Out, fs: []const Field) void {
        o.uvarint(fs.len);
        for (fs) |f| {
            o.str(f.name);
            o.value(f.value);
        }
    }

    fn values(o: *Out, vs: []const Value) void {
        o.uvarint(vs.len);
        for (vs) |v| o.value(v);
    }

    fn value(o: *Out, v: Value) void {
        o.byte(@intFromEnum(v));
        switch (v) {
            .none => {},
            .bool => |b| o.flag(b),
            .int => |i| o.svarint(i),
            .big_int => |b| {
                o.flag(b.negative);
                o.str(b.magnitude);
            },
            // Any NaN as the one the reader takes.
            .float => |bits| o.bytes(&std.mem.toBytes(std.mem.nativeToLittle(u64, if (std.math.isNan(@as(f64, @bitCast(bits)))) canonical_nan else bits))),
            .string, .dependency, .cell_path => |s| o.str(s),
            .list, .tuple, .set => |vs| o.values(vs),
            .dict => |es| {
                o.uvarint(es.len);
                for (es) |e| {
                    o.value(e.key);
                    o.value(e.value);
                }
            },
            .structure => |fs| o.fields(fs),
            .record => |r| {
                o.optStr(r.type_name);
                o.fields(r.fields);
            },
            .enum_value => |e| {
                o.optStr(e.type_name);
                o.uvarint(e.index);
                o.str(e.value);
            },
            .range => |r| {
                o.svarint(r.start);
                o.svarint(r.stop);
                o.svarint(r.step);
            },
            .provider => |i| o.instance(i),
            .collection => |is| {
                o.uvarint(is.len);
                for (is) |i| o.instance(i);
            },
            .label => |l| {
                o.byte(@intFromEnum(l.form));
                o.str(l.text);
            },
            .artifact, .output_artifact => |x| o.artifact(x.*),
            .cmd_args => |c| o.cmdArgs(c.*),
            .tset => |n| o.ref(n),
            .projection => |p| {
                o.byte(@intFromEnum(p.kind));
                o.ref(p.node);
                o.uvarint(p.index);
                o.byte(@intFromEnum(p.ordering));
            },
            .function => |f| {
                o.byte(@intFromEnum(f.kind));
                o.str(f.module);
                o.str(f.name);
            },
            .dynamic_value => |d| {
                o.str(d.owner);
                o.uvarint(d.step);
            },
            .object => |x| {
                if (x.kind.newer()) o.newer = true;
                o.byte(@intFromEnum(x.kind));
                o.fields(x.fields);
            },
            .artifact_tag => |x| o.artifactTag(x),
            .tagged => |x| {
                o.artifactTag(x.tag);
                o.byte(@intFromEnum(x.kind));
                o.flag(x.inputs_only);
                o.value(x.value);
            },
        }
    }

    fn artifactTag(o: *Out, x: ArtifactTag) void {
        o.newer = true;
        o.str(x.owner);
        o.uvarint(x.index);
    }

    fn artifact(o: *Out, x: Artifact) void {
        switch (x.base) {
            .source => |s| {
                o.byte(1);
                o.str(s.cell);
                o.str(s.package);
                o.str(s.path);
            },
            .output => |p| {
                o.byte(2);
                o.str(p.owner);
                o.flag(p.step != null);
                if (p.step) |s| o.uvarint(s);
                o.str(p.path);
                o.uvarint(p.hidden);
                o.byte(@intFromEnum(p.type));
                o.flag(p.content_based);
                switch (p.binding) {
                    .action => |n| {
                        o.byte(1);
                        o.uvarint(n);
                    },
                    .dynamic => |n| {
                        o.byte(2);
                        o.uvarint(n);
                    },
                }
                o.flag(p.tree != null);
                if (p.tree) |t| o.bytes(&t);
            },
        }
        o.str(x.projected);
        o.uvarint(x.hidden);
        o.uvarint(x.associated.len);
        for (x.associated) |y| o.artifact(y);
    }

    fn cmdArgs(o: *Out, c: CmdArgs) void {
        o.values(c.items);
        o.values(c.hidden);
        o.flag(c.options != null);
        const p = c.options orelse return;
        o.flag(p.relative_to != null);
        if (p.relative_to) |r| o.value(r.*);
        o.uvarint(p.relative_to_parent);
        o.optStr(p.absolute_prefix);
        o.optStr(p.absolute_suffix);
        o.uvarint(p.parent);
        o.flag(p.ignore_artifacts);
        o.flag(p.salt_hidden);
        o.optStr(p.delimiter);
        o.optStr(p.format);
        o.optStr(p.prepend);
        o.flag(p.quote);
        o.uvarint(p.replacements.len);
        for (p.replacements) |r| {
            o.str(r.pattern);
            o.str(r.replacement);
        }
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// The order of the nodes.

/// The index each node has in the canonical order (null for a node nothing refers to): the order in which a depth-first walk finishes
/// the nodes, starting from each node the providers refer to, in the order their bytes refer to them, and going into the references of
/// each node (its children, then each node its value, projected values and reduced values refer to) in the order its bytes hold them.
/// The references of a node must make no cycle. Walks with a stack of its own, not by recursion.
pub fn place(a: Allocator, nodes: []const Node, providers: []const Instance) Allocator.Error![]?u32 {
    var roots: std.ArrayList(u32) = .empty;
    for (providers) |i| try refsOfFields(a, i.fields, &roots);
    const refs = try a.alloc([]const u32, nodes.len);
    for (nodes, refs) |n, *r| {
        var out: std.ArrayList(u32) = .empty;
        try out.appendSlice(a, n.children);
        if (n.value) |v| try refsOf(a, v, &out);
        for (n.projections) |v| try refsOf(a, v, &out);
        for (n.reductions) |v| try refsOf(a, v, &out);
        r.* = out.items;
    }
    const out = try a.alloc(?u32, nodes.len);
    @memset(out, null);
    const seen = try a.alloc(bool, nodes.len);
    @memset(seen, false);
    const Frame = struct { node: u32, next: usize };
    var stack: std.ArrayList(Frame) = .empty;
    var finished: u32 = 0;
    for (roots.items) |root| {
        if (seen[root]) continue;
        seen[root] = true;
        try stack.append(a, .{ .node = root, .next = 0 });
        while (stack.items.len != 0) {
            const top = &stack.items[stack.items.len - 1];
            if (top.next == refs[top.node].len) {
                out[top.node] = finished;
                finished += 1;
                stack.items.len -= 1;
                continue;
            }
            const c = refs[top.node][top.next];
            top.next += 1;
            if (seen[c]) continue;
            seen[c] = true;
            try stack.append(a, .{ .node = c, .next = 0 });
        }
    }
    return out;
}

fn refsOfFields(a: Allocator, fs: []const Field, out: *std.ArrayList(u32)) Allocator.Error!void {
    for (fs) |f| try refsOf(a, f.value, out);
}

fn refsOfValues(a: Allocator, vs: []const Value, out: *std.ArrayList(u32)) Allocator.Error!void {
    for (vs) |v| try refsOf(a, v, out);
}

/// Appends the nodes `v` refers to, in the order its bytes hold them.
fn refsOf(a: Allocator, v: Value, out: *std.ArrayList(u32)) Allocator.Error!void {
    switch (v) {
        .none, .bool, .int, .big_int, .float, .string, .enum_value, .range, .label, .dependency, .cell_path, .artifact, .output_artifact, .function, .dynamic_value, .artifact_tag => {},
        .list, .tuple, .set => |vs| try refsOfValues(a, vs, out),
        .dict => |es| for (es) |e| {
            try refsOf(a, e.key, out);
            try refsOf(a, e.value, out);
        },
        .structure => |fs| try refsOfFields(a, fs, out),
        .record => |r| try refsOfFields(a, r.fields, out),
        .object => |x| try refsOfFields(a, x.fields, out),
        .provider => |i| try refsOfFields(a, i.fields, out),
        .collection => |is| for (is) |i| try refsOfFields(a, i.fields, out),
        .cmd_args => |c| {
            try refsOfValues(a, c.items, out);
            try refsOfValues(a, c.hidden, out);
            if (c.options) |p| if (p.relative_to) |r| try refsOf(a, r.*, out);
        },
        .tset => |n| try out.append(a, n),
        .projection => |p| try out.append(a, p.node),
        .tagged => |x| try refsOf(a, x.value, out),
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Reading.

/// Why bytes are not a document.
pub const DecodeError = Allocator.Error || error{
    /// The bytes do not begin with `PRV`.
    BadMagic,
    /// A version this reader does not read (`Diagnostic.version`).
    UnknownVersion,
    /// The bytes end inside a field: `Diagnostic.offset` is where they end.
    Truncated,
    /// Bytes after the last action record.
    TrailingBytes,
    /// A varint with a last byte of zero after the first: not in its shortest form.
    NonMinimalVarint,
    /// A varint past 64 bits, or a number past its field.
    VarintOverflow,
    /// A tag byte that names no tag of the document's version.
    UnknownTag,
    /// A byte that holds a choice (a label's form, an artifact's base, an output's type or binding, a projection's kind or order, a
    /// function's or an object's kind) and holds none of its values, or an object kind of version 2 in bytes of version 1.
    UnknownValue,
    /// A bool or an option's byte other than 0 and 1.
    BadFlag,
    /// A key of a dict, an element of a set, a field's name or a provider of a collection twice; or one node written twice.
    Duplicate,
    /// A reference to a node at or after the node that holds it (or past the last node, from the providers).
    BadReference,
    /// A node nothing refers to.
    Unreferenced,
    /// A node out of the canonical order (`place`).
    OutOfOrder,
    /// A value nested past `max_depth`.
    TooDeep,
    /// A value with a form its encoding does not have: a NaN other than the quiet one, an int written big that fits in 64 bits or with
    /// a zero byte last, a range with a step of 0, or projected values on a node with no value; or version 2 for a document that
    /// holds no value of version 2.
    NonCanonical,
    /// An action record `record.decode` refuses (`Diagnostic.action`).
    BadAction,
};

/// Where the bytes stopped being a document, and what else a refusal names.
pub const Diagnostic = struct {
    /// The offset of the field refused; for `Truncated`, the length of the bytes, where they were cut.
    offset: usize = 0,
    /// For `UnknownVersion`, and for `UnknownValue` at an object's kind: the version the bytes name.
    version: u8 = 0,
    /// For `UnknownValue` at an object's kind (tag 27): the kind the bytes name, one their version has not; none for every other
    /// choice byte.
    object_kind: ?u8 = null,
    /// For `BadAction`: why the record is not one.
    action: ?record.DecodeError = null,
};

/// The document `bytes` hold, its strings borrowed from `bytes`, its lists made in `a`; or the refusal, with `diag` naming where.
pub fn decode(a: Allocator, bytes: []const u8, diag: *Diagnostic) DecodeError!Document {
    var r: In = .{ .a = a, .bytes = bytes, .diag = diag };
    if (!std.mem.eql(u8, try r.take(magic.len), magic)) return r.fail(error.BadMagic, 0);
    r.version = try r.byte();
    if (r.version != 1 and r.version != version) {
        diag.version = r.version;
        return r.fail(error.UnknownVersion, magic.len);
    }
    const nodes = try a.alloc(Node, try r.count());
    const starts = try a.alloc(usize, nodes.len);
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    for (nodes, starts, 0..) |*n, *start, k| {
        start.* = r.pos;
        r.limit = @intCast(k);
        n.* = try r.node();
        try r.unique(&seen, bytes[start.*..r.pos], start.*);
    }
    r.limit = @intCast(nodes.len);
    const providers = try r.instances(0);
    const actions = try a.alloc(record.Record, try r.count());
    for (actions) |*x| {
        const at = r.pos;
        x.* = record.decode(a, try r.str()) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                diag.action = e;
                return r.fail(error.BadAction, at);
            },
        };
    }
    if (r.pos != bytes.len) return r.fail(error.TrailingBytes, r.pos);
    for (try place(a, nodes, providers), starts, 0..) |p, start, k| {
        const got = p orelse return r.fail(error.Unreferenced, start);
        if (got != k) return r.fail(error.OutOfOrder, start);
    }
    // The writer gives version 1 for a document that version 1 holds.
    if (r.version != 1 and !r.newer) return r.fail(error.NonCanonical, magic.len);
    return .{ .nodes = nodes, .providers = providers, .actions = actions };
}

const In = struct {
    a: Allocator,
    bytes: []const u8,
    pos: usize = 0,
    diag: *Diagnostic,
    /// A reference to a node must be below this: the index of the node being read, or the number of nodes.
    limit: u32 = 0,
    /// The version the bytes name, and whether a value of version 2 was read.
    version: u8 = 1,
    newer: bool = false,

    fn fail(r: *In, e: DecodeError, at: usize) DecodeError {
        r.diag.offset = at;
        return e;
    }

    fn take(r: *In, n: usize) DecodeError![]const u8 {
        if (n > r.bytes.len - r.pos) return r.fail(error.Truncated, r.bytes.len);
        defer r.pos += n;
        return r.bytes[r.pos..][0..n];
    }

    fn byte(r: *In) DecodeError!u8 {
        return (try r.take(1))[0];
    }

    fn uvarint(r: *In) DecodeError!u64 {
        const at = r.pos;
        var v: u64 = 0;
        var shift: u6 = 0;
        while (true) : (shift += 7) {
            const b = try r.byte();
            if (shift == 63 and b > 1) return r.fail(error.VarintOverflow, at);
            v |= @as(u64, b & 0x7f) << shift;
            if (b < 0x80) {
                if (b == 0 and shift != 0) return r.fail(error.NonMinimalVarint, at);
                return v;
            }
        }
    }

    fn int(r: *In, comptime T: type) DecodeError!T {
        const at = r.pos;
        return std.math.cast(T, try r.uvarint()) orelse return r.fail(error.VarintOverflow, at);
    }

    fn svarint(r: *In) DecodeError!i64 {
        const u = try r.uvarint();
        return @bitCast((u >> 1) ^ (0 -% (u & 1)));
    }

    /// A count of things each at least one byte long: more than the bytes left cannot be there.
    fn count(r: *In) DecodeError!usize {
        const n = try r.uvarint();
        if (n > r.bytes.len - r.pos) return r.fail(error.Truncated, r.bytes.len);
        return @intCast(n);
    }

    fn str(r: *In) DecodeError![]const u8 {
        return r.take(try r.count());
    }

    fn flag(r: *In) DecodeError!bool {
        const b = try r.byte();
        if (b > 1) return r.fail(error.BadFlag, r.pos - 1);
        return b == 1;
    }

    fn optStr(r: *In) DecodeError!?[]const u8 {
        return if (try r.flag()) try r.str() else null;
    }

    fn choice(r: *In, comptime E: type) DecodeError!E {
        const b = try r.byte();
        return std.meta.intToEnum(E, b) catch return r.fail(error.UnknownValue, r.pos - 1);
    }

    fn ref(r: *In) DecodeError!u32 {
        const at = r.pos;
        const n = try r.int(u32);
        if (n >= r.limit) return r.fail(error.BadReference, at);
        return n;
    }

    /// Refuses `span`, the bytes of a key or a name starting at `at`, when `seen` holds it already.
    fn unique(r: *In, seen: *std.StringHashMapUnmanaged(void), span: []const u8, at: usize) DecodeError!void {
        if ((try seen.getOrPut(r.a, span)).found_existing) return r.fail(error.Duplicate, at);
    }

    fn node(r: *In) DecodeError!Node {
        const definition: Ref = .{ .module = try r.str(), .name = try r.str() };
        const owner = try r.str();
        const ordinal = try r.int(u32);
        const children = try r.a.alloc(u32, try r.count());
        for (children) |*c| c.* = try r.ref();
        const v = if (try r.flag()) try r.value(0) else null;
        const at = r.pos;
        const projections = try r.values(0);
        if (v == null and projections.len != 0) return r.fail(error.NonCanonical, at);
        return .{ .definition = definition, .owner = owner, .ordinal = ordinal, .children = children, .value = v, .projections = projections, .reductions = try r.values(0) };
    }

    fn instances(r: *In, depth: usize) DecodeError![]const Instance {
        const out = try r.a.alloc(Instance, try r.count());
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        for (out) |*i| {
            const at = r.pos;
            const module = try r.str();
            const name = try r.str();
            try r.unique(&seen, r.bytes[at..r.pos], at);
            i.* = .{ .module = module, .name = name, .fields = try r.fields(depth) };
        }
        return out;
    }

    fn fields(r: *In, depth: usize) DecodeError![]const Field {
        const out = try r.a.alloc(Field, try r.count());
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        for (out) |*f| {
            const at = r.pos;
            const name = try r.str();
            try r.unique(&seen, r.bytes[at..r.pos], at);
            f.* = .{ .name = name, .value = try r.value(depth + 1) };
        }
        return out;
    }

    fn values(r: *In, depth: usize) DecodeError![]const Value {
        const out = try r.a.alloc(Value, try r.count());
        for (out) |*v| v.* = try r.value(depth + 1);
        return out;
    }

    /// The elements of a set, each once.
    fn elements(r: *In, depth: usize) DecodeError![]const Value {
        const out = try r.a.alloc(Value, try r.count());
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        for (out) |*v| {
            const at = r.pos;
            v.* = try r.value(depth + 1);
            try r.unique(&seen, r.bytes[at..r.pos], at);
        }
        return out;
    }

    fn entries(r: *In, depth: usize) DecodeError![]const Entry {
        const out = try r.a.alloc(Entry, try r.count());
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        for (out) |*e| {
            const at = r.pos;
            const key = try r.value(depth + 1);
            try r.unique(&seen, r.bytes[at..r.pos], at);
            e.* = .{ .key = key, .value = try r.value(depth + 1) };
        }
        return out;
    }

    fn value(r: *In, depth: usize) DecodeError!Value {
        const at = r.pos;
        if (depth == max_depth) return r.fail(error.TooDeep, at);
        const tag = std.meta.intToEnum(Tag, try r.byte()) catch return r.fail(error.UnknownTag, at);
        return switch (tag) {
            .none => .none,
            .bool => .{ .bool = try r.flag() },
            .int => .{ .int = try r.svarint() },
            .big_int => .{ .big_int = try r.bigInt() },
            .float => blk: {
                const bits = std.mem.readInt(u64, (try r.take(8))[0..8], .little);
                if (std.math.isNan(@as(f64, @bitCast(bits))) and bits != canonical_nan) return r.fail(error.NonCanonical, at);
                break :blk .{ .float = bits };
            },
            .string => .{ .string = try r.str() },
            .list => .{ .list = try r.values(depth) },
            .tuple => .{ .tuple = try r.values(depth) },
            .dict => .{ .dict = try r.entries(depth) },
            .set => .{ .set = try r.elements(depth) },
            .structure => .{ .structure = try r.fields(depth) },
            .record => .{ .record = .{ .type_name = try r.optStr(), .fields = try r.fields(depth) } },
            .enum_value => .{ .enum_value = .{ .type_name = try r.optStr(), .index = try r.int(u32), .value = try r.str() } },
            .range => blk: {
                const x: Range = .{ .start = try r.svarint(), .stop = try r.svarint(), .step = try r.svarint() };
                if (x.step == 0) return r.fail(error.NonCanonical, at);
                break :blk .{ .range = x };
            },
            .provider => blk: {
                const module = try r.str();
                break :blk .{ .provider = .{ .module = module, .name = try r.str(), .fields = try r.fields(depth) } };
            },
            .collection => .{ .collection = try r.instances(depth) },
            .label => .{ .label = .{ .form = try r.choice(LabelForm), .text = try r.str() } },
            .dependency => .{ .dependency = try r.str() },
            .cell_path => .{ .cell_path = try r.str() },
            .artifact => .{ .artifact = try r.boxedArtifact(depth) },
            .output_artifact => .{ .output_artifact = try r.boxedArtifact(depth) },
            .cmd_args => .{ .cmd_args = try r.cmdArgs(depth) },
            .tset => .{ .tset = try r.ref() },
            .projection => .{ .projection = .{ .kind = try r.choice(ProjectionKind), .node = try r.ref(), .index = try r.int(u32), .ordering = try r.choice(Ordering) } },
            .function => .{ .function = .{ .kind = try r.choice(FunctionKind), .module = try r.str(), .name = try r.str() } },
            .dynamic_value => .{ .dynamic_value = .{ .owner = try r.str(), .step = try r.int(u32) } },
            .object => .{ .object = .{ .kind = try r.objectKind(), .fields = try r.fields(depth) } },
            .artifact_tag => .{ .artifact_tag = try r.artifactTag(at) },
            .tagged => blk: {
                const x = try r.a.create(Tagged);
                x.* = .{ .tag = try r.artifactTag(at), .kind = try r.choice(TaggedKind), .inputs_only = try r.flag(), .value = try r.value(depth + 1) };
                break :blk .{ .tagged = x };
            },
        };
    }

    /// An object's kind: one of version 2 only in bytes of version 2. A byte that holds no kind of the bytes' version is refused as
    /// `choice` refuses it, the kind and the version named (`Diagnostic.object_kind`, `Diagnostic.version`).
    fn objectKind(r: *In) DecodeError!ObjectKind {
        const at = r.pos;
        const b = try r.byte();
        const k = std.meta.intToEnum(ObjectKind, b) catch return r.unknownKind(b, at);
        if (!k.newer()) return k;
        if (r.version == 1) return r.unknownKind(b, at);
        r.newer = true;
        return k;
    }

    fn unknownKind(r: *In, b: u8, at: usize) DecodeError {
        r.diag.object_kind = b;
        r.diag.version = r.version;
        return r.fail(error.UnknownValue, at);
    }

    /// An artifact tag, the value of version 2 whose tag byte is at `at`: bytes of version 1 hold none.
    fn artifactTag(r: *In, at: usize) DecodeError!ArtifactTag {
        if (r.version == 1) return r.fail(error.UnknownTag, at);
        r.newer = true;
        return .{ .owner = try r.str(), .index = try r.int(u32) };
    }

    fn bigInt(r: *In) DecodeError!BigInt {
        const negative = try r.flag();
        const at = r.pos;
        const m = try r.str();
        // Shortest: no zero byte last, and more than an i64 holds (2^63 - 1 up, 2^63 down).
        if (m.len == 0 or m[m.len - 1] == 0) return r.fail(error.NonCanonical, at);
        if (m.len <= 8) {
            var buf = [_]u8{0} ** 8;
            @memcpy(buf[0..m.len], m);
            const u = std.mem.readInt(u64, &buf, .little);
            if (u <= @as(u64, std.math.maxInt(i64)) + @intFromBool(negative)) return r.fail(error.NonCanonical, at);
        }
        return .{ .negative = negative, .magnitude = m };
    }

    fn boxedArtifact(r: *In, depth: usize) DecodeError!*const Artifact {
        const x = try r.a.create(Artifact);
        x.* = try r.artifact(depth);
        return x;
    }

    fn artifact(r: *In, depth: usize) DecodeError!Artifact {
        if (depth == max_depth) return r.fail(error.TooDeep, r.pos);
        const at = r.pos;
        const base: Base = switch (try r.byte()) {
            1 => .{ .source = .{ .cell = try r.str(), .package = try r.str(), .path = try r.str() } },
            2 => .{ .output = .{
                .owner = try r.str(),
                .step = if (try r.flag()) try r.int(u32) else null,
                .path = try r.str(),
                .hidden = try r.int(u32),
                .type = try r.choice(record.OutputType),
                .content_based = try r.flag(),
                .binding = switch (try r.byte()) {
                    1 => .{ .action = try r.int(u32) },
                    2 => .{ .dynamic = try r.int(u32) },
                    else => return r.fail(error.UnknownValue, r.pos - 1),
                },
                .tree = if (try r.flag()) (try r.take(32))[0..32].* else null,
            } },
            else => return r.fail(error.UnknownValue, at),
        };
        const projected = try r.str();
        const hidden = try r.int(u32);
        const associated = try r.a.alloc(Artifact, try r.count());
        for (associated) |*y| y.* = try r.artifact(depth + 1);
        return .{ .base = base, .projected = projected, .hidden = hidden, .associated = associated };
    }

    fn cmdArgs(r: *In, depth: usize) DecodeError!*const CmdArgs {
        const c = try r.a.create(CmdArgs);
        c.* = .{ .items = try r.values(depth), .hidden = try r.values(depth) };
        if (!try r.flag()) return c;
        var p: Options = .{};
        if (try r.flag()) {
            const v = try r.a.create(Value);
            v.* = try r.value(depth + 1);
            p.relative_to = v;
        }
        p.relative_to_parent = try r.int(u32);
        p.absolute_prefix = try r.optStr();
        p.absolute_suffix = try r.optStr();
        p.parent = try r.int(u32);
        p.ignore_artifacts = try r.flag();
        p.salt_hidden = try r.flag();
        p.delimiter = try r.optStr();
        p.format = try r.optStr();
        p.prepend = try r.optStr();
        p.quote = try r.flag();
        const replacements = try r.a.alloc(Replacement, try r.count());
        for (replacements) |*x| x.* = .{ .pattern = try r.str(), .replacement = try r.str() };
        p.replacements = replacements;
        c.options = p;
        return c;
    }
};

/// Writes what `e` and `d` say of bytes `decode` refused, one sentence, as `provider format: <what>`.
pub fn explain(w: *std.Io.Writer, e: DecodeError, d: Diagnostic) std.Io.Writer.Error!void {
    try w.writeAll("provider format: ");
    switch (e) {
        error.OutOfMemory => return w.writeAll("out of memory"),
        error.BadMagic => return w.writeAll("the bytes do not begin with `PRV`"),
        error.UnknownVersion => return w.print("version {d} is not one this reader reads (it reads versions 1 and {d})", .{ d.version, version }),
        error.Truncated => return w.print("the bytes end at byte {d}, inside a field", .{d.offset}),
        error.BadAction => return w.print("the action record at byte {d} is not one: {s}", .{ d.offset, @errorName(d.action.?) }),
        error.UnknownValue => if (d.object_kind) |k| {
            return w.print("object kind {d} at byte {d} is not one of version {d} (it has kinds 1 to {d})", .{ k, d.offset, d.version, lastKindOf(d.version) });
        },
        else => {},
    }
    return w.print("{s} at byte {d}", .{ @errorName(e), d.offset });
}
