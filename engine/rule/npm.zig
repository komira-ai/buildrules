//! `npm_lock(path)`: the package-lock.json of a package read at load time (docs/design/npm-from-package-lock.md, sections 3 and 10,
//! step 5). `path` is the lockfile's path relative to the package's directory. The native reads the file through the package's recording
//! of the tree, and looks for an npm-shrinkwrap.json beside it there (a `stat`), so both calls are in the package's validity set: an edit
//! of the lockfile, or a shrinkwrap added beside it, marks the package for evaluation again. engine/npm_lock reads the bytes; each of its
//! refusals fails the load, all of them together, one per line, each with its message.
//!
//! It reads the package.json beside the lockfile, and the package.json of each workspace member (in the member's directory), through the
//! same recording, for the lifecycle scripts `npm ci` runs for them (docs/design/npm-from-package-lock.md, section 5): an edit of one
//! marks the package for evaluation again. One that is not there has no scripts, and the read that found it missing is recorded too, so a
//! package.json added later does the same. One that cannot be read, or that engine/npm_lock's `script.lifecycle` refuses, fails the load:
//! ``npm_lock: `<path>` <why>``, its path relative to the package's directory.
//!
//! What it gives is the entries of `packages`, in the order of the file, as plain values: one struct per entry (engine/npm_lock's
//! `Entry`) with the fields
//!
//! | field | value |
//! |---|---|
//! | `path` | the key, relative to the directory of the lockfile; `""` for the root |
//! | `kind` | `"root"`, `"member"`, `"registry"`, `"bundled"` or `"link"` |
//! | `name`, `version` | strings; `""` where the entry has none |
//! | `pin` | a registry package's pin, the hash of its `integrity` that is read (`sha512-...`, `sha384-...` or `sha256-...`); else `None` |
//! | `tarball` | a registry package's tarball below the registry, `<name>/-/<base>-<version>.tgz`; else `None` |
//! | `url` | a registry package's tarball at the registry RULES.toml's `[npm]` names (`registry`, engine/rules_toml), `<registry>/<tarball>`; else `None` |
//! | `link` | a link's directory relative to the directory of the lockfile (`""` for that directory); else `None` |
//! | `optional`, `has_install_script` | bools |
//! | `os`, `cpu`, `libc`, `bundle_dependencies` | lists of strings |
//! | `bin`, `dependencies`, `optional_dependencies`, `peer_dependencies`, `dev_dependencies` | dicts of strings, in the order of the file |
//! | `scripts` | of the root and of a member, the `preinstall`, `install`, `postinstall` and `prepare` of its package.json that are not empty, in that order (name to text); else empty |
//!
//! The `url` is where the download of the package is declared from (`rules/npm`'s `npm_modules`); it is not part of the download's key, so
//! a change of `registry` (a mirror) fetches nothing the store already holds (docs/design/npm-from-package-lock.md, section 6).
//!
//! `npm_script(path, script)`: the commands of the script `script` of the package.json at `path` in the package, with its `pre` and `post`
//! scripts around them, read without a shell when the build file loads (docs/design/npm-from-package-lock.md, section 4, Running a script
//! in the tree; engine/npm_lock's `script.plan`). The read is recorded, so an edit of package.json marks the package for evaluation again.
//! It gives one struct per command, in the order they run, with the fields `script` (the name of the script it is part of: `pre<script>`,
//! `<script>` or `post<script>`), `env` (its leading `NAME=value` words, a dict in their order) and `argv` (the program and its arguments, a
//! list of strings). A script that needs a shell, a package.json without the script, or one that is not an object with an object of strings
//! as its `scripts`, fails the load with the message of `script.plan` (`the script "<text>" cannot be run without a shell: <why> at byte
//! <n>`); `rules/npm`'s `npm_test` and `npm_build` run the commands.
//!
//! `npm_platforms(path)`: the platform choice of the package-lock.json at `path` (docs/design/npm-from-package-lock.md, section 4,
//! Platforms; engine/npm_lock's `choose`), read as `npm_lock` reads it, through the same recording and with the same refusals. It gives a
//! dict with one key for each platform `choose` knows (`linux-arm64`, `linux-x86_64`, `macos-arm64`, in that order), each a struct with the
//! fields `paths` (the paths of the entries the platform installs, in the order of the file, the root's `""` among them) and `refused` (the
//! messages of the entries the platform excludes that are not optional, each `package-lock.json: packages["<path>"]: needs <field>
//! <list> and is not optional`, in the order of the file); one of the two is empty. A refusal for one platform does not fail the load:
//! `rules/npm`'s `npm_modules` fails the analysis of a target configured for that platform with it.
//!
//! The three are natives of the build file only, as `glob()` is (a macro the build file calls runs in its context).

const std = @import("std");
const eval = @import("starlark_eval");
const tree = @import("tree");
const npm = @import("npm_lock");
const package = @import("package.zig");
const spec = @import("spec.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// The npm-shrinkwrap.json npm ci reads in place of package-lock.json when both are in one directory.
const shrinkwrap = "npm-shrinkwrap.json";

pub fn npmLockFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = package.Host.of(self);
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "npm_lock", args, &.{.{ .name = "path", .required = true }}, &out);
    const read = try readLock(ev, h, "npm_lock", out[0].?);
    const l = try ev.arena.create(eval.value.List);
    l.* = .{};
    try l.items.ensureTotalCapacity(ev.arena, read.lock.entries.len);
    const rel = if (std.mem.lastIndexOfScalar(u8, read.path, '/')) |i| read.path[0 .. i + 1] else "";
    for (read.lock.entries) |e| {
        const scripts: []const npm.Pair = switch (e.kind) {
            .root, .member => try lifecycle(ev, h.recording.tree(), read.dir, rel, e.path),
            else => &.{},
        };
        l.items.appendAssumeCapacity(try entry(ev, e, h.rules.npm.registry, scripts));
    }
    return .{ .list = l };
}

pub fn npmPlatformsFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = package.Host.of(self);
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "npm_platforms", args, &.{.{ .name = "path", .required = true }}, &out);
    const read = try readLock(ev, h, "npm_platforms", out[0].?);
    const d = try ev.arena.create(eval.value.Dict);
    d.* = .{};
    for (npm.platform_names) |name| {
        var paths: []const []const u8 = &.{};
        var refused: []const []const u8 = &.{};
        switch (try npm.choose(ev.arena, read.lock, name)) {
            .entries => |chosen| {
                const p = try ev.arena.alloc([]const u8, chosen.len);
                for (chosen, p) |e, *x| x.* = e.path;
                paths = p;
            },
            .refused => |messages| refused = messages,
        }
        const s = try ev.arena.create(eval.value.Struct);
        s.* = .{ .names = &choice_fields, .values = try ev.arena.dupe(Value, &[_]Value{ try package.list(ev, paths), try package.list(ev, refused) }) };
        try d.put(ev, .{ .string = name }, .{ .structure = s });
    }
    return .{ .dict = d };
}

/// The names of a platform's choice's fields, in their order (the module comment).
const choice_fields = [_][]const u8{ "paths", "refused" };

/// A lockfile read for a native: the lock, its path relative to the package's directory, and its directory in the tree.
const Read = struct { lock: npm.Lock, path: []const u8, dir: []const u8 };

/// The lockfile at `path` (the argument of the native named `native`, which a failure names) read through the package's recording,
/// with the look for npm-shrinkwrap.json beside it; a refusal fails the load (see the module comment).
fn readLock(ev: *Eval, h: *package.Host, native: []const u8, path: Value) Error!Read {
    if (path != .string) return spec.paramType(ev, "path", "str", path);
    try package.requireBuild(ev, h, native);
    const t = h.recording.tree();
    const file = try package.join(ev.arena, h.repo_dir, path.string);
    var tf: tree.Failure = .{};
    const bytes = t.read(ev.arena, file, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return ev.fail("{}: cannot read `{}`: {}", &.{ .{ .s = native }, .{ .s = path.string }, .{ .s = tf.message } }),
    };
    const dir = if (std.mem.lastIndexOfScalar(u8, file, '/')) |i| file[0..i] else "";
    const beside = if (t.stat(ev.arena, try package.join(ev.arena, dir, shrinkwrap), &tf)) |_| true else |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => if (tf.class == .not_found) false else {
            return ev.fail("{}: cannot look for " ++ shrinkwrap ++ " beside `{}`: {}", &.{ .{ .s = native }, .{ .s = path.string }, .{ .s = tf.message } });
        },
    };
    return switch (try npm.read(ev.arena, bytes, beside)) {
        .lock => |l| .{ .lock = l, .path = path.string, .dir = dir },
        .refused => |messages| ev.fail("{}", &.{.{ .s = try std.mem.join(ev.arena, "\n", messages) }}),
    };
}

/// The lifecycle scripts of the package.json in the directory `member` below the lockfile's: `dir` is the lockfile's directory in the
/// tree, `rel` the same from the package's directory (empty, or ending in `/`). None when it is not there (see the file comment).
fn lifecycle(ev: *Eval, t: tree.Tree, dir: []const u8, rel: []const u8, member: []const u8) Error![]const npm.Pair {
    const below = if (member.len == 0) "package.json" else try std.mem.concat(ev.arena, u8, &.{ member, "/package.json" });
    const shown = try std.mem.concat(ev.arena, u8, &.{ rel, below });
    var tf: tree.Failure = .{};
    const bytes = t.read(ev.arena, try package.join(ev.arena, dir, below), &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => if (tf.class == .not_found) return &.{} else {
            return ev.fail("npm_lock: cannot read `{}`: {}", &.{ .{ .s = shown }, .{ .s = tf.message } });
        },
    };
    return switch (try npm.script.lifecycle(ev.arena, bytes, &npm.script.root_events)) {
        .scripts => |v| v,
        .refused => |why| ev.fail("npm_lock: `{}` {}", &.{ .{ .s = shown }, .{ .s = why } }),
    };
}

pub fn npmScriptFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = package.Host.of(self);
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "npm_script", args, &.{ .{ .name = "path", .required = true }, .{ .name = "script", .required = true } }, &out);
    const path = out[0].?;
    if (path != .string) return spec.paramType(ev, "path", "str", path);
    const name = out[1].?;
    if (name != .string) return spec.paramType(ev, "script", "str", name);
    try package.requireBuild(ev, h, "npm_script");
    var tf: tree.Failure = .{};
    const bytes = h.recording.tree().read(ev.arena, try package.join(ev.arena, h.repo_dir, path.string), &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return ev.fail("npm_script: cannot read `{}`: {}", &.{ .{ .s = path.string }, .{ .s = tf.message } }),
    };
    const commands = switch (try npm.script.plan(ev.arena, bytes, name.string)) {
        .commands => |c| c,
        .refused => |message| return ev.fail("{}", &.{.{ .s = message }}),
    };
    const l = try ev.arena.create(eval.value.List);
    l.* = .{};
    try l.items.ensureTotalCapacity(ev.arena, commands.len);
    for (commands) |c| {
        const s = try ev.arena.create(eval.value.Struct);
        s.* = .{ .names = &command_fields, .values = try ev.arena.dupe(Value, &[_]Value{
            .{ .string = c.script },
            try dict(ev, c.env),
            try package.list(ev, c.argv),
        }) };
        l.items.appendAssumeCapacity(.{ .structure = s });
    }
    return .{ .list = l };
}

/// The names of a command's fields, in their order (the module comment).
const command_fields = [_][]const u8{ "script", "env", "argv" };

/// The names of an entry's fields, in their order (the module comment).
const fields = [_][]const u8{
    "path",
    "kind",
    "name",
    "version",
    "pin",
    "tarball",
    "url",
    "link",
    "optional",
    "has_install_script",
    "os",
    "cpu",
    "libc",
    "bin",
    "dependencies",
    "optional_dependencies",
    "peer_dependencies",
    "dev_dependencies",
    "bundle_dependencies",
    "scripts",
};

/// The struct of the entry `e`, its `url` below `registry`, with the lifecycle scripts `scripts`.
fn entry(ev: *Eval, e: npm.Entry, registry: []const u8, scripts: []const npm.Pair) Error!Value {
    const values = try ev.arena.dupe(Value, &[_]Value{
        .{ .string = e.path },
        .{ .string = @tagName(e.kind) },
        .{ .string = e.name },
        .{ .string = e.version },
        if (e.pin) |p| .{ .string = p.text } else .none,
        if (e.kind == .registry) .{ .string = e.tarball } else .none,
        if (e.kind == .registry) .{ .string = try std.mem.concat(ev.arena, u8, &.{ registry, "/", e.tarball }) } else .none,
        if (e.kind == .link) .{ .string = e.link } else .none,
        .{ .bool = e.optional },
        .{ .bool = e.has_install_script },
        try package.list(ev, e.os_list),
        try package.list(ev, e.cpu_list),
        try package.list(ev, e.libc_list),
        try dict(ev, e.bin),
        try dict(ev, e.dependencies),
        try dict(ev, e.optional_dependencies),
        try dict(ev, e.peer_dependencies),
        try dict(ev, e.dev_dependencies),
        try package.list(ev, e.bundle_dependencies),
        try dict(ev, scripts),
    });
    const s = try ev.arena.create(eval.value.Struct);
    s.* = .{ .names = &fields, .values = values };
    return .{ .structure = s };
}

/// A new dict of the pairs `pairs`, in their order.
fn dict(ev: *Eval, pairs: []const npm.Pair) Error!Value {
    const d = try ev.arena.create(eval.value.Dict);
    d.* = .{};
    for (pairs) |p| try d.put(ev, .{ .string = p.key }, .{ .string = p.value });
    return .{ .dict = d };
}
