//! What a sandbox run is asked to do (`Spec`) and what it gives back (`Result`), the same for every platform's sandbox; and `validate`, the
//! pure check of a spec that every run makes before it touches the machine.
//!
//! The sandbox's file system holds three things and nothing else:
//! - each input at its sandbox path (an absolute path), read-only;
//! - the outputs directory at `out_path`, the one writable directory. It starts empty, or as the directory `out_start`, which the run moves
//!   into place. `HOME` is `<out_path>/.home` and `TMPDIR` is `<out_path>/.tmp`, both made empty by the run, so no output may be named
//!   `.home` or `.tmp`, and an `out_start` that holds either name fails the run;
//! - `/dev`, holding null, zero, full, random and urandom.
//! Every directory leading to those is made by the run and is read-only. There is no `/proc` (linux.zig says why).
//!
//! No input is another's path, or inside it. The outputs directory may be below a directory input: it is put over the directory the input
//! holds at `out_path`, whose entries the command does not see, once the inputs are laid out; everything beside it is the input's, a
//! symbolic link that leads into `out_path` included, which then leads into the outputs directory. The input must hold a directory there,
//! reached through directories alone, no link: the run refuses any other before it makes anything. An input at `out_path` or below it is
//! refused.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const InputKind = enum {
    /// A regular file without an execute bit.
    file,
    /// A regular file with an execute bit.
    executable,
    directory,
};

/// One declared input: `source` (a path on this machine, absolute or relative to the working directory of the run) appears at `path` (an
/// absolute sandbox path). The source must be what `kind` says, or the run refuses it before it starts the process.
pub const Input = struct {
    path: []const u8,
    source: []const u8,
    kind: InputKind,
};

pub const OutputKind = enum { file, directory };

/// One declared output: `path` relative to the outputs directory.
pub const Output = struct {
    path: []const u8,
    kind: OutputKind,
};

pub const EnvVar = struct {
    name: []const u8,
    value: []const u8,
};

/// Limits of the sandboxed processes, each a soft and hard rlimit; null leaves the runner's own.
pub const Limits = struct {
    /// Bytes of address space of each process (RLIMIT_AS).
    address_space: ?u64 = null,
    /// The largest file a process may write, in bytes (RLIMIT_FSIZE). A write past it gets SIGXFSZ.
    file_size: ?u64 = null,
    /// The number of processes the sandbox's user may have at once (RLIMIT_NPROC).
    processes: ?u64 = null,
    /// How many bytes of stdout and of stderr the result keeps; the rest is read and dropped, and the result says it was cut.
    log_bytes: usize = 1 << 20,
};

pub const Spec = struct {
    /// The command. `argv[0]` is the absolute sandbox path of an input; there is no PATH search.
    argv: []const []const u8,
    /// The whole environment of the process, besides `HOME` and `TMPDIR`, which the sandbox sets.
    env: []const EnvVar = &.{},
    inputs: []const Input = &.{},
    outputs: []const Output = &.{},
    /// The directory on this machine the run makes, which must not exist. It holds `root` (the mount point of the sandbox's root) and `out`
    /// (the outputs directory), and is left with them when the run ends; the caller removes it.
    dir: []const u8,
    /// The absolute sandbox path of the outputs directory; it may be below a directory input (the file comment).
    out_path: []const u8 = "/out",
    /// A directory on this machine that the run moves into place as `<dir>/out` instead of making that directory empty; null: empty. It is
    /// moved, not copied: it must be on the file system of `dir` and writable by its owner, and it is gone from its path once the run has
    /// started. A symbolic link is refused.
    out_start: ?[]const u8 = null,
    /// The absolute sandbox path the process starts in.
    cwd: []const u8 = "/",
    /// Nanoseconds the process and its children may run; when it passes they are killed and the status is `timed_out`. Null: no limit.
    timeout_ns: ?u64 = null,
    limits: Limits = .{},
};

/// How the process ended.
pub const Status = union(enum) {
    /// It exited with this code.
    exited: u8,
    /// A signal ended it.
    signaled: u8,
    /// The timeout passed and the sandbox killed it and every process it started.
    timed_out,
};

/// What the run found at a declared output's path once the process had ended.
pub const OutputState = enum {
    /// A file or a directory, as declared; a directory's entries are files, directories and symbolic links that stay inside that
    /// directory.
    present,
    missing,
    /// A file where a directory was declared or the other way round, or a symbolic link at the output's path that stays inside the
    /// outputs directory.
    wrong_kind,
    /// A symbolic link on the way to the output's path (none is followed); one at the path that leads out of the outputs directory; or
    /// one inside a directory output that leads out of that output. Leading out: an absolute target, more `..` than the link is deep, or
    /// a `..` after a name (outputs.zig, `leaves`).
    escapes,
    /// A fifo, socket or device, at the output's path or inside a directory output.
    special,
    /// A directory output with an entry more levels down than outputs.zig walks (`max_depth`).
    too_deep,
};

pub const Result = struct {
    status: Status,
    stdout: []u8,
    stderr: []u8,
    stdout_cut: bool = false,
    stderr_cut: bool = false,
    /// One per `Spec.outputs`, in its order.
    outputs: []OutputState,
};

/// The two names the sandbox makes in the outputs directory, for HOME and TMPDIR.
pub const home_name = ".home";
pub const tmp_name = ".tmp";

/// Why a spec was refused.
pub const Reason = enum {
    argv_empty,
    argv_not_absolute,
    nul_in_argv,
    env_name_bad,
    nul_in_env,
    env_repeated,
    /// `HOME` or `TMPDIR`, which the sandbox sets.
    env_reserved,
    input_path_bad,
    /// `/dev` or a path below it.
    input_path_reserved,
    input_source_bad,
    /// The same as another input's path, or inside it, or holding it.
    input_overlaps_input,
    /// At `out_path` or below it, or a file above it.
    input_overlaps_out,
    out_path_bad,
    out_path_reserved,
    /// An empty path, or one with a NUL.
    out_start_bad,
    output_path_bad,
    /// `.home`, `.tmp` or below them.
    output_path_reserved,
    output_overlaps_output,
    cwd_bad,
    dir_bad,
};

/// A refusal: the reason and the index of the argv entry, env entry, input or output it is about (0 for the spec's own fields).
pub const Refusal = struct {
    reason: Reason,
    index: usize = 0,
};

fn hasNul(s: []const u8) bool {
    return std.mem.indexOfScalar(u8, s, 0) != null;
}

/// Whether `p` is a path of components joined by `/`, none empty, `.` or `..`, with no NUL.
fn cleanComponents(p: []const u8) bool {
    if (p.len == 0 or hasNul(p)) return false;
    var it = std.mem.splitScalar(u8, p, '/');
    while (it.next()) |c| {
        if (c.len == 0 or std.mem.eql(u8, c, ".") or std.mem.eql(u8, c, "..")) return false;
    }
    return true;
}

/// An absolute path other than `/`, in its one spelling.
pub fn isAbsolute(p: []const u8) bool {
    return p.len > 1 and p[0] == '/' and cleanComponents(p[1..]);
}

/// A relative path in its one spelling.
pub fn isRelative(p: []const u8) bool {
    return cleanComponents(p);
}

/// Whether `a` is `b` or below it.
pub fn within(a: []const u8, b: []const u8) bool {
    return std.mem.startsWith(u8, a, b) and (a.len == b.len or a[b.len] == '/');
}

/// Whether the outputs directory is below the input `in`.
fn holdsOut(in: Input, out_path: []const u8) bool {
    return in.path.len < out_path.len and within(out_path, in.path);
}

/// The index of the input the outputs directory is below, or null. In a spec `validate` accepts there is at most one, a directory.
pub fn outHolder(spec: Spec) ?usize {
    for (spec.inputs, 0..) |in, i| {
        if (holdsOut(in, spec.out_path)) return i;
    }
    return null;
}

fn reservedSandboxPath(p: []const u8) bool {
    return within(p, "/dev");
}

/// Path order with `/` before every other byte, so a path's descendants follow it at once, before its siblings that extend its last name.
fn pathLess(_: void, a: []const u8, b: []const u8) bool {
    const n = @min(a.len, b.len);
    for (a[0..n], b[0..n]) |x, y| {
        if (x == y) continue;
        if (x == '/') return true;
        if (y == '/') return false;
        return x < y;
    }
    return a.len < b.len;
}

/// The index (into `paths`) of a path that is, or is below, another path of `paths`, or null. `order` is scratch of `paths.len`.
fn firstOverlap(paths: []const []const u8, order: [][]const u8, index: []usize) ?usize {
    if (paths.len < 2) return null;
    for (order, index, paths, 0..) |*o, *i, p, n| {
        o.* = p;
        i.* = n;
    }
    const Ctx = struct {
        order: [][]const u8,
        index: []usize,
        pub fn lessThan(c: @This(), a: usize, b: usize) bool {
            return pathLess({}, c.order[a], c.order[b]);
        }
        pub fn swap(c: @This(), a: usize, b: usize) void {
            std.mem.swap([]const u8, &c.order[a], &c.order[b]);
            std.mem.swap(usize, &c.index[a], &c.index[b]);
        }
    };
    std.sort.pdqContext(0, order.len, Ctx{ .order = order, .index = index });
    var worst: ?usize = null;
    for (1..order.len) |k| {
        if (within(order[k], order[k - 1])) {
            const n = @max(index[k], index[k - 1]);
            if (worst == null or n < worst.?) worst = n;
        }
    }
    return worst;
}

/// Null when the spec can run, else the first thing wrong with it, in the order of the fields of `Spec`. Allocates scratch only.
pub fn validate(gpa: Allocator, spec: Spec) Allocator.Error!?Refusal {
    if (spec.argv.len == 0) return .{ .reason = .argv_empty };
    for (spec.argv, 0..) |a, i| {
        if (hasNul(a)) return .{ .reason = .nul_in_argv, .index = i };
    }
    if (!isAbsolute(spec.argv[0])) return .{ .reason = .argv_not_absolute };
    for (spec.env, 0..) |e, i| {
        if (e.name.len == 0 or std.mem.indexOfScalar(u8, e.name, '=') != null) return .{ .reason = .env_name_bad, .index = i };
        if (hasNul(e.name) or hasNul(e.value)) return .{ .reason = .nul_in_env, .index = i };
        if (std.mem.eql(u8, e.name, "HOME") or std.mem.eql(u8, e.name, "TMPDIR")) return .{ .reason = .env_reserved, .index = i };
        for (spec.env[0..i]) |before| {
            if (std.mem.eql(u8, before.name, e.name)) return .{ .reason = .env_repeated, .index = i };
        }
    }
    const most = @max(spec.inputs.len, spec.outputs.len);
    const paths = try gpa.alloc([]const u8, most);
    defer gpa.free(paths);
    const order = try gpa.alloc([]const u8, most);
    defer gpa.free(order);
    const index = try gpa.alloc(usize, most);
    defer gpa.free(index);

    for (spec.inputs, 0..) |in, i| {
        if (!isAbsolute(in.path)) return .{ .reason = .input_path_bad, .index = i };
        if (reservedSandboxPath(in.path)) return .{ .reason = .input_path_reserved, .index = i };
        if (in.source.len == 0 or hasNul(in.source)) return .{ .reason = .input_source_bad, .index = i };
        paths[i] = in.path;
    }
    const n_in = spec.inputs.len;
    if (firstOverlap(paths[0..n_in], order[0..n_in], index[0..n_in])) |i| return .{ .reason = .input_overlaps_input, .index = i };

    if (!isAbsolute(spec.out_path)) return .{ .reason = .out_path_bad };
    if (reservedSandboxPath(spec.out_path)) return .{ .reason = .out_path_reserved };
    for (spec.inputs, 0..) |in, i| {
        const over = holdsOut(in, spec.out_path) and in.kind != .directory;
        if (over or within(in.path, spec.out_path)) return .{ .reason = .input_overlaps_out, .index = i };
    }
    if (spec.out_start) |s| {
        if (s.len == 0 or hasNul(s)) return .{ .reason = .out_start_bad };
    }

    for (spec.outputs, 0..) |out, i| {
        if (!isRelative(out.path)) return .{ .reason = .output_path_bad, .index = i };
        if (within(out.path, home_name) or within(out.path, tmp_name)) return .{ .reason = .output_path_reserved, .index = i };
        paths[i] = out.path;
    }
    const n_out = spec.outputs.len;
    if (firstOverlap(paths[0..n_out], order[0..n_out], index[0..n_out])) |i| return .{ .reason = .output_overlaps_output, .index = i };

    if (!std.mem.eql(u8, spec.cwd, "/") and !isAbsolute(spec.cwd)) return .{ .reason = .cwd_bad };
    if (spec.dir.len == 0 or hasNul(spec.dir)) return .{ .reason = .dir_bad };
    return null;
}
