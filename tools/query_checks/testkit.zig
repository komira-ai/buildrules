//! What the test files share: query outputs written as `buildrules uquery --json --output-attribute` prints them for this repository's
//! targets (a select as a selector object, the `graph` of a Mojo unit as a string holding a selector whose branches are JSON texts), with a
//! handle on each value so a case changes one branch; a run of the program on files in a temporary directory; and the sweep that fails each
//! allocation of a run in turn.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Object = std.json.ObjectMap;
const cli = @import("cli.zig");

pub const versions = [_][]const u8{ "1.0.0", "1.1.0", "1.2.0", "1.3.0" };

/// The setting a platform that asks for Mojo `v` matches (rules/mojo/version_names.bzl).
pub fn setting(a: Allocator, v: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "buildrules//platforms:mojo_is_{s}", .{try vname(a, v)});
}

pub fn vname(a: Allocator, v: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, a, v, ".", "_");
}

pub fn str(s: []const u8) Value {
    return .{ .string = s };
}

pub fn list(a: Allocator, items: []const Value) !Value {
    var arr = std.json.Array.init(a);
    try arr.appendSlice(items);
    return .{ .array = arr };
}

pub fn obj(a: Allocator, members: []const struct { []const u8, Value }) !Value {
    var o = Object.init(a);
    for (members) |m| try o.put(m[0], m[1]);
    return .{ .object = o };
}

/// A select over the four versions as rules/mojo/versions.bzl `by_mojo` makes it: `DEFAULT` and 1.0.0's setting take the first value.
pub fn selectOf(a: Allocator, values: [4]Value) !Value {
    var entries = Object.init(a);
    try entries.put("DEFAULT", values[0]);
    for (versions, values) |v, x| try entries.put(try setting(a, v), x);
    return obj(a, &.{ .{ "__type", str("selector") }, .{ "entries", .{ .object = entries } } });
}

/// A select whose value at version `v` is `f(v)`.
pub fn byVersion(a: Allocator, comptime f: anytype, ctx: anytype) !Value {
    var values: [4]Value = undefined;
    for (versions, &values) |v, *x| x.* = try f(a, ctx, v);
    return selectOf(a, values);
}

/// The value of the select `v` for version `ver`: a pointer into it, so a case can change the branch.
pub fn branchOf(a: Allocator, v: *Value, ver: []const u8) !*Value {
    return v.object.getPtr("entries").?.object.getPtr(if (std.mem.eql(u8, ver, "1.0.0")) "DEFAULT" else try setting(a, ver)).?;
}

/// A query output being written: the targets and their attributes, and the unit graphs of the targets that have one, by version, turned
/// into their `graph` attribute when the text is made.
pub const Output = struct {
    a: Allocator,
    targets: Object,
    graphs: std.StringArrayHashMapUnmanaged([4]Value) = .empty,

    pub fn init(a: Allocator) Output {
        return .{ .a = a, .targets = Object.init(a) };
    }

    pub fn attrs(o: *Output, label: []const u8) *Object {
        return &o.targets.getPtr(label).?.object;
    }

    pub fn attr(o: *Output, label: []const u8, name: []const u8) *Value {
        return o.attrs(label).getPtr(name).?;
    }

    /// The graph of `label` at version `v`.
    pub fn graph(o: *Output, label: []const u8, v: []const u8) *Object {
        const k = for (versions, 0..) |x, i| {
            if (std.mem.eql(u8, x, v)) break i;
        } else unreachable;
        return &o.graphs.getPtr(label).?[k].object;
    }

    pub fn text(o: *Output) ![]const u8 {
        const a = o.a;
        var it = o.graphs.iterator();
        while (it.next()) |e| {
            var texts: [4]Value = undefined;
            for (e.value_ptr.*, &texts) |g, *t| t.* = str(try std.json.Stringify.valueAlloc(a, g, .{}));
            const sel = try selectOf(a, texts);
            try o.attrs(e.key_ptr.*).put("graph", str(try std.json.Stringify.valueAlloc(a, sel, .{})));
        }
        return std.json.Stringify.valueAlloc(a, Value{ .object = o.targets }, .{ .whitespace = .indent_2 });
    }
};

/// The two targets of ci/blackbox_candidate as the graph of the state with `sha256`, `size` and `url` chosen has them.
pub fn blackbox(a: Allocator, sha256: []const u8, size: []const u8, url: []const u8) !Output {
    var o = Output.init(a);
    try o.targets.put("buildrules//ci/blackbox_candidate:released_package", try obj(a, &.{
        .{ "pins", try list(a, &.{str(try std.fmt.allocPrint(a, "{s}:{s}", .{ sha256, size }))}) },
    }));
    try o.targets.put("buildrules//ci/blackbox_candidate:released_package.package0", try obj(a, &.{
        .{ "url", str(url) },
    }));
    return o;
}

pub const absent_sha = "ad6f920216588ed6f4cc58c9c684d77683a18c7f669ae2cf7d0dd79d6018f2f7";
pub const absent_url = "https://github.com/komira-ai/buildrules/releases/download/v0.0.85/buildrules_0.0.85_amd64.deb";
pub const given_sha = "fa0da6e10aa6ffc0a9424942c909d8eb0d3d28aa60d5971e29710a5aa7f7a7d1";
pub const given_url = "https://github.com/komira-ai/buildrules/releases/download/v0.0.86/buildrules_0.0.86_amd64.deb";

pub fn blackboxAbsent(a: Allocator) !Output {
    return blackbox(a, absent_sha, "995196", absent_url);
}

pub fn blackboxGiven(a: Allocator) !Output {
    return blackbox(a, given_sha, "995192", given_url);
}

pub const app = "buildrules//examples/mojo/versions/app:lib_ungated";
pub const util = "buildrules//examples/mojo/versions/util:lib_ungated";
pub const reg_lib = "buildrules//examples/mojo/versions/reg:lib_ungated";
pub const prebuilt = "buildrules//examples/mojo/versions/reg:prebuilt_nsshim";

fn fmtV(a: Allocator, comptime fmt: []const u8, v: []const u8) !Value {
    return str(try std.fmt.allocPrint(a, fmt, .{v}));
}

fn fmtVname(a: Allocator, comptime fmt: []const u8, v: []const u8) !Value {
    return str(try std.fmt.allocPrint(a, fmt, .{try vname(a, v)}));
}

/// The id of the registry's prebuilt unit at `v`: 1.2.0's graph names version 0.2.0 of the package, as the fixture's table does.
fn nsshimId(a: Allocator, v: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a, "example/nsshim@{s}#mojo{s}/lib", .{ if (std.mem.eql(u8, v, "1.2.0")) "0.2.0" else "0.1.0", v });
}

fn nativeSha(v: []const u8) []const u8 {
    for (versions, [_][]const u8{ "50909f5da9e22fd69a84215328b774559eccf03c5239543ca6be022ae4948655", "7b07e34cd389f11fae525977dc11d5c1f0ab45dfaf43b59fc47b958846e8f1f6", "2bd03cdb1a8fdc1ac277d681dc530319b143fd61fe223d04be95b01cd97b21dd", "b8e51a1605e0f6196849554ca24fa1aec50c98f6f0e400656fd2183d5927be60" }) |x, sha| {
        if (std.mem.eql(u8, x, v)) return sha;
    }
    unreachable;
}

const Unit = struct { package: []const u8 };

fn toolchainAt(a: Allocator, _: void, v: []const u8) !Value {
    return fmtVname(a, "toolchains//:mojo_{s}", v);
}

fn mojoAt(_: Allocator, _: void, v: []const u8) !Value {
    return str(v);
}

fn unitIdAt(a: Allocator, u: Unit, v: []const u8) !Value {
    return str(try std.fmt.allocPrint(a, "{s}@0.1.0#mojo{s}/lib", .{ u.package, v }));
}

fn appClosureAt(a: Allocator, _: void, v: []const u8) !Value {
    return obj(a, &.{.{ "versions_util", try unitIdAt(a, .{ .package = "versions_util" }, v) }});
}

fn emptyAt(a: Allocator, _: void, _: []const u8) !Value {
    return obj(a, &.{});
}

fn regClosureAt(a: Allocator, _: void, v: []const u8) !Value {
    return obj(a, &.{.{ "nsshim", str(try nsshimId(a, v)) }});
}

fn archiveAt(a: Allocator, _: void, v: []const u8) !Value {
    if (std.mem.eql(u8, v, "1.0.0")) return str("buildrules//examples/mojo/versions/reg:prebuilt_nsshim.conda");
    return fmtVname(a, "buildrules//examples/mojo/versions/reg:prebuilt_nsshim.conda_mojo_{s}", v);
}

fn nsshimIdAt(a: Allocator, _: void, v: []const u8) !Value {
    return str(try nsshimId(a, v));
}

fn nativesAt(a: Allocator, _: void, v: []const u8) !Value {
    return obj(a, &.{.{ "libnsshim.a", str(nativeSha(v)) }});
}

/// The graph slice of a unit of `package` at `v`.
fn unitGraph(a: Allocator, v: []const u8) !Value {
    return obj(a, &.{
        .{ "mojo", str(v) },
        .{ "toolchain", try obj(a, &.{ .{ "closure_sha256", str("fd654c4192487587d8f8d9402d060e45e218b79da7b8964503a703710e49b15d") }, .{ "mojo", str(v) } }) },
    });
}

/// The registry library's graph at `v`: the prebuilt unit, and the library that links its native.
fn regGraph(a: Allocator, v: []const u8) !Value {
    var g = try unitGraph(a, v);
    try g.object.put("units", try list(a, &.{
        try obj(a, &.{ .{ "id", str(try nsshimId(a, v)) }, .{ "kind", str("prebuilt") }, .{ "package", str("example/nsshim") } }),
        try obj(a, &.{
            .{ "id", try fmtV(a, "example/versions_reg@0.1.0#mojo{s}/lib", v) },
            .{ "kind", str("lib") },
            .{ "natives", try list(a, &.{try obj(a, &.{ .{ "package", str("example/nsshim") }, .{ "sha256", str(nativeSha(v)) }, .{ "soname", str("libnsshim.a") } })}) },
        }),
    }));
    return g;
}

fn unitTarget(a: Allocator, package: []const u8, deps: []const Value, closure: Value) !Value {
    return obj(a, &.{
        .{ "closure_ids", closure },
        .{ "deps", try list(a, deps) },
        .{ "mojo", try byVersion(a, mojoAt, {}) },
        .{ "toolchain", try byVersion(a, toolchainAt, {}) },
        .{ "unit_id", try byVersion(a, unitIdAt, Unit{ .package = package }) },
    });
}

/// The four targets of examples/mojo/versions the Mojo check reads, as this repository's graph has them.
pub fn mojo(a: Allocator) !Output {
    var o = Output.init(a);
    try o.targets.put(app, try unitTarget(a, "versions_app", &.{str("buildrules//examples/mojo/versions/util:lib")}, try byVersion(a, appClosureAt, {})));
    try o.targets.put(util, try unitTarget(a, "versions_util", &.{}, try byVersion(a, emptyAt, {})));
    try o.targets.put(reg_lib, try obj(a, &.{.{ "closure_ids", try byVersion(a, regClosureAt, {}) }}));
    try o.targets.put(prebuilt, try obj(a, &.{
        .{ "archive", try byVersion(a, archiveAt, {}) },
        .{ "natives", try byVersion(a, nativesAt, {}) },
        .{ "unit_id", try byVersion(a, nsshimIdAt, {}) },
    }));
    for ([_][]const u8{ app, util }) |label| {
        var gs: [4]Value = undefined;
        for (versions, &gs) |v, *g| g.* = try unitGraph(a, v);
        try o.graphs.put(a, label, gs);
    }
    var gs: [4]Value = undefined;
    for (versions, &gs) |v, *g| g.* = try regGraph(a, v);
    try o.graphs.put(a, reg_lib, gs);
    return o;
}

/// A temporary directory with files, and runs of the program in it.
pub const Case = struct {
    tmp: std.testing.TmpDir,
    arena: std.heap.ArenaAllocator,

    pub fn init() Case {
        return .{ .tmp = std.testing.tmpDir(.{}), .arena = std.heap.ArenaAllocator.init(std.testing.allocator) };
    }

    pub fn deinit(c: *Case) void {
        c.arena.deinit();
        c.tmp.cleanup();
    }

    pub fn put(c: *Case, path: []const u8, bytes: []const u8) !void {
        try c.tmp.dir.writeFile(.{ .sub_path = path, .data = bytes });
    }

    /// Runs the program with `args`, its allocations from `alloc`.
    pub fn runWith(c: *Case, alloc: Allocator, args: []const []const u8) Run {
        const a = c.arena.allocator();
        const out = a.create(std.Io.Writer.Allocating) catch unreachable;
        out.* = .init(a);
        const err = a.create(std.Io.Writer.Allocating) catch unreachable;
        err.* = .init(a);
        const status = cli.run(.{ .a = alloc, .cwd = c.tmp.dir, .out = &out.writer, .err = &err.writer }, args);
        return .{ .status = status, .out = out.written(), .err = err.written() };
    }

    pub fn run(c: *Case, args: []const []const u8) Run {
        return c.runWith(c.arena.allocator(), args);
    }

    /// Runs the program with streams that take nothing: every write fails.
    pub fn runMute(c: *Case, args: []const []const u8) u8 {
        var none: [0]u8 = .{};
        var out = std.Io.Writer.fixed(&none);
        var err = std.Io.Writer.fixed(&none);
        return cli.run(.{ .a = c.arena.allocator(), .cwd = c.tmp.dir, .out = &out, .err = &err }, args);
    }
};

pub const Run = struct { status: u8, out: []const u8, err: []const u8 };

/// The coverage runner's step between tests (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`), after each run: a block that runs
/// once in each of the hundreds of runs of a sweep must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}

/// Calls `f(ctx, alloc)` with each allocation failing in turn, from the first to the last; every call in which one failed must return
/// `error.OutOfMemory`, and the call in which none did must succeed.
pub fn sweepLib(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator) anyerror!void) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = index, .resize_fail_index = 0 });
        const result = f(ctx, failing.allocator());
        betweenRuns();
        if (!failing.has_induced_failure) return result;
        result catch |e| {
            if (e == error.OutOfMemory) continue;
            return e;
        };
        return error.SucceededDespiteFailedAllocation;
    }
}

/// Runs the program with each allocation failing in turn, from the first to the last; every run in which one failed must end with status
/// 1. Returns the run in which none did.
pub fn sweep(c: *Case, args: []const []const u8) !Run {
    var index: usize = 0;
    while (true) : (index += 1) {
        var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = index, .resize_fail_index = 0 });
        const r = c.runWith(failing.allocator(), args);
        betweenRuns();
        if (!failing.has_induced_failure) return r;
        if (r.status != cli.exit_fail) {
            std.debug.print("with allocation {d} failing the run ended with status {d}, not 1\n", .{ index, r.status });
            return error.RunSucceededDespiteFailedAllocation;
        }
    }
}
