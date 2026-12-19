//! The part of ci/mojo_versions.bxl the unconfigured graph answers: at each Mojo version, the library of examples/mojo/versions/app and the
//! library it imports (util) are given that version's toolchain, unit and graph, app's closure names util's unit of that version, and the
//! registry package of examples/mojo/versions/reg unpacks that version's archive with that version's unit and natives. Read from
//!
//!   buildrules uquery 'set(//examples/mojo/versions/app:lib_ungated //examples/mojo/versions/util:lib_ungated
//!       //examples/mojo/versions/reg:lib_ungated //examples/mojo/versions/reg:prebuilt_nsshim)' STORE --cell buildrules --json
//!       --output-attribute '^(archive|closure_ids|deps|graph|mojo|natives|toolchain|unit_id)$'
//!
//! Each of these attributes is a `select` over the Mojo version of the target platform (rules/mojo/versions.bzl, `by_mojo`), so the value
//! on a platform is the branch of its setting (nodes.zig, `branch`). The messages are those of ci/mojo_versions.bzl for the same defect.
//!
//! What stays with the script, as it needs the configured graph and the analysis: the directory of each version's outputs, the name of
//! `:conda`, that the library app imports is configured for app's platform, the `mojo_at` cells, that each library analyses, the archive's
//! pin against the table, and the default outputs of the packages of ci/mojo_versions_golden.bzl (docs/bxl-replacements.md). The closure a
//! graph pins is held to the table when the package loads (rules/mojo/versions.bzl, `check_mojos`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const nodes = @import("nodes.zig");

pub const app = "//examples/mojo/versions/app";
pub const util = "//examples/mojo/versions/util";
pub const reg = "//examples/mojo/versions/reg";

/// A target platform of ci/mojo_versions.bzl (`CELLS`), the Mojo version it builds, and the setting its selects match (none for the platform
/// that asks for no version: it takes each select's `DEFAULT`).
pub const Cell = struct { platform: []const u8, version: []const u8, setting: ?[]const u8 };

pub const cells = [_]Cell{
    .{ .platform = "buildrules//platforms:linux_x86_64", .version = "1.0.0", .setting = null },
    .{ .platform = "buildrules//platforms:linux_x86_64_mojo_1_1_0", .version = "1.1.0", .setting = "buildrules//platforms:mojo_is_1_1_0" },
    .{ .platform = "buildrules//platforms:linux_x86_64_mojo_1_2_0", .version = "1.2.0", .setting = "buildrules//platforms:mojo_is_1_2_0" },
    .{ .platform = "buildrules//platforms:linux_x86_64_mojo_1_3_0", .version = "1.3.0", .setting = "buildrules//platforms:mojo_is_1_3_0" },
};

/// The line the check prints when all holds.
pub const ok_line = "ok: at each Mojo version, examples/mojo/versions/app and the package it imports are given that version's toolchain, unit and graph, and the registry package that version's archive, unit and natives (the unconfigured half of ci/mojo_versions.bxl)\n";

const Check = struct {
    a: Allocator,
    n: nodes.Nodes,
    out: nodes.Problems,

    fn add(c: *Check, comptime fmt: []const u8, args: anytype) Allocator.Error!void {
        try c.out.add(fmt, args);
    }

    /// The attributes of `pkg:name`, or null with the problem said.
    fn target(c: *Check, pkg: []const u8, name: []const u8) Allocator.Error!?nodes.Object {
        const label = try std.fmt.allocPrint(c.a, "buildrules{s}:{s}", .{ pkg, name });
        if (c.n.attrs(label)) |t| return t;
        try c.add("the query output has no {s}", .{label});
        return null;
    }

    /// The value of the attribute `attr` of `t` on the platform of `cell`, or null with the problem said.
    fn at(c: *Check, who: []const u8, t: nodes.Object, attr: []const u8, cell: Cell) Allocator.Error!?nodes.Value {
        if (t.get(attr)) |v| {
            if (try nodes.branch(c.a, v, cell.setting)) |b| return b;
            try c.add("{s}: `{s}` has no branch for Mojo {s} and no DEFAULT", .{ who, attr, cell.version });
            return null;
        }
        try c.add("{s}: has no attribute `{s}`", .{ who, attr });
        return null;
    }

    /// The string `attr` of `t` on the platform of `cell`, or null with the problem said.
    fn stringAt(c: *Check, who: []const u8, t: nodes.Object, attr: []const u8, cell: Cell) Allocator.Error!?[]const u8 {
        const v = try c.at(who, t, attr, cell) orelse return null;
        if (nodes.string(v)) |s| return s;
        try c.add("{s}: `{s}` for Mojo {s} is not a string", .{ who, attr, cell.version });
        return null;
    }

    /// The object `attr` of `t` on the platform of `cell`, or null with the problem said.
    fn objectAt(c: *Check, who: []const u8, t: nodes.Object, attr: []const u8, cell: Cell) Allocator.Error!?nodes.Object {
        const v = try c.at(who, t, attr, cell) orelse return null;
        if (v == .object) return v.object;
        try c.add("{s}: `{s}` for Mojo {s} is not a dict", .{ who, attr, cell.version });
        return null;
    }

    /// The unit graph `graph` of `t` on the platform of `cell` (a JSON text), or null with the problem said.
    fn graphAt(c: *Check, who: []const u8, t: nodes.Object, cell: Cell) Allocator.Error!?nodes.Object {
        const text = try c.stringAt(who, t, "graph", cell) orelse return null;
        if (try nodes.parseJson(c.a, text)) |g| {
            if (g == .object) return g.object;
        }
        try c.add("{s}: `graph` for Mojo {s} is not a JSON object", .{ who, cell.version });
        return null;
    }

    /// ci/mojo_versions.bzl `_unit_problems`: the library unit `t` is the unit of `package` for the version of `cell`, built with that
    /// version's toolchain. Returns its unit id.
    fn unit(c: *Check, who: []const u8, t: nodes.Object, package: []const u8, cell: Cell) Allocator.Error!?[]const u8 {
        const v = cell.version;
        if (try c.stringAt(who, t, "toolchain", cell)) |tc| {
            const name = nodes.targetName(tc);
            const want = try std.fmt.allocPrint(c.a, "mojo_{s}", .{try vname(c.a, v)});
            if (!std.mem.eql(u8, name, want)) try c.add("{s}: is built with {s}, not the toolchain of Mojo {s}", .{ who, name, v });
        }
        const uid = try c.stringAt(who, t, "unit_id", cell);
        if (uid) |id| {
            const tag = try std.fmt.allocPrint(c.a, "#mojo{s}/", .{v});
            const prefix = try std.fmt.allocPrint(c.a, "{s}@", .{package});
            if (!std.mem.startsWith(u8, id, prefix) or std.mem.indexOf(u8, id, tag) == null) try c.add("{s}: is the unit {s}, not the {s} unit for Mojo {s}", .{ who, id, package, v });
        }
        if (try c.graphAt(who, t, cell)) |g| {
            const mojo = nodes.text(g.get("mojo"));
            const tool_mojo = nodes.text(nodes.field(g.get("toolchain"), "mojo"));
            if (!std.mem.eql(u8, mojo, v)) try c.add("{s}: is given the graph for Mojo {s}, not {s}", .{ who, mojo, v });
            if (!std.mem.eql(u8, tool_mojo, v)) try c.add("{s}: is given a graph whose toolchain is Mojo {s}, not {s}", .{ who, if (tool_mojo.len == 0) "unknown" else tool_mojo, v });
        }
        if (try c.stringAt(who, t, "mojo", cell)) |m| {
            if (!std.mem.eql(u8, m, v)) try c.add("{s}: says Mojo {s}, not {s}", .{ who, m, v });
        }
        return uid;
    }

    /// ci/mojo_versions.bzl `_cell_problems`, the part read off the unconfigured graph: app's and util's units, the chain app -> util and
    /// app's closure.
    fn cellProblems(c: *Check) Allocator.Error!void {
        const lib = try c.target(app, "lib_ungated") orelse return;
        const util_lib = try c.target(util, "lib_ungated") orelse return;
        for (cells) |cell| {
            const who = try std.fmt.allocPrint(c.a, "{s} on {s}", .{ app, cell.platform });
            _ = try c.unit(try std.fmt.allocPrint(c.a, "{s}:lib_ungated", .{who}), lib, "versions_app", cell);
            // The chain: what app imports is util's library (that it is configured for app's platform stays with the script).
            const want_dep = "buildrules" ++ util ++ ":lib";
            const deps = try nodes.strings(c.a, lib.get("deps"));
            if (deps == null or deps.?.len != 1 or !std.mem.eql(u8, deps.?[0], want_dep)) {
                const shown = if (lib.get("deps")) |d| try nodes.show(c.a, d) else "nothing";
                try c.add("{s}: imports {s}, not util's :lib", .{ who, shown });
                continue;
            }
            const util_id = try c.unit(try std.fmt.allocPrint(c.a, "{s} on {s}:lib_ungated", .{ util, cell.platform }), util_lib, "versions_util", cell);
            if (try c.objectAt(who, lib, "closure_ids", cell)) |closure| {
                const named = nodes.string(closure.get("versions_util"));
                if (named == null or util_id == null or !std.mem.eql(u8, named.?, util_id.?))
                    try c.add("{s}: its closure names util as {s}, not as util's unit for Mojo {s}, {s}", .{ who, named orelse "nothing", cell.version, util_id orelse "unknown" });
            }
        }
    }

    /// ci/mojo_versions.bzl `_registry_problems`, the part read off the unconfigured graph: at each version the registry package unpacks an
    /// archive of its own, says the id of the prebuilt unit of that version's graph and its natives, and the library's closure names it.
    fn registryProblems(c: *Check) Allocator.Error!void {
        const prebuilt = try c.target(reg, "prebuilt_nsshim") orelse return;
        const lib = try c.target(reg, "lib_ungated") orelse return;
        var seen: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        for (cells) |cell| {
            const v = cell.version;
            const who = try std.fmt.allocPrint(c.a, "{s}:prebuilt_nsshim on {s}", .{ reg, cell.platform });
            const lib_who = try std.fmt.allocPrint(c.a, "{s} on {s}:lib_ungated", .{ reg, cell.platform });
            if (try c.stringAt(who, prebuilt, "archive", cell)) |archive| {
                const name = nodes.targetName(archive);
                const want = if (std.mem.eql(u8, v, "1.0.0")) "prebuilt_nsshim.conda" else try std.fmt.allocPrint(c.a, "prebuilt_nsshim.conda_mojo_{s}", .{try vname(c.a, v)});
                if (!std.mem.eql(u8, name, want)) try c.add("{s}: unpacks {s}, not {s}", .{ who, name, want });
                if (seen.get(name)) |earlier| try c.add("{s}: unpacks {s}, the archive of Mojo {s}", .{ who, name, earlier });
                try seen.put(c.a, name, v);
            }
            // The prebuilt unit of this version's graph, and the natives the units that link it take from its package.
            const g = try c.graphAt(lib_who, lib, cell) orelse continue;
            const units = g.get("units");
            var prebuilt_unit: ?nodes.Object = null;
            if (units != null and units.? == .array) {
                for (units.?.array.items) |u| {
                    if (std.mem.eql(u8, nodes.text(nodes.field(u, "kind")), "prebuilt")) {
                        prebuilt_unit = u.object;
                        break;
                    }
                }
            }
            const pu = prebuilt_unit orelse {
                try c.add("{s}: the graph for Mojo {s} has no prebuilt unit", .{ lib_who, v });
                continue;
            };
            const id = nodes.text(pu.get("id"));
            if (try c.stringAt(who, prebuilt, "unit_id", cell)) |uid| {
                if (!std.mem.eql(u8, uid, id)) try c.add("{s}: says it is {s}, not {s}", .{ who, uid, id });
            }
            if (try c.objectAt(who, prebuilt, "natives", cell)) |got| {
                var want: nodes.Object = .init(c.a);
                const package = nodes.text(pu.get("package"));
                for (units.?.array.items) |u| {
                    if (u != .object) continue;
                    const natives = u.object.get("natives") orelse continue;
                    if (natives != .array) continue;
                    for (natives.array.items) |nat| {
                        if (!std.mem.eql(u8, nodes.text(nodes.field(nat, "package")), package)) continue;
                        try want.put(nodes.text(nodes.field(nat, "soname")), .{ .string = nodes.text(nodes.field(nat, "sha256")) });
                    }
                }
                if (!sameStrings(got, want)) try c.add("{s}: takes the natives {s} out of the archive, not {s}", .{ who, try nodes.show(c.a, .{ .object = got }), try nodes.show(c.a, .{ .object = want }) });
            }
            if (try c.objectAt(lib_who, lib, "closure_ids", cell)) |closure| {
                const named = nodes.string(closure.get("nsshim"));
                if (named == null or !std.mem.eql(u8, named.?, id)) try c.add("{s}: its closure names nsshim as {s}, not {s}", .{ lib_who, named orelse "nothing", id });
            }
        }
    }
};

/// A version as a name has it: `1.2.0` is `1_2_0` (rules/mojo/version_names.bzl, `mojo_vname`).
fn vname(a: Allocator, version: []const u8) Allocator.Error![]const u8 {
    return std.mem.replaceOwned(u8, a, version, ".", "_");
}

/// Whether two dicts of strings hold the same keys with the same values.
fn sameStrings(x: nodes.Object, y: nodes.Object) bool {
    if (x.count() != y.count()) return false;
    var it = x.iterator();
    while (it.next()) |e| {
        const other = nodes.string(y.get(e.key_ptr.*)) orelse return false;
        const mine = nodes.string(e.value_ptr.*) orelse return false;
        if (!std.mem.eql(u8, mine, other)) return false;
    }
    return true;
}

/// Every way the graph of `n` does not build the packages of examples/mojo/versions at each version as that version's: empty when all holds.
pub fn problems(a: Allocator, n: nodes.Nodes) Allocator.Error![]const []const u8 {
    var c = Check{ .a = a, .n = n, .out = .{ .a = a } };
    try c.cellProblems();
    try c.registryProblems();
    return c.out.items();
}
