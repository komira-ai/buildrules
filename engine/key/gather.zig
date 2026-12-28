//! `of`: the key of one configured target, its inputs (target_key.zig's `Inputs`) gathered from its node, its analysis when it has one,
//! the keys and results of its dependencies, and the repository's tree; and the key's validity set (validity.zig). `parts` is its first
//! half: every input but what the dependencies contribute, which a stored graph keeps of each configured target so that a reader of it makes
//! the predicted key again (graphstore/docs/build-graph-tables.md, "configured").
//!
//! What each part is made from (docs/target-key.md, "Inputs"):
//!
//! | part | from |
//! |---|---|
//! | `label`, `rule` | the node: its label, its rule's file and name |
//! | `attributes` | the node's configured values, each in engine/attrs's canonical text, by attribute name |
//! | `sources` | each source file the node's values name (at any depth, in an `attrs.arg` macro too) and, from the analysis, each source an action or a dynamic step reads; each read through the tree, a directory with every entry below it |
//! | `modules` | each `.bzl` module the package's session loaded (the analysis's validity set, or the package's own list before an analysis), read through the tree |
//! | `toolchains` | the analysis's validity set, by label; none before an analysis |
//! | `config_keys`, `engine` | the caller (`Context`) |
//! | `configuration`, `execution` | the node's configured label and its execution platform |
//! | `deps` | each dependency of the node, its key and result from `DepKeys` |
//!
//! A path is read at the repository's tree, relative to its root: a source of a cell below the cell's directory, a source of an external
//! cell below `.external/<cell>` (engine/labels's `projectPath`). The key reads nothing of the machine but through that tree.
//!
//! Two failures, each naming the target: a dependency `DepKeys` has no key for (``<target>: the key of its dependency `<dependency>` is
//! missing``), and a path of a cell RULES.toml does not declare (``<target>: `` then engine/labels's message).

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const labels = @import("labels");
const attrs = @import("attrs");
const config = @import("config");
const analysis = @import("analysis");
const analyze = @import("analyze");
const target_key = @import("target_key.zig");
const validity = @import("validity.zig");
const NodeValue = attrs.NodeValue;
const Digest = target_key.Digest;
const Read = validity.Read;

/// What every key of one build shares.
pub const Context = struct {
    /// The repository's tree, each external cell mounted at `.external/<cell>`.
    tree: tree.Tree,
    resolver: *const labels.Resolver,
    /// engine/rules_toml's `configKeysDigest` of the build's RULES.toml.
    config_keys: Digest,
    /// The version of the engine.
    engine: []const u8,
};

/// What a dependency has: its own key, and the digest of its stored result record once it has one.
pub const DepKey = struct { key: Digest, result: ?Digest = null };

/// Where the key reads its dependencies' keys and results.
pub const DepKeys = struct {
    ctx: *anyopaque,
    /// What the dependency `l` has, or null when it has no key.
    get: *const fn (ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?DepKey,
};

pub const Failure = struct { message: []const u8 = "" };

pub const Error = error{ OutOfMemory, KeyFailed };

/// A key with what it was made from and what it read.
pub const Gathered = struct {
    key: target_key.Key,
    inputs: target_key.Inputs,
    validity: validity.Validity,
};

/// What a key is made from before its dependencies contribute: `inputs` with no `deps`, and the node's dependencies, in the node's order.
pub const Parts = struct {
    inputs: target_key.Inputs,
    deps: []const *const config.configured.Node,
    validity: validity.Validity,
};

/// The key of `node` (the module comment): from its analysis `analysed` when it has one (null before), its dependencies' keys and results
/// from `deps`, and `ctx`. Everything is made in `a`. On `error.KeyFailed`, `failure` says why.
pub fn of(a: Allocator, ctx: Context, node: *const config.configured.Node, analysed: ?*const analyze.Result, deps: DepKeys, failure: *Failure) Error!Gathered {
    const p = try parts(a, ctx, node, analysed, failure);
    const dep_list = try a.alloc(target_key.Dep, p.deps.len);
    for (p.deps, dep_list) |d, *out| {
        const label = try d.label.text(a);
        const got = try deps.get(deps.ctx, d.label) orelse {
            failure.message = try std.fmt.allocPrint(a, "{s}: the key of its dependency `{s}` is missing", .{ try node.label.text(a), label });
            return error.KeyFailed;
        };
        out.* = .{ .label = label, .key = got.key, .result = got.result };
    }
    std.mem.sort(target_key.Dep, dep_list, {}, depLess);
    var inputs = p.inputs;
    inputs.deps = dep_list;
    return .{ .key = try target_key.key(a, inputs, analysed != null), .inputs = inputs, .validity = p.validity };
}

/// Every part of the key of `node` but what its dependencies contribute (`of`, which this is the first half of): `inputs` with no
/// dependencies, and the configured dependencies they are to be made from. Everything is made in `a`. On `error.KeyFailed` (a path of a cell
/// RULES.toml does not declare), `failure` says why.
pub fn parts(a: Allocator, ctx: Context, node: *const config.configured.Node, analysed: ?*const analyze.Result, failure: *Failure) Error!Parts {
    const n = node;
    const target = try n.label.text(a);
    const r = n.node.rule;
    const host = r.host;

    const attributes = try a.alloc(target_key.Attribute, r.spec.len);
    for (r.spec, n.values, attributes) |e, v, *out| out.* = .{ .name = e.name, .canonical = try canonical(a, v) };
    std.mem.sort(target_key.Attribute, attributes, {}, attributeLess);

    var named: std.ArrayList(labels.CellPath) = .empty;
    for (n.values) |v| try sourcesOf(a, &named, v);
    if (analysed) |res| {
        for (res.actions) |x| for (x.inputs) |input| switch (input.base) {
            .source => |s| try named.append(a, .{ .cell = s.cell, .path = s.path }),
            else => {},
        };
        for (res.pending) |p| for (p.inputs) |x| switch (try analysis.artifact.location(a, x)) {
            .source => |s| try named.append(a, s),
            .output => {},
        };
    }
    var sources: std.ArrayList(Read) = .empty;
    for (named.items) |cp| try readTree(a, ctx.tree, try projectPath(a, ctx.resolver, target, cp, failure), &sources);

    // Each module once (the package's session loads a file once); sorted by path below.
    const loaded: []const []const u8 = if (analysed) |res| res.validity.modules else host.loaded.items;
    const modules = try moduleReads(a, ctx, target, loaded, failure);

    var toolchains: []target_key.Toolchain = &.{};
    if (analysed) |res| {
        toolchains = try a.alloc(target_key.Toolchain, res.validity.toolchains.len);
        for (res.validity.toolchains, toolchains) |x, *out| out.* = .{ .label = x.label, .digest = x.digest };
        std.mem.sort(target_key.Toolchain, toolchains, {}, toolchainLess);
    }

    const sorted_sources = dedupe(sources.items);
    const inputs: target_key.Inputs = .{
        .label = try n.label.label.text(a),
        .rule = try std.fmt.allocPrint(a, "{s}:{s}", .{ r.path, r.name.? }),
        .attributes = attributes,
        .sources = sorted_sources,
        .modules = modules,
        .toolchains = toolchains,
        .config_keys = ctx.config_keys,
        .configuration = configurationOf(n.label.cfg),
        .engine = ctx.engine,
        .execution = executionOf(n.execution),
        .deps = &.{},
    };
    return .{
        .inputs = inputs,
        .deps = n.deps,
        .validity = .{
            .package = if (analysed) |res| res.validity.files else host.recording.records.items,
            .reads = try std.mem.concat(a, Read, &.{ sorted_sources, modules }),
        },
    };
}

fn executionOf(x: ?*const config.platform.Execution) ?target_key.Execution {
    const e = x orelse return null;
    return .{ .name = e.name, .configuration = configurationOf(e.configuration.name()) };
}

/// A configuration as the key encodes it: its name, and its hash or an empty text when it has none.
pub fn configurationOf(c: labels.Configuration) target_key.Configuration {
    return .{ .name = c.name, .hash = c.hash orelse "" };
}

/// The canonical text of `v` (engine/attrs's `writeCanonical`).
fn canonical(a: Allocator, v: NodeValue) Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    v.writeCanonical(&out.writer) catch return error.OutOfMemory;
    return out.written();
}

/// Appends to `out` each source file of `v`, at any depth: a file, each file of a directory, and the sources of the macros of an arg.
pub fn sourcesOf(a: Allocator, out: *std.ArrayList(labels.CellPath), v: NodeValue) Allocator.Error!void {
    switch (v) {
        .list, .tuple, .concat => |xs| for (xs) |x| try sourcesOf(a, out, x),
        .dict => |es| for (es) |e| {
            try sourcesOf(a, out, e.key);
            try sourcesOf(a, out, e.value);
        },
        .one_of => |o| try sourcesOf(a, out, o.value.*),
        .select => |s| {
            for (s.branches) |b| try sourcesOf(a, out, b.value);
            if (s.default) |d| try sourcesOf(a, out, d.*);
        },
        .source_file => |s| try sourceFile(a, out, s),
        .arg => |x| for (x.parts) |p| switch (p) {
            .macro => |m| switch (m.what) {
                .source => |s| try sourceFile(a, out, s),
                else => {},
            },
            .literal => {},
        },
        else => {},
    }
}

/// Each file of `s`, a file or a directory of a package, as a path of its cell.
fn sourceFile(a: Allocator, out: *std.ArrayList(labels.CellPath), s: *const attrs.node_value.SourceFile) Allocator.Error!void {
    const files = s.files orelse &.{s.path};
    for (files) |f| try out.append(a, .{ .cell = s.package.cell, .path = try join(a, s.package.path, f) });
}

/// The path of `cp` below the repository's root, or the failure of a cell RULES.toml does not declare.
pub fn projectPath(a: Allocator, resolver: *const labels.Resolver, target: []const u8, cp: labels.CellPath, failure: *Failure) Error![]const u8 {
    var lf: labels.Failure = .{};
    return resolver.projectPath(a, cp, &lf) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidLabel => {
            failure.message = try std.fmt.allocPrint(a, "{s}: {s}", .{ target, lf.message });
            return error.KeyFailed;
        },
    };
}

/// The reads of the modules `loaded` (each `cell//path`, each once), sorted by path, in the key of `target`.
pub fn moduleReads(a: Allocator, ctx: Context, target: []const u8, loaded: []const []const u8, failure: *Failure) Error![]Read {
    const modules = try a.alloc(Read, loaded.len);
    for (loaded, modules) |m, *out| {
        var halves = std.mem.splitSequence(u8, m, "//");
        const path = try projectPath(a, ctx.resolver, target, .{ .cell = halves.first(), .path = halves.rest() }, failure);
        out.* = .{ .path = path, .seen = try validity.see(a, ctx.tree, path) };
    }
    std.mem.sort(Read, modules, {}, readLess);
    return modules;
}

/// Appends to `out` the read of `path` and, for a directory, of every entry below it.
pub fn readTree(a: Allocator, t: tree.Tree, path: []const u8, out: *std.ArrayList(Read)) Allocator.Error!void {
    const look = try validity.look(a, t, path);
    try out.append(a, .{ .path = path, .seen = look.seen });
    for (look.entries) |e| try readTree(a, t, try join(a, path, e.name), out);
}

fn join(a: Allocator, dir: []const u8, name: []const u8) Allocator.Error![]const u8 {
    if (dir.len == 0) return name;
    return std.mem.concat(a, u8, &.{ dir, "/", name });
}

/// `rs` sorted by path, each path once: a prefix of `rs`, sorted in place. Two reads of one path in one tree see the same.
pub fn dedupe(rs: []Read) []const Read {
    std.mem.sort(Read, rs, {}, readLess);
    var n: usize = 0;
    for (rs) |x| {
        if (n != 0 and std.mem.eql(u8, rs[n - 1].path, x.path)) continue;
        rs[n] = x;
        n += 1;
    }
    return rs[0..n];
}

fn attributeLess(_: void, x: target_key.Attribute, y: target_key.Attribute) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

fn readLess(_: void, x: Read, y: Read) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}

fn toolchainLess(_: void, x: target_key.Toolchain, y: target_key.Toolchain) bool {
    return std.mem.lessThan(u8, x.label, y.label);
}

fn depLess(_: void, x: target_key.Dep, y: target_key.Dep) bool {
    return std.mem.lessThan(u8, x.label, y.label);
}
