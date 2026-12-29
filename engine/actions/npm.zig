//! `ctx.actions.npm_unpack`, `ctx.actions.npm_tree` and `ctx.actions.npm_scripts`: the actions that lay out the node_modules tree of a
//! package-lock.json and run the install scripts of a package of it (docs/design/npm-from-package-lock.md, section 4, "Built as an
//! action", and section 5). They are the engine's own, not Buck2's: `rules/npm`'s `npm_modules` calls them, after one `download_file` for
//! each package's tarball. Each registers one action that engine/job's executor runs (npm.zig there says what it does with them; an
//! `npm_scripts` runs its commands in the sandbox, the others run in-process); nothing is read here.
//!
//! | method | output | action |
//! |---|---|---|
//! | `npm_unpack(output, tarball, /, *, name, version)` | a directory | `npm_unpack`: the tarball unpacked as npm unpacks it, its package.json holding `name` and `version` |
//! | `npm_tree(output, packages, /, *, bins = {}, links = {})` | a directory | `npm_tree`: each package at its path, its bins linked in `.bin`, each link to a workspace member at its path |
//! | `npm_scripts(output, tree, node, /, *, path, name, version)` | a directory | `npm_scripts`: the directory of the package at `path` of `tree` once its install scripts ran |
//!
//! Each action is identified by the path its output was declared with, and gives the artifact of its output, which carries nothing.
//!
//! **npm_tree.** `packages` maps each path key of the lockfile, relative to the lockfile's directory, to the unpacked directory of the
//! package installed there (an `npm_unpack` output), or to None for a bundled package, whose files come from the tarball of the package
//! it is below. Its order is the lockfile's, and it is kept: where two packages of one directory have a bin of one name, the earlier
//! one's is linked, as npm links it. `bins` maps a path of `packages` to that package's `bin`: each command's name and the file of the
//! package it runs. `links` maps the path key of each link to a workspace member (a `link: true` entry) to the member's directory, both
//! relative to the lockfile's directory, `""` for that directory itself; its order is the lockfile's. The refusals, before anything is
//! registered, each with its value:
//!
//! | case | message |
//! |---|---|
//! | a path of `packages` or `links` that is empty, absolute, or has a name that is empty, `.` or `..` | ``npm_tree: the path `<path>` is not below the tree`` |
//! | a path of `packages` or `links` with no `node_modules` name above its last name | ``npm_tree: the path `<path>` is not in a node_modules directory`` |
//! | a path of `links` that `packages` has too | ``npm_tree: the path `<path>` is in `packages` and in `links` `` |
//! | a link's directory that is not `""` or a path below the tree (as a path above) | ``npm_tree: the link `<path>` points to `<directory>`, which is not a directory below the tree`` |
//! | a path of `bins` that `packages` does not have | ``npm_tree: `bins` names `<path>`, which is not a path of `packages` `` |
//! | a bin's name that is empty, `.` or `..`, or has a `/`, a `\` or a NUL | ``npm_tree: `<path>` has the bin `<name>`, which is not a name`` |
//! | a bin's file that is not a path below the package (as a path above) | ``npm_tree: `<path>` has the bin `<name>` at `<file>`, which is not a path below the package`` |
//!
//! A path cannot be given twice in one dict. One unpacked directory at several paths is one input of the action.
//!
//! **npm_scripts.** `tree` is a tree `npm_tree` laid out, `node` the directory of the pinned node (its program is `bin/node`, the libraries it links beyond the C library in `lib`), and `path`
//! the path key of a package of the tree; `name` and `version` are the package's, which its refusals name. Its inputs are the tree, then
//! node. A path is refused as `npm_tree` refuses one, with `npm_scripts: ` in front of the same words.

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
const checkParam = analysis.builtin.checkParam;

const packages_type = typing.dictOf(&typing.str, &typing.orNone(&typing.artifact));
const bins_type = typing.dictOf(&typing.str, &typing.dict_str_str);
const links_type = typing.dict_str_str;

const unpack_params = [_]eval.args.Param{
    .{ .name = "output", .required = true, .positional_only = true },
    .{ .name = "tarball", .required = true, .positional_only = true },
    .{ .name = "name", .required = true, .named_only = true },
    .{ .name = "version", .required = true, .named_only = true },
};

/// `ctx.actions.npm_unpack` (see the file comment).
pub fn npmUnpack(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const x = registry.self(this);
    var given: [unpack_params.len]?Value = undefined;
    try eval.args.bind(ev, "npm_unpack", args, &unpack_params, &given);
    try checkParam(ev, "output", &typing.output, given[0].?);
    try checkParam(ev, "tarball", &typing.artifact, given[1].?);
    try checkParam(ev, "name", &typing.str, given[2].?);
    try checkParam(ev, "version", &typing.str, given[3].?);
    const tarball = (try analysis.artifact.input(ev, given[1].?)).?;
    const out = try registry.output(ev, x, given[0].?, .directory, null);
    const o = out.output().?;
    try registry.register(ev, x, .{
        .category = "npm_unpack",
        .identifier = o.path,
        .inputs = try ev.arena.dupe(*const Artifact, &.{tarball}),
        .outputs = try ev.arena.dupe(registry.Produced, &.{.{ .artifact = out, .type = registry.typeOf(o) }}),
        .work = .{ .npm_unpack = .{ .name = given[2].?.string, .version = given[3].?.string } },
    });
    return (try analysis.artifact.withAssociated(ev.arena, out, &.{})).toValue();
}

const tree_params = [_]eval.args.Param{
    .{ .name = "output", .required = true, .positional_only = true },
    .{ .name = "packages", .required = true, .positional_only = true },
    .{ .name = "bins", .named_only = true },
    .{ .name = "links", .named_only = true },
};

/// `ctx.actions.npm_tree` (see the file comment).
pub fn npmTree(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const x = registry.self(this);
    const a = ev.arena;
    var given: [tree_params.len]?Value = undefined;
    try eval.args.bind(ev, "npm_tree", args, &tree_params, &given);
    try checkParam(ev, "output", &typing.output, given[0].?);
    try checkParam(ev, "packages", &packages_type, given[1].?);
    if (given[2]) |v| try checkParam(ev, "bins", &bins_type, v);
    if (given[3]) |v| try checkParam(ev, "links", &links_type, v);
    const d = given[1].?.dict;
    var inputs: std.ArrayList(*const Artifact) = .empty;
    const packages = try a.alloc(record.NpmPackage, d.map.count());
    for (d.map.keys(), d.map.values(), packages) |k, v, *p| {
        const path = k.value.string;
        try checkPath(ev, path);
        const input: ?u32 = if (try analysis.artifact.input(ev, v)) |art| try indexOf(a, &inputs, art) else null;
        p.* = .{ .path = path, .input = input };
    }
    if (given[2]) |b| for (b.dict.map.keys(), b.dict.map.values()) |k, v| {
        const path = k.value.string;
        const at = d.map.getIndex(k) orelse {
            return ev.fail("npm_tree: `bins` names `{}`, which is not a path of `packages`", &.{.{ .s = path }});
        };
        const m = v.dict.map;
        const bin = try a.alloc(record.Pair, m.count());
        for (m.keys(), m.values(), bin) |n, f, *e| {
            const name = n.value.string;
            const file = f.string;
            if (!isName(name)) return ev.fail("npm_tree: `{}` has the bin `{}`, which is not a name", &.{ .{ .s = path }, .{ .s = name } });
            if (!below(file)) {
                return ev.fail("npm_tree: `{}` has the bin `{}` at `{}`, which is not a path below the package", &.{ .{ .s = path }, .{ .s = name }, .{ .s = file } });
            }
            e.* = .{ .key = name, .value = file };
        }
        packages[at].bin = bin;
    };
    const links: []record.NpmLink = if (given[3]) |l| try a.alloc(record.NpmLink, l.dict.map.count()) else &.{};
    if (given[3]) |l| for (l.dict.map.keys(), l.dict.map.values(), links) |k, v, *link| {
        const path = k.value.string;
        const target = v.string;
        try checkPath(ev, path);
        if (d.map.contains(k)) return ev.fail("npm_tree: the path `{}` is in `packages` and in `links`", &.{.{ .s = path }});
        if (target.len != 0 and !below(target)) {
            return ev.fail("npm_tree: the link `{}` points to `{}`, which is not a directory below the tree", &.{ .{ .s = path }, .{ .s = target } });
        }
        link.* = .{ .path = path, .target = target };
    };
    const out = try registry.output(ev, x, given[0].?, .directory, null);
    const o = out.output().?;
    try registry.register(ev, x, .{
        .category = "npm_tree",
        .identifier = o.path,
        .inputs = inputs.items,
        .outputs = try a.dupe(registry.Produced, &.{.{ .artifact = out, .type = registry.typeOf(o) }}),
        .work = .{ .npm_tree = .{ .packages = packages, .links = links } },
    });
    return (try analysis.artifact.withAssociated(a, out, &.{})).toValue();
}

/// Refuses `path`, a path of `packages` or `links`, unless it is below the tree and in a node_modules directory.
fn checkPath(ev: *Eval, path: []const u8) Error!void {
    if (!below(path)) return ev.fail("npm_tree: the path `{}` is not below the tree", &.{.{ .s = path }});
    if (!inNodeModules(path)) return ev.fail("npm_tree: the path `{}` is not in a node_modules directory", &.{.{ .s = path }});
}

const scripts_params = [_]eval.args.Param{
    .{ .name = "output", .required = true, .positional_only = true },
    .{ .name = "tree", .required = true, .positional_only = true },
    .{ .name = "node", .required = true, .positional_only = true },
    .{ .name = "path", .required = true, .named_only = true },
    .{ .name = "name", .required = true, .named_only = true },
    .{ .name = "version", .required = true, .named_only = true },
};

/// `ctx.actions.npm_scripts` (see the file comment).
pub fn npmScripts(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const x = registry.self(this);
    var given: [scripts_params.len]?Value = undefined;
    try eval.args.bind(ev, "npm_scripts", args, &scripts_params, &given);
    try checkParam(ev, "output", &typing.output, given[0].?);
    try checkParam(ev, "tree", &typing.artifact, given[1].?);
    try checkParam(ev, "node", &typing.artifact, given[2].?);
    for (scripts_params[3..], given[3..]) |p, v| try checkParam(ev, p.name, &typing.str, v.?);
    const path = given[3].?.string;
    if (!below(path)) return ev.fail("npm_scripts: the path `{}` is not below the tree", &.{.{ .s = path }});
    if (!inNodeModules(path)) return ev.fail("npm_scripts: the path `{}` is not in a node_modules directory", &.{.{ .s = path }});
    const tree = (try analysis.artifact.input(ev, given[1].?)).?;
    const node = (try analysis.artifact.input(ev, given[2].?)).?;
    const out = try registry.output(ev, x, given[0].?, .directory, null);
    const o = out.output().?;
    try registry.register(ev, x, .{
        .category = "npm_scripts",
        .identifier = o.path,
        .inputs = try ev.arena.dupe(*const Artifact, &.{ tree, node }),
        .outputs = try ev.arena.dupe(registry.Produced, &.{.{ .artifact = out, .type = registry.typeOf(o) }}),
        .work = .{ .npm_scripts = .{ .path = path, .name = given[4].?.string, .version = given[5].?.string } },
    });
    return (try analysis.artifact.withAssociated(ev.arena, out, &.{})).toValue();
}

/// Whether `p` is a path below a directory: not empty, not absolute, and no name of it empty, `.` or `..`.
pub fn below(p: []const u8) bool {
    if (p.len == 0) return false;
    var names = std.mem.splitScalar(u8, p, '/');
    while (names.next()) |n| {
        if (n.len == 0 or std.mem.eql(u8, n, ".") or std.mem.eql(u8, n, "..")) return false;
    }
    return true;
}

/// Whether the path `p` (below the tree) has a `node_modules` name above its last name: where npm installs a package.
pub fn inNodeModules(p: []const u8) bool {
    const last = std.mem.lastIndexOfScalar(u8, p, '/') orelse return false;
    var names = std.mem.splitScalar(u8, p[0..last], '/');
    while (names.next()) |n| if (std.mem.eql(u8, n, "node_modules")) return true;
    return false;
}

/// Whether `n` is a name a bin may have: a link's name in `.bin`, not empty, `.` or `..`, with no `/`, `\` or NUL.
pub fn isName(n: []const u8) bool {
    if (n.len == 0 or std.mem.eql(u8, n, ".") or std.mem.eql(u8, n, "..")) return false;
    return std.mem.indexOfAny(u8, n, "/\\\x00") == null;
}

/// The index of `x` in `list`, added when it is not there (one unpacked directory at two paths is one input).
fn indexOf(a: std.mem.Allocator, list: *std.ArrayList(*const Artifact), x: *const Artifact) std.mem.Allocator.Error!u32 {
    for (list.items, 0..) |y, i| if (std.mem.eql(u8, y.key, x.key)) return @intCast(i);
    try list.append(a, x);
    return @intCast(list.items.len - 1);
}
