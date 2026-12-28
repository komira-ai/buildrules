//! The rows of table `configured` (graphstore/docs/build-graph-tables.md, "configured") for the packages of a repository: what engine/key's
//! `gather.of` reads of each configured target to make its predicted key, so that a reader of the stored graph makes that key again from
//! the store alone (the engine's C library, farmrunner/keys.zig).
//!
//! The packages are evaluated again in a graph of engine/config of their own, with engine/analyze's natives, as the target job evaluates
//! them. Each target of a package but the configuration rules is configured as the target job configures it: for the platform `Options`
//! names, else the one its `default_target_platform` or a platform detector of RULES.toml gives (`config.platform.platformFor`), then
//! `Targets.requested`, as a pattern asks for it. That configured node is the target's: a target row names it. Each configured node it
//! reaches, the target's own and every dependency's (an execution platform's, a toolchain's and a transition's included), has one node row:
//! the parts of its key (`gather.parts`, before an analysis) and the configured labels of its dependencies.
//!
//! What has no row, so that a reader of the graph names it as a target with no configured node rather than give it a key: a target with
//! no platform, one incompatible with its platform, one whose configuration is refused (a dependency that is incompatible, a `select` that
//! matches nothing), the targets of a package that fails to evaluate here, and a configured node whose key fails (a path of a cell RULES.toml
//! does not declare). A platform `Options` names that is not one refuses every row, with the configuration's message.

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
const ct = bg.configured;
const table = bg.graph.table;
const h64 = table.keys.h64;

pub const Options = struct {
    /// The platform every target is configured for, as `--platform` names it; null: each target's own.
    platform: ?labels.Label = null,
    /// The version of the engine, a part of every key.
    engine: []const u8,
};

/// `Refused`: the platform `Options` names gives no configuration; `why` says why.
pub const Error = error{ OutOfMemory, Refused };

/// What the rows are made from: the repository's tree (RULES.toml at its root, each external cell at `.external/<cell>`), its RULES.toml and
/// cells, and the directories of the packages whose targets are configured.
pub const Repository = struct {
    files: tree.Tree,
    rules: *const rules_toml.Rules,
    resolver: *const labels.Resolver,
    packages: []const labels.CellPath,
};

/// The rows of table `configured` for `repo` (the file comment), sorted by key, everything made in `a`, the packages' sessions in `gpa` and
/// freed before it returns. On `error.Refused`, `why` says why.
pub fn rows(a: Allocator, gpa: Allocator, repo: Repository, options: Options, why: *[]const u8) Error![]const table.Entry {
    var g = config.Graph.init(a, .{ .gpa = gpa, .rules = repo.rules, .resolver = repo.resolver, .repository = repo.files, .natives = try analyze.natives(a) });
    defer g.deinit();
    var targets = config.configured.Targets.init(&g);
    const ctx: key.Context = .{ .tree = repo.files, .resolver = repo.resolver, .config_keys = rules_toml.configKeysDigest(repo.rules), .engine = options.engine };
    var given: ?*const config.Configuration = null;
    if (options.platform) |p| given = configurationOf(&g, p) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => {
            why.* = g.message;
            return error.Refused;
        },
    };

    var out: std.ArrayList(table.Entry) = .empty;
    // The configured nodes met, by the text of their labels, and those whose rows are still to be written.
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    var todo: std.ArrayList(*const config.configured.Node) = .empty;
    for (repo.packages) |dir| {
        const pkg = g.package(dir) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => continue,
        };
        for (pkg.nodes) |*n| {
            if (n.rule.kind == .configuration) continue;
            const node = try requested(&g, &targets, n, given) orelse continue;
            const label = try n.label.text(a);
            const configured = try node.label.text(a);
            try out.append(a, .{ .key = try a.dupe(u8, &ct.key(ct.target_row, h64(label))), .value = try ct.encodeTarget(a, .{ .label = label, .configured = configured }) });
            try met(a, &seen, &todo, node);
        }
    }
    while (todo.pop()) |node| {
        for (node.deps) |d| try met(a, &seen, &todo, d);
        var kf: key.Failure = .{};
        const p = key.gather.parts(a, ctx, node, null, &kf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.KeyFailed => continue,
        };
        const configured = try node.label.text(a);
        try out.append(a, .{ .key = try a.dupe(u8, &ct.key(ct.node_row, h64(configured))), .value = try ct.encodeNode(a, try rowOf(a, configured, p)) });
    }
    std.mem.sort(table.Entry, out.items, {}, lessEntry);
    return out.items;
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

/// Marks `node` met, and to be written when it was not met before.
fn met(a: Allocator, seen: *std.StringHashMapUnmanaged(void), todo: *std.ArrayList(*const config.configured.Node), node: *const config.configured.Node) Allocator.Error!void {
    const gop = try seen.getOrPut(a, try node.label.text(a));
    if (gop.found_existing) return;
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

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn lessEntry(_: void, x: table.Entry, y: table.Entry) bool {
    return std.mem.lessThan(u8, x.key, y.key);
}
