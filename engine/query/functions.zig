//! The functions of the query language, Buck2's uquery set (app/buck2_query/src/query/syntax/simple/functions at the commit query.zig
//! names), with their arguments in Buck2's order and Buck2's checks of them.
//!
//! - `allpaths(from, to[, expr])`, `somepath(from, to[, expr])`: every target on a path from `from` to `to`; one path.
//! - `attrfilter(attr, value, targets)`, `nattrfilter(attr, value, targets)`, `attrregexfilter(attr, regex, targets)`: the targets whose
//!   attribute `attr` holds the value (or a value the regex matches), or, for `nattrfilter`, does not. A list, dict, select or `+`
//!   matches when one of its values (or keys) does; `True` and `False` match as `True`/`true` and `False`/`false`, an integer as its
//!   decimal text. `attrfilter` and `attrregexfilter` read the special attributes (`buck.type`, `buck.deps`, ...) too.
//! - `buildfile(targets)`: the build file of each target's package. `inputs(targets)`: the files the targets read.
//! - `deps(targets[, depth[, expr]])`, `rdeps(universe, targets[, depth[, expr]])`: the dependencies, the reverse dependencies within
//!   the closure of `universe`; `depth` bounds the walk (None, or more than 1000000000, for none).
//! - `filter(regex, set)`: the targets whose label, or the files whose `cell//path`, the regex matches. `kind(regex, targets)`: the
//!   targets whose rule the regex matches.
//! - `owner(files)`: the targets whose inputs hold the files. `targets_in_buildfile(files)`: the targets of each build file. `testsof(
//!   targets)`: the targets the `tests` attribute of each names.
//! - `first_order_deps()`, `target_deps()`, `exec_deps()`, `configuration_deps()`, `toolchain_deps()`: in the expression of a traversal,
//!   the dependencies of the target it is evaluated for, of each kind.
//!
//! Refused by name: `labels`, which Buck2 does not implement either (`function `labels` is not implemented yet`), `allbuildfiles`
//! and `rbuildfiles`, which read the load graph of the build files, which a `GraphView` does not give, and `target_deps()`, `exec_deps()`
//! and `toolchain_deps()` for a target whose graph does not tell the kinds of its dependencies apart (`Node.dep_kinds`).

const std = @import("std");
const labels = @import("labels");
const graph = @import("graph.zig");
const syntax = @import("syntax.zig");
const eval = @import("eval.zig");
const regex = @import("regex.zig");
const traverse = @import("traverse.zig");
const Allocator = std.mem.Allocator;
const Node = graph.Node;
const Expr = syntax.Expr;
const Error = graph.Error;
const Evaluator = eval.Evaluator;
const TargetSet = eval.TargetSet;
const FileSet = eval.FileSet;
const Value = eval.Value;

pub const ArgType = enum {
    string,
    integer,
    targets,
    files,
    set,
    query,

    /// The type Buck2 names in its message about a None argument.
    fn text(t: ArgType) []const u8 {
        return switch (t) {
            .string => "*string*",
            .integer => "*integer*",
            .targets => "*target expression*",
            .files => "*file expression*",
            .set => "*target or file expression*",
            .query => "*query expression*",
        };
    }
};

pub const Arg = struct { name: []const u8, type: ArgType, optional: bool = false };

pub const Function = struct {
    name: []const u8,
    args: []const Arg,
    run: *const fn (e: *Evaluator, call: Call) Error!Value,
};

/// A call being evaluated: its expression and its arguments.
pub const Call = struct {
    x: *const Expr,
    args: []const Expr,
    def: *const Function,

    fn arg(c: Call, i: usize) ?*const Expr {
        if (i >= c.args.len or c.args[i].kind == .none) return null;
        return &c.args[i];
    }
};

const targets_arg: Arg = .{ .name = "targets", .type = .targets };
const depth_arg: Arg = .{ .name = "depth", .type = .integer, .optional = true };
const captured_arg: Arg = .{ .name = "captured_expr", .type = .query, .optional = true };
const attr_args = [_]Arg{ .{ .name = "attr", .type = .string }, .{ .name = "value", .type = .string }, targets_arg };
const paths_args = [_]Arg{ .{ .name = "from", .type = .targets }, .{ .name = "to", .type = .targets }, captured_arg };

/// Every function, by name.
pub const table = [_]Function{
    .{ .name = "allbuildfiles", .args = &.{.{ .name = "universe", .type = .targets }}, .run = loadGraph },
    .{ .name = "allpaths", .args = &paths_args, .run = allpaths },
    .{ .name = "attrfilter", .args = &attr_args, .run = attrfilter },
    .{ .name = "attrregexfilter", .args = &attr_args, .run = attrregexfilter },
    .{ .name = "buildfile", .args = &.{targets_arg}, .run = buildfile },
    .{ .name = "configuration_deps", .args = &.{}, .run = depsOfKind },
    .{ .name = "deps", .args = &.{ targets_arg, depth_arg, captured_arg }, .run = deps },
    .{ .name = "exec_deps", .args = &.{}, .run = depsOfKind },
    .{ .name = "filter", .args = &.{ .{ .name = "regex", .type = .string }, .{ .name = "set", .type = .set } }, .run = filter },
    .{ .name = "first_order_deps", .args = &.{}, .run = depsOfKind },
    .{ .name = "inputs", .args = &.{targets_arg}, .run = inputs },
    .{ .name = "kind", .args = &.{ .{ .name = "regex", .type = .string }, targets_arg }, .run = kind },
    .{ .name = "labels", .args = &.{ .{ .name = "attr", .type = .string }, targets_arg }, .run = unimplemented },
    .{ .name = "nattrfilter", .args = &attr_args, .run = nattrfilter },
    .{ .name = "owner", .args = &.{.{ .name = "files", .type = .files }}, .run = owner },
    .{ .name = "rbuildfiles", .args = &.{ .{ .name = "universe", .type = .files }, .{ .name = "argset", .type = .files } }, .run = loadGraph },
    .{ .name = "rdeps", .args = &.{ .{ .name = "universe", .type = .targets }, targets_arg, depth_arg, captured_arg }, .run = rdeps },
    .{ .name = "somepath", .args = &paths_args, .run = somepath },
    .{ .name = "target_deps", .args = &.{}, .run = depsOfKind },
    .{ .name = "targets_in_buildfile", .args = &.{.{ .name = "files", .type = .files }}, .run = targetsInBuildfile },
    .{ .name = "testsof", .args = &.{targets_arg}, .run = testsof },
    .{ .name = "toolchain_deps", .args = &.{}, .run = depsOfKind },
};

pub fn find(name: []const u8) ?*const Function {
    for (&table) |*f| {
        if (std.mem.eql(u8, f.name, name)) return f;
    }
    return null;
}

/// Evaluates the call `f` at `x`. As in Buck2, every argument is evaluated in order before the function's own work, and an argument is
/// checked (missing, or None where one is required) when its turn comes, after the errors of the arguments before it.
pub fn call(e: *Evaluator, x: *const Expr, f: Expr.Function) Error!Value {
    const def = find(f.name).?;
    return def.run(e, .{ .x = x, .args = f.args, .def = def });
}

/// The required argument `i`: Buck2's `eval_arg` refuses it when it is missing (too few args, `min` being `i + 1`) or None.
fn need(e: *Evaluator, c: Call, i: usize) Error!*const Expr {
    const d = c.def.args[i];
    if (i >= c.args.len) {
        const min = try std.fmt.allocPrint(e.a, "{d}", .{i + 1});
        const got = try std.fmt.allocPrint(e.a, "{d}", .{c.args.len});
        return e.fail(.arguments, &.{ "too few args. function `", c.def.name, "` requires at least ", min, " args, got ", got, ". Missing at least arg `", d.name, "`." });
    }
    const x = &c.args[i];
    if (x.kind != .none) return x;
    const index = try std.fmt.allocPrint(e.a, "{d}", .{i});
    return e.fail(.arguments, &.{ "None is not a valid value for function `", c.def.name, "` argument [", index, "] `", d.name, ": ", d.type.text(), "`" });
}

fn targetsAt(e: *Evaluator, c: Call, i: usize) Error!TargetSet {
    const x = try need(e, c, i);
    return e.toTargets(x, try e.eval(x), "target_set");
}

fn filesAt(e: *Evaluator, c: Call, i: usize) Error!FileSet {
    const x = try need(e, c, i);
    return e.toFiles(x, try e.eval(x));
}

fn stringAt(e: *Evaluator, c: Call, i: usize) Error![]const u8 {
    const x = try need(e, c, i);
    const v = try e.eval(x);
    if (v == .string) return v.string;
    return e.invalidType(x, "string", v);
}

/// The depth argument `i`: null (unbounded) when absent, None or above 1000000000, as Buck2 reads it.
fn depthAt(e: *Evaluator, c: Call, i: usize) Error!?u32 {
    const x = c.arg(i) orelse return null;
    const v = try e.eval(x);
    if (v != .integer) return e.invalidType(x, "uint", v);
    const n = std.math.cast(u32, v.integer) orelse std.math.maxInt(u32);
    return if (n <= 1_000_000_000) n else null;
}

/// The regular expression `pattern`, compiled in the function's own work, after its arguments.
fn compile(e: *Evaluator, pattern: []const u8) Error!regex.Regex {
    var why: []const u8 = "";
    return regex.compile(e.a, pattern, &why) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidRegex => e.failEnv(.regex, &.{try std.mem.concat(e.a, u8, &.{ "regex parse error in `", pattern, "`: ", why })}),
    };
}

/// Whether `re` matches `text`; a text it cannot judge as Rust does is refused.
fn matches(e: *Evaluator, re: regex.Regex, text: []const u8) Error!bool {
    return re.isMatch(e.a, text) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.UnicodeText => e.failEnv(.regex, &.{try std.mem.concat(e.a, u8, &.{
            "the regex uses a class or flag that follows Unicode's tables, and the text `", text, "` is not ASCII",
        })}),
    };
}

fn edgesAt(e: *Evaluator, c: Call, i: usize) traverse.Edges {
    return .{ .e = e, .filter = c.arg(i) };
}

fn deps(e: *Evaluator, c: Call) Error!Value {
    const roots = try targetsAt(e, c, 0);
    const depth = try depthAt(e, c, 1);
    return .{ .targets = try traverse.deps(edgesAt(e, c, 2), roots, depth) };
}

fn rdeps(e: *Evaluator, c: Call) Error!Value {
    const universe = try targetsAt(e, c, 0);
    const from = try targetsAt(e, c, 1);
    const depth = try depthAt(e, c, 2);
    return .{ .targets = try traverse.rdeps(edgesAt(e, c, 3), universe, from, depth) };
}

fn allpaths(e: *Evaluator, c: Call) Error!Value {
    const from = try targetsAt(e, c, 0);
    const to = try targetsAt(e, c, 1);
    return .{ .targets = try traverse.rdeps(edgesAt(e, c, 2), from, to, null) };
}

fn somepath(e: *Evaluator, c: Call) Error!Value {
    const from = try targetsAt(e, c, 0);
    const to = try targetsAt(e, c, 1);
    return .{ .targets = try traverse.somepath(edgesAt(e, c, 2), from, to) };
}

/// The functions that read the target a traversal's expression is evaluated for.
fn depsOfKind(e: *Evaluator, c: Call) Error!Value {
    const name = c.def.name;
    const n = e.filter_node orelse {
        // Buck2 names `configuration_deps` for `toolchain_deps` here.
        const shown = if (std.mem.eql(u8, name, "toolchain_deps")) "configuration_deps" else name;
        return e.fail(.unsupported, &.{ "query function ", shown, " not available in this context" });
    };
    const by_kind = std.mem.eql(u8, name, "target_deps") or std.mem.eql(u8, name, "exec_deps") or std.mem.eql(u8, name, "toolchain_deps");
    if (by_kind and !n.dep_kinds) {
        const l = try n.label.text(e.a);
        return e.fail(.unsupported, &.{ "query function ", name, " needs the kinds of the dependencies of ", l, ", which this graph does not hold" });
    }
    const list = if (std.mem.eql(u8, name, "first_order_deps"))
        n.deps
    else if (std.mem.eql(u8, name, "target_deps"))
        n.target_deps
    else if (std.mem.eql(u8, name, "exec_deps"))
        n.exec_deps
    else if (std.mem.eql(u8, name, "toolchain_deps"))
        n.toolchain_deps
    else
        n.configuration_deps;
    var out: TargetSet = .{};
    for (list) |l| try out.add(e.a, try e.node(l));
    return .{ .targets = out };
}

fn kind(e: *Evaluator, c: Call) Error!Value {
    const pattern = try stringAt(e, c, 0);
    const set = try targetsAt(e, c, 1);
    const re = try compile(e, pattern);
    var out: TargetSet = .{};
    for (set.nodes()) |n| {
        if (try matches(e, re, n.rule_type)) try out.add(e.a, n);
    }
    return .{ .targets = out };
}

fn filter(e: *Evaluator, c: Call) Error!Value {
    const pattern = try stringAt(e, c, 0);
    const x = try need(e, c, 1);
    const v = try e.eval(x);
    // The set is read as targets or files as it is evaluated, before the regex is compiled.
    const targets: ?TargetSet = switch (v) {
        .files => null,
        .targets, .string => try e.toTargets(x, v, "target_set"),
        else => return e.invalidType(x, "file or target set", v),
    };
    const re = try compile(e, pattern);
    const set = targets orelse {
        var out: FileSet = .{};
        for (v.files.paths()) |p| {
            if (try matches(e, re, try p.text(e.a))) try out.add(e.a, p);
        }
        return .{ .files = out };
    };
    var out: TargetSet = .{};
    for (set.nodes()) |n| {
        if (try matches(e, re, try n.label.text(e.a))) try out.add(e.a, n);
    }
    return .{ .targets = out };
}

/// What an attribute filter asks of a string: equal to `value`, or matched by `re`.
const Matcher = struct {
    e: *Evaluator,
    value: []const u8 = "",
    re: ?regex.Regex = null,

    fn string(m: Matcher, s: []const u8) Error!bool {
        const re = m.re orelse return std.mem.eql(u8, s, m.value);
        return matches(m.e, re, s);
    }

    /// Buck2's `any_matches` of an attribute value.
    fn any(m: Matcher, v: graph.Value) Error!bool {
        switch (v) {
            .none, .select_fail, .select_incompatible => return false,
            .bool => |b| return try m.string(if (b) "True" else "False") or try m.string(if (b) "true" else "false"),
            .int => |n| return m.string(try std.fmt.allocPrint(m.e.a, "{d}", .{n})),
            .string, .text => |s| return m.string(s),
            .list, .tuple, .concat => |items| {
                for (items) |item| {
                    if (try m.any(item)) return true;
                }
                return false;
            },
            .dict => |entries| {
                for (entries) |entry| {
                    if (try m.any(entry.key) or try m.any(entry.value)) return true;
                }
                return false;
            },
            .select => |s| {
                for (s.entries) |entry| {
                    if (try m.any(entry.value)) return true;
                }
                const d = s.default orelse return false;
                return m.any(d.*);
            },
        }
    }
};

/// The attribute `name` of `n`, or with `special` its special attribute of that name; null when it has neither.
fn attrValue(e: *Evaluator, n: *const Node, name: []const u8, special: bool) Error!?graph.Value {
    if (n.attr(name)) |v| return v;
    if (!special) return null;
    return graph.specialAttr(e.a, n, name);
}

/// The attribute filters: `attr`, then `value` (a regex when `regex`), then the targets, then the filter itself.
fn attrFilter(e: *Evaluator, c: Call, regex_value: bool, special: bool, keep: bool) Error!Value {
    const name = try stringAt(e, c, 0);
    const value = try stringAt(e, c, 1);
    const set = try targetsAt(e, c, 2);
    const m: Matcher = if (regex_value) .{ .e = e, .re = try compile(e, value) } else .{ .e = e, .value = value };
    var out: TargetSet = .{};
    for (set.nodes()) |n| {
        const v = try attrValue(e, n, name, special) orelse continue;
        if (try m.any(v) == keep) try out.add(e.a, n);
    }
    return .{ .targets = out };
}

fn attrfilter(e: *Evaluator, c: Call) Error!Value {
    return attrFilter(e, c, false, true, true);
}

fn nattrfilter(e: *Evaluator, c: Call) Error!Value {
    return attrFilter(e, c, false, false, false);
}

fn attrregexfilter(e: *Evaluator, c: Call) Error!Value {
    return attrFilter(e, c, true, true, true);
}

fn buildfile(e: *Evaluator, c: Call) Error!Value {
    const set = try targetsAt(e, c, 0);
    var out: FileSet = .{};
    for (set.nodes()) |n| try out.add(e.a, try graph.buildfilePath(e.a, n));
    return .{ .files = out };
}

fn inputs(e: *Evaluator, c: Call) Error!Value {
    const set = try targetsAt(e, c, 0);
    var out: FileSet = .{};
    for (set.nodes()) |n| {
        for (n.inputs) |p| try out.add(e.a, p);
    }
    return .{ .files = out };
}

fn owner(e: *Evaluator, c: Call) Error!Value {
    const files = try filesAt(e, c, 0);
    var out: TargetSet = .{};
    for (files.paths()) |p| {
        const found = e.view.owner(e.a, p, e.failure) catch |err| return e.viewFailed(err);
        for (found) |l| try out.add(e.a, try e.node(l));
    }
    return .{ .targets = out };
}

/// The targets of each file that is the build file of its directory's package; a file of a directory with no package, or of another
/// name, adds none.
fn targetsInBuildfile(e: *Evaluator, c: Call) Error!Value {
    const files = try filesAt(e, c, 0);
    var out: TargetSet = .{};
    for (files.paths()) |p| {
        const slash = std.mem.lastIndexOfScalar(u8, p.path, '/');
        const dir: labels.CellPath = .{ .cell = p.cell, .path = if (slash) |i| p.path[0..i] else "" };
        const base = if (slash) |i| p.path[i + 1 ..] else p.path;
        const found = e.view.byPattern(e.a, .{ .package = dir }, e.failure) catch |err| {
            if (err == error.QueryFailed and e.failure.class == .missing) continue;
            return e.viewFailed(err);
        };
        for (found) |l| {
            const n = try e.node(l);
            if (std.mem.eql(u8, n.buildfile, base)) try out.add(e.a, n);
        }
    }
    return .{ .targets = out };
}

fn testsof(e: *Evaluator, c: Call) Error!Value {
    const set = try targetsAt(e, c, 0);
    var out: TargetSet = .{};
    for (set.nodes()) |n| {
        for (n.tests) |l| {
            const t = e.node(l) catch |err|
                return e.prepend(err, try std.mem.concat(e.a, u8, &.{ "Error getting test of target ", try n.label.text(e.a) }));
            try out.add(e.a, t);
        }
    }
    return .{ .targets = out };
}

/// Evaluates every argument of a function that then refuses, as Buck2 does before it runs the function.
fn evalArgs(e: *Evaluator, c: Call) Error!void {
    for (c.def.args, 0..) |d, i| switch (d.type) {
        .string => _ = try stringAt(e, c, i),
        .files => _ = try filesAt(e, c, i),
        else => _ = try targetsAt(e, c, i),
    };
}

fn unimplemented(e: *Evaluator, c: Call) Error!Value {
    try evalArgs(e, c);
    return e.fail(.unsupported, &.{ "function `", c.def.name, "` is not implemented yet" });
}

fn loadGraph(e: *Evaluator, c: Call) Error!Value {
    try evalArgs(e, c);
    return e.fail(.unsupported, &.{ "function `", c.def.name, "` reads the load graph of the build files, which a GraphView does not give" });
}
