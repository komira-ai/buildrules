//! A command line made into what an action runs (Buck2's `CommandLineBuilder`, app/buck2_build_api/src/interpreter/rule_defs/
//! cmd_args/builder.rs and shlex_quote.rs, and the rendering of `env` in app/buck2_action_impl/src/actions/impls/run.rs, at the commit
//! analysis.zig names): `render` gives the argument list, the environment, and the inputs, outputs and hidden inputs, each sorted by
//! path and each once. Nothing is rendered when a `cmd_args` is made or changed: a command line is rendered when the action that runs
//! it asks, so an argument added before then is in it.
//!
//! Where an artifact is comes from a `Resolver`: its path in the action's sandbox, relative to the sandbox's root, and the path of each
//! cell's root. A path is written as Buck2 writes one: `.` for the empty path, `./name` for a path of one part, else as it is; or, when
//! the command is rendered with an absolute root (`argv`, for `ctx.actions.write` and `write_json` with `absolute = True`), as the root
//! then `/` and the path (the root alone for the empty path), unless a `relative_to` is in force, which wins (Buck2's
//! `path_format_absolute`, and `write_project_path`'s comment that `relative_to` overrides `absolute`). A `WriteJsonCliArgs` is written
//! as the path of its JSON file. A `CellRoot` is written as the path of its cell's root and the `ProjectRoot` as the empty path (`.`),
//! each through the path options as an artifact's path is (Buck2's `push_cell_path` and `push_project_path`).
//!
//! A transitive set's arguments projection is written as the arguments it stands for, in its order (cmd_args.zig, `Projection`), each
//! through the scopes around the projection.
//!
//! Each `cmd_args` with options that change the writing (cmd_args.zig, `Options.changesWriting`) is a scope around its arguments.
//! An artifact's path takes the scopes' path options together, the innermost first: its `parent`s are added up, and the innermost
//! `relative_to`, `absolute_prefix` and `absolute_suffix` win; its path is cut by the parents, made relative to the `relative_to` origin
//! (an artifact's path, the path of a `CellRoot`'s cell, or the empty path of the `ProjectRoot`: Buck2's `compute_relative_to_path`;
//! cut by that origin's parents), then the prefix and suffix are added. The text of each argument (a string, a label's text, an
//! artifact's path so written) then goes through the string options of each scope from the innermost out: each `replace_regex` pair in
//! order, `format` (each `{}` replaced by the text), `quote`, then `prepend` and `delimiter`: with a delimiter, the text (after the
//! prepend) is joined to the scope's argument and the outer scopes wait for the joined argument, written when the scope ends (an empty
//! scope writes an empty argument); without one, the prepend is written as an argument of its own, through the scopes outside this one,
//! before the text. A `ResolvedStringWithMacros` is a scope with the delimiter `""` around its parts, and each macro of it a scope with
//! the delimiter `" "` (macros.zig); a macro written to a file is refused. The `env` of an action is each value written as one argument, its parts joined by a space, sorted by name.
//!
//! The refusals:
//!
//! | case | message |
//! |---|---|
//! | `parent` past the path's first part | ``Path `<path>` does not have <n> parent(s)`` (Buck2's) |
//! | an output read before it is bound | artifact.zig's (`input`) |
//! | a value of `env` that is not one argument (a list is not: Buck2's `ValueAsCommandLineLike`) | ``Expected `<the kinds of one argument>`, but got `<type> (repr: <repr>)` `` |
//! | a `$(@...)` macro of a `ResolvedStringWithMacros` | ``Command line args in this position do not support write-to-file macros`` (Buck2's) |
//! | a `replace_regex` whose pattern uses Unicode's tables, on text that is not ASCII | ``replace_regex `<pattern>`: the regex uses a class or flag that follows Unicode's tables, and the argument `<text>` is not ASCII`` |

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const artifact = @import("artifact.zig");
const label = @import("label.zig");
const cmd_args = @import("cmd_args.zig");
const typing = @import("typing.zig");
const builtin = @import("builtin.zig");
const out_path = @import("out_path.zig");
const macros = @import("macros.zig");
const tag = @import("tag.zig");
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Artifact = artifact.Artifact;
const OutputArtifact = artifact.OutputArtifact;

/// Where the artifacts and cells of a command are in the action's sandbox.
pub const Resolver = struct {
    ctx: *anyopaque,
    /// The path of the artifact `x`, relative to the sandbox's root. A promise artifact is given as the artifact it resolved to
    /// (artifact.zig, `expanded`).
    artifact: *const fn (ctx: *anyopaque, a: Allocator, x: *const Artifact) Allocator.Error![]const u8,
    /// The path of the root of the cell `cell`, relative to the sandbox's root (empty for the sandbox's root).
    cell: *const fn (ctx: *anyopaque, cell: []const u8) []const u8,
};

/// A variable of an action's environment, as the action gives it: its name and its value, one argument of a command line.
pub const EnvArg = struct { name: []const u8, value: Value };

/// A variable of the rendered environment.
pub const Var = struct { name: []const u8, value: []const u8 };

pub const Input = struct {
    artifact: *const Artifact,
    path: []const u8,
    requires: cmd_args.Requires,
    /// The tags of the tagged values it was met in (tag.zig).
    tags: []const *const tag.Tag = &.{},
};

pub const Output = struct {
    artifact: *const OutputArtifact,
    path: []const u8,
    /// The tags of the `tag_artifacts` values it was met in (tag.zig).
    tags: []const *const tag.Tag = &.{},
};

/// What an action runs: its arguments and environment, and what it reads (`inputs`, the hidden ones too, each once with what the
/// command needs of it), writes (`outputs`) and reads without its path written (`hidden`: the inputs met in `hidden` lists only).
/// `inputs`, `outputs` and `hidden` are sorted by path.
pub const Rendered = struct {
    argv: []const []const u8,
    env: []const Var,
    inputs: []const Input,
    outputs: []const Output,
    hidden: []const Input,
};

/// The argument list of the command line `args` (an argument a `cmd_args` takes, or a list of them) rendered through `r`, each path
/// absolute below `root` when it is given.
pub fn argv(ev: *Eval, args: Value, r: Resolver, root: ?[]const u8) Error![]const []const u8 {
    const line = (try cmd_args.make(ev, args)).toValue();
    var out: std.ArrayList([]const u8) = .empty;
    var b: Builder = .{ .ev = ev, .r = r, .out = &out, .root = root };
    try b.add(line, 0);
    return out.items;
}

/// The path `p` (relative to the sandbox's root) as a command line writes it: `formatPath`, or below `root` when it is given.
pub fn pathText(a: Allocator, p: []const u8, root: ?[]const u8) Allocator.Error![]const u8 {
    const r = root orelse return formatPath(a, p);
    if (p.len == 0) return r;
    return std.mem.concat(a, u8, &.{ r, "/", p });
}

/// The command line `args` (an argument a `cmd_args` takes, or a list of them) with the environment `env`, rendered through `r`.
pub fn render(ev: *Eval, args: Value, env: []const EnvArg, r: Resolver) Error!Rendered {
    const line = (try cmd_args.make(ev, args)).toValue();
    var list: std.ArrayList([]const u8) = .empty;
    var b: Builder = .{ .ev = ev, .r = r, .out = &list };
    try b.add(line, 0);
    var collected: cmd_args.Collected = .{};
    try cmd_args.walk(ev, line, &collected);
    const vars = try ev.arena.alloc(Var, env.len);
    for (env, vars) |e, *v| {
        if (!typing.isArg(e.value)) return builtin.expected(ev, typing.arg_text, e.value);
        var one: std.ArrayList([]const u8) = .empty;
        var eb: Builder = .{ .ev = ev, .r = r, .out = &one };
        try eb.strings.append(ev.arena, .{ .delimiter = " " });
        try eb.paths.append(ev.arena, .{});
        try eb.add(e.value, 0);
        try eb.pop();
        v.* = .{ .name = e.name, .value = one.items[0] };
        try cmd_args.walk(ev, e.value, &collected);
    }
    std.mem.sort(Var, vars, {}, byName);
    var inputs: std.ArrayList(Input) = .empty;
    var hidden: std.ArrayList(Input) = .empty;
    for (collected.inputs.items) |m| {
        const x = try artifact.expanded(ev, m.artifact);
        const in: Input = .{ .artifact = x, .path = try r.artifact(r.ctx, ev.arena, x), .requires = m.requires, .tags = m.tags };
        try inputs.append(ev.arena, in);
        if (m.hidden) try hidden.append(ev.arena, in);
    }
    std.mem.sort(Input, inputs.items, {}, byInputPath);
    std.mem.sort(Input, hidden.items, {}, byInputPath);
    const outputs = try ev.arena.alloc(Output, collected.outputs.items.len);
    for (collected.outputs.items, collected.output_tags.items, outputs) |o, tags, *x| x.* = .{ .artifact = o, .path = try r.artifact(r.ctx, ev.arena, o.artifact), .tags = tags };
    std.mem.sort(Output, outputs, {}, byOutputPath);
    return .{ .argv = list.items, .env = vars, .inputs = inputs.items, .outputs = outputs, .hidden = hidden.items };
}

fn byName(_: void, x: Var, y: Var) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

fn byInputPath(_: void, x: Input, y: Input) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}

fn byOutputPath(_: void, x: Output, y: Output) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The builder.

/// The string options of one scope, and, with a delimiter, the argument it is joining (null until its first part).
const StringScope = struct {
    delimiter: ?[]const u8 = null,
    joined: ?[]const u8 = null,
    format: ?[]const u8 = null,
    prepend: ?[]const u8 = null,
    quote: bool = false,
    replacements: []const cmd_args.Replacement = &.{},
};

/// The path options in force in one scope: its own merged with those of the scopes around it.
const PathScope = struct {
    /// An `Artifact`, an `OutputArtifact`, a `CellRoot` or the `ProjectRoot`, and how many directories above it.
    relative_to: ?Value = null,
    relative_parent: u32 = 0,
    absolute_prefix: ?[]const u8 = null,
    absolute_suffix: ?[]const u8 = null,
    parent: u64 = 0,
};

const Builder = struct {
    ev: *Eval,
    r: Resolver,
    out: *std.ArrayList([]const u8),
    /// The absolute root each path is written below, when a `relative_to` is not in force.
    root: ?[]const u8 = null,
    strings: std.ArrayList(StringScope) = .empty,
    paths: std.ArrayList(PathScope) = .empty,

    fn add(b: *Builder, v: Value, depth: usize) Error!void {
        const ev = b.ev;
        if (depth == eval.value.max_nesting) return ev.fail("cmd_args: arguments nested more than {} deep", &.{.{ .u = eval.value.max_nesting }});
        if (v == .string) return b.writeStr(v.string);
        if (Artifact.fromValue(v)) |x| {
            _ = try artifact.input(ev, v);
            return b.writePath(try b.r.artifact(b.r.ctx, ev.arena, try artifact.expanded(ev, x)));
        }
        if (OutputArtifact.fromValue(v)) |o| return b.writePath(try b.r.artifact(b.r.ctx, ev.arena, o.artifact));
        if (label.Label.fromValue(v)) |l| return b.writeStr(l.text);
        if (label.CellPath.fromValue(v)) |c| return b.writePath(try out_path.join(ev.arena, b.r.cell(b.r.ctx, c.of.cell), c.of.path));
        if (label.CellRoot.fromValue(v)) |c| return b.writePath(b.r.cell(b.r.ctx, c.cell));
        if (label.isProjectRoot(v)) return b.writePath("");
        if (cmd_args.runInfo(v)) |args| return b.add(args, depth + 1);
        if (cmd_args.Projection.fromValue(v)) |p| {
            for (try p.args(ev)) |x| try b.add(x, depth + 1);
            return;
        }
        if (cmd_args.JsonArgs.fromValue(v)) |j| return b.add(j.artifact, depth + 1);
        if (tag.Tagged.fromLine(v)) |t| return b.add(t.inner, depth + 1);
        if (macros.Resolved.fromValue(v)) |r| return b.resolved(r, depth);
        const c = cmd_args.CmdArgs.fromValue(v).?;
        const scoped = if (c.options) |o| o.changesWriting() else false;
        if (scoped) try b.push(c.options.?.*);
        for (c.items.items) |x| try b.add(x, depth + 1);
        if (scoped) try b.pop();
    }

    /// A `ResolvedStringWithMacros`: one argument, its parts joined with nothing between them; a location's default outputs, and the
    /// arguments of any other macro's value, joined by a space (macros.zig).
    fn resolved(b: *Builder, r: *const macros.Resolved, depth: usize) Error!void {
        try b.push(.{ .delimiter = "" });
        for (r.parts) |p| switch (p) {
            .literal => |s| try b.writeStr(s),
            .macro => |m| {
                if (m.macro.write_to_file) return b.ev.fail("Command line args in this position do not support write-to-file macros", &.{});
                switch (m.value) {
                    .location => |i| {
                        try b.push(.{ .delimiter = " " });
                        for (i.get("default_outputs").?.list.items.items) |x| try b.add(x, depth + 1);
                        try b.pop();
                    },
                    .source => |x| try b.add(x, depth + 1),
                    .query => |q| try b.query(q, depth),
                    .arg => |x| {
                        try b.push(.{ .delimiter = " " });
                        try b.add(x, depth + 1);
                        try b.pop();
                    },
                }
            },
        };
        return b.pop();
    }

    /// The result of a query macro, as Buck2's `ResolvedQueryMacro::add_to_arg` writes it: the labels, or the outputs, or each label before
    /// each of its outputs, with a space (the macro's separator for the last) between one item and the next.
    fn query(b: *Builder, q: *const macros.QueryValue, depth: usize) Error!void {
        try b.push(.{ .delimiter = if (q.expansion == .targets_and_outputs) q.separator else " " });
        for (q.targets, q.outputs) |t, outs| {
            if (q.expansion == .targets) try b.writeStr(t);
            for (outs) |x| {
                if (q.expansion == .targets_and_outputs) try b.writeStr(t);
                try b.add(x, depth + 1);
            }
        }
        try b.pop();
    }

    fn push(b: *Builder, o: cmd_args.Options) Error!void {
        const a = b.ev.arena;
        try b.strings.append(a, .{ .delimiter = o.delimiter, .format = o.format, .prepend = o.prepend, .quote = o.quote, .replacements = o.replacements });
        const prev: PathScope = if (b.paths.items.len == 0) .{} else b.paths.items[b.paths.items.len - 1];
        try b.paths.append(a, .{
            .relative_to = o.relative_to orelse prev.relative_to,
            .relative_parent = if (o.relative_to != null) o.relative_to_parent else prev.relative_parent,
            .absolute_prefix = o.absolute_prefix orelse prev.absolute_prefix,
            .absolute_suffix = o.absolute_suffix orelse prev.absolute_suffix,
            .parent = prev.parent + o.parent,
        });
    }

    /// Ends the innermost scope; a joined argument is written through the scopes outside it.
    fn pop(b: *Builder) Error!void {
        _ = b.paths.pop();
        const s = b.strings.pop().?;
        if (s.delimiter == null) return;
        const joined = s.joined orelse "";
        return b.writeStr(joined);
    }

    /// Writes the path `p` (relative to the sandbox's root) with the path options in force.
    fn writePath(b: *Builder, p: []const u8) Error!void {
        const ev = b.ev;
        const o: PathScope = if (b.paths.items.len == 0) .{} else b.paths.items[b.paths.items.len - 1];
        var path = try up(ev, p, o.parent);
        var root = b.root;
        if (o.relative_to) |rel| {
            const base = if (Artifact.fromValue(rel)) |x| blk: {
                _ = try artifact.input(ev, rel);
                break :blk try b.r.artifact(b.r.ctx, ev.arena, try artifact.expanded(ev, x));
            } else if (label.CellRoot.fromValue(rel)) |c| b.r.cell(b.r.ctx, c.cell) else if (label.isProjectRoot(rel)) "" else try b.r.artifact(b.r.ctx, ev.arena, OutputArtifact.fromValue(rel).?.artifact);
            path = try relative(ev.arena, try up(ev, base, o.relative_parent), path);
            root = null;
        }
        var text = try pathText(ev.arena, path, root);
        if (o.absolute_prefix) |x| text = try std.mem.concat(ev.arena, u8, &.{ x, text });
        if (o.absolute_suffix) |x| text = try std.mem.concat(ev.arena, u8, &.{ text, x });
        return b.writeStr(text);
    }

    fn writeStr(b: *Builder, s: []const u8) Error!void {
        return b.through(s, b.strings.items);
    }

    /// Writes `s` through the string options of `scopes`, the innermost (last) first.
    fn through(b: *Builder, s: []const u8, scopes: []StringScope) Error!void {
        const ev = b.ev;
        var cur = s;
        var i = scopes.len;
        while (i > 0) {
            i -= 1;
            const sc = &scopes[i];
            for (sc.replacements) |rep| {
                cur = rep.regex.replaceAll(ev.arena, cur, rep.replacement) catch |e| switch (e) {
                    error.OutOfMemory => return ev.oom(),
                    error.UnicodeText => return ev.fail("replace_regex `{}`: the regex uses a class or flag that follows Unicode's tables, and the argument `{}` is not ASCII", &.{ .{ .s = rep.pattern }, .{ .s = cur } }),
                };
            }
            if (sc.format) |f| cur = try std.mem.replaceOwned(u8, ev.arena, f, "{}", cur);
            if (sc.quote) cur = try shellQuote(ev.arena, cur);
            if (sc.delimiter) |d| {
                if (sc.prepend) |p| cur = try std.mem.concat(ev.arena, u8, &.{ p, cur });
                sc.joined = if (sc.joined) |j| try std.mem.concat(ev.arena, u8, &.{ j, d, cur }) else cur;
                return;
            }
            if (sc.prepend) |p| try b.through(p, scopes[0..i]);
        }
        try b.out.append(ev.arena, cur);
    }
};

/// `p` without its last `n` parts, refused with Buck2's words when it has fewer.
fn up(ev: *Eval, p: []const u8, n: u64) Error![]const u8 {
    if (n == 0) return p;
    if (out_path.parts(p) < n) return ev.fail("Path `{}` does not have {} parent(s)", &.{ .{ .s = p }, .{ .u = n } });
    var rest = p;
    for (0..n) |_| rest = if (std.mem.lastIndexOfScalar(u8, rest, '/')) |k| rest[0..k] else "";
    return rest;
}

/// The path that leads from the directory `base` to `p` (both relative to one root): a `..` for each part of `base` past the parts the
/// two share, then the rest of `p` (relative-path's `RelativePath::relative`).
pub fn relative(a: Allocator, base: []const u8, p: []const u8) Allocator.Error![]const u8 {
    var bs = std.mem.tokenizeScalar(u8, base, '/');
    var ps = std.mem.tokenizeScalar(u8, p, '/');
    while (true) {
        const x = bs.peek() orelse break;
        const y = ps.peek() orelse break;
        if (!std.mem.eql(u8, x, y)) break;
        _ = bs.next();
        _ = ps.next();
    }
    // The parts of `p` after those the two share, and the parts of `base` left.
    const rest = ps.rest();
    const up_parts = out_path.parts(bs.rest());
    if (up_parts == 0) return rest;
    const ups = up_parts * 3 - 1;
    const out = try a.alloc(u8, ups + @as(usize, if (rest.len == 0) 0 else 1 + rest.len));
    for (0..up_parts) |i| @memcpy(out[i * 3 ..][0..2], "..");
    for (1..up_parts) |i| out[i * 3 - 1] = '/';
    if (rest.len != 0) {
        out[ups] = '/';
        @memcpy(out[ups + 1 ..], rest);
    }
    return out;
}

/// A path as a command line writes it (Buck2's `path_format`): `.` for the empty path, `./p` for a path of one part, so that a program
/// named by it is run from there and not looked up, else `p`.
pub fn formatPath(a: Allocator, p: []const u8) Allocator.Error![]const u8 {
    return switch (out_path.parts(p)) {
        0 => ".",
        1 => std.mem.concat(a, u8, &.{ "./", p }),
        else => p,
    };
}

/// `s` quoted for a Unix shell (Buck2's `shlex_quote`, from shlex 1.0): `""` for the empty string; `s` in double quotes, with a `\`
/// before each `$`, backquote, `"` and `\`, when it holds a byte a shell reads (`|&;<>()$`\"' `, a tab, a newline, a carriage return,
/// `*?[#~=%{}`); else `s` as it is.
pub fn shellQuote(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    if (s.len == 0) return "\"\"";
    const special = "|&;<>()$`\\\"' \t\r\n*?[#~=%{}";
    if (std.mem.indexOfAny(u8, s, special) == null) return s;
    var escaped: usize = 0;
    for (s) |c| escaped += @intFromBool(isEscaped(c));
    const out = try a.alloc(u8, s.len + escaped + 2);
    out[0] = '"';
    var k: usize = 1;
    for (s) |c| {
        // The `\\` is written, then kept only before a byte that takes one.
        out[k] = '\\';
        k += @intFromBool(isEscaped(c));
        out[k] = c;
        k += 1;
    }
    out[k] = '"';
    return out;
}

/// Whether a shell reads `c` inside double quotes: `$`, backquote, `"` and `\\`.
fn isEscaped(c: u8) bool {
    return std.mem.indexOfScalar(u8, "$`\"\\", c) != null;
}
