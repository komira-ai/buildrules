//! `buildrules cargo units`: the generator over a directory of cargo's unit graphs, one per workspace member and verb, writing
//! `units.json` (docs/design/cargo-units.md, sections 3.4 and 3.5). It does what `sync` does with the graphs (unitgen.zig: content ids,
//! relative paths, `links` read from the manifests, member policy and lints, the toolchain record) and records, instead of a table and
//! a BUCK file, every unit and the units the rules cannot build.
//!
//! A refused unit does not fail the workspace: `units.json` names it under `refused`, by unit id, with the refusal, and a target fails
//! only when the units it needs include a refused one. The refusals are unitgen's (incremental compilation, an alternate registry, a
//! public or noprelude edge), the ones of a unit a `cargo_unit` cannot build (`buildRefusal`, which buckgen.zig's `emitUnit` also
//! makes), the dependency edges of a unit (`edgeRefusal`, the check `unit_deps` of rules/rust/unit_attrs.bzl makes) and a git source with
//! no archive in the record. A unit is shared by members, so its refusal is made once, here.
//!
//! One units.json is for one (host, target): `--target` is the triple the graphs were made for (`cargo graph --target`), `--host` the
//! machine they were made on, which builds the units for the host (build scripts, proc macros); both are x86_64-unknown-linux-gnu, the
//! table's, when not given. A unit's body names the triple it is compiled for when that is another, so its id is another
//! (docs/design/cargo-units.md, section 5, task 11).
//!
//! What still fails the whole run: a graph cargo did not write (not JSON, another version, a package Cargo.lock does not name, a unit
//! for another target than `--target`), a
//! manifest that cannot be read, a compiler nobody pinned, and an overrides file that is malformed or names a crate no unit is.

const std = @import("std");
const buckgen = @import("buckgen.zig");
const cargo_cmd = @import("cargo_cmd.zig");
const cargo_graph = @import("cargo_graph.zig");
const contract = @import("contract.zig");
const ctxm = @import("ctx.zig");
const git_archive = @import("git_archive.zig");
const toolchain = @import("toolchain.zig");
const unitgen = @import("unitgen.zig");
const val = @import("val.zig");
const ws = @import("workspace.zig");
const Diag = @import("diag.zig").Diag;
const Ctx = ctxm.Ctx;
const Value = val.Value;

pub const Error = anyerror;

/// The number `units.json` carries in `schema`. Only rules of this repository read the file, and it is never committed or released.
pub const schema: i64 = 1;

/// The verbs a graph is made for (`cargo build`, `cargo test`, `cargo build --release`), as its file names them.
pub const verbs = [_][]const u8{ "build", "test", "release" };

fn die(d: *Diag, comptime fmt: []const u8, args: anytype) error{Refused} {
    d.add("cargo units: " ++ fmt, args);
    return error.Refused;
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

fn eql(x: []const u8, y: []const u8) bool {
    return std.mem.eql(u8, x, y);
}

fn strings(a: std.mem.Allocator, v: ?Value) ![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    for (val.items(v)) |x| if (x == .string) try out.append(a, x.string);
    return out.toOwnedSlice(a);
}

// ---- the units a cargo_unit cannot build -------------------------------------------------------------------------

/// The `strip` of a cargo profile: none, a name rustc takes (as cargo resolved it), or a value no rule knows.
pub const Strip = union(enum) { none, named: []const u8, unknown };

pub fn stripOf(p: Value) Strip {
    const s = val.get(p, "strip") orelse return .none;
    switch (s) {
        .null => return .none,
        .string => |x| {
            if (eql(x, "none") or eql(x, "None")) return .none;
        },
        .object => {
            if (val.get(s, "deferred") != null) return .none;
            if (val.get(s, "resolved")) |r| {
                if (r == .string) {
                    if (eql(r.string, "None")) return .none;
                    return .{ .named = r.string };
                }
                if (r == .object) {
                    if (val.get(r, "Named")) |n| if (n == .string) return .{ .named = n.string };
                }
            }
        },
        else => {},
    }
    return .unknown;
}

/// The crate type a unit is built as: a library is built as the rlib dependents take (a package that also declares a cdylib or a
/// staticlib has them in its unit graph entry), a proc macro and a binary as themselves; null for any other.
pub fn crateType(cts: []const []const u8) ?[]const u8 {
    for (cts) |c| if (eql(c, "rlib") or eql(c, "lib")) return "rlib";
    if (cts.len == 0) return null;
    if (eql(cts[0], "proc-macro")) return "proc-macro";
    if (eql(cts[0], "bin")) return "bin";
    return null;
}

/// Why a `cargo_unit` cannot build the unit `u` with the profile `p`, or null when it can: a profile field it has no rule for (lto, a
/// codegen backend, rpath, incremental compilation, split debuginfo, a strip it does not know) or a crate type not in v0.
pub fn buildRefusal(a: std.mem.Allocator, u: Value, p: Value) Error!?[]const u8 {
    const lto = try val.pyStr(a, val.get(p, "lto") orelse .null);
    if (!eql(lto, "false")) return try std.fmt.allocPrint(a, "lto={s}: not in v0", .{lto});
    if ((val.get(p, "codegen_backend") orelse .null) != .null) return try std.fmt.allocPrint(a, "codegen_backend {s}", .{try val.pyStr(a, val.get(p, "codegen_backend").?)});
    if (val.truthy(val.get(p, "rpath")) or val.truthy(val.get(p, "incremental")) or val.truthy(val.get(p, "split_debuginfo"))) {
        return "rpath/incremental/split_debuginfo not supported";
    }
    if (stripOf(p) == .unknown) return "unrecognized strip value";
    const cts = try strings(a, val.get(u, "crate_types"));
    if (cts.len == 0) return "no crate types";
    if (crateType(cts) == null) return try std.fmt.allocPrint(a, "crate type {s} not in v0", .{cts[0]});
    return null;
}

/// Why the dependency edges of the unit `u` cannot be given to a `cargo_unit`, or null when they can (rules/rust/unit_attrs.bzl, `unit_deps`):
/// an edge to a unit `units` does not have, a build-script run that depends on the run of a package without `links` (it has nothing to
/// read from it), or two different units under one name. A binary is named `bin:<name>` (it becomes CARGO_BIN_EXE_<name>, not an
/// `--extern`), and the same edge listed twice is one. An edge to a build script an override drops (`dropped`) is not an edge.
pub fn edgeRefusal(a: std.mem.Allocator, units: Value, u: Value, dropped: *const std.StringHashMap(void)) Error!?[]const u8 {
    const is_run = eql(val.getStr(u, "mode").?, "run-custom-build");
    var named = std.StringArrayHashMap([]const u8).init(a);
    for (val.items(val.get(u, "deps"))) |dep| {
        const ext = dep.array.items[0].string;
        const did = dep.array.items[1].string;
        if (dropped.contains(did)) continue;
        const du = val.get(units, did) orelse return try std.fmt.allocPrint(a, "depends on {s}, which is not in units.json", .{did});
        const dmode = val.getStr(du, "mode").?;
        if (is_run and eql(dmode, "run-custom-build")) {
            if (!val.truthy(val.get(du, "links"))) return try std.fmt.allocPrint(a, "depends on the run of {s}, which has no links", .{did});
            continue;
        }
        const kinds = try strings(a, val.get(du, "target_kind"));
        const bin = kinds.len == 1 and eql(kinds[0], "bin") and eql(dmode, "build");
        const key = if (bin) try std.fmt.allocPrint(a, "bin:{s}", .{val.getStr(du, "target_name").?}) else ext;
        const gop = try named.getOrPut(key);
        if (gop.found_existing) {
            if (eql(gop.value_ptr.*, did)) continue;
            return try std.fmt.allocPrint(a, "two dependencies named {s}: {s} and {s}", .{ key, gop.value_ptr.*, did });
        }
        gop.value_ptr.* = did;
    }
    return null;
}

// ---- the sources -------------------------------------------------------------------------------------------------

/// Where the source of a registry or git unit is downloaded from: a crate by `<crate>-<version>` (its sha256 from Cargo.lock; a crate's
/// size comes from the server), a git commit by `<repo>@<commit>` (GitHub's archive, its sha256, size and top directory from the record of
/// the archives). A unit already in `refused` has no source (an alternate registry's crate is not on static.crates.io). A git unit whose
/// repository is not on GitHub, or whose commit the record lacks, is refused in `refused`.
pub fn sourcesOf(a: std.mem.Allocator, units: Value, record: ?*const git_archive.Record, refused: *std.StringArrayHashMap([]const u8)) Error!Value {
    var out = std.StringArrayHashMap(Value).init(a);
    for (units.object.keys(), units.object.values()) |uid, u| {
        if (refused.contains(uid)) continue;
        const source = val.getStr(u, "source").?;
        const crate = val.getStr(u, "crate").?;
        const version = val.getStr(u, "version").?;
        var row = val.newObject(a);
        var key: []const u8 = undefined;
        if (eql(source, "registry")) {
            key = try std.fmt.allocPrint(a, "{s}-{s}", .{ crate, version });
            try val.put(&row, "url", val.str(try std.fmt.allocPrint(a, "https://static.crates.io/crates/{s}/{s}-{s}.crate", .{ crate, crate, version })));
            try val.put(&row, "sha256", val.str(val.getStr(u, "sha256").?));
        } else if (eql(source, "git")) {
            const repo = val.getStr(u, "repo").?;
            const rev = val.getStr(u, "rev").?;
            key = try std.fmt.allocPrint(a, "{s}@{s}", .{ repo, rev });
            if (!std.mem.startsWith(u8, repo, "github.com/") or std.mem.count(u8, repo, "/") != 2) {
                try refused.put(uid, try std.fmt.allocPrint(a, "repo {s} is not github.com/<owner>/<name>", .{repo}));
                continue;
            }
            const rec = (if (record) |r| r.get(key) else null) orelse {
                try refused.put(uid, try std.fmt.allocPrint(a, "{s} lacks {s} at {s} (run `buildrules sync`)", .{ git_archive.file_label, repo, rev }));
                continue;
            };
            try val.put(&row, "url", val.str(try std.fmt.allocPrint(a, "https://{s}/archive/{s}.tar.gz", .{ repo, rev })));
            try val.put(&row, "sha256", val.str(rec.sha256));
            try val.put(&row, "size", val.int(@intCast(rec.size)));
            try val.put(&row, "top", val.str(rec.top));
        } else continue;
        try out.put(key, row);
    }
    return sortedObject(a, out.keys(), out.values());
}

fn sortedObject(a: std.mem.Allocator, keys: []const []const u8, values: []const Value) !Value {
    const order = try a.alloc(usize, keys.len);
    for (order, 0..) |*o, i| o.* = i;
    const Ctx_ = struct {
        keys: []const []const u8,
        fn less(c: @This(), x: usize, y: usize) bool {
            return std.mem.lessThan(u8, c.keys[x], c.keys[y]);
        }
    };
    std.mem.sort(usize, order, Ctx_{ .keys = keys }, Ctx_.less);
    var out = val.newObject(a);
    for (order) |i| try out.object.put(keys[i], values[i]);
    return out;
}

// ---- units.json ----------------------------------------------------------------------------------------------------

pub const Input = struct {
    /// The directory cargo ran in, absolute: the paths of the graphs are under it, and its Cargo.lock, rust-toolchain.toml and
    /// manifests are read (with `toolchains/rust_pins.bzl` and the record of the git archives when it has them).
    shape: []const u8,
    /// One per member and verb; `scope` is the member.
    graphs: []const unitgen.GraphIn,
    /// rules/rust/pins.bzl: the Rust versions buildrules pins.
    pins: []const u8,
    /// The overrides file (buckgen.zig, "Overrides"), when the workspace has one; `overrides_label` names it in messages.
    overrides: ?[]const u8 = null,
    overrides_label: []const u8 = contract.overrides_file,
    /// The triple of the machine the graphs were made on, which builds the units for the host (build scripts, proc macros).
    host: []const u8 = contract.target,
    /// The triple the graphs were made for (`cargo graph --target`).
    target: []const u8 = contract.target,
};

pub const Output = struct { text: []const u8, units: usize, refused: usize };

fn readShape(a: std.mem.Allocator, shape: []const u8, rel: []const u8) !?[]const u8 {
    const path = try std.fmt.allocPrint(a, "{s}/{s}", .{ std.mem.trimRight(u8, shape, "/"), rel });
    return std.fs.cwd().readFileAlloc(a, path, 64 << 20) catch |e| switch (e) {
        error.FileNotFound => null,
        else => e,
    };
}

pub fn generate(a: std.mem.Allocator, d: *Diag, in: Input) Error!Output {
    const rustc = switch (toolchain.judge(try readShape(a, in.shape, "rust-toolchain.toml"))) {
        .ok => |v| v,
        .bad => |m| return die(d, "{s}", .{m}),
    };
    const lock = (try readShape(a, in.shape, "Cargo.lock")) orelse return die(d, "{s}/Cargo.lock is missing: the unit graphs are made with --locked", .{in.shape});
    var record: ?git_archive.Record = null;
    if (try readShape(a, in.shape, contract.git_archives_file)) |text| record = try git_archive.parse(a, d, text);
    var overrides: ?buckgen.Overrides = null;
    if (in.overrides) |text| overrides = try buckgen.loadOverrides(a, d, in.overrides_label, text);

    var refused = std.StringArrayHashMap([]const u8).init(a);
    const b = try unitgen.build(a, d, .{
        .cargo_lock = lock,
        .root = in.shape,
        .graphs = in.graphs,
        .rustc = rustc,
        .target = in.target,
        .host = in.host,
        .rust_pins = in.pins,
        .extra_pins = try readShape(a, in.shape, contract.rust_pins_file),
        .manifests = &.{},
        .refused = &refused,
    });
    var dropped = std.StringHashMap(void).init(a);
    if (overrides) |o| dropped = try buckgen.droppedScripts(a, d, b.units, o);

    for (b.units.object.keys(), b.units.object.values()) |uid, u| {
        // a build script an override drops is never built, so it is not refused
        if (refused.contains(uid) or dropped.contains(uid)) continue;
        const why = (try buildRefusal(a, u, val.get(u, "profile").?)) orelse (try edgeRefusal(a, b.units, u, &dropped)) orelse continue;
        try refused.put(uid, why);
    }
    const sources = try sourcesOf(a, b.units, if (record) |*r| r else null, &refused);

    var members = val.newObject(a);
    for (b.graphs) |gr| {
        var rec = val.newObject(a);
        try val.put(&rec, "roots", try val.strList(a, gr.roots));
        try val.put(&rec, "units", try val.strList(a, gr.ids));
        const gop = try members.object.getOrPut(gr.scope);
        if (!gop.found_existing) gop.value_ptr.* = val.newObject(a);
        try val.put(gop.value_ptr, gr.verb, rec);
    }
    var ov_keys = std.ArrayList([]const u8).empty;
    var ov_vals = std.ArrayList(Value).empty;
    if (overrides) |o| {
        try ov_keys.appendSlice(a, o.keys());
        try ov_vals.appendSlice(a, o.values());
    }
    var refused_vals = std.ArrayList(Value).empty;
    for (refused.values()) |m| try refused_vals.append(a, val.str(m));

    var out = val.newObject(a);
    try val.put(&out, "schema", val.int(schema));
    try val.put(&out, "rustc", val.str(rustc));
    try val.put(&out, "host", val.str(in.host));
    try val.put(&out, "target", val.str(in.target));
    try val.put(&out, "toolchain", b.toolchain);
    try val.put(&out, "workspace", b.workspace);
    try val.put(&out, "packages", b.packages);
    try val.put(&out, "members", members);
    try val.put(&out, "units", b.units);
    try val.put(&out, "refused", try sortedObject(a, refused.keys(), refused_vals.items));
    try val.put(&out, "sources", sources);
    try val.put(&out, "overrides", try sortedObject(a, ov_keys.items, ov_vals.items));
    const text = try std.json.Stringify.valueAlloc(a, out, .{ .whitespace = .indent_2 });
    return .{ .text = try std.mem.concat(a, u8, &.{ text, "\n" }), .units = b.units.object.count(), .refused = refused.count() };
}

// ---- the command ---------------------------------------------------------------------------------------------------

/// The graphs of each directory of `paths`: one file `<member>.<verb>.json` per member and verb, read in the order of their names. Any
/// other file is refused, and so is a directory with none, and a member and verb that two directories both have a graph of.
fn readGraphs(ctx: *Ctx, d: *Diag, paths: []const []const u8) Error![]const unitgen.GraphIn {
    const a = ctx.a;
    var out = std.ArrayList(unitgen.GraphIn).empty;
    for (paths) |path| {
        var dir = ctx.dir.openDir(path, .{ .iterate = true }) catch |e| return die(d, "cannot open --graphs {s}: {s}", .{ path, @errorName(e) });
        defer dir.close();
        var names = std.ArrayList([]const u8).empty;
        var it = dir.iterate();
        while (try it.next()) |e| try names.append(a, try a.dupe(u8, e.name));
        std.mem.sort([]const u8, names.items, {}, lessStr);
        const before = out.items.len;
        for (names.items) |name| {
            const g = graphName(name) orelse return die(d, "{s}/{s} is not a unit graph: a graph is <member>.<verb>.json, the verb one of build, test, release", .{ path, name });
            for (out.items[0..before]) |o| if (eql(o.scope, g.member) and eql(o.verb, g.verb)) return die(d, "{s}/{s}: a second graph of {s} for {s}", .{ path, name, g.member, g.verb });
            const json = dir.readFileAlloc(a, name, 64 << 20) catch |e| return die(d, "cannot read {s}/{s}: {s}", .{ path, name, @errorName(e) });
            try out.append(a, .{ .scope = g.member, .verb = g.verb, .json = json });
        }
        if (out.items.len == before) return die(d, "--graphs {s} holds no unit graph", .{path});
    }
    return out.items;
}

const GraphName = struct { member: []const u8, verb: []const u8 };

/// `<member>.<verb>.json`: the member a package name (letters, digits, `-`, `_`), the verb one of `verbs`.
fn graphName(name: []const u8) ?GraphName {
    if (!std.mem.endsWith(u8, name, ".json")) return null;
    const stem = name[0 .. name.len - ".json".len];
    const dot = std.mem.indexOfScalar(u8, stem, '.') orelse return null;
    const member = stem[0..dot];
    const verb = stem[dot + 1 ..];
    if (member.len == 0) return null;
    for (member) |c| if (!std.ascii.isAlphanumeric(c) and c != '-' and c != '_') return null;
    for (verbs) |v| if (eql(v, verb)) return .{ .member = member, .verb = verb };
    return null;
}

/// The `members` of the workspace's Cargo.toml, as written, against the members the build file lists (`--member`): the same entries, in
/// any order, or a refusal naming both lists (docs/design/cargo-units.md, question 4).
fn checkMembers(a: std.mem.Allocator, d: *Diag, shape: []const u8, given: []const []const u8) Error!void {
    const text = (try readShape(a, shape, "Cargo.toml")) orelse return die(d, "{s}/Cargo.toml is missing: the members are compared with its [workspace] members", .{shape});
    const want = try sorted(a, try ws.memberPatterns(a, text));
    const have = try sorted(a, given);
    var same = want.len == have.len;
    if (same) for (want, have) |x, y| {
        if (!eql(x, y)) same = false;
    };
    if (!same) return die(d, "the members of the build file ({s}) are not the members of Cargo.toml's [workspace] ({s}): list the same entries in both", .{
        try std.mem.join(a, ", ", given), try std.mem.join(a, ", ", try ws.memberPatterns(a, text)),
    });
}

fn sorted(a: std.mem.Allocator, xs: []const []const u8) error{OutOfMemory}![]const []const u8 {
    const out = try a.dupe([]const u8, xs);
    std.mem.sort([]const u8, out, {}, lessStr);
    return out;
}

const Opts = struct {
    graphs: std.ArrayList([]const u8) = .empty,
    members: std.ArrayList([]const u8) = .empty,
    shape: ?[]const u8 = null,
    pins: ?[]const u8 = null,
    overrides: ?[]const u8 = null,
    out: ?[]const u8 = null,
    sources: ?[]const u8 = null,
    third_party: ?[]const u8 = null,
    work: ?[]const u8 = null,
    host: ?[]const u8 = null,
    target: ?[]const u8 = null,
};

/// `buildrules cargo units ...` (the arguments after `units`).
pub fn run(ctx: *Ctx, args: []const []const u8) u8 {
    var o = Opts{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        const list: ?*std.ArrayList([]const u8) = if (eql(arg, "--graphs")) &o.graphs else if (eql(arg, "--member")) &o.members else null;
        const slot: ?*?[]const u8 = if (eql(arg, "--shape")) &o.shape else if (eql(arg, "--pins")) &o.pins else if (eql(arg, "--overrides")) &o.overrides else if (eql(arg, "--out")) &o.out else if (eql(arg, "--sources")) &o.sources else if (eql(arg, "--third-party")) &o.third_party else if (eql(arg, "--work")) &o.work else if (eql(arg, "--host")) &o.host else if (eql(arg, "--target")) &o.target else null;
        if (list == null and slot == null) return ctx.usage("cargo units: unknown argument {s}\n{s}", .{ arg, cargo_cmd.usage_text });
        const v = ctxm.flagValue(args, &i) orelse return ctx.usage("cargo units: {s} needs a value", .{arg});
        if (slot) |s| s.* = v else list.?.append(ctx.a, v) catch return ctx.fail("cargo units: OutOfMemory", .{});
    }
    if (o.graphs.items.len == 0 or o.shape == null or o.pins == null or o.out == null) return ctx.usage("cargo units: --graphs, --shape, --pins and --out are required\n{s}", .{cargo_cmd.usage_text});
    if ((o.sources == null) != (o.work == null) or (o.third_party != null and o.sources == null)) return ctx.usage("cargo units: --sources and --work go together, and --third-party with them\n{s}", .{cargo_cmd.usage_text});
    return writeUnits(ctx, o) catch |e| ctx.fail("cargo units: {s}", .{@errorName(e)});
}

fn writeUnits(ctx: *Ctx, o: Opts) !u8 {
    const a = ctx.a;
    var d = Diag.init(a);
    var shape: []const u8 = ctx.dir.realpathAlloc(a, o.shape.?) catch |e| return ctx.fail("cargo units: cannot open --shape {s}: {s}", .{ o.shape.?, @errorName(e) });
    const pins = ctx.read(o.pins.?) catch |e| return ctx.fail("cargo units: cannot read --pins {s}: {s}", .{ o.pins.?, @errorName(e) });
    var overrides: ?[]const u8 = null;
    if (o.overrides) |p| overrides = ctx.read(p) catch |e| return ctx.fail("cargo units: cannot read --overrides {s}: {s}", .{ p, @errorName(e) });
    var graphs = readGraphs(ctx, &d, o.graphs.items) catch |e| return report(ctx, &d, e);
    // Laid out: the shape copied, with the sources cargo read, where the graphs' `root_token` is (cargo_graph.zig).
    if (o.sources) |src| {
        shape = cargo_graph.stage(ctx, &d, .{ .shape = shape, .third_party = o.third_party, .sources = src, .work = o.work.? }) catch |e| return report(ctx, &d, e);
        const moved = try a.alloc(unitgen.GraphIn, graphs.len);
        for (graphs, moved) |g, *m| m.* = .{ .scope = g.scope, .verb = g.verb, .json = try std.mem.replaceOwned(u8, a, g.json, cargo_graph.root_token, shape) };
        graphs = moved;
        if (o.overrides == null) overrides = try readShape(a, shape, contract.overrides_file);
    }
    if (o.members.items.len != 0) checkMembers(a, &d, shape, o.members.items) catch |e| return report(ctx, &d, e);
    const label = o.overrides orelse if (overrides != null) contract.overrides_file else "";
    const res = generate(a, &d, .{
        .shape = shape,
        .graphs = graphs,
        .pins = pins,
        .overrides = overrides,
        .overrides_label = label,
        .host = o.host orelse contract.target,
        .target = o.target orelse contract.target,
    }) catch |e| return report(ctx, &d, e);
    if (o.work) |w| try cargo_graph.clear(ctx, w);
    try ctx.write(o.out.?, res.text);
    ctx.say("wrote   {s}: {d} unit(s), {d} refused", .{ o.out.?, res.units, res.refused });
    return ctxm.exit_ok;
}

/// A refusal's messages printed (exit 1); any other error returned.
fn report(ctx: *Ctx, d: *Diag, e: anyerror) Error!u8 {
    if (e != error.Refused) return e;
    return reportAll(ctx, d);
}

/// Prints every message the generator collected and returns the failing exit code.
fn reportAll(ctx: *Ctx, d: *Diag) u8 {
    for (d.msgs.items) |m| ctx.err.print("buildrules: {s}\n", .{m}) catch {};
    if (d.lost > 0) ctx.err.print("buildrules: {s}\n", .{Diag.lost_text}) catch {};
    return ctxm.exit_fail;
}
