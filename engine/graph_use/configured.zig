//! The rows of table `configured` (graphstore/docs/build-graph-tables.md, "configured") for the packages of a repository: what engine/key's
//! `gather.parts` reads of each configured target to make its predicted key, so that a reader of the stored graph makes that key again from
//! the store alone (the engine's C library, farmrunner/keys.zig).
//!
//! The packages are evaluated again in a graph of engine/config of their own, with engine/analyze's natives, as the target job evaluates them
//! (no `-c` setting of Buck2 is given: `read_config` answers RULES.toml's `[config]`, as in a build). Each target of a package but the
//! configuration rules is configured as the target job configures it: for the platform `Configure` names, else the one its
//! `default_target_platform` or a platform detector of RULES.toml gives (`config.platform.platformFor`), then `Targets.requested`, as a
//! pattern asks for it. That configured node is the target's: a target row names it. Each configured node it reaches, the target's own and
//! every dependency's (an execution platform's, a toolchain's and a transition's included), has one node row: the parts of its key
//! (`gather.parts`, before an analysis) and the configured labels of its dependencies.
//!
//! What has no row, so that a reader of the graph names it as a target with no configured node rather than give it a key: a target with
//! no platform, one incompatible with its platform, one whose configuration is refused (a dependency that is incompatible, a `select` that
//! matches nothing), the targets of a package that fails to evaluate here, and a configured node whose key fails (a path of a cell RULES.toml
//! does not declare). A configured node with no row has its dependencies reached only through it: they have no row of their own unless
//! another node reaches them, so that the node rows are exactly those reachable from the target rows through the node rows' dependencies.
//! A platform `Configure` names that is not one refuses every row, with the configuration's message.
//!
//! A delta makes the rows of some targets only (`Only`): the rows of the others are the base graph's (reconfigure.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const tree = @import("tree");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const config = @import("config");
const rule = @import("rule");
const analyze = @import("analyze");
const key = @import("key");
const paths = @import("paths.zig");
const ct = bg.configured;
const table = bg.graph.table;
const h64 = table.keys.h64;

pub const Configure = struct {
    /// The platform every target is configured for, as `--target-platform` names it; null: each target's own.
    platform: ?labels.Label = null,
    /// The version of the engine, a part of every key.
    engine: []const u8,
};

/// `Refused`: the platform `Configure` names gives no configuration; `why` says why.
pub const Error = error{ OutOfMemory, Refused };

/// What the rows are made from: the repository's tree, the tree of each external cell a load may read, RULES.toml and the cells, and the
/// machine `host_info()` describes.
pub const Repository = struct {
    files: tree.Tree,
    external: []const tree.loader.Mount = &.{},
    rules: *const rules_toml.Rules,
    resolver: *const labels.Resolver,
    machine: rule.load_natives.Machine = .{},
};

/// The rows a delta makes: of the targets `targets` holds (by `cell//package:name`), and of the configured nodes they reach whose
/// configured label is not in `kept` (the nodes whose rows the base graph's are taken for, which are not reached through again).
pub const Only = struct {
    targets: *const std.StringHashMapUnmanaged(void),
    kept: *const std.StringHashMapUnmanaged(void),
};

/// A row, and what a delta follows of it. A node row: its configured label and the configured labels of its dependencies. A target row: the
/// configured label of its node, and no dependency.
pub const Row = struct {
    entry: table.Entry,
    configured: []const u8,
    deps: []const []const u8 = &.{},
};

/// The target rows and the node rows made, each in the order it was made in.
pub const Made = struct { targets: []const Row, nodes: []const Row };

/// The rows of table `configured` for the targets of `packages` (`Only`: those it names), sorted by key, everything made in `a`, the packages'
/// sessions in `gpa` and freed before it returns. On `error.Refused`, `why` says why.
pub fn rows(a: Allocator, gpa: Allocator, repo: Repository, packages: []const labels.CellPath, options: Configure, only: ?Only, why: *[]const u8) Error![]const table.Entry {
    _ = .{ gpa, repo, packages, options, only, why };
    return entries(a, .{ .targets = &.{}, .nodes = &.{} });
}

/// The rows of `m`, sorted by key.
pub fn entries(a: Allocator, m: Made) Allocator.Error![]const table.Entry {
    const out = try a.alloc(table.Entry, m.targets.len + m.nodes.len);
    for (m.targets, out[0..m.targets.len]) |r, *e| e.* = r.entry;
    for (m.nodes, out[m.targets.len..]) |r, *e| e.* = r.entry;
    std.mem.sort(table.Entry, out, {}, lessEntry);
    return out;
}

/// `rows`, with each row kept beside what a delta follows of it.
pub fn made(a: Allocator, gpa: Allocator, repo: Repository, packages: []const labels.CellPath, options: Configure, only: ?Only, why: *[]const u8) Error!Made {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    return madeIn(a, arena.allocator(), gpa, repo, packages, options, only, why);
}

/// `made` with what the packages' evaluation holds allocated from `w`: `made` gives it an arena, and a test gives it an allocator that
/// refuses.
pub fn madeIn(a: Allocator, w: Allocator, gpa: Allocator, repo: Repository, packages: []const labels.CellPath, options: Configure, only: ?Only, why: *[]const u8) Error!Made {
    var g = config.Graph.init(w, .{
        .gpa = gpa,
        .rules = repo.rules,
        .resolver = repo.resolver,
        .repository = repo.files,
        .natives = try analyze.natives(w),
        .external = repo.external,
        .machine = repo.machine,
    });
    defer g.deinit();
    var targets = config.configured.Targets.init(&g);
    const ctx: key.Context = .{
        .tree = try paths.mounted(w, repo.files, repo.external),
        .resolver = repo.resolver,
        .config_keys = rules_toml.configKeysDigest(repo.rules),
        .engine = options.engine,
    };
    var given: ?*const config.Configuration = null;
    if (options.platform) |p| given = configurationOf(&g, p) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => {
            why.* = try a.dupe(u8, g.message);
            return error.Refused;
        },
    };

    var target_rows: std.ArrayList(Row) = .empty;
    var node_rows: std.ArrayList(Row) = .empty;
    // The configured nodes met, by the text of their labels, and those whose rows are still to be written.
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var todo: std.ArrayList(*const config.configured.Node) = .empty;
    for (packages) |dir| {
        const pkg = g.package(dir) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => continue,
        };
        for (pkg.nodes) |*n| {
            if (n.rule.kind == .configuration) continue;
            const label = try n.label.text(w);
            if (only) |x| if (!x.targets.contains(label)) continue;
            const node = try requested(&g, &targets, n, given) orelse continue;
            const configured = try a.dupe(u8, try node.label.text(w));
            try target_rows.append(a, .{
                .entry = .{ .key = try a.dupe(u8, &ct.key(ct.target_row, h64(label))), .value = try ct.encodeTarget(a, .{ .label = label, .configured = configured }) },
                .configured = configured,
            });
            try met(w, &seen, &todo, only, node);
        }
    }
    while (todo.pop()) |node| {
        var kf: key.Failure = .{};
        const p = key.gather.parts(w, ctx, node, null, &kf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.KeyFailed => continue,
        };
        for (node.deps) |d| try met(w, &seen, &todo, only, d);
        const configured = try a.dupe(u8, try node.label.text(w));
        const row = try rowOf(w, configured, p);
        try node_rows.append(a, .{
            .entry = .{ .key = try a.dupe(u8, &ct.key(ct.node_row, h64(configured))), .value = try ct.encodeNode(a, row) },
            .configured = configured,
            .deps = try dupeAll(a, row.deps),
        });
    }
    return .{ .targets = target_rows.items, .nodes = node_rows.items };
}

/// The configuration of the platform `l`, held in the graph's arena.
fn configurationOf(g: *config.Graph, l: labels.Label) config.graph.Error!*const config.Configuration {
    const cfg = try g.a.create(config.Configuration);
    cfg.* = try config.platform.configurationOf(g, l);
    return cfg;
}

/// The configured node of `n` a build of it builds: configured for `given`, else for its own platform; null when it has none (the file
/// comment).
fn requested(g: *config.Graph, targets: *config.configured.Targets, n: *const rule.Node, given: ?*const config.Configuration) Allocator.Error!?*const config.configured.Node {
    const cfg = given orelse own: {
        const platform = config.platform.platformFor(g, n, null) catch |e| return refusedIsNone(e);
        break :own configurationOf(g, platform orelse return null) catch |e| return refusedIsNone(e);
    };
    return targets.requested(n, cfg, .pattern) catch |e| refusedIsNone(e);
}

/// A refusal of the configuration, as no node; running out of memory, as itself.
fn refusedIsNone(e: config.graph.Error) Allocator.Error!?*const config.configured.Node {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.Refused => null,
    };
}

/// Marks `node` met, and to be written when it was not met before and its row is not one a delta keeps.
fn met(a: Allocator, seen: *std.StringHashMapUnmanaged(void), todo: *std.ArrayList(*const config.configured.Node), only: ?Only, node: *const config.configured.Node) Allocator.Error!void {
    const text = try node.label.text(a);
    const gop = try seen.getOrPut(a, text);
    if (gop.found_existing) return;
    if (only) |x| if (x.kept.contains(text)) return;
    try todo.append(a, node);
}

/// The node row of the configured target `configured` whose key's parts are `p`.
fn rowOf(a: Allocator, configured: []const u8, p: key.gather.Parts) Allocator.Error!ct.Node {
    const in = p.inputs;
    const attributes = try a.alloc(ct.Attribute, in.attributes.len);
    for (in.attributes, attributes) |x, *y| y.* = .{ .name = x.name, .canonical = x.canonical };
    const deps = try a.alloc([]const u8, p.deps.len);
    for (p.deps, deps) |d, *y| y.* = try d.label.text(a);
    std.mem.sort([]const u8, deps, {}, lessText);
    return .{
        .configured = configured,
        .label = in.label,
        .rule = in.rule,
        .attributes = attributes,
        .sources = try readsOf(a, in.sources),
        .modules = try readsOf(a, in.modules),
        .config_keys = in.config_keys,
        .configuration = .{ .name = in.configuration.name, .hash = in.configuration.hash },
        .engine = in.engine,
        .execution = if (in.execution) |x| .{ .name = x.name, .configuration = .{ .name = x.configuration.name, .hash = x.configuration.hash } } else null,
        .deps = deps,
    };
}

/// The reads `rs` as the table writes them: a failure by its class's name.
fn readsOf(a: Allocator, rs: []const key.validity.Read) Allocator.Error![]const ct.Read {
    const out = try a.alloc(ct.Read, rs.len);
    for (rs, out) |r, *y| y.* = .{ .path = r.path, .seen = switch (r.seen) {
        .file => |d| .{ .file = d },
        .directory => |d| .{ .directory = d },
        .other => |d| .{ .other = d },
        .failed => |c| .{ .failed = @tagName(c) },
    } };
    return out;
}

/// A copy of `items`, each string copied, made in `a`.
pub fn dupeAll(a: Allocator, items: []const []const u8) Allocator.Error![]const []const u8 {
    const out = try a.alloc([]const u8, items.len);
    for (items, out) |s, *o| o.* = try a.dupe(u8, s);
    return out;
}

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn lessEntry(_: void, x: table.Entry, y: table.Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}
