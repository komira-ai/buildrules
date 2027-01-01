//! The harness that runs the data directories of Buck2's own tests (tests/core of facebook/buck2) against the engine (README.md).
//!
//! - this file: `run`, one group run (the pins checked, each case of cases.tsv run and judged, each row of exclusions.tsv reported), and
//!   `entry`, the program's command line over a `Sys`;
//! - tables.zig: PINS.tsv, cases.tsv and exclusions.tsv;
//! - buckconfig.zig: a data directory's `.buckconfig` as RULES.toml;
//! - engine.zig: Buck2's command as the engine's, and the engine that runs it;
//! - build.zig: Buck2's `build` as the harness runs it, each target built by the engine's target job;
//! - sandboxes.zig: the fake sandbox a build's actions run in, and what it shares with the Linux one of tools/buck2_cases;
//! - toolbox.zig: the programs of both sandboxes, standing in for the host's;
//! - verdict.zig: whether a run is what its case expects, and Buck2's golden comparison.
//!
//! Every file is read through a `tree.Tree`: the program (tools/buck2_cases) opens the directories, the tests give trees in memory.
//!
//! A case runs over a copy of its data directory in memory (a `tree.MemTree`): the files as they are, with the case's setup made (a file
//! written or appended to), each build file also at its directory's `BUCK` (a rule may name the upstream build file as a source), the files
//! of each bundled cell its `.buckconfig` names (buck2/bundled/NAME/) at the cell's path, and RULES.toml, the translation of the
//! directory's `.buckconfig`. The engine reads nothing else.
//!
//! The report, one line each, in this order: `pass ID (SOURCE)` or `fail ID (SOURCE): WHY` for each case, in the order of cases.tsv;
//! `no Linux sandbox: WHY; ...` when the group has a build case and the machine no Linux sandbox (a build case runs in the fake sandbox,
//! then in the Linux one); `excluded ID (SOURCE): REASON: WHY` for each exclusion; `excluded as REASON: K` for each reason of the closed list with K > 0, in the
//! list's order; and `cases P/N excluded M`. The run passes when every case passes: a case the engine cannot run fails, with the reason,
//! and nothing is left out without a row of exclusions.tsv. A group whose every test is excluded has no case, and passes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
pub const tree = @import("tree");
pub const tables = @import("tables.zig");
pub const buckconfig = @import("buckconfig.zig");
pub const engine = @import("engine.zig");
pub const verdict = @import("verdict.zig");
pub const build = @import("build.zig");
pub const sandboxes = @import("sandboxes.zig");
pub const toolbox = @import("toolbox.zig");
/// The executor's sandbox interface and the object store the Linux sandbox of tools/buck2_cases reads a build's inputs from.
pub const executor = @import("job").executor;
pub const ObjectStore = @import("buck2_graph").graph.ObjectStore;
/// The store's records and an object store in memory, with which the tests of tools/buck2_cases hand the Linux sandbox its inputs.
pub const store = @import("store");
pub const MemoryStore = @import("query").write_graph.MemoryStore;

/// Every case passed; the report is written to `--out`.
pub const exit_pass: u8 = 0;
/// A case failed; the report is written to the error stream.
pub const exit_fail: u8 = 1;
/// The command line, a table or the pinned files were refused, memory ran out, or the report could not be written to `--out`.
pub const exit_error: u8 = 2;

pub const usage_text = "usage: buck2_cases --vendored DIR --tables DIR --group NAME --out FILE --toolbox FILE --scratch DIR\n";

/// What the program gives the runner of the machine it runs on.
pub const Sys = struct {
    ctx: *anyopaque,
    /// The directory `path` as a tree, living as long as the program.
    openTree: *const fn (ctx: *anyopaque, a: Allocator, path: []const u8) anyerror!tree.Tree,
    writeFile: *const fn (ctx: *anyopaque, path: []const u8, bytes: []const u8) anyerror!void,
    /// What opens the Linux sandbox of a build (engine.zig's `Command.linux`): the toolbox at `toolbox` its program, each run in a
    /// directory of its own below `scratch`. `error.NoUserNamespaces` when the machine does not let an unprivileged process make the
    /// user namespace the sandbox needs: the builds then run in the fake sandbox alone, and the report says so.
    linux: *const fn (ctx: *anyopaque, a: Allocator, toolbox: []const u8, scratch: []const u8) anyerror!build.Opener,
};

pub const Options = struct {
    /// What the engine allocates from (its sessions free what they take).
    gpa: Allocator,
    /// buck2/: PINS.tsv, and each group's data directories below `<group>/`.
    vendored: tree.Tree,
    /// The group's own directory: cases.tsv and exclusions.tsv.
    tables: tree.Tree,
    group: []const u8,
    engine: engine.Engine,
    /// What opens the Linux sandbox of a build. Null when the machine has none (`no_linux` says why): each build case then runs in the
    /// fake sandbox alone, and the report says so.
    linux: ?build.Opener = null,
    no_linux: []const u8 = "no Linux sandbox was given",
};

pub const Summary = struct { passed: usize, cases: usize, excluded: usize };

pub const RunError = tables.Error || Writer.Error;

const flags = [_][]const u8{ "--vendored", "--tables", "--group", "--out", "--toolbox", "--scratch" };

/// The program: `--vendored DIR --tables DIR --group NAME --out FILE --toolbox FILE --scratch DIR`, each once. The report goes to FILE when every case passed (exit 0),
/// else to `err` (exit 1); a refusal goes to `err` (exit 2).
pub fn entry(a: Allocator, gpa: Allocator, argv: []const []const u8, sys: Sys, eng: engine.Engine, err: *Writer) u8 {
    var given: [flags.len]?[]const u8 = @splat(null);
    var i: usize = 0;
    while (i < argv.len) : (i += 2) {
        const at = for (flags, 0..) |f, k| {
            if (std.mem.eql(u8, argv[i], f)) break k;
        } else return usage(err, "unknown argument ", argv[i]);
        if (i + 1 == argv.len) return usage(err, "no value for ", argv[i]);
        if (given[at] != null) return usage(err, "given twice: ", argv[i]);
        given[at] = argv[i + 1];
    }
    var v: [flags.len][]const u8 = undefined;
    for (given, flags, 0..) |g, f, k| v[k] = g orelse return usage(err, "missing ", f);
    const vendored = sys.openTree(sys.ctx, a, v[0]) catch |e| return say(err, exit_error, .{ "cannot open ", v[0], ": ", @errorName(e) });
    const own = sys.openTree(sys.ctx, a, v[1]) catch |e| return say(err, exit_error, .{ "cannot open ", v[1], ": ", @errorName(e) });
    const linux: ?build.Opener = sys.linux(sys.ctx, a, v[4], v[5]) catch |e| switch (e) {
        error.NoUserNamespaces => null,
        else => return say(err, exit_error, .{ "cannot use the toolbox ", v[4], ": ", @errorName(e) }),
    };
    var report: Writer.Allocating = .init(a);
    var d: tables.Diag = .{ .a = a };
    const o: Options = .{ .gpa = gpa, .vendored = vendored, .tables = own, .group = v[2], .engine = eng, .linux = linux, .no_linux = no_user_namespaces };
    const summary = run(a, o, &report.writer, &d) catch |e| switch (e) {
        error.Refused => return say(err, exit_error, .{ d.message, "", "", "" }),
        error.OutOfMemory, error.WriteFailed => return say(err, exit_error, .{ "out of memory", "", "", "" }),
    };
    if (summary.passed < summary.cases) {
        err.writeAll(report.written()) catch {};
        return exit_fail;
    }
    sys.writeFile(sys.ctx, v[3], report.written()) catch |e| return say(err, exit_error, .{ "cannot write ", v[3], ": ", @errorName(e) });
    return exit_pass;
}

/// Why a machine has no Linux sandbox when `Sys.linux` answers `error.NoUserNamespaces`.
pub const no_user_namespaces = "this machine does not let an unprivileged process make a user namespace, which the Linux sandbox needs";

fn usage(err: *Writer, what: []const u8, arg: []const u8) u8 {
    _ = say(err, exit_error, .{ what, arg, "", "" });
    err.writeAll(usage_text) catch {};
    return exit_error;
}

/// Writes `buck2_cases: `, the four parts of the message and a newline to `err`, and answers `code`; a message the stream refuses is
/// dropped. One function for every message, so that the stream's refusal is one path.
fn say(err: *Writer, code: u8, parts: [4][]const u8) u8 {
    err.print("buck2_cases: {s}{s}{s}{s}\n", .{ parts[0], parts[1], parts[2], parts[3] }) catch {};
    return code;
}

/// A file of the vendored tree: its path and bytes.
const File = struct { path: []const u8, bytes: []const u8 };

/// Appends each file below the directory `below` of `t` to `files`; a symlink, or anything that is not a file or a directory, is refused.
fn collect(a: Allocator, t: tree.Tree, below: []const u8, files: *std.ArrayList(File), d: *tables.Diag) tables.Error!void {
    var tf: tree.Failure = .{};
    const entries = t.list(a, below, &tf) catch |e| return treeFailed(e, d, tf);
    for (entries) |e| {
        const path = try tree.join(a, below, e.name);
        switch (e.kind) {
            .directory => try collect(a, t, path, files, d),
            .file => try files.append(a, .{ .path = path, .bytes = t.read(a, path, &tf) catch |err| return treeFailed(err, d, tf) }),
            else => return d.fail("{s} is {s}: the data holds files and directories only", .{ path, tree.describe(e.kind) }),
        }
    }
}

fn treeFailed(e: tree.Error, d: *tables.Diag, tf: tree.Failure) tables.Error {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.TreeFailed => d.fail("{s}", .{tf.message}),
    };
}

fn readTable(a: Allocator, t: tree.Tree, name: []const u8, d: *tables.Diag) tables.Error![]const u8 {
    var tf: tree.Failure = .{};
    return t.read(a, name, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return d.fail("cannot read {s}: {s}", .{ name, tf.message }),
    };
}

/// Refuses the vendored tree unless every file but PINS.tsv is a row of it with that row's size and sha256, and every row (but a `-`
/// one) is a file. Answers the files.
fn checkPins(a: Allocator, t: tree.Tree, d: *tables.Diag) tables.Error![]const File {
    const pins = try tables.pins(a, try readTable(a, t, "PINS.tsv", d), d);
    var files: std.ArrayList(File) = .empty;
    try collect(a, t, "", &files, d);
    const seen = try a.alloc(bool, pins.len);
    @memset(seen, false);
    for (files.items) |f| {
        if (std.mem.eql(u8, f.path, "PINS.tsv")) continue;
        const k = for (pins, 0..) |p, k| {
            if (std.mem.eql(u8, p.file, f.path)) break k;
        } else return d.fail("{s} is not pinned in PINS.tsv: every file here is Buck2's, copied byte for byte, and has a row", .{f.path});
        try tables.check(pins[k], f.bytes, d);
        seen[k] = true;
    }
    for (pins, seen) |p, s| {
        if (!s and !std.mem.eql(u8, p.file, "-")) return d.fail("PINS.tsv:{d} pins {s}, which is not in the directory", .{ p.line, p.file });
    }
    return files.items;
}

/// The bytes of `path` among `files`, or null.
fn find(files: []const File, path: []const u8) ?[]const u8 {
    for (files) |f| {
        if (std.mem.eql(u8, f.path, path)) return f.bytes;
    }
    return null;
}

/// A case with what it runs over: the files of its data directory (paths relative to it), its setup made, and the golden's bytes (empty
/// unless `golden`).
const Prepared = struct { case: tables.Case, files: []const File, golden: []const u8 };

/// The directory of buck2/ that holds Buck2's bundled cells, one directory each.
const bundled_dir = "bundled/";

/// Runs the group: see the file comment for the report.
pub fn run(a: Allocator, o: Options, report: *Writer, d: *tables.Diag) RunError!Summary {
    const vendored = try checkPins(a, o.vendored, d);
    const cases = try tables.cases(a, try readTable(a, o.tables, "cases.tsv", d), d);
    const excluded = try tables.exclusions(a, try readTable(a, o.tables, "exclusions.tsv", d), d);
    if (cases.len == 0 and excluded.len == 0) return d.fail("the tables of {s} have no row: every test of the group is a case or an exclusion", .{o.group});
    var bundled: std.ArrayList(File) = .empty;
    for (vendored) |f| {
        if (std.mem.startsWith(u8, f.path, bundled_dir)) try bundled.append(a, .{ .path = f.path[bundled_dir.len..], .bytes = f.bytes });
    }
    var prepared: std.ArrayList(Prepared) = .empty;
    for (cases) |c| {
        for (excluded) |x| {
            if (std.mem.eql(u8, c.id, x.id)) return d.fail("exclusions.tsv:{d}: {s} is the id of cases.tsv:{d}", .{ x.line, x.id, c.line });
        }
        const prefix = try std.mem.concat(a, u8, &.{ o.group, "/", c.dir, "/" });
        var files: std.ArrayList(File) = .empty;
        for (vendored) |f| {
            if (std.mem.startsWith(u8, f.path, prefix)) try files.append(a, .{ .path = f.path[prefix.len..], .bytes = f.bytes });
        }
        if (files.items.len == 0) return d.fail("cases.tsv:{d}: {s} is no data directory of {s}", .{ c.line, c.dir, o.group });
        if (c.setup) |s| try made(a, &files, s);
        var golden: []const u8 = "";
        if (c.match == .golden) golden = find(files.items, c.text) orelse return d.fail("cases.tsv:{d}: the golden {s} is not in {s}", .{ c.line, c.text, c.dir });
        try prepared.append(a, .{ .case = c, .files = files.items, .golden = golden });
    }

    var passed: usize = 0;
    for (prepared.items) |p| {
        if (try runCase(a, o, p, bundled.items)) |why| {
            try report.print("fail {s} ({s}): {s}\n", .{ p.case.id, p.case.source, why });
        } else {
            passed += 1;
            try report.print("pass {s} ({s})\n", .{ p.case.id, p.case.source });
        }
    }
    if (o.linux == null) for (cases) |c| {
        if (!std.mem.eql(u8, c.argv[0], "build")) continue;
        try report.print("no Linux sandbox: {s}; each build case ran in the fake sandbox alone\n", .{o.no_linux});
        break;
    };
    var counts: [tables.Reason.all.len]usize = @splat(0);
    for (excluded) |x| {
        counts[x.reason.index()] += 1;
        try report.print("excluded {s} ({s}): {s}: {s}\n", .{ x.id, x.source, x.reason.text(), x.why });
    }
    for (tables.Reason.all, counts) |r, k| {
        if (k > 0) try report.print("excluded as {s}: {d}\n", .{ r.text(), k });
    }
    try report.print("cases {d}/{d} excluded {d}\n", .{ passed, cases.len, excluded.len });
    return .{ .passed = passed, .cases = cases.len, .excluded = excluded.len };
}

/// Makes the setup `s` in `files`: its text written to its file, or appended to it, the file added when it is not there.
fn made(a: Allocator, files: *std.ArrayList(File), s: tables.Setup) Allocator.Error!void {
    for (files.items) |*f| {
        if (!std.mem.eql(u8, f.path, s.path)) continue;
        f.bytes = if (s.append) try std.mem.concat(a, u8, &.{ f.bytes, s.text }) else s.text;
        return;
    }
    try files.append(a, .{ .path = s.path, .bytes = s.text });
}

/// Runs one case over a copy of its data directory: null when it passed, else why not. `bundled` are the files of Buck2's bundled cells,
/// their paths `NAME/PATH`.
fn runCase(a: Allocator, o: Options, p: Prepared, bundled: []const File) Allocator.Error!?[]const u8 {
    const command = switch (try engine.translate(a, p.case.argv)) {
        .command => |cmd| cmd,
        .refused => |why| return why,
    };
    const config = find(p.files, ".buckconfig") orelse return "the data directory has no .buckconfig";
    var paths: std.ArrayList([]const u8) = .empty;
    var own: std.ArrayList(buckconfig.Own) = .empty;
    for (p.files) |f| {
        try paths.append(a, f.path);
        if (std.mem.endsWith(u8, f.path, "/.buckconfig")) try own.append(a, .{ .path = f.path, .text = f.bytes });
    }
    var bundled_paths: std.ArrayList([]const u8) = .empty;
    for (bundled) |f| try bundled_paths.append(a, f.path);
    var d: tables.Diag = .{ .a = a };
    const translation = buckconfig.translate(a, config, paths.items, own.items, bundled_paths.items, &d) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return d.message,
    };
    var mem = try tree.MemTree.init(a);
    for (p.files) |f| {
        // The upstream build file stays too: it is a file of its package, which a rule may name as a source.
        const at = [_][]const u8{ try translation.rename(a, f.path), f.path };
        const count: usize = if (std.mem.eql(u8, at[0], at[1])) 1 else 2;
        for (at[0..count]) |path| {
            if (try put(a, &mem, path, f.bytes)) |why| return why;
        }
    }
    for (translation.bundled) |b| {
        const dir = try std.mem.concat(a, u8, &.{ b.name, "/" });
        for (bundled) |f| {
            if (!std.mem.startsWith(u8, f.path, dir)) continue;
            if (try put(a, &mem, try tree.join(a, b.path, f.path[dir.len..]), f.bytes)) |why| return why;
        }
    }
    if (try put(a, &mem, "RULES.toml", translation.rules_toml)) |why| return why;
    if (command.verb == .build) {
        // A build is judged with its actions run in the fake sandbox, then in the Linux one (when the machine has one, else the report
        // says it has none): each must be what the case expects.
        const all = [_]engine.Sandbox{ .fake, .linux };
        for (all[0..if (o.linux == null) 1 else 2]) |sandbox| {
            var c = command;
            c.sandbox = sandbox;
            c.linux = o.linux;
            if (try judged(a, o, p, mem.tree(), c)) |why| return try std.fmt.allocPrint(a, "in the {s} sandbox: {s}", .{ @tagName(sandbox), why });
        }
        return null;
    }
    if (command.verb != .uquery) return judged(a, o, p, mem.tree(), command);
    // A uquery is judged over the graph in memory, then over the stored graph: each must be what the case expects.
    for ([_]engine.Over{ .memory, .stored }) |over| {
        var c = command;
        c.over = over;
        if (try judged(a, o, p, mem.tree(), c)) |why| return try std.fmt.allocPrint(a, "over the graph {s}: {s}", .{ @tagName(over), why });
    }
    return null;
}

/// Runs `command` over `repo` and judges it against the case: null when it is what the case expects, else why not.
fn judged(a: Allocator, o: Options, p: Prepared, repo: tree.Tree, command: engine.Command) Allocator.Error!?[]const u8 {
    var out: Writer.Allocating = .init(a);
    var err: Writer.Allocating = .init(a);
    var c = command;
    var built: build.Built = .{ .a = a };
    if (c.verb == .build) c.built = &built;
    const code = o.engine.run(o.gpa, repo, c, &out.writer, &err.writer);
    // A build that could not run gave no answer of the engine's, whatever the case expects.
    if (c.verb == .build and code == engine.exit_error) return try std.fmt.allocPrint(a, "the build could not run: {s}", .{std.mem.trimRight(u8, err.written(), "\n")});
    return verdict.judge(a, p.case, .{ .exit = code, .stdout = out.written(), .stderr = err.written(), .built = if (c.verb == .build) &built else null }, p.golden);
}

/// Adds the file `path` to the copy: null, or why it cannot be added (the copy has the path already).
fn put(a: Allocator, mem: *tree.MemTree, path: []const u8, bytes: []const u8) Allocator.Error!?[]const u8 {
    mem.addFile(path, bytes) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.PathTaken => return try std.fmt.allocPrint(a, "{s} is in the data directory already: the copy writes RULES.toml, copies each build file to BUCK and puts each bundled cell at its path", .{path}),
    };
    return null;
}
