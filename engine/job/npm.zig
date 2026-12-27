//! The npm actions of the executor (executor.zig): `npm_unpack` and `npm_tree`, which run in-process, and `npm_scripts`, which runs its
//! commands in the sandbox; as `ctx.actions.npm_unpack`, `ctx.actions.npm_tree` and `ctx.actions.npm_scripts` register them
//! (engine/actions/npm.zig; docs/design/npm-from-package-lock.md, sections 4 and 5). Each gives one directory output, built with the
//! executor's `Building` and hashed with its `Hashed`; a refusal is `error.NpmRefused` with its words in `Failure.message`, each of them
//! `<name>@<version>: ...` for a tarball or a package's scripts and `npm_tree: ...` for a tree.
//!
//! **npm_unpack** unpacks its one input, a gzip tar, as npm does:
//!
//! - the first name of every entry's path is dropped, whatever it is (`package/`, `delta-1.0.0/`); an entry with no name after it is
//!   skipped. A path that starts with `/` is refused, and so is one with a `..` name; empty and `.` names are dropped;
//! - a directory entry makes a directory, a file's directories are made as needed, and every directory is mode 0o755;
//! - a file is mode 0o644, with its executable bits (0o111) as the header gave them; so 0o700 is 0o744 and 0o600 is 0o644;
//! - a symbolic link is dropped, and so is any other kind of entry (a hard link);
//! - a later file at a path replaces the earlier; a path that is a file in one entry and a directory in another, or a file below a
//!   file, is refused;
//! - the package.json at the root must be a JSON object whose string `name` and `version` are the action's.
//!
//! Each file's bytes are stored as a blob. The tarball is read whole and inflated whole.
//!
//! **npm_tree** lays out the tree as `npm ci --ignore-scripts` does, and reads no file's bytes. Each package with an input is placed as
//! that input's directory, by its digest, in the order of its path's depth (a package nested below another is placed after it, and a
//! directory below a placed one is read from its folder record, `trees/<digest>`, only when the tree needs an entry in it). A bundled
//! package (no input) is a directory the tarball above it shipped, and must hold a package.json. Each link to a workspace member is a
//! symbolic link at its path whose text is the member's directory relative to the link's directory, as npm writes it
//! (`node_modules/@s/m` to `packages/m` is `../../packages/m`); it is made after the packages, so nothing may be at its path, and the
//! member's files are not in the tree (the link resolves where the tree is placed beside them). Then, for each package in the record's
//! order, each bin whose file is a file of the tree is made mode 0o755 and linked in the `.bin` directory of its `node_modules`
//! (`../<path below it>/<file>`); a bin naming no file makes no link, and a name taken in `.bin` keeps the link it has, so the first
//! package's wins. Only the directories that changed have new folder records.
//!
//! **npm_scripts** runs the install scripts of the package at `path` of its first input, a tree, with node, its second (a directory
//! holding `bin/node` and `lib`, the libraries it links beyond the C library), in the sandbox the executor was handed. Before anything runs:
//!
//! - a `binding.gyp` in the package's directory, or a script that names `node-gyp`, is refused: `<name> builds native code with
//!   node-gyp; that needs a pinned C toolchain and node headers, which these rules do not have` (docs/design/npm-from-package-lock.md,
//!   section 5);
//! - its package.json's `preinstall`, `install` and `postinstall` (engine/npm_lock's `script.lifecycle`: an empty one is none) are read
//!   without a shell (`script.read`, which also refuses `npm` and `npx`), each refusal by its words;
//! - each command's program is resolved: `node` is `<node>/bin/node`, another name the first `<name>` in the `.bin` directories the
//!   package sees (its own `node_modules/.bin`, then that of each `node_modules` it is below, nearest first), run as
//!   `<node>/bin/node <link>`, the link's path from the package's directory; a program found nowhere, or named by a path, is refused.
//!
//! Then each command runs in a fresh sandbox, in order (preinstall, install, postinstall; the commands of one script in their order): its
//! inputs the tree and node, its working directory the package's directory, which alone it may write (`Request.writable`), starting as
//! the last command left it; its environment `PATH` (node's `bin`, then the `.bin` directories, each from the package's directory),
//! `LD_LIBRARY_PATH` (node's `lib`, from there too), `TZ=UTC`, then the command's own `NAME=value` words. A command that does not exit 0 ends the action: no later command runs. Once the
//! last one ran, the output is the package's directory as the commands left it (rules/npm's `npm_modules` puts it in the tree with an
//! `npm_tree`). A package with none of the three scripts gives its directory unchanged, and nothing runs.

const std = @import("std");
const Allocator = std.mem.Allocator;
const ObjectStore = @import("buck2_graph").graph.ObjectStore;
const record = @import("actions").record;
const store = @import("store");
const tstr = store.tstr;
const records = store.records;
const script = @import("npm_lock").script;
const executor = @import("executor.zig");
const Failure = executor.Failure;
const Hashed = executor.Hashed;
const Building = executor.Building;
const Node = executor.Node;
const Mode = executor.Mode;

/// Gives `failure` the words `parts` make, one after another, and is `error.NpmRefused`. The words are parts, not a format, so that one
/// function, and not one for each message, makes them.
fn refuseAs(a: Allocator, failure: *Failure, parts: []const []const u8) anyerror {
    failure.message = try std.mem.concat(a, u8, parts);
    return error.NpmRefused;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// npm_unpack.

/// An unpack on its way: the directory built so far and the bytes of the package.json at its root.
const Unpacker = struct {
    a: Allocator,
    u: record.NpmUnpack,
    failure: *Failure,
    root: *Building,
    pkg_json: ?[]const u8 = null,

    /// Refuses with `<name>@<version>: ` and the words `parts` make.
    fn refuse(c: *Unpacker, parts: []const []const u8) anyerror {
        const head: []const []const u8 = &.{ c.u.name, "@", c.u.version, ": " };
        return refuseAs(c.a, c.failure, try std.mem.concat(c.a, []const u8, &.{ head, parts }));
    }

    /// The directory at `names` below the root, made (and its parents) when it is not there. A file on the way is refused.
    fn dirAt(c: *Unpacker, names: []const []const u8) anyerror!*Building {
        var at = c.root;
        for (names, 1..) |n, i| {
            const slot = at.find(n) orelse {
                const d = try c.a.create(Building);
                d.* = .{};
                try at.slots.append(c.a, .{ .name = try c.a.dupe(u8, n), .node = .{ .dir = d } });
                at = d;
                continue;
            };
            if (slot.* != .dir) return c.conflict(names[0..i]);
            at = slot.dir;
        }
        return at;
    }

    /// Puts a file of `bytes` at `names`, whose header mode is `mode`; it replaces a file there.
    fn putFile(c: *Unpacker, h: *Hashed, names: []const []const u8, mode: u32, bytes: []const u8) anyerror!void {
        const dir = try c.dirAt(names[0 .. names.len - 1]);
        const name = names[names.len - 1];
        const node = try h.blob(c.a, 0o644 | @as(Mode, @intCast(mode & 0o111)), bytes);
        if (dir.find(name)) |slot| {
            if (slot.* != .file) return c.conflict(names);
            slot.* = node;
        } else {
            try dir.slots.append(c.a, .{ .name = try c.a.dupe(u8, name), .node = node });
        }
        if (names.len == 1 and std.mem.eql(u8, name, "package.json")) c.pkg_json = bytes;
    }

    fn conflict(c: *Unpacker, names: []const []const u8) anyerror {
        return c.refuse(&.{ "the tarball holds `", try std.mem.join(c.a, "/", names), "` as a file and as a directory" });
    }
};

/// The bytes of the gzip stream `bytes`, inflated whole, as cli/src/git_archive.zig does: in the decompressor's direct mode (no window of
/// its own) into a writer that grows, since its buffered mode reaches an unreachable rebase in the 0.15 standard library once a
/// back-reference crosses the end of its window. A stream that is not gzip is the decompressor's error, by name.
fn gunzip(a: Allocator, bytes: []const u8) anyerror![]const u8 {
    var in: std.Io.Reader = .fixed(bytes);
    var gz = std.compress.flate.Decompress.init(&in, .gzip, &.{});
    var plain = std.Io.Writer.Allocating.init(a);
    _ = gz.reader.streamRemaining(&plain.writer) catch |e| switch (e) {
        error.WriteFailed => return error.OutOfMemory,
        // The decompressor sets `err` when it gives `ReadFailed`; were it ever unset, the read's own error is the cause given.
        error.ReadFailed => return gz.err orelse e,
    };
    return plain.written();
}

/// Unpacks the tarball of the action's one input into the directory output `o` (see the file comment).
pub fn unpack(a: Allocator, act: executor.Action, u: record.NpmUnpack, s: ObjectStore, h: *Hashed, o: record.Output, failure: *Failure) anyerror!void {
    if (act.inputs.len != 1) return error.InputsMismatch;
    const root = try a.create(Building);
    root.* = .{};
    var c: Unpacker = .{ .a = a, .u = u, .failure = failure, .root = root };
    const input = act.inputs[0];
    const tarball = switch (input.what) {
        .file => |b| b,
        else => return c.refuse(&.{"the tarball is not a file"}),
    };
    failure.path = input.path;
    const gz = (try records.get_blob(a, s, tarball)) orelse return error.InputMissing;
    failure.path = "";
    const plain = gunzip(a, gz) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => return c.refuse(&.{ "the tarball is not a gzip stream: ", @errorName(e) }),
    };

    var in: std.Io.Reader = .fixed(plain);
    var diagnostics: std.tar.Diagnostics = .{ .allocator = a };
    var it = std.tar.Iterator.init(&in, .{
        .file_name_buffer = try a.alloc(u8, 4096),
        .link_name_buffer = try a.alloc(u8, 4096),
        .diagnostics = &diagnostics,
    });
    var names: std.ArrayList([]const u8) = .empty;
    while (it.next() catch |e| return c.refuse(&.{ "the tarball is not a tar archive: ", @errorName(e) })) |f| {
        if (std.mem.startsWith(u8, f.name, "/")) return c.refuse(&.{ "the tarball holds the absolute path `", f.name, "`" });
        const trimmed = std.mem.trimRight(u8, f.name, "/");
        const slash = std.mem.indexOfScalar(u8, trimmed, '/') orelse continue;
        names.clearRetainingCapacity();
        var parts = std.mem.splitScalar(u8, trimmed[slash + 1 ..], '/');
        while (parts.next()) |n| {
            if (n.len == 0 or std.mem.eql(u8, n, ".")) continue;
            if (std.mem.eql(u8, n, "..")) return c.refuse(&.{ "the tarball holds the path `", f.name, "`, which climbs out of the package" });
            try names.append(a, n);
        }
        if (names.items.len == 0) continue;
        switch (f.kind) {
            .sym_link => {},
            .directory => _ = try c.dirAt(names.items),
            .file => {
                const bytes = it.reader.take(@intCast(f.size)) catch |e| return c.refuse(&.{ "the tarball is not a tar archive: ", @errorName(e) });
                it.unread_file_bytes = 0;
                try c.putFile(h, names.items, f.mode, bytes);
            },
        }
    }

    const text = c.pkg_json orelse return c.refuse(&.{"the tarball has no package.json"});
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch |e| switch (e) {
        error.OutOfMemory => return e,
        else => return c.refuse(&.{"the tarball's package.json is not a JSON object with a string name and version"}),
    };
    const given = nameAndVersion(parsed) orelse return c.refuse(&.{"the tarball's package.json is not a JSON object with a string name and version"});
    if (!std.mem.eql(u8, given[0], u.name) or !std.mem.eql(u8, given[1], u.version)) {
        return c.refuse(&.{ "the tarball's package.json names ", given[0], "@", given[1] });
    }
    try h.output(a, o, .{ .dir = root }, failure);
}

/// The `name` and `version` of a package.json that is an object whose two are strings.
fn nameAndVersion(v: std.json.Value) ?[2][]const u8 {
    if (v != .object) return null;
    const n = v.object.get("name") orelse return null;
    const ver = v.object.get("version") orelse return null;
    if (n != .string or ver != .string) return null;
    return .{ n.string, ver.string };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// npm_tree.

/// A tree on its way: the root of the output, with the directories placed in it as stored digests until an entry in one is needed.
const Tree = struct {
    a: Allocator,
    s: ObjectStore,
    failure: *Failure,
    root: *Building,

    /// Refuses with `npm_tree: ` and the words `parts` make.
    fn refuse(t: *Tree, parts: []const []const u8) anyerror {
        const head: []const []const u8 = &.{"npm_tree: "};
        return refuseAs(t.a, t.failure, try std.mem.concat(t.a, []const u8, &.{ head, parts }));
    }

    fn collision(t: *Tree, path: []const u8) anyerror {
        return t.refuse(&.{ "the package at `", path, "` meets what the tarball of a package above it holds there" });
    }

    /// Makes the link at `path` to the directory `target` (see the file comment): nothing may be there, and no file or link on the way.
    fn link(t: *Tree, path: []const u8, target: []const u8) anyerror!void {
        const at = (try t.spot(path, true)) orelse return t.linkCollision(path);
        if (at.dir.find(at.name) != null) return t.linkCollision(path);
        try at.dir.slots.append(t.a, .{ .name = at.name, .node = .{ .symlink = try relative(t.a, path, target) } });
    }

    fn linkCollision(t: *Tree, path: []const u8) anyerror {
        return t.refuse(&.{ "the link at `", path, "` meets a package of the tree there" });
    }

    /// The directory `digest` as a `Building`, read from its folder record; `path` is where it is, for an error.
    fn expand(t: *Tree, digest: executor.Digest, path: []const u8) anyerror!*Building {
        const key = tstr.keyOf(digest);
        const bytes = t.s.get(t.a, &key) catch |e| {
            if (e != error.NotFound) return e;
            t.failure.path = path;
            return error.InputMissing;
        };
        const rec = try tstr.parse(t.a, bytes);
        const b = try t.a.create(Building);
        b.* = .{ .mode = rec.mode };
        for (rec.children) |ch| try b.slots.append(t.a, .{ .name = ch.name(), .node = switch (ch) {
            .file => |f| .{ .file = .{ .mode = f.mode, .blob = .{ .size = f.size, .sha256 = f.sha256 } } },
            .dir => |d| .{ .tree = d.digest },
            .symlink => |l| .{ .symlink = l.target },
        } });
        return b;
    }

    /// The directory at `path` below the root, a stored one expanded on the way and, with `make`, a missing one made. Null when a name
    /// is not there (and `make` is not), or a file or link is.
    fn dirAt(t: *Tree, path: []const u8, make: bool) anyerror!?*Building {
        var at = t.root;
        var names = std.mem.splitScalar(u8, path, '/');
        while (names.next()) |n| {
            const slot = at.find(n) orelse {
                if (!make) return null;
                const d = try t.a.create(Building);
                d.* = .{};
                try at.slots.append(t.a, .{ .name = n, .node = .{ .dir = d } });
                at = d;
                continue;
            };
            switch (slot.*) {
                .dir => |d| at = d,
                .tree => |digest| {
                    at = try t.expand(digest, path[0 .. (names.index orelse path.len + 1) - 1]);
                    slot.* = .{ .dir = at };
                },
                .file, .symlink => return null,
            }
        }
        return at;
    }

    const Spot = struct { dir: *Building, name: []const u8 };

    /// Where the entry at `path` is, or would be: its directory (see `dirAt`) and its name.
    fn spot(t: *Tree, path: []const u8, make: bool) anyerror!?Spot {
        const slash = std.mem.lastIndexOfScalar(u8, path, '/') orelse return .{ .dir = t.root, .name = path };
        const dir = (try t.dirAt(path[0..slash], make)) orelse return null;
        return .{ .dir = dir, .name = path[slash + 1 ..] };
    }

    /// Places the directory `digest` at `path`: nothing may be there, and no file or link on the way.
    fn place(t: *Tree, path: []const u8, digest: executor.Digest) anyerror!void {
        const at = (try t.spot(path, true)) orelse return t.collision(path);
        if (at.dir.find(at.name) != null) return t.collision(path);
        try at.dir.slots.append(t.a, .{ .name = at.name, .node = .{ .tree = digest } });
    }

    /// The node of the file at `path`, null when what is there is not a file or nothing is.
    fn fileAt(t: *Tree, path: []const u8) anyerror!?*Node {
        const at = (try t.spot(path, false)) orelse return null;
        const node = at.dir.find(at.name) orelse return null;
        return if (node.* == .file) node else null;
    }

    /// Links the bin `name` of the package at `path` to `file`, which is a file of the tree: its mode is 0o755, and its link in the `.bin`
    /// of the package's `node_modules` is made unless something is there.
    fn bin(t: *Tree, path: []const u8, name: []const u8, file: []const u8) anyerror!void {
        const target = (try t.fileAt(try std.fmt.allocPrint(t.a, "{s}/{s}", .{ path, file }))) orelse return;
        target.file.mode = 0o755;
        const nm = nodeModulesEnd(path) orelse {
            t.failure.path = path;
            return error.BadOutputEntry;
        };
        const dir = (try t.dirAt(try std.fmt.allocPrint(t.a, "{s}/.bin", .{path[0..nm]}), true)) orelse return;
        if (dir.find(name) != null) return;
        try dir.slots.append(t.a, .{ .name = name, .node = .{ .symlink = try std.fmt.allocPrint(t.a, "../{s}/{s}", .{ path[nm + 1 ..], file }) } });
    }
};

/// The offset where the last `node_modules` name of `path` ends, not counting its last name: the path of the directory the package at
/// `path` is installed in, if there is one.
fn nodeModulesEnd(path: []const u8) ?usize {
    var end: ?usize = null;
    var at: usize = 0;
    var names = std.mem.splitScalar(u8, path, '/');
    var n = names.first();
    // Each name but the last: the one `next` gives is the name after `n`.
    while (names.next()) |after| {
        if (std.mem.eql(u8, n, "node_modules")) end = at + n.len;
        at += n.len + 1;
        n = after;
    }
    return end;
}

/// The text of a link at `path` to the directory `target`, both below the tree's root (`target` `""` for the root): the names of the
/// link's directory that `target` does not share climbed with `..`, then the rest of `target`; `.` when nothing is left.
fn relative(a: Allocator, path: []const u8, target: []const u8) Allocator.Error![]const u8 {
    var from: std.ArrayList([]const u8) = .empty;
    var to: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |n| try from.append(a, n);
    _ = from.pop();
    if (target.len != 0) {
        it = std.mem.splitScalar(u8, target, '/');
        while (it.next()) |n| try to.append(a, n);
    }
    var common: usize = 0;
    while (common < from.items.len and common < to.items.len and std.mem.eql(u8, from.items[common], to.items[common])) common += 1;
    var parts: std.ArrayList([]const u8) = .empty;
    for (from.items[common..]) |_| try parts.append(a, "..");
    try parts.appendSlice(a, to.items[common..]);
    if (parts.items.len == 0) return ".";
    return std.mem.join(a, "/", parts.items);
}

/// A package to place: its path, its input and the number of names above its last.
const Placed = struct { path: []const u8, input: u32, depth: usize };

fn shallower(_: void, x: Placed, y: Placed) bool {
    return x.depth < y.depth;
}

/// Lays out the tree of `t` into the directory output `o` (see the file comment).
pub fn tree(a: Allocator, act: executor.Action, t: record.NpmTree, s: ObjectStore, h: *Hashed, o: record.Output, failure: *Failure) anyerror!void {
    const root = try a.create(Building);
    root.* = .{};
    var tr: Tree = .{ .a = a, .s = s, .failure = failure, .root = root };
    var placed: std.ArrayList(Placed) = .empty;
    for (t.packages) |p| {
        failure.path = p.path;
        if (!executor.belowRoot(p.path)) return error.BadOutputEntry;
        if (p.input) |i| try placed.append(a, .{ .path = p.path, .input = i, .depth = std.mem.count(u8, p.path, "/") });
    }
    for (t.links) |l| {
        failure.path = l.path;
        if (!executor.belowRoot(l.path) or (l.target.len != 0 and !executor.belowRoot(l.target))) return error.BadOutputEntry;
    }
    // Stable: packages of one depth are placed in the record's order.
    std.mem.sort(Placed, placed.items, {}, shallower);
    for (placed.items) |p| {
        const input = act.inputs[p.input];
        switch (input.what) {
            .directory => |d| try tr.place(p.path, d),
            else => return tr.refuse(&.{ "the package at `", p.path, "` is not a directory" }),
        }
    }
    for (t.links) |l| try tr.link(l.path, l.target);
    for (t.packages) |p| {
        if (p.input != null) continue;
        const at = try std.fmt.allocPrint(a, "{s}/package.json", .{p.path});
        if (try tr.fileAt(at) == null) {
            return tr.refuse(&.{ "`", p.path, "` is bundled, and the tarball of the package it is below has no `", at, "`" });
        }
    }
    for (t.packages) |p| for (p.bin) |b| {
        failure.path = p.path;
        if (!tstr.isValidName(b.key) or !executor.belowRoot(b.value)) return error.BadOutputEntry;
        try tr.bin(p.path, b.key, b.value);
    };
    failure.path = "";
    try h.output(a, o, .{ .dir = root }, failure);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// npm_scripts.

/// What follows the package's name when npm would build it with node-gyp (docs/design/npm-from-package-lock.md, section 5).
const node_gyp = " builds native code with node-gyp; that needs a pinned C toolchain and node headers, which these rules do not have";

/// One command to run: its words, the program a path below the root, and its environment.
const Step = struct { argv: []const []const u8, env: []const record.Pair };

/// The install scripts of one package on their way: the tree and node are the action's two inputs, `dir` the package's directory below
/// the root (the tree's path, then the package's).
const Scripts = struct {
    a: Allocator,
    s: ObjectStore,
    x: record.NpmScripts,
    failure: *Failure,
    tree: executor.Input,
    node: executor.Input,
    dir: []const u8 = "",

    /// Refuses with `<name>@<version>: ` and the words `parts` make.
    fn refuse(c: *Scripts, parts: []const []const u8) anyerror {
        const head: []const []const u8 = &.{ c.x.name, "@", c.x.version, ": " };
        return refuseAs(c.a, c.failure, try std.mem.concat(c.a, []const u8, &.{ head, parts }));
    }

    /// The folder record of the directory `digest`, which is at `path` below the root, for an error.
    fn folder(c: *Scripts, digest: executor.Digest, path: []const u8) anyerror!tstr.Record {
        const key = tstr.keyOf(digest);
        const bytes = c.s.get(c.a, &key) catch |e| {
            if (e != error.NotFound) return e;
            c.failure.path = path;
            return error.InputMissing;
        };
        return tstr.parse(c.a, bytes);
    }

    /// The digest of the directory at `path` below the tree, or null when a name of it is not there or is not a directory.
    fn dirAt(c: *Scripts, root: executor.Digest, path: []const u8) anyerror!?executor.Digest {
        var at = root;
        var walked = c.tree.path;
        var names = std.mem.splitScalar(u8, path, '/');
        while (names.next()) |n| {
            const child = (try c.folder(at, walked)).child(n) orelse return null;
            if (child != .dir) return null;
            at = child.dir.digest;
            walked = try std.fmt.allocPrint(c.a, "{s}/{s}", .{ walked, n });
        }
        return at;
    }

    /// The command `cmd` of the script `text` as it runs: `node` is the pinned node, and another program the first bin of its name in the
    /// `.bin` directories `bins` (below the tree, nearest first), run by node through its link. The environment is a `PATH` of node and
    /// `bins`, `LD_LIBRARY_PATH` naming node's `lib`, `TZ=UTC`, then the command's own assignments, each replacing a variable of its name.
    fn step(c: *Scripts, root: executor.Digest, text: []const u8, cmd: script.Command, bins: []const []const u8) anyerror!Step {
        const a = c.a;
        const node = try std.fmt.allocPrint(a, "{s}/bin/node", .{c.node.path});
        const program = cmd.argv[0];
        const argv = if (std.mem.eql(u8, program, "node")) try std.mem.concat(a, []const u8, &.{ &.{node}, cmd.argv[1..] }) else blk: {
            // A program named by a path is not looked for on PATH, and there is no shell to run it.
            const looked: []const []const u8 = if (std.mem.indexOfScalar(u8, program, '/') == null) bins else &.{};
            for (looked) |bin| {
                const d = try c.dirAt(root, bin) orelse continue;
                const entry = (try c.folder(d, try std.fmt.allocPrint(a, "{s}/{s}", .{ c.tree.path, bin }))).child(program) orelse continue;
                if (entry == .dir) continue;
                const link = try pathFrom(a, c.dir, try std.fmt.allocPrint(a, "{s}/{s}/{s}", .{ c.tree.path, bin, program }));
                break :blk try std.mem.concat(a, []const u8, &.{ &.{ node, link }, cmd.argv[1..] });
            }
            return c.refuse(&.{ "the script \"", text, "\" runs `", program, "`, which is neither node nor a bin in a node_modules/.bin the package sees" });
        };
        var path: std.ArrayList(u8) = .empty;
        try path.appendSlice(a, try pathFrom(a, c.dir, try std.fmt.allocPrint(a, "{s}/bin", .{c.node.path})));
        for (bins) |bin| try path.print(a, ":{s}", .{try pathFrom(a, c.dir, try std.fmt.allocPrint(a, "{s}/{s}", .{ c.tree.path, bin }))});
        var env: std.ArrayList(record.Pair) = .empty;
        const libs = try pathFrom(a, c.dir, try std.fmt.allocPrint(a, "{s}/lib", .{c.node.path}));
        try env.appendSlice(a, &.{ .{ .key = "PATH", .value = path.items }, .{ .key = "LD_LIBRARY_PATH", .value = libs }, .{ .key = "TZ", .value = "UTC" } });
        for (cmd.env) |v| {
            for (env.items) |*e| {
                if (std.mem.eql(u8, e.key, v.key)) {
                    e.value = v.value;
                    break;
                }
            } else try env.append(a, .{ .key = v.key, .value = v.value });
        }
        return .{ .argv = argv, .env = env.items };
    }
};

/// The `.bin` directories the package at `path` (below the tree) sees, nearest first, as npm puts them on `PATH`: its own
/// `node_modules/.bin`, then the `.bin` of each `node_modules` it is below, from the nearest.
fn binDirs(a: Allocator, path: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try out.append(a, try std.fmt.allocPrint(a, "{s}/node_modules/.bin", .{path}));
    var ends: std.ArrayList(usize) = .empty;
    var at: usize = 0;
    var names = std.mem.splitScalar(u8, path, '/');
    while (names.next()) |n| {
        at += n.len;
        if (std.mem.eql(u8, n, "node_modules")) try ends.append(a, at);
        at += 1;
    }
    var i = ends.items.len;
    while (i > 0) {
        i -= 1;
        try out.append(a, try std.fmt.allocPrint(a, "{s}/.bin", .{path[0..ends.items[i]]}));
    }
    return out.items;
}

/// The path of `to` from the directory `from`, both below one root: a `..` for each name of `from` past the names they share, then the
/// rest of `to`.
fn pathFrom(a: Allocator, from: []const u8, to: []const u8) Allocator.Error![]const u8 {
    var f = std.mem.splitScalar(u8, from, '/');
    var t = std.mem.splitScalar(u8, to, '/');
    var parts: std.ArrayList([]const u8) = .empty;
    var ups: usize = 0;
    var rest: std.ArrayList([]const u8) = .empty;
    var shared = true;
    while (true) {
        const x = f.next();
        const y = t.next();
        if (x == null and y == null) break;
        if (shared and x != null and y != null and std.mem.eql(u8, x.?, y.?)) continue;
        shared = false;
        if (x != null) ups += 1;
        if (y) |name| try rest.append(a, name);
    }
    for (0..ups) |_| try parts.append(a, "..");
    try parts.appendSlice(a, rest.items);
    return std.mem.join(a, "/", parts.items);
}

/// Runs the install scripts of the package `x.path` of the tree, the action's first input, with node, its second, in `sandbox`, and gives
/// the directory they leave as the directory output `o` (see the file comment). Gives the log of
/// the runs: their stdout and stderr one after another, and how the last one ended; when it did not exit 0, nothing is hashed into `h`.
pub fn scripts(a: Allocator, act: executor.Action, x: record.NpmScripts, s: ObjectStore, sandbox: executor.Sandbox, h: *Hashed, o: record.Output, failure: *Failure) anyerror!executor.Finished {
    if (act.inputs.len != 2) return error.InputsMismatch;
    var c: Scripts = .{ .a = a, .s = s, .x = x, .failure = failure, .tree = act.inputs[0], .node = act.inputs[1] };
    const root = switch (c.tree.what) {
        .directory => |d| d,
        else => return c.refuse(&.{"the tree is not a directory"}),
    };
    if (c.node.what != .directory) return c.refuse(&.{"node is not a directory"});
    c.dir = try std.fmt.allocPrint(a, "{s}/{s}", .{ c.tree.path, x.path });
    const pkg = try c.dirAt(root, x.path) orelse return c.refuse(&.{ "the tree has no package at `", x.path, "`" });
    const files = try c.folder(pkg, c.dir);
    if (files.child("binding.gyp") != null) return refuseAs(a, failure, &.{ x.name, node_gyp });
    const pj = files.child("package.json") orelse return c.refuse(&.{ "`", x.path, "` has no package.json" });
    if (pj != .file) return c.refuse(&.{ "`", x.path, "` has no package.json" });
    failure.path = try std.fmt.allocPrint(a, "{s}/package.json", .{c.dir});
    const bytes = try records.get_blob(a, s, .{ .size = pj.file.size, .sha256 = pj.file.sha256 }) orelse return error.InputMissing;
    failure.path = "";
    const found = switch (try script.lifecycle(a, bytes, &script.install_events)) {
        .scripts => |v| v,
        .refused => |why| return c.refuse(&.{ "its package.json ", why }),
    };
    for (found) |f| if (std.mem.indexOf(u8, f.value, "node-gyp") != null) return refuseAs(a, failure, &.{ x.name, node_gyp });
    const bins = try binDirs(a, x.path);
    var steps: std.ArrayList(Step) = .empty;
    for (found) |f| switch (try script.read(a, f.key, f.value)) {
        .refused => |why| return c.refuse(&.{why}),
        .commands => |commands| for (commands) |cmd| try steps.append(a, try c.step(root, f.value, cmd, bins)),
    };

    // What each command may write, and gives back: the package's directory, where it is in the tree.
    const written = try a.dupe(record.Output, &.{.{ .path = c.dir, .type = .directory, .content_based = false }});
    var current = pkg;
    var log: executor.Finished = .{ .status = .{ .exited = 0 }, .outputs = &.{} };
    var stdout: std.ArrayList(u8) = .empty;
    var stderr: std.ArrayList(u8) = .empty;
    for (steps.items) |st| {
        const got = try sandbox.run(a, .{
            .argv = st.argv,
            .env = st.env,
            .inputs = act.inputs,
            .tools = act.tools,
            .outputs = written,
            .timeout_seconds = null,
            .cwd = c.dir,
            .writable = .{ .at = c.dir, .start = current },
        });
        try stdout.appendSlice(a, got.stdout);
        try stderr.appendSlice(a, got.stderr);
        log.duration_us += got.duration_us;
        log.status = got.status;
        if (!executor.succeeded(got.status)) break;
        var made: Hashed = .{};
        try made.produced(a, written, got.outputs, failure);
        current = made.outputs.items[0].what.directory;
        try made.upload(s);
    } else try h.output(a, o, .{ .tree = current }, failure);
    log.stdout = stdout.items;
    log.stderr = stderr.items;
    return log;
}
