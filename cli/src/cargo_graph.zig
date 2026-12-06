//! `buildrules cargo graph`: cargo's unit graph of one member of a workspace for one verb, made in a build action with no network
//! (docs/design/cargo-units.md, section 3.4). Each `:graph_<member>_<verb>` target of rules/rust/units.bzl runs it.
//!
//!   1. `--work` is emptied and laid out (`stage`): a copy of `--shape` (the workspace as cargo reads it, rules/rust/cargo_shape.zig),
//!      `--third-party` at third_party/buildrules (where the record of the git archives is), and the packages Cargo.lock pins unpacked from
//!      the files of `--sources` for cargo, with cargo's own config pointing at them, as `buildrules sync --sources` lays them out
//!      (sources.zig);
//!   2. the member's package name is read from its Cargo.toml in the copy;
//!   3. the pinned cargo prints the unit graph in the copy: `cargo build|test|build --release -p <package> --locked --offline --target
//!      <triple> -Z unstable-options --unit-graph`, the triple `--target`'s (a release platform's; x86_64-unknown-linux-gnu when it is
//!      not given), under the pinned rustc, a CARGO_HOME of its own and RUSTC_BOOTSTRAP=1 (the flag is
//!      unstable; nothing compiles), as `buildrules sync` runs it;
//!   4. the graph is written to `--out`, a directory, as its one file `<package>.<verb>.json` (the name `buildrules cargo units` reads),
//!      with the copy's absolute path replaced by `root_token` everywhere, so its bytes do not depend on where the action ran: two graphs
//!      made in two directories compare byte for byte (rules/rust/tests:cargo_graphs_shape). `--work` is left empty.
//!
//! `buildrules cargo units --sources` lays the same copy out again and puts its own path back in place of `root_token` (cargo_units.zig).

const std = @import("std");
const cargo_cmd = @import("cargo_cmd.zig");
const cargo_lock = @import("cargo_lock.zig");
const cargo_units = @import("cargo_units.zig");
const contract = @import("contract.zig");
const ctxm = @import("ctx.zig");
const git_archive = @import("git_archive.zig");
const sources = @import("sources.zig");
const toml = @import("toml.zig");
const val = @import("val.zig");
const Diag = @import("diag.zig").Diag;
const Ctx = ctxm.Ctx;

pub const Error = anyerror;

/// What a graph of this command names the directory cargo ran in by. An absolute path no workspace is at.
pub const root_token = "/buildrules-graph-root";

fn die(d: *Diag, comptime fmt: []const u8, args: anytype) error{Refused} {
    d.add(fmt, args);
    return error.Refused;
}

// ---- the copy cargo runs in ----------------------------------------------------------------------------------------

/// The directories `stage` lays `work` out from; relative paths are under the context's directory.
pub const Layout = struct {
    shape: []const u8,
    /// The directory the record of the git archives (and the overrides) is in, placed at `contract.third_party`.
    third_party: ?[]const u8 = null,
    sources: []const u8,
    work: []const u8,
};

/// `work`, emptied (and made when there is none), laid out for cargo: the copy of `shape`, `third_party` at its place, and the packages
/// Cargo.lock pins from the files of `sources` (sources.vendor). Returns the absolute path of `work`, which the copy's paths are under.
/// What cannot be read is refused by name (error.Refused, the message in `d`).
pub fn stage(ctx: *Ctx, d: *Diag, l: Layout) Error![]const u8 {
    const a = ctx.a;
    try ctx.dir.deleteTree(l.work);
    try ctx.dir.makePath(l.work);
    var work = try ctx.dir.openDir(l.work, .{});
    defer work.close();
    try copyInto(ctx, d, "--shape", l.shape, work, ".");
    if (l.third_party) |tp| try copyInto(ctx, d, "--third-party", tp, work, contract.third_party);
    const root = try work.realpathAlloc(a, ".");
    const lock = (try readOpt(a, work, "Cargo.lock")) orelse return die(d, "--shape {s} has no Cargo.lock: the unit graphs are made with --locked", .{l.shape});
    const entries = cargo_lock.parse(a, "Cargo.lock", lock, d) catch return error.Refused;
    var record: ?git_archive.Record = null;
    if (try readOpt(a, work, contract.git_archives_file)) |text| record = try git_archive.parse(a, d, text);
    const from = ctx.dir.realpathAlloc(a, l.sources) catch |e| return die(d, "cannot open --sources {s}: {s}", .{ l.sources, @errorName(e) });
    try sources.vendor(a, d, from, root, entries, record);
    return root;
}

/// `work` emptied: what `stage` laid out is not an output of the action.
pub fn clear(ctx: *Ctx, work: []const u8) Error!void {
    try ctx.dir.deleteTree(work);
    try ctx.dir.makePath(work);
}

/// The files of the directory `from` copied into `sub` of `to` (made), at their paths; a symbolic link is copied as the file it names (an
/// action's input directory may be made of them).
fn copyInto(ctx: *Ctx, d: *Diag, flag: []const u8, from: []const u8, to: std.fs.Dir, sub: []const u8) Error!void {
    var src = ctx.dir.openDir(from, .{ .iterate = true }) catch |e| return die(d, "cannot open {s} {s}: {s}", .{ flag, from, @errorName(e) });
    defer src.close();
    try to.makePath(sub);
    var dst = try to.openDir(sub, .{});
    defer dst.close();
    var w = try src.walk(ctx.a);
    defer w.deinit();
    while (try w.next()) |e| {
        if (e.kind == .directory) {
            try dst.makePath(e.path);
            continue;
        }
        if (std.fs.path.dirname(e.path)) |p| try dst.makePath(p);
        try src.copyFile(e.path, dst, e.path, .{});
    }
}

fn readOpt(a: std.mem.Allocator, dir: std.fs.Dir, path: []const u8) Error!?[]const u8 {
    return dir.readFileAlloc(a, path, 64 << 20) catch |e| switch (e) {
        error.FileNotFound => null,
        else => e,
    };
}

// ---- the command ---------------------------------------------------------------------------------------------------

/// `[package] name` of `<member>/Cargo.toml` in the copy at `root`: the package `-p` names and the graph's file is named after.
fn packageName(a: std.mem.Allocator, d: *Diag, root: []const u8, member: []const u8) Error![]const u8 {
    const path = try std.fmt.allocPrint(a, "{s}/Cargo.toml", .{member});
    const text = std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ root, path }), 8 << 20) catch |e| return die(d, "--member {s}: cannot read {s} of --shape: {s}", .{ member, path, @errorName(e) });
    const doc = toml.parse(a, text);
    if (doc.msg.len != 0) return die(d, "{s}:{d}: {s}", .{ path, doc.line, doc.msg });
    return val.asStr(toml.at(doc.value, &.{ "package", "name" })) orelse die(d, "--member {s}: {s} has no [package] name", .{ member, path });
}

/// The cargo subcommand of a verb: `build`, `test`, `build --release`.
fn verbArgs(verb: []const u8) []const []const u8 {
    if (std.mem.eql(u8, verb, "test")) return &.{"test"};
    if (std.mem.eql(u8, verb, "release")) return &.{ "build", "--release" };
    return &.{"build"};
}

const Opts = struct {
    shape: ?[]const u8 = null,
    third_party: ?[]const u8 = null,
    sources: ?[]const u8 = null,
    cargo: ?[]const u8 = null,
    rustc: ?[]const u8 = null,
    member: ?[]const u8 = null,
    verb: ?[]const u8 = null,
    work: ?[]const u8 = null,
    out: ?[]const u8 = null,
    target: ?[]const u8 = null,
};

fn eql(x: []const u8, y: []const u8) bool {
    return std.mem.eql(u8, x, y);
}

/// `buildrules cargo graph ...` (the arguments after `graph`).
pub fn run(ctx: *Ctx, args: []const []const u8) u8 {
    var o = Opts{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        const slot: *?[]const u8 = if (eql(arg, "--shape")) &o.shape else if (eql(arg, "--third-party")) &o.third_party else if (eql(arg, "--sources")) &o.sources else if (eql(arg, "--cargo")) &o.cargo else if (eql(arg, "--rustc")) &o.rustc else if (eql(arg, "--member")) &o.member else if (eql(arg, "--verb")) &o.verb else if (eql(arg, "--work")) &o.work else if (eql(arg, "--out")) &o.out else if (eql(arg, "--target")) &o.target else return ctx.usage("cargo graph: unknown argument {s}\n{s}", .{ arg, cargo_cmd.usage_text });
        slot.* = ctxm.flagValue(args, &i) orelse return ctx.usage("cargo graph: {s} needs a value", .{arg});
    }
    if (o.shape == null or o.sources == null or o.cargo == null or o.rustc == null or o.member == null or o.verb == null or o.work == null or o.out == null)
        return ctx.usage("cargo graph: --shape, --sources, --cargo, --rustc, --member, --verb, --work and --out are required\n{s}", .{cargo_cmd.usage_text});
    for (cargo_units.verbs) |v| {
        if (eql(v, o.verb.?)) break;
    } else return ctx.usage("cargo graph: --verb {s}: the verb is one of build, test, release", .{o.verb.?});
    return graph(ctx, o) catch |e| ctx.fail("cargo graph: {s}", .{@errorName(e)});
}

fn graph(ctx: *Ctx, o: Opts) Error!u8 {
    const a = ctx.a;
    var d = Diag.init(a);
    const verb = o.verb.?;
    // the tools run in the copy, so their paths are absolute
    const cargo = ctx.dir.realpathAlloc(a, o.cargo.?) catch |e| return ctx.fail("cargo graph: cannot find --cargo {s}: {s}", .{ o.cargo.?, @errorName(e) });
    const rustc = ctx.dir.realpathAlloc(a, o.rustc.?) catch |e| return ctx.fail("cargo graph: cannot find --rustc {s}: {s}", .{ o.rustc.?, @errorName(e) });
    const root = stage(ctx, &d, .{ .shape = o.shape.?, .third_party = o.third_party, .sources = o.sources.?, .work = o.work.? }) catch |e| return report(ctx, &d, e);
    const name = packageName(a, &d, root, o.member.?) catch |e| return report(ctx, &d, e);

    var argv = std.ArrayList([]const u8).empty;
    try argv.append(a, cargo);
    try argv.appendSlice(a, verbArgs(verb));
    try argv.appendSlice(a, &.{ "-p", name, "--locked", "--offline", "--target", o.target orelse contract.target, "-Z", "unstable-options", "--unit-graph" });
    // The environment of the child cargo, as sync.zig runs it; this command reads no variable (its configuration is its flags).
    // CARGO_HOME is where cargo finds the config and git checkouts `stage` laid out (no flag or --config key sets it, and without
    // it cargo would read the home of whoever runs the action); RUSTC_BOOTSTRAP lets the pinned stable cargo take -Z; RUSTC is
    // the --rustc given.
    const env = [_][2][]const u8{
        .{ "RUSTC", rustc },
        .{ "CARGO_HOME", try std.fs.path.join(a, &.{ root, sources.cargo_home_dir }) },
        .{ "RUSTC_BOOTSTRAP", "1" },
    };
    const what = try std.fmt.allocPrint(a, "cargo {s} -p {s} --unit-graph", .{ verbArgs(verb)[0], name });
    var in_copy = try ctx.into(o.work.?);
    defer in_copy.dir.close();
    const r = in_copy.execer(&in_copy, .{ .argv = argv.items, .env = &env, .capture = true }) catch |e| return ctx.fail("cargo graph: {s}: cannot run {s}: {s}", .{ what, cargo, @errorName(e) });
    if (r.code != 0) return ctx.fail("cargo graph: {s} exited {d}", .{ what, r.code });
    const text = try std.mem.replaceOwned(u8, a, r.stdout, root, root_token);
    try clear(ctx, o.work.?);
    const out = try std.fmt.allocPrint(a, "{s}/{s}.{s}.json", .{ o.out.?, name, verb });
    try ctx.write(out, text);
    ctx.say("wrote   {s}", .{out});
    return ctxm.exit_ok;
}

/// A refusal's messages printed (exit 1); any other error returned.
fn report(ctx: *Ctx, d: *Diag, e: anyerror) Error!u8 {
    if (e != error.Refused) return e;
    for (d.msgs.items) |m| ctx.err.print("buildrules: cargo graph: {s}\n", .{m}) catch {};
    if (d.lost > 0) ctx.err.print("buildrules: {s}\n", .{Diag.lost_text}) catch {};
    return ctxm.exit_fail;
}
