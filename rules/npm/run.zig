//! npm_run: what the action of an `npm_test` or `npm_build` runs (rules/npm/defs.bzl; docs/design/npm-from-package-lock.md, section 4,
//! Running a script in the tree). The engine read the script at load time, without a shell (`npm_script`, engine/rule/npm.zig), and hands
//! this program its commands already split into words, so nothing here reads a script's text.
//!
//! ```
//! npm_run --node NODE --tree TREE --package-json PATH --script NAME [--out NAME DIR] [--src PATH]...
//!         (--command SCRIPT NENV NARGV ENV_1 .. ENV_NENV ARGV_1 .. ARGV_NARGV)...
//! ```
//!
//! Each `--command` is one command of the script, in the order they run: those of `pre<NAME>`, of NAME (split at `&&`), then of
//! `post<NAME>`. SCRIPT is the script it comes from, ENV its own `NAME=value` assignments and ARGV its words. PATH and each `--src` are
//! paths below the working directory (the project's root); NODE, TREE and DIR are made absolute against it.
//!
//! In the scratch directory it is given (TMPDIR, which the sandbox makes empty for each run), `run` copies package.json and each source to
//! `work/<path>` (a file 0644, or 0755 when it has an execute bit; a directory with everything below it), links `node_modules` beside
//! package.json to TREE's, and checks that each command's program is `node` or a bin of that `node_modules/.bin` before it starts any. A
//! bin is run as `NODE <bin>`, never by its `#!` line: the sandbox has no `/usr/bin/env`. Each command runs in package.json's directory,
//! its standard input empty, with HOME and TMPDIR empty directories of the scratch, TZ=UTC, a PATH of NODE's directory and the
//! `node_modules/.bin`, and an LD_LIBRARY_PATH of the `lib` beside NODE's directory (the pinned node toolchain, rules/npm/node.bzl, is
//! `bin/node` with the libraries it loads in `lib/`), then its own assignments; nothing is inherited. The first command that does not exit 0 ends the run with its
//! status. With `--out`, the directory NAME beside package.json is copied to DIR once every command passed. The copy is removed on every
//! path.
//!
//! Exit status: 0 passed; a failed command's own status (128 + the signal when a signal ended it); 1 for a refusal of the tree or the
//! script's result; 2 for a malformed command line. Each refusal is one line on the writer, starting `npm_run: `.

const std = @import("std");
const Allocator = std.mem.Allocator;
const S = std.posix.S;

/// One command of the script.
pub const Command = struct {
    /// The script of package.json it comes from (`pretest`, `test`, `posttest`), named in messages.
    script: []const u8,
    /// Its own `NAME=value` assignments, given to it alone.
    env: []const []const u8,
    /// The program and its arguments, as the script wrote them: never empty.
    argv: []const []const u8,
};

/// `--out NAME DIR`: the directory NAME beside package.json is the result, copied to DIR.
pub const Out = struct { name: []const u8, dir: []const u8 };

pub const Spec = struct {
    /// The working directory, absolute: package.json and the sources are below it.
    root: []const u8,
    /// The node executable, absolute.
    node: []const u8,
    /// The output of `npm_modules`, absolute: it holds `node_modules`, or nothing when the lockfile installs nothing.
    tree: []const u8,
    /// package.json, below `root`; its directory is where the commands run.
    package_json: []const u8,
    /// The script the target names.
    script: []const u8,
    out: ?Out = null,
    srcs: []const []const u8 = &.{},
    commands: []const Command,
};

/// A command line read: the spec, or the message of what is wrong with it.
pub const Parsed = union(enum) { spec: Spec, usage: []const u8 };

/// The flags that take one value and are given once, in `Parsed` order.
const single = [_][]const u8{ "--node", "--tree", "--package-json", "--script" };

/// Reads the arguments after the program's name; `cwd` (absolute) is what relative paths are made absolute against. It allocates in `a`
/// and frees nothing.
pub fn parse(a: Allocator, args: []const []const u8, cwd: []const u8) Allocator.Error!Parsed {
    var one = [_]?[]const u8{null} ** single.len;
    var out: ?Out = null;
    var srcs = std.ArrayList([]const u8).empty;
    var commands = std.ArrayList(Command).empty;
    var i: usize = 0;
    while (i < args.len) {
        const flag = args[i];
        i += 1;
        if (std.mem.eql(u8, flag, "--command")) {
            switch (try command(a, args, &i)) {
                .command => |c| try commands.append(a, c),
                .usage => |m| return .{ .usage = m },
            }
        } else if (std.mem.eql(u8, flag, "--out")) {
            if (args.len - i < 2) return usage(a, &.{"--out needs a name and a directory"});
            if (out != null) return usage(a, &.{"--out is given twice"});
            out = .{ .name = args[i], .dir = args[i + 1] };
            i += 2;
        } else {
            const k = indexOf(flag) orelse return usage(a, &.{ "unknown flag \"", flag, "\"" });
            if (i == args.len) return usage(a, &.{ flag, " needs a value" });
            if (k == single.len) {
                try srcs.append(a, args[i]);
            } else {
                if (one[k] != null) return usage(a, &.{ flag, " is given twice" });
                one[k] = args[i];
            }
            i += 1;
        }
    }
    for (one, single) |v, name| if (v == null) return usage(a, &.{ name, " is missing" });
    if (commands.items.len == 0) return usage(a, &.{"no --command"});
    if (!below(one[2].?)) return usage(a, &.{ "--package-json \"", one[2].?, "\" is not a path below the working directory" });
    for (srcs.items) |p| if (!below(p)) return usage(a, &.{ "--src \"", p, "\" is not a path below the working directory" });
    if (out) |*o| {
        if (!below(o.name)) return usage(a, &.{ "--out \"", o.name, "\" is not a path below package.json's directory" });
        o.dir = try std.fs.path.resolve(a, &.{ cwd, o.dir });
    }
    return .{ .spec = .{
        .root = cwd,
        .node = try std.fs.path.resolve(a, &.{ cwd, one[0].? }),
        .tree = try std.fs.path.resolve(a, &.{ cwd, one[1].? }),
        .package_json = one[2].?,
        .script = one[3].?,
        .out = out,
        .srcs = srcs.items,
        .commands = commands.items,
    } };
}

/// The index of a flag that takes one value in `single`, `single.len` for `--src`, or null.
fn indexOf(flag: []const u8) ?usize {
    for (single ++ [_][]const u8{"--src"}, 0..) |name, k| if (std.mem.eql(u8, name, flag)) return k;
    return null;
}

fn usage(a: Allocator, parts: []const []const u8) Allocator.Error!Parsed {
    return .{ .usage = try std.mem.concat(a, u8, parts) };
}

/// Whether `p` names something below a directory: not empty, not absolute, no `..`.
fn below(p: []const u8) bool {
    if (p.len == 0 or p[0] == '/') return false;
    var it = std.mem.splitScalar(u8, p, '/');
    while (it.next()) |part| if (std.mem.eql(u8, part, "..")) return false;
    return true;
}

const CommandRead = union(enum) { command: Command, usage: []const u8 };

/// Reads `SCRIPT NENV NARGV ENV.. ARGV..` at `i.*`, moving `i.*` past it.
fn command(a: Allocator, args: []const []const u8, i: *usize) Allocator.Error!CommandRead {
    const bad = struct {
        fn of(al: Allocator, parts: []const []const u8) Allocator.Error!CommandRead {
            return .{ .usage = try std.mem.concat(al, u8, parts) };
        }
    }.of;
    if (args.len - i.* < 3) return bad(a, &.{"--command needs a script and two counts"});
    const script = args[i.*];
    var counts: [2]usize = undefined;
    for (&counts, args[i.* + 1 .. i.* + 3]) |*c, text| c.* = std.fmt.parseInt(usize, text, 10) catch return bad(a, &.{ "--command: \"", text, "\" is not a count" });
    i.* += 3;
    const rest = args.len - i.*;
    if (counts[0] > rest or counts[1] > rest - counts[0]) return bad(a, &.{"--command: the counts run past the end of the command line"});
    if (counts[1] == 0) return bad(a, &.{"--command: no program"});
    const env = args[i.* .. i.* + counts[0]];
    for (env) |e| if ((std.mem.indexOfScalar(u8, e, '=') orelse 0) == 0) return bad(a, &.{ "--command: \"", e, "\" is not NAME=value" });
    const argv = args[i.* + counts[0] .. i.* + counts[0] + counts[1]];
    i.* += counts[0] + counts[1];
    return .{ .command = .{ .script = script, .env = env, .argv = argv } };
}

/// Every call this program makes to the operating system. `fail_at` fails the call of that number (counting from 0) with
/// `error.Injected` instead of making it: the tests fail each call in turn, so that every way out of `run` is taken. It is null in the
/// program.
pub const Io = struct {
    fail_at: ?usize = null,
    calls: usize = 0,

    fn tick(io: *Io) error{Injected}!void {
        defer io.calls += 1;
        if (io.fail_at) |n| if (n == io.calls) return error.Injected;
    }

    fn makePath(io: *Io, p: []const u8) !void {
        try io.tick();
        return std.fs.cwd().makePath(p);
    }

    fn deleteTree(io: *Io, p: []const u8) !void {
        try io.tick();
        return std.fs.cwd().deleteTree(p);
    }

    /// The status of `p` itself, a link not followed.
    fn lstat(io: *Io, p: []const u8) !std.posix.Stat {
        try io.tick();
        return std.posix.fstatat(std.posix.AT.FDCWD, p, std.posix.AT.SYMLINK_NOFOLLOW);
    }

    fn copyFile(io: *Io, from: []const u8, to: []const u8, mode: std.fs.File.Mode) !void {
        try io.tick();
        return std.fs.cwd().copyFile(from, std.fs.cwd(), to, .{ .override_mode = mode });
    }

    fn openDir(io: *Io, p: []const u8) !std.fs.Dir {
        try io.tick();
        return std.fs.cwd().openDir(p, .{ .iterate = true });
    }

    fn next(io: *Io, w: *std.fs.Dir.Walker) !?std.fs.Dir.Walker.Entry {
        try io.tick();
        return w.next();
    }

    fn symLink(io: *Io, target: []const u8, link: []const u8) !void {
        try io.tick();
        return std.fs.cwd().symLink(target, link, .{ .is_directory = true });
    }

    fn access(io: *Io, p: []const u8) !void {
        try io.tick();
        return std.fs.cwd().access(p, .{});
    }

    fn spawn(io: *Io, a: Allocator, argv: []const []const u8, cwd: []const u8, env: *const std.process.EnvMap) !std.process.Child.Term {
        try io.tick();
        var child = std.process.Child.init(argv, a);
        child.cwd = cwd;
        child.env_map = env;
        child.stdin_behavior = .Ignore;
        child.stdout_behavior = .Inherit;
        child.stderr_behavior = .Inherit;
        return child.spawnAndWait();
    }
};

/// Writes `npm_run: <parts>` and a newline, in one write, and gives `code`.
fn say(a: Allocator, w: *std.Io.Writer, parts: []const []const u8, code: u8) !u8 {
    try w.writeAll(try std.mem.concat(a, u8, &.{ "npm_run: ", try std.mem.concat(a, u8, parts), "\n" }));
    return code;
}

/// The program's entry once main has its arguments: `args` after the program's name, `tmpdir` the scratch directory (TMPDIR), `cwd` the
/// working directory (absolute). Like `parse` and `run`, it allocates in `a` and frees nothing: hand it an arena.
pub fn main(a: Allocator, args: []const []const u8, tmpdir: ?[]const u8, cwd: []const u8, io: *Io, w: *std.Io.Writer) !u8 {
    const spec = switch (try parse(a, args, cwd)) {
        .spec => |s| s,
        .usage => |m| return say(a, w, &.{m}, 2),
    };
    const scratch = tmpdir orelse return say(a, w, &.{"TMPDIR is not set: it names the scratch directory"}, 2);
    return run(a, spec, try std.fs.path.resolve(a, &.{ cwd, scratch }), io, w);
}

/// Runs the commands of `spec` in a copy made in `scratch` (absolute), as the file comment says, and gives the exit status. It allocates
/// in `a` and frees nothing.
pub fn run(a: Allocator, spec: Spec, scratch: []const u8, io: *Io, w: *std.Io.Writer) !u8 {
    var dirs: [3][]const u8 = undefined;
    for (&dirs, [_][]const u8{ "work", "home", "tmp" }) |*d, name| d.* = try std.fs.path.join(a, &.{ scratch, name });
    defer remove(io, &dirs);
    for (dirs) |d| {
        try io.deleteTree(d);
        try io.makePath(d);
    }
    const work = dirs[0];
    const pkg = try std.fs.path.join(a, &.{ work, std.fs.path.dirname(spec.package_json) orelse "" });

    const sources = try a.alloc([]const u8, 1 + spec.srcs.len);
    sources[0] = spec.package_json;
    @memcpy(sources[1..], spec.srcs);
    for (sources) |p| {
        const from = try std.fs.path.join(a, &.{ spec.root, p });
        const to = try std.fs.path.join(a, &.{ work, p });
        if (try copy(a, io, from, to, p, w)) |code| return code;
    }

    try io.makePath(pkg);
    const modules = try std.fs.path.join(a, &.{ spec.tree, "node_modules" });
    var linked = true;
    io.access(modules) catch |e| switch (e) {
        error.FileNotFound => linked = false,
        else => return e,
    };
    const bin = try std.fs.path.join(a, &.{ pkg, "node_modules", ".bin" });
    if (linked) try io.symLink(modules, try std.fs.path.join(a, &.{ pkg, "node_modules" }));

    // Every program is found before any command starts.
    const argvs = try a.alloc([]const []const u8, spec.commands.len);
    for (spec.commands, argvs) |c, *argv| {
        argv.* = try resolve(a, io, spec.node, bin, c.argv) orelse
            return say(a, w, &.{ "\"", c.argv[0], "\" in the script \"", c.script, "\" is not node or a bin of node_modules/.bin" }, 1);
    }

    const path = try std.mem.concat(a, u8, &.{ std.fs.path.dirname(spec.node) orelse "/", ":", bin });
    const libs = try std.fs.path.resolve(a, &.{ spec.node, "..", "..", "lib" });
    for (spec.commands, argvs) |c, argv| {
        var env = std.process.EnvMap.init(a);
        try env.put("HOME", dirs[1]);
        try env.put("TMPDIR", dirs[2]);
        try env.put("TZ", "UTC");
        try env.put("PATH", path);
        try env.put("LD_LIBRARY_PATH", libs);
        for (c.env) |e| {
            var it = std.mem.splitScalar(u8, e, '=');
            try env.put(it.first(), it.rest());
        }
        switch (try io.spawn(a, argv, pkg, &env)) {
            .Exited => |code| if (code != 0) {
                var n: [4]u8 = undefined;
                return say(a, w, &.{ "the script \"", c.script, "\" failed: ", c.argv[0], " exited ", decimal(&n, code) }, code);
            },
            .Signal, .Stopped, .Unknown => |sig| {
                var n: [10]u8 = undefined;
                return say(a, w, &.{ "the script \"", c.script, "\" failed: ", c.argv[0], " was killed by signal ", decimal(&n, sig) }, @intCast(@min(128 + @as(u64, sig), 255)));
            },
        }
    }

    const o = spec.out orelse return 0;
    const made = try std.fs.path.join(a, &.{ pkg, o.name });
    const st = io.lstat(made) catch |e| switch (e) {
        error.FileNotFound => return wroteNo(a, w, spec.script, o.name),
        else => return e,
    };
    if (!S.ISDIR(st.mode)) return wroteNo(a, w, spec.script, o.name);
    try io.makePath(o.dir);
    return try copyTree(a, io, made, o.dir, o.name, w) orelse 0;
}

/// Removes the copy, its home and its tmp; what cannot be removed stays, as the scratch directory is the sandbox's to clear.
fn remove(io: *Io, dirs: []const []const u8) void {
    for (dirs) |d| io.deleteTree(d) catch {};
}

fn wroteNo(a: Allocator, w: *std.Io.Writer, script: []const u8, name: []const u8) !u8 {
    return say(a, w, &.{ "the script \"", script, "\" passed but wrote no ", name, "/" }, 1);
}

/// `n` in decimal, in `buf`.
fn decimal(buf: []u8, n: u64) []const u8 {
    return buf[0..std.fmt.printInt(buf, n, 10, .lower, .{})];
}

/// The argv that runs `argv`: `node` as NODE, a bin of `bin` as NODE and the bin's path; null for any other program.
fn resolve(a: Allocator, io: *Io, node: []const u8, bin: []const u8, argv: []const []const u8) !?[]const []const u8 {
    const name = argv[0];
    var file: ?[]const u8 = null;
    if (!std.mem.eql(u8, name, "node")) {
        if (std.mem.indexOfScalar(u8, name, '/') != null or std.mem.eql(u8, name, ".") or std.mem.eql(u8, name, "..")) return null;
        const at = try std.fs.path.join(a, &.{ bin, name });
        io.access(at) catch |e| switch (e) {
            error.FileNotFound => return null,
            else => return e,
        };
        file = at;
    }
    const lead: usize = if (file == null) 1 else 2;
    const out = try a.alloc([]const u8, lead + argv.len - 1);
    out[0] = node;
    if (file) |f| out[1] = f;
    @memcpy(out[lead..], argv[1..]);
    return out;
}

/// The mode a copied file gets: 0755 when any execute bit of `mode` is set, else 0644.
fn modeOf(mode: u32) std.fs.File.Mode {
    return if (mode & 0o111 != 0) 0o755 else 0o644;
}

/// Copies the file or the directory at `from` to `to`; a status and its message when it is neither. `shown` names it in the message.
fn copy(a: Allocator, io: *Io, from: []const u8, to: []const u8, shown: []const u8, w: *std.Io.Writer) !?u8 {
    const st = try io.lstat(from);
    if (S.ISDIR(st.mode)) return copyTree(a, io, from, to, shown, w);
    if (!S.ISREG(st.mode)) return try notFile(a, w, shown);
    try io.makePath(std.fs.path.dirname(to).?);
    try io.copyFile(from, to, modeOf(st.mode));
    return null;
}

fn notFile(a: Allocator, w: *std.Io.Writer, shown: []const u8) !u8 {
    return say(a, w, &.{ "\"", shown, "\" is not a file or a directory; only those are copied" }, 1);
}

/// Copies everything below the directory `from` to `to`, made.
fn copyTree(a: Allocator, io: *Io, from: []const u8, to: []const u8, shown: []const u8, w: *std.Io.Writer) !?u8 {
    try io.makePath(to);
    var dir = try io.openDir(from);
    defer dir.close();
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (try io.next(&walker)) |e| {
        const target = try std.fs.path.join(a, &.{ to, e.path });
        switch (e.kind) {
            .directory => try io.makePath(target),
            .file => {
                const source = try std.fs.path.join(a, &.{ from, e.path });
                try io.copyFile(source, target, modeOf((try io.lstat(source)).mode));
            },
            else => return try notFile(a, w, try std.fs.path.join(a, &.{ shown, e.path })),
        }
    }
    return null;
}
