//! `cquery PATTERN... [--target-platforms PLATFORM] [-a ATTR]...` over a tree: each target of the patterns configured (resolve.zig) for
//! its platform (platform.zig) and printed as `buck2 cquery` prints it. No daemon and no network: RULES.toml and the build files are read
//! from the tree, the build files with engine/select's globals and the providers of providers.zig.
//!
//! - A pattern is a target (`//pkg:name`, `pkg:name`, `cell//pkg:name`) or every target of a package (`//pkg:`), read relative to the
//!   root cell's root as Buck2's command line reads one; a recursive pattern (`//pkg/...`) is refused, as the command walks no directory.
//! - `--target-platforms PLATFORM` (or `--target-platforms=PLATFORM`): a platform's name in RULES.toml's `[platforms]`, or its label;
//!   every target is configured for it.
//! - `-a ATTR`, `--output-attribute ATTR` (or `=ATTR`): print the attributes whose name holds ATTR (Buck2 reads ATTR as a regular
//!   expression, unanchored; this command takes one with no special character of a regular expression and refuses another).
//!
//! Without `-a`, each configured target is one line, `cell//pkg:name (cfg)`. With it, one JSON object as serde_json's pretty printer
//! writes it: each configured target's label a key, and its value an object of the attributes asked for, by name, each the configured
//! value as engine/select's json.zig writes one. The targets are sorted by their configured label's text, each once.
//!
//! When the root package file sets a configuration constructor, each target's configuration is the one it gives (modifier.zig); each
//! soft error of a modifier that does not fit the grammar is a line of the error stream, ``Warning: soft error
//! cfg_modifier_unresolvable: <message>``, and leaves the exit code as it is.
//!
//! Each target is configured with its dependencies (configured.zig): a dependency is printed as its configured label, and a toolchain
//! target with its execution configuration too, `cell//pkg:name (cfg) (exec cfg)`. A target incompatible with its configuration by its
//! own cause (it took a `select_incompatible`, or its `target_compatible_with` or `compatible_with` does not match) is left out, whether a
//! pattern or its own label gave it, as `buck2 cquery` leaves it out, and the error stream says so: `Skipped 1 incompatible targets:` and
//! a line `  <configured label>` each, as Buck2 says it. A target incompatible because of a dependency is refused (configured.zig).
//!
//! A target whose rule's incoming transition moves it to another configuration is a forward node in the configuration asked for
//! (configured.zig): both it and the target in the configuration the transition gave are printed, and the forward node has the
//! attribute `actual`, the configured label of the other, besides the other's attributes.
//!
//! `ctargets PATTERN... [--target-platforms PLATFORM]` (`runCtargets`) is `buck2 ctargets` in its text form: the targets of the patterns
//! configured as `cquery` configures them, each one line, its configured label. It differs from `cquery` where Buck2's differs: a forward
//! node is not printed, only the target in the configuration its incoming transition gave (Buck2's `unwrap_forward`), and the lines are in
//! the order of the targets before they are configured, as Buck2 loads them: by cell, then package path, then name, each compared byte
//! for byte (not by the configured label's text), each configured target once. It takes no `-a`: Buck2's `ctargets --output-attribute`
//! prints a JSON list, a form this command does not have.
//!
//! Exit codes: 0 printed; 1 refused (the reason on the error stream); 2 usage.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const select = @import("select");
const attrs = @import("attrs");
const data = @import("data.zig");
const providers = @import("providers.zig");
const graph = @import("graph.zig");
const modifier = @import("modifier.zig");
const platform = @import("platform.zig");
const configured = @import("configured.zig");
const Graph = graph.Graph;

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

pub const usage_text =
    \\usage: cquery PATTERN... [--target-platforms PLATFORM] [-a ATTR]...
    \\
;

pub const ctargets_usage_text =
    \\usage: ctargets PATTERN... [--target-platforms PLATFORM]
    \\
;

/// The two commands of this file: they read the same arguments (but `-a`) and configure the targets alike.
pub const Command = enum {
    cquery,
    ctargets,

    fn usageText(c: Command) []const u8 {
        return switch (c) {
            .cquery => usage_text,
            .ctargets => ctargets_usage_text,
        };
    }
};

pub const Io = struct {
    gpa: Allocator,
    out: *Writer,
    err: *Writer,
    /// The repository: RULES.toml at its root.
    tree: tree.Tree,
};

/// Runs `cquery` with `argv`, the arguments after `cquery`.
pub fn run(io: Io, argv: []const []const u8) u8 {
    return runCommand(io, .cquery, argv);
}

/// Runs `ctargets` with `argv`, the arguments after `ctargets`.
pub fn runCtargets(io: Io, argv: []const []const u8) u8 {
    return runCommand(io, .ctargets, argv);
}

fn runCommand(io: Io, command: Command, argv: []const []const u8) u8 {
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    return runCommandIn(arena.allocator(), io, command, argv) catch |e| {
        say(io, &.{ "cannot configure the targets: ", @errorName(e) });
        return exit_fail;
    };
}

fn say(io: Io, parts: []const []const u8) void {
    for (parts) |p| io.err.writeAll(p) catch return;
    io.err.writeAll("\n") catch return;
}

fn usage(io: Io, command: Command, parts: []const []const u8) u8 {
    say(io, parts);
    io.err.writeAll(command.usageText()) catch {};
    return exit_usage;
}

pub const RunError = error{ OutOfMemory, WriteFailed };

const Args = struct {
    patterns: []const []const u8,
    platform: ?[]const u8,
    attributes: []const []const u8,
};

/// The arguments, or the usage error's text.
fn parseArgs(a: Allocator, command: Command, argv: []const []const u8) Allocator.Error!union(enum) { args: Args, usage: []const u8 } {
    var patterns: std.ArrayList([]const u8) = .empty;
    var attributes: std.ArrayList([]const u8) = .empty;
    var plat: ?[]const u8 = null;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        const attribute = command == .cquery and (isFlag(arg, "-a") or isFlag(arg, "--output-attribute"));
        const flag: enum { platform, attribute, none } = if (isFlag(arg, "--target-platforms")) .platform else if (attribute) .attribute else .none;
        if (flag == .none) {
            if (std.mem.startsWith(u8, arg, "-")) return .{ .usage = try std.fmt.allocPrint(a, "unknown flag {s}", .{arg}) };
            try patterns.append(a, arg);
            continue;
        }
        const value = if (std.mem.indexOfScalar(u8, arg, '=')) |eq| arg[eq + 1 ..] else blk: {
            i += 1;
            if (i == argv.len) return .{ .usage = try std.fmt.allocPrint(a, "no value for {s}", .{arg}) };
            break :blk argv[i];
        };
        if (flag == .platform) {
            if (plat != null) return .{ .usage = "--target-platforms given twice" };
            plat = value;
        } else {
            if (std.mem.indexOfAny(u8, value, ".^$*+?()[]{}|\\") != null) return .{ .usage = try std.fmt.allocPrint(a, "-a {s}: only an attribute name, with no special character of a regular expression, is taken", .{value}) };
            try attributes.append(a, value);
        }
    }
    if (patterns.items.len == 0) return .{ .usage = "give at least one PATTERN" };
    return .{ .args = .{ .patterns = patterns.items, .platform = plat, .attributes = attributes.items } };
}

/// Whether `arg` is the flag `name`, alone or as `name=value`.
fn isFlag(arg: []const u8, name: []const u8) bool {
    return std.mem.eql(u8, arg, name) or (std.mem.startsWith(u8, arg, name) and arg.len > name.len and arg[name.len] == '=');
}

/// `run`, everything allocated from `a` (an arena the caller frees), the sessions of the packages from `io.gpa`.
pub fn runIn(a: Allocator, io: Io, argv: []const []const u8) RunError!u8 {
    return runCommandIn(a, io, .cquery, argv);
}

/// `runCtargets`, allocated as `runIn` allocates.
pub fn runCtargetsIn(a: Allocator, io: Io, argv: []const []const u8) RunError!u8 {
    return runCommandIn(a, io, .ctargets, argv);
}

fn runCommandIn(a: Allocator, io: Io, command: Command, argv: []const []const u8) RunError!u8 {
    const args = switch (try parseArgs(a, command, argv)) {
        .args => |x| x,
        .usage => |why| return usage(io, command, &.{why}),
    };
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
    var g = Graph.init(a, .{ .gpa = io.gpa, .rules = rules, .resolver = resolver, .repository = io.tree, .natives = try providers.natives(a) });
    defer g.deinit();
    return configureAll(a, io, &g, command, args) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.WriteFailed => return error.WriteFailed,
        error.Refused => {
            say(io, &.{g.message});
            return exit_fail;
        },
    };
}

const Found = struct { text: []const u8, configured: *const configured.Node };

fn configureAll(a: Allocator, io: Io, g: *Graph, command: Command, args: Args) (graph.Error || Writer.Error)!u8 {
    const flag: ?labels.Label = if (args.platform) |p| (try platform.named(g, p)) orelse try parseLabel(g, p, "--target-platforms") else null;
    var nodes: std.ArrayList(*const rule.Node) = .empty;
    for (args.patterns) |p| {
        var lf: labels.Failure = .{};
        const pattern = g.o.resolver.pattern(a, p, .relative, .{ .cell = g.o.resolver.root }, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return g.refuse("Error parsing target pattern `{s}`: {s}", &.{ p, lf.message }),
        };
        switch (pattern) {
            .target => |l| try nodes.append(a, try g.node(l)),
            .package => |cp| for ((try g.package(cp)).nodes) |*n| try nodes.append(a, n),
            .recursive => return g.refuse("{s}: the recursive pattern `{s}` is not taken: give a target or a package", &.{ @tagName(command), p }),
        }
    }
    // Buck2's ctargets configures the targets in the order it loaded them: a map by package, each package's a map by name.
    if (command == .ctargets) std.mem.sort(*const rule.Node, nodes.items, {}, loadedLess);
    var targets = configured.Targets.init(g);
    var found: std.ArrayList(Found) = .empty;
    var skipped: std.ArrayList([]const u8) = .empty;
    for (nodes.items) |n| {
        const cfg = try a.create(data.Configuration);
        cfg.* = try platform.targetConfiguration(g, n, flag);
        const constructed = try modifier.targetConfiguration(g, n, cfg);
        // `buck2 cquery` leaves out an incompatible target it was given by name, as it does one of a pattern.
        const c = try targets.requested(n, constructed, .pattern) orelse {
            try skipped.append(a, try data.configured(n.label, constructed).text(a));
            continue;
        };
        switch (command) {
            .cquery => {
                try add(a, &found, c);
                // A forward node stands for the target in the configuration its incoming transition gave: both are printed, as Buck2's
                // cquery finds both in its universe.
                if (c.forward) |actual| try add(a, &found, actual);
            },
            // Buck2's ctargets prints the target a forward node stands for, not the node.
            .ctargets => try add(a, &found, c.forward orelse c),
        }
    }
    // Buck2's ctargets keeps the order it configured them in.
    if (command == .cquery) std.mem.sort(Found, found.items, {}, foundLess);
    for (g.soft_errors.items) |s| try io.err.print("Warning: soft error {s}: {s}\n", .{ modifier.unresolvable, s });
    if (skipped.items.len != 0) {
        try io.err.print("Skipped {d} incompatible targets:\n", .{skipped.items.len});
        for (skipped.items) |s| try io.err.print("  {s}\n", .{s});
    }
    if (args.attributes.len == 0) {
        for (found.items) |f| try io.out.print("{s}\n", .{f.text});
    } else {
        select.json.write(a, io.out, try object(a, found.items, args.attributes)) catch |e| switch (e) {
            error.NonStringKey => return g.refuse("{s}", &.{select.json.non_string_key}),
            else => |x| return x,
        };
        try io.out.writeAll("\n");
    }
    try io.out.flush();
    return exit_ok;
}

/// Adds `c` to `found` unless it is there.
fn add(a: Allocator, found: *std.ArrayList(Found), c: *const configured.Node) Allocator.Error!void {
    const t = try c.label.text(a);
    for (found.items) |f| {
        if (std.mem.eql(u8, f.text, t)) return;
    }
    try found.append(a, .{ .text = t, .configured = c });
}

fn parseLabel(g: *Graph, text: []const u8, what: []const u8) graph.Error!labels.Label {
    var lf: labels.Failure = .{};
    return g.o.resolver.label(g.a, text, .relative, .{ .cell = g.o.resolver.root }, &lf) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidLabel => g.refuse("{s} `{s}`: {s}", &.{ what, text, lf.message }),
    };
}

/// The order Buck2 loads the targets of patterns in: by cell, package path and name, each byte for byte.
fn loadedLess(_: void, x: *const rule.Node, y: *const rule.Node) bool {
    for ([_][2][]const u8{ .{ x.label.cell, y.label.cell }, .{ x.label.package, y.label.package }, .{ x.label.name, y.label.name } }) |p| {
        switch (std.mem.order(u8, p[0], p[1])) {
            .lt => return true,
            .gt => return false,
            .eq => {},
        }
    }
    return false;
}

fn foundLess(_: void, x: Found, y: Found) bool {
    return std.mem.lessThan(u8, x.text, y.text);
}

/// Whether `name` holds one of `wanted`.
fn holdsAny(name: []const u8, wanted: []const []const u8) bool {
    for (wanted) |x| if (std.mem.indexOf(u8, name, x) != null) return true;
    return false;
}

/// The JSON of `found` as one dict: each configured label a key, its value the dict of the attributes whose name holds one of `wanted`
/// (engine/select's json.zig writes a dict's entries sorted by key).
fn object(a: Allocator, found: []const Found, wanted: []const []const u8) Allocator.Error!attrs.NodeValue {
    const targets = try a.alloc(attrs.node_value.Entry, found.len);
    for (found, targets) |f, *t| {
        var picked: std.ArrayList(attrs.node_value.Entry) = .empty;
        for (f.configured.node.rule.spec, f.configured.values) |e, v| {
            if (holdsAny(e.name, wanted)) try picked.append(a, .{ .key = .{ .string = e.name }, .value = v });
        }
        // A forward node has the attribute `actual`: the configured label of the target it stands for.
        if (f.configured.forward) |actual| if (holdsAny("actual", wanted)) {
            try picked.append(a, .{ .key = .{ .string = "actual" }, .value = .{ .string = try actual.label.text(a) } });
        };
        t.* = .{ .key = .{ .string = f.text }, .value = .{ .dict = picked.items } };
    }
    return .{ .dict = targets };
}
