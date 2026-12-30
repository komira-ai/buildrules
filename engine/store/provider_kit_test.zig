//! What the tests of the provider format share: a repository in memory whose targets are analysed as a job analyses them (`Fixture`):
//! with engine/actions's `ctx.actions`, transitive sets (engine/tset) and dynamic steps (engine/dynamic), and the storable kinds of
//! both, each query of a query macro giving the target's dependencies named `tool`; `write` of what one target gave; a document as
//! text (`describe`); and each write again with its allocations refused, one at a time (`everyAllocationFails`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const attrs = @import("attrs");
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const actions = @import("actions");
const tset = @import("tset");
const dynamic = @import("dynamic");
const format = @import("provider_format.zig");
const values = @import("provider_values.zig");
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const t = std.testing;

const rules_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
;

const prelude_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\constraint_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {})
    \\constraint_value = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_setting": attrs.dep(providers = [ConstraintSettingInfo]),
    \\})
    \\platform = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),
    \\    "deps": attrs.list(attrs.dep(providers = [PlatformInfo]), default = []),
    \\})
    \\
;

const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

var no_ctx: u8 = 0;

/// A source below its cell's directory (the cell `root` at the project's root), an output at its path below the project's root.
const resolver: analysis.Resolver = .{ .ctx = &no_ctx, .artifact = artifactPath, .cell = cellPath };

fn cellPath(_: *anyopaque, cell: []const u8) []const u8 {
    return if (std.mem.eql(u8, cell, "root")) "" else cell;
}

fn artifactPath(ctx: *anyopaque, a: Allocator, x: *const analysis.Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| analysis.out_path.join(a, cellPath(ctx, s.cell), s.path),
        .output => |p| p,
    };
}

/// What one target's analysis gave: its providers, its action records and its rule.
pub const Done = struct {
    node: *const config.configured.Node,
    collection: *const analysis.Collection,
    records: []const actions.record.Record,

    /// What `write` takes of it.
    pub fn in(d: Done) values.In {
        const r = d.node.node.rule;
        return .{ .providers = d.collection, .actions = d.records, .rule = .{ .module = r.path, .name = r.name.? } };
    }
};

/// A graph over a repository in memory (RULES.toml, a prelude of the configuration rules, the platforms of `cfg/RULES` and the files a
/// test gives), its targets configured for `//cfg:linux`. It does not move once `init` made it.
pub const Fixture = struct {
    a: Allocator,
    mem: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    graph: config.Graph,
    targets: config.configured.Targets,
    cfg: *config.Configuration,
    done: std.ArrayList(Done) = .empty,
    failure: analysis.Failure = .{},

    pub fn init(f: *Fixture, a: Allocator, files: []const [2][]const u8) !void {
        f.* = .{ .a = a, .mem = try tree.MemTree.init(a), .rules = try a.create(rules_toml.Rules), .resolver = try a.create(labels.Resolver), .graph = undefined, .targets = undefined, .cfg = try a.create(config.Configuration) };
        try f.mem.addFile("RULES.toml", rules_src);
        try f.mem.addFile("prelude/prelude.bzl", prelude_bzl);
        try f.mem.addFile("cfg/RULES", cfg_build);
        for (files) |x| try f.mem.addFile(x[0], x[1]);
        var refusal: rules_toml.Refusal = .{};
        f.rules.* = try rules_toml.load(a, "RULES.toml", rules_src, &refusal);
        var lf: labels.Failure = .{};
        f.resolver.* = try labels.Resolver.init(a, f.rules, &lf);
        f.graph = config.Graph.init(a, .{ .gpa = a, .rules = f.rules, .resolver = f.resolver, .repository = f.mem.tree(), .natives = try natives(a) });
        errdefer f.graph.deinit();
        f.targets = config.configured.Targets.init(&f.graph);
        const l = try f.resolver.label(a, "//cfg:linux", .absolute, .{ .cell = "root" }, &lf);
        f.cfg.* = try config.platform.configurationOf(&f.graph, l);
    }

    pub fn deinit(f: *Fixture) void {
        f.graph.deinit();
    }

    /// The analysis of the target `text`, configured for `//cfg:linux`, after each of its dependencies (each once).
    pub fn analyse(f: *Fixture, text: []const u8) !Done {
        var lf: labels.Failure = .{};
        const l = try f.resolver.label(f.a, text, .absolute, .{ .cell = "root" }, &lf);
        const n = f.graph.node(l) catch |e| {
            if (e == error.Refused) std.debug.print("{s}\n", .{f.graph.message});
            return e;
        };
        return f.analyseNode((try f.targets.requested(n, f.cfg, .named)).?);
    }

    fn analyseNode(f: *Fixture, n: *const config.configured.Node) !Done {
        for (f.done.items) |d| if (d.node == n) return d;
        for (n.deps) |d| _ = try f.analyseNode(d);
        const o = try f.a.create(analysis.Outputs);
        o.* = try analysis.Outputs.init(f.a, n.label);
        const x = try actions.Actions.make(f.a, o, .{ .resolver = resolver, .project_root = "/project" });
        const r = try dynamic.Registry.make(f.a, x, .{ .storable_kinds = &storable_kinds });
        const c = analysis.run(f.a, .{
            .node = n,
            .deps = .{ .ctx = f, .get = get },
            .actions = try tset.actions(f.a, try n.label.text(f.a), x.value()),
            .outputs = o,
            .finish = r.finishHook(),
            .context = &r.context,
            .storable_kinds = &storable_kinds,
            .queries = .{ .ctx = f, .resolve = query },
        }, &f.failure) catch |e| {
            std.debug.print("analysis of {s}: {s}\n{s}\n", .{ n.label.label.name, f.failure.message, f.failure.rendered });
            return e;
        };
        const d: Done = .{ .node = n, .collection = c, .records = x.records };
        try f.done.append(f.a, d);
        return d;
    }

    /// Every query (of a query macro) gives the target's dependencies named `tool`.
    fn query(_: *anyopaque, a: Allocator, n: *const config.configured.Node, _: *const attrs.node_value.Query, _: *[]const u8) error{ OutOfMemory, Refused }![]const labels.ConfiguredLabel {
        var out: std.ArrayList(labels.ConfiguredLabel) = .empty;
        for (n.deps) |d| if (std.mem.eql(u8, d.label.label.name, "tool")) try out.append(a, d.label);
        return out.items;
    }

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
        const f: *Fixture = @ptrCast(@alignCast(ctx));
        for (f.done.items) |d| if (d.node.label.label.eql(l.label)) return d.collection;
        return null;
    }

    /// `text` with the configuration of `//cfg:linux` written `{L}`, and the output directory of each target analysed
    /// (`out/root/<package>/<name>__<hash>`) written `{<name>}`.
    pub fn plain(f: *Fixture, text: []const u8) ![]const u8 {
        var s = try std.mem.replaceOwned(u8, f.a, text, try f.cfg.text(f.a), "{L}");
        for (f.done.items) |d| {
            const dir = try analysis.out_path.output(f.a, d.node.label, "");
            s = try std.mem.replaceOwned(u8, f.a, s, dir, try std.fmt.allocPrint(f.a, "{{{s}}}", .{d.node.label.label.name}));
        }
        return s;
    }
};

/// The kinds a store keeps besides engine/analysis's: transitive sets, and a dynamic step's value.
const storable_kinds = tset.storable_kinds.* ++ dynamic.storable_kinds;

/// The globals of transitive sets and of dynamic steps, and `test_artifact(path)`, the source artifact of the file `path` of the root
/// package, not read.
fn natives(a: Allocator) Allocator.Error!@import("rule").package.Natives {
    var n = try tset.natives(a);
    const more = (try dynamic.natives(a)).globals;
    var globals: std.ArrayList(eval.value.Named) = .empty;
    try globals.appendSlice(a, n.globals);
    for (more) |g| {
        for (n.globals) |h| {
            if (std.mem.eql(u8, g.name, h.name)) break;
        } else try globals.append(a, g);
    }
    try globals.append(a, .{ .name = "test_artifact", .value = .{ .builtin = &b_test_artifact } });
    std.mem.sort(eval.value.Named, globals.items, {}, struct {
        fn less(_: void, x: eval.value.Named, y: eval.value.Named) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    n.globals = globals.items;
    return n;
}

const b_test_artifact: eval.value.Builtin = .{ .name = "test_artifact", .call = testArtifact };

fn testArtifact(ev: *Eval, _: ?Value, args: eval.value.Args) Error!Value {
    try args.count(ev, "test_artifact", 1, 1);
    return analysis.artifact.source(ev.arena, .{ .package = .{ .cell = "root", .path = "" }, .path = args.positional[0].string });
}

/// The files of a package `pkg` whose `defs.bzl` is `bzl` and whose `RULES` is `build`, the rule `r` loaded.
pub fn pkg(comptime bzl: []const u8, comptime build: []const u8) [2][2][]const u8 {
    return .{ .{ "pkg/defs.bzl", bzl }, .{ "pkg/RULES", "load(\":defs.bzl\", \"r\")\n" ++ build } };
}

/// The files of one target `//pkg:t` of a rule `r` with no attributes, defined after `top` (module level), whose implementation's body
/// is `body` (indented four spaces, `ctx` in scope) and returns `[DefaultInfo()]` and `OutInfo(out = out)`. The module defines the
/// provider `OutInfo`.
pub fn one(comptime top: []const u8, comptime body: []const u8) [2][2][]const u8 {
    return pkg(
        "OutInfo = provider(fields = [\"out\"])\n" ++ top ++ "\ndef _impl(ctx):\n" ++ body ++
            "\n    return [DefaultInfo(), OutInfo(out = out)]\n\nr = rule(impl = _impl, attrs = {})\n",
        "r(name = \"t\")\n",
    );
}

/// The bytes `write` gives for the target `target` over `files`, made in `a`.
pub fn written(a: Allocator, files: []const [2][]const u8, target: []const u8) ![]const u8 {
    var f: Fixture = undefined;
    try f.init(a, files);
    defer f.deinit();
    const d = try f.analyse(target);
    var refusal: values.Refusal = .{};
    return values.write(a, d.in(), &refusal);
}

/// The document `bytes` hold, as text (`describe`), with the configuration written `{L}` (`Fixture.plain`).
pub fn read(a: Allocator, bytes: []const u8) ![]const u8 {
    var diag: format.Diagnostic = .{};
    return describe(a, try format.decode(a, bytes, &diag));
}

/// Runs `ctx.run(allocator)` with its allocator failing at the first allocation, then the second, and so on until a run makes no
/// allocation that fails: each failing run must give `error.OutOfMemory`, and the last must succeed. The allocator is an arena's, so
/// nothing is freed.
pub fn everyAllocationFails(ctx: anytype) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        betweenRuns();
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = index });
        ctx.run(failing.allocator()) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        return;
    }
}

/// The coverage runner's step between runs (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`): a block that runs once in
/// each of the many runs of a sweep must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

// ---------------------------------------------------------------------------------------------------------------------------------
// A document as text.

/// `d` as text, one line per node and per provider, then one per action:
///
///     node <i> <module>:<name> by <owner> #<ordinal> children [<i>, ...] value <v> projections [<v>, ...] reductions [<v>, ...]
///     provider <module>:<name> <field>=<v> ...
///     action <category> <identifier or ->
///
/// A value: `None`, `True`, an int, `big(-<hex>)`, `float(<hex bits>)`, a string quoted; `[...]` a list, `(...)` a tuple, `{k: v}` a
/// dict, `set(...)`, `struct(a=v)`, `record <type>(a=v)`, `enum <type>[<i>]=<s>`, `range(a, b, s)`, `<module>:<name>(a=v)` a
/// provider, `collection[...]`, `label/<form> <text>`, `dep <text>`, `cellpath <text>`, `artifact <...>`, `output <...>`,
/// `cmd_args([...], hidden=[...], options=<...>)`, `tset #<i>`, `projection <kind> #<i>[<index>] <ordering>`, `fn <kind> <module>:<name>`,
/// `dynamic <owner> #<step>`, `<kind>{a=v}` one of Buck2's values, `tag <owner>#<index>` an artifact tag, and
/// `tagged <kind>{value=v, tag=<owner>#<index>, inputs_only=<bool>}` a value a tag tagged.
pub fn describe(a: Allocator, d: format.Document) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    const w = &out.writer;
    for (d.nodes, 0..) |n, i| {
        try w.print("node {d} {s}:{s} by {s} #{d} children [", .{ i, n.definition.module, n.definition.name, n.owner, n.ordinal });
        for (n.children, 0..) |c, k| try w.print("{s}{d}", .{ if (k == 0) "" else ", ", c });
        try w.writeAll("] value ");
        if (n.value) |v| try value(w, v) else try w.writeAll("-");
        try w.writeAll(" projections ");
        try list(w, "[", n.projections, "]");
        try w.writeAll(" reductions ");
        try list(w, "[", n.reductions, "]");
        try w.writeAll("\n");
    }
    for (d.providers) |i| {
        try w.print("provider {s}:{s}", .{ i.module, i.name });
        for (i.fields) |f| {
            try w.print(" {s}=", .{f.name});
            try value(w, f.value);
        }
        try w.writeAll("\n");
    }
    for (d.actions) |r| try w.print("action {s} {s}\n", .{ r.category, r.identifier orelse "-" });
    return out.written();
}

fn list(w: *std.Io.Writer, open: []const u8, vs: []const format.Value, close: []const u8) std.Io.Writer.Error!void {
    try w.writeAll(open);
    for (vs, 0..) |v, k| {
        if (k != 0) try w.writeAll(", ");
        try value(w, v);
    }
    try w.writeAll(close);
}

fn fields(w: *std.Io.Writer, fs: []const format.Field) std.Io.Writer.Error!void {
    for (fs, 0..) |f, k| {
        try w.print("{s}{s}=", .{ if (k == 0) "" else ", ", f.name });
        try value(w, f.value);
    }
}

fn value(w: *std.Io.Writer, v: format.Value) std.Io.Writer.Error!void {
    switch (v) {
        .none => try w.writeAll("None"),
        .bool => |b| try w.writeAll(if (b) "True" else "False"),
        .int => |i| try w.print("{d}", .{i}),
        .big_int => |b| {
            try w.print("big({s}", .{if (b.negative) "-" else ""});
            var k = b.magnitude.len;
            while (k > 0) : (k -= 1) try w.print("{x:0>2}", .{b.magnitude[k - 1]});
            try w.writeAll(")");
        },
        .float => |bits| try w.print("float({x})", .{bits}),
        .string => |s| try w.print("\"{s}\"", .{s}),
        .list => |vs| try list(w, "[", vs, "]"),
        .tuple => |vs| try list(w, "(", vs, ")"),
        .set => |vs| try list(w, "set(", vs, ")"),
        .dict => |es| {
            try w.writeAll("{");
            for (es, 0..) |e, k| {
                if (k != 0) try w.writeAll(", ");
                try value(w, e.key);
                try w.writeAll(": ");
                try value(w, e.value);
            }
            try w.writeAll("}");
        },
        .structure => |fs| {
            try w.writeAll("struct(");
            try fields(w, fs);
            try w.writeAll(")");
        },
        .record => |r| {
            try w.print("record {s}(", .{r.type_name orelse "-"});
            try fields(w, r.fields);
            try w.writeAll(")");
        },
        .enum_value => |e| try w.print("enum {s}[{d}]={s}", .{ e.type_name orelse "-", e.index, e.value }),
        .range => |r| try w.print("range({d}, {d}, {d})", .{ r.start, r.stop, r.step }),
        .provider => |i| try instance(w, i),
        .collection => |is| {
            try w.writeAll("collection[");
            for (is, 0..) |i, k| {
                if (k != 0) try w.writeAll(", ");
                try instance(w, i);
            }
            try w.writeAll("]");
        },
        .label => |l| try w.print("label/{s} {s}", .{ @tagName(l.form), l.text }),
        .dependency => |s| try w.print("dep {s}", .{s}),
        .cell_path => |s| try w.print("cellpath {s}", .{s}),
        .artifact => |x| try artifact(w, "artifact", x.*),
        .output_artifact => |x| try artifact(w, "output", x.*),
        .cmd_args => |c| {
            try list(w, "cmd_args([", c.items, "]");
            try list(w, ", hidden=[", c.hidden, "]");
            if (c.options) |p| {
                try w.writeAll(", options=<");
                if (p.relative_to) |r| {
                    try w.writeAll("relative_to=");
                    try value(w, r.*);
                    try w.writeAll(" ");
                }
                try w.print("parent={d} relative_to_parent={d} ignore_artifacts={} salt_hidden={} quote={}", .{ p.parent, p.relative_to_parent, p.ignore_artifacts, p.salt_hidden, p.quote });
                for ([_]?[]const u8{ p.absolute_prefix, p.absolute_suffix, p.delimiter, p.format, p.prepend }, [_][]const u8{ "absolute_prefix", "absolute_suffix", "delimiter", "format", "prepend" }) |s, n| {
                    if (s) |x| try w.print(" {s}=\"{s}\"", .{ n, x });
                }
                for (p.replacements) |r| try w.print(" replace(\"{s}\", \"{s}\")", .{ r.pattern, r.replacement });
                try w.writeAll(">");
            }
            try w.writeAll(")");
        },
        .tset => |n| try w.print("tset #{d}", .{n}),
        .projection => |p| try w.print("projection {s} #{d}[{d}] {s}", .{ @tagName(p.kind), p.node, p.index, @tagName(p.ordering) }),
        .function => |f| try w.print("fn {s} {s}:{s}", .{ @tagName(f.kind), f.module, f.name }),
        .dynamic_value => |d| try w.print("dynamic {s} #{d}", .{ d.owner, d.step }),
        .object => |x| {
            try w.print("{s}{{", .{@tagName(x.kind)});
            try fields(w, x.fields);
            try w.writeAll("}");
        },
        .artifact_tag => |x| try w.print("tag {s}#{d}", .{ x.owner, x.index }),
        .tagged => |x| {
            try w.print("tagged {s}{{value=", .{@tagName(x.kind)});
            try value(w, x.value);
            try w.print(", tag={s}#{d}, inputs_only={}}}", .{ x.tag.owner, x.tag.index, x.inputs_only });
        },
    }
}

fn instance(w: *std.Io.Writer, i: format.Instance) std.Io.Writer.Error!void {
    try w.print("{s}:{s}(", .{ i.module, i.name });
    try fields(w, i.fields);
    try w.writeAll(")");
}

fn artifact(w: *std.Io.Writer, what: []const u8, x: format.Artifact) std.Io.Writer.Error!void {
    try w.print("{s} <", .{what});
    switch (x.base) {
        .source => |s| try w.print("src {s}//{s} {s}", .{ s.cell, s.package, s.path }),
        .output => |o| {
            try w.print("out {s}", .{o.owner});
            if (o.step) |s| try w.print(" step {d}", .{s});
            try w.print(" {s} hidden {d} {s}{s}", .{ o.path, o.hidden, @tagName(o.type), if (o.content_based) " content_based" else "" });
            switch (o.binding) {
                .action => |n| try w.print(" action {d}", .{n}),
                .dynamic => |n| try w.print(" dynamic {d}", .{n}),
            }
            if (o.tree) |d| try w.print(" tree {x}", .{d});
        },
    }
    if (x.projected.len != 0) try w.print(" projected {s} hidden {d}", .{ x.projected, x.hidden });
    for (x.associated) |y| {
        try w.writeAll(" with ");
        try artifact(w, "artifact", y);
    }
    try w.writeAll(">");
}
