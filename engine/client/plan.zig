//! The plan of a request (docs/design/local-runner.md, section 2): the targets its patterns name and everything they depend on, each
//! configured as the target job configures it, in an order where a dependency comes before what depends on it.
//!
//! RULES.toml is read from the tree and its cells resolved; then, for each pattern, in the order the request gives them:
//!
//! | pattern | targets |
//! |---|---|
//! | `cell//p:name` | that target, which must be compatible with its platform (an incompatible one refuses the pattern) |
//! | `cell//p:` | every target of the package, but the configuration rules; an incompatible one is left out, as Buck2 leaves it out |
//! | `cell//p/...` | the same for every package below the directory `p` (the packages are the directories that hold a build file) |
//!
//! A target is configured for the platform the request names (`--platform`), else the platform its `default_target_platform` or a
//! platform detector of RULES.toml gives; with none, the pattern is refused, naming the target. It is configured exactly as the target job
//! configures it (`config.platform.configurationOf`, then `Targets.requested`): no modifier is applied, so a configured label here is the
//! label the job makes for the target, and a dependency key made from it is the key the job looks for.
//!
//! Each configured target is one entry, once, whatever patterns and dependents reach it, found by its configured label's text. An entry
//! holds what a job needs to be started for it: the label of the target and the label of the platform it is configured for, which the job
//! configures it with again. A dependency whose configuration is an execution configuration, or is not the configuration of a platform
//! (a transition's, a built-in one), cannot be built by a job given a platform label: the pattern that reaches it is refused, naming it.
//!
//! A refusal of one pattern (a label that names no target, a package that fails to evaluate, no platform, a dependency a job cannot build)
//! leaves the entries of the other patterns as they are; the entries the refused pattern added are dropped.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const config = @import("config");
const analyze = @import("analyze");
const cquery = @import("cquery");
const rule = @import("rule");

/// One configured target of the plan.
pub const Entry = struct {
    /// The configured label's text, `cell//package:name (platform#hash)`: what a dependent's key names it by.
    label: []const u8,
    /// The label of the target, without a configuration or a sub-target: what the job is given as its target.
    target: []const u8,
    /// The label of the platform it is configured for: what the job is given as its platform.
    platform: []const u8,
    /// The entries of its dependencies (indices into `Plan.entries`, each less than its own), each once.
    deps: []const u32,
    /// The name of its rule, as the global that names it in its file.
    rule: []const u8,
};

/// A target a pattern names: its entry, and the sub-target path the pattern gave it.
pub const Named = struct {
    /// The label as the pattern gave it, with its sub-targets: `cell//package:name[a][b]`.
    label: []const u8,
    entry: u32,
    sub: []const []const u8,
};

/// What one pattern of the request gave.
pub const Planned = union(enum) {
    named: []const Named,
    /// Why the pattern was refused.
    refused: []const u8,
};

pub const Plan = struct {
    /// Every configured target, a dependency before what depends on it.
    entries: []const Entry,
    /// One for each pattern of the request, in its order.
    patterns: []const Planned,
    rules: *const rules_toml.Rules,
    resolver: *const labels.Resolver,

    /// The entries of `roots` and of everything they depend on, in the order of `entries` (a dependency before its dependents).
    pub fn closure(p: Plan, a: Allocator, roots: []const u32) Allocator.Error![]const u32 {
        const seen = try a.alloc(bool, p.entries.len);
        @memset(seen, false);
        for (roots) |r| mark(p.entries, seen, r);
        var out: std.ArrayList(u32) = .empty;
        for (seen, 0..) |s, i| if (s) try out.append(a, @intCast(i));
        return out.items;
    }

    /// The entries `root` depends on, itself not included, in the order of `entries`.
    pub fn dependencies(p: Plan, a: Allocator, root: u32) Allocator.Error![]const u32 {
        const seen = try a.alloc(bool, p.entries.len);
        @memset(seen, false);
        for (p.entries[root].deps) |d| mark(p.entries, seen, d);
        var out: std.ArrayList(u32) = .empty;
        for (seen, 0..) |s, i| if (s) try out.append(a, @intCast(i));
        return out.items;
    }
};

fn mark(entries: []const Entry, seen: []bool, i: u32) void {
    if (seen[i]) return;
    seen[i] = true;
    for (entries[i].deps) |d| mark(entries, seen, d);
}

/// What `make` gives: the plan, or why RULES.toml cannot be read, which refuses every pattern.
pub const Made = union(enum) {
    plan: Plan,
    refused: []const u8,
};

/// Plans `patterns` over `t` (the file comment), everything made in `a`, which must outlive the plan: the packages evaluated are kept in
/// it. `platform` is the request's, null when it names none.
pub fn make(a: Allocator, t: tree.Tree, platform: ?labels.Label, patterns: []const labels.Pattern) Allocator.Error!Made {
    var tf: tree.Failure = .{};
    const src = t.read(a, "RULES.toml", &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return .{ .refused = try std.fmt.allocPrint(a, "cannot read RULES.toml: {s}", .{tf.message}) },
    };
    const rules = try a.create(rules_toml.Rules);
    var rf: rules_toml.Refusal = .{};
    rules.* = rules_toml.load(a, "RULES.toml", src, &rf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => return .{ .refused = rf.message },
    };
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = labels.Resolver.init(a, rules, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return .{ .refused = try std.fmt.allocPrint(a, "RULES.toml: {s}", .{lf.message}) },
    };
    const g = try a.create(config.Graph);
    g.* = config.Graph.init(a, .{ .gpa = a, .rules = rules, .resolver = resolver, .repository = t, .natives = try analyze.natives(a) });
    var p: Planner = .{ .a = a, .g = g, .t = t, .targets = config.configured.Targets.init(g), .resolver = resolver, .flag = platform };
    const planned = try a.alloc(Planned, patterns.len);
    for (patterns, planned) |pat, *out| {
        const mark_at = p.entries.items.len;
        out.* = if (p.pattern(pat)) |named| .{ .named = named } else |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => blk: {
                p.drop(mark_at);
                break :blk .{ .refused = p.why };
            },
        };
    }
    return .{ .plan = .{ .entries = p.entries.items, .patterns = planned, .rules = rules, .resolver = resolver } };
}

const Error = Allocator.Error || error{Refused};

const Planner = struct {
    a: Allocator,
    g: *config.Graph,
    t: tree.Tree,
    targets: config.configured.Targets,
    resolver: *const labels.Resolver,
    flag: ?labels.Label,
    entries: std.ArrayList(Entry) = .empty,
    /// The entry of each configured label's text.
    index: std.StringHashMapUnmanaged(u32) = .empty,
    /// The platforms whose configuration was checked, by the text of their configuration: why a configuration is no platform's, or empty.
    checked: std.StringHashMapUnmanaged([]const u8) = .empty,
    /// The directories of the repository that hold a build file, walked once, for the recursive patterns.
    dirs: ?[]const []const u8 = null,
    /// Why the last refusal.
    why: []const u8 = "",

    fn refuse(p: *Planner, comptime fmt: []const u8, args: anytype) Error {
        p.why = try std.fmt.allocPrint(p.a, fmt, args);
        return error.Refused;
    }

    /// A refusal or running out of memory of the graph, as ours.
    fn graphError(p: *Planner, e: config.graph.Error) Error {
        return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.Refused => p.refuse("{s}", .{p.g.message}),
        };
    }

    /// Forgets the entries from `from` on: those of a pattern that was refused.
    fn drop(p: *Planner, from: usize) void {
        for (p.entries.items[from..]) |e| _ = p.index.remove(e.label);
        p.entries.shrinkRetainingCapacity(from);
    }

    fn pattern(p: *Planner, pat: labels.Pattern) Error![]const Named {
        var named: std.ArrayList(Named) = .empty;
        switch (pat) {
            .target => |l| {
                const n = p.g.node(l) catch |e| return p.graphError(e);
                try p.root(n, l.sub, .named, &named);
            },
            .package => |cp| {
                const pkg = p.g.package(cp) catch |e| return p.graphError(e);
                for (pkg.nodes) |*n| try p.root(n, &.{}, .pattern, &named);
            },
            .recursive => |cp| {
                if (cquery.command.notADirectory(p.a, p.t, p.g, cp) catch |e| return p.graphError(e)) |why| {
                    return p.refuse("Error parsing target pattern `{s}`: {s}", .{ try pat.text(p.a), why });
                }
                for (try p.packagesUnder(cp)) |under| {
                    const pkg = p.g.package(under) catch |e| return p.graphError(e);
                    for (pkg.nodes) |*n| try p.root(n, &.{}, .pattern, &named);
                }
            },
        }
        return named.items;
    }

    /// The packages below `cp`, in the order of their directories.
    fn packagesUnder(p: *Planner, cp: labels.CellPath) Error![]const labels.CellPath {
        const dirs = p.dirs orelse found: {
            var walked: std.ArrayList([]const u8) = .empty;
            var wf: tree.Failure = .{};
            cquery.command.walk(p.a, p.t, p.resolver, @tagName(p.g.o.rules.build_file_name), "", &walked, &wf) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.TreeFailed => return p.refuse("cannot list `{s}`: {s}", .{ wf.input, wf.message }),
            };
            p.dirs = walked.items;
            break :found walked.items;
        };
        return p.resolver.packagesUnder(p.a, cp, dirs);
    }

    /// The target `n`, a target a pattern names: configured for its platform, planned with what it depends on, and added to `named`.
    fn root(p: *Planner, n: *const rule.Node, sub: []const []const u8, asked: config.configured.Asked, named: *std.ArrayList(Named)) Error!void {
        if (asked == .pattern and n.rule.kind == .configuration) return;
        const target = try n.label.text(p.a);
        const platform = config.platform.platformFor(p.g, n, p.flag) catch |e| return p.graphError(e);
        const label = platform orelse return p.refuse("`{s}` has no platform: give --platform, a platform detector or default_target_platform in RULES.toml", .{target});
        const cfg = try p.a.create(config.Configuration);
        cfg.* = config.platform.configurationOf(p.g, label) catch |e| return p.graphError(e);
        const node = (p.targets.requested(n, cfg, asked) catch |e| return p.graphError(e)) orelse return;
        const i = try p.add(node);
        const shown: labels.Label = .{ .cell = n.label.cell, .package = n.label.package, .name = n.label.name, .sub = sub };
        try named.append(p.a, .{ .label = try shown.text(p.a), .entry = i, .sub = sub });
    }

    /// The entry of the configured target `n`, made, after those of its dependencies, when there is none.
    fn add(p: *Planner, n: *const config.configured.Node) Error!u32 {
        const text = try n.label.text(p.a);
        if (p.index.get(text)) |i| return i;
        const platform = try p.platformOf(n, text);
        const deps = try p.a.alloc(u32, n.deps.len);
        for (n.deps, deps) |d, *o| o.* = try p.add(d);
        const bare: labels.Label = .{ .cell = n.label.label.cell, .package = n.label.label.package, .name = n.label.label.name };
        const i: u32 = @intCast(p.entries.items.len);
        try p.entries.append(p.a, .{
            .label = text,
            .target = try bare.text(p.a),
            .platform = platform,
            .deps = deps,
            .rule = n.node.rule.name orelse "",
        });
        try p.index.put(p.a, text, i);
        return i;
    }

    /// The label of the platform `n` is configured for, which a job configures it with again; refuses the target when its configuration
    /// is not one that label gives back.
    fn platformOf(p: *Planner, n: *const config.configured.Node, text: []const u8) Error![]const u8 {
        if (n.label.exec != null) return p.refuse("`{s}` is configured for an execution platform, and a target job is given a target platform only", .{text});
        if (n.label.cfg.hash == null) return p.refuse("`{s}` is configured as `{s}`, which is no platform's configuration", .{ text, n.label.cfg.name });
        const cfg_text = try n.label.cfg.text(p.a);
        if (p.checked.get(cfg_text)) |why| {
            if (why.len == 0) return n.label.cfg.name;
            return p.refuse("`{s}` is configured as `{s}`, which {s}", .{ text, cfg_text, why });
        }
        const why = try p.checkPlatform(n.label.cfg.name, cfg_text);
        try p.checked.put(p.a, cfg_text, why);
        if (why.len != 0) return p.refuse("`{s}` is configured as `{s}`, which {s}", .{ text, cfg_text, why });
        return n.label.cfg.name;
    }

    /// Why the label `name` does not give the configuration whose text is `cfg_text`, or empty when it does.
    fn checkPlatform(p: *Planner, name: []const u8, cfg_text: []const u8) Error![]const u8 {
        var lf: labels.Failure = .{};
        const l = p.resolver.label(p.a, name, .absolute, .{ .cell = p.resolver.root }, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return "is not the label of a platform",
        };
        const again = config.platform.configurationOf(p.g, l) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => return "is not the label of a platform",
        };
        if (!std.mem.eql(u8, try again.text(p.a), cfg_text)) return "is not the configuration its platform gives (a transition made it)";
        return "";
    }
};
