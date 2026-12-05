//! cargo_shape: the shape of a Cargo workspace (docs/design/cargo-units.md, section 3.3; the rule is rules/rust/shape.bzl). The shape is
//! what `cargo --unit-graph` reads of the workspace, and nothing else:
//!   - the root's Cargo.toml, Cargo.lock, rust-toolchain file and cargo config, and each member's Cargo.toml, copied byte for byte;
//!   - an empty file for each name cargo's target discovery looks at in a member: build.rs, src/lib.rs and src/main.rs when they are
//!     there; each `x.rs`, and each `x/main.rs`, directly in src/bin, tests, examples and benches; each `path` of `[lib]`, `[[bin]]`,
//!     `[[test]]`, `[[example]]` and `[[bench]]` and the `build` path of `[package]`, when the file is there; and the older names cargo
//!     still looks at, `src/<name>.rs` of a `[[bin]]` with no path, and of a `[lib]` with no path when there is no src/lib.rs.
//! A code edit leaves the shape the same bytes; a new or removed name, or a changed manifest, lock, toolchain file or cargo config, does
//! not. A directory is read as cargo reads it: an entry that cannot be read is not there.
//!
//! usage: cargo_shape --out DIR [--file PATH FILE]... [--member PATH DIR]...
//!
//! `--file` is a file of the workspace root at its path there; only the files above are taken, and any other is refused by name, so a
//! file whose bytes cargo does not read cannot reach the shape. `--member` is a member's directory (its `:sources`) at its path below
//! the root. Refused by name, with status 1 and nothing written: a workspace with no root Cargo.toml, a root with a `[package]` (refused
//! by v0, docs/contract.md section 9), a member path that is not plain segments below the root, a member with no Cargo.toml or one that
//! does not parse, and an explicit path above the root or in no member's directory (the shape could not say whether it exists). A
//! wrong flag is status 2 with the usage. `--out` is written only once everything is read.

const std = @import("std");
const toml = @import("toml");
const Allocator = std.mem.Allocator;
/// What toml.zig reads a document into (cli/src/val.zig).
const Value = std.json.Value;

pub const usage =
    \\usage: cargo_shape --out DIR [--file PATH FILE]... [--member PATH DIR]...
    \\
;

/// The files of the workspace root whose bytes cargo reads, sorted.
pub const root_files = [_][]const u8{ ".cargo/config", ".cargo/config.toml", "Cargo.lock", "Cargo.toml", "rust-toolchain", "rust-toolchain.toml" };

/// The files of a member whose existence cargo's target discovery checks.
const probed = [_][]const u8{ "build.rs", "src/lib.rs", "src/main.rs" };

/// The directories of a member whose entries cargo's target discovery lists.
const listed = [_][]const u8{ "benches", "examples", "src/bin", "tests" };

/// The target tables whose `path` cargo checks.
const kinds = [_][]const u8{ "lib", "bin", "test", "example", "bench" };

pub const Pair = struct { path: []const u8, src: []const u8 };

pub const Args = struct { out: []const u8, files: []const Pair, members: []const Pair };

pub const Error = error{ Usage, Refused, OutOfMemory };

fn say(a: Allocator, why: *std.ArrayList(u8), e: Error, comptime fmt: []const u8, args: anytype) Error {
    try why.print(a, fmt, args);
    return e;
}

pub fn parseArgs(a: Allocator, argv: []const []const u8, why: *std.ArrayList(u8)) Error!Args {
    var out: ?[]const u8 = null;
    var files = std.ArrayList(Pair).empty;
    var members = std.ArrayList(Pair).empty;
    var i: usize = 0;
    while (i < argv.len) {
        const flag = argv[i];
        if (std.mem.eql(u8, flag, "--out")) {
            if (i + 1 >= argv.len) return say(a, why, error.Usage, "--out needs a directory", .{});
            out = argv[i + 1];
            i += 2;
        } else if (std.mem.eql(u8, flag, "--file") or std.mem.eql(u8, flag, "--member")) {
            const file = flag[2] == 'f';
            if (i + 2 >= argv.len) return say(a, why, error.Usage, "{s} needs a path and a {s}", .{ flag, if (file) "file" else "directory" });
            try (if (file) &files else &members).append(a, .{ .path = argv[i + 1], .src = argv[i + 2] });
            i += 3;
        } else {
            return say(a, why, error.Usage, "unknown flag {s}", .{flag});
        }
    }
    return .{ .out = out orelse return say(a, why, error.Usage, "--out is required", .{}), .files = files.items, .members = members.items };
}

fn among(x: []const u8, list: []const []const u8) bool {
    for (list) |y| {
        if (std.mem.eql(u8, x, y)) return true;
    }
    return false;
}

/// `path` is a relative path of plain segments (none empty, `.` or `..`).
fn plain(path: []const u8) bool {
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |s| {
        if (s.len == 0 or std.mem.eql(u8, s, ".") or std.mem.eql(u8, s, "..")) return false;
    }
    return true;
}

/// The file at `path` below `dir`, read whole; a file that cannot be read is refused, naming `label`.
fn readAll(a: Allocator, dir: std.fs.Dir, path: []const u8, label: []const u8, why: *std.ArrayList(u8)) Error![]u8 {
    return dir.readFileAlloc(a, path, std.math.maxInt(usize)) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return say(a, why, error.Refused, "{s}: cannot be read ({s})", .{ label, @errorName(e) }),
    };
}

/// The TOML document `text`; one that does not parse is refused, with its line.
fn parse(a: Allocator, text: []const u8, label: []const u8, why: *std.ArrayList(u8)) Error!Value {
    const p = toml.parse(a, text);
    if (p.msg.len == 0) return p.value;
    if (std.mem.eql(u8, p.msg, "out of memory")) return error.OutOfMemory;
    return say(a, why, error.Refused, "{s}:{d}: {s}", .{ label, p.line, p.msg });
}

fn exists(dir: std.fs.Dir, path: []const u8) bool {
    dir.access(path, .{}) catch return false;
    return true;
}

fn str(v: ?Value) ?[]const u8 {
    const x = v orelse return null;
    return if (x == .string) x.string else null;
}

/// The workspace path of `path`, a path in the manifest of the member at `member`; null when it is absolute or not below the root.
fn resolve(a: Allocator, member: []const u8, path: []const u8) Error!?[]const u8 {
    if (std.mem.startsWith(u8, path, "/")) return null;
    var parts = std.ArrayList([]const u8).empty;
    var it = std.mem.splitScalar(u8, try std.mem.concat(a, u8, &.{ member, "/", path }), '/');
    while (it.next()) |s| {
        if (s.len == 0 or std.mem.eql(u8, s, ".")) continue;
        if (!std.mem.eql(u8, s, "..")) {
            try parts.append(a, s);
        } else if (parts.pop() == null) {
            return null;
        }
    }
    if (parts.items.len == 0) return null;
    return try std.mem.join(a, "/", parts.items);
}

const Member = struct { path: []const u8, dir: std.fs.Dir, manifest: []const u8, doc: Value };

/// The member whose directory holds the workspace path `path`, and the rest of the path below it.
fn owner(members: []const Member, path: []const u8) ?struct { *const Member, []const u8 } {
    for (members) |*m| {
        if (path.len > m.path.len and std.mem.startsWith(u8, path, m.path) and path[m.path.len] == '/') return .{ m, path[m.path.len + 1 ..] };
    }
    return null;
}

/// The workspace paths of the names cargo's target discovery looks at in member `m` that are there.
fn names(a: Allocator, m: *const Member, members: []const Member, why: *std.ArrayList(u8), out: *std.ArrayList([]const u8)) Error!void {
    const here = struct {
        /// `parts` joined, added to `list`: every name goes in through here.
        fn push(al: Allocator, list: *std.ArrayList([]const u8), parts: []const []const u8) Error!void {
            try list.append(al, try std.mem.concat(al, u8, parts));
        }

        fn add(al: Allocator, mm: *const Member, rest: []const u8, list: *std.ArrayList([]const u8)) Error!void {
            if (exists(mm.dir, rest)) try push(al, list, &.{ mm.path, "/", rest });
        }
    };
    for (probed) |f| try here.add(a, m, f, out);
    for (listed) |d| {
        var sub = m.dir.openDir(d, .{ .iterate = true }) catch continue;
        defer sub.close();
        var it = sub.iterate();
        while (it.next() catch null) |e| {
            if (e.kind == .directory) {
                try here.add(a, m, try std.mem.concat(a, u8, &.{ d, "/", e.name, "/main.rs" }), out);
            } else if (std.mem.endsWith(u8, e.name, ".rs")) {
                try here.push(a, out, &.{ m.path, "/", d, "/", e.name });
            }
        }
    }
    // The paths the manifest names.
    const label = try std.mem.concat(a, u8, &.{ m.path, "/Cargo.toml" });
    var explicit = std.ArrayList(struct { []const u8, []const u8 }).empty;
    for (kinds) |k| {
        const lib = std.mem.eql(u8, k, "lib");
        // `[lib]` is one table; the others are lists of tables (`[[bin]]`): anything else names no target.
        var one = [_]Value{toml.at(m.doc, &.{k}) orelse continue};
        const tables: []const Value = switch (one[0]) {
            .object => if (lib) &one else &.{},
            .array => |arr| if (lib) &.{} else arr.items,
            else => &.{},
        };
        for (tables) |tb| {
            if (str(toml.at(tb, &.{"path"}))) |p| {
                try explicit.append(a, .{ try std.mem.concat(a, u8, &.{ k, ".path" }), p });
                continue;
            }
            // No path: the older `src/<name>.rs`, for a bin, and for a lib when there is no src/lib.rs.
            if (lib and exists(m.dir, "src/lib.rs")) continue;
            const name = str(toml.at(tb, &.{"name"})) orelse str(toml.at(m.doc, &.{ "package", "name" })) orelse continue;
            if (std.mem.indexOfScalar(u8, name, '/') != null) continue;
            const file = try a.dupe(u8, name);
            if (lib) std.mem.replaceScalar(u8, file, '-', '_');
            try here.add(a, m, try std.mem.concat(a, u8, &.{ "src/", file, ".rs" }), out);
        }
    }
    if (str(toml.at(m.doc, &.{ "package", "build" }))) |p| try explicit.append(a, .{ "package.build", p });
    for (explicit.items) |x| {
        const at = try resolve(a, m.path, x[1]) orelse
            return say(a, why, error.Refused, "{s}: {s} {s} is not a path below the workspace root", .{ label, x[0], x[1] });
        const o = owner(members, at) orelse
            return say(a, why, error.Refused, "{s}: {s} {s} is {s}, in no member's directory, so the shape cannot say whether it exists", .{ label, x[0], x[1], at });
        try here.add(a, o[0], o[1], out);
    }
}

/// Writes `data` to `path` below `out`, making its directories.
pub fn put(out: std.fs.Dir, path: []const u8, data: []const u8) !void {
    if (std.fs.path.dirname(path)) |p| try out.makePath(p);
    try out.writeFile(.{ .sub_path = path, .data = data });
}

/// Reads the workspace `args` names (paths relative to `cwd`) and writes its shape into `args.out`. A refusal is `error.Refused`, its
/// message in `why`.
pub fn shape(a: Allocator, cwd: std.fs.Dir, args: Args, why: *std.ArrayList(u8)) !void {
    var members = std.ArrayList(Member).empty;
    const done = shapeOf(a, cwd, args, why, &members);
    for (members.items) |*m| m.dir.close();
    return done;
}

/// `shape`, with the members' directories it opens left in `members` for `shape` to close.
fn shapeOf(a: Allocator, cwd: std.fs.Dir, args: Args, why: *std.ArrayList(u8), members: *std.ArrayList(Member)) !void {
    var copies = std.ArrayList(struct { []const u8, []const u8 }).empty;
    var root: ?[]const u8 = null;
    for (args.files) |f| {
        if (!among(f.path, &root_files)) {
            return say(a, why, error.Refused, "{s}: not a file cargo reads at the workspace root ({s})", .{ f.path, try std.mem.join(a, ", ", &root_files) });
        }
        const bytes = try readAll(a, cwd, f.src, f.path, why);
        if (std.mem.eql(u8, f.path, "Cargo.toml")) root = bytes;
        try copies.append(a, .{ f.path, bytes });
    }
    const doc = try parse(a, root orelse return say(a, why, error.Refused, "no Cargo.toml at the workspace root (--file Cargo.toml FILE)", .{}), "Cargo.toml", why);
    if (toml.at(doc, &.{"package"}) != null) {
        return say(a, why, error.Refused, "Cargo.toml: the workspace root has a [package], which v0 refuses (docs/contract.md section 9)", .{});
    }
    for (args.members) |p| {
        if (!plain(p.path)) return say(a, why, error.Refused, "--member {s}: not a relative path of plain segments below the workspace root", .{p.path});
        var dir = cwd.openDir(p.src, .{ .iterate = true }) catch |e| return say(a, why, error.Refused, "{s}: cannot be opened ({s})", .{ p.path, @errorName(e) });
        errdefer dir.close();
        const label = try std.mem.concat(a, u8, &.{ p.path, "/Cargo.toml" });
        const manifest = try readAll(a, dir, "Cargo.toml", label, why);
        try members.append(a, .{ .path = p.path, .dir = dir, .manifest = manifest, .doc = try parse(a, manifest, label, why) });
    }
    var empty = std.ArrayList([]const u8).empty;
    for (members.items) |*m| {
        try copies.append(a, .{ try std.mem.concat(a, u8, &.{ m.path, "/Cargo.toml" }), m.manifest });
        try names(a, m, members.items, why, &empty);
    }
    var out = try cwd.makeOpenPath(args.out, .{});
    defer out.close();
    for (copies.items) |c| try put(out, c[0], c[1]);
    for (empty.items) |p| try put(out, p, "");
}

/// The command: the shape of the workspace `argv` names, written into its `--out`. 0 when it is written, 1 for a refusal and 2 for a
/// wrong flag, its message in `err`; an error of the file system is returned.
pub fn run(a: Allocator, cwd: std.fs.Dir, argv: []const []const u8, err: *std.ArrayList(u8)) !u8 {
    var why = std.ArrayList(u8).empty;
    const args = parseArgs(a, argv, &why) catch |e| switch (e) {
        error.Usage => {
            try err.print(a, "cargo_shape: {s}\n{s}", .{ why.items, usage });
            return 2;
        },
        else => return e,
    };
    shape(a, cwd, args, &why) catch |e| switch (e) {
        error.Refused => {
            try err.print(a, "cargo_shape: {s}\n", .{why.items});
            return 1;
        },
        else => return e,
    };
    return 0;
}
