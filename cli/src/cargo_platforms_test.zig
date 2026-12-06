//! `buildrules cargo units --host --target` (cargo_units.zig): one units.json per (host, target) from the graphs cargo made for that target
//! (docs/design/cargo-units.md, section 5, task 11). A unit's id is the content address of its body, and the body names the triple the unit
//! is compiled for when it is not the table's (x86_64-unknown-linux-gnu): so a unit built for another target has another id, a unit built
//! for the host (a build script, a proc macro) keeps its id across targets, and every id of the linux x86_64 platform is the table's.

const std = @import("std");
const cargo_units = @import("cargo_units.zig");
const kit = @import("testkit.zig");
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

const x86_64_linux = "x86_64-unknown-linux-gnu";
const arm64_linux = "aarch64-unknown-linux-gnu";
const arm64_macos = "aarch64-apple-darwin";

fn parse(a: std.mem.Allocator, text: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, a, text, .{});
}

// ---- cli/src/fixture's graphs, made for each release platform -----------------------------------------------------

/// The fixture workspace in the harness and its three graphs in `graphs_<name>/`, as cargo writes them for `--target triple` (the
/// target-side units name it as their platform). Returns the absolute paths of the shape, the graphs and the pins file.
const Paths = struct { shape: []const u8, pins: []const u8 };

fn fixture(h: *kit.Harness) !Paths {
    try h.put("shape/Cargo.toml", fx.root_cargo);
    try h.put("shape/Cargo.lock", fx.cargo_lock);
    try h.put("shape/crates/hello/Cargo.toml", fx.hello_cargo);
    try h.put("shape/rust-toolchain.toml", fx.toolchain);
    try h.put("pins.bzl", fx.pins);
    const root = try h.tmp.dir.realpathAlloc(h.a(), ".");
    return .{ .shape = try std.fmt.allocPrint(h.a(), "{s}/shape", .{root}), .pins = try std.fmt.allocPrint(h.a(), "{s}/pins.bzl", .{root}) };
}

/// The fixture's graphs for `triple`, written to `graphs_<name>/`; the path of that directory.
fn graphsFor(h: *kit.Harness, p: Paths, name: []const u8, triple: []const u8) ![]const u8 {
    const a = h.a();
    const graphs = [_][2][]const u8{ .{ "build", fx.graph_build }, .{ "test", fx.graph_test }, .{ "release", fx.graph_release } };
    for (graphs) |g| {
        const rooted = try std.mem.replaceOwned(u8, a, g[1], "@ROOT@", p.shape);
        const json = try std.mem.replaceOwned(u8, a, rooted, "\"platform\":\"" ++ x86_64_linux ++ "\"", try std.fmt.allocPrint(a, "\"platform\":\"{s}\"", .{triple}));
        try h.put(try std.fmt.allocPrint(a, "graphs_{s}/hello.{s}.json", .{ name, g[0] }), json);
    }
    return std.fmt.allocPrint(a, "{s}/graphs_{s}", .{ try h.tmp.dir.realpathAlloc(a, "."), name });
}

/// `buildrules cargo units` over the graphs of `name`, for `--host x86_64-unknown-linux-gnu --target triple`, into `out`: units.json, parsed.
fn unitsFor(h: *kit.Harness, p: Paths, name: []const u8, triple: []const u8, out: []const u8) !Value {
    const graphs = try graphsFor(h, p, name, triple);
    const r = h.run(&.{ "cargo", "units", "--graphs", graphs, "--shape", p.shape, "--pins", p.pins, "--host", x86_64_linux, "--target", triple, "--out", out });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "wrote   {s}: 3 unit(s), 0 refused\n", .{out}), r.out);
    return parse(h.a(), h.read(out));
}

test "platforms: linux-arm64 and macos-arm64 give separate units.json, each naming its host and target; linux-x86_64's is the table's" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const a = h.a();
    const p = try fixture(h);
    const x86 = try unitsFor(h, p, "linux_x86_64", x86_64_linux, "units.json");
    const arm = try unitsFor(h, p, "linux_arm64", arm64_linux, "units_linux_arm64.json");
    const mac = try unitsFor(h, p, "macos_arm64", arm64_macos, "units_macos_arm64.json");

    // each file names the host the graphs were made on and the target they were made for
    const Want = struct { got: Value, target: []const u8 };
    for ([_]Want{ .{ .got = x86, .target = x86_64_linux }, .{ .got = arm, .target = arm64_linux }, .{ .got = mac, .target = arm64_macos } }) |w| {
        try t.expectEqualStrings(x86_64_linux, val.getStr(w.got, "host").?);
        try t.expectEqualStrings(w.target, val.getStr(w.got, "target").?);
    }
    // three files, no two with the same bytes
    const texts = [_][]const u8{ h.read("units.json"), h.read("units_linux_arm64.json"), h.read("units_macos_arm64.json") };
    for (texts, 0..) |x, i| for (texts[i + 1 ..]) |y| try t.expect(!std.mem.eql(u8, x, y));

    // linux x86_64: the table's ids and bodies, with no triple in a body (section 3.5: byte for byte the table's)
    const table_units = (try val.readNamed(a, fx.table, "UNITS")).?;
    try t.expect(val.eql(table_units, val.get(x86, "units").?));
    for (val.get(x86, "units").?.object.values()) |b| try t.expect(val.get(b, "triple") == null);

    // the other two: every unit is target-side, so its body names the target, and its id is the content address of that body
    for ([_]Want{ .{ .got = arm, .target = arm64_linux }, .{ .got = mac, .target = arm64_macos } }) |w| {
        const units = val.get(w.got, "units").?;
        try t.expectEqual(table_units.object.count(), units.object.count());
        for (units.object.keys(), units.object.values()) |k, b| {
            try t.expectEqualStrings(w.target, val.getStr(b, "triple").?);
            try t.expectEqualStrings(k[std.mem.indexOfScalar(u8, k, ':').? + 1 ..], try val.contentId(a, b, 10));
            try t.expect(val.get(table_units, k) == null);
        }
        // the members' roots name the same units, under their ids for this target
        for ([_][]const u8{ "build", "test", "release" }) |verb| {
            const roots = val.get(val.get(val.get(val.get(w.got, "members").?, "hello").?, verb).?, "roots").?;
            try t.expectEqual(@as(usize, 1), roots.array.items.len);
            try t.expect(val.get(units, roots.array.items[0].string) != null);
        }
    }
    // the same unit for linux-arm64 and for macos-arm64 has two ids
    for (val.get(arm, "units").?.object.keys()) |k| try t.expect(val.get(val.get(mac, "units").?, k) == null);
}

// ---- a member with a build script: a unit for the host and units for the target ---------------------------------

const profile_dev =
    "{\"name\":\"dev\",\"opt_level\":\"0\",\"lto\":\"false\",\"codegen_backend\":null,\"codegen_units\":null,\"debuginfo\":2," ++
    "\"split_debuginfo\":null,\"debug_assertions\":true,\"overflow_checks\":true,\"rpath\":false,\"incremental\":false," ++
    "\"panic\":\"unwind\",\"strip\":{\"deferred\":\"None\"}}";

const lock_app = "version = 4\n\n[[package]]\nname = \"app\"\nversion = \"0.1.0\"\n";

const Env = struct {
    ar: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,
    root: []const u8,

    /// A workspace on disk: member `app`, a library with a build script.
    fn create() !Env {
        var e = Env{ .ar = std.heap.ArenaAllocator.init(t.allocator), .tmp = std.testing.tmpDir(.{}), .root = "" };
        try e.tmp.dir.makePath("crates/app/src");
        try e.tmp.dir.writeFile(.{ .sub_path = "Cargo.toml", .data = "[workspace]\nmembers = [\"crates/app\"]\n" });
        try e.tmp.dir.writeFile(.{ .sub_path = "Cargo.lock", .data = lock_app });
        try e.tmp.dir.writeFile(.{ .sub_path = "crates/app/Cargo.toml", .data = "[package]\nname = \"app\"\nversion = \"0.1.0\"\nedition = \"2021\"\n" });
        try e.tmp.dir.writeFile(.{ .sub_path = "rust-toolchain.toml", .data = "[toolchain]\nchannel = \"1.95.0\"\n" });
        e.root = try e.tmp.dir.realpathAlloc(e.ar.allocator(), ".");
        return e;
    }
    fn deinit(e: *Env) void {
        e.tmp.cleanup();
        e.ar.deinit();
    }
    fn a(e: *Env) std.mem.Allocator {
        return e.ar.allocator();
    }

    /// One unit of `app`: its target (`kind`, `name`, the root file), the platform (`null` for a unit cargo builds for the host) and
    /// the dependency edges.
    fn unit(e: *Env, kind: []const u8, name: []const u8, file: []const u8, platform: []const u8, mode: []const u8, deps: []const u8) ![]const u8 {
        const ctypes = if (std.mem.eql(u8, kind, "lib")) "lib" else "bin";
        return std.fmt.allocPrint(e.a(), "{{\"pkg_id\":\"path+file://{s}/crates/app#0.1.0\",\"target\":{{\"kind\":[\"{s}\"],\"crate_types\":[\"{s}\"],\"name\":\"{s}\"," ++
            "\"src_path\":\"{s}/crates/app/{s}\",\"edition\":\"2021\",\"doctest\":false,\"test\":false}},\"profile\":{s},\"platform\":{s}," ++
            "\"mode\":\"{s}\",\"features\":[],\"dependencies\":{s}}}", .{ e.root, kind, ctypes, name, e.root, file, profile_dev, platform, mode, deps });
    }

    /// What `cargo build -p app --target triple --unit-graph` prints for app: the build script compiled for the host, its run and the
    /// library for the target.
    fn graph(e: *Env, triple: []const u8) ![]const u8 {
        const plat = try std.fmt.allocPrint(e.a(), "\"{s}\"", .{triple});
        const edge = "[{{\"index\":{d},\"extern_crate_name\":\"build_script_build\",\"public\":false,\"noprelude\":false}}]";
        const graph_units = [_][]const u8{
            try e.unit("custom-build", "build-script-build", "build.rs", "null", "build", "[]"),
            try e.unit("custom-build", "build-script-build", "build.rs", plat, "run-custom-build", try std.fmt.allocPrint(e.a(), edge, .{0})),
            try e.unit("lib", "app", "src/lib.rs", plat, "build", try std.fmt.allocPrint(e.a(), edge, .{1})),
        };
        return std.fmt.allocPrint(e.a(), "{{\"version\":1,\"units\":[{s}],\"roots\":[2]}}", .{try std.mem.join(e.a(), ",", &graph_units)});
    }

    /// units.json of app's graph made for `target`, by `cargo units --host host --target target`, parsed.
    fn units(e: *Env, host: []const u8, target: []const u8) !Value {
        var d = Diag.init(e.a());
        const gs = [_]unitgen.GraphIn{.{ .scope = "app", .verb = "build", .json = try e.graph(target) }};
        const out = try cargo_units.generate(e.a(), &d, .{ .shape = e.root, .graphs = &gs, .pins = fx.pins, .host = host, .target = target });
        return parse(e.a(), out.text);
    }
};

/// The id of the unit of app in `mode` on `side`.
fn idOf(got: Value, mode: []const u8, side: []const u8) []const u8 {
    for (val.get(got, "units").?.object.keys(), val.get(got, "units").?.object.values()) |k, u| {
        if (std.mem.eql(u8, val.getStr(u, "mode").?, mode) and std.mem.eql(u8, val.getStr(u, "side").?, side)) return k;
    }
    unreachable;
}

test "platforms: a unit id differs where the triple differs: the target's units have an id per target, the build script compiled for the host keeps one" {
    var e = try Env.create();
    defer e.deinit();
    const x86 = try e.units(x86_64_linux, x86_64_linux);
    const arm = try e.units(x86_64_linux, arm64_linux);
    const mac = try e.units(x86_64_linux, arm64_macos);
    const all = [_]Value{ x86, arm, mac };
    for (all) |got| try t.expectEqual(@as(usize, 3), val.get(got, "units").?.object.count());

    // the library and the build script's run are built for the target: three targets, three ids each
    for ([_][]const u8{ "build", "run-custom-build" }) |mode| {
        const ids = [_][]const u8{ idOf(x86, mode, "target"), idOf(arm, mode, "target"), idOf(mac, mode, "target") };
        for (ids, 0..) |x, i| for (ids[i + 1 ..]) |y| try t.expect(!std.mem.eql(u8, x, y));
    }
    // the build script is compiled for the host, the same for every target: one id, one body, with no triple (the host is the table's)
    const script = idOf(x86, "build", "exec");
    for (all) |got| {
        try t.expectEqualStrings(script, idOf(got, "build", "exec"));
        try t.expect(val.get(val.get(val.get(got, "units").?, script).?, "triple") == null);
    }
    try t.expect(val.eql(val.get(val.get(x86, "units").?, script).?, val.get(val.get(mac, "units").?, script).?));
    // the library's edge is to the run of its own target
    const lib = val.get(val.get(arm, "units").?, idOf(arm, "build", "target")).?;
    try t.expectEqualStrings(idOf(arm, "run-custom-build", "target"), val.get(lib, "deps").?.array.items[0].array.items[1].string);
}

test "platforms: --host is the triple of the units built for the host: another host gives the build script another id, and names it in the body" {
    var e = try Env.create();
    defer e.deinit();
    const on_x86 = try e.units(x86_64_linux, arm64_macos);
    const on_mac = try e.units(arm64_macos, arm64_macos);
    try t.expectEqualStrings(arm64_macos, val.getStr(on_mac, "host").?);
    const script = idOf(on_mac, "build", "exec");
    try t.expect(!std.mem.eql(u8, idOf(on_x86, "build", "exec"), script));
    try t.expectEqualStrings(arm64_macos, val.getStr(val.get(val.get(on_mac, "units").?, script).?, "triple").?);
    // the target's units do not depend on where the host is, but the run depends on the script, so its id moves with it
    try t.expectEqualStrings(val.getStr(val.get(val.get(on_x86, "units").?, idOf(on_x86, "run-custom-build", "target")).?, "triple").?, arm64_macos);
    try t.expect(!std.mem.eql(u8, idOf(on_x86, "run-custom-build", "target"), idOf(on_mac, "run-custom-build", "target")));
}

test "platforms: a graph made for another target than --target is refused naming the unit, both triples and the fix; nothing is written" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const p = try fixture(h);
    const graphs = try graphsFor(h, p, "linux_arm64", arm64_linux);
    // --target left out is x86_64-unknown-linux-gnu
    const cases = [_][]const []const u8{
        &.{ "cargo", "units", "--graphs", graphs, "--shape", p.shape, "--pins", p.pins, "--out", "units.json" },
        &.{ "cargo", "units", "--graphs", graphs, "--shape", p.shape, "--pins", p.pins, "--target", arm64_macos, "--out", "units.json" },
    };
    const wants = [_][]const u8{ x86_64_linux, arm64_macos };
    for (cases, wants) |argv, want| {
        const r = h.run(argv);
        try t.expectEqual(@as(u8, 1), r.code);
        try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "buildrules: unitgen: hello 0.1.0: the graph hello:build has a unit for {s}, and the target is {s}: make the graphs with `cargo graph --target {s}`\n", .{ arm64_linux, want, want }), r.err);
        try t.expect(!h.has("units.json"));
    }
    // a platform that is not a triple at all
    const odd = try graphsFor(h, p, "odd", "x");
    try h.put("graphs_odd/hello.build.json", try std.mem.replaceOwned(u8, h.a(), h.read("graphs_odd/hello.build.json"), "\"platform\":\"x\"", "\"platform\":7"));
    const r = h.run(&.{ "cargo", "units", "--graphs", odd, "--shape", p.shape, "--pins", p.pins, "--out", "units.json" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: unitgen: hello 0.1.0: the graph hello:build has a unit for a platform that is not a triple, and the target is x86_64-unknown-linux-gnu: make the graphs with `cargo graph --target x86_64-unknown-linux-gnu`\n", r.err);
    try t.expect(!h.has("units.json"));
}

test "platforms: --host and --target without a value are usage errors (exit 2), and nothing is written" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const p = try fixture(h);
    const graphs = try graphsFor(h, p, "linux_x86_64", x86_64_linux);
    for ([_][]const u8{ "--host", "--target" }) |flag| {
        const r = h.run(&.{ "cargo", "units", "--graphs", graphs, "--shape", p.shape, "--pins", p.pins, "--out", "units.json", flag });
        try t.expectEqual(@as(u8, 2), r.code);
        try t.expectEqualStrings(try std.fmt.allocPrint(h.a(), "buildrules: cargo units: {s} needs a value\n", .{flag}), r.err);
        try t.expect(!h.has("units.json"));
    }
}
