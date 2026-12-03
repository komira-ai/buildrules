//! graph_index: the action every language rule runs to make the `graph` sub-target of a library (README.md).
//!
//!   graph_index --language zig|rust|mojo|c --package NAME --indexer FILE
//!               [--src NAME=PATH]... [--src-tree NAME=DIR]... [--dep-syms FILE]... [--doc-json FILE]
//!               --files-out DIR --syms-out FILE --key-out FILE
//!
//! It names every input of the action by a flag. NAME is the logical path of a source in the key and in the indexes; PATH is where it is
//! read. `--src-tree NAME=DIR` is every regular file under DIR (recursively) whose extension belongs to the language, named `NAME/<path under
//! DIR>`. The steps:
//!
//!   1. read the command line (an option that is not known, has no value or is a required one missing, a repeated --doc-json or other
//!      single option, a `NAME=PATH` that is not one, a name that is not a plain relative path, a name given twice are refused);
//!   2. hash the indexer, every source, every --dep-syms file (which must parse as public.syms) and the --doc-json file;
//!   3. run the indexer (see below) and check what it did: it exited with status 0; its stdout is only lines `read PATH`, each PATH a
//!      declared input; --syms-out parses as public.syms; --files-out holds exactly one `NAME.kgfi` for each source and nothing else, each
//!      starting with the bytes `KGFI\x01`;
//!   4. write the key file (key.zig) last.
//!
//! The indexer is started as `INDEXER --language L --package P --files-out DIR --syms-out FILE [--dep-syms FILE]... [--doc-json FILE] --
//! NAME=PATH...` (the sources in the order of their names) in the working directory of this process. Every refusal is one line on stderr,
//! `graph_index: ...`, and exit status 1. The process is started through `spawn.Runner`, so the tests pass one that starts none.

const std = @import("std");
const common = @import("common.zig");
const key = @import("key.zig");
const kgfi = @import("kgfi.zig");
const scan = @import("scan.zig");
const spawn = @import("spawn.zig");
const syms = @import("syms.zig");
const Alloc = common.Alloc;
const Diag = common.Diag;
const Error = common.Error;
const Io = common.Io;

pub const prefix = "graph_index";

const single = [_][]const u8{ "--language", "--package", "--indexer", "--doc-json", "--files-out", "--syms-out", "--key-out" };
const repeated = [_][]const u8{ "--src", "--src-tree", "--dep-syms" };

/// The command line of the driver after its name.
pub fn run(io: Io, runner: spawn.Runner, args: []const []const u8) u8 {
    var d = Diag{ .a = io.a, .prefix = prefix };
    drive(io, &d, runner, args) catch |e| return common.report(io, &d, e);
    return 0;
}

fn lessNamed(_: void, x: common.Named, y: common.Named) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// The sources of `--src` and `--src-tree`, sorted by name.
fn collect(io: Io, d: *Diag, language: scan.Language, srcs: []const []const u8, trees: []const []const u8) Error![]const common.Named {
    const a = io.a;
    var all: std.ArrayList(common.Named) = .empty;
    for (srcs) |arg| try all.append(a, try common.splitNamed(d, "--src", arg));
    for (trees) |arg| {
        const tree = try common.splitNamed(d, "--src-tree", arg);
        var dir = io.cwd.openDir(tree.path, .{ .iterate = true }) catch |e| return d.fail(&.{ "cannot read the source tree ", tree.path, ": ", @errorName(e) });
        defer dir.close();
        var walker = try dir.walk(a);
        defer walker.deinit();
        while (walker.next() catch |e| return d.fail(&.{ "cannot read the source tree ", tree.path, ": ", @errorName(e) })) |entry| {
            if (entry.kind == .directory or !common.hasExt(entry.path, language.extensions())) continue;
            const st = dir.statFile(entry.path) catch |e| return d.fail(&.{ "cannot read ", tree.path, "/", entry.path, ": ", @errorName(e) });
            if (st.kind != .file) continue;
            try all.append(a, .{
                .name = try std.mem.concat(a, u8, &.{ tree.name, "/", entry.path }),
                .path = try std.mem.concat(a, u8, &.{ tree.path, "/", entry.path }),
            });
        }
    }
    std.mem.sort(common.Named, all.items, {}, lessNamed);
    const names = try a.alloc([]const u8, all.items.len);
    for (all.items, 0..) |s, k| names[k] = s.name;
    try common.checkUnique(d, names);
    return all.items;
}

/// A syms file at `path` that parses (the refusal names the file as `what`); its digest.
fn symsDigest(d: *Diag, io: Io, what: []const u8, path: []const u8) Error!common.Digest {
    const bytes = try common.readAll(d, io.cwd, path, what);
    const label = try std.mem.concat(io.a, u8, &.{ what, " ", path });
    _ = try syms.parse(d, label, bytes);
    return common.sha256(bytes);
}

fn drive(io: Io, d: *Diag, runner: spawn.Runner, args: []const []const u8) Error!void {
    const a = io.a;
    const parsed = try common.parseOptions(d, args, &single, &repeated, false);
    const language_text = try common.need(d, parsed.single[0], "--language");
    const package = try common.need(d, parsed.single[1], "--package");
    const indexer = try common.need(d, parsed.single[2], "--indexer");
    const doc_json = parsed.single[3];
    const files_out = try common.need(d, parsed.single[4], "--files-out");
    const syms_out = try common.need(d, parsed.single[5], "--syms-out");
    const key_out = try common.need(d, parsed.single[6], "--key-out");
    const language = scan.Language.parse(language_text) orelse return d.fail(&.{ "--language must be zig, rust, mojo or c, not ", language_text });
    const dep_paths = parsed.repeated[2];

    const sources = try collect(io, d, language, parsed.repeated[0], parsed.repeated[1]);

    // Hash every input.
    const indexer_digest = common.sha256(try common.readAll(d, io.cwd, indexer, "the indexer"));
    const digests = try a.alloc(key.Source, sources.len);
    for (sources, 0..) |s, k| digests[k] = .{ .name = s.name, .digest = common.sha256(try common.readAll(d, io.cwd, s.path, "the source")) };
    const deps = try a.alloc(common.Digest, dep_paths.len);
    for (dep_paths, 0..) |p, k| deps[k] = try symsDigest(d, io, "the --dep-syms file", p);
    const doc: ?common.Digest = if (doc_json) |p| common.sha256(try common.readAll(d, io.cwd, p, "the --doc-json file")) else null;

    // Run the indexer.
    try common.makeDir(d, io.cwd, files_out);
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.ensureTotalCapacity(a, 10 + 2 * dep_paths.len + (if (doc_json == null) @as(usize, 0) else 2) + sources.len);
    argv.appendAssumeCapacity(if (std.mem.indexOfScalar(u8, indexer, '/') == null) try std.mem.concat(a, u8, &.{ "./", indexer }) else indexer);
    argv.appendSliceAssumeCapacity(&.{ "--language", language_text, "--package", package, "--files-out", files_out, "--syms-out", syms_out });
    for (dep_paths) |p| argv.appendSliceAssumeCapacity(&.{ "--dep-syms", p });
    if (doc_json) |p| argv.appendSliceAssumeCapacity(&.{ "--doc-json", p });
    argv.appendAssumeCapacity("--");
    for (sources) |s| argv.appendAssumeCapacity(try std.mem.concat(a, u8, &.{ s.name, "=", s.path }));
    const ended = switch (try runner.run(a, argv.items)) {
        .not_started => |reason| return d.fail(&.{ "cannot run the indexer ", indexer, ": ", reason }),
        .ended => |e| e,
    };
    if (ended.stderr.len > 0) io.err.writeAll(ended.stderr) catch {};
    if (ended.status != 0) {
        var buf: [20]u8 = undefined;
        return d.fail(&.{ "the indexer exited with status ", common.decimal(ended.status, &buf) });
    }

    // What it read.
    var declared: std.StringHashMapUnmanaged(void) = .empty;
    try declared.ensureTotalCapacity(a, @intCast(sources.len + dep_paths.len + 1));
    for (sources) |s| declared.putAssumeCapacity(s.path, {});
    for (dep_paths) |p| declared.putAssumeCapacity(p, {});
    if (doc_json) |p| declared.putAssumeCapacity(p, {});
    var lines = std.mem.splitScalar(u8, ended.stdout, '\n');
    while (lines.next()) |line| {
        if (lines.peek() == null and line.len == 0) break;
        if (!std.mem.startsWith(u8, line, "read ")) return d.fail(&.{ "the indexer printed `", line, "`, which is not a `read PATH` line" });
        const path = line["read ".len..];
        if (!declared.contains(path)) return d.fail(&.{ "the indexer read ", path, ", which is not a declared input of this action" });
    }

    // What it wrote.
    const public = try common.readAll(d, io.cwd, syms_out, "the --syms-out file");
    _ = try syms.parse(d, try std.mem.concat(a, u8, &.{ "the --syms-out file ", syms_out }), public);
    try checkFiles(io, d, files_out, sources);

    // The key, last.
    const text = try key.text(a, .{ .indexer = indexer_digest, .sources = digests, .deps = deps, .doc = doc });
    try common.writeFile(d, io.cwd, key_out, text);
}

/// `files_out` holds one `NAME.kgfi` for each source, each starting with the KGFI bytes, and nothing else (a directory only on the way to one).
fn checkFiles(io: Io, d: *Diag, files_out: []const u8, sources: []const common.Named) Error!void {
    const a = io.a;
    var expected: std.StringHashMapUnmanaged(void) = .empty;
    var dirs: std.StringHashMapUnmanaged(void) = .empty;
    for (sources) |s| {
        const rel = try std.mem.concat(a, u8, &.{ s.name, ".kgfi" });
        try expected.put(a, rel, {});
        var cut: usize = 0;
        while (std.mem.indexOfScalarPos(u8, rel, cut, '/')) |slash| : (cut = slash + 1) try dirs.put(a, rel[0..slash], {});
    }
    var dir = io.cwd.openDir(files_out, .{ .iterate = true }) catch |e| return d.fail(&.{ "cannot read --files-out ", files_out, ": ", @errorName(e) });
    defer dir.close();
    var walker = try dir.walk(a);
    defer walker.deinit();
    var seen: std.StringHashMapUnmanaged(void) = .empty;
    while (walker.next() catch |e| return d.fail(&.{ "cannot read --files-out ", files_out, ": ", @errorName(e) })) |entry| {
        const ok = if (entry.kind == .directory) dirs.contains(entry.path) else expected.contains(entry.path);
        if (!ok) return d.fail(&.{ "the indexer wrote ", entry.path, " in --files-out, which is not the index of a source" });
        if (entry.kind != .directory) try seen.put(a, try a.dupe(u8, entry.path), {});
    }
    for (sources) |s| {
        const rel = try std.mem.concat(a, u8, &.{ s.name, ".kgfi" });
        if (!seen.contains(rel)) return d.fail(&.{ "the indexer wrote no index for ", s.name });
        const bytes = try common.readAll(d, io.cwd, try std.mem.concat(a, u8, &.{ files_out, "/", rel }), "the index");
        if (!std.mem.startsWith(u8, bytes, kgfi.magic)) return d.fail(&.{ "the index ", rel, " does not start with the KGFI header" });
    }
}

/// The driver as `main` runs it: the process's arguments after its name, its working directory, stderr as a file, and the real runner.
pub fn process(a: Alloc, args: []const []const u8, stdout: std.fs.File, stderr: std.fs.File) u8 {
    var out_buf: [0]u8 = undefined;
    var out = stdout.writer(&out_buf);
    var err_buf: [0]u8 = undefined;
    var err = stderr.writer(&err_buf);
    return run(.{ .a = a, .cwd = std.fs.cwd(), .out = &out.interface, .err = &err.interface }, spawn.system, args);
}
