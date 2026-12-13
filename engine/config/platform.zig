//! The platform a target is configured for, and the execution platforms of a repository.
//!
//! **The target platform** (Buck2's `get_default_platform` and `target_platform_detector`, with RULES.toml's detectors in place of
//! `[parser] target_platform_detector_spec`), the first that applies:
//!
//! 1. the platform the command line names (`--target-platforms`), for every target;
//! 2. the target's `default_target_platform`;
//! 3. the platform of the first `[[platform_detectors]]` entry of RULES.toml whose `path` is the package's directory or a directory above
//!    it (`.` is every package);
//! 4. none: `<unspecified>`, Buck2's built-in configuration.
//!
//! A platform is configured from its `PlatformInfo` (rules.zig): its label and its constraints. When that label is not the platform
//! target's own (a `configuration_alias` gives its `actual`'s), the platform it names must give the same configuration, else
//! ``Platform target `<target>` evaluation returned `ProviderInfo` label `<label>` which resolved to an unequal configuration``, as Buck2
//! checks. The label must be one Buck2 accepts for a configuration (data.zig, `check`).
//!
//! **The execution platforms** are those RULES.toml's `execution_platforms` names, in its order, each its `[platforms]` target's
//! configuration. A target runs on the first whose configuration each of its `exec_compatible_with` keys (a `constraint_value` or a
//! `config_setting`) matches, as a select key matches one: its constraints and its config values; with none, ``No compatible execution
//! platform for `<target>`.``.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const attrs = @import("attrs");
const rule = @import("rule");
const data = @import("data.zig");
const rules = @import("rules.zig");
const graph = @import("graph.zig");
const resolve = @import("resolve.zig");
const Graph = graph.Graph;
const Error = graph.Error;

/// The configuration of the platform target `l`.
pub fn configurationOf(g: *Graph, l: labels.Label) Error!data.Configuration {
    const p = try rules.platformOf(g, l);
    const own = try l.text(g.a);
    if (std.mem.eql(u8, p.label, own)) return p.configuration;
    var lf: labels.Failure = .{};
    const target = g.o.resolver.label(g.a, p.label, .absolute, .{ .cell = g.o.resolver.root }, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return unequal(g, own, p.label),
    };
    const other = rules.platformOf(g, target) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return unequal(g, own, p.label),
    };
    if (!other.configuration.eql(p.configuration)) return unequal(g, own, p.label);
    return p.configuration;
}

fn unequal(g: *Graph, target: []const u8, label: []const u8) Error {
    return g.refuse("Platform target `{s}` evaluation returned `ProviderInfo` label `{s}` which resolved to an unequal configuration", &.{ target, label });
}

/// The platform target the target `n` is configured for (the file comment's order), or null for `<unspecified>`; `flag` is the
/// command line's.
pub fn platformFor(g: *Graph, n: *const rule.Node, flag: ?labels.Label) Error!?labels.Label {
    if (flag) |f| return f;
    // `attrs.option(attrs.label())`, not configurable: a label or None.
    const given = n.get("default_target_platform").?;
    if (given == .label) return given.label.label;
    var lf: labels.Failure = .{};
    // The cell of a target's label is one of the resolver's, which has a path: the one error left is running out of memory.
    const dir = g.o.resolver.projectPath(g.a, n.label.packagePath(), &lf) catch return error.OutOfMemory;
    for (g.o.rules.platform_detectors) |d| {
        if (!std.mem.eql(u8, d.path, ".") and !labels.pathStartsWith(dir, d.path)) continue;
        return try named(g, d.platform);
    }
    return null;
}

/// The target of the platform RULES.toml names `name` in `[platforms]`, or null when it names none.
pub fn named(g: *Graph, name: []const u8) Error!?labels.Label {
    for (g.o.rules.platforms) |p| {
        if (!std.mem.eql(u8, p.name, name)) continue;
        var lf: labels.Failure = .{};
        return g.o.resolver.label(g.a, p.target, .absolute, .{ .cell = g.o.resolver.root }, &lf) catch |e| switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.InvalidLabel => g.refuse("RULES.toml: the platform `{s}`: {s}", &.{ name, lf.message }),
        };
    }
    return null;
}

/// The configuration the target `n` is configured in: its platform's (`platformFor`), or `<unspecified>`.
pub fn targetConfiguration(g: *Graph, n: *const rule.Node, flag: ?labels.Label) Error!data.Configuration {
    const p = try platformFor(g, n, flag) orelse return .{ .builtin = .unspecified };
    return configurationOf(g, p);
}

/// An execution platform of RULES.toml: its name, its target and its configuration.
pub const Execution = struct {
    name: []const u8,
    target: labels.Label,
    configuration: data.Configuration,
};

/// The execution platforms RULES.toml names, in its order.
pub fn executionPlatforms(g: *Graph) Error![]const Execution {
    const out = try g.a.alloc(Execution, g.o.rules.execution_platforms.len);
    for (g.o.rules.execution_platforms, out) |name, *o| {
        // RULES.toml refuses an execution platform its [platforms] does not name.
        const target = (try named(g, name)).?;
        o.* = .{ .name = name, .target = target, .configuration = try configurationOf(g, target) };
    }
    return out;
}

/// The first execution platform each key of `exec_compatible_with` matches (as a select key matches a configuration: its constraints,
/// and the config values it requires).
pub fn executionFor(g: *Graph, target: []const u8, exec_compatible_with: []const labels.Label) Error!Execution {
    const keys = try g.a.alloc(rules.Setting, exec_compatible_with.len);
    for (keys, exec_compatible_with) |*s, k| s.* = try rules.keyOf(g, k);
    platforms: for (try executionPlatforms(g)) |e| {
        for (keys) |s| if (!try resolve.matches(g, &e.configuration, s)) continue :platforms;
        return e;
    }
    return g.refuse("No compatible execution platform for `{s}`.", &.{target});
}
