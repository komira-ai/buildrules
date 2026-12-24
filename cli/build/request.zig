//! The command line read against RULES.toml: each pattern and `--platform` resolved to the cells RULES.toml declares (as Buck2's command
//! line reads a label: relative to the root of the root cell), and each `--config KEY=VALUE` held to the keys RULES.toml declares and read
//! as its key's type. What comes out is the runner's request and the patterns to hand it.

const std = @import("std");
const runner = @import("runner");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const args = @import("args.zig");
const Allocator = std.mem.Allocator;

pub const Resolved = struct {
    request: runner.Request,
    /// One per pattern of the command line, in its order.
    patterns: []const labels.Pattern,
};

/// Why the command line was refused against RULES.toml: `usage` for a `--config` RULES.toml does not take (exit 2), otherwise a
/// RULES.toml, a pattern or a label refused (exit 1).
pub const Fault = struct { usage: bool = false, message: []const u8 = "" };

pub const Error = error{ OutOfMemory, Refused };

/// Resolves `parsed` against the RULES.toml whose text is `rules_text`. A refusal is `error.Refused` with `fault` set, made in `a`.
pub fn resolve(a: Allocator, parsed: *const args.Args, rules_text: []const u8, fault: *Fault) Error!Resolved {
    var refusal: rules_toml.Refusal = .{};
    const rules = try a.create(rules_toml.Rules);
    rules.* = rules_toml.load(a, "RULES.toml", rules_text, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => return refuse(a, fault, false, "{s}", .{refusal.message}),
    };
    var lf: labels.Failure = .{};
    const resolver = labels.Resolver.init(a, rules, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return refuse(a, fault, false, "{s}", .{lf.message}),
    };
    const root: labels.cells.Context = .{ .cell = resolver.root };

    const settings = try a.alloc(runner.Setting, parsed.config.len);
    for (parsed.config, settings, 0..) |c, *s, i| {
        for (parsed.config[0..i]) |before| {
            if (std.mem.eql(u8, before.key, c.key)) return refuse(a, fault, true, "--config {s} given twice", .{c.key});
        }
        const key = declared(rules, c.key) orelse return refuse(a, fault, true, "--config {s}: RULES.toml declares no config key {s}; it declares {s}", .{ c.key, c.key, try known(a, rules) });
        s.* = .{ .key = key.name, .value = typed(a, key, c.value) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.WrongType => return refuse(a, fault, true, "--config {s}={s}: {s} is a{s} {s} in RULES.toml", .{ c.key, c.value, c.key, if (key.type == .int) "n" else "", @tagName(key.type) }),
        } };
    }

    var platform: ?labels.Label = null;
    if (parsed.platform) |text| {
        platform = resolver.label(a, text, .relative, root, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return refuse(a, fault, false, "--platform {s}: {s}", .{ text, lf.message }),
        };
    }

    const patterns = try a.alloc(labels.Pattern, parsed.patterns.len);
    for (parsed.patterns, patterns) |text, *p| {
        p.* = resolver.pattern(a, text, .relative, root, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return refuse(a, fault, false, "Error parsing target pattern `{s}`: {s}", .{ text, lf.message }),
        };
        if (parsed.verb == .run and p.* != .target) return refuse(a, fault, false, "run builds and runs one target, and {s} is a pattern of many", .{text});
    }

    return .{
        .request = .{ .verb = parsed.verb, .patterns = patterns, .jobs = parsed.jobs orelse 1, .store = parsed.store, .platform = platform, .config = settings, .tree = parsed.tree, .keep_going = parsed.keep_going },
        .patterns = patterns,
    };
}

fn declared(rules: *const rules_toml.Rules, key: []const u8) ?*const rules_toml.ConfigKey {
    for (rules.config) |*c| if (std.mem.eql(u8, c.name, key)) return c;
    return null;
}

/// The keys RULES.toml declares, `a, b and c` in its (sorted) order, or `none`.
fn known(a: Allocator, rules: *const rules_toml.Rules) Allocator.Error![]const u8 {
    if (rules.config.len == 0) return "none";
    var parts: std.ArrayList(u8) = .empty;
    for (rules.config, 0..) |c, i| {
        const sep = if (i == 0) "" else if (i + 1 == rules.config.len) " and " else ", ";
        try parts.appendSlice(a, sep);
        try parts.appendSlice(a, c.name);
    }
    return parts.items;
}

/// `text` read as the type `key` declares: a string as it is, an int in decimal, a bool `true` or `false`, a list its items between
/// commas (the empty text the empty list).
fn typed(a: Allocator, key: *const rules_toml.ConfigKey, text: []const u8) error{ OutOfMemory, WrongType }!rules_toml.ConfigValue {
    return switch (key.type) {
        .string => .{ .string = text },
        .int => .{ .int = std.fmt.parseInt(i64, text, 10) catch return error.WrongType },
        .bool => .{ .bool = if (std.mem.eql(u8, text, "true")) true else if (std.mem.eql(u8, text, "false")) false else return error.WrongType },
        .list => .{ .list = if (text.len == 0) &.{} else blk: {
            var items: std.ArrayList([]const u8) = .empty;
            var it = std.mem.splitScalar(u8, text, ',');
            while (it.next()) |item| try items.append(a, item);
            break :blk items.items;
        } },
    };
}

fn refuse(a: Allocator, fault: *Fault, usage: bool, comptime fmt: []const u8, values: anytype) Error {
    fault.usage = usage;
    fault.message = std.fmt.allocPrint(a, fmt, values) catch return error.OutOfMemory;
    return error.Refused;
}
