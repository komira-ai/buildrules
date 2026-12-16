//! `ctx.actions.copy_file`, `symlink_file`, `copy_dir`, `copied_dir` and `symlinked_dir` (Buck2's
//! app/buck2_action_impl/src/context/copy.rs and actions/impls/assembled_dir.rs, at the commit analysis.zig names).
//!
//! | method | output | action |
//! |---|---|---|
//! | `copy_file(dest, src, /, *, has_content_based_path = None, executable_bit_override = None)` | a file or a directory | `copy`: a copy of `src` |
//! | `symlink_file(dest, src, /, *, has_content_based_path = None)` | a file or a directory | `copy`: a symbolic link to `src` |
//! | `copy_dir(dest, src, /, *, has_content_based_path = None, executable_bit_override = None)` | a directory | `copy`: a copy of `src` |
//! | `copied_dir(output, srcs, /, *, has_content_based_path = None, executable_bit_override = None)` | a directory | `symlinked_dir`: a copy of each source at its path |
//! | `symlinked_dir(output, srcs, /, *, has_content_based_path = None)` | a directory | `symlinked_dir`: a symbolic link to each source at its path |
//!
//! Each action is identified by the path its output was declared with, and gives the artifact of its output, which carries what its
//! sources carry (artifacts an action reads with them).
//!
//! The checks, in Buck2's order: the parameters' types (``Type of parameter `src` doesn't match, expected `Artifact`, actual `...` ``;
//! `srcs` is a `dict[str, Artifact]`); then the source, bound (artifact.zig, `input`), or for a directory each entry in turn: its
//! source bound, then its path a forward relative path, either refusal under ``Type of parameter `srcs` doesn't match`` (the path's
//! over ``dict key must be a forward relative path``, as Buck2's `unpack_args` does); then the output (registry.zig, `output`). A source is read whole: a directory output as a source is read with its tree (record.zig).
//!
//! `copied_dir` keeps the order of `srcs` (a later source is copied over an earlier one at one path). `symlinked_dir` sorts its paths,
//! part by part, and refuses two of which one is at or below the other (``Paths to copied_dir/symlinked_dir/assembled_dir must be
//! non-overlapping, but got `<path>` and `<path>` ``), and an only path that is empty (``Paths to copied_dir/symlinked_dir/assembled_dir
//! must not be empty``): links of one directory can only sit side by side.
//!
//! There is no `exclude`: Buck2 has none, and refuses it as an unexpected parameter, as the engine does.

const std = @import("std");
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const registry = @import("registry.zig");
const record = @import("record.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Artifact = analysis.Artifact;
const typing = analysis.typing;
const out_path = analysis.out_path;
const checkParam = analysis.builtin.checkParam;

const none_or_bool = typing.noneOr(&typing.bool);
const srcs_type = typing.dictOf(&typing.str, &typing.artifact);

/// What one of the methods makes.
const Method = struct {
    name: []const u8,
    first: []const u8,
    second: []const u8,
    mode: record.Mode,
    output: record.OutputType,
    /// It takes `executable_bit_override`.
    executable: bool,
    /// It takes a dict of sources: a directory action.
    dir: bool,
};

pub fn copyFile(ev: *Eval, this: ?Value, args: Args) Error!Value {
    return call(ev, this, args, .{ .name = "copy_file", .first = "dest", .second = "src", .mode = .copy, .output = .file_or_directory, .executable = true, .dir = false });
}

pub fn symlinkFile(ev: *Eval, this: ?Value, args: Args) Error!Value {
    return call(ev, this, args, .{ .name = "symlink_file", .first = "dest", .second = "src", .mode = .symlink, .output = .file_or_directory, .executable = false, .dir = false });
}

pub fn copyDir(ev: *Eval, this: ?Value, args: Args) Error!Value {
    return call(ev, this, args, .{ .name = "copy_dir", .first = "dest", .second = "src", .mode = .copy, .output = .directory, .executable = true, .dir = false });
}

pub fn copiedDir(ev: *Eval, this: ?Value, args: Args) Error!Value {
    return call(ev, this, args, .{ .name = "copied_dir", .first = "output", .second = "srcs", .mode = .copy, .output = .directory, .executable = true, .dir = true });
}

pub fn symlinkedDir(ev: *Eval, this: ?Value, args: Args) Error!Value {
    return call(ev, this, args, .{ .name = "symlinked_dir", .first = "output", .second = "srcs", .mode = .symlink, .output = .directory, .executable = false, .dir = true });
}

fn call(ev: *Eval, this: ?Value, args: Args, m: Method) Error!Value {
    const x = registry.self(this);
    const params = [_]eval.args.Param{
        .{ .name = m.first, .required = true, .positional_only = true },
        .{ .name = m.second, .required = true, .positional_only = true },
        .{ .name = "has_content_based_path", .named_only = true },
        .{ .name = "executable_bit_override", .named_only = true },
    };
    const n: usize = if (m.executable) 4 else 3;
    var given: [4]?Value = undefined;
    try eval.args.bind(ev, m.name, args, params[0..n], given[0..n]);
    if (!m.executable) given[3] = null;
    try checkParam(ev, m.first, &typing.output, given[0].?);
    try checkParam(ev, m.second, if (m.dir) &srcs_type else &typing.artifact, given[1].?);
    if (given[2]) |v| try checkParam(ev, "has_content_based_path", &none_or_bool, v);
    if (given[3]) |v| try checkParam(ev, "executable_bit_override", &none_or_bool, v);
    if (m.dir) return dir(ev, x, given, m);
    const src = (try analysis.artifact.input(ev, given[1].?)).?;
    const out = try registry.output(ev, x, given[0].?, m.output, registry.optBool(given[2]));
    const o = out.output().?;
    try registry.register(ev, x, .{
        .category = "copy",
        .identifier = o.path,
        .inputs = try ev.arena.dupe(*const Artifact, &.{src}),
        .outputs = try ev.arena.dupe(registry.Produced, &.{.{ .artifact = out, .type = registry.typeOf(o) }}),
        .work = .{ .copy = .{ .mode = m.mode, .executable = registry.optBool(given[3]) } },
    });
    return (try analysis.artifact.withAssociated(ev.arena, out, src.associated)).toValue();
}

/// `copied_dir` and `symlinked_dir`, their parameters' types checked.
fn dir(ev: *Eval, x: *registry.Actions, given: [4]?Value, m: Method) Error!Value {
    const a = ev.arena;
    const d = given[1].?.dict;
    const n = d.map.count();
    var inputs: std.ArrayList(*const Artifact) = .empty;
    var associated: std.ArrayList(*const Artifact) = .empty;
    const entries = try a.alloc(record.Entry, n);
    for (d.map.keys(), d.map.values(), entries) |k, v, *e| {
        const src = analysis.artifact.input(ev, v) catch |err| return srcs(ev, err, null);
        const path = k.value.string;
        if (out_path.refusal(path)) |why| {
            return srcs(ev, ev.fail("{}: `{}`", &.{ .{ .s = why }, .{ .s = path } }), "dict key must be a forward relative path");
        }
        e.* = .{ .path = path, .input = try indexOf(a, &inputs, src.?) };
        for (src.?.associated) |y| try once(a, &associated, y);
    }
    if (m.mode == .symlink) {
        std.mem.sort(record.Entry, entries, {}, entryLess);
        for (entries[0 .. n -| 1], entries[@min(1, n)..]) |p, q| {
            if (p.path.len == 0 or std.mem.eql(u8, p.path, q.path) or out_path.above(p.path, q.path)) {
                return ev.fail("Paths to copied_dir/symlinked_dir/assembled_dir must be non-overlapping, but got `{}` and `{}`", &.{ .{ .s = p.path }, .{ .s = q.path } });
            }
        }
        if (n == 1 and entries[0].path.len == 0) return ev.fail("Paths to copied_dir/symlinked_dir/assembled_dir must not be empty", &.{});
    }
    const out = try registry.output(ev, x, given[0].?, .directory, registry.optBool(given[2]));
    const o = out.output().?;
    try registry.register(ev, x, .{
        .category = "symlinked_dir",
        .identifier = o.path,
        .inputs = inputs.items,
        .outputs = try a.dupe(registry.Produced, &.{.{ .artifact = out, .type = registry.typeOf(o) }}),
        .work = .{ .symlinked_dir = .{ .mode = m.mode, .executable = registry.optBool(given[3]), .entries = entries } },
    });
    return (try analysis.artifact.withAssociated(a, out, associated.items)).toValue();
}

/// The refusal `err` of an entry of `srcs`, under Buck2's contexts: ``Type of parameter `srcs` doesn't match``, then `context` when
/// given.
fn srcs(ev: *Eval, err: Error, context: ?[]const u8) Error {
    if (err != error.Starlark) return err;
    const inner = ev.failure.message;
    const c = context orelse return ev.fail("Type of parameter `srcs` doesn't match\n\nCaused by:\n    {}", &.{.{ .s = inner }});
    return ev.fail("Type of parameter `srcs` doesn't match\n\nCaused by:\n    0: {}\n    1: {}", &.{ .{ .s = c }, .{ .s = inner } });
}

fn entryLess(_: void, p: record.Entry, q: record.Entry) bool {
    return out_path.lessThan({}, p.path, q.path);
}

/// The index of `x` in `list`, added when it is not there (one artifact at two paths is one input).
fn indexOf(a: std.mem.Allocator, list: *std.ArrayList(*const Artifact), x: *const Artifact) std.mem.Allocator.Error!u32 {
    for (list.items, 0..) |y, i| if (std.mem.eql(u8, y.key, x.key)) return @intCast(i);
    try list.append(a, x);
    return @intCast(list.items.len - 1);
}

fn once(a: std.mem.Allocator, list: *std.ArrayList(*const Artifact), x: *const Artifact) std.mem.Allocator.Error!void {
    _ = try indexOf(a, list, x);
}
