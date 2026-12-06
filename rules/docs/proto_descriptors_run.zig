//! proto_descriptors_run: the action of the `proto_descriptors` rule (defs.bzl, README.md).
//!
//!     proto_descriptors_run --dump PROGRAM --dir DIR
//!
//! Makes DIR (it may already be there, empty: a remote worker can make an output directory before the action starts), runs
//! `PROGRAM --out descriptors.binpb` with DIR as its working directory, an empty environment, stdin and stdout on /dev/null and
//! stderr where this program's goes, and then holds DIR to what the rule promises: one regular file, `descriptors.binpb`, and
//! nothing else. The bytes are the program's; nothing here reads or changes them.
//!
//! Exit status: 0 when DIR holds the file and nothing else; 1 when the program could not be started, did not exit 0, wrote no
//! file, wrote something other than a regular file, left anything else in DIR, or removed DIR; 2 on bad usage, a DIR that cannot be made or
//! opened or is not empty, and an error of the system (out of memory, a directory that cannot be read). A PROGRAM that is a
//! relative path is taken from this program's working directory, not from DIR. Every setting is a flag; no environment variable
//! is read.
//!
//! `main` gathers the arguments and the working directory and calls `entry`, which holds everything else; the tests call `entry`
//! as main does.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;

/// The one file the program writes, in its working directory; the rule's output.
pub const out_name = "descriptors.binpb";

const usage_text = "usage: proto_descriptors_run --dump PROGRAM --dir DIR\n";

/// What the run comes to: the exit status and what to write to stderr (empty when it passed).
pub const Outcome = struct { code: u8, message: []const u8 };

const passed = Outcome{ .code = 0, .message = "" };

fn fail(a: Allocator, code: u8, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome {
    return .{ .code = code, .message = try std.fmt.allocPrint(a, "proto_descriptors_run: " ++ fmt ++ "\n", args) };
}

fn usage(a: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome {
    return .{ .code = 2, .message = try std.fmt.allocPrint(a, "proto_descriptors_run: " ++ fmt ++ "\n" ++ usage_text, args) };
}

const Flags = struct { dump: []const u8, dir: []const u8 };

const Parsed = union(enum) { flags: Flags, refused: Outcome };

/// `--dump` and `--dir`, each given once with a value that is not empty; nothing else.
fn parse(a: Allocator, args: []const []const u8) Allocator.Error!Parsed {
    var dump: ?[]const u8 = null;
    var dir: ?[]const u8 = null;
    var i: usize = 0;
    while (i < args.len) : (i += 2) {
        const flag = args[i];
        const slot = if (std.mem.eql(u8, flag, "--dump")) &dump else if (std.mem.eql(u8, flag, "--dir")) &dir else return .{ .refused = try usage(a, "unknown argument `{s}`", .{flag}) };
        if (i + 1 == args.len) return .{ .refused = try usage(a, "`{s}` has no value", .{flag}) };
        if (slot.* != null) return .{ .refused = try usage(a, "`{s}` is given twice", .{flag}) };
        if (args[i + 1].len == 0) return .{ .refused = try usage(a, "`{s}` is empty", .{flag}) };
        slot.* = args[i + 1];
    }
    return .{ .flags = .{
        .dump = dump orelse return .{ .refused = try usage(a, "`--dump` is required", .{}) },
        .dir = dir orelse return .{ .refused = try usage(a, "`--dir` is required", .{}) },
    } };
}

const Entry = struct { name: []const u8 };

fn byName(_: void, x: Entry, y: Entry) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// What `entry` can fail with besides its outcomes: the system's errors, and a directory removed while it was read.
pub const Error = Allocator.Error || std.fs.Dir.Iterator.Error || error{DirNotFound};

/// The next entry of `it`. On linux a directory removed while it is read is error.DirNotFound (`next` would end the listing as
/// if the directory were empty); other systems have no such error.
fn nextEntry(it: *std.fs.Dir.Iterator) Error!?std.fs.Dir.Entry {
    return if (builtin.os.tag == .linux) it.nextLinux() else it.next();
}

/// What `dir` holds, sorted by name (readdir's order is the file system's).
fn list(a: Allocator, dir: std.fs.Dir) Error![]Entry {
    var entries = std.ArrayList(Entry).empty;
    var it = dir.iterate();
    while (try nextEntry(&it)) |e| try entries.append(a, .{ .name = try a.dupe(u8, e.name) });
    std.mem.sort(Entry, entries.items, {}, byName);
    return entries.items;
}

/// The names of `entries`, joined by `, `.
fn names(a: Allocator, entries: []const Entry) Allocator.Error![]const u8 {
    const parts = try a.alloc([]const u8, entries.len);
    for (entries, parts) |e, *p| p.* = e.name;
    return std.mem.join(a, ", ", parts);
}

/// The run, with the arguments after the program's name and the absolute path of the working directory (what `--dump` and `--dir`
/// are relative to). Allocates from `a` and frees nothing: `main` gives it an arena. An error is one of the system's (out of memory,
/// a directory that cannot be read): `main` reports it and exits 2.
pub fn entry(a: Allocator, cwd: []const u8, args: []const []const u8) Error!Outcome {
    const flags = switch (try parse(a, args)) {
        .flags => |f| f,
        .refused => |o| return o,
    };
    const dir_path = try std.fs.path.resolve(a, &.{ cwd, flags.dir });
    std.fs.makeDirAbsolute(dir_path) catch |e| switch (e) {
        error.PathAlreadyExists => {},
        else => return fail(a, 2, "cannot make the directory `{s}`: {s}", .{ flags.dir, @errorName(e) }),
    };
    var dir = std.fs.openDirAbsolute(dir_path, .{ .iterate = true }) catch |e| return fail(a, 2, "cannot open the directory `{s}`: {s}", .{ flags.dir, @errorName(e) });
    defer dir.close();
    const before = try list(a, dir);
    if (before.len > 0) return fail(a, 2, "the directory `{s}` is not empty: {s}", .{ flags.dir, try names(a, before) });

    // The program is found from this program's working directory: the child starts in DIR, where a relative path would not lead.
    const program = try std.fs.path.resolve(a, &.{ cwd, flags.dump });
    const argv = [_][]const u8{ program, "--out", out_name };
    var env = std.process.EnvMap.init(a);
    var child = std.process.Child.init(&argv, a);
    child.env_map = &env;
    child.cwd_dir = dir;
    child.stdin_behavior = .Ignore;
    child.stdout_behavior = .Ignore;
    child.stderr_behavior = .Inherit;
    const term = child.spawnAndWait() catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return fail(a, 1, "cannot run `{s}`: {s}", .{ flags.dump, @errorName(e) }),
    };
    switch (term) {
        .Exited => |code| if (code != 0) return fail(a, 1, "`{s}` exited with status {d}", .{ flags.dump, code }),
        .Signal, .Stopped, .Unknown => |n| return fail(a, 1, "`{s}` did not exit: {s} {d}", .{ flags.dump, @tagName(term), n }),
    }

    const after = list(a, dir) catch |e| switch (e) {
        error.DirNotFound => return fail(a, 1, "`{s}` removed the directory it ran in", .{flags.dump}),
        else => |x| return x,
    };
    // The kind of the file from the file itself, not from readdir: some file systems give every entry an unknown type there.
    const st = std.posix.fstatat(dir.fd, out_name, std.posix.AT.SYMLINK_NOFOLLOW) catch |e| return fail(a, 1, "`{s}` exited 0 and wrote no {s}: {s}", .{ flags.dump, out_name, @errorName(e) });
    if (!std.posix.S.ISREG(st.mode)) return fail(a, 1, "`{s}` wrote {s} as something other than a regular file", .{ flags.dump, out_name });
    var others = std.ArrayList(Entry).empty;
    for (after) |e| {
        if (!std.mem.eql(u8, e.name, out_name)) try others.append(a, e);
    }
    if (others.items.len > 0) return fail(a, 1, "`{s}` left files beside {s}: {s}", .{ flags.dump, out_name, try names(a, others.items) });
    return passed;
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    var err_buf: [0]u8 = undefined;
    var err = std.fs.File.stderr().writer(&err_buf);
    const argv = std.process.argsAlloc(a) catch return 2;
    const cwd = std.process.getCwdAlloc(a) catch |e| {
        err.interface.print("proto_descriptors_run: cannot read the working directory: {s}\n", .{@errorName(e)}) catch {};
        return 2;
    };
    const outcome = entry(a, cwd, argv[1..]) catch |e| {
        err.interface.print("proto_descriptors_run: {s}\n", .{@errorName(e)}) catch {};
        return 2;
    };
    err.interface.writeAll(outcome.message) catch {};
    return outcome.code;
}
