//! `cquery EXPR [--target-platforms PLATFORM] [--target-universe PATTERN[,PATTERN]...] [--json]` over a tree: a query expression
//! evaluated over the configured graph, as `buck2 cquery` evaluates one (app/buck2_query_impls/src/cquery/evaluator.rs and
//! app/buck2_client/src/commands/query/cquery.rs, at the commit engine/query/query.zig names). No daemon and no network: RULES.toml and
//! the build files are read from the tree, as engine/config's `cquery` reads them, and its commands configure a target alike.
//!
//! - Without `--target-universe`, each target literal of the expression (engine/query_syntax's `extractTargetLiterals`: a target, a
//!   package `//pkg:` or a recursive pattern `//pkg/...`) is loaded and configured for the platform; one incompatible with it by its own
//!   cause is skipped, and the error stream says so as Buck2 does, `Skipped N incompatible targets:` and the labels sorted, each in a line of
//!   its own, or with ten or more the first three, `  ...` and the last three. The universe is the closure of the rest (universe.zig).
//!   An expression with no target literal has the empty universe, and the error stream says so: Buck2's notice.
//! - With `--target-universe`, the universe is the closure of those patterns, configured the same way, and the literals only select
//!   from it: a literal the universe lacks is the empty set.
//! - The result is the query's, one configured label per line, or with `--json` a JSON array of them (engine/query's output).
//! - `-a`/`--output-attribute` with an expression, and more than one query (Buck2's `%s` multi-query), are refused by name.
//!
//! `wants` says whether a command line is this command's: a query expression (any one argument that is not a single target pattern word),
//! a recursive pattern (`//dir/...`, which engine/config's `cquery` does not take), `--target-universe` or `--json`; the others are the pattern lists of engine/config's `cquery`.
//!
//! A failed query is its error chain, one message to a line, on the error stream. Exit codes, as engine/config's `cquery`: 0 printed; 1
//! refused (the reason on the error stream); 2 usage.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const query_syntax = @import("query_syntax");
const config = @import("config");
const analysis = @import("analysis");
const eval = @import("starlark_eval");
const query = @import("query");
const universe_mod = @import("universe.zig");
const configured = config.configured;
const Graph = config.Graph;

pub const Io = config.cquery.Io;
pub const exit_ok = config.cquery.exit_ok;
pub const exit_fail = config.cquery.exit_fail;
pub const exit_usage = config.cquery.exit_usage;

pub const usage_text =
    \\usage: cquery EXPR [--target-platforms PLATFORM] [--target-universe PATTERN[,PATTERN]...] [--json]
    \\
;

/// Buck2's console message for a query with no target literal and no `--target-universe`.
pub const no_literals_notice =
    "Query has no target literals and `--target-universe` is not specified.\n" ++
    "Such query is correct, but the result is always empty.\n" ++
    "Consider specifying `--target-universe` for this query\n" ++
    "or using `uquery` instead of `cquery`\n";

const flags_with_value = [_][]const u8{ "--target-platforms", "--target-universe", "-a", "--output-attribute" };

/// Whether `argv` (the arguments after `cquery`) is a command of this module: it has `--target-universe` or `--json`, or its one positional
/// argument is a query expression or a recursive pattern, not a single target pattern word.
pub fn wants(argv: []const []const u8) bool {
    var positional: usize = 0;
    var expression = false;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (isFlag(arg, "--target-universe") or isFlag(arg, "--json")) return true;
        if (std.mem.startsWith(u8, arg, "-")) {
            if (takesValue(arg) and std.mem.indexOfScalar(u8, arg, '=') == null) i += 1;
            continue;
        }
        positional += 1;
        expression = !isWord(arg) or std.mem.endsWith(u8, arg, "...");
    }
    return positional == 1 and expression;
}

/// Whether `arg` is a flag that takes a value: written alone, the value is the next argument.
fn takesValue(arg: []const u8) bool {
    for (flags_with_value) |f| {
        if (isFlag(arg, f)) return true;
    }
    return false;
}

/// Whether `arg` is the flag `name`, alone or as `name=value`.
fn isFlag(arg: []const u8, name: []const u8) bool {
    return std.mem.eql(u8, arg, name) or (std.mem.startsWith(u8, arg, name) and arg.len > name.len and arg[name.len] == '=');
}

/// Whether `s` is one word of the query grammar, unquoted (engine/query_syntax's grammar): what a target pattern is written as.
fn isWord(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| {
        if (!std.ascii.isAlphanumeric(ch) and std.mem.indexOfScalar(u8, "*/@._:$#%-", ch) == null) return false;
    }
    return true;
}

/// Runs `cquery` with `argv`, the arguments after `cquery`.
pub fn run(io: Io, argv: []const []const u8) u8 {
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    return runIn(arena.allocator(), io, argv) catch |e| {
        say(io, &.{ "cannot evaluate the query: ", @errorName(e) });
        return exit_fail;
    };
}

pub const RunError = error{ OutOfMemory, WriteFailed };

fn say(io: Io, parts: []const []const u8) void {
    for (parts) |p| io.err.writeAll(p) catch return;
    io.err.writeAll("\n") catch return;
}

fn usage(io: Io, parts: []const []const u8) u8 {
    say(io, parts);
    io.err.writeAll(usage_text) catch {};
    return exit_usage;
}

const Args = struct {
    positional: []const []const u8,
    platform: ?[]const u8,
    universe: ?[]const u8,
    json: bool,
    attribute: bool,
};

/// The arguments, or the usage error's text.
fn parseArgs(a: Allocator, argv: []const []const u8) Allocator.Error!union(enum) { args: Args, usage: []const u8 } {
    var positional: std.ArrayList([]const u8) = .empty;
    var args: Args = .{ .positional = &.{}, .platform = null, .universe = null, .json = false, .attribute = false };
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (isFlag(arg, "--json")) {
            if (!std.mem.eql(u8, arg, "--json")) return .{ .usage = try std.fmt.allocPrint(a, "unknown flag {s}", .{arg}) };
            args.json = true;
            continue;
        }
        if (!takesValue(arg)) {
            if (std.mem.startsWith(u8, arg, "-")) return .{ .usage = try std.fmt.allocPrint(a, "unknown flag {s}", .{arg}) };
            try positional.append(a, arg);
            continue;
        }
        const value = if (std.mem.indexOfScalar(u8, arg, '=')) |eq| arg[eq + 1 ..] else blk: {
            i += 1;
            if (i == argv.len) return .{ .usage = try std.fmt.allocPrint(a, "no value for {s}", .{arg}) };
            break :blk argv[i];
        };
        if (isFlag(arg, "--target-platforms")) {
            if (args.platform != null) return .{ .usage = "--target-platforms given twice" };
            args.platform = value;
        } else if (isFlag(arg, "--target-universe")) {
            if (args.universe != null) return .{ .usage = "--target-universe given twice" };
            args.universe = value;
        } else args.attribute = true;
    }
    if (positional.items.len == 0) return .{ .usage = "give a query expression" };
    args.positional = positional.items;
    return .{ .args = args };
}

/// `run`, everything allocated from `a` (an arena the caller frees), the sessions of the packages from `io.gpa`.
pub fn runIn(a: Allocator, io: Io, argv: []const []const u8) RunError!u8 {
    const args = switch (try parseArgs(a, argv)) {
        .args => |x| x,
        .usage => |why| return usage(io, &.{why}),
    };
    if (args.attribute) {
        say(io, &.{"cquery: -a/--output-attribute with a query expression is not supported"});
        return exit_fail;
    }
    if (args.positional.len != 1) {
        say(io, &.{"cquery: more than one query argument (the multi-query `%s`) is not supported"});
        return exit_fail;
    }
    var tf: tree.Failure = .{};
    const text = io.tree.read(a, "RULES.toml", &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => {
            say(io, &.{ "cannot read RULES.toml: ", tf.message });
            return exit_fail;
        },
    };
    const rules = try a.create(rules_toml.Rules);
    var refusal: rules_toml.Refusal = .{};
    rules.* = rules_toml.load(a, "RULES.toml", text, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => {
            say(io, &.{refusal.message});
            return exit_fail;
        },
    };
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = labels.Resolver.init(a, rules, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => {
            say(io, &.{lf.message});
            return exit_fail;
        },
    };
    var g = Graph.init(a, .{ .gpa = io.gpa, .rules = rules, .resolver = resolver, .repository = io.tree, .natives = try buildFileNatives(a) });
    defer g.deinit();
    return evaluate(a, io, &g, args) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.WriteFailed => return error.WriteFailed,
        error.Refused => {
            say(io, &.{g.message});
            return exit_fail;
        },
    };
}

/// The globals of a build file and of the `.bzl` files it loads: engine/config's (which reads the configuration rules' providers), the types
/// `Select` and `ProviderCollection` (`type_globals`), and from engine/analysis's those neither has (`provider()` and `provider_field()`, the
/// builtin providers and the functions rules are written with). Each name is given once, so which value a name has does not hang on the
/// order the sort leaves two of one name in.
pub fn buildFileNatives(a: Allocator) Allocator.Error!rule.package.Natives {
    const base = try config.providers.natives(a);
    const more = try analysis.natives(a);
    var all: std.ArrayList(eval.value.Named) = try .initCapacity(a, base.globals.len + more.globals.len + type_globals.len);
    all.appendSliceAssumeCapacity(base.globals);
    for (type_globals) |g| all.appendAssumeCapacity(g);
    const held = all.items.len;
    for (more.globals) |g| {
        const known = for (all.items[0..held]) |b| {
            if (std.mem.eql(u8, b.name, g.name)) break true;
        } else false;
        if (!known) all.appendAssumeCapacity(g);
    }
    std.mem.sort(eval.value.Named, all.items, {}, struct {
        fn less(_: void, x: eval.value.Named, y: eval.value.Named) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    var n = base;
    n.globals = all.items;
    return n;
}

/// `Select` and `ProviderCollection`, names a `.bzl` file writes in a type annotation (`def f() -> Select:`): the type of the values whose
/// kind has that name (the `id` of its type is its index here). Called, each is refused.
const type_globals = [_]eval.value.Named{
    .{ .name = "ProviderCollection", .value = .{ .builtin = &b_collection } },
    .{ .name = "Select", .value = .{ .builtin = &b_select } },
};
const b_collection: eval.value.Builtin = .{ .name = "ProviderCollection", .call = callType, .as_type = &collection_type };
const b_select: eval.value.Builtin = .{ .name = "Select", .call = callType, .as_type = &select_type };
const collection_type: eval.types.Type = .{ .custom = &.{ .name = "ProviderCollection", .id = 0, .matches = isKind } };
const select_type: eval.types.Type = .{ .custom = &.{ .name = "Select", .id = 1, .matches = isKind } };

/// Whether `v` is a value of the kind named `type_globals[id]`.
fn isKind(id: u64, v: eval.value.Value) bool {
    return v == .host and std.mem.eql(u8, v.host.kind.name, type_globals[id].name);
}

fn callType(ev: *eval.interp.Eval, _: ?eval.value.Value, _: eval.value.Args) eval.interp.Error!eval.value.Value {
    return ev.fail("Operation `call` not supported on type `type`", &.{});
}

fn evaluate(a: Allocator, io: Io, g: *Graph, args: Args) (config.graph.Error || Writer.Error)!u8 {
    const expression = args.positional[0];
    var failure: query.Failure = .{};
    const literals = query_syntax.literals.extractTargetLiterals(a, expression, &failure) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => return failed(io, failure),
    };
    var patterns: std.ArrayList([]const u8) = .empty;
    if (args.universe) |u| {
        var it = std.mem.splitScalar(u8, u, ',');
        while (it.next()) |p| try patterns.append(a, p);
    } else {
        for (literals) |l| try patterns.append(a, l.text);
        if (literals.len == 0) try io.err.writeAll(no_literals_notice);
    }
    const flag = try platformFlag(g, args.platform);
    var targets = configured.Targets.init(g);
    var universe = universe_mod.Universe.init(a, g, &targets);
    var skipped: std.ArrayList(Skipped) = .empty;
    for (try load(a, io, g, patterns.items)) |n| {
        const cfg = try a.create(config.Configuration);
        // The target of a configuration rule (a platform, a constraint) is configured `<unbound>`, whatever the platform
        // (app/buck2_configured/src/target_platform_resolution.rs at the commit engine/query/query.zig names, `RuleKind::Configuration`).
        cfg.* = if (n.rule.kind == .configuration) .{ .builtin = .unbound } else try config.platform.targetConfiguration(g, n, flag);
        const constructed = try config.modifier.targetConfiguration(g, n, cfg);
        // `buck2 cquery` leaves out an incompatible target, as engine/config's does.
        const c = try targets.requested(n, constructed, .pattern) orelse {
            try skipped.append(a, .{ .label = n.label, .text = try config.data.configured(n.label, constructed).text(a) });
            continue;
        };
        try universe.add(c, constructed);
    }
    for (g.soft_errors.items) |s| try io.err.print("Warning: soft error {s}: {s}\n", .{ config.modifier.unresolvable, s });
    try writeSkipped(io.err, skipped.items);

    const options: query.Options = .{ .view = universe.view(), .resolver = g.o.resolver, .environment = .cquery };
    const result = query.evaluate(a, expression, options, &failure) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => return failed(io, failure),
    };
    const format: query.output.Format = if (args.json) .json else .lines;
    // Neither format reads an attribute, which is where the writer refuses a query: what it fails with is one of the other two errors.
    query.output.write(a, io.out, result, .{ .format = format }, g.o.resolver, &failure) catch |e| return @errorCast(e);
    try io.out.flush();
    return exit_ok;
}

/// The failure of a query: its chain, one message to a line.
fn failed(io: Io, failure: query.Failure) u8 {
    for (failure.chain) |m| say(io, &.{m});
    return exit_fail;
}

/// The platform `--target-platforms` names: one of RULES.toml's by name, else a label.
fn platformFlag(g: *Graph, given: ?[]const u8) config.graph.Error!?labels.Label {
    const text = given orelse return null;
    if (try config.platform.named(g, text)) |l| return l;
    return try parseLabel(g, text);
}

fn parseLabel(g: *Graph, text: []const u8) config.graph.Error!labels.Label {
    var lf: labels.Failure = .{};
    return g.o.resolver.label(g.a, text, .relative, .{ .cell = g.o.resolver.root }, &lf) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidLabel => g.refuse("--target-platforms `{s}`: {s}", &.{ text, lf.message }),
    };
}

/// An incompatible target: its label, and its configured label's text.
const Skipped = struct { label: labels.Label, text: []const u8 };

fn skippedLess(_: void, x: Skipped, y: Skipped) bool {
    const cell = std.mem.order(u8, x.label.cell, y.label.cell);
    const package = std.mem.order(u8, x.label.package, y.label.package);
    const name = std.mem.order(u8, x.label.name, y.label.name);
    return (cell.differ() orelse package.differ() orelse name) == .lt;
}

/// Buck2's `skipping_message_for_multiple` (app/buck2_core/src/configuration/compatibility.rs): the count, then each label sorted, or
/// with ten or more the first three, `  ...` and the last three.
fn writeSkipped(w: *Writer, skipped: []Skipped) Writer.Error!void {
    if (skipped.len == 0) return;
    std.mem.sort(Skipped, skipped, {}, skippedLess);
    try w.print("Skipped {d} incompatible targets:\n", .{skipped.len});
    if (skipped.len < 10) {
        for (skipped) |s| try w.print("  {s}\n", .{s.text});
        return;
    }
    for (skipped[0..3]) |s| try w.print("  {s}\n", .{s.text});
    try w.writeAll("  ...\n");
    for (skipped[skipped.len - 3 ..]) |s| try w.print("  {s}\n", .{s.text});
}

/// The targets of `patterns`, each once, in the order they are named: a target, the targets of a package, the targets of the packages
/// below a directory.
fn load(a: Allocator, io: Io, g: *Graph, patterns: []const []const u8) config.graph.Error![]const *const rule.Node {
    var nodes: std.ArrayList(*const rule.Node) = .empty;
    // The directories of the repository that hold a build file, walked once, for the recursive patterns.
    var dirs: ?[]const []const u8 = null;
    for (patterns) |p| {
        var lf: labels.Failure = .{};
        const pattern = g.o.resolver.pattern(a, p, .relative, .{ .cell = g.o.resolver.root }, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return g.refuse("Error parsing target pattern `{s}`: {s}", &.{ p, lf.message }),
        };
        switch (pattern) {
            .target => |l| try addNode(a, &nodes, try g.node(l)),
            .package => |cp| for ((try g.package(cp)).nodes) |*n| try addNode(a, &nodes, n),
            .recursive => |cp| {
                if (try notADirectory(a, io.tree, g, cp)) |why| return g.refuse("Error parsing target pattern `{s}`: {s}", &.{ p, why });
                if (dirs == null) {
                    var walked: std.ArrayList([]const u8) = .empty;
                    var wf: tree.Failure = .{};
                    walk(a, io.tree, g.o.resolver, @tagName(g.o.rules.build_file_name), "", &walked, &wf) catch |e| switch (e) {
                        error.OutOfMemory => return error.OutOfMemory,
                        error.TreeFailed => return g.refuse("cannot list `{s}`: {s}", &.{ wf.input, wf.message }),
                    };
                    dirs = walked.items;
                }
                for (try g.o.resolver.packagesUnder(a, cp, dirs.?)) |under| {
                    for ((try g.package(under)).nodes) |*n| try addNode(a, &nodes, n);
                }
            },
        }
    }
    return nodes.items;
}

fn addNode(a: Allocator, nodes: *std.ArrayList(*const rule.Node), n: *const rule.Node) Allocator.Error!void {
    for (nodes.items) |x| {
        if (x == n) return;
    }
    try nodes.append(a, n);
}

/// Why the directory of the recursive pattern `cp` cannot be walked, in Buck2's text (`ReadDirError`), or null when it is a directory.
pub fn notADirectory(a: Allocator, t: tree.Tree, g: *Graph, cp: labels.CellPath) config.graph.Error!?[]const u8 {
    var lf: labels.Failure = .{};
    // The pattern was resolved by the graph's resolver, so its cell is one of the resolver's: the one error left is running out of memory.
    const path = g.o.resolver.projectPath(a, cp, &lf) catch return error.OutOfMemory;
    var tf: tree.Failure = .{};
    const st = t.stat(a, path, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return try std.fmt.allocPrint(a, "Directory `{s}//{s}` does not exist", .{ cp.cell, cp.path }),
    };
    if (st.kind == .directory) return null;
    return try std.fmt.allocPrint(a, "Path `{s}//{s}` is `{s}`, not a directory", .{ cp.cell, cp.path, @tagName(st.kind) });
}

/// Appends `dir` (relative to the root of the repository) to `dirs` when it holds a build file, then walks each directory below it that
/// RULES.toml does not ignore.
pub fn walk(a: Allocator, t: tree.Tree, resolver: *const labels.Resolver, build_file: []const u8, dir: []const u8, dirs: *std.ArrayList([]const u8), failure: *tree.Failure) tree.Error!void {
    const entries = try t.list(a, dir, failure);
    for (entries) |e| {
        if (e.kind == .file and std.mem.eql(u8, e.name, build_file)) try dirs.append(a, dir);
    }
    for (entries) |e| {
        if (e.kind != .directory) continue;
        const sub = try tree.join(a, dir, e.name);
        if (resolver.ignored(sub) != null) continue;
        try walk(a, t, resolver, build_file, sub, dirs, failure);
    }
}
