//! The Linux sandbox of the harness's builds (engine/testdata/sandboxes.zig says what both its sandboxes lay out): engine/sandbox's
//! `linux.run`, which runs a process with only its declared inputs, read-only, one writable directory, a clean environment and no
//! network, in namespaces of its own.
//!
//! Each `run` of an action works in a directory of its own below the scratch directory, `<scratch>/<n>`, removed when the run ends:
//!
//! - `in/<path>`: each declared input (a link input is not written: the toolbox makes it), laid out from the store as sandboxes.zig's
//!   `layout` gives it, a file with its bytes and mode, a directory with its entries;
//! - `sb`: the sandbox's own directory (`Spec.dir`), where it mounts its root and keeps the outputs directory, `sb/out`.
//!
//! The spec: the toolbox at `/toolbox` (an executable input) and each input written at `/i/<path>`; the outputs directory at
//! `/project`, also the working directory; the action's outputs, a declared directory as a directory and anything else as a file; the
//! action's environment but `HOME` and `TMPDIR`, which the sandbox sets; its timeout. The command is `/toolbox` with
//! sandboxes.zig's `launcherArgs`. What is at each output once the process ended is read back from `sb/out/<path>`, a link not followed.
//!
//! A run that the sandbox refuses or cannot make (`linux.run`'s error, its diagnostic written to the error the executor gives) is the
//! sandbox's error: the build cannot run, and says why.

const std = @import("std");
const Allocator = std.mem.Allocator;
const testdata = @import("testdata");
const sandbox = @import("sandbox");
const executor = testdata.executor;
const sandboxes = testdata.sandboxes;
const toolbox = testdata.toolbox;
const ObjectStore = testdata.ObjectStore;
const spec = sandbox.spec;

/// The program's Linux sandbox: the toolbox, the scratch directory (both absolute), and the number of runs so far, which names each
/// run's directory.
pub const Linux = struct {
    toolbox: []const u8,
    scratch: []const u8,
    runs: usize = 0,
    os: sandbox.os.Os = sandbox.os.kernel,
    /// What runs a spec: engine/sandbox's `linux.run`; a unit test gives one of its own, which runs no process.
    runner: *const @TypeOf(sandbox.linux.run) = &sandbox.linux.run,
    /// The last run's diagnostic, when `linux.run` failed.
    diag: sandbox.linux.Diagnostic = .none,

    pub fn opener(l: *Linux) testdata.build.Opener {
        return .{ .ctx = l, .open = open };
    }

    fn open(ctx: *anyopaque, a: Allocator, s: ObjectStore) anyerror!executor.Sandbox {
        const o = try a.create(Over);
        o.* = .{ .l = @ptrCast(@alignCast(ctx)), .store = s };
        return .{ .ctx = o, .vtable = &.{ .run = Over.run } };
    }
};

/// The sandbox over one build's store.
const Over = struct {
    l: *Linux,
    store: ObjectStore,

    fn run(ctx: *anyopaque, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        const o: *Over = @ptrCast(@alignCast(ctx));
        const dir = try std.fmt.allocPrint(a, "{s}/{d}", .{ o.l.scratch, o.l.runs });
        o.l.runs += 1;
        const finished = o.runIn(a, req, dir);
        // The run's directory is removed whatever the run answered. One that cannot be removed (it could not be made either) leaves
        // the run's answer as it is.
        std.fs.cwd().deleteTree(dir) catch {};
        return finished;
    }

    /// `run` in the run's directory `dir`, which it makes.
    fn runIn(o: *Over, a: Allocator, req: executor.Request, dir: []const u8) anyerror!executor.Finished {
        const l = o.l;
        const in_dir = try std.fs.path.join(a, &.{ dir, "in" });
        try std.fs.cwd().makePath(in_dir);

        var inputs: std.ArrayList(spec.Input) = try .initCapacity(a, 1 + req.inputs.len);
        inputs.appendAssumeCapacity(.{ .path = "/toolbox", .source = l.toolbox, .kind = .executable });
        for (req.inputs) |in| {
            if (in.what == .symlink) continue;
            const at = try std.fs.path.join(a, &.{ in_dir, in.path });
            // The directory the input is in: `join` leaves out an empty part, so an input at the top is in `in` itself.
            try std.fs.cwd().makePath(try std.fs.path.join(a, &.{ in_dir, std.fs.path.dirname(in.path) orelse "" }));
            try sandboxes.layout(a, o.store, .{ .path = at, .mode = in.mode, .what = in.what }, o, write);
            inputs.appendAssumeCapacity(.{
                .path = try std.mem.concat(a, u8, &.{ toolbox.inputs_dir, "/", in.path }),
                .source = at,
                .kind = switch (in.what) {
                    .file => if (in.mode & 0o111 != 0) .executable else .file,
                    else => .directory,
                },
            });
        }
        var env: std.ArrayList(spec.EnvVar) = .empty;
        for (req.env) |e| {
            if (std.mem.eql(u8, e.key, "HOME") or std.mem.eql(u8, e.key, "TMPDIR")) continue;
            try env.append(a, .{ .name = e.key, .value = e.value });
        }
        const outputs = try a.alloc(spec.Output, req.outputs.len);
        for (req.outputs, outputs) |x, *y| y.* = .{ .path = x.path, .kind = if (x.type == .directory) .directory else .file };
        const argv = try std.mem.concat(a, []const u8, &.{ &.{"/toolbox"}, try sandboxes.launcherArgs(a, req) });
        const sb = try std.fs.path.join(a, &.{ dir, "sb" });
        const s: spec.Spec = .{
            .argv = argv,
            .env = env.items,
            .inputs = inputs.items,
            .outputs = outputs,
            .dir = sb,
            .out_path = testdata.build.project_root,
            .cwd = testdata.build.project_root,
            .timeout_ns = if (req.timeout_seconds) |t| @as(u64, t) * std.time.ns_per_s else null,
        };
        const r = l.runner(l.os, a, s, &l.diag) catch |e| {
            // The executor gives the build the error alone: what failed is written here, beside the report.
            std.debug.print("buck2_cases: the Linux sandbox failed: {s} {any}\n", .{ @errorName(e), l.diag });
            return e;
        };
        const produced = try a.alloc(executor.Produced, req.outputs.len);
        const out_dir = try std.fs.path.join(a, &.{ sb, "out" });
        for (req.outputs, r.outputs, produced) |x, state, *p| {
            p.* = if (state == .missing) .missing else try read(a, try std.fs.path.join(a, &.{ out_dir, x.path }));
        }
        return .{
            .status = status(r.status),
            .stdout = r.stdout,
            .stderr = r.stderr,
            .outputs = produced,
        };
    }
};

/// The sandbox's status as the executor's.
pub fn status(s: spec.Status) executor.Status {
    return switch (s) {
        .exited => |c| .{ .exited = c },
        .signaled => |n| .{ .signaled = n },
        .timed_out => .timed_out,
    };
}

/// Whether the machine `os` lets an unprivileged process make a user namespace and write "deny" to its setgroups, the first thing the
/// sandbox's init does: asked in a forked child (`probe`), which makes the namespace and exits with what it found; this process is
/// left as it was. A fake `os` whose fork answers 0 runs the child's part in the calling process, and its exit returns.
pub fn userNamespacesOn(os: sandbox.os.Os) bool {
    const sys = sandbox.os;
    var args = sys.CloneArgs{ .exit_signal = std.os.linux.SIG.CHLD };
    const pid = sys.clone3(os, &args);
    if (pid == 0) {
        sys.exitGroup(os, probe(os));
        return false;
    }
    if (sys.failed(pid)) return false;
    var waited: u32 = 0;
    if (sys.failed(sys.wait4(os, @intCast(pid), &waited))) return false;
    return std.os.linux.W.IFEXITED(waited) and std.os.linux.W.EXITSTATUS(waited) == 0;
}

/// The child's part of `userNamespacesOn`: 0 when it made a user namespace and wrote "deny" to its setgroups; else the step that failed,
/// 1 the namespace, 2 the open, 3 the write.
pub fn probe(os: sandbox.os.Os) u8 {
    const sys = sandbox.os;
    if (sys.failed(os.call(os.ctx, .unshare, .{ std.os.linux.CLONE.NEWUSER, 0, 0, 0, 0, 0 }))) return 1;
    const fd = sys.openat(os, sys.AT_FDCWD, "/proc/self/setgroups", .{ .ACCMODE = .WRONLY }, 0);
    if (sys.failed(fd)) return 2;
    if (sys.write(os, @intCast(fd), "deny") != 4) return 3;
    return 0;
}

/// Writes one thing of an input below the run's `in` directory.
fn write(_: *anyopaque, it: sandboxes.Item) anyerror!void {
    switch (it.what) {
        .file => |f| try std.fs.cwd().writeFile(.{ .sub_path = it.path, .data = f.bytes, .flags = .{ .mode = f.mode } }),
        .directory => try std.fs.cwd().makePath(it.path),
        .symlink => |text| try std.fs.cwd().symLink(text, it.path, .{}),
    }
}

/// What is at `path`, a link not followed, a directory with its entries.
pub fn read(a: Allocator, path: []const u8) anyerror!executor.Produced {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    if (std.fs.cwd().readLink(path, &buf)) |text| return .{ .symlink = try a.dupe(u8, text) } else |e| switch (e) {
        error.NotLink => {},
        error.FileNotFound => return .missing,
        else => return e,
    }
    const st = try std.fs.cwd().statFile(path);
    if (st.kind == .directory) {
        var d = try std.fs.cwd().openDir(path, .{ .iterate = true });
        defer d.close();
        var entries: std.ArrayList(executor.Entry) = .empty;
        var it = d.iterate();
        while (try it.next()) |e| {
            try entries.append(a, .{ .name = try a.dupe(u8, e.name), .node = try read(a, try std.fs.path.join(a, &.{ path, e.name })) });
        }
        return .{ .directory = .{ .mode = @intCast(st.mode & 0o7777), .entries = entries.items } };
    }
    return .{ .file = .{ .mode = @intCast(st.mode & 0o7777), .bytes = try std.fs.cwd().readFileAlloc(a, path, std.math.maxInt(u32)) } };
}
