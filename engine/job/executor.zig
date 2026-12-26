//! The action executor: one action record in, its outputs out. `execute` makes the action's key (engine/key/action_key.zig), looks up its
//! cache record `ac/<key>` in the namespaces a lookup from `ns` reads (engine/store/records.zig), and gives that record's outputs when the
//! store holds every object it names: a hit, and nothing runs. On a miss it checks that the store holds every input, runs the action, hashes
//! what it wrote, stores those bytes create-only, and then writes the record to `ns`. A second build of the same action finds the record and
//! runs no process.
//!
//! A `run` action runs in a `Sandbox`: an interface the job hands in, since this module reaches no file system and no process. Each call of
//! `Sandbox.run` is one fresh sandbox: it is handed the inputs by their digests (this module checks only that the store holds each), runs
//! the command, and hands back what it found at each declared output (`Produced`). The interface holds no store: whatever adapts a sandbox
//! to it lays the inputs out without handing the command the store, so what a command writes is an output of the action and nothing else,
//! whatever its name, and a command cannot write a record of the cache. A run's timeout is handed to the sandbox and is not in the key: a
//! run that times out stores no record.
//!
//! The other kinds run here, in-process, and are cached the same way: `write`, `write_json` and `write_macros_to_file` store their bytes;
//! `copy` gives its input's digest at the output's path (or, in symlink mode, a link to the input); `symlinked_dir` builds a directory of its
//! entries, each a copy of its input or a link to it.
//!
//! **npm.** `npm_unpack` and `npm_tree` run here too (npm.zig says what each does): the first unpacks one tarball the way npm does, the
//! second lays out the node_modules tree of a lockfile as `npm ci --ignore-scripts` does, from the unpacked directories by their digests,
//! reading no file's bytes. Each gives one directory output; a tarball or a tree npm would refuse is `error.NpmRefused` with the words in
//! `Failure.message`. An `npm_scripts` reads the install scripts of one package of a tree here, and runs each of their commands in the
//! sandbox, one run after another: each run may write the package's directory only (`Request.writable`), starting as the last run left it,
//! and the action's one output is that directory once the last command ran. A command that fails gives `Outcome.failed`, as a run's does,
//! and no later command runs; a package npm would build with node-gyp, or a script that cannot be read without a shell, is
//! `error.NpmRefused` before anything runs.
//!
//! **Downloads.** A `download_file` is an ordinary action too: its key is made from its record like any other's, so from its pins, its size,
//! its executable bit and its output, never its URL (key/docs/action-cache.md), and a mirror finds the record a first fetch wrote. On a miss
//! the bytes are fetched by a `Fetcher` the job hands in (the `fetch` module's `Fetch`, which comes after this module): it downloads them,
//! checks them against every pin and stores them create-only as a blob, and gives the blob; this module makes it the output, a file of
//! mode 0o755 when the download is executable and 0o644 otherwise, and writes the record. Bytes that are not the pinned ones are the
//! fetcher's error, given unchanged: nothing is stored and no record is written. With no fetcher a `download_file` is refused
//! (`error.FetchAction`), and so is a `cas_artifact` always: it reads a blob of the store, which this module does not run yet.
//!
//! **Outputs.** A file output is its mode and the blob of its bytes (`cas/l/<sha256>`). A directory output is the digest of the folder
//! record of its root (`trees/<sha256>`, engine/store/tstr.zig), made from its entries: each directory's entries sorted by name, each file
//! by its mode, size and SHA-256, each directory by the digest of its own record, each link by its text. A link output is its text. The
//! record lists the outputs sorted by path, as the cache record's form has them (engine/store/ac_record.zig).
//!
//! **Order of writes.** Every blob and folder record first, then the record: a reader never finds a record whose objects are still to come.
//! Each write is create-only; a record already under the key stays (the first of two jobs that ran one key gives the stored result), and
//! `Ran.put` says so.
//!
//! **Repeat runs.** With `Options.verify_repeat` (what a `--verify-repeat` flag sets, in the command that drives builds once it has one), a
//! `run` action runs twice, in two fresh sandboxes, and the digests of its outputs must be the same: an action that writes the time, a
//! random number or a path of its sandbox fails with `error.NotRepeatable`, `Failure` naming the action and the first output that differs,
//! and nothing is stored.
//!
//! **Failures.** A command that exits nonzero, is killed by a signal or runs out of time gives `Outcome.failed`: no record is written, so the
//! next build runs it again; its stdout and stderr are stored as blobs and the outcome names them, for the job to show and to give the
//! action's error handler. Every other failure is an error named below, with `Failure` saying which action and which path.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const record = @import("actions").record;
const action_key = @import("key").action_key;
const store = @import("store");
const ac = store.ac_record;
const records = store.records;
const tstr = store.tstr;
const npm = @import("npm.zig");

pub const Digest = ac.Digest;
pub const Blob = ac.Blob;
pub const Mode = tstr.Mode;
pub const Namespace = records.Namespace;

/// One input of an action as the job lays it out: where the sandbox puts it (below its root: the action key's input path), its mode, and
/// what is there.
pub const Input = struct {
    path: []const u8,
    /// Permission bits with setuid, setgid and sticky (of a directory: of its root).
    mode: Mode,
    what: What,

    pub const What = union(enum) {
        /// A file: the blob of its bytes.
        file: Blob,
        /// A directory: the digest of its root's folder record.
        directory: Digest,
        /// A symbolic link: its text.
        symlink: []const u8,
    };
};

/// An action as the job hands it over: its record, after rendering, and what the job knows of its inputs.
pub const Action = struct {
    record: record.Record,
    /// One for each input of the record, in its order.
    inputs: []const Input,
    /// The digests of the tools the action runs with, besides its inputs: in its key, and handed to the sandbox.
    tools: []const Digest = &.{},
    /// The properties of the execution platform, as its executor reports them: in the key.
    platform: []const record.Pair = &.{},
};

/// What a sandbox is asked to run.
pub const Request = struct {
    /// A run's `exe`, then its `arguments`.
    argv: []const []const u8,
    env: []const record.Pair,
    inputs: []const Input,
    tools: []const Digest,
    /// The outputs the command must write, below the project's root.
    outputs: []const record.Output,
    timeout_seconds: ?u32,
    /// The directory the command starts in, below the root; empty for the root.
    cwd: []const u8 = "",
    /// For an `npm_scripts` command, the package's directory it may write; null for a `run`, which writes its outputs only.
    writable: ?Writable = null,
};

/// A directory of an input that a command may write (an `npm_scripts` command's package): the sandbox puts a writable directory at `at`
/// (a path below an input directory), holding what the directory `start` (the digest of its folder record, in the store) holds, in place
/// of what the input holds there; and what is at `at` when the command ends is the request's one output.
pub const Writable = struct {
    at: []const u8,
    start: Digest,
};

/// How the command ended.
pub const Status = union(enum) {
    exited: u8,
    signaled: u8,
    timed_out,
};

/// What a sandbox found at an output's path once the command had ended.
pub const Produced = union(enum) {
    missing,
    file: File,
    directory: Dir,
    /// A symbolic link: its text.
    symlink: []const u8,
};

pub const File = struct { mode: Mode, bytes: []const u8 };

/// A directory and its entries, in any order, each name once.
pub const Dir = struct { mode: Mode = tstr.dir_mode, entries: []const Entry };

/// An entry of a directory: never `missing`.
pub const Entry = struct { name: []const u8, node: Produced };

/// What one sandbox run gave.
pub const Finished = struct {
    status: Status,
    stdout: []const u8 = "",
    stderr: []const u8 = "",
    /// How long the command ran, as the sandbox measured it.
    duration_us: u64 = 0,
    /// One for each of the request's outputs, in its order. Read only when the command exited 0.
    outputs: []const Produced,
};

/// Where `run` actions run. Each call of `run` is a fresh sandbox; the bytes it gives back are made in the allocator it is handed.
pub const Sandbox = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        run: *const fn (ctx: *anyopaque, a: Allocator, req: Request) anyerror!Finished,
    };

    pub fn run(s: Sandbox, a: Allocator, req: Request) anyerror!Finished {
        return s.vtable.run(s.ctx, a, req);
    }
};

/// Where `download_file` actions are fetched (see the file comment). `download` fetches the bytes of `d` from its URL, checks them against
/// each of its pins (and its size when it has one), stores them create-only as a blob of `s`, and gives the blob. Bytes that are not the
/// pinned ones store nothing and are an error, which `execute` gives unchanged.
pub const Fetcher = struct {
    ctx: *anyopaque,
    vtable: *const VTable,

    pub const VTable = struct {
        download: *const fn (ctx: *anyopaque, a: Allocator, s: ObjectStore, d: record.Download) anyerror!Blob,
    };

    pub fn download(f: Fetcher, a: Allocator, s: ObjectStore, d: record.Download) anyerror!Blob {
        return f.vtable.download(f.ctx, a, s, d);
    }
};

pub const Options = struct {
    /// Run each `run` action twice and refuse outputs whose digests differ (`error.NotRepeatable`).
    verify_repeat: bool = false,
    /// What fetches a `download_file` on a miss; with none it is refused (`error.FetchAction`).
    fetcher: ?Fetcher = null,
};

/// An action whose record was found: nothing ran.
pub const Hit = struct {
    key: action_key.Key,
    /// Sorted by path.
    outputs: []const ac.Output,
    /// The namespace the record was read from.
    namespace: Namespace,
};

/// An action that ran and succeeded, its outputs stored and its record written to the namespace `execute` was given.
pub const Ran = struct {
    key: action_key.Key,
    /// Sorted by path.
    outputs: []const ac.Output,
    /// `existed` when a record was already under the key: it stays, and this run's outputs are stored beside it.
    put: records.Put,
};

/// A command that did not exit 0: no record was written.
pub const Failed = struct {
    key: action_key.Key,
    status: Status,
    /// The blobs of what it wrote to stdout and stderr, stored.
    stdout: Blob,
    stderr: Blob,
};

pub const Outcome = union(enum) {
    hit: Hit,
    ran: Ran,
    failed: Failed,
};

/// Which action an error is about, and which path.
pub const Failure = struct {
    /// The action's category, and its identifier after a space when it has one.
    action: []const u8 = "",
    /// What the error names: the path action_key.zig refused, the input the store lacks, the output that is missing, of the wrong kind or
    /// differs between two runs, or the directory entry refused.
    path: []const u8 = "",
    /// The words of an `error.NpmRefused`; empty for every other error.
    message: []const u8 = "",
};

/// The errors `execute` names; any other is the store's or the sandbox's, unchanged.
pub const Error = error{
    /// Not one input for each input of the record (or for a `copy`, not one input).
    InputsMismatch,
    /// The store lacks an input's object: `Failure.path` is the input's path, or the path below a directory input.
    InputMissing,
    /// A `download_file` with no `Options.fetcher`, or a `cas_artifact`.
    FetchAction,
    /// The sandbox gave not one output for each declared output, or a `write_macros_to_file` has not one content for each output.
    OutputsMismatch,
    /// A declared output whose path is not below the project's root (empty, absolute, or a name of it empty, `.` or `..`), or a path two
    /// outputs have: `Failure.path`. Refused before anything runs.
    BadOutputPath,
    /// The command exited 0 and left a declared output unwritten: `Failure.path`.
    OutputMissing,
    /// A file where a directory was declared, or the other way round: `Failure.path`.
    OutputWrongKind,
    /// A directory entry that cannot be stored: missing, a name that is not a name or not UTF-8, a link's text that is not UTF-8, a name
    /// twice; or a `symlinked_dir` entry whose path is not below the directory or meets another entry's. `Failure.path` is its path.
    BadOutputEntry,
    /// Two runs gave different outputs: `Failure.path` is the first output that differs.
    NotRepeatable,
    /// An `npm_unpack` or `npm_tree` whose tarball or tree npm would refuse, or an `npm_scripts` whose scripts these rules do not run:
    /// `Failure.message` says why.
    NpmRefused,
};

/// The key of `act`, as action_key.zig makes it from the record and the inputs' paths, kinds, modes and digests. A refusal of action_key.zig
/// is given unchanged, with `failure.path` its `Refusal.name`.
pub fn keyOf(a: Allocator, act: Action, failure: *Failure) anyerror!action_key.Key {
    const inputs = try a.alloc(?action_key.Input, act.inputs.len);
    for (act.inputs, inputs) |in, *k| k.* = .{ .path = in.path, .kind = switch (in.what) {
        .file => .file,
        .directory => .directory,
        .symlink => .symlink,
    }, .mode = in.mode, .digest = switch (in.what) {
        .file => |b| b.sha256,
        .directory => |d| d,
        .symlink => |s| tstr.digestOf(s),
    } };
    var refusal: action_key.Refusal = .{};
    return action_key.of(a, act.record, .{ .inputs = inputs, .tools = act.tools, .platform = act.platform }, &refusal) catch |e| {
        failure.path = refusal.name;
        return e;
    };
}

/// Runs `act`, or finds its record: see the file comment. Made in `a`; `failure` names the action and the path of an error.
pub fn execute(a: Allocator, act: Action, s: ObjectStore, ns: Namespace, sandbox: Sandbox, opts: Options, failure: *Failure) anyerror!Outcome {
    const r = act.record;
    failure.* = .{ .action = if (r.identifier) |id| try std.fmt.allocPrint(a, "{s} {s}", .{ r.category, id }) else r.category };
    const k = try keyOf(a, act, failure);
    try checkOutputPaths(r.outputs, failure);
    failure.path = "";
    if (try records.get_ac(a, s, ns, k)) |hit| return .{ .hit = .{ .key = k, .outputs = hit.record.outputs, .namespace = hit.namespace } };
    try checkInputs(a, s, act.inputs, failure);

    var h: Hashed = .{};
    var log: Finished = .{ .status = .{ .exited = 0 }, .outputs = &.{} };
    switch (r.payload) {
        .run => |run| {
            log = try runIn(a, act, run, sandbox, opts, &h, failure);
            if (!succeeded(log.status)) return .{ .failed = .{
                .key = k,
                .status = log.status,
                .stdout = try records.put_blob(s, log.stdout),
                .stderr = try records.put_blob(s, log.stderr),
            } };
        },
        .download_file => |d| {
            const f = opts.fetcher orelse return error.FetchAction;
            const o = try single(r);
            // Refused before anything is fetched or stored: a download gives a file.
            failure.path = o.path;
            if (o.type == .directory) return error.OutputWrongKind;
            failure.path = d.url;
            const b = try f.download(a, s, d);
            try h.output(a, o, .{ .file = .{ .mode = if (d.is_executable) 0o755 else 0o644, .blob = b } }, failure);
        },
        .cas_artifact => return error.FetchAction,
        .write => |w| try h.output(a, try single(r), try h.blob(a, if (w.is_executable) 0o755 else 0o644, w.content), failure),
        .write_json => |w| try h.output(a, try single(r), try h.blob(a, 0o644, w.content), failure),
        .write_macros_to_file => |w| {
            if (w.contents.len != r.outputs.len) return error.OutputsMismatch;
            for (r.outputs, w.contents) |o, c| try h.output(a, o, try h.blob(a, 0o644, c), failure);
        },
        .copy => |c| {
            const o = try single(r);
            if (act.inputs.len != 1) return error.InputsMismatch;
            try h.output(a, o, try placed(a, c.mode, c.executable, act.inputs[0], o.path), failure);
        },
        .symlinked_dir => |d| try symlinkedDir(a, act, d, try single(r), &h, failure),
        .npm_unpack => |u| try npm.unpack(a, act, u, s, &h, try single(r), failure),
        .npm_tree => |t| try npm.tree(a, act, t, s, &h, try single(r), failure),
        .npm_scripts => |x| {
            log = try npm.scripts(a, act, x, s, sandbox, &h, try single(r), failure);
            if (!succeeded(log.status)) return .{ .failed = .{
                .key = k,
                .status = log.status,
                .stdout = try records.put_blob(s, log.stdout),
                .stderr = try records.put_blob(s, log.stderr),
            } };
        },
    }
    try h.upload(s);
    const rec: ac.Record = .{
        .key = k.digest,
        .outputs = h.outputs.items,
        .exit_code = 0,
        .stdout = try records.put_blob(s, log.stdout),
        .stderr = try records.put_blob(s, log.stderr),
        .duration_us = log.duration_us,
    };
    return .{ .ran = .{ .key = k, .outputs = h.outputs.items, .put = try records.put_ac(a, s, ns, rec) } };
}

/// Whether each output's path is below the project's root and no two outputs have one: `error.BadOutputPath` naming the first that is not.
fn checkOutputPaths(outputs: []const record.Output, failure: *Failure) Error!void {
    for (outputs, 0..) |o, i| {
        failure.path = o.path;
        if (!belowRoot(o.path)) return error.BadOutputPath;
        for (outputs[0..i]) |before| if (std.mem.eql(u8, before.path, o.path)) return error.BadOutputPath;
    }
}

/// Whether `p` is a path below a root: no name of it empty (so not empty and not absolute), `.` or `..`.
pub fn belowRoot(p: []const u8) bool {
    var names = std.mem.splitScalar(u8, p, '/');
    while (names.next()) |n| {
        if (n.len == 0 or std.mem.eql(u8, n, ".") or std.mem.eql(u8, n, "..")) return false;
    }
    return true;
}

/// Whether a command that ended with `st` succeeded: it exited 0.
pub fn succeeded(st: Status) bool {
    return st == .exited and st.exited == 0;
}

/// Whether the store holds every object of `inputs`: `error.InputMissing`, with the first missing path, when it does not.
fn checkInputs(a: Allocator, s: ObjectStore, inputs: []const Input, failure: *Failure) anyerror!void {
    const held = try a.alloc(ac.Output, inputs.len);
    for (inputs, held) |in, *o| o.* = .{ .path = in.path, .what = switch (in.what) {
        .file => |b| .{ .file = .{ .mode = in.mode, .blob = b } },
        .directory => |d| .{ .directory = d },
        .symlink => |t| .{ .symlink = t },
    } };
    const missing = try ac.outputs_missing(a, s, held);
    if (missing.len != 0) {
        failure.path = missing[0].path;
        return error.InputMissing;
    }
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Runs.

/// Runs `run` in a fresh sandbox (twice with `verify_repeat`), and hashes its outputs into `h` when it succeeded. Gives the run's log: the
/// second run's when it failed.
fn runIn(a: Allocator, act: Action, run: record.Run, sandbox: Sandbox, opts: Options, h: *Hashed, failure: *Failure) anyerror!Finished {
    const req: Request = .{
        .argv = try std.mem.concat(a, []const u8, &.{ run.exe, run.arguments }),
        .env = run.env,
        .inputs = act.inputs,
        .tools = act.tools,
        .outputs = act.record.outputs,
        .timeout_seconds = run.timeout_seconds,
    };
    const first = try sandbox.run(a, req);
    if (!succeeded(first.status)) return first;
    try h.produced(a, act.record.outputs, first.outputs, failure);
    if (!opts.verify_repeat) return first;
    const second = try sandbox.run(a, req);
    if (!succeeded(second.status)) return second;
    var again: Hashed = .{};
    try again.produced(a, act.record.outputs, second.outputs, failure);
    for (h.outputs.items, again.outputs.items) |x, y| {
        if (!std.mem.eql(u8, try bytesOf(a, x), try bytesOf(a, y))) {
            failure.path = x.path;
            return error.NotRepeatable;
        }
    }
    return first;
}

/// The bytes of `o` in a cache record (ac_record.zig): its path, its kind and what the kind says. Two outputs are the same when these are.
fn bytesOf(a: Allocator, o: ac.Output) Allocator.Error![]u8 {
    var measure: ac.Out = .{};
    measure.output(o);
    var w: ac.Out = .{ .buf = try a.alloc(u8, measure.len) };
    w.output(o);
    return w.buf;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// In-process actions.

/// The one output of an action of any kind but `write_macros_to_file` and `run`: `error.OutputsMismatch` when it has not one.
fn single(r: record.Record) Error!record.Output {
    if (r.outputs.len != 1) return error.OutputsMismatch;
    return r.outputs[0];
}

/// A `symlinked_dir` with the output `o`: a directory of its entries, each placed at its path below it.
fn symlinkedDir(a: Allocator, act: Action, d: record.Dir, o: record.Output, h: *Hashed, failure: *Failure) anyerror!void {
    const root = try a.create(Building);
    root.* = .{};
    for (d.entries) |e| {
        failure.path = try std.fmt.allocPrint(a, "{s}/{s}", .{ o.path, e.path });
        // action_key.zig refused an entry naming an input past the record's, and there is one input for each.
        try root.insert(a, e.path, try placed(a, d.mode, d.executable, act.inputs[e.input], failure.path));
    }
    try h.output(a, o, .{ .dir = root }, failure);
}

/// What a copy of `in` at `at` is: its digest (a file's mode changed by `executable`), or, in symlink mode, a link to it whose text climbs
/// from the directory of `at` to the root the paths are below.
fn placed(a: Allocator, mode: record.Mode, executable: ?bool, in: Input, at: []const u8) Allocator.Error!Node {
    if (mode == .symlink) {
        const up = std.mem.count(u8, at, "/");
        const text = try a.alloc(u8, 3 * up + in.path.len);
        for (0..up) |i| @memcpy(text[3 * i ..][0..3], "../");
        @memcpy(text[3 * up ..], in.path);
        return .{ .symlink = text };
    }
    return switch (in.what) {
        .file => |b| .{ .file = .{ .mode = if (executable) |x| (if (x) in.mode | 0o111 else in.mode & ~@as(Mode, 0o111)) else in.mode, .blob = b } },
        .directory => |d| .{ .tree = d },
        .symlink => |t| .{ .symlink = t },
    };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Hashing.

/// An output or an entry on its way to its digest. npm.zig builds with `Node`, `Building` and `Hashed`.
pub const Node = union(enum) {
    file: struct { mode: Mode, blob: Blob },
    /// A directory already stored: the digest of its root's folder record.
    tree: Digest,
    symlink: []const u8,
    /// A directory whose records are still to be made.
    dir: *Building,
};

/// A directory being built: its mode and its entries, each name once.
pub const Building = struct {
    mode: Mode = tstr.dir_mode,
    slots: std.ArrayList(Slot) = .empty,

    pub const Slot = struct { name: []const u8, node: Node };

    /// Puts `node` at `path` below the directory, making the directories on the way. A path that is not below it, or that meets another
    /// entry's path, is `error.BadOutputEntry`.
    fn insert(b: *Building, a: Allocator, path: []const u8, node: Node) (Allocator.Error || Error)!void {
        var at = b;
        const slash = std.mem.lastIndexOfScalar(u8, path, '/');
        if (slash) |end| {
            var dirs = std.mem.splitScalar(u8, path[0..end], '/');
            while (dirs.next()) |dir| {
                if (!tstr.isValidName(dir)) return error.BadOutputEntry;
                const found = at.find(dir) orelse {
                    const d = try a.create(Building);
                    d.* = .{};
                    try at.slots.append(a, .{ .name = dir, .node = .{ .dir = d } });
                    at = d;
                    continue;
                };
                if (found.* != .dir) return error.BadOutputEntry;
                at = found.dir;
            }
        }
        const name = if (slash) |end| path[end + 1 ..] else path;
        if (!tstr.isValidName(name) or at.find(name) != null) return error.BadOutputEntry;
        try at.slots.append(a, .{ .name = name, .node = node });
    }

    /// The node of the entry named `name`, if there is one.
    pub fn find(b: *Building, name: []const u8) ?*Node {
        for (b.slots.items) |*s| if (std.mem.eql(u8, s.name, name)) return &s.node;
        return null;
    }
};

/// What a run or an in-process action gave, hashed: the record's outputs, and the objects to store before it. npm.zig builds with it.
pub const Hashed = struct {
    outputs: std.ArrayList(ac.Output) = .empty,
    /// The bytes of each file, for `cas/l/`.
    blobs: std.ArrayList([]const u8) = .empty,
    /// Each folder record made, for `trees/`.
    trees: std.ArrayList([]const u8) = .empty,

    /// The node of a file of `mode` holding `bytes`, its bytes kept for the store.
    pub fn blob(h: *Hashed, a: Allocator, mode: Mode, bytes: []const u8) Allocator.Error!Node {
        try h.blobs.append(a, bytes);
        return .{ .file = .{ .mode = mode, .blob = .{ .size = bytes.len, .sha256 = tstr.digestOf(bytes) } } };
    }

    /// Hashes what a run left at each declared output.
    pub fn produced(h: *Hashed, a: Allocator, declared: []const record.Output, got: []const Produced, failure: *Failure) anyerror!void {
        if (got.len != declared.len) return error.OutputsMismatch;
        for (declared, got) |o, p| {
            failure.path = o.path;
            if (p == .missing) return error.OutputMissing;
            try h.output(a, o, try h.nodeOf(a, p, o.path, failure), failure);
        }
    }

    /// The node of what a run left at `path`: its files' bytes kept, its directories built. A `missing` entry is `error.BadOutputEntry`.
    fn nodeOf(h: *Hashed, a: Allocator, p: Produced, path: []const u8, failure: *Failure) (Allocator.Error || Error)!Node {
        switch (p) {
            .missing => {
                failure.path = path;
                return error.BadOutputEntry;
            },
            .file => |f| return h.blob(a, f.mode, f.bytes),
            .symlink => |t| return .{ .symlink = t },
            .directory => |d| {
                const b = try a.create(Building);
                b.* = .{ .mode = d.mode };
                for (d.entries) |e| {
                    const at = try std.fmt.allocPrint(a, "{s}/{s}", .{ path, e.name });
                    try b.slots.append(a, .{ .name = e.name, .node = try h.nodeOf(a, e.node, at, failure) });
                }
                return .{ .dir = b };
            },
        }
    }

    /// Adds the output `o` holding `node`, checked against its declared type, its records made. Kept sorted by path.
    pub fn output(h: *Hashed, a: Allocator, o: record.Output, node: Node, failure: *Failure) (Allocator.Error || Error)!void {
        failure.path = o.path;
        const directory = node == .tree or node == .dir;
        if ((o.type == .file and directory) or (o.type == .directory and node == .file)) return error.OutputWrongKind;
        const what: ac.What = switch (node) {
            .file => |f| .{ .file = .{ .mode = f.mode, .blob = f.blob } },
            .tree => |d| .{ .directory = d },
            .symlink => |t| .{ .symlink = t },
            .dir => |b| .{ .directory = try h.encode(a, b, o.path, failure) },
        };
        var i = h.outputs.items.len;
        while (i > 0 and std.mem.order(u8, h.outputs.items[i - 1].path, o.path) == .gt) i -= 1;
        try h.outputs.insert(a, i, .{ .path = o.path, .what = what });
    }

    /// The digest of the folder record of `b` at `path`, the records below it made first, each kept for the store.
    fn encode(h: *Hashed, a: Allocator, b: *Building, path: []const u8, failure: *Failure) (Allocator.Error || Error)!Digest {
        std.mem.sort(Building.Slot, b.slots.items, {}, struct {
            fn less(_: void, x: Building.Slot, y: Building.Slot) bool {
                return std.mem.order(u8, x.name, y.name) == .lt;
            }
        }.less);
        const children = try a.alloc(tstr.Child, b.slots.items.len);
        for (b.slots.items, children) |s, *c| c.* = switch (s.node) {
            .file => |f| .{ .file = .{ .name = s.name, .mode = f.mode, .size = f.blob.size, .sha256 = f.blob.sha256 } },
            .tree => |d| .{ .dir = .{ .name = s.name, .digest = d } },
            .symlink => |t| .{ .symlink = .{ .name = s.name, .target = t } },
            .dir => |d| .{ .dir = .{ .name = s.name, .digest = try h.encode(a, d, try std.fmt.allocPrint(a, "{s}/{s}", .{ path, s.name }), failure) } },
        };
        var fault: tstr.Fault = .{};
        const bytes = tstr.encode(a, .{ .mode = b.mode, .children = children }, &fault) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.UnsupportedName, error.NotUtf8, error.Unsorted => {
                failure.path = try std.fmt.allocPrint(a, "{s}/{s}", .{ path, children[fault.at].name() });
                return error.BadOutputEntry;
            },
        };
        try h.trees.append(a, bytes);
        return tstr.digestOf(bytes);
    }

    /// Stores every blob and folder record, create-only.
    pub fn upload(h: *Hashed, s: ObjectStore) anyerror!void {
        for (h.blobs.items) |bytes| _ = try records.put_blob(s, bytes);
        for (h.trees.items) |bytes| {
            const object = tstr.keyOf(tstr.digestOf(bytes));
            s.put_create_only(&object, bytes) catch |e| if (e != error.Exists) return e;
        }
    }
};
