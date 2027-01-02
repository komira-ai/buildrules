//! A project the engine analyses as `buck2 aquery` would: RULES.toml and the repository's tree, the trees of its external cells, and the
//! analysis of each target asked for, configured for one target platform, after each of its dependencies. Nothing is built and no action
//! runs; what an analysis gives is its action records (engine/actions's record.zig): those of the actions that produced the target's default
//! outputs, then its own, in the order it registered them (`Project.listed`).
//!
//! The project's cells are where RULES.toml puts them, and an external cell is at the directory of its name below the project's root (as
//! Buck2's project in tools/buck2_cases/prelude_actions.zig has the prelude): the paths of the records are those Buck2's actions read.
//!
//! A transition a target defines (its analysis's `TransitionInfo`, engine/analyze's transitions.zig) is read from that target, configured
//! for `<unbound>` and analysed as any other, once.
//!
//! A failure is a message: a refusal of the configuration (engine/config's), or a failed analysis (engine/analyze's message, then the
//! error as the interpreter renders it).

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const config = @import("config");
const analysis = @import("analysis");
const actions = @import("actions");
const analyze = @import("analyze");
const anon = @import("anon");
const eval = @import("starlark_eval");
const Node = config.configured.Node;

/// The globals of a package whose targets are analysed: engine/analyze's natives with the types of engine/anon, sorted by name, each
/// name once. Made in `a`.
pub fn natives(a: Allocator) Allocator.Error!rule.package.Natives {
    var n = try analyze.natives(a);
    const more = (try anon.natives(a)).globals;
    var globals: std.ArrayList(eval.value.Named) = try .initCapacity(a, n.globals.len + more.len);
    globals.appendSliceAssumeCapacity(n.globals);
    for (more) |g| {
        for (n.globals) |h| {
            if (std.mem.eql(u8, g.name, h.name)) break;
        } else globals.appendAssumeCapacity(g);
    }
    std.mem.sort(eval.value.Named, globals.items, {}, byName);
    n.globals = globals.items;
    return n;
}

fn byName(_: void, x: eval.value.Named, y: eval.value.Named) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// What the project is.
pub const Options = struct {
    /// What the packages' sessions are made from.
    gpa: Allocator,
    rules: *const rules_toml.Rules,
    resolver: *const labels.Resolver,
    /// The repository: the build files and sources of the project's cells.
    repository: tree.Tree,
    /// The tree of each external cell.
    external: []const tree.loader.Mount = &.{},
    /// The machine `host_info()` describes.
    machine: rule.load_natives.Machine = .{},
    natives: rule.package.Natives,
    /// What `read_config` answers, as Buck2's `-c` settings (engine/config's `Options.buck2_config`); null: RULES.toml's `[config]`.
    buck2_config: ?[]const rule.buck2_config.Setting = null,
};

/// Why a call failed: the message.
pub const Failure = struct { message: []const u8 = "" };

pub const Error = error{ OutOfMemory, Failed };

/// The analysis of one target: its configured label and its actions, as `listed` gives them.
pub const Analysed = struct {
    label: []const u8,
    actions: []const actions.record.Record,
};

/// The project's configuration graph, and each target analysed so far, by its configured label's text.
pub const Project = struct {
    a: Allocator,
    g: config.Graph,
    targets: config.configured.Targets,
    done: std.StringHashMapUnmanaged(analyze.Result) = .empty,
    failure: analyze.Failure = .{},

    /// The project of `o`, everything made in `a` (an arena the caller frees after `deinit`). It lives at its address while used.
    pub fn init(p: *Project, a: Allocator, o: Options) void {
        p.* = .{
            .a = a,
            .g = config.Graph.init(a, .{ .gpa = o.gpa, .rules = o.rules, .resolver = o.resolver, .repository = o.repository, .external = o.external, .machine = o.machine, .natives = o.natives, .buck2_config = o.buck2_config }),
            .targets = undefined,
        };
        p.targets = config.configured.Targets.init(&p.g);
        // A transition a target defines is its analysis's `TransitionInfo`: the project analyses it as any target.
        p.targets.transition_targets = analyze.transitions.Host(Project, "g", "failure", analyseNode).targets(p);
    }

    pub fn deinit(p: *Project) void {
        p.g.deinit();
    }

    /// The target `target` (a label of the root cell's, as `root//pkg:name` or `//pkg:name`) configured for the target platform `platform`
    /// (a name of RULES.toml's `[platforms]`, or a label), analysed after its dependencies.
    pub fn analyse(p: *Project, target: []const u8, platform: []const u8, failure: *Failure) Error!Analysed {
        return p.analyseFor(target, platform, failure);
    }

    /// `analyse`, with no platform named (null) configuring the target for the platform engine/config's `platformFor` gives it: its
    /// `default_target_platform`, else RULES.toml's `[[platform_detectors]]`, as `buck2 aquery` with no `--target-platforms` does.
    pub fn analyseFor(p: *Project, target: []const u8, platform: ?[]const u8, failure: *Failure) Error!Analysed {
        return p.analyseOr(target, platform) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => {
                failure.message = p.g.message;
                return error.Failed;
            },
            error.AnalysisFailed => {
                failure.message = try std.mem.concat(p.a, u8, &.{ p.failure.message, "\n", p.failure.rendered });
                return error.Failed;
            },
        };
    }

    fn analyseOr(p: *Project, target: []const u8, platform: ?[]const u8) (config.graph.Error || analyze.driver.Error)!Analysed {
        const g = &p.g;
        const at: labels.cells.Context = .{ .cell = g.o.resolver.root };
        var lf: labels.Failure = .{};
        const label = g.o.resolver.label(p.a, target, .absolute, at, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return g.refuse("`{s}`: {s}", &.{ target, lf.message }),
        };
        var flag: ?labels.Label = null;
        if (platform) |given| {
            const named = try config.platform.named(g, given);
            flag = if (named) |l| l else g.o.resolver.label(p.a, given, .absolute, at, &lf) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidLabel => return g.refuse("the platform `{s}`: {s}", &.{ given, lf.message }),
            };
        }
        const n = try g.node(label);
        // As `buck2 aquery --target-platforms` configures a target: for the platform, then as the root package's modifiers say.
        const cfg = try p.a.create(config.Configuration);
        cfg.* = try config.platform.targetConfiguration(g, n, flag);
        const constructed = try config.modifier.targetConfiguration(g, n, cfg);
        // A target asked for by its label is never left out: an incompatible one is refused.
        const node = (try p.targets.requested(n, constructed, .named)).?;
        const result = try p.analyseNode(node);
        return .{ .label = try node.label.text(p.a), .actions = try p.listed(result) };
    }

    /// The actions Buck2's `ctx.aquery().all_actions(node)` gives for a target literal, each once: the action that produced each of the
    /// `default_outputs` of the target's `DefaultInfo`, in their order, whichever analysis declared it (an alias's are its actual's),
    /// then the target's own actions in the order it registered them, not those of an anon target it analysed (Buck2's listing has an
    /// anon target's outputs as inputs only; an anon target's action that produced a default output is still listed, as the first loop
    /// lists any analysis's). A default output no action produced (a source file, or a projection of an output) gives
    /// none.
    fn listed(p: *Project, r: analyze.Result) Allocator.Error![]const actions.record.Record {
        var found: std.ArrayList(*const actions.record.Record) = .empty;
        const info = r.providers.get(analysis.builtin.named("DefaultInfo")).?;
        for (info.get("default_outputs").?.list.items.items) |v| {
            const path = switch (try analysis.artifact.location(p.a, analysis.Artifact.fromValue(v).?)) {
                .source => continue,
                .output => |o| o,
            };
            try include(p.a, &found, p.producer(path) orelse continue);
        }
        var own = r.actions.len;
        for (r.anon) |e| own -= e.actions.?.records.len;
        for (r.actions[0..own]) |*x| try include(p.a, &found, x);
        const out = try p.a.alloc(actions.record.Record, found.items.len);
        for (found.items, out) |x, *y| y.* = x.*;
        return out;
    }

    /// The outputs of each action the record `r` of an analysed target reads an output of, each once, in the order of the record's inputs
    /// (a run action's are sorted by path, engine/analysis/render.zig): for
    /// an input that is an output of an analysed target's action, every output of that action (as Buck2's `aquery` deps of an action
    /// are the actions that produce its inputs); for one whose action is not among the analysed targets' (an anon target's, a dynamic
    /// step's), the input's own path. Sources are not among them: no action produces one. Each a path below the project's root.
    pub fn inputOutputs(p: *Project, r: actions.record.Record) Allocator.Error![]const []const u8 {
        // Room for every path first, so that only the one allocation can fail.
        var most: usize = 0;
        for (r.inputs) |in| most += switch (in.base) {
            .source => 0,
            .output => |o| if (p.done.get(o.owner)) |done| done.actions[o.action].outputs.len else 1,
            .dynamic => 1,
        };
        var out: std.ArrayList([]const u8) = try .initCapacity(p.a, most);
        for (r.inputs) |in| {
            switch (in.base) {
                .source => {},
                .output => |o| {
                    if (p.done.get(o.owner)) |done| {
                        for (done.actions[o.action].outputs) |x| once(&out, x.path);
                    } else once(&out, o.path);
                },
                .dynamic => |d| once(&out, d.path),
            }
        }
        return out.items;
    }

    /// The record of an analysed target that has the output `path`, or null.
    fn producer(p: *Project, path: []const u8) ?*const actions.record.Record {
        var it = p.done.valueIterator();
        while (it.next()) |r| {
            for (r.actions) |*x| {
                for (x.outputs) |o| if (std.mem.eql(u8, o.path, path)) return x;
            }
        }
        return null;
    }

    /// The result of `n`, analysed after each of its dependencies, each once.
    fn analyseNode(p: *Project, n: *const Node) analyze.driver.Error!analyze.Result {
        const key = try n.label.text(p.a);
        if (p.done.get(key)) |r| return r;
        for (n.deps) |d| _ = try p.analyseNode(d);
        const result = try analyze.analyze(p.a, .{
            .node = n,
            .deps = .{ .ctx = p, .get = get },
            .actions = .{ .resolver = .{ .ctx = p, .artifact = artifactPath, .cell = cellPath }, .project_root = "" },
        }, &p.failure);
        try p.done.put(p.a, key, result);
        return result;
    }

    /// The providers of `l`, analysed before the target that reads them (`analyseNode`); nothing is stored, so their digest is zero.
    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?analyze.Stored {
        const p: *Project = @ptrCast(@alignCast(ctx));
        const r = p.done.get(try l.text(p.a)).?;
        return .{ .collection = r.providers, .digest = @splat(0) };
    }

    /// The message of the failure of the package `pkg` (a package of the root cell, as `//pkg`), or null when it loads.
    pub fn packageFailure(p: *Project, pkg: []const u8) Allocator.Error!?[]const u8 {
        const cp: labels.CellPath = .{ .cell = p.g.o.resolver.root, .path = pkg };
        _ = p.g.package(cp) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => return p.g.message,
        };
        return null;
    }
};

/// Adds `path` to `out`, which has room for it, unless it is there.
fn once(out: *std.ArrayList([]const u8), path: []const u8) void {
    for (out.items) |x| if (std.mem.eql(u8, x, path)) return;
    out.appendAssumeCapacity(path);
}

/// Adds `x` to `found` unless it is there.
fn include(a: Allocator, found: *std.ArrayList(*const actions.record.Record), x: *const actions.record.Record) Allocator.Error!void {
    for (found.items) |y| if (y == x) return;
    try found.append(a, x);
}

/// Where an artifact is below the project's root: a source below its cell's directory, an output at its path.
fn artifactPath(ctx: *anyopaque, a: Allocator, x: *const analysis.Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| analysis.out_path.join(a, cellPath(ctx, s.cell), s.path),
        .output => |o| o,
    };
}

/// The directory of the cell `cell` below the project's root: RULES.toml's path for a cell of the repository, the cell's name for an
/// external cell (the file comment). The analysis names only cells RULES.toml declares.
fn cellPath(ctx: *anyopaque, cell: []const u8) []const u8 {
    const p: *const Project = @ptrCast(@alignCast(ctx));
    for (p.g.o.rules.cells) |c| {
        if (std.mem.eql(u8, c.name, cell)) return if (std.mem.eql(u8, c.path, ".")) "" else c.path;
    }
    return cell;
}
