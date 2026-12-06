//! What the tests of the client module share: an object store in memory that logs every write and every question and can fail them,
//! helpers that make the files of a working tree in a test's scratch directory, and the check that a directory is outside the one the test
//! runs in.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("graph");

/// Objects in memory. `puts` is every key written, in order; `asks` every key asked about (its first byte read). `fail_ask` fails every
/// question with that error, `fail_put` every write; `racing` answers every question `NotFound` and every write `Exists`, as a store
/// another writer fills between the question and the write.
pub const MemStore = struct {
    a: Allocator,
    objects: std.StringHashMapUnmanaged([]const u8) = .empty,
    puts: std.ArrayList([]const u8) = .empty,
    asks: std.ArrayList([]const u8) = .empty,
    fail_ask: ?anyerror = null,
    fail_put: ?anyerror = null,
    racing: bool = false,

    pub fn store(m: *MemStore) graph.ObjectStore {
        return .{ .ctx = m, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = putCreateOnly, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *MemStore {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        const bytes = of(ctx).objects.get(key) orelse return error.NotFound;
        return gpa.dupe(u8, bytes);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, out: []u8) anyerror!void {
        const m = of(ctx);
        try m.asks.append(m.a, try m.a.dupe(u8, key));
        if (m.fail_ask) |e| return e;
        if (m.racing) return error.NotFound;
        const bytes = m.objects.get(key) orelse return error.NotFound;
        if (offset + out.len > bytes.len) return error.ShortRead;
        @memcpy(out, bytes[offset..][0..out.len]);
    }

    fn putCreateOnly(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        const m = of(ctx);
        if (m.fail_put) |e| return e;
        if (m.racing) return error.Exists;
        if (m.objects.contains(key)) return error.Exists;
        try m.puts.append(m.a, try m.a.dupe(u8, key));
        try m.objects.put(m.a, try m.a.dupe(u8, key), try m.a.dupe(u8, bytes));
    }

    fn putReplace(_: *anyopaque, _: []const u8, _: []const u8, _: graph.object_store.Tag) anyerror!void {
        return error.Unsupported;
    }

    /// Forgets the keys written and asked about so far, keeping the objects.
    pub fn clearLog(m: *MemStore) void {
        m.puts.clearRetainingCapacity();
        m.asks.clearRetainingCapacity();
    }

    /// The keys written, sorted.
    pub fn sortedPuts(m: *MemStore) ![]const []const u8 {
        const keys = try m.a.dupe([]const u8, m.puts.items);
        std.mem.sort([]const u8, keys, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.order(u8, x, y) == .lt;
            }
        }.less);
        return keys;
    }
};

/// Writes `bytes` to `path` below `dir`, making the directories above it, and sets the file's mode.
pub fn write(dir: std.fs.Dir, path: []const u8, bytes: []const u8, mode: std.fs.File.Mode) !void {
    if (std.fs.path.dirname(path)) |parent| try dir.makePath(parent);
    const f = try dir.createFile(path, .{ .mode = mode, .truncate = true });
    defer f.close();
    try f.writeAll(bytes);
    try f.chmod(mode);
}

/// Sets the modification time of the file at `path` below `dir` to `mtime` (nanoseconds since the epoch).
pub fn setMtime(dir: std.fs.Dir, path: []const u8, mtime: i128) !void {
    const f = try dir.openFile(path, .{});
    defer f.close();
    try f.updateTimes(mtime, mtime);
}

/// A time long before any test runs: files given it are older than any cache a test writes.
pub const long_ago: i128 = 1_000_000 * std.time.ns_per_s;

/// The SHA-256 of `bytes`.
pub fn sha(bytes: []const u8) [32]u8 {
    var d: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return d;
}

/// `cas/l/<hex of the SHA-256 of bytes>`: the key of a file's bytes.
pub fn blobKey(a: Allocator, bytes: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "cas/l/{s}", .{std.fmt.bytesToHex(sha(bytes), .lower)});
}

/// The system's directory for temporary files, outside every checkout. Not `TMPDIR`: a zig_test's launcher points it at the action's
/// scratch directory, which a local build keeps under `buck-out`, below the project root (rules/zig/zig_launch.zig).
pub const system_tmp = "/tmp";

/// A new scratch directory `<system_tmp>/<random name>`, opened to be iterated, outside the directory the test runs in: the place for a
/// name that is not UTF-8 (`expectOutsideCwd`). `cleanup` removes it and everything in it, as `std.testing.tmpDir`'s does.
pub fn outsideScratch() !std.testing.TmpDir {
    return scratchIn(system_tmp);
}

/// A new scratch directory with a random name in the directory at the absolute path `parent_path`, opened to be iterated.
pub fn scratchIn(parent_path: []const u8) !std.testing.TmpDir {
    var name: @FieldType(std.testing.TmpDir, "sub_path") = undefined;
    var random: [name.len / 4 * 3]u8 = undefined;
    std.crypto.random.bytes(&random);
    _ = std.fs.base64_encoder.encode(&name, &random);
    var parent = try std.fs.openDirAbsolute(parent_path, .{});
    errdefer parent.close();
    const dir = try parent.makeOpenPath(&name, .{ .iterate = true });
    return .{ .dir = dir, .parent_dir = parent, .sub_path = name };
}

/// Whether `path` is `dir` or below it; both are absolute and resolved, as `realpath` gives them.
pub fn below(dir: []const u8, path: []const u8) bool {
    if (!std.mem.startsWith(u8, path, dir)) return false;
    return path.len == dir.len or std.mem.endsWith(u8, dir, "/") or path[dir.len] == '/';
}

/// Fails with `error.InsideWorkingDirectory` when `dir` is the directory the test runs in or below it. A local buck2 build runs a test in
/// the project root, and buck2's file watcher refuses the whole tree, `.zig-cache` and `buck-out` included, once a name below the root
/// is not UTF-8: such a name is made only outside it.
pub fn expectOutsideCwd(dir: std.fs.Dir) !void {
    var cwd_buf: [std.fs.max_path_bytes]u8 = undefined;
    var dir_buf: [std.fs.max_path_bytes]u8 = undefined;
    const cwd = try std.fs.cwd().realpath(".", &cwd_buf);
    const path = try dir.realpath(".", &dir_buf);
    if (below(cwd, path)) {
        std.debug.print("{s} is below the working directory {s}\n", .{ path, cwd });
        return error.InsideWorkingDirectory;
    }
}
