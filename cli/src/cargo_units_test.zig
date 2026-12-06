//! `buildrules cargo units` (cargo_units.zig): cargo's unit graphs in a directory to `units.json`. For the fixture workspace the units,
//! the members' roots and the policy rows are the committed table's; every refusal lands in `refused` under the unit's id while the
//! other units are written; what cannot be read stops the run with the path.

const std = @import("std");
const cargo_graph = @import("cargo_graph.zig");
const cargo_units = @import("cargo_units.zig");
const git_archive = @import("git_archive.zig");
const kit = @import("testkit.zig");
const oom = @import("autopin_oom_test.zig");
const unitgen = @import("unitgen.zig");
const val = @import("val.zig");
const Diag = @import("diag.zig").Diag;
const Value = val.Value;
const t = std.testing;

const fx = struct {
    const root_cargo = @embedFile("fixture/root.Cargo.toml");
    const cargo_lock = @embedFile("fixture/Cargo.lock");
    const hello_cargo = @embedFile("fixture/hello.Cargo.toml");
    const toolchain = @embedFile("fixture/rust-toolchain.toml");
    const table = @embedFile("fixture/buildrules.lock.bzl");
    const graph_build = @embedFile("fixture/hello.build.graph.json");
    const graph_test = @embedFile("fixture/hello.test.graph.json");
    const graph_release = @embedFile("fixture/hello.release.graph.json");
    const pins = @embedFile("fixture/rules_rust_pins.bzl.fixture");
};

const Env = struct {
    ar: std.heap.ArenaAllocator,
    fn init() Env {
        return .{ .ar = std.heap.ArenaAllocator.init(t.allocator) };
    }
    fn deinit(e: *Env) void {
        e.ar.deinit();
    }
    fn a(e: *Env) std.mem.Allocator {
        return e.ar.allocator();
    }
};

fn parse(a: std.mem.Allocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, text, .{});
}

// ---- the fixture: the committed table's units --------------------------------------------------------------------

const Paths = struct { graphs: []const u8, shape: []const u8, pins: []const u8 };

/// The fixture workspace in the harness: `shape/` (what cargo ran in), `graphs/` (cargo's graphs of it, with the shape's path where cargo
/// wrote its own) and the pins file. Absolute paths: the graphs name the shape by its path.
fn fixture(h: *kit.Harness) !Paths {
    try h.put("shape/Cargo.toml", fx.root_cargo);
    try h.put("shape/Cargo.lock", fx.cargo_lock);
    try h.put("shape/crates/hello/Cargo.toml", fx.hello_cargo);
    try h.put("shape/rust-toolchain.toml", fx.toolchain);
    try h.put("pins.bzl", fx.pins);
    const root = try h.tmp.dir.realpathAlloc(h.a(), ".");
    const shape = try std.fmt.allocPrint(h.a(), "{s}/shape", .{root});
    const graphs = [_][2][]const u8{ .{ "build", fx.graph_build }, .{ "test", fx.graph_test }, .{ "release", fx.graph_release } };
    for (graphs) |g| {
        try h.put(try std.fmt.allocPrint(h.a(), "graphs/hello.{s}.json", .{g[0]}), try std.mem.replaceOwned(u8, h.a(), g[1], "@ROOT@", shape));
    }
    return .{ .graphs = try std.fmt.allocPrint(h.a(), "{s}/graphs", .{root}), .shape = shape, .pins = try std.fmt.allocPrint(h.a(), "{s}/pins.bzl", .{root}) };
}

test "units: for cli/src/fixture the unit ids and bodies, each member's roots and the policy rows equal the committed table's" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const p = try fixture(h);
    const r = h.run(&.{ "cargo", "units", "--graphs", p.graphs, "--shape", p.shape, "--pins", p.pins, "--out", "units.json" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings("wrote   units.json: 3 unit(s), 0 refused\n", r.out);
    const a = h.a();
    const text = h.read("units.json");
    const got = try parse(a, text);

    // The units: the same ids in the same order, each body equal to the table's, field by field and in the table's order of fields.
    const want_units = (try val.readNamed(a, fx.table, "UNITS")).?;
    const got_units = val.get(got, "units").?;
    try t.expectEqual(want_units.object.count(), got_units.object.count());
    for (want_units.object.keys(), got_units.object.keys(), want_units.object.values(), got_units.object.values()) |wk, gk, wb, gb| {
        try t.expectEqualStrings(wk, gk);
        try t.expect(val.eql(wb, gb));
        for (wb.object.keys(), gb.object.keys()) |wf, gf| try t.expectEqualStrings(wf, gf);
        // the id is the content address of the body as units.json carries it
        try t.expectEqualStrings(gk[std.mem.indexOfScalar(u8, gk, ':').? + 1 ..], try val.contentId(a, gb, 10));
    }

    // Each member and verb: the table's roots, and the units of the graph (here one per graph, the root itself).
    const want_members = (try val.readNamed(a, fx.table, "MEMBERS")).?;
    const got_members = val.get(got, "members").?;
    try t.expectEqual(want_members.object.count(), got_members.object.count());
    for (want_members.object.keys(), want_members.object.values()) |m, verbs| {
        const gm = val.get(got_members, m).?;
        try t.expectEqual(verbs.object.count(), gm.object.count());
        for (verbs.object.keys(), verbs.object.values()) |verb, rec| {
            const g = val.get(gm, verb).?;
            try t.expect(val.eql(val.get(rec, "roots").?, val.get(g, "roots").?));
            try t.expectEqual(val.get(rec, "units").?.integer, @as(i64, @intCast(val.get(g, "units").?.array.items.len)));
            try t.expect(val.eql(val.get(g, "roots").?, val.get(g, "units").?));
        }
    }

    // The rows the rules read beside the units, and the file's own fields.
    try t.expect(val.eql((try val.readNamed(a, fx.table, "PACKAGES")).?, val.get(got, "packages").?));
    try t.expect(val.eql((try val.readNamed(a, fx.table, "WORKSPACE")).?, val.get(got, "workspace").?));
    try t.expect(val.eql((try val.readNamed(a, fx.table, "TOOLCHAIN")).?, val.get(got, "toolchain").?));
    try t.expectEqualStrings((try val.readNamed(a, fx.table, "RUSTC")).?.string, val.getStr(got, "rustc").?);
    try t.expectEqualStrings((try val.readNamed(a, fx.table, "TARGET")).?.string, val.getStr(got, "target").?);
    try t.expectEqualStrings("x86_64-unknown-linux-gnu", val.getStr(got, "host").?);
    try t.expectEqual(@as(i64, 1), val.get(got, "schema").?.integer);
    for ([_][]const u8{ "refused", "sources", "overrides" }) |k| try t.expectEqual(@as(usize, 0), val.get(got, k).?.object.count());
    const keys = [_][]const u8{ "schema", "rustc", "host", "target", "toolchain", "workspace", "packages", "members", "units", "refused", "sources", "overrides" };
    for (keys, got.object.keys()) |want, have| try t.expectEqualStrings(want, have);

    // No path of this machine is in it, and a second run writes the same bytes.
    try t.expect(std.mem.indexOf(u8, text, p.shape) == null);
    const r2 = h.run(&.{ "cargo", "units", "--graphs", p.graphs, "--shape", p.shape, "--pins", p.pins, "--out", "again.json" });
    try t.expectEqual(@as(u8, 0), r2.code);
    try t.expectEqualStrings(text, h.read("again.json"));
}

// ---- a workspace with a registry crate: the refusals --------------------------------------------------------------

const lock_with_itoa =
    "version = 4\n\n[[package]]\nname = \"app\"\nversion = \"0.1.0\"\ndependencies = [\n \"itoa\",\n]\n\n" ++
    "[[package]]\nname = \"itoa\"\nversion = \"1.0.15\"\nsource = \"registry+https://github.com/rust-lang/crates.io-index\"\n" ++
    "checksum = \"4a5f13b858c8d314ee3e8f639011f7ccefe71f97f96e50151fb991f267928e2c\"\n";

const lock_with_itoa_elsewhere =
    "version = 4\n\n[[package]]\nname = \"app\"\nversion = \"0.1.0\"\n\n" ++
    "[[package]]\nname = \"itoa\"\nversion = \"1.0.15\"\nsource = \"registry+https://example.invalid/index\"\n" ++
    "checksum = \"4a5f13b858c8d314ee3e8f639011f7ccefe71f97f96e50151fb991f267928e2c\"\n";

const profile_dev =
    "{\"name\":\"dev\",\"opt_level\":\"0\",\"lto\":\"false\",\"codegen_backend\":null,\"codegen_units\":null,\"debuginfo\":2," ++
    "\"split_debuginfo\":null,\"debug_assertions\":true,\"overflow_checks\":true,\"rpath\":false,\"incremental\":false," ++
    "\"panic\":\"unwind\",\"strip\":{\"deferred\":\"None\"}}";

const registry_dir = "cargo/registry/src/index.crates.io-1949cf8c6b5b557f/itoa-1.0.15";

/// A workspace on disk: member `app` (a library) that depends on the registry crate `itoa`.
const Ws = struct {
    tmp: std.testing.TmpDir,
    root: []const u8,

    fn create(e: *Env, lock: []const u8) !Ws {
        var tmp = std.testing.tmpDir(.{});
        try tmp.dir.makePath("crates/app/src");
        try tmp.dir.makePath(registry_dir ++ "/src");
        try tmp.dir.writeFile(.{ .sub_path = "Cargo.toml", .data = "[workspace]\nmembers = [\"crates/app\"]\n" });
        try tmp.dir.writeFile(.{ .sub_path = "Cargo.lock", .data = lock });
        try tmp.dir.writeFile(.{ .sub_path = "crates/app/Cargo.toml", .data = "[package]\nname = \"app\"\nversion = \"0.1.0\"\nedition = \"2021\"\n" });
        try tmp.dir.writeFile(.{ .sub_path = "rust-toolchain.toml", .data = "[toolchain]\nchannel = \"1.95.0\"\n" });
        try tmp.dir.writeFile(.{ .sub_path = registry_dir ++ "/Cargo.toml", .data = "[package]\nname = \"itoa\"\nversion = \"1.0.15\"\n" });
        return .{ .tmp = tmp, .root = try tmp.dir.realpathAlloc(e.a(), ".") };
    }

    /// The unit of `itoa` (a library unless `ctypes` says otherwise).
    fn itoa(w: Ws, e: *Env, o: struct { profile: []const u8 = profile_dev, ctypes: []const u8 = "[\"lib\"]", features: []const u8 = "[]" }) ![]const u8 {
        return std.fmt.allocPrint(e.a(), "{{\"pkg_id\":\"registry+https://github.com/rust-lang/crates.io-index#itoa@1.0.15\",\"target\":{{\"kind\":[\"lib\"],\"crate_types\":{s},\"name\":\"itoa\"," ++
            "\"src_path\":\"{s}/" ++ registry_dir ++ "/src/lib.rs\",\"edition\":\"2018\",\"doctest\":true,\"test\":true}},\"profile\":{s},\"platform\":\"x86_64-unknown-linux-gnu\"," ++
            "\"mode\":\"build\",\"features\":{s},\"dependencies\":[]}}", .{ o.ctypes, w.root, o.profile, o.features });
    }

    /// The unit of `app`, with the dependency edges `deps` (cargo's form: index, extern_crate_name, public, noprelude).
    fn app(w: Ws, e: *Env, deps: []const u8, profile: []const u8) ![]const u8 {
        return std.fmt.allocPrint(e.a(), "{{\"pkg_id\":\"path+file://{s}/crates/app#0.1.0\",\"target\":{{\"kind\":[\"lib\"],\"crate_types\":[\"lib\"],\"name\":\"app\"," ++
            "\"src_path\":\"{s}/crates/app/src/lib.rs\",\"edition\":\"2021\",\"doctest\":true,\"test\":true}},\"profile\":{s},\"platform\":\"x86_64-unknown-linux-gnu\"," ++
            "\"mode\":\"build\",\"features\":[],\"dependencies\":{s}}}", .{ w.root, w.root, profile, deps });
    }

    fn graph(e: *Env, units: []const []const u8, root: usize) ![]const u8 {
        return std.fmt.allocPrint(e.a(), "{{\"version\":1,\"units\":[{s}],\"roots\":[{d}]}}", .{ try std.mem.join(e.a(), ",", units), root });
    }

    /// app over itoa: the graph cargo writes for `app`, with itoa's unit and app's edge as given.
    fn appOverItoa(w: Ws, e: *Env, itoa_unit: []const u8, edge: []const u8) ![]const u8 {
        return graph(e, &.{ itoa_unit, try w.app(e, try std.fmt.allocPrint(e.a(), "[{s}]", .{edge}), profile_dev) }, 1);
    }

    fn input(w: Ws, graphs: []const unitgen.GraphIn, overrides: ?[]const u8) cargo_units.Input {
        return .{ .shape = w.root, .graphs = graphs, .pins = fx.pins, .overrides = overrides, .overrides_label = "o.json" };
    }
};

const edge_itoa = "{\"index\":0,\"extern_crate_name\":\"itoa\",\"public\":false,\"noprelude\":false}";

/// units.json for the graph `json` of `app`, parsed.
fn generated(e: *Env, w: Ws, json: []const u8) !Value {
    var d = Diag.init(e.a());
    const gs = [_]unitgen.GraphIn{.{ .scope = "app", .verb = "build", .json = json }};
    const out = try cargo_units.generate(e.a(), &d, w.input(&gs, null));
    return parse(e.a(), out.text);
}

/// The id of the unit of `crate` (the only one) in units.json.
fn uidOf(got: Value, crate: []const u8) []const u8 {
    for (val.get(got, "units").?.object.keys(), val.get(got, "units").?.object.values()) |k, u| {
        if (std.mem.eql(u8, val.getStr(u, "crate").?, crate)) return k;
    }
    unreachable;
}

/// `refused` is exactly the unit of `crate`, with exactly `msg`; and both units are still written.
fn refusedExactly(got: Value, crate: []const u8, msg: []const u8) !void {
    const refused = val.get(got, "refused").?;
    try t.expectEqual(@as(usize, 1), refused.object.count());
    try t.expectEqualStrings(uidOf(got, crate), refused.object.keys()[0]);
    try t.expectEqualStrings(msg, refused.object.values()[0].string);
    try t.expectEqual(@as(usize, 2), val.get(got, "units").?.object.count());
}

test "refused: incremental compilation, a public edge and an alternate registry land in refused under the unit's id; the other unit is written" {
    var e = Env.init();
    defer e.deinit();
    var w = try Ws.create(&e, lock_with_itoa);
    defer w.tmp.cleanup();
    const incremental = try std.mem.replaceOwned(u8, e.a(), profile_dev, "\"incremental\":false", "\"incremental\":true");
    try refusedExactly(try generated(&e, w, try w.appOverItoa(&e, try w.itoa(&e, .{ .profile = incremental }), edge_itoa)), "itoa",
        "the `dev` profile has incremental compilation on, which a hermetic build cannot use: set `incremental = false` under [profile.dev] in the root Cargo.toml (`buildrules init` writes it for dev)");
    const public = try std.mem.replaceOwned(u8, e.a(), edge_itoa, "\"public\":false", "\"public\":true");
    try refusedExactly(try generated(&e, w, try w.appOverItoa(&e, try w.itoa(&e, .{}), public)), "app", "a public/noprelude dependency edge (unstable features, refused in v0)");
    const noprelude = try std.mem.replaceOwned(u8, e.a(), edge_itoa, "\"noprelude\":false", "\"noprelude\":true");
    try refusedExactly(try generated(&e, w, try w.appOverItoa(&e, try w.itoa(&e, .{}), noprelude)), "app", "a public/noprelude dependency edge (unstable features, refused in v0)");
    // the control: the same graph with none of them refuses nothing
    const ok = try generated(&e, w, try w.appOverItoa(&e, try w.itoa(&e, .{}), edge_itoa));
    try t.expectEqual(@as(usize, 0), val.get(ok, "refused").?.object.count());

    var w2 = try Ws.create(&e, lock_with_itoa_elsewhere);
    defer w2.tmp.cleanup();
    try refusedExactly(try generated(&e, w2, try w2.appOverItoa(&e, try w2.itoa(&e, .{}), edge_itoa)), "itoa", "only crates.io is supported in v0");
}

test "refused: the first refusal of a unit is kept, and a unit refused in two graphs is one entry" {
    var e = Env.init();
    defer e.deinit();
    var w = try Ws.create(&e, lock_with_itoa);
    defer w.tmp.cleanup();
    // app has incremental compilation on and a public edge: the first of the two (the profile) is its refusal.
    const incremental = try std.mem.replaceOwned(u8, e.a(), profile_dev, "\"incremental\":false", "\"incremental\":true");
    const public = try std.mem.replaceOwned(u8, e.a(), edge_itoa, "\"public\":false", "\"public\":true");
    const json = try Ws.graph(&e, &.{ try w.itoa(&e, .{}), try w.app(&e, try std.fmt.allocPrint(e.a(), "[{s}]", .{public}), incremental) }, 1);
    var d = Diag.init(e.a());
    // The same graph for two verbs whose profiles have different names: one entry, worded for the first graph's profile.
    const renamed = try std.mem.replaceOwned(u8, e.a(), json, "\"name\":\"dev\"", "\"name\":\"test\"");
    const gs = [_]unitgen.GraphIn{ .{ .scope = "app", .verb = "build", .json = json }, .{ .scope = "app", .verb = "test", .json = renamed } };
    const out = try cargo_units.generate(e.a(), &d, w.input(&gs, null));
    try t.expectEqual(@as(usize, 1), out.refused);
    const got = try parse(e.a(), out.text);
    try t.expectEqualStrings(
        "the `dev` profile has incremental compilation on, which a hermetic build cannot use: set `incremental = false` under [profile.dev] in the root Cargo.toml (`buildrules init` writes it for dev)",
        val.getStr(val.get(got, "refused").?, uidOf(got, "app")).?,
    );
}

test "refused: lto, a codegen backend, rpath, split debuginfo, an unknown strip and a crate type not in v0 each land in refused with the unit id" {
    var e = Env.init();
    defer e.deinit();
    var w = try Ws.create(&e, lock_with_itoa);
    defer w.tmp.cleanup();
    const Case = struct { from: []const u8, to: []const u8, msg: []const u8 };
    const cases = [_]Case{
        .{ .from = "\"lto\":\"false\"", .to = "\"lto\":\"thin\"", .msg = "lto=thin: not in v0" },
        .{ .from = "\"codegen_backend\":null", .to = "\"codegen_backend\":\"cranelift\"", .msg = "codegen_backend cranelift" },
        .{ .from = "\"rpath\":false", .to = "\"rpath\":true", .msg = "rpath/incremental/split_debuginfo not supported" },
        .{ .from = "\"split_debuginfo\":null", .to = "\"split_debuginfo\":\"packed\"", .msg = "rpath/incremental/split_debuginfo not supported" },
        .{ .from = "\"strip\":{\"deferred\":\"None\"}", .to = "\"strip\":\"weird\"", .msg = "unrecognized strip value" },
    };
    for (cases) |c| {
        const profile = try std.mem.replaceOwned(u8, e.a(), profile_dev, c.from, c.to);
        try refusedExactly(try generated(&e, w, try w.appOverItoa(&e, try w.itoa(&e, .{ .profile = profile }), edge_itoa)), "itoa", c.msg);
    }
    try refusedExactly(try generated(&e, w, try w.appOverItoa(&e, try w.itoa(&e, .{ .ctypes = "[\"cdylib\"]" }), edge_itoa)), "itoa", "crate type cdylib not in v0");
    try refusedExactly(try generated(&e, w, try w.appOverItoa(&e, try w.itoa(&e, .{ .ctypes = "[]" }), edge_itoa)), "itoa", "no crate types");
    // a library that also declares a cdylib is built as its rlib, and is not refused
    const both = try generated(&e, w, try w.appOverItoa(&e, try w.itoa(&e, .{ .ctypes = "[\"cdylib\",\"rlib\"]" }), edge_itoa));
    try t.expectEqual(@as(usize, 0), val.get(both, "refused").?.object.count());
}

test "refused: two different units under one extern name are refused with both unit ids; the same edge listed twice is one" {
    var e = Env.init();
    defer e.deinit();
    var w = try Ws.create(&e, lock_with_itoa);
    defer w.tmp.cleanup();
    const plain = try w.itoa(&e, .{});
    const with_std = try w.itoa(&e, .{ .features = "[\"std\"]" });
    const edge_std = "{\"index\":1,\"extern_crate_name\":\"itoa\",\"public\":false,\"noprelude\":false}";
    const json = try Ws.graph(&e, &.{ plain, with_std, try w.app(&e, "[" ++ edge_itoa ++ "," ++ edge_std ++ "]", profile_dev) }, 2);
    const got = try generated(&e, w, json);
    var ids = std.ArrayList([]const u8).empty;
    for (val.get(got, "units").?.object.keys()) |k| if (std.mem.startsWith(u8, k, "itoa-")) try ids.append(e.a(), k);
    try t.expectEqual(@as(usize, 2), ids.items.len);
    const refused = val.get(got, "refused").?;
    try t.expectEqual(@as(usize, 1), refused.object.count());
    try t.expectEqualStrings(try std.fmt.allocPrint(e.a(), "two dependencies named itoa: {s} and {s}", .{ ids.items[0], ids.items[1] }), val.getStr(refused, uidOf(got, "app")).?);
    // cargo lists the same edge twice when a package names itself as a dev-dependency: taken once, not refused
    const twice = try generated(&e, w, try w.appOverItoa(&e, plain, edge_itoa ++ "," ++ edge_itoa));
    try t.expectEqual(@as(usize, 0), val.get(twice, "refused").?.object.count());
}

/// A units object from a Python literal (the table's form), for the checks of one unit's edges.
fn unitsOf(e: *Env, lit: []const u8) !Value {
    return val.parseLiteral(e.a(), lit);
}

fn edges(e: *Env, units: Value, uid: []const u8, dropped: []const []const u8) !?[]const u8 {
    var set = std.StringHashMap(void).init(e.a());
    for (dropped) |x| try set.put(x, {});
    return cargo_units.edgeRefusal(e.a(), units, val.get(units, uid).?, &set);
}

test "refused: a unit_deps edge to a missing unit is refused by name, unless it is an edge to a build script an override drops" {
    var e = Env.init();
    defer e.deinit();
    const units = try unitsOf(&e,
        \\{"app-0.1.0:aaaaaaaaaa": {"crate": "app", "mode": "build", "deps": [["ghost", "ghost-1.0.0:0123456789"]]}}
    );
    try t.expectEqualStrings("depends on ghost-1.0.0:0123456789, which is not in units.json", (try edges(&e, units, "app-0.1.0:aaaaaaaaaa", &.{})).?);
    try t.expect((try edges(&e, units, "app-0.1.0:aaaaaaaaaa", &.{"ghost-1.0.0:0123456789"})) == null);
}

test "refused: a build-script run that depends on the run of a package without links is refused; with links that edge is not a dependency name" {
    var e = Env.init();
    defer e.deinit();
    const units = try unitsOf(&e,
        \\{"other-1.0.0:runbbbbbbb": {"crate": "other", "mode": "run-custom-build", "deps": [["build_script_build", "other-1.0.0:bldbbbbbbb"], ["build_script_build", "sys-1.0.0:runaaaaaaa"]]},
        \\ "other-1.0.0:bldbbbbbbb": {"crate": "other", "mode": "build", "target_kind": ["custom-build"], "target_name": "build-script-build"},
        \\ "sys-1.0.0:runaaaaaaa": {"crate": "sys", "mode": "run-custom-build", "deps": []}}
    );
    try t.expectEqualStrings("depends on the run of sys-1.0.0:runaaaaaaa, which has no links", (try edges(&e, units, "other-1.0.0:runbbbbbbb", &.{})).?);
    try val.put(units.object.getPtr("sys-1.0.0:runaaaaaaa").?, "links", val.str("sys_links"));
    // the run of sys is a `links` edge, so the script and it are not two dependencies named build_script_build
    try t.expect((try edges(&e, units, "other-1.0.0:runbbbbbbb", &.{})) == null);
    // and a run whose own script an override drops loses that edge
    try t.expect((try edges(&e, units, "other-1.0.0:runbbbbbbb", &.{"other-1.0.0:bldbbbbbbb"})) == null);
}

test "refused: a binary dependency is named bin:<name>, so it does not clash with a library of that name; two binaries of one name do" {
    var e = Env.init();
    defer e.deinit();
    const units = try unitsOf(&e,
        \\{"app-0.1.0:aaaaaaaaaa": {"crate": "app", "mode": "test", "deps": [["x", "x-1.0.0:libxxxxxxx"], ["x", "x-1.0.0:binxxxxxxx"], ["y", "x-1.0.0:binxxxxxxx"]]},
        \\ "two-0.1.0:aaaaaaaaaa": {"crate": "two", "mode": "test", "deps": [["x", "x-1.0.0:binxxxxxxx"], ["y", "y-1.0.0:binyyyyyyy"]]},
        \\ "x-1.0.0:libxxxxxxx": {"crate": "x", "mode": "build", "target_kind": ["lib"], "target_name": "x"},
        \\ "x-1.0.0:binxxxxxxx": {"crate": "x", "mode": "build", "target_kind": ["bin"], "target_name": "x"},
        \\ "y-1.0.0:binyyyyyyy": {"crate": "y", "mode": "build", "target_kind": ["bin"], "target_name": "x"}}
    );
    try t.expect((try edges(&e, units, "app-0.1.0:aaaaaaaaaa", &.{})) == null);
    try t.expectEqualStrings("two dependencies named bin:x: x-1.0.0:binxxxxxxx and y-1.0.0:binyyyyyyy", (try edges(&e, units, "two-0.1.0:aaaaaaaaaa", &.{})).?);
}

test "strip and crate types: the forms that mean no strip, the names rustc takes, the values no rule knows; the crate type each unit is built as" {
    var e = Env.init();
    defer e.deinit();
    for ([_][]const u8{ "{}", "{\"strip\": None}", "{\"strip\": \"none\"}", "{\"strip\": \"None\"}", "{\"strip\": {\"deferred\": \"None\"}}", "{\"strip\": {\"resolved\": \"None\"}}" }) |p| {
        try t.expect(cargo_units.stripOf(try val.parseLiteral(e.a(), p)) == .none);
    }
    try t.expectEqualStrings("Symbols", cargo_units.stripOf(try val.parseLiteral(e.a(), "{\"strip\": {\"resolved\": \"Symbols\"}}")).named);
    try t.expectEqualStrings("debuginfo", cargo_units.stripOf(try val.parseLiteral(e.a(), "{\"strip\": {\"resolved\": {\"Named\": \"debuginfo\"}}}")).named);
    for ([_][]const u8{ "\"weird\"", "7", "{\"x\": 1}", "{\"resolved\": 5}", "{\"resolved\": {\"Other\": 1}}", "{\"resolved\": {\"Named\": 5}}", "{\"resolved\": {}}" }) |s| {
        try t.expect(cargo_units.stripOf(try val.parseLiteral(e.a(), try std.fmt.allocPrint(e.a(), "{{\"strip\": {s}}}", .{s}))) == .unknown);
    }
    const Case = struct { types: []const []const u8, want: ?[]const u8 };
    for ([_]Case{
        .{ .types = &.{"lib"}, .want = "rlib" },
        .{ .types = &.{"rlib"}, .want = "rlib" },
        .{ .types = &.{ "cdylib", "lib" }, .want = "rlib" },
        .{ .types = &.{"proc-macro"}, .want = "proc-macro" },
        .{ .types = &.{"bin"}, .want = "bin" },
        .{ .types = &.{"cdylib"}, .want = null },
        .{ .types = &.{}, .want = null },
    }) |c| {
        const got = cargo_units.crateType(c.types);
        if (c.want) |w| try t.expectEqualStrings(w, got.?) else try t.expect(got == null);
    }
}

// ---- the sources ---------------------------------------------------------------------------------------------------

const rev = "0123456789abcdef0123456789abcdef01234567";
const H = "ab" ** 32;

test "sources: a crate by name and version with its URL and sha256, a git commit with the record's sha256, size and top; a git unit off GitHub or not recorded is refused by id" {
    var e = Env.init();
    defer e.deinit();
    const a = e.a();
    const units = try val.parseLiteral(a, "{" ++
        "\"a-1.0.0:aaaaaaaaaa\": {\"source\": \"registry\", \"crate\": \"a\", \"version\": \"1.0.0\", \"sha256\": \"" ++ H ++ "\"}, " ++
        "\"a-1.0.0:bbbbbbbbbb\": {\"source\": \"registry\", \"crate\": \"a\", \"version\": \"1.0.0\", \"sha256\": \"" ++ H ++ "\"}, " ++
        "\"app-0.1.0:ffffffffff\": {\"source\": \"path\", \"crate\": \"app\", \"version\": \"0.1.0\"}, " ++
        "\"g-0.1.0:cccccccccc\": {\"source\": \"git\", \"crate\": \"g\", \"version\": \"0.1.0\", \"repo\": \"github.com/o/g\", \"rev\": \"" ++ rev ++ "\"}, " ++
        "\"h-0.1.0:dddddddddd\": {\"source\": \"git\", \"crate\": \"h\", \"version\": \"0.1.0\", \"repo\": \"github.com/o/h\", \"rev\": \"" ++ rev ++ "\"}, " ++
        "\"i-0.1.0:eeeeeeeeee\": {\"source\": \"git\", \"crate\": \"i\", \"version\": \"0.1.0\", \"repo\": \"gitlab.com/o/i\", \"rev\": \"" ++ rev ++ "\"}, " ++
        "\"j-0.1.0:9999999999\": {\"source\": \"git\", \"crate\": \"j\", \"version\": \"0.1.0\", \"repo\": \"github.com/o/j\", \"rev\": \"" ++ rev ++ "\"}, " ++
        "\"k-1.0.0:8888888888\": {\"source\": \"registry\", \"crate\": \"k\", \"version\": \"1.0.0\", \"sha256\": \"" ++ H ++ "\"}}");
    var d = Diag.init(a);
    const record = try git_archive.parse(a, &d, "github.com/o/g " ++ rev ++ " " ++ H ++ " 1234 g-" ++ rev ++ "\n");
    var refused = std.StringArrayHashMap([]const u8).init(a);
    // a unit refused before keeps its first refusal and has no source (k: a crate of another registry is not on static.crates.io)
    try refused.put("j-0.1.0:9999999999", "refused earlier");
    try refused.put("k-1.0.0:8888888888", "only crates.io is supported in v0");
    const sources = try cargo_units.sourcesOf(a, units, &record, &refused);
    const want =
        \\{"a-1.0.0":{"url":"https://static.crates.io/crates/a/a-1.0.0.crate","sha256":"
    ++ H ++
        \\"},"github.com/o/g@
    ++ rev ++
        \\":{"url":"https://github.com/o/g/archive/
    ++ rev ++
        \\.tar.gz","sha256":"
    ++ H ++
        \\","size":1234,"top":"g-
    ++ rev ++
        \\"}}
    ;
    try t.expectEqualStrings(want, try std.json.Stringify.valueAlloc(a, sources, .{}));
    try t.expectEqual(@as(usize, 4), refused.count());
    try t.expectEqualStrings("third_party/buildrules/git_archives.tsv lacks github.com/o/h at " ++ rev ++ " (run `buildrules sync`)", refused.get("h-0.1.0:dddddddddd").?);
    try t.expectEqualStrings("repo gitlab.com/o/i is not github.com/<owner>/<name>", refused.get("i-0.1.0:eeeeeeeeee").?);
    try t.expectEqualStrings("refused earlier", refused.get("j-0.1.0:9999999999").?);
    // without a record every git unit is refused
    var none = std.StringArrayHashMap([]const u8).init(a);
    _ = try cargo_units.sourcesOf(a, units, null, &none);
    try t.expect(none.contains("g-0.1.0:cccccccccc"));
    // an allocation that fails while the sources are made is an error, never a shorter list
    try oom.sweep(struct {
        fn f(fa: std.mem.Allocator, in: struct { Value, *const git_archive.Record }) !bool {
            var r = std.StringArrayHashMap([]const u8).init(fa);
            try r.put("j-0.1.0:9999999999", "refused earlier");
            _ = try cargo_units.sourcesOf(fa, in[0], in[1], &r);
            return false;
        }
    }.f, .{ units, &record });
}

// ---- the inputs: overrides, the repository's pins, the record ------------------------------------------------------

test "overrides: each override is written to units.json; one that names no crate, or a malformed file, stops the run" {
    var e = Env.init();
    defer e.deinit();
    var w = try Ws.create(&e, lock_with_itoa);
    defer w.tmp.cleanup();
    const gs = [_]unitgen.GraphIn{.{ .scope = "app", .verb = "build", .json = try w.appOverItoa(&e, try w.itoa(&e, .{}), edge_itoa) }};
    var d = Diag.init(e.a());
    const ov = "{\"crates\": {\"itoa 1.0.15\": {\"why\": \"a test\", \"drop_build_script\": true, \"cfgs\": [\"x\"]}}}";
    const out = try cargo_units.generate(e.a(), &d, w.input(&gs, ov));
    const got = try parse(e.a(), out.text);
    try t.expect(val.eql((try parse(e.a(), ov)).object.get("crates").?, val.get(got, "overrides").?));
    try t.expectEqual(@as(usize, 0), out.refused);

    var d2 = Diag.init(e.a());
    try t.expectError(error.Refused, cargo_units.generate(e.a(), &d2, w.input(&gs, "{\"crates\": {\"ghost 1.0.0\": {\"why\": \"x\"}}}")));
    try t.expectEqualStrings("buckgen: override ghost 1.0.0: no unit of the table is that crate (a version bump left it behind?)", d2.msgs.items[0]);
    var d3 = Diag.init(e.a());
    try t.expectError(error.Refused, cargo_units.generate(e.a(), &d3, w.input(&gs, "[]")));
    try t.expectEqualStrings("buckgen: o.json: the top level is {\"crates\": {...}}", d3.msgs.items[0]);
}

/// app over itoa, whose build script is compiled with lto (which no cargo_unit builds): 0 compiles the script, 1 runs it, 2 is the
/// library, 3 is app.
fn scriptGraph(e: *Env, w: Ws) ![]const u8 {
    const a = e.a();
    const lto = try std.mem.replaceOwned(u8, a, profile_dev, "\"lto\":\"false\"", "\"lto\":\"thin\"");
    const script = "\"target\":{{\"kind\":[\"custom-build\"],\"crate_types\":[\"bin\"],\"name\":\"build-script-build\",\"src_path\":\"{s}/" ++ registry_dir ++ "/build.rs\",\"edition\":\"2018\",\"doctest\":false,\"test\":false}}";
    const pkg = "\"pkg_id\":\"registry+https://github.com/rust-lang/crates.io-index#itoa@1.0.15\"";
    const compile = try std.fmt.allocPrint(a, "{{" ++ pkg ++ "," ++ script ++ ",\"profile\":{s},\"mode\":\"build\",\"features\":[],\"dependencies\":[]}}", .{ w.root, lto });
    const run = try std.fmt.allocPrint(a, "{{" ++ pkg ++ "," ++ script ++ ",\"profile\":{s},\"platform\":\"x86_64-unknown-linux-gnu\",\"mode\":\"run-custom-build\",\"features\":[],\"dependencies\":[{{\"index\":0,\"extern_crate_name\":\"build_script_build\",\"public\":false,\"noprelude\":false}}]}}", .{ w.root, profile_dev });
    const lib = try std.mem.replaceOwned(u8, a, try w.itoa(e, .{}), "\"dependencies\":[]", "\"dependencies\":[{\"index\":1,\"extern_crate_name\":\"build_script_build\",\"public\":false,\"noprelude\":false}]");
    const app_edge = "{\"index\":2,\"extern_crate_name\":\"itoa\",\"public\":false,\"noprelude\":false}";
    return Ws.graph(e, &.{ compile, run, lib, try w.app(e, "[" ++ app_edge ++ "]", profile_dev) }, 3);
}

const drop_itoa_script = "{\"crates\": {\"itoa 1.0.15\": {\"why\": \"a test\", \"drop_build_script\": true}}}";

test "overrides: the build script an override drops is not refused, though its profile would be; without the override it is" {
    var e = Env.init();
    defer e.deinit();
    var w = try Ws.create(&e, lock_with_itoa);
    defer w.tmp.cleanup();
    const a = e.a();
    const json = try scriptGraph(&e, w);
    const gs = [_]unitgen.GraphIn{.{ .scope = "app", .verb = "build", .json = json }};
    var d = Diag.init(a);
    const plain = try parse(a, (try cargo_units.generate(a, &d, w.input(&gs, null))).text);
    const refused = val.get(plain, "refused").?;
    try t.expectEqual(@as(usize, 1), refused.object.count());
    try t.expectEqualStrings("lto=thin: not in v0", refused.object.values()[0].string);
    try t.expectEqual(@as(usize, 4), val.get(plain, "units").?.object.count());
    const dropping = try parse(a, (try cargo_units.generate(a, &d, w.input(&gs, drop_itoa_script))).text);
    try t.expectEqual(@as(usize, 0), val.get(dropping, "refused").?.object.count());
    try t.expectEqual(@as(usize, 4), val.get(dropping, "units").?.object.count());
}

test "allocation failure: an allocation that fails anywhere while units.json is made stops the run with an error, never a shorter units.json" {
    var e = Env.init();
    defer e.deinit();
    var w = try Ws.create(&e, lock_with_itoa);
    defer w.tmp.cleanup();
    try w.tmp.dir.makePath("third_party/buildrules");
    try w.tmp.dir.writeFile(.{ .sub_path = "third_party/buildrules/git_archives.tsv", .data = "github.com/o/g " ++ rev ++ " " ++ H ++ " 1234 g-" ++ rev ++ "\n" });
    const gs = [_]unitgen.GraphIn{.{ .scope = "app", .verb = "build", .json = try scriptGraph(&e, w) }};
    // with a refusal (the script's lto), and with the override that drops that script
    for ([_]?[]const u8{ null, drop_itoa_script }) |ov| {
        try oom.sweep(struct {
            fn f(fa: std.mem.Allocator, in: cargo_units.Input) !bool {
                var d = Diag.init(fa);
                _ = try cargo_units.generate(fa, &d, in);
                return false;
            }
        }.f, w.input(&gs, ov));
    }
}

const extra_pins =
    "EXTRA_RUST_VERSIONS = {\n" ++
    "    \"1.86.0\": {\n" ++
    "        \"rustc\": {\"sha256\": \"" ++ H ++ "\", \"size\": 1},\n" ++
    "        \"rust_std\": {\"sha256\": \"" ++ H ++ "\", \"size\": 2},\n" ++
    "        \"cargo\": {\"sha256\": \"" ++ H ++ "\", \"size\": 3},\n" ++
    "        \"clippy\": {\"sha256\": \"" ++ H ++ "\", \"size\": 4},\n" ++
    "    },\n" ++
    "}\n";

test "toolchain: the compiler is rust-toolchain.toml's, and the repository's own pin of it (toolchains/rust_pins.bzl) is read" {
    var e = Env.init();
    defer e.deinit();
    var w = try Ws.create(&e, lock_with_itoa);
    defer w.tmp.cleanup();
    try w.tmp.dir.writeFile(.{ .sub_path = "rust-toolchain.toml", .data = "[toolchain]\nchannel = \"1.86.0\"\n" });
    const gs = [_]unitgen.GraphIn{.{ .scope = "app", .verb = "build", .json = try w.appOverItoa(&e, try w.itoa(&e, .{}), edge_itoa) }};
    var d = Diag.init(e.a());
    try t.expectError(error.Refused, cargo_units.generate(e.a(), &d, w.input(&gs, null)));
    try t.expect(kit.contains(d.msgs.items[0], "rust-toolchain.toml pins rustc 1.86.0, which buildrules does not pin"));
    try w.tmp.dir.makePath("toolchains");
    try w.tmp.dir.writeFile(.{ .sub_path = "toolchains/rust_pins.bzl", .data = extra_pins });
    var d2 = Diag.init(e.a());
    const got = try parse(e.a(), (try cargo_units.generate(e.a(), &d2, w.input(&gs, null))).text);
    try t.expectEqualStrings("1.86.0", val.getStr(got, "rustc").?);
    try t.expectEqualStrings("buildrules-pins.toml", val.getStr(val.get(got, "toolchain").?, "origin").?);
}

// ---- the command ---------------------------------------------------------------------------------------------------

const usage_needs = "buildrules: cargo units: --graphs, --shape, --pins and --out are required\n";

test "cargo units: a missing flag, an unknown argument and a flag without its value are usage errors (exit 2), and nothing is written" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const p = try fixture(h);
    const cases = [_]struct { argv: []const []const u8, err: []const u8 }{
        .{ .argv = &.{ "cargo", "units" }, .err = usage_needs },
        .{ .argv = &.{ "cargo", "units", "--graphs", p.graphs, "--shape", p.shape, "--pins", p.pins }, .err = usage_needs },
        .{ .argv = &.{ "cargo", "units", "--graphs", p.graphs, "--shape", p.shape, "--out", "units.json" }, .err = usage_needs },
        .{ .argv = &.{ "cargo", "units", "--graphs", p.graphs, "--pins", p.pins, "--out", "units.json" }, .err = usage_needs },
        .{ .argv = &.{ "cargo", "units", "--shape", p.shape, "--pins", p.pins, "--out", "units.json" }, .err = usage_needs },
        .{ .argv = &.{ "cargo", "units", "--bogus" }, .err = "buildrules: cargo units: unknown argument --bogus\n" },
        .{ .argv = &.{ "cargo", "units", "--out" }, .err = "buildrules: cargo units: --out needs a value\n" },
    };
    for (cases) |c| {
        const r = h.run(c.argv);
        try t.expectEqual(@as(u8, 2), r.code);
        try t.expect(std.mem.startsWith(u8, r.err, c.err));
        try t.expect(!h.has("units.json"));
    }
}

test "cargo units: a --shape, --pins, --overrides or --graphs that cannot be read is exit 1 naming the path" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const p = try fixture(h);
    const Case = struct { argv: []const []const u8, err: []const u8 };
    const cases = [_]Case{
        .{ .argv = &.{ "cargo", "units", "--graphs", p.graphs, "--shape", "nowhere", "--pins", p.pins, "--out", "units.json" }, .err = "buildrules: cargo units: cannot open --shape nowhere: FileNotFound\n" },
        .{ .argv = &.{ "cargo", "units", "--graphs", p.graphs, "--shape", p.shape, "--pins", "nowhere.bzl", "--out", "units.json" }, .err = "buildrules: cargo units: cannot read --pins nowhere.bzl: FileNotFound\n" },
        .{ .argv = &.{ "cargo", "units", "--graphs", p.graphs, "--shape", p.shape, "--pins", p.pins, "--overrides", "nowhere.json", "--out", "units.json" }, .err = "buildrules: cargo units: cannot read --overrides nowhere.json: FileNotFound\n" },
        .{ .argv = &.{ "cargo", "units", "--graphs", "nowhere", "--shape", p.shape, "--pins", p.pins, "--out", "units.json" }, .err = "buildrules: cargo units: cannot open --graphs nowhere: FileNotFound\n" },
    };
    for (cases) |c| {
        const r = h.run(c.argv);
        try t.expectEqual(@as(u8, 1), r.code);
        try t.expectEqualStrings(c.err, r.err);
        try t.expect(!h.has("units.json"));
    }
}

test "cargo units: a file of --graphs that is not <member>.<verb>.json, a graph that cannot be read and a directory with no graph are exit 1" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const p = try fixture(h);
    const a = h.a();
    const root = try h.tmp.dir.realpathAlloc(a, ".");
    const bad = [_][]const u8{ "hello.build.txt", "hello.json", ".build.json", "he llo.build.json", "*.build.json", "hello.bench.json" };
    for (bad, 0..) |name, i| {
        const dir = try std.fmt.allocPrint(a, "bad{d}", .{i});
        try h.put(try std.fmt.allocPrint(a, "{s}/{s}", .{ dir, name }), "{}");
        const r = h.run(&.{ "cargo", "units", "--graphs", dir, "--shape", p.shape, "--pins", p.pins, "--out", "units.json" });
        try t.expectEqual(@as(u8, 1), r.code);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "buildrules: cargo units: {s}/{s} is not a unit graph: a graph is <member>.<verb>.json, the verb one of build, test, release\n", .{ dir, name }), r.err);
    }
    try h.tmp.dir.makePath("dirgraph/hello.build.json");
    const rd = h.run(&.{ "cargo", "units", "--graphs", "dirgraph", "--shape", p.shape, "--pins", p.pins, "--out", "units.json" });
    try t.expectEqual(@as(u8, 1), rd.code);
    try t.expectEqualStrings("buildrules: cargo units: cannot read dirgraph/hello.build.json: IsDir\n", rd.err);
    try h.tmp.dir.makePath("empty");
    const re = h.run(&.{ "cargo", "units", "--graphs", try std.fmt.allocPrint(a, "{s}/empty", .{root}), "--shape", p.shape, "--pins", p.pins, "--out", "units.json" });
    try t.expectEqual(@as(u8, 1), re.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "buildrules: cargo units: --graphs {s}/empty holds no unit graph\n", .{root}), re.err);
    try t.expect(!h.has("units.json"));
}

test "cargo units: a shape without rust-toolchain.toml or Cargo.lock, or whose git record is broken, is exit 1 naming the file" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const p = try fixture(h);
    const argv = [_][]const u8{ "cargo", "units", "--graphs", p.graphs, "--shape", p.shape, "--pins", p.pins, "--out", "units.json" };
    try h.tmp.dir.deleteFile("shape/rust-toolchain.toml");
    var r = h.run(&argv);
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: cargo units: rust-toolchain.toml is missing: pin the compiler with an exact release (`buildrules init` writes one)\n", r.err);
    // a rust-toolchain.toml that is not a file is an error of the run, not a missing file
    try h.tmp.dir.makePath("shape/rust-toolchain.toml");
    r = h.run(&argv);
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: cargo units: IsDir\n", r.err);
    try h.tmp.dir.deleteDir("shape/rust-toolchain.toml");
    try h.put("shape/rust-toolchain.toml", fx.toolchain);
    try h.tmp.dir.deleteFile("shape/Cargo.lock");
    r = h.run(&argv);
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "buildrules: cargo units: {s}/Cargo.lock is missing: the unit graphs are made with --locked\n", .{p.shape}), r.err);
    try h.put("shape/Cargo.lock", fx.cargo_lock);
    try h.put("shape/third_party/buildrules/git_archives.tsv", "not a row\n");
    r = h.run(&argv);
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: git: third_party/buildrules/git_archives.tsv:1: not `repository commit sha256 bytes top-directory`\n", r.err);
    // a record with a row and no git unit is read and changes nothing
    try h.tmp.dir.deleteFile("shape/third_party/buildrules/git_archives.tsv");
    r = h.run(&argv);
    try t.expectEqual(@as(u8, 0), r.code);
    const without = h.read("units.json");
    try h.put("shape/third_party/buildrules/git_archives.tsv", "github.com/o/g " ++ rev ++ " " ++ H ++ " 1234 g-" ++ rev ++ "\n");
    r = h.run(&argv);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings(without, h.read("units.json"));
}

test "cargo units: a refused unit is exit 0 and counted; a graph cargo did not write stops the run with exit 1" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const p = try fixture(h);
    const a = h.a();
    const graph = h.read("graphs/hello.build.json");
    try h.put("graphs/hello.build.json", try std.mem.replaceOwned(u8, a, graph, "\"lto\":\"false\"", "\"lto\":\"fat\""));
    const argv = [_][]const u8{ "cargo", "units", "--graphs", p.graphs, "--shape", p.shape, "--pins", p.pins, "--overrides", "o.json", "--out", "units.json" };
    try h.put("o.json", "{\"crates\": {}}");
    var r = h.run(&argv);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("wrote   units.json: 3 unit(s), 1 refused\n", r.out);
    const got = try parse(a, h.read("units.json"));
    const refused = val.get(got, "refused").?;
    try t.expectEqual(@as(usize, 1), refused.object.count());
    try t.expectEqualStrings("lto=fat: not in v0", refused.object.values()[0].string);
    try t.expect(val.get(val.get(got, "units").?, refused.object.keys()[0]) != null);
    // the graph of a member is not JSON: no units.json at all
    try h.put("graphs/hello.test.json", "not json");
    try h.tmp.dir.deleteFile("units.json");
    r = h.run(&argv);
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: unitgen: hello:test: the unit graph is not JSON: SyntaxError\n", r.err);
    try t.expect(!h.has("units.json"));
}

// ---- several directories of graphs, the members of the build file, and the graphs of `cargo graph` -----------------------------------

test "cargo units: the graphs of several --graphs are read together, as one directory's; one member and verb in two of them is refused naming the file" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const p = try fixture(h);
    var r = h.run(&.{ "cargo", "units", "--graphs", p.graphs, "--shape", p.shape, "--pins", p.pins, "--out", "one.json" });
    try t.expectEqual(@as(u8, 0), r.code);
    try h.tmp.dir.makePath("split");
    try h.tmp.dir.rename("graphs/hello.test.json", "split/hello.test.json");
    try h.tmp.dir.rename("graphs/hello.release.json", "split/hello.release.json");
    r = h.run(&.{ "cargo", "units", "--graphs", p.graphs, "--graphs", "split", "--shape", p.shape, "--pins", p.pins, "--out", "two.json" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings(h.read("one.json"), h.read("two.json"));
    try h.put("split/hello.build.json", h.read("graphs/hello.build.json"));
    r = h.run(&.{ "cargo", "units", "--graphs", p.graphs, "--graphs", "split", "--shape", p.shape, "--pins", p.pins, "--out", "three.json" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: cargo units: split/hello.build.json: a second graph of hello for build\n", r.err);
    try t.expect(!h.has("three.json"));
}

test "cargo units: --member lists the members of Cargo.toml's [workspace], in any order; a member more, a member less or another member is exit 1 naming both lists" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const p = try fixture(h);
    const a = h.a();
    try h.put("shape/Cargo.toml", try std.mem.replaceOwned(u8, a, h.read("shape/Cargo.toml"), "members = [\"crates/hello\"]", "members = [\"crates/hello\", \"crates/*\"]"));
    const argv = [_][]const u8{ "cargo", "units", "--graphs", p.graphs, "--shape", p.shape, "--pins", p.pins, "--out", "units.json" };
    var r = h.run(&(argv ++ [_][]const u8{ "--member", "crates/*", "--member", "crates/hello" }));
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try h.tmp.dir.deleteFile("units.json");
    const Case = struct { members: []const []const u8, listed: []const u8 };
    const cases = [_]Case{
        .{ .members = &.{ "--member", "crates/hello" }, .listed = "crates/hello" },
        .{ .members = &.{ "--member", "crates/hello", "--member", "crates/*", "--member", "crates/new" }, .listed = "crates/hello, crates/*, crates/new" },
        .{ .members = &.{ "--member", "crates/hello", "--member", "crates/other" }, .listed = "crates/hello, crates/other" },
    };
    for (cases) |c| {
        r = h.run(try std.mem.concat(a, []const u8, &.{ &argv, c.members }));
        try t.expectEqual(@as(u8, 1), r.code);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "buildrules: cargo units: the members of the build file ({s}) are not the members of Cargo.toml's [workspace] (crates/hello, crates/*): list the same entries in both\n", .{c.listed}), r.err);
        try t.expect(!h.has("units.json"));
    }
    // a shape with no Cargo.toml has no members to compare with
    try h.tmp.dir.deleteFile("shape/Cargo.toml");
    r = h.run(&(argv ++ [_][]const u8{ "--member", "crates/hello" }));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "buildrules: cargo units: {s}/Cargo.toml is missing: the members are compared with its [workspace] members\n", .{p.shape}), r.err);
}

test "cargo units --sources: graphs that name their root by the token of `cargo graph` give, in a copy of the shape laid out in --work, the units.json of graphs made in place; --work is left empty" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const p = try fixture(h);
    const a = h.a();
    var r = h.run(&.{ "cargo", "units", "--graphs", p.graphs, "--shape", p.shape, "--pins", p.pins, "--out", "in_place.json" });
    try t.expectEqual(@as(u8, 0), r.code);
    for ([_][]const u8{ "build", "test", "release" }) |v| {
        const name = try std.fmt.allocPrint(a, "hello.{s}.json", .{v});
        const text = h.read(try std.fmt.allocPrint(a, "graphs/{s}", .{name}));
        try h.put(try std.fmt.allocPrint(a, "tokened/{s}", .{name}), try std.mem.replaceOwned(u8, a, text, p.shape, cargo_graph.root_token));
    }
    try h.tmp.dir.makePath("sources");
    const staged = [_][]const u8{ "cargo", "units", "--graphs", "tokened", "--shape", "shape", "--pins", p.pins, "--sources", "sources", "--work", "work", "--member", "crates/hello", "--out", "units.json" };
    r = h.run(&staged);
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings(h.read("in_place.json"), h.read("units.json"));
    var work = try h.tmp.dir.openDir("work", .{ .iterate = true });
    defer work.close();
    var it = work.iterate();
    try t.expect((try it.next()) == null);

    // --third-party is laid out at third_party/buildrules: its overrides.json is read when --overrides is not given, and named in its refusal
    try h.put("tp/overrides.json", "{\"crates\": {\"ghost 1.0.0\": {\"why\": \"x\"}}}");
    r = h.run(&(staged ++ [_][]const u8{ "--third-party", "tp" }));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: buckgen: override ghost 1.0.0: no unit of the table is that crate (a version bump left it behind?)\n", r.err);
    try h.put("given.json", "{\"crates\": {}}");
    r = h.run(&(staged ++ [_][]const u8{ "--third-party", "tp", "--overrides", "given.json" }));
    try t.expectEqual(@as(u8, 0), r.code);
    try h.put("tp/overrides.json", "[]");
    r = h.run(&(staged ++ [_][]const u8{ "--third-party", "tp" }));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: buckgen: third_party/buildrules/overrides.json: the top level is {\"crates\": {...}}\n", r.err);

    // what the copy cannot be laid out from is refused by name
    r = h.run(&.{ "cargo", "units", "--graphs", "tokened", "--shape", "shape", "--pins", p.pins, "--sources", "nowhere", "--work", "work", "--out", "units.json" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: cannot open --sources nowhere: FileNotFound\n", r.err);
}

test "cargo units: --sources and --work go together, and --third-party with them; a --member with no value is a usage error" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const p = try fixture(h);
    const base = [_][]const u8{ "cargo", "units", "--graphs", p.graphs, "--shape", p.shape, "--pins", p.pins, "--out", "units.json" };
    const together = "buildrules: cargo units: --sources and --work go together, and --third-party with them\n";
    const cases = [_]struct { extra: []const []const u8, err: []const u8 }{
        .{ .extra = &.{ "--sources", "s" }, .err = together },
        .{ .extra = &.{ "--work", "w" }, .err = together },
        .{ .extra = &.{ "--third-party", "tp" }, .err = together },
        .{ .extra = &.{ "--third-party", "tp", "--work", "w" }, .err = together },
        .{ .extra = &.{"--member"}, .err = "buildrules: cargo units: --member needs a value\n" },
    };
    for (cases) |c| {
        const r = h.run(try std.mem.concat(h.a(), []const u8, &.{ &base, c.extra }));
        try t.expectEqual(@as(u8, 2), r.code);
        try t.expect(std.mem.startsWith(u8, r.err, c.err));
        try t.expect(!h.has("units.json"));
    }
}
