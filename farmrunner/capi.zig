//! The C ABI of the farm runner, of the input tree encoder and of the affected targets of an edit (README.md; the declarations are
//! farmrunner.h; the version and every symbol are docs/engine-api.md): a program in another language builds the targets of a repository on
//! the farm and reads how many jobs were found, ran and failed (run.zig), makes the input tree of a job (engine/store's input_tree.zig),
//! reads from a stored build graph which targets an edit affects, in waves (plan.zig), and the predicted key of a target (keys.zig), and
//! writes the graph of a checkout as a delta on a stored graph, an overlay (plan.zig, engine/graph_use/overlay.zig). Built as the shared
//! library `//farmrunner:libfarmrunner`, by the rules of graphstore's C ABI (graphstore/docs/capi.md):
//!
//! - Objects are named by handles (graphstore/handles.zig), 64-bit numbers, never by pointers: a closed or wrong handle is
//!   `FR_E_INVALID_HANDLE`.
//! - Every function but `fr_abi_version` and `fr_last_error` returns an `int32_t` code (`Code`, numbers fixed; `FR_OK` is 0). The name of
//!   the error behind the last failing call of the calling thread is `fr_last_error()`; `fr_message` says of a handle what it was about.
//! - Bytes the caller passes are `pointer, length` pairs, read during the call only. A pointer may be NULL only with length 0.
//! - Bytes the library returns are views into memory the handle owns, valid until the next call on that handle or its close.
//! - Every open first compares the caller's `FARMRUNNER_ABI_VERSION` with the library's: another is refused with `FR_E_ABI_VERSION`
//!   before anything else is read.
//! - One thread at a time uses a handle; different handles may be used from several threads at once.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const hn = @import("handles");
const run = @import("run.zig");
const plan = @import("plan.zig");
const Run = run.Run;
const TreeList = run.TreeList;
const Graph = plan.Graph;
const Plan = plan.Plan;

/// The version of the ABI: of the signatures, the code and option numbers and the ownership rules. It changes only when one of those
/// changes in a way an existing caller would misread; adding a function, a code or an option does not change it. farmrunner.h's
/// `FARMRUNNER_ABI_VERSION` is the same.
pub const abi_version: u32 = 1;

pub const Kind = enum(u8) { run = 1, tree = 2, graph = 3, plan = 4 };

/// How a plan's rule files mark targets (`fr_plan_rule_files`), farmrunner.h's `FR_RULE_FILES_<NAME>`. The numbers never change.
pub const RuleFiles = enum(u32) {
    /// The graph's manifest lists table `loads`: an edited rule file marks the packages whose build files load it.
    loads = 1,
    /// It does not: the graph records no loads, and an edited rule file marks only the targets whose sources hold it.
    unrecorded = 2,
};

/// What every function returns. 0..9 are answers, 10 and above failures. The numbers never change; a new code takes a new number.
pub const Code = enum(i32) {
    ok = 0,
    /// `fr_run_build`: a target failed or was skipped; `fr_message` has a line for each.
    targets_failed = 1,

    /// A handle that is not open (never opened, closed) or is of another kind than the function takes.
    invalid_handle = 10,
    /// The caller was built against another ABI version.
    abi_version = 11,
    /// A NULL pointer with a length above 0, a NULL out pointer, or a mode over 07777.
    bad_argument = 12,
    /// An option set or a begin after the run began, or a build, a summary or a tree asked for before.
    wrong_state = 13,
    /// Every handle slot is taken.
    too_many_handles = 14,
    out_of_memory = 15,
    /// A wave, a target, a test or a note past the last of a plan.
    index_out_of_range = 16,

    /// An option that is not one, is missing, or whose value is not of its form.
    bad_option = 20,
    /// A repository whose RULES.toml is refused, or that cannot be captured.
    bad_tree = 21,
    /// A pattern that is not one.
    bad_pattern = 22,

    /// The farm did not answer.
    farm_unavailable = 30,
    /// The farm refused a call.
    farm_refused = 31,
    /// The farm answered what is not a job's result.
    farm_bad_answer = 32,

    /// `fr_tree_encode`: a path the tree does not have.
    path_missing = 40,
    /// `fr_tree_encode`: an added file whose path is not one, or is taken by the tree or by another added file.
    bad_file = 41,
    /// `fr_tree_encode`: a folder record the store lacks, or that is damaged.
    bad_record = 42,
    /// `fr_tree_encode`: a name or a list over what a list holds.
    too_large = 43,

    /// A graph open: the space has no head (no graph was written to it).
    no_graph = 50,
    /// `fr_graph_open_trunk`: no manifest of that trunk is on the chain of parents from the head.
    unknown_trunk = 51,
    /// The graph cannot answer: its manifest lacks a table the reader reads or has one at a version it does not read, a read of a table
    /// failed, a row does not decode, or the affected targets hold a dependency cycle. `fr_message` of the graph says which.
    graph_refused = 52,
    /// `fr_affected`: the target to build is not one of the graph; `fr_graph_predicted_key`: the target is not one of the graph.
    unknown_target = 53,
    /// `fr_graph_predicted_key`: the graph holds no configured node of the target, or of one it depends on, or records none at all.
    no_configured_node = 54,

    /// Any other error (a file system, store or network error): `fr_last_error()` names it.
    other = 99,
};

/// The code of an error. An error with no code of its own is `other`.
pub fn codeOf(e: anyerror) Code {
    return switch (e) {
        error.InvalidHandle => .invalid_handle,
        error.AbiVersion => .abi_version,
        error.BadArgument => .bad_argument,
        error.WrongState => .wrong_state,
        error.TooManyHandles => .too_many_handles,
        error.OutOfMemory => .out_of_memory,
        error.BadOption, error.FarmBadRequest => .bad_option,
        error.BadTree, error.FarmTreeMissing, error.FarmTreeUnreadable => .bad_tree,
        error.BadPattern => .bad_pattern,
        error.FarmUnavailable => .farm_unavailable,
        error.FarmRefused => .farm_refused,
        error.FarmBadAnswer => .farm_bad_answer,
        error.PathMissing, error.PathThroughFile => .path_missing,
        error.ExtraBadPath, error.ExtraBadSource, error.ExtraCollidesWithTree, error.ExtrasCollide => .bad_file,
        error.RecordMissing, error.RecordWrongDigest, error.RecordUnreadable => .bad_record,
        error.NameTooLong, error.TooLarge => .too_large,
        error.IndexOutOfRange => .index_out_of_range,
        error.NoHead => .no_graph,
        error.NoTrunk => .unknown_trunk,
        error.MissingTable, error.TableVersion, error.GraphRefused => .graph_refused,
        error.UnknownTarget => .unknown_target,
        error.NoConfiguredNode => .no_configured_node,
        else => .other,
    };
}

/// The name of the error behind the last failing call of this thread ("" before any): a string of the library, valid while it is loaded.
threadlocal var last_error: [:0]const u8 = "";

/// The code a call returns: its answer, or the code of its error (whose name it keeps for `fr_last_error`).
fn status(r: anyerror!Code) i32 {
    const c = r catch |e| {
        last_error = @errorName(e);
        return @intFromEnum(codeOf(e));
    };
    return @intFromEnum(c);
}

pub fn lastError() [*:0]const u8 {
    return last_error.ptr;
}

/// The bytes `p[0..len]`; a NULL `p` is the empty string when `len` is 0 and refused otherwise.
fn bytes(p: ?[*]const u8, len: usize) error{BadArgument}![]const u8 {
    if (len == 0) return "";
    const q = p orelse return error.BadArgument;
    return q[0..len];
}

fn out(comptime T: type, p: ?*T) error{BadArgument}!*T {
    return p orelse error.BadArgument;
}

fn checkAbi(caller: u32) error{AbiVersion}!void {
    if (caller != abi_version) return error.AbiVersion;
}

/// The library's state: its allocator and its handles. The exported functions use one per process (`global`); a test makes its own.
pub const Api = struct {
    gpa: Allocator,
    handles: hn.Table(Kind) = .{},

    /// Frees the handle table. Objects whose handles are still open are leaked: close every handle first.
    pub fn deinit(a: *Api) void {
        a.handles.deinit(a.gpa);
    }

    fn runOf(a: *Api, h: u64) error{InvalidHandle}!*Run {
        return @ptrCast(@alignCast(try a.handles.get(h, .run)));
    }

    fn treeOf(a: *Api, h: u64) error{InvalidHandle}!*TreeList {
        return @ptrCast(@alignCast(try a.handles.get(h, .tree)));
    }

    fn graphOf(a: *Api, h: u64) error{InvalidHandle}!*Graph {
        return @ptrCast(@alignCast(try a.handles.get(h, .graph)));
    }

    fn planOf(a: *Api, h: u64) error{InvalidHandle}!*Plan {
        return @ptrCast(@alignCast(try a.handles.get(h, .plan)));
    }

    pub fn runOpen(a: *Api, abi: u32, handle: ?*u64) i32 {
        return status(a.openRun(abi, handle));
    }

    fn openRun(a: *Api, abi: u32, handle: ?*u64) anyerror!Code {
        try checkAbi(abi);
        const o = try out(u64, handle);
        const r = try Run.create(a.gpa);
        errdefer r.free();
        o.* = try a.handles.add(a.gpa, .run, r);
        return .ok;
    }

    pub fn runSet(a: *Api, handle: u64, option: u32, value: ?[*]const u8, value_len: usize) i32 {
        return status(a.setOption(handle, option, value, value_len));
    }

    fn setOption(a: *Api, handle: u64, option: u32, value: ?[*]const u8, value_len: usize) anyerror!Code {
        const v = try bytes(value, value_len);
        const r = try a.runOf(handle);
        try r.set(std.enums.fromInt(run.Option, option) orelse return error.BadOption, v);
        return .ok;
    }

    pub fn runBegin(a: *Api, handle: u64) i32 {
        return status(a.beginRun(handle));
    }

    fn beginRun(a: *Api, handle: u64) anyerror!Code {
        try (try a.runOf(handle)).begin();
        return .ok;
    }

    pub fn runTree(a: *Api, handle: u64, digest: ?*[32]u8) i32 {
        return status(a.treeDigest(handle, digest));
    }

    fn treeDigest(a: *Api, handle: u64, digest: ?*[32]u8) anyerror!Code {
        const o = try out([32]u8, digest);
        const r = try a.runOf(handle);
        o.* = (r.begun orelse return error.WrongState).tree;
        return .ok;
    }

    pub fn runBuild(a: *Api, handle: u64, pattern: ?[*]const u8, pattern_len: usize) i32 {
        return status(a.buildPattern(handle, pattern, pattern_len));
    }

    fn buildPattern(a: *Api, handle: u64, pattern: ?[*]const u8, pattern_len: usize) anyerror!Code {
        const p = try bytes(pattern, pattern_len);
        const r = try a.runOf(handle);
        return if (try r.build(p)) .ok else .targets_failed;
    }

    pub fn runSummary(a: *Api, handle: u64, jobs: ?*u64, cached: ?*u64, ran: ?*u64, failed: ?*u64) i32 {
        return status(a.summary(handle, .{ jobs, cached, ran, failed }));
    }

    fn summary(a: *Api, handle: u64, counts: [4]?*u64) anyerror!Code {
        var outs: [4]*u64 = undefined;
        for (counts, &outs) |c, *o| o.* = try out(u64, c);
        const r = try a.runOf(handle);
        if (r.begun == null) return error.WrongState;
        for (outs, [4]u64{ r.total.jobs, r.total.cached, r.total.ran, r.total.failed }) |o, n| o.* = n;
        return .ok;
    }

    pub fn treeOpen(a: *Api, abi: u32, path: ?[*]const u8, path_len: usize, root: ?*const [32]u8, handle: ?*u64) i32 {
        return status(a.openTree(abi, path, path_len, root, handle));
    }

    fn openTree(a: *Api, abi: u32, path: ?[*]const u8, path_len: usize, root: ?*const [32]u8, handle: ?*u64) anyerror!Code {
        try checkAbi(abi);
        const o = try out(u64, handle);
        const d = root orelse return error.BadArgument;
        const l = try TreeList.open(a.gpa, try bytes(path, path_len), d.*);
        errdefer l.close();
        o.* = try a.handles.add(a.gpa, .tree, l);
        return .ok;
    }

    pub fn treeAddPath(a: *Api, handle: u64, path: ?[*]const u8, path_len: usize) i32 {
        return status(a.addPath(handle, path, path_len));
    }

    fn addPath(a: *Api, handle: u64, path: ?[*]const u8, path_len: usize) anyerror!Code {
        const p = try bytes(path, path_len);
        try (try a.treeOf(handle)).addPath(p);
        return .ok;
    }

    pub fn treeAddFile(a: *Api, handle: u64, path: ?[*]const u8, path_len: usize, sha256: ?*const [32]u8, size: u64, mode: u32) i32 {
        return status(a.addFile(handle, path, path_len, sha256, size, mode));
    }

    fn addFile(a: *Api, handle: u64, path: ?[*]const u8, path_len: usize, sha256: ?*const [32]u8, size: u64, mode: u32) anyerror!Code {
        const p = try bytes(path, path_len);
        const d = sha256 orelse return error.BadArgument;
        if (mode > 0o7777) return error.BadArgument;
        try (try a.treeOf(handle)).addFile(p, d.*, size, @intCast(mode));
        return .ok;
    }

    pub fn treeEncode(a: *Api, handle: u64, list: ?*?[*]const u8, list_len: ?*usize, digest: ?*[32]u8) i32 {
        return status(a.encodeTree(handle, list, list_len, digest));
    }

    fn encodeTree(a: *Api, handle: u64, list: ?*?[*]const u8, list_len: ?*usize, digest: ?*[32]u8) anyerror!Code {
        const bp = try out(?[*]const u8, list);
        const lp = try out(usize, list_len);
        const dp = try out([32]u8, digest);
        const got = try (try a.treeOf(handle)).encode();
        bp.* = got.bytes.ptr;
        lp.* = got.bytes.len;
        dp.* = got.digest;
        return .ok;
    }

    /// The store, the space and the cell of a graph open, each a `pointer, length` pair.
    pub const Where = struct { store: ?[*]const u8, store_len: usize, space: ?[*]const u8, space_len: usize, cell: ?[*]const u8, cell_len: usize };

    pub fn graphOpen(a: *Api, abi: u32, where: Where, at: plan.At, handle: ?*u64) i32 {
        return status(a.openGraph(abi, where, at, handle));
    }

    /// `graphOpen` at the manifest with the digest `digest` points at.
    pub fn graphOpenDigest(a: *Api, abi: u32, where: Where, digest: ?*const [32]u8, handle: ?*u64) i32 {
        return status(a.openGraphAt(abi, where, digest, handle));
    }

    fn openGraphAt(a: *Api, abi: u32, where: Where, digest: ?*const [32]u8, handle: ?*u64) anyerror!Code {
        try checkAbi(abi);
        const d = digest orelse return error.BadArgument;
        return a.openGraph(abi, where, .{ .manifest = d.* }, handle);
    }

    fn openGraph(a: *Api, abi: u32, where: Where, at: plan.At, handle: ?*u64) anyerror!Code {
        try checkAbi(abi);
        const o = try out(u64, handle);
        const store = try bytes(where.store, where.store_len);
        const space = try bytes(where.space, where.space_len);
        const cell = try bytes(where.cell, where.cell_len);
        const g = try Graph.open(a.gpa, store, space, cell, at);
        errdefer g.close();
        o.* = try a.handles.add(a.gpa, .graph, g);
        return .ok;
    }

    /// The edits of `fr_affected`: `count` paths, each `paths[i]` of `path_lens[i]` bytes, there when `present` is NULL or `present[i]`
    /// is 1, deleted when it is 0.
    pub const Edits = struct { count: usize, paths: ?[*]const ?[*]const u8, path_lens: ?[*]const usize, present: ?[*]const u8 };

    pub fn affected(a: *Api, handle: u64, edits: Edits, needed_for: ?[*]const u8, needed_for_len: usize, result: ?*u64) i32 {
        return status(a.makePlan(handle, edits, needed_for, needed_for_len, result));
    }

    fn makePlan(a: *Api, handle: u64, edits: Edits, needed_for: ?[*]const u8, needed_for_len: usize, result: ?*u64) anyerror!Code {
        const o = try out(u64, result);
        const target = try bytes(needed_for, needed_for_len);
        const list = try editsOf(a.gpa, edits);
        defer a.gpa.free(list);
        const g = try a.graphOf(handle);
        const p = try g.plan(list, if (target.len == 0) null else target);
        errdefer p.close();
        o.* = try a.handles.add(a.gpa, .plan, p);
        return .ok;
    }

    /// The paths of `fr_graph_overlay`: `count` paths, each `paths[i]` of `path_lens[i]` bytes.
    pub const Paths = struct { count: usize, paths: ?[*]const ?[*]const u8, path_lens: ?[*]const usize };

    pub fn graphOverlay(a: *Api, handle: u64, repo: ?[*]const u8, repo_len: usize, edited: Paths, digest: ?*[32]u8) i32 {
        return status(a.makeOverlay(handle, repo, repo_len, edited, digest));
    }

    fn makeOverlay(a: *Api, handle: u64, repo: ?[*]const u8, repo_len: usize, edited: Paths, digest: ?*[32]u8) anyerror!Code {
        const o = try out([32]u8, digest);
        const dir = try bytes(repo, repo_len);
        if (dir.len == 0) return error.BadArgument;
        const g = try a.graphOf(handle);
        const list = try pathsOf(a.gpa, edited);
        defer a.gpa.free(list);
        o.* = try g.overlay(dir, list);
        return .ok;
    }

    pub fn graphPredictedKey(a: *Api, handle: u64, target: ?[*]const u8, target_len: usize, digest: ?*[32]u8) i32 {
        return status(a.predictedKey(handle, target, target_len, digest));
    }

    fn predictedKey(a: *Api, handle: u64, target: ?[*]const u8, target_len: usize, digest: ?*[32]u8) anyerror!Code {
        const o = try out([32]u8, digest);
        const x = try bytes(target, target_len);
        o.* = try (try a.graphOf(handle)).predictedKey(x);
        return .ok;
    }

    pub fn planTrunk(a: *Api, handle: u64, trunk: ?*u64) i32 {
        return status(a.trunkOf(handle, trunk));
    }

    fn trunkOf(a: *Api, handle: u64, trunk: ?*u64) anyerror!Code {
        const o = try out(u64, trunk);
        o.* = (try a.planOf(handle)).trunk;
        return .ok;
    }

    pub fn planRuleFiles(a: *Api, handle: u64, rule_files: ?*u32) i32 {
        return status(a.ruleFilesOf(handle, rule_files));
    }

    fn ruleFilesOf(a: *Api, handle: u64, rule_files: ?*u32) anyerror!Code {
        const o = try out(u32, rule_files);
        const r: RuleFiles = switch ((try a.planOf(handle)).rule_files) {
            .loads => .loads,
            .unrecorded => .unrecorded,
        };
        o.* = @intFromEnum(r);
        return .ok;
    }

    pub fn planWaveCount(a: *Api, handle: u64, waves: ?*usize) i32 {
        return status(a.waveCount(handle, waves));
    }

    fn waveCount(a: *Api, handle: u64, waves: ?*usize) anyerror!Code {
        const o = try out(usize, waves);
        o.* = (try a.planOf(handle)).waves.len;
        return .ok;
    }

    pub fn planWaveSize(a: *Api, handle: u64, wave: usize, targets: ?*usize) i32 {
        return status(a.waveSize(handle, wave, targets));
    }

    fn waveSize(a: *Api, handle: u64, wave: usize, targets: ?*usize) anyerror!Code {
        const o = try out(usize, targets);
        o.* = (try (try a.planOf(handle)).waveAt(wave)).len;
        return .ok;
    }

    /// The views and the test count of one target, each a `pointer, length` pair.
    pub const TargetOut = struct { label: ?*?[*]const u8, label_len: ?*usize, kind: ?*?[*]const u8, kind_len: ?*usize, tests: ?*usize };

    pub fn planTarget(a: *Api, handle: u64, wave: usize, index: usize, to: TargetOut) i32 {
        return status(a.targetOf(handle, wave, index, to));
    }

    fn targetOf(a: *Api, handle: u64, wave: usize, index: usize, to: TargetOut) anyerror!Code {
        const lp = try out(?[*]const u8, to.label);
        const ll = try out(usize, to.label_len);
        const kp = try out(?[*]const u8, to.kind);
        const kl = try out(usize, to.kind_len);
        const tn = try out(usize, to.tests);
        const x = try (try a.planOf(handle)).targetAt(wave, index);
        lp.* = x.label.ptr;
        ll.* = x.label.len;
        kp.* = x.kind.ptr;
        kl.* = x.kind.len;
        tn.* = x.tests.len;
        return .ok;
    }

    pub fn planTest(a: *Api, handle: u64, wave: usize, index: usize, which: usize, label: ?*?[*]const u8, label_len: ?*usize) i32 {
        return status(a.testOf(handle, wave, index, which, label, label_len));
    }

    fn testOf(a: *Api, handle: u64, wave: usize, index: usize, which: usize, label: ?*?[*]const u8, label_len: ?*usize) anyerror!Code {
        const lp = try out(?[*]const u8, label);
        const ll = try out(usize, label_len);
        const x = try (try a.planOf(handle)).targetAt(wave, index);
        if (which >= x.tests.len) return error.IndexOutOfRange;
        lp.* = x.tests[which].ptr;
        ll.* = x.tests[which].len;
        return .ok;
    }

    pub fn planNoteCount(a: *Api, handle: u64, notes: ?*usize) i32 {
        return status(a.noteCount(handle, notes));
    }

    fn noteCount(a: *Api, handle: u64, notes: ?*usize) anyerror!Code {
        const o = try out(usize, notes);
        o.* = (try a.planOf(handle)).notes.len;
        return .ok;
    }

    pub fn planNote(a: *Api, handle: u64, index: usize, text: ?*?[*]const u8, text_len: ?*usize) i32 {
        return status(a.noteOf(handle, index, text, text_len));
    }

    fn noteOf(a: *Api, handle: u64, index: usize, text: ?*?[*]const u8, text_len: ?*usize) anyerror!Code {
        const tp = try out(?[*]const u8, text);
        const lp = try out(usize, text_len);
        const n = try (try a.planOf(handle)).noteAt(index);
        tp.* = n.ptr;
        lp.* = n.len;
        return .ok;
    }

    pub fn message(a: *Api, handle: u64, text: ?*?[*]const u8, text_len: ?*usize) i32 {
        return status(a.messageOf(handle, text, text_len));
    }

    fn messageOf(a: *Api, handle: u64, text: ?*?[*]const u8, text_len: ?*usize) anyerror!Code {
        const tp = try out(?[*]const u8, text);
        const lp = try out(usize, text_len);
        const e = try a.handles.lookup(handle);
        const m = switch (e.kind) {
            .run => @as(*const Run, @ptrCast(@alignCast(e.ptr))).message,
            .tree => @as(*const TreeList, @ptrCast(@alignCast(e.ptr))).message,
            .graph => @as(*const Graph, @ptrCast(@alignCast(e.ptr))).message,
            .plan => "",
        };
        tp.* = m.ptr;
        lp.* = m.len;
        return .ok;
    }

    pub fn close(a: *Api, handle: u64) i32 {
        return status(a.closeHandle(handle));
    }

    fn closeHandle(a: *Api, handle: u64) anyerror!Code {
        const e = try a.handles.lookup(handle);
        a.handles.remove(handle);
        switch (e.kind) {
            .run => try @as(*Run, @ptrCast(@alignCast(e.ptr))).close(),
            .tree => @as(*TreeList, @ptrCast(@alignCast(e.ptr))).close(),
            .graph => @as(*Graph, @ptrCast(@alignCast(e.ptr))).close(),
            .plan => @as(*Plan, @ptrCast(@alignCast(e.ptr))).close(),
        }
        return .ok;
    }
};

/// The edits `e` names, in memory of `gpa` the caller frees. A NULL array with a count above 0, a NULL path with a length above 0, and a
/// presence other than 0 or 1 are refused.
fn editsOf(gpa: Allocator, e: Api.Edits) anyerror![]plan.Edit {
    if (e.count == 0) return gpa.alloc(plan.Edit, 0);
    const paths = e.paths orelse return error.BadArgument;
    const lens = e.path_lens orelse return error.BadArgument;
    const list = try gpa.alloc(plan.Edit, e.count);
    errdefer gpa.free(list);
    for (list, 0..) |*x, i| {
        const present: u8 = if (e.present) |p| p[i] else 1;
        if (present > 1) return error.BadArgument;
        x.* = .{ .path = try bytes(paths[i], lens[i]), .present = present == 1 };
    }
    return list;
}

fn pathsOf(gpa: Allocator, e: Api.Paths) anyerror![]const []const u8 {
    if (e.count == 0) return gpa.alloc([]const u8, 0);
    const paths = e.paths orelse return error.BadArgument;
    const lens = e.path_lens orelse return error.BadArgument;
    const list = try gpa.alloc([]const u8, e.count);
    errdefer gpa.free(list);
    for (list, 0..) |*x, i| x.* = try bytes(paths[i], lens[i]);
    return list;
}

/// The allocator of the shared library: libc's (the library links it). A test program has no libc.
const process_gpa = if (builtin.link_libc) std.heap.c_allocator else std.heap.page_allocator;

/// The state behind the exported functions: one per process.
var global: Api = .{ .gpa = process_gpa };

// The exported functions: farmrunner.h declares each and gives its ownership rule.

pub export fn fr_abi_version() u32 {
    return abi_version;
}

pub export fn fr_last_error() [*:0]const u8 {
    return lastError();
}

pub export fn fr_run_open(abi: u32, handle: ?*u64) i32 {
    return global.runOpen(abi, handle);
}

pub export fn fr_run_set(handle: u64, option: u32, value: ?[*]const u8, value_len: usize) i32 {
    return global.runSet(handle, option, value, value_len);
}

pub export fn fr_run_begin(handle: u64) i32 {
    return global.runBegin(handle);
}

pub export fn fr_run_tree(handle: u64, digest: ?*[32]u8) i32 {
    return global.runTree(handle, digest);
}

pub export fn fr_run_build(handle: u64, pattern: ?[*]const u8, pattern_len: usize) i32 {
    return global.runBuild(handle, pattern, pattern_len);
}

pub export fn fr_run_summary(handle: u64, jobs: ?*u64, cached: ?*u64, ran: ?*u64, failed: ?*u64) i32 {
    return global.runSummary(handle, jobs, cached, ran, failed);
}

pub export fn fr_tree_open(abi: u32, store: ?[*]const u8, store_len: usize, root: ?*const [32]u8, handle: ?*u64) i32 {
    return global.treeOpen(abi, store, store_len, root, handle);
}

pub export fn fr_tree_add_path(handle: u64, path: ?[*]const u8, path_len: usize) i32 {
    return global.treeAddPath(handle, path, path_len);
}

pub export fn fr_tree_add_file(handle: u64, path: ?[*]const u8, path_len: usize, sha256: ?*const [32]u8, size: u64, mode: u32) i32 {
    return global.treeAddFile(handle, path, path_len, sha256, size, mode);
}

pub export fn fr_tree_encode(handle: u64, list: ?*?[*]const u8, list_len: ?*usize, digest: ?*[32]u8) i32 {
    return global.treeEncode(handle, list, list_len, digest);
}

pub export fn fr_graph_open_head(abi: u32, store: ?[*]const u8, store_len: usize, space: ?[*]const u8, space_len: usize, cell: ?[*]const u8, cell_len: usize, handle: ?*u64) i32 {
    return global.graphOpen(abi, .{ .store = store, .store_len = store_len, .space = space, .space_len = space_len, .cell = cell, .cell_len = cell_len }, .head, handle);
}

pub export fn fr_graph_open_trunk(abi: u32, store: ?[*]const u8, store_len: usize, space: ?[*]const u8, space_len: usize, cell: ?[*]const u8, cell_len: usize, trunk: u64, handle: ?*u64) i32 {
    return global.graphOpen(abi, .{ .store = store, .store_len = store_len, .space = space, .space_len = space_len, .cell = cell, .cell_len = cell_len }, .{ .trunk = trunk }, handle);
}

pub export fn fr_graph_open_digest(abi: u32, store: ?[*]const u8, store_len: usize, space: ?[*]const u8, space_len: usize, cell: ?[*]const u8, cell_len: usize, digest: ?*const [32]u8, handle: ?*u64) i32 {
    return global.graphOpenDigest(abi, .{ .store = store, .store_len = store_len, .space = space, .space_len = space_len, .cell = cell, .cell_len = cell_len }, digest, handle);
}

pub export fn fr_affected(handle: u64, count: usize, paths: ?[*]const ?[*]const u8, path_lens: ?[*]const usize, present: ?[*]const u8, needed_for: ?[*]const u8, needed_for_len: usize, result: ?*u64) i32 {
    return global.affected(handle, .{ .count = count, .paths = paths, .path_lens = path_lens, .present = present }, needed_for, needed_for_len, result);
}

pub export fn fr_graph_overlay(handle: u64, repo: ?[*]const u8, repo_len: usize, count: usize, paths: ?[*]const ?[*]const u8, path_lens: ?[*]const usize, digest: ?*[32]u8) i32 {
    return global.graphOverlay(handle, repo, repo_len, .{ .count = count, .paths = paths, .path_lens = path_lens }, digest);
}

pub export fn fr_graph_predicted_key(handle: u64, target: ?[*]const u8, target_len: usize, key: ?*[32]u8) i32 {
    return global.graphPredictedKey(handle, target, target_len, key);
}

pub export fn fr_plan_trunk(handle: u64, trunk: ?*u64) i32 {
    return global.planTrunk(handle, trunk);
}

pub export fn fr_plan_rule_files(handle: u64, rule_files: ?*u32) i32 {
    return global.planRuleFiles(handle, rule_files);
}

pub export fn fr_plan_wave_count(handle: u64, waves: ?*usize) i32 {
    return global.planWaveCount(handle, waves);
}

pub export fn fr_plan_wave_size(handle: u64, wave: usize, targets: ?*usize) i32 {
    return global.planWaveSize(handle, wave, targets);
}

pub export fn fr_plan_target(handle: u64, wave: usize, index: usize, label: ?*?[*]const u8, label_len: ?*usize, kind: ?*?[*]const u8, kind_len: ?*usize, tests: ?*usize) i32 {
    return global.planTarget(handle, wave, index, .{ .label = label, .label_len = label_len, .kind = kind, .kind_len = kind_len, .tests = tests });
}

pub export fn fr_plan_test(handle: u64, wave: usize, index: usize, which: usize, label: ?*?[*]const u8, label_len: ?*usize) i32 {
    return global.planTest(handle, wave, index, which, label, label_len);
}

pub export fn fr_plan_note_count(handle: u64, notes: ?*usize) i32 {
    return global.planNoteCount(handle, notes);
}

pub export fn fr_plan_note(handle: u64, index: usize, text: ?*?[*]const u8, text_len: ?*usize) i32 {
    return global.planNote(handle, index, text, text_len);
}

pub export fn fr_message(handle: u64, text: ?*?[*]const u8, text_len: ?*usize) i32 {
    return global.message(handle, text, text_len);
}

pub export fn fr_close(handle: u64) i32 {
    return global.close(handle);
}
