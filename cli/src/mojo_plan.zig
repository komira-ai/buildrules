//! Asking the pinned mopm for unit graphs (`buildrules mojo sync`, rules/mojo/subdirs.bzl): what its `--help` says it can do, and one `plan --unit-graph` run.

const std = @import("std");
const ctxm = @import("ctx.zig");
const lockm = @import("mojo_lock.zig");
const graph_norm = @import("mojo_graph_norm");
const toml = @import("toml.zig");
const val = @import("val.zig");
const Diag = @import("diag.zig").Diag;
const Ctx = ctxm.Ctx;

pub fn sha256Of(ctx: *Ctx, rel: []const u8) !?[]const u8 {
    const bytes = (try ctx.readOpt(rel)) orelse return null;
    return try ctxm.sha256Hex(ctx.a, bytes);
}

pub const Probe = enum { supported, unsupported, failed };

/// Whether the mopm at `mopm` takes `plan --unit-graph --workspace-root DIR`, asked of the binary itself: `mopm --help` (standard output, exit 0)
/// lists the flag in its `plan` line when it has it. (`mopm plan --help` is no probe: `plan` takes no help option and prints its usage to
/// standard error with exit 2 whatever it supports.) No release number is compared. The answer is kept for the run per binary path and sha256, so
/// a binary is asked once. A mopm that cannot be asked is reported once and counts as unsupported: the caller does not plan with it.
pub fn probeWorkspaceRoot(ctx: *Ctx, mopm: []const u8, cache: *std.StringHashMap(Probe)) !Probe {
    const a = ctx.a;
    const digest = (try sha256Of(ctx, mopm)) orelse "unreadable";
    const key = try std.fmt.allocPrint(a, "{s}\x00{s}", .{ mopm, digest });
    if (cache.get(key)) |known| return known;
    var answer: Probe = .unsupported;
    const r = ctx.execer(ctx, .{ .argv = &.{ mopm, "--help" }, .capture = true }) catch |e| {
        _ = ctx.fail("cannot ask {s} whether it supports --workspace-root: `{s} --help` cannot run: {s}; this mopm is treated as not supporting it, and sync does not use it", .{ mopm, mopm, @errorName(e) });
        try cache.put(key, .failed);
        return .failed;
    };
    if (r.code != 0) {
        _ = ctx.fail("cannot ask {s} whether it supports --workspace-root: `{s} --help` exited {d}; this mopm is treated as not supporting it, and sync does not use it", .{ mopm, mopm, r.code });
        try cache.put(key, .failed);
        return .failed;
    }
    if (std.mem.indexOf(u8, r.stdout, "--workspace-root") != null) answer = .supported;
    try cache.put(key, answer);
    return answer;
}

/// mopm's exit code for a project and lock it cannot make a graph from (`mopm plan`'s refusal).
const exit_refused: u8 = 4;

/// mopm's reason when it refuses the graph of `subdir` because a dependency is not in mopm.lock for that subdir: the line of its standard error that
/// is `[error: ]<package> is not in mopm.lock for <subdir>` (a package of the graph), or `[error: ]<package> needs <dependency>, which mopm.lock does not
/// lock for <subdir>` (a dependency of a path dependency), without mopm's `error: `. mopm exits 4 for both, as for every other refusal of the graph, so the
/// words tell them apart. Null for any other text: another refusal, another subdir.
pub fn notInLock(stderr: []const u8, subdir: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, stderr, '\n');
    while (lines.next()) |raw| {
        var line = std.mem.trim(u8, raw, " \t\r");
        if (std.mem.startsWith(u8, line, "error: ")) line = line["error: ".len..];
        if (!std.mem.endsWith(u8, line, subdir)) continue;
        const before = line[0 .. line.len - subdir.len];
        if (std.mem.endsWith(u8, before, " is not in mopm.lock for ")) {
            if (oneWord(before[0 .. before.len - " is not in mopm.lock for ".len])) return line;
        } else if (std.mem.endsWith(u8, before, ", which mopm.lock does not lock for ")) {
            const needs = before[0 .. before.len - ", which mopm.lock does not lock for ".len];
            const at = std.mem.indexOf(u8, needs, " needs ") orelse continue;
            if (oneWord(needs[0..at]) and oneWord(needs[at + " needs ".len ..])) return line;
        }
    }
    return null;
}

/// Whether `name` is a package name as mopm writes it in a refusal: not empty, no space or tab.
fn oneWord(name: []const u8) bool {
    return name.len > 0 and std.mem.indexOfAny(u8, name, " \t") == null;
}

/// `reason` as one line of printable ASCII for the table: every byte below a space, DEL and every byte above it becomes `?` (a table Buck2 cannot read as
/// UTF-8 would not load).
fn printable(a: std.mem.Allocator, reason: []const u8) ![]const u8 {
    const out = try a.dupe(u8, reason);
    for (out) |*c| {
        if (c.* < 0x20 or c.* >= 0x7f) c.* = '?';
    }
    return out;
}

/// Writes mopm's standard error to ours, as it went before it was captured, but for the line `skip` lies in (the refusal sync records instead).
fn passOn(ctx: *Ctx, stderr: []const u8, skip: ?[]const u8) void {
    var lines = std.mem.splitScalar(u8, stderr, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 and lines.peek() == null) break;
        if (skip) |s| if (@intFromPtr(s.ptr) >= @intFromPtr(line.ptr) and @intFromPtr(s.ptr) < @intFromPtr(line.ptr) + line.len) continue;
        ctx.err.print("{s}\n", .{line}) catch {};
    }
}

/// `mopm plan --unit-graph --locked --mojo <mojo>` in `sub` (the package), with `--workspace-root` when `rooted` and `--subdir <subdir>` for a subdir other
/// than linux-64: its graph text, or null after reporting why (and adding to `code`). `''' ` in the text is refused for the first graph by the caller.
/// With `refused` (given for a subdir other than linux-64), mopm's refusal of the subdir because a dependency is not in mopm.lock for it (exit 4, either wording of `notInLock`)
/// is no failure: the answer is null, nothing is reported and `refused` holds mopm's reason. mopm's standard error is captured and passed on to ours, line by
/// line and before any failure that follows it, but for the line of the refusal sync records.
pub fn planOne(ctx: *Ctx, sub: *Ctx, pkg: []const u8, mopm: []const u8, mojo: []const u8, rooted: bool, subdir: ?[]const u8, refused: ?*?[]const u8, code: *u8) !?[]const u8 {
    const a = ctx.a;
    const shown = if (pkg.len == 0) "." else pkg;
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, &.{ mopm, "plan", "--unit-graph", "--locked", "--mojo", mojo });
    if (rooted) try argv.appendSlice(a, &.{ "--workspace-root", try ctx.dir.realpathAlloc(a, ".") });
    if (subdir) |s| try argv.appendSlice(a, &.{ "--subdir", s });
    const r = ctx.execer(sub, .{ .argv = argv.items, .capture = true, .capture_stderr = true }) catch |e| {
        code.* |= ctx.fail("{s}: cannot run mopm: {s}", .{ shown, @errorName(e) });
        return null;
    };
    if (r.code == exit_refused) {
        if (refused) |slot| {
            if (notInLock(r.stderr, subdir.?)) |why| {
                passOn(ctx, r.stderr, why);
                slot.* = try printable(a, why);
                return null;
            }
        }
    }
    passOn(ctx, r.stderr, null);
    if (r.code != 0) {
        code.* |= ctx.fail("{s}: `mopm plan --unit-graph --locked --mojo {s}{s}{s}{s}` exited {d}{s}", .{
            shown,
            mojo,
            if (rooted) " --workspace-root <the repository root>" else "",
            if (subdir != null) " --subdir " else "",
            subdir orelse "",
            r.code,
            if (r.code == 3) " (no usable mopm.lock, or it is out of date with mopm.toml: run `mopm lock`, which records the toolchain closure of every subdir)" else if (r.code == 4) " (mopm cannot make a graph from this project and lock; its message is above)" else "",
        });
        if (!rooted) _ = ctx.fail("{s}: this mopm does not support --workspace-root (needs a release containing it); pin one in mopm-toolchain.toml", .{shown});
        return null;
    }
    if (subdir == null and std.mem.indexOf(u8, r.stdout, "'''") != null) {
        code.* |= ctx.fail("{s}: mopm's graph holds ''' and cannot be embedded in a table", .{shown});
        return null;
    }
    return r.stdout;
}

/// The graphs of the other subdirs in the committed form (path dependencies by identity only), each held to be a graph of the Mojo asked for and of the
/// subdir it was asked for: `extras` and `tcs` are filled; false after reporting why (and adding to `code`) when one is not.
pub fn committedExtras(ctx: *Ctx, pkg: []const u8, mojo: []const u8, mopm_version: []const u8, runs: []const lockm.SubGraph, extras: *std.ArrayList(lockm.SubGraph), tcs: *std.ArrayList(lockm.Tc), code: *u8) !bool {
    const a = ctx.a;
    var ok = true;
    for (runs) |x| {
        if (std.mem.indexOf(u8, x.graph_json, "'''") != null) {
            code.* |= ctx.fail("{s}: mopm's {s} graph holds ''' and cannot be embedded in a table", .{ pkg, x.subdir });
            ok = false;
            continue;
        }
        var xd = Diag.init(a);
        const xg = lockm.parseGraph(a, pkg, x.graph_json, &xd) catch {
            for (xd.msgs.items) |m| _ = ctx.fail("{s}", .{m});
            if (xd.lost > 0) _ = ctx.fail("{s}", .{Diag.lost_text});
            code.* = ctxm.exit_fail;
            ok = false;
            continue;
        };
        if (!std.mem.eql(u8, xg.mojo, mojo)) {
            code.* |= ctx.fail("{s}: asked mopm for Mojo {s} ({s}) and got a graph for {s}", .{ pkg, mojo, x.subdir, xg.mojo });
            ok = false;
            continue;
        }
        const got_sub = lockm.toolchainSubdir(xg.toolchain);
        if (!std.mem.eql(u8, got_sub, x.subdir)) {
            code.* |= ctx.fail("{s}: asked mopm for the {s} graph and got one for \"{s}\": the pinned mopm {s} and this buildrules disagree about `plan --subdir`", .{ pkg, x.subdir, got_sub, mopm_version });
            ok = false;
            continue;
        }
        const committed = graph_norm.identityOnly(a, x.graph_json) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.Broken => {
                code.* |= ctx.fail("{s}: mopm's {s} unit graph is not in the layout `buildrules mojo sync` reads (a unit block it cannot edit)", .{ pkg, x.subdir });
                ok = false;
                continue;
            },
        };
        try extras.append(a, .{ .subdir = x.subdir, .graph_json = committed });
        try tcs.append(a, .{ .mojo = xg.mojo, .toolchain = xg.toolchain, .subdir = x.subdir });
    }
    return ok;
}

/// What `planAll` asked mopm: the linux-64 graph (mopm's default), the graph of every other subdir the lock records a toolchain for and mopm can plan, and
/// the subdirs it cannot plan because a dependency is not in mopm.lock for them, with mopm's reason.
pub const Planned = struct { base: []const u8, extra: []const lockm.SubGraph, unavailable: []const lockm.Unavailable = &.{} };

/// The subdirs other than linux-64 whose toolchain closure the package's `mopm.lock` records for `mojo` (`"toolchain": {"1.0.0": {"linux-64": "<sha256>",
/// "osx-arm64": "<sha256>"}}`), in the order of `lockm.extra_subdirs`: the graphs the table can hold. A lock made before mopm recorded more than linux-64
/// has none, and then the table is what it always was. An unreadable lock has none either: the missing or broken lock is the sync's own error, reported where
/// the files the graph was made from are hashed.
pub fn lockSubdirs(sub: *Ctx, mojo: []const u8) ![]const []const u8 {
    const a = sub.a;
    var out = std.ArrayList([]const u8).empty;
    const text = (try sub.readOpt("mopm.lock")) orelse return out.items;
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch return out.items;
    if (root != .object) return out.items;
    const tc = root.object.get("toolchain") orelse return out.items;
    if (tc != .object) return out.items;
    const row = tc.object.get(mojo) orelse return out.items;
    if (row != .object) return out.items;
    for (lockm.extra_subdirs) |sd| {
        if (row.object.get(sd) != null) try out.append(a, sd);
    }
    return out.items;
}

/// Asks the pinned mopm for the graph of linux-64 and then, for every other subdir the lock records (`lockSubdirs`), `plan --subdir`. A subdir mopm refuses
/// because a dependency is not in mopm.lock for it is `unavailable`, with mopm's reason; any other failure of any of them is reported and stops the package,
/// so a table never holds some of the graphs its lock can print and not the rest. linux-64 is never unavailable: its graph is the table's `GRAPH`. Null after
/// reporting why.
pub fn planAll(ctx: *Ctx, sub: *Ctx, pkg: []const u8, mopm: []const u8, mojo: []const u8, rooted: bool, code: *u8) !?Planned {
    const base = (try planOne(ctx, sub, pkg, mopm, mojo, rooted, null, null, code)) orelse return null;
    var extra = std.ArrayList(lockm.SubGraph).empty;
    var unavailable = std.ArrayList(lockm.Unavailable).empty;
    var failed = false;
    for (try lockSubdirs(sub, mojo)) |sd| {
        var why: ?[]const u8 = null;
        if (try planOne(ctx, sub, pkg, mopm, mojo, rooted, sd, &why, code)) |out| {
            try extra.append(ctx.a, .{ .subdir = sd, .graph_json = out });
        } else if (why) |reason| {
            try unavailable.append(ctx.a, .{ .subdir = sd, .why = reason });
        } else failed = true;
    }
    if (failed) return null;
    return .{ .base = base, .extra = extra.items, .unavailable = unavailable.items };
}

/// The Mojo versions of `[package] mojo = [...]` in a mopm.toml's text, in its order; none when the key is absent, is not a list or the file is not TOML.
/// A package that lists more than one has one unit graph per version (`planOther`).
pub fn listedMojos(a: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    const doc = toml.parse(a, text);
    if (doc.msg.len != 0) return if (std.mem.eql(u8, doc.msg, "out of memory")) error.OutOfMemory else &.{};
    var out = std.ArrayList([]const u8).empty;
    for (val.items(toml.at(doc.value, &.{ "package", "mojo" }))) |v| {
        const s = val.asStr(v) orelse return &.{};
        try out.append(a, s);
    }
    return out.items;
}

/// The graphs of one Mojo version other than the default, as the table holds them (path dependencies by identity only), and the toolchains they carry.
pub const Other = struct { closure_sha256: []const u8, blocks: []const lockm.MojoBlock, tcs: []const lockm.Tc, unavailable: []const lockm.Unavailable = &.{} };

/// `planAll` for the Mojo version `mojo`: its linux-64 graph and the graph of each subdir the lock records for it, each held to be a graph of that version.
/// Null after reporting why (and adding to `code`).
pub fn planOther(ctx: *Ctx, sub: *Ctx, pkg: []const u8, mopm: []const u8, mopm_version: []const u8, mojo: []const u8, rooted: bool, code: *u8) !?Other {
    const a = ctx.a;
    const planned = (try planAll(ctx, sub, pkg, mopm, mojo, rooted, code)) orelse return null;
    var diag = Diag.init(a);
    const g = lockm.parseGraph(a, pkg, planned.base, &diag) catch {
        for (diag.msgs.items) |m| _ = ctx.fail("{s}", .{m});
        if (diag.lost > 0) _ = ctx.fail("{s}", .{Diag.lost_text});
        code.* = ctxm.exit_fail;
        return null;
    };
    if (!std.mem.eql(u8, g.mojo, mojo)) {
        code.* |= ctx.fail("{s}: asked mopm for Mojo {s} and got a graph for {s}", .{ pkg, mojo, g.mojo });
        return null;
    }
    const committed = graph_norm.identityOnly(a, planned.base) catch |e| switch (e) {
        error.OutOfMemory => return e,
        error.Broken => {
            code.* |= ctx.fail("{s}: mopm's Mojo {s} unit graph is not in the layout `buildrules mojo sync` reads (a unit block it cannot edit): the pinned mopm {s} and this buildrules disagree", .{ pkg, mojo, mopm_version });
            return null;
        },
    };
    var extras = std.ArrayList(lockm.SubGraph).empty;
    var tcs = std.ArrayList(lockm.Tc).empty;
    try tcs.append(a, .{ .mojo = mojo, .toolchain = g.toolchain });
    if (!(try committedExtras(ctx, pkg, mojo, mopm_version, planned.extra, &extras, &tcs, code))) return null;
    var blocks = std.ArrayList(lockm.MojoBlock).empty;
    try blocks.append(a, .{ .mojo = mojo, .subdir = lockm.base_subdir, .graph_json = committed });
    for (extras.items) |x| try blocks.append(a, .{ .mojo = mojo, .subdir = x.subdir, .graph_json = x.graph_json });
    return .{ .closure_sha256 = g.closure_sha256, .blocks = blocks.items, .tcs = tcs.items, .unavailable = planned.unavailable };
}
