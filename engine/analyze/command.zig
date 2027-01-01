//! `analyze PATTERN... [--target-platforms PLATFORM] [--build]` over a tree: each target of the patterns configured as engine/config's
//! `cquery` configures one, then analysed (driver.zig) after each of its dependencies, each configured target once, the providers of each
//! kept in memory and given to the targets that depend on it. No daemon, no store, no network, and no action runs: RULES.toml and the
//! build files are read from the tree, the build files with the natives of this module (analyze.zig).
//!
//! - A pattern is a target (`//pkg:name`, `pkg:name`, `cell//pkg:name`) or every target of a package (`//pkg:`), read as engine/config's
//!   `cquery` reads one; a recursive pattern is refused.
//! - `--target-platforms PLATFORM` (or `=PLATFORM`): a platform's name in RULES.toml's `[platforms]`, or its label; every target is
//!   configured for it.
//! - `--build`: the analysis half of `buck2 build`. A build of a target makes its default outputs and its other outputs, and runs the
//!   validations of every target it analysed; this command runs no action, so a target whose build would run one is refused, naming it
//!   and what needs the action, and the command exits `exit_actions`: an output that is not a source file (a declared output, or any other
//!   value of `other_outputs`), or a validation that is not optional (`ValidationSpec(optional = False)`, the default) of the target or
//!   of a target analysed for it. A source file is built by being there; an optional validation runs only when a build asks for it, which
//!   this command cannot.
//!
//! A transition a target defines (a rule's `incoming_transition`, an `attrs.transition_dep(cfg = "<label>")`, the pair `(dep, "<label>")`
//! of an `attrs.transition_dep()`) is the `TransitionInfo` of that target's analysis: the target, configured for `<unbound>`, is analysed
//! as any other, once (transitions.zig).
//!
//! A target a pattern names by its label that is incompatible with its configuration by its own cause is refused, as `buck2 build` refuses
//! it; one of a package's targets is left out, and the error stream says so as engine/config's `cquery` says it (`Skipped 1 incompatible
//! targets:` and a line `  <configured label>` each).
//!
//! Without `--build`, each target of the patterns is one line of the output stream, in the order the patterns give them, each once: its
//! configured label, `: `, and the repr of its providers (the engine's repr, not the form of `buck2 audit providers`). With it, nothing is
//! printed when every target was analysed and none needs an action.
//!
//! A failure of an analysis is the failure's message (driver.zig's table) on the error stream, then the error as the interpreter renders
//! it, `error: <error>` and the place in the code. A refusal of the configuration is its message.
//!
//! Exit codes: 0 analysed; 1 refused (the reason on the error stream); 2 usage; 3 (`exit_actions`) a build that would run an action.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const config = @import("config");
const analysis = @import("analysis");
const module = @import("analyze.zig");
const driver = @import("driver.zig");
const Node = config.configured.Node;
const Graph = config.Graph;
const Artifact = analysis.Artifact;
const Value = eval.value.Value;

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;
/// The build of a target would run an action (`--build`).
pub const exit_actions: u8 = 3;

pub const usage_text =
    \\usage: analyze PATTERN... [--target-platforms PLATFORM] [--build]
    \\
;

pub const Io = struct {
    gpa: Allocator,
    out: *Writer,
    err: *Writer,
    /// The repository: RULES.toml at its root.
    tree: tree.Tree,
};

/// Runs `analyze` with `argv`, the arguments after `analyze`.
pub fn run(io: Io, argv: []const []const u8) u8 {
    return runAs(io, argv, false);
}

/// Runs `analyze --build` with `argv`, the arguments after `analyze --build`.
pub fn runBuild(io: Io, argv: []const []const u8) u8 {
    return runAs(io, argv, true);
}

fn runAs(io: Io, argv: []const []const u8, build: bool) u8 {
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    return runIn(arena.allocator(), io, argv, build) catch |e| {
        io.err.print("cannot analyse the targets: {s}\n", .{@errorName(e)}) catch {};
        return exit_fail;
    };
}

const Args = struct {
    patterns: []const []const u8,
    platform: ?[]const u8 = null,
    build: bool = false,
};

/// The arguments, or the usage error's text.
fn parseArgs(a: Allocator, argv: []const []const u8, build: bool) Allocator.Error!union(enum) { args: Args, usage: []const u8 } {
    var patterns: std.ArrayList([]const u8) = .empty;
    var args: Args = .{ .patterns = &.{}, .build = build };
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.eql(u8, arg, "--build")) {
            args.build = true;
            continue;
        }
        const platform = std.mem.eql(u8, arg, "--target-platforms") or std.mem.startsWith(u8, arg, "--target-platforms=");
        if (!platform) {
            if (std.mem.startsWith(u8, arg, "-")) return .{ .usage = try std.fmt.allocPrint(a, "unknown flag {s}", .{arg}) };
            try patterns.append(a, arg);
            continue;
        }
        const value = if (std.mem.indexOfScalar(u8, arg, '=')) |eq| arg[eq + 1 ..] else blk: {
            i += 1;
            if (i == argv.len) return .{ .usage = "no value for --target-platforms" };
            break :blk argv[i];
        };
        if (args.platform != null) return .{ .usage = "--target-platforms given twice" };
        args.platform = value;
    }
    if (patterns.items.len == 0) return .{ .usage = "give at least one PATTERN" };
    args.patterns = patterns.items;
    return .{ .args = args };
}

pub const RunError = error{ OutOfMemory, WriteFailed };

/// `run` (`runBuild` with `build`), everything allocated from `a` (an arena the caller frees), the sessions of the packages from `io.gpa`.
pub fn runIn(a: Allocator, io: Io, argv: []const []const u8, build: bool) RunError!u8 {
    const args = switch (try parseArgs(a, argv, build)) {
        .args => |x| x,
        .usage => |why| {
            try io.err.print("{s}\n{s}", .{ why, usage_text });
            return exit_usage;
        },
    };
    var g = try openGraph(a, io, try module.natives(a)) orelse return exit_fail;
    defer g.deinit();
    var r: Run = .{ .a = a, .io = io, .g = &g, .targets = config.configured.Targets.init(&g) };
    // A transition a target defines is its analysis's `TransitionInfo`: the run analyses it as any target.
    r.targets.transition_targets = module.transitions.Host(Run, "g", "failure", Run.analyse).targets(&r);
    const code = r.all(args) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.WriteFailed => return error.WriteFailed,
        error.Refused => {
            try io.err.print("{s}\n", .{g.message});
            return exit_fail;
        },
        error.AnalysisFailed => {
            try io.err.print("{s}\n{s}", .{ r.failure.message, r.failure.rendered });
            return exit_fail;
        },
    };
    try io.out.flush();
    try io.err.flush();
    return code;
}

/// The graph over the tree (RULES.toml at its root), its packages evaluated from `io.gpa` with `natives`, the rest made in `a`; null when
/// RULES.toml cannot be read or is refused, the reason written to the error stream.
fn openGraph(a: Allocator, io: Io, natives: rule.package.Natives) RunError!?Graph {
    var tf: tree.Failure = .{};
    const text = io.tree.read(a, "RULES.toml", &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => {
            try io.err.print("cannot read RULES.toml: {s}\n", .{tf.message});
            return null;
        },
    };
    const rules = try a.create(rules_toml.Rules);
    var refusal: rules_toml.Refusal = .{};
    rules.* = rules_toml.load(a, "RULES.toml", text, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => {
            try io.err.print("{s}\n", .{refusal.message});
            return null;
        },
    };
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = labels.Resolver.init(a, rules, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => {
            try io.err.print("{s}\n", .{lf.message});
            return null;
        },
    };
    return Graph.init(a, .{ .gpa = io.gpa, .rules = rules, .resolver = resolver, .repository = io.tree, .natives = natives });
}

const Error = config.graph.Error || driver.Error || Writer.Error;

/// A target a pattern gave, and how: by its own label (`named`) or as one of a package's targets (`pattern`).
const Requested = struct { node: *const rule.Node, asked: config.configured.Asked };

/// One run of the command: the targets configured so far, and the result of each analysed, by its configured label's text.
const Run = struct {
    a: Allocator,
    io: Io,
    g: *Graph,
    targets: config.configured.Targets,
    done: std.StringHashMapUnmanaged(Done) = .empty,
    failure: driver.Failure = .{},

    const Done = struct { result: driver.Result, deps: []const *const Node };

    fn all(r: *Run, args: Args) Error!u8 {
        const flag = if (args.platform) |p| try r.platform(p) else null;
        const requested = try r.patterns(args.patterns);
        var nodes: std.ArrayList(*const Node) = .empty;
        var skipped: std.ArrayList([]const u8) = .empty;
        for (requested) |q| {
            // As engine/config's cquery configures a target: for the platform, then as the root package's modifiers say.
            const cfg = try r.a.create(config.Configuration);
            cfg.* = try config.platform.targetConfiguration(r.g, q.node, flag);
            const constructed = try config.modifier.targetConfiguration(r.g, q.node, cfg);
            const n = try r.targets.requested(q.node, constructed, q.asked) orelse {
                try skipped.append(r.a, try config.data.configured(q.node.label, constructed).text(r.a));
                continue;
            };
            for (nodes.items) |m| {
                if (m == n) break;
            } else try nodes.append(r.a, n);
        }
        if (skipped.items.len != 0) {
            try r.io.err.print("Skipped {d} incompatible targets:\n", .{skipped.items.len});
            for (skipped.items) |s| try r.io.err.print("  {s}\n", .{s});
        }
        for (nodes.items) |n| _ = try r.analyse(n);
        if (args.build) {
            for (nodes.items) |n| if (try r.needsAction(n)) |why| {
                try r.io.err.print("{s}: its build runs an action ({s}), and this command runs none\n", .{ try n.label.text(r.a), why });
                return exit_actions;
            };
            return exit_ok;
        }
        for (nodes.items) |n| {
            try r.io.out.print("{s}: ", .{try n.label.text(r.a)});
            try eval.value.writeRepr(r.io.out, r.done.get(try n.label.text(r.a)).?.result.providers.toValue(), 0);
            try r.io.out.writeByte('\n');
        }
        return exit_ok;
    }

    /// The platform `--target-platforms` names: a platform's name in RULES.toml's `[platforms]`, or its label.
    fn platform(r: *Run, p: []const u8) Error!labels.Label {
        if (try config.platform.named(r.g, p)) |l| return l;
        var lf: labels.Failure = .{};
        return r.g.o.resolver.label(r.a, p, .relative, .{ .cell = r.g.o.resolver.root }, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return r.g.refuse("--target-platforms `{s}`: {s}", &.{ p, lf.message }),
        };
    }

    /// The targets of `patterns`, in the order they give them: a target by its label, or every target of a package.
    fn patterns(r: *Run, texts: []const []const u8) Error![]const Requested {
        var out: std.ArrayList(Requested) = .empty;
        for (texts) |p| {
            var lf: labels.Failure = .{};
            const pattern = r.g.o.resolver.pattern(r.a, p, .relative, .{ .cell = r.g.o.resolver.root }, &lf) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidLabel => return r.g.refuse("Error parsing target pattern `{s}`: {s}", &.{ p, lf.message }),
            };
            switch (pattern) {
                .target => |l| try out.append(r.a, .{ .node = try r.g.node(l), .asked = .named }),
                .package => |cp| for ((try r.g.package(cp)).nodes) |*n| try out.append(r.a, .{ .node = n, .asked = .pattern }),
                .recursive => return r.g.refuse("analyze: the recursive pattern `{s}` is not taken: give a target or a package", &.{p}),
            }
        }
        return out.items;
    }

    /// The result of `n`, analysed after each of its dependencies, each once.
    fn analyse(r: *Run, n: *const Node) driver.Error!driver.Result {
        const key = try n.label.text(r.a);
        if (r.done.get(key)) |d| return d.result;
        for (n.deps) |d| _ = try r.analyse(d);
        const result = try driver.analyze(r.a, .{
            .node = n,
            .deps = .{ .ctx = r, .get = get },
            .actions = .{ .resolver = .{ .ctx = @constCast(r.g.o.resolver), .artifact = artifactPath, .cell = cellPath }, .project_root = "" },
        }, &r.failure);
        try r.done.put(r.a, key, .{ .result = result, .deps = n.deps });
        return result;
    }

    /// The providers of `l`, analysed before the target that reads them; the command keeps no store, so their digest is zero. The
    /// driver asks only for the dependencies of the target it analyses, and `analyse` analyses each of them first.
    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?driver.Stored {
        const r: *Run = @ptrCast(@alignCast(ctx));
        const d = r.done.get(try l.text(r.a)).?;
        return .{ .collection = d.result.providers, .digest = @splat(0) };
    }

    /// What in the build of `n` needs an action (the file comment, `--build`), or null when nothing does.
    fn needsAction(r: *Run, n: *const Node) Error!?[]const u8 {
        // Every analysis gives a `DefaultInfo` (engine/analysis's collection.zig refuses one that does not).
        const info = r.done.get(try n.label.text(r.a)).?.result.providers.get(analysis.builtin.named("DefaultInfo")).?;
        for (info.get("default_outputs").?.list.items.items) |v| if (!isSource(v)) return "a default output that is not a source file";
        for (info.get("other_outputs").?.list.items.items) |v| if (!isSource(v)) return "an other output that is not a source file";
        var seen: std.StringHashMapUnmanaged(void) = .empty;
        if (try r.validated(n, &seen)) |v| return try std.fmt.allocPrint(r.a, "the validation `{s}` of `{s}`", .{ v.name, v.target });
        return null;
    }

    const Validation = struct { target: []const u8, name: []const u8 };

    /// A validation a build of `n` runs: one that is not optional, of the `ValidationInfo` of `n` or of a target analysed for it; or null.
    fn validated(r: *Run, n: *const Node, seen: *std.StringHashMapUnmanaged(void)) Error!?Validation {
        const key = try n.label.text(r.a);
        if ((try seen.getOrPut(r.a, key)).found_existing) return null;
        const d = r.done.get(key).?;
        if (d.result.providers.get(analysis.builtin.named("ValidationInfo"))) |info| {
            for (info.get("validations").?.list.items.items) |v| {
                const spec = analysis.build_info.ValidationSpec.of(v);
                if (!spec.optional) return .{ .target = key, .name = spec.name };
            }
        }
        for (d.deps) |x| if (try r.validated(x, seen)) |v| return v;
        return null;
    }
};

/// Whether `v` is a source artifact: what a build makes by reading the tree, with no action.
fn isSource(v: Value) bool {
    const x = Artifact.fromValue(v) orelse return false;
    return x.base == .source;
}

/// Where the analysis's artifacts are: a source below its cell's directory, an output at its path below the project's root.
fn artifactPath(ctx: *anyopaque, a: Allocator, x: *const Artifact) Allocator.Error![]const u8 {
    return switch (try analysis.artifact.location(a, x)) {
        .source => |s| analysis.out_path.join(a, cellPath(ctx, s.cell), s.path),
        .output => |p| p,
    };
}

/// The directory of the cell `cell` below the project's root. The analysis names only cells RULES.toml declares.
fn cellPath(ctx: *anyopaque, cell: []const u8) []const u8 {
    const r: *const labels.Resolver = @ptrCast(@alignCast(ctx));
    var path = cell;
    for (r.cells) |c| {
        if (std.mem.eql(u8, c.name, cell)) path = c.path;
    }
    return path;
}
