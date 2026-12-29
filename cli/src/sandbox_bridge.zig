//! The sandbox bridge: what the local runner runs a `run` action with. It is an `executor.Sandbox` (engine/job) over engine/sandbox's
//! `run`, which takes inputs as files at absolute paths and one writable outputs directory, where the target job gives inputs as digests of
//! a store, at paths below the project's root, and outputs at paths below it.
//!
//! One `run` of the bridge makes a fresh directory `<scratch>/run-<random>` and, in it:
//!
//! - `in/<path>`: each input, laid out from the store at its path below the project's root. A file is its blob's bytes at the mode the input
//!   gives (readable by its owner; executable when any execute bit is set); a directory is its folder record (`trees/<digest>`, engine/store/
//!   tstr.zig) walked, its files from their blobs and its links as links. A directory is made with its record's permissions and the owner's
//!   read, write and search bits, so the run directory can be removed.
//! - `start`: for a request that writes a directory of an input (`Request.writable`), what that directory starts as, laid out as a
//!   directory input is. The sandbox moves it into place as its outputs directory (`Spec.out_start`).
//! - `sb`: the sandbox's own directory (`Spec.dir`), where it makes the outputs directory.
//!
//! The command sees the project's root at the path it has on this machine (`project_root`), so a command that names it finds it, and starts
//! in the request's directory below it (`Request.cwd`; the root itself when it is empty), so a relative path of its environment resolves
//! from there. Each input is at `project_root/<path>`, read-only. The outputs directory (`Spec.out_path`) is the deepest directory below the
//! project's root that holds every output of the action: for one output, its parent directory. It is the one writable directory; the
//! command's `HOME` is `<out_path>/.home` and its `TMPDIR` `<out_path>/.tmp`, which the sandbox sets, so a `HOME` or `TMPDIR` of the
//! request is dropped. The directory is removed when the run is over, after a failure too.
//!
//! **A request with `writable`** (an `npm_scripts` command: the package's directory in the tree that is its first input) has that directory
//! as the outputs directory: the whole tree is an input, and the sandbox puts the outputs directory over what the tree holds there, so
//! what is beside it, links included, is as the tree has it. What the command leaves there, but for the sandbox's `.home` and `.tmp`, is
//! the request's one output.
//!
//! **What the bridge refuses**, before it lays out an input or starts a process, each an error whose name says what and `why` the details
//! (the input and the directory, the path of `argv[0]`): an action that declares no output (`NoOutputs`) or no command (`NoCommand`); a
//! `writable` that is not a path below a directory input (`WritableNotInInput`) or not the request's one output (`WritableNotOutput`); a
//! working directory that is not a path below the project's root (`CwdBad`); an input that is a symbolic link (`InputIsSymlink`: the
//! sandbox mounts files and directories); an input inside the outputs directory or holding it (`InputInOutputDir`: the sandbox mounts
//! inputs read-only, and an outputs directory over an input would hide what the input holds there; the input that holds a `writable` is the
//! exception); an `argv[0]` that is not an input, or below a directory input (`ArgvNotInput`: the sandbox holds nothing else to run, and
//! there is no search of a path); and whatever else `sandbox.spec.validate` refuses (`SandboxRefused`: two inputs one inside the other, an
//! output named `.home`, a path that is not in its one spelling). The target job reports an error of the bridge as a sandbox failure naming
//! the action. A `writable.start` that holds `.home` or `.tmp` is refused once it is laid out (`WritableReserved`): the sandbox makes both
//! there, and the output would lack them.
//!
//! **What comes back.** The status is the sandbox's; stdout and stderr are what it kept. The outputs are read from `sb/out` only when the
//! command exited 0, and only the ones the sandbox found present: a file is its bytes, a directory its entries (files, directories and links,
//! recursively), a link its text; any other state of an output (missing, a link that leaves the outputs directory, a device, too deep)
//! is `missing`. An output declared as `file_or_directory` that is a directory is found `wrong_kind` by the sandbox, which judges what
//! it was told: the bridge reads it as a directory itself, in the sandbox's own terms (it enters no link, and an entry that is not a file,
//! a directory or a link that stays inside the output, or that is deeper than the sandbox walks, is `missing`, which the executor
//! refuses naming it). A file's mode is reduced to its executable bit, 0o755 or 0o644, and a directory's is 0o755, as the executor makes
//! the outputs of every other action: the mode a command leaves depends on the umask of the machine, and the output's digest must not.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const job = @import("job");
const executor = job.executor;
const sb = @import("sandbox");
const store_mod = @import("store");
const tstr = store_mod.tstr;
const records = store_mod.records;

/// The sandbox of this system: engine/sandbox has one for each, with the same spec and result.
const os_sandbox = if (builtin.os.tag == .macos) sb.macos else sb.linux;

/// What the sandbox makes in its outputs directory.
const reserved = [_][]const u8{ sb.spec.home_name, sb.spec.tmp_name };

/// How deep a directory input is laid out: a record chain longer than this is refused, which bounds the walk's stack.
pub const max_input_depth = 128;

/// How deep `removeRun` goes below the outputs directory looking for directories a command made unusable (`Bridge.max_unlock_depth`).
const default_max_unlock_depth = 4096;

/// The errors of the bridge besides the sandbox's and the store's (the file comment says each).
pub const Error = error{
    ScratchNotAbsolute,
    ProjectRootNotAbsolute,
    NoCommand,
    NoOutputs,
    WritableNotInInput,
    WritableNotOutput,
    WritableReserved,
    CwdBad,
    InputPathBad,
    InputIsSymlink,
    InputInOutputDir,
    ArgvNotInput,
    SandboxRefused,
    InputMissing,
    InputTooDeep,
    TreeWrongDigest,
};

/// How a run reaches the sandbox: `kernel`, the system's own. A test hands one that makes the outputs a command would and says how it ended.
pub const Runner = *const fn (b: *Bridge, a: Allocator, spec: sb.Spec) anyerror!sb.Result;

pub const Bridge = struct {
    /// Where the inputs' blobs and folder records are.
    store: ObjectStore,
    /// An absolute directory path in which a run makes its directory. It is made when missing.
    scratch: []const u8,
    /// The absolute path that is both the project's root on this machine and the sandbox path of it, which the commands start in.
    project_root: []const u8,
    /// Where an input's bytes are read while it is laid out, and freed at once.
    gpa: Allocator = std.heap.smp_allocator,
    /// How the sandbox is run.
    runner: Runner = kernel,
    /// What the last refusal or failure of a run says, for the person who reads the sandbox failure: valid until the next run.
    message: []const u8 = "",
    message_buf: [1024]u8 = undefined,
    /// The path of the input being laid out, for the message of an error that does not name it.
    at: []const u8 = "",
    /// How deep below the outputs directory the removal of a run looks for directories to make usable; a test lowers it to reach the bound.
    max_unlock_depth: usize = default_max_unlock_depth,

    /// The bridge as the target job's sandbox.
    pub fn sandbox(b: *Bridge) executor.Sandbox {
        return .{ .ctx = b, .vtable = &vtable };
    }

    const vtable = executor.Sandbox.VTable{ .run = runIn };

    fn runIn(ctx: *anyopaque, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        const b: *Bridge = @ptrCast(@alignCast(ctx));
        return b.run(a, req);
    }

    /// What the last run's error says (empty when it ran, or failed in a way that needs no more than the error's name).
    pub fn why(b: *const Bridge) []const u8 {
        return b.message;
    }

    /// Records the message and gives the error.
    fn refuse(b: *Bridge, e: anyerror, comptime fmt: []const u8, args: anytype) anyerror {
        b.message = std.fmt.bufPrint(&b.message_buf, fmt, args) catch "(the message is longer than the bridge keeps)";
        return e;
    }

    /// Runs `req`: the file comment. Everything the result holds is made in `a`.
    pub fn run(b: *Bridge, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        b.message = "";
        b.at = "";
        if (!std.fs.path.isAbsolute(b.scratch)) {
            return b.refuse(error.ScratchNotAbsolute, "the scratch directory `{s}` is not an absolute path", .{b.scratch});
        }
        if (!sb.spec.isAbsolute(b.project_root)) {
            return b.refuse(error.ProjectRootNotAbsolute, "the project's root `{s}` is not an absolute path in its one spelling", .{b.project_root});
        }
        if (req.argv.len == 0) return b.refuse(error.NoCommand, "the action has no command", .{});
        if (req.outputs.len == 0) return b.refuse(error.NoOutputs, "the action declares no output", .{});
        if (req.writable) |w| try b.checkWritable(req, w);
        if (req.cwd.len != 0 and !sb.spec.isRelative(req.cwd)) {
            return b.refuse(error.CwdBad, "the working directory `{s}` is not a path below the project's root in its one spelling", .{req.cwd});
        }

        const out_dir = if (req.writable) |w| w.at else outputDir(req);
        const out_path = if (out_dir.len == 0) b.project_root else try std.fs.path.join(a, &.{ b.project_root, out_dir });
        try b.checkInputs(req, out_dir);
        const argv = try b.commandLine(a, req);

        var raw: [8]u8 = undefined;
        std.crypto.random.bytes(&raw);
        const hex = std.fmt.bytesToHex(raw, .lower);
        const run_dir = try std.fs.path.join(a, &.{ b.scratch, try std.fmt.allocPrint(a, "run-{s}", .{&hex}) });
        const spec = try b.makeSpec(a, req, argv, out_dir, out_path, run_dir);
        if (try sb.spec.validate(a, spec)) |r| return b.refuseSpec(req, r);

        try std.fs.cwd().makePath(b.scratch);
        try std.fs.cwd().makeDir(run_dir);
        defer removeRun(run_dir, spec.dir, b.max_unlock_depth);
        try b.layOut(a, req, run_dir);

        const started = std.time.nanoTimestamp();
        const res = try b.runner(b, a, spec);
        const took_us: u64 = @intCast(@divFloor(@max(0, std.time.nanoTimestamp() - started), std.time.ns_per_us));

        const status: executor.Status = switch (res.status) {
            .exited => |c| .{ .exited = c },
            .signaled => |s| .{ .signaled = s },
            .timed_out => .timed_out,
        };
        const outputs = try a.alloc(executor.Produced, req.outputs.len);
        @memset(outputs, .missing);
        if (status == .exited and status.exited == 0) {
            const out_root = try std.fs.path.join(a, &.{ spec.dir, "out" });
            var root = try std.fs.cwd().openDir(out_root, .{ .iterate = req.writable != null });
            defer root.close();
            if (req.writable != null) {
                outputs[0] = try readWritable(a, root);
            } else for (req.outputs, spec.outputs, res.outputs, outputs) |o, declared, state, *p| {
                p.* = try readOutput(a, root, declared.path, state, o.type == .file_or_directory);
            }
        }
        return .{ .status = status, .stdout = res.stdout, .stderr = res.stderr, .duration_us = took_us, .outputs = outputs };
    }

    /// Refuses a writable directory that is not below a directory input, or is not the one output of `req`.
    fn checkWritable(b: *Bridge, req: executor.Request, w: executor.Writable) anyerror!void {
        const held = for (req.inputs) |in| {
            if (in.what == .directory and in.path.len < w.at.len and sb.spec.within(w.at, in.path)) break true;
        } else false;
        if (!held or !sb.spec.isRelative(w.at)) {
            return b.refuse(error.WritableNotInInput, "the writable directory `{s}` is not a path below a directory input of the action, in its one spelling", .{w.at});
        }
        if (req.outputs.len != 1 or !std.mem.eql(u8, req.outputs[0].path, w.at)) {
            return b.refuse(error.WritableNotOutput, "the writable directory `{s}` is not the one output of the action", .{w.at});
        }
    }

    /// Refuses an input that is not a file, a directory or a path below the project's root, one inside the outputs directory or holding it;
    /// a request's writable directory may be in an input that holds it (`checkWritable`).
    fn checkInputs(b: *Bridge, req: executor.Request, out_dir: []const u8) anyerror!void {
        for (req.inputs) |in| {
            if (!sb.spec.isRelative(in.path)) {
                return b.refuse(error.InputPathBad, "the input `{s}` is not a path below the project's root in its one spelling", .{in.path});
            }
            if (in.what == .symlink) {
                return b.refuse(error.InputIsSymlink, "the input `{s}` is a symbolic link, and the sandbox mounts files and directories", .{in.path});
            }
            const holds = sb.spec.within(out_dir, in.path) and req.writable == null;
            if (out_dir.len == 0 or sb.spec.within(in.path, out_dir) or holds) {
                return b.refuse(
                    error.InputInOutputDir,
                    "the input `{s}` is inside the outputs directory `{s}` or holds it, and the sandbox mounts its inputs read-only apart from it: " ++
                        "write the action's outputs to a directory of their own",
                    .{ in.path, if (out_dir.len == 0) "." else out_dir },
                );
            }
        }
    }

    /// The command line of the sandbox: `req.argv` with its first made absolute below the project's root, an input or below one.
    fn commandLine(b: *Bridge, a: Allocator, req: executor.Request) anyerror![]const []const u8 {
        const first = req.argv[0];
        const exe = if (std.fs.path.isAbsolute(first)) first else try std.fs.path.join(a, &.{ b.project_root, first });
        const below = exe.len > b.project_root.len and std.mem.startsWith(u8, exe, b.project_root) and exe[b.project_root.len] == '/';
        var found = false;
        if (below) for (req.inputs) |in| {
            if (sb.spec.within(exe[b.project_root.len + 1 ..], in.path)) found = true;
        };
        if (!found) return b.refuse(error.ArgvNotInput, "the command `{s}` is not an input of the action, nor below a directory input", .{first});
        const argv = try a.dupe([]const u8, req.argv);
        argv[0] = exe;
        return argv;
    }

    /// The spec the sandbox is run with: each input at its path below the project's root, its source where `layOut` puts it.
    fn makeSpec(b: *Bridge, a: Allocator, req: executor.Request, argv: []const []const u8, out_dir: []const u8, out_path: []const u8, run_dir: []const u8) anyerror!sb.Spec {
        const inputs = try a.alloc(sb.spec.Input, req.inputs.len);
        for (req.inputs, inputs) |in, *s| s.* = .{
            .path = try std.fs.path.join(a, &.{ b.project_root, in.path }),
            .source = try std.fs.path.join(a, &.{ run_dir, "in", in.path }),
            // A file or a directory: `checkInputs` refused a link.
            .kind = if (in.what == .directory) .directory else if (in.mode & 0o111 != 0) .executable else .file,
        };
        // The writable directory is the outputs directory itself, which `readWritable` reads: no output below it is declared.
        const declared = req.outputs[0..if (req.writable == null) req.outputs.len else 0];
        const outputs = try a.alloc(sb.spec.Output, declared.len);
        for (declared, outputs) |o, *s| s.* = .{
            // `out_dir` is not empty here: when it is, `checkInputs` refuses every input, and with none `commandLine` finds no command.
            .path = o.path[out_dir.len + 1 ..],
            // The sandbox judges a kind; an output of either kind is judged a file, and read as a directory by `readOutput` when it is one.
            .kind = if (o.type == .directory) .directory else .file,
        };
        var env: std.ArrayList(sb.spec.EnvVar) = .empty;
        for (req.env) |pair| {
            if (std.mem.eql(u8, pair.key, "HOME") or std.mem.eql(u8, pair.key, "TMPDIR")) continue;
            try env.append(a, .{ .name = pair.key, .value = pair.value });
        }
        return .{
            .argv = argv,
            .env = env.items,
            .inputs = inputs,
            .outputs = outputs,
            .dir = try std.fs.path.join(a, &.{ run_dir, "sb" }),
            .out_path = out_path,
            .out_start = if (req.writable == null) null else try std.fs.path.join(a, &.{ run_dir, "start" }),
            .cwd = if (req.cwd.len == 0) b.project_root else try std.fs.path.join(a, &.{ b.project_root, req.cwd }),
            .timeout_ns = if (req.timeout_seconds) |s| @as(u64, s) * std.time.ns_per_s else null,
        };
    }

    /// Refuses what `sandbox.spec.validate` refused, naming the input or the output it is about.
    fn refuseSpec(b: *Bridge, req: executor.Request, r: sb.spec.Refusal) anyerror {
        const reason = @tagName(r.reason);
        const named: []const u8 = if (std.mem.startsWith(u8, reason, "input_")) req.inputs[r.index].path else if (std.mem.startsWith(u8, reason, "output_")) req.outputs[r.index].path else "";
        return b.refuse(error.SandboxRefused, "the sandbox refuses the action: {s} (`{s}`)", .{ reason, named });
    }

    /// Lays each input of `req` out under `<run_dir>/in`, and what its writable directory starts as at `<run_dir>/start`.
    fn layOut(b: *Bridge, a: Allocator, req: executor.Request, run_dir: []const u8) anyerror!void {
        const in_dir = try std.fs.path.join(a, &.{ run_dir, "in" });
        try std.fs.cwd().makeDir(in_dir);
        var root = try std.fs.cwd().openDir(in_dir, .{});
        defer root.close();
        for (req.inputs) |in| {
            b.at = in.path;
            if (std.fs.path.dirname(in.path)) |parent| try root.makePath(parent);
            // A file or a directory: `checkInputs` refused a link.
            if (in.what != .directory) {
                try b.layFile(root, in.path, in.mode, in.what.file);
                continue;
            }
            try root.makeDir(in.path);
            var d = try root.openDir(in.path, .{ .iterate = true }); // `iterate`: `layTree` changes its permissions, which a directory opened without it does not allow
            defer d.close();
            try b.layTree(d, in.what.directory, 0);
        }
        if (req.writable) |w| try b.layStart(a, w, run_dir);
    }

    /// Lays what the writable directory `w` starts as out at `<run_dir>/start`.
    fn layStart(b: *Bridge, a: Allocator, w: executor.Writable, run_dir: []const u8) anyerror!void {
        b.at = w.at;
        const path = try std.fs.path.join(a, &.{ run_dir, "start" });
        try std.fs.cwd().makeDir(path);
        var d = try std.fs.cwd().openDir(path, .{ .iterate = true });
        defer d.close();
        try b.layTree(d, w.start, 0);
        for (reserved) |name| {
            // Absent, as it must be. A look that fails otherwise hides nothing: the sandbox then fails to make the name.
            _ = std.posix.fstatat(d.fd, name, std.posix.AT.SYMLINK_NOFOLLOW) catch continue;
            return b.refuse(error.WritableReserved, "the directory `{s}` holds `{s}`, which the sandbox makes there for HOME or TMPDIR", .{ w.at, name });
        }
    }

    /// The file `name` of `dir`, holding the blob's bytes, readable by its owner and executable when `mode` has an execute bit.
    fn layFile(b: *Bridge, dir: std.fs.Dir, name: []const u8, mode: executor.Mode, blob: executor.Blob) anyerror!void {
        const bytes = (try records.get_blob(b.gpa, b.store, blob)) orelse return b.missing();
        defer b.gpa.free(bytes);
        const permissions: std.fs.File.Mode = (mode & 0o777) | 0o400 | (if (mode & 0o111 != 0) @as(std.fs.File.Mode, 0o100) else 0);
        const f = try dir.createFile(name, .{ .exclusive = true, .mode = permissions });
        defer f.close();
        try f.writeAll(bytes);
    }

    /// The entries of the folder record `digest` laid out in `dir`, and `dir`'s permissions those of the record (the owner's bits kept).
    fn layTree(b: *Bridge, dir: std.fs.Dir, digest: executor.Digest, depth: usize) anyerror!void {
        if (depth > max_input_depth) return b.refuse(error.InputTooDeep, "the input `{s}` holds directories nested deeper than {d}", .{ b.at, max_input_depth });
        const key = tstr.keyOf(digest);
        const bytes = b.store.get(b.gpa, &key) catch |e| return if (e == error.NotFound) b.missing() else e;
        defer b.gpa.free(bytes);
        if (!std.mem.eql(u8, &tstr.digestOf(bytes), &digest)) {
            return b.refuse(error.TreeWrongDigest, "the store's folder record of the input `{s}` is not the one its digest names", .{b.at});
        }
        var arena = std.heap.ArenaAllocator.init(b.gpa);
        defer arena.deinit();
        const rec = try tstr.parse(arena.allocator(), bytes);
        for (rec.children) |child| switch (child) {
            .file => |f| try b.layFile(dir, f.name, f.mode, .{ .size = f.size, .sha256 = f.sha256 }),
            .dir => |d| {
                try dir.makeDir(d.name);
                var sub = try dir.openDir(d.name, .{ .iterate = true });
                defer sub.close();
                try b.layTree(sub, d.digest, depth + 1);
            },
            .symlink => |l| try dir.symLink(l.target, l.name, .{}),
        };
        try dir.chmod((rec.mode & 0o777) | 0o700);
    }

    fn missing(b: *Bridge) anyerror {
        return b.refuse(error.InputMissing, "the store holds no object of the input `{s}`", .{b.at});
    }
};

/// The sandbox of this system, run on `spec`; a failure says what failed in `Bridge.why`.
pub fn kernel(b: *Bridge, a: Allocator, spec: sb.Spec) anyerror!sb.Result {
    var diag: os_sandbox.Diagnostic = .none;
    const result = if (builtin.os.tag == .macos) sb.macos.run(sb.os.darwin, a, spec, &diag) else sb.linux.run(sb.os.kernel, a, spec, &diag);
    const ran = result catch |e| return b.refuse(e, "the sandbox failed: {s} {any}", .{ @errorName(e), diag });
    return ran;
}

/// The deepest directory below the project's root that holds every output of `req`, as a path below it ("" for the root itself): the
/// parent of the one output, or what the parents of all of them have in common.
pub fn outputDir(req: executor.Request) []const u8 {
    var dir = parentOf(req.outputs[0].path);
    for (req.outputs[1..]) |o| {
        const parent = parentOf(o.path);
        while (dir.len != 0 and !sb.spec.within(parent, dir)) dir = parentOf(dir);
    }
    return dir;
}

/// `path` without its last name, "" for a name alone.
fn parentOf(path: []const u8) []const u8 {
    return path[0 .. std.mem.lastIndexOfScalar(u8, path, '/') orelse 0];
}

/// What the command left at the output `rel` of the outputs directory `root`, `state` being what the sandbox found there.
fn readOutput(a: Allocator, root: std.fs.Dir, rel: []const u8, state: sb.spec.OutputState, either: bool) anyerror!executor.Produced {
    const read = state == .present or (state == .wrong_kind and either);
    if (!read) return .missing;
    return readNode(a, root, rel, std.mem.count(u8, rel, "/"), 0);
}

/// The entry `name` of `dir` as the executor takes it, nothing followed. `climb` is how many levels above the entry a link of its may lead
/// and stay inside the output, and `nest` how deep the entry is below the output (0 for the output itself).
fn readNode(a: Allocator, dir: std.fs.Dir, name: []const u8, climb: usize, nest: usize) anyerror!executor.Produced {
    if (nest > sb.outputs.max_depth) return .missing;
    const st = try std.posix.fstatat(dir.fd, name, std.posix.AT.SYMLINK_NOFOLLOW);
    if (std.posix.S.ISLNK(st.mode)) {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const text = try dir.readLink(name, &buf);
        if (sb.outputs.leaves(text, climb)) return .missing;
        return .{ .symlink = try a.dupe(u8, text) };
    }
    if (std.posix.S.ISREG(st.mode)) {
        const mode: executor.Mode = if (st.mode & 0o111 != 0) 0o755 else 0o644;
        return .{ .file = .{ .mode = mode, .bytes = try dir.readFileAlloc(a, name, std.math.maxInt(usize)) } };
    }
    if (!std.posix.S.ISDIR(st.mode)) return .missing;
    var sub = try dir.openDir(name, .{ .iterate = true, .no_follow = true });
    defer sub.close();
    return readEntries(a, sub, nest, &.{});
}

/// The directory open at `dir`, `nest` levels below the output, without its entries named in `skip`.
fn readEntries(a: Allocator, dir: std.fs.Dir, nest: usize, skip: []const []const u8) anyerror!executor.Produced {
    var entries: std.ArrayList(executor.Entry) = .empty;
    var it = dir.iterate();
    next: while (try it.next()) |e| {
        for (skip) |name| if (std.mem.eql(u8, e.name, name)) continue :next;
        const own = try a.dupe(u8, e.name);
        try entries.append(a, .{ .name = own, .node = try readNode(a, dir, own, nest, nest + 1) });
    }
    return .{ .directory = .{ .entries = entries.items } };
}

/// What a command left in its writable directory, the outputs directory `root`: all but what the sandbox makes there.
fn readWritable(a: Allocator, root: std.fs.Dir) anyerror!executor.Produced {
    return readEntries(a, root, 0, &reserved);
}

/// Removes the run's directory, after making every directory the command left below the outputs directory usable by its owner, as deep as
/// `max_depth` levels below it.
pub fn removeRun(run_dir: []const u8, sandbox_dir: []const u8, max_depth: usize) void {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (std.fmt.bufPrint(&buf, "{s}/out", .{sandbox_dir})) |out| {
        if (std.fs.cwd().openDir(out, .{ .iterate = true, .no_follow = true })) |opened| {
            var d = opened;
            defer d.close();
            unlock(d, 0, max_depth);
        } else |_| {}
    } else |_| {}
    std.fs.cwd().deleteTree(run_dir) catch {};
}

/// The directory `name` of `dir` with the owner's every permission, opened; an error when either step fails.
fn unlockOne(dir: std.fs.Dir, name: []const u8) !std.fs.Dir {
    try std.posix.fchmodat(dir.fd, name, 0o700, 0);
    return dir.openDir(name, .{ .iterate = true, .no_follow = true });
}

/// Gives the owner every permission on each directory below `dir`, links not followed: a command can leave a directory it cannot be
/// removed from (a copy of a read-only tree). A directory that cannot be made usable is left, with what is below it.
fn unlock(dir: std.fs.Dir, depth: usize, max_depth: usize) void {
    if (depth > max_depth) return;
    var it = dir.iterate();
    while (it.next() catch null) |e| {
        if (e.kind != .directory) continue;
        var sub = unlockOne(dir, e.name) catch continue;
        defer sub.close();
        unlock(sub, depth + 1, max_depth);
    }
}
