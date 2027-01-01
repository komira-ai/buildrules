//! What prelude_rules.zig, prelude_actions.zig and prelude_prints.zig share: the pinned Buck2 release unpacked in a work directory, the files
//! of a fixture project copied into it (`copyProject`), a project staged beside it
//! (the cells and aliases of engine/check_load/testdata/RULES.toml, the prelude linked in as the cell `prelude`, the empty cells `none`
//! and `toolchains`), and runs of Buck2 there with HOME inside the work directory and the trust store in SSL_CERT_FILE (one public root
//! certificate, tools/buck2_contract's: Buck2 does not start without one, and fetches nothing here).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;

/// The `.buckconfig` of the staged project: the cells and aliases of engine/check_load/testdata/RULES.toml, written in Buck2's syntax.
pub const buckconfig =
    \\[cells]
    \\  root = .
    \\  prelude = prelude
    \\  toolchains = toolchains
    \\  none = none
    \\[cell_aliases]
    \\  buck = none
    \\  config = prelude
    \\  fbcode = none
    \\  fbcode_macros = none
    \\  fbsource = none
    \\  ovr_config = prelude
    \\[buildfile]
    \\  name = BUCK
    \\
;

/// The most bytes of output kept of each stream of a Buck2 run.
const max_output = 16 << 20;
/// The largest window a frame of the release may ask for (zstd's own limit for `--long` and `--ultra` levels).
const window_len = 1 << 27;

/// Why a program stopped: the line it prints.
pub const Failure = struct {
    message: []const u8 = "",

    pub fn refuse(f: *Failure, a: Allocator, comptime fmt: []const u8, args: anytype) error{ Refused, OutOfMemory } {
        f.message = try std.fmt.allocPrint(a, fmt, args);
        return error.Refused;
    }
};

/// The paths a staging reads: each a path relative to the working directory or absolute.
pub const Inputs = struct {
    buck2: []const u8,
    prelude: []const u8,
    roots: []const u8,
    work: []const u8,
};

/// A file written into the project: its path below the project, its bytes.
pub const File = struct {
    sub_path: []const u8,
    data: []const u8,
};

/// A staged project: Buck2 unpacked in `work`, and what it runs with.
pub const Stage = struct {
    /// The project directory, absolute.
    project: []const u8,
    /// The unpacked release, absolute.
    buck2: []const u8,
    env: std.process.EnvMap,
    /// What `buck2 --version` printed, without the line end.
    version: []const u8,

    /// Runs Buck2 on `args` in the project; the run is returned whatever its status.
    pub fn run(s: *Stage, a: Allocator, f: *Failure, args: []const []const u8) error{ Refused, OutOfMemory }!std.process.Child.RunResult {
        const cmd = try std.mem.concat(a, []const u8, &.{ &.{s.buck2}, args });
        return std.process.Child.run(.{ .allocator = a, .argv = cmd, .cwd = s.project, .env_map = &s.env, .max_output_bytes = max_output }) catch |e|
            return f.refuse(a, "cannot run `{s}`: {s}", .{ try std.mem.join(a, " ", cmd), @errorName(e) });
    }

    /// Runs Buck2 on `args` in the project, which must exit with status 0.
    pub fn runOk(s: *Stage, a: Allocator, f: *Failure, args: []const []const u8) error{ Refused, OutOfMemory }!std.process.Child.RunResult {
        const r = try s.run(a, f, args);
        if (!std.meta.eql(r.term, std.process.Child.Term{ .Exited = 0 })) {
            const cmd = try std.mem.join(a, " ", args);
            return f.refuse(a, "`{s} {s}` failed ({any}); it printed:\n{s}{s}", .{ s.buck2, cmd, r.term, r.stdout, r.stderr });
        }
        return r;
    }
};

/// Unpacks the release `in.buck2` (a zstd file) and the trust store into `in.work`, stages a project there with `config` as its
/// `.buckconfig`, `extra` below its root and the prelude `in.prelude` linked in, and runs `buck2 --version`.
pub fn stage(a: Allocator, f: *Failure, in: Inputs, config: []const u8, extra: []const File) error{ Refused, OutOfMemory }!Stage {
    const cwd = std.fs.cwd();

    // The inputs read whole: the release and the trust store.
    var read: [2][]const u8 = undefined;
    for ([_][]const u8{ in.buck2, in.roots }, &read) |path, *bytes| {
        bytes.* = cwd.readFileAlloc(a, path, 1 << 30) catch |e| return f.refuse(a, "cannot read {s}: {s}", .{ path, @errorName(e) });
    }
    var reader: std.Io.Reader = .fixed(read[0]);
    var zstd = std.compress.zstd.Decompress.init(&reader, &.{}, .{ .window_len = window_len });
    var binary: Writer.Allocating = .init(a);
    _ = zstd.reader.streamRemaining(&binary.writer) catch
        return f.refuse(a, "cannot decompress {s}: {s}", .{ in.buck2, if (zstd.err) |e| @errorName(e) else "out of memory" });

    for ([_][]const u8{ "home", "project/none", "project/toolchains" }) |sub| {
        const dir = try std.fs.path.join(a, &.{ in.work, sub });
        cwd.makePath(dir) catch |e| return f.refuse(a, "cannot make the directory {s}: {s}", .{ dir, @errorName(e) });
    }
    // Every path below is absolute: Buck2 runs in the project, by its absolute path, with a home and a trust store of its own as its
    // only environment.
    const work = cwd.realpathAlloc(a, in.work) catch |e| return f.refuse(a, "cannot find {s}: {s}", .{ in.work, @errorName(e) });
    const project = try std.fs.path.join(a, &.{ work, "project" });
    const buck2 = try std.fs.path.join(a, &.{ work, "buck2" });
    const roots = try std.fs.path.join(a, &.{ work, "roots.pem" });
    try writeFile(a, f, buck2, binary.written(), 0o755);
    try writeFile(a, f, try std.fs.path.join(a, &.{ project, ".buckconfig" }), config, 0o644);
    try writeFile(a, f, try std.fs.path.join(a, &.{ project, ".buckroot" }), "", 0o644);
    try writeFile(a, f, roots, read[1], 0o644);
    for (extra) |file| try writeFile(a, f, try std.fs.path.join(a, &.{ project, file.sub_path }), file.data, 0o644);
    // The link names the prelude by its absolute path, which holds wherever Buck2 resolves it from.
    const prelude = cwd.realpathAlloc(a, in.prelude) catch |e| return f.refuse(a, "cannot find the prelude {s}: {s}", .{ in.prelude, @errorName(e) });
    const link = try std.fs.path.join(a, &.{ project, "prelude" });
    cwd.symLink(prelude, link, .{ .is_directory = true }) catch |e| return f.refuse(a, "cannot link {s}: {s}", .{ link, @errorName(e) });

    var env = std.process.EnvMap.init(a);
    try env.put("HOME", try std.fs.path.join(a, &.{ work, "home" }));
    try env.put("SSL_CERT_FILE", roots);
    var s: Stage = .{ .project = project, .buck2 = buck2, .env = env, .version = "" };
    const v = try s.runOk(a, f, &.{"--version"});
    s.version = std.mem.trim(u8, v.stdout, " \n");
    return s;
}

fn writeFile(a: Allocator, f: *Failure, path: []const u8, data: []const u8, mode: std.fs.File.Mode) error{ Refused, OutOfMemory }!void {
    std.fs.cwd().writeFile(.{ .sub_path = path, .data = data, .flags = .{ .mode = mode } }) catch |e|
        return f.refuse(a, "cannot write {s}: {s}", .{ path, @errorName(e) });
}

/// The suffix of the files of the project directory that Buck2's package rules would take for packages of the repository (`BUCK.fixture`): the copy
/// in the work directory names them without it.
pub const fixture_suffix = ".fixture";

pub fn withoutSuffix(path: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, path, fixture_suffix)) path[0 .. path.len - fixture_suffix.len] else path;
}

/// Copies the files and directories below `source` into `<work>/project`, a file `X.fixture` as `X`.
pub fn copyProject(a: Allocator, f: *Failure, source: []const u8, work: []const u8) error{ Refused, OutOfMemory }!void {
    const cwd = std.fs.cwd();
    const to = try std.fs.path.join(a, &.{ work, "project" });
    var dest = cwd.makeOpenPath(to, .{}) catch |e| return f.refuse(a, "cannot make the directory {s}: {s}", .{ to, @errorName(e) });
    defer dest.close();
    var src = cwd.openDir(source, .{ .iterate = true }) catch |e| return f.refuse(a, "cannot read the project {s}: {s}", .{ source, @errorName(e) });
    defer src.close();
    var walker = try src.walk(a);
    defer walker.deinit();
    while (walker.next() catch |e| return f.refuse(a, "cannot read the project {s}: {s}", .{ source, @errorName(e) })) |entry_| {
        const copied = switch (entry_.kind) {
            .directory => dest.makePath(entry_.path),
            .file => src.copyFile(entry_.path, dest, withoutSuffix(entry_.path), .{}),
            else => return f.refuse(a, "cannot copy {s} of the project {s}: a {s} is neither a file nor a directory", .{ entry_.path, source, @tagName(entry_.kind) }),
        };
        copied catch |e| return f.refuse(a, "cannot copy {s} into {s}: {s}", .{ entry_.path, to, @errorName(e) });
    }
}

/// `line` of Buck2's output without the time it puts before each line a file prints: `[2026-12-22T21:27:29.991+00:00] RULE ...`.
pub fn withoutTime(line: []const u8) []const u8 {
    if (!std.mem.startsWith(u8, line, "[")) return line;
    const i = std.mem.indexOf(u8, line, "] ") orelse return line;
    return line[i + 2 ..];
}
