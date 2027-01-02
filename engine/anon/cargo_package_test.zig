//! The derived form of `cargo_package` (rules/rust/derived.bzl; docs/design/cargo-units.md, sections 3.6 and 4, and section 5, task 7):
//! `:lib`, `:bin`, `:debug` and `:release` of a member, each a dynamic step over units.json that asks for one anon `cargo_unit` per unit.
//!
//! The tests here build a workspace written here: each refusal of the step, a unit of one member another member needs, an override, and the
//! key `cargo_units`. The example workspaces, each step held to the table form's, are examples/cargo_examples_test.zig's: they are other
//! cells of this repository, which a repository that has buildrules as an external cell does not have, so a package that names them does
//! not load there, and this module is a part of the command line, which such a repository builds.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dynamic = @import("dynamic");
const cargo_kit = @import("cargo_kit_test.zig");
const kit = cargo_kit.kit;
const t = std.testing;

const Sources = cargo_kit.Sources;
const common = cargo_kit.common;
const compiles = cargo_kit.compiles;
const compilesOf = cargo_kit.compilesOf;
const doneRecords = cargo_kit.doneRecords;
const rulesToml = cargo_kit.rulesToml;

/// A unit body as units.json has it (cli/src/cargo_units.zig), the fields `cargo_unit_attrs` reads: `extra` (JSON members, each
/// followed by a comma) before the profile.
fn unitJson(comptime crate: []const u8, comptime source: []const u8, comptime kind: []const u8, comptime mode: []const u8, comptime extra: []const u8) []const u8 {
    return "{\"crate\": \"" ++ crate ++ "\", \"version\": \"0.1.0\", \"source\": \"" ++ source ++ "\", \"target_kind\": [\"" ++ kind ++ "\"], " ++
        "\"target_name\": \"" ++ crate ++ "\", \"crate_types\": [\"" ++ (if (std.mem.eql(u8, kind, "lib")) "lib" else "bin") ++ "\"], \"mode\": \"" ++ mode ++ "\", " ++
        "\"side\": \"" ++ (if (std.mem.eql(u8, kind, "custom-build")) "host" else "target") ++ "\", \"edition\": \"2021\", \"crate_root\": \"" ++
        (if (std.mem.eql(u8, kind, "custom-build")) "build.rs" else if (std.mem.eql(u8, kind, "bin")) "src/main.rs" else if (std.mem.eql(u8, kind, "test")) "tests/" ++ crate ++ ".rs" else "src/lib.rs") ++ "\", \"cfgs\": [], " ++ extra ++
        "\"profile\": {\"lto\": \"false\", \"codegen_backend\": null, \"rpath\": false, \"incremental\": false, \"strip\": \"none\", \"opt_level\": \"0\", " ++
        "\"debuginfo\": 2, \"debug_assertions\": true, \"overflow_checks\": true, \"panic\": \"unwind\", \"codegen_units\": null}}";
}

/// The units.json of a workspace of two members, `a` (crates/a) and `b` (crates/b): `a`'s library depends on `b`'s and on the registry
/// crate `reg`, whose build script and its run an override may drop; `b` has a binary too. `a` has two tests, of its library and an
/// integration test, both of the name `a` (a test may name the integration test otherwise, `Small.integration_target`); `b` has none.
/// `{refused}`, `{overrides}`, `{schema}`, `{rustc}`, `{postgres}` and `{test_timeouts}` (members of `a`'s row) are filled by each test.
const small_units =
    "{\"schema\": {schema}, \"rustc\": \"{rustc}\", \"toolchain\": {}, \"workspace\": {}, " ++
    "\"packages\": {\"a\": " ++ row_a ++ ", \"b\": " ++ row_b ++ "}, " ++
    "\"members\": {\"a\": {\"build\": {\"roots\": [\"a-0.1.0:aaaaaaaaaa\"], \"units\": []}, \"release\": {\"roots\": [\"a-0.1.0:aaaaaaaaaa\"], \"units\": []}, " ++
    "\"test\": {\"roots\": [\"a-0.1.0:eeeeeeeeee\", \"a-0.1.0:dddddddddd\", \"a-0.1.0:aaaaaaaaaa\"], \"units\": []}}, " ++
    "\"b\": {\"build\": {\"roots\": [\"b-0.1.0:bbbbbbbbbb\", \"b-0.1.0:cccccccccc\"], \"units\": []}, \"release\": {\"roots\": [\"b-0.1.0:bbbbbbbbbb\"], \"units\": []}, " ++
    "\"test\": {\"roots\": [\"b-0.1.0:bbbbbbbbbb\"], \"units\": []}}}, " ++
    "\"units\": {" ++
    "\"a-0.1.0:aaaaaaaaaa\": " ++ unitJson("a", "path", "lib", "build", "\"path\": \"crates/a\", \"deps\": [[\"b\", \"b-0.1.0:bbbbbbbbbb\"], [\"reg\", \"reg-0.1.0:1111111111\"]], ") ++ ", " ++
    "\"a-0.1.0:dddddddddd\": " ++ unitJson("a", "path", "lib", "test", "\"path\": \"crates/a\", \"deps\": [[\"b\", \"b-0.1.0:bbbbbbbbbb\"], [\"reg\", \"reg-0.1.0:1111111111\"]], ") ++ ", " ++
    "\"a-0.1.0:eeeeeeeeee\": " ++ unitJson("a", "path", "test", "test", "\"path\": \"crates/a\", \"deps\": [[\"a\", \"a-0.1.0:aaaaaaaaaa\"]], ") ++ ", " ++
    "\"b-0.1.0:bbbbbbbbbb\": " ++ unitJson("b", "path", "lib", "build", "\"path\": \"crates/b\", \"deps\": [], ") ++ ", " ++
    "\"b-0.1.0:cccccccccc\": " ++ unitJson("b", "path", "bin", "build", "\"path\": \"crates/b\", \"deps\": [[\"b\", \"b-0.1.0:bbbbbbbbbb\"]], ") ++ ", " ++
    "\"reg-0.1.0:1111111111\": " ++ unitJson("reg", "registry", "lib", "build", "\"sha256\": \"" ++ ("ab" ** 32) ++ "\", \"deps\": [[\"build_script_build\", \"reg-0.1.0:3333333333\"]], ") ++ ", " ++
    "\"reg-0.1.0:2222222222\": " ++ unitJson("reg", "registry", "custom-build", "build", "\"sha256\": \"" ++ ("ab" ** 32) ++ "\", \"deps\": [], ") ++ ", " ++
    "\"reg-0.1.0:3333333333\": " ++ unitJson("reg", "registry", "custom-build", "run-custom-build", "\"sha256\": \"" ++ ("ab" ** 32) ++ "\", \"deps\": [[\"build_script_build\", \"reg-0.1.0:2222222222\"]], ") ++
    "}, \"refused\": {refused}, " ++
    "\"sources\": {\"reg-0.1.0\": {\"url\": \"https://example.com/reg-0.1.0.crate\", \"sha256\": \"" ++ ("ab" ** 32) ++ "\"}}, " ++
    "\"overrides\": {overrides}}\n";

const row_a = "{\"path\": \"crates/a\", \"check_cfg\": [], \"lints\": {\"rust\": [], \"clippy\": []}, \"deny_warnings\": false, \"actions\": {}{postgres}{test_timeouts}}";

const row_b = "{\"path\": \"crates/b\", \"check_cfg\": [\"--check-cfg\", \"cfg(b)\"], \"lints\": {\"rust\": [], \"clippy\": []}, \"deny_warnings\": false, \"actions\": {}}";

/// What a test of the small workspace changes: units.json's fields, the members `:cargo_members` lists, the value of `cargo_units`, the
/// arguments of each member's line and the files `a` has besides its sources.
pub const Small = struct {
    schema: []const u8 = "1",
    rustc: []const u8 = "1.95.0",
    refused: []const u8 = "{}",
    overrides: []const u8 = "{}",
    postgres: []const u8 = "",
    test_timeouts: []const u8 = "",
    /// The target name of `a`'s integration test (`a-0.1.0:eeeeeeeeee`), which is `a`, as its library's.
    integration_target: []const u8 = "a",
    members: []const u8 = "[\"crates/a\", \"crates/b\"]",
    form: []const u8 = "dynamic",
    a_args: []const u8 = "",
    b_args: []const u8 = "extra_srcs = [\"data/b.txt\"]",
    a_files: []const [2][]const u8 = &.{},
};

/// The build file of a member of the small workspace whose line has the arguments `args`.
fn smallMember(a: Allocator, args: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, a, small_member, "{args}", if (args.len == 0) "" else try std.fmt.allocPrint(a, ", {s}", .{args}));
}

/// A member's build file of the small workspace: `small_member` of testing.bzl (a build file has no `if`), which declares the derived
/// form when `cargo_units` says so, else a target `:lib` that says `table`.
const small_member =
    \\load("//:testing.bzl", "small_member")
    \\
    \\small_member(third_party = "//third_party/buildrules"{args})
    \\
;

pub fn smallFixture(a: Allocator, f: *kit.Fixture, s: Small) !void {
    var files: std.ArrayList([2][]const u8) = .empty;
    try smallFiles(a, &files, s);
    try f.initRules(a, try rulesToml(a, s.form), files.items, true);
}

/// The files of the small workspace of `s`.
fn smallFiles(a: Allocator, files: *std.ArrayList([2][]const u8), s: Small) !void {
    try common(a, files);
    var units: []const u8 = small_units;
    for ([_][2][]const u8{ .{ "{schema}", s.schema }, .{ "{rustc}", s.rustc }, .{ "{refused}", s.refused }, .{ "{overrides}", s.overrides }, .{ "{postgres}", s.postgres }, .{ "{test_timeouts}", s.test_timeouts } }) |r|
        units = try std.mem.replaceOwned(u8, a, units, r[0], r[1]);
    // The one unit of the kind `test` is `a`'s integration test.
    units = try std.mem.replaceOwned(u8, a, units, "\"target_kind\": [\"test\"], \"target_name\": \"a\"", try std.fmt.allocPrint(a, "\"target_kind\": [\"test\"], \"target_name\": \"{s}\"", .{s.integration_target}));
    try files.appendSlice(a, &.{
        .{ "units.json", units },
        .{ "RULES", try std.fmt.allocPrint(a,
            \\load("@buildrules//rules/rust:derived.bzl", "cargo_members")
            \\load("//:testing.bzl", "two_outputs", "units_file")
            \\
            \\two_outputs(name = "two", visibility = ["PUBLIC"])
            \\units_file(name = "units", src = "units.json", visibility = ["PUBLIC"])
            \\cargo_members(name = "cargo_members", ws = "", members = {s})
            \\
        , .{s.members}) },
        .{ "crates/a/RULES", try smallMember(a, s.a_args) },
        .{ "crates/a/BUCK", "" },
        .{ "crates/a/Cargo.toml", "" },
        .{ "crates/a/src/lib.rs", "" },
        .{ "crates/a/tests/a.rs", "" },
        .{ "crates/b/RULES", try smallMember(a, s.b_args) },
        .{ "crates/b/BUCK", "" },
        .{ "crates/b/Cargo.toml", "" },
        .{ "crates/b/src/lib.rs", "" },
        .{ "crates/b/src/main.rs", "" },
        .{ "crates/b/data/b.txt", "" },
        .{ "crates/b/target/debug/stale.rlib", "" },
    });
    try files.appendSlice(a, s.a_files);
}

/// The compile and run actions of the step of `label` in the small workspace of `s`, or the step's failure, `error: <message>`.
fn smallCompiles(a: Allocator, s: Small, label: []const u8) !union(enum) { compiles: std.StringArrayHashMapUnmanaged([]const u8), failure: []const u8 } {
    var f: kit.Fixture = undefined;
    try smallFixture(a, &f, s);
    defer f.deinit();
    const d = f.analyse(label) catch |e| switch (e) {
        error.AnalysisFailed => return .{ .failure = try a.dupe(u8, f.failure.message) },
        error.Refused => return .{ .failure = f.graph.message },
        else => return e,
    };
    var sources: Sources = .{ .f = &f };
    const o = dynamic.step(a, d.pending[0], sources.contents(), &f.failure) catch |e| switch (e) {
        error.AnalysisFailed => return .{ .failure = try a.dupe(u8, f.failure.message) },
        else => return e,
    };
    var got: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    try compilesOf(a, try doneRecords(label, o), &got);
    return .{ .compiles = got };
}

/// The compile and run actions of the step of `label` in the small workspace of `s`; a failure shows its message.
fn smallStep(a: Allocator, s: Small, label: []const u8) !std.StringArrayHashMapUnmanaged([]const u8) {
    return switch (try smallCompiles(a, s, label)) {
        .compiles => |c| c,
        .failure => |m| {
            std.debug.print("{s}: {s}\n", .{ label, m });
            return error.TestUnexpectedFailure;
        },
    };
}

/// Expects the step of `label` in the small workspace of `s` to fail with `message`.
pub fn expectStepRefused(s: Small, label: []const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    switch (try smallCompiles(arena.allocator(), s, label)) {
        .failure => |m| try t.expectEqualStrings(message, m),
        .compiles => return error.TestExpectedRefusal,
    }
}

test "cargo_package derived: a unit of another member is asked for with that member's line, and is the unit that member's own target asks for (defect: its extra sources or its package's flags left out, two units where there is one)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const from_a = try smallStep(a, .{}, "//crates/a:lib");
    const from_b = try smallStep(a, .{}, "//crates/b:lib");
    const key = "rustc b-0.1.0_bbbbbbbbbb";
    try t.expectEqualStrings(from_b.get(key).?, from_a.get(key).?);
    // b's extra source and its row's flags are in the unit, its stale target/ and Cargo.toml are not.
    try t.expect(std.mem.indexOf(u8, from_a.get(key).?, "in crates/b/data/b.txt\n") != null);
    try t.expect(std.mem.indexOf(u8, from_a.get(key).?, "arg cfg(b)\n") != null);
    try t.expect(std.mem.indexOf(u8, from_a.get(key).?, "target/debug") == null);
    try t.expect(std.mem.indexOf(u8, from_a.get(key).?, "Cargo.toml") == null);
    // a's library depends on b's and on the registry crate, whose build script runs.
    try t.expect(from_a.contains("rustc a-0.1.0_aaaaaaaaaa"));
    try t.expect(from_a.contains("build_script reg-0.1.0_3333333333"));
    try t.expect(from_a.contains("crate_unpack reg-0.1.0"));
}

test "cargo_package derived: :bin holds the binaries and :lib the library, each step its own roots (defect: a step given another's roots)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bin = try smallStep(a, .{}, "//crates/b:bin");
    try t.expect(bin.contains("rustc b-0.1.0_cccccccccc"));
    const lib = try smallStep(a, .{}, "//crates/b:lib");
    try t.expect(!lib.contains("rustc b-0.1.0_cccccccccc"));
    try t.expect(lib.contains("rustc b-0.1.0_bbbbbbbbbb"));
    // `:release` takes the release roots: b's library alone.
    const release = try smallStep(a, .{}, "//crates/b:release");
    try t.expectEqual(@as(usize, 1), release.count());
}

test "cargo_package derived: an override's drop_build_script leaves out the crate's build script and its run, and its patch reaches the crate's sources (defect: the script built, or the patch lost)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try smallStep(a, .{ .overrides = "{\"reg 0.1.0\": {\"why\": \"w\", \"drop_build_script\": true, \"patch\": {\"sub\": [{\"file\": \"src/lib.rs\", \"from\": \"x\", \"to\": \"y\"}]}}}" }, "//crates/a:lib");
    try t.expect(!got.contains("build_script reg-0.1.0_3333333333"));
    try t.expect(!got.contains("rustc reg-0.1.0_2222222222"));
    try t.expect(got.contains("crate_patch reg-0.1.0"));
    try t.expect(std.mem.indexOf(u8, got.get("rustc reg-0.1.0_1111111111").?, "--br-run") == null);
}

test "cargo_package derived: a unit units.json refuses fails the target that needs it, naming the unit and the refusal, and not one that does not (defect: built, or every target failed)" {
    const s: Small = .{ .refused = "{\"reg-0.1.0:1111111111\": \"lto=fat is not in v0\"}" };
    try expectStepRefused(s, "//crates/a:lib", "fail: root//crates/a:lib: needs the unit reg-0.1.0:1111111111, which units.json refuses: lto=fat is not in v0");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expect((try smallCompiles(arena.allocator(), s, "//crates/b:lib")) == .compiles);
}

test "cargo_package derived: the step refuses, by name, a member units.json does not have, another schema, an unpinned Rust, a member :cargo_members does not list and an override's native_deps (defect: a silent other answer)" {
    try expectStepRefused(.{ .members = "[\"crates/a\"]" }, "//crates/a:lib", "fail: root//crates/a:lib: the unit b-0.1.0:bbbbbbbbbb is of the member crates/b, which the workspace's :cargo_members does not list (cargo_workspace's `members`)");
    try expectStepRefused(.{ .schema = "2" }, "//crates/a:lib", "fail: root//crates/a:lib: units.json has schema 2; this rule reads schema 1 (cli/src/cargo_units.zig)");
    try expectStepRefused(.{ .rustc = "1.2.3" }, "//crates/a:lib", "fail: root//crates/a:lib: units.json was made for rustc 1.2.3, which rules/rust/pins.bzl does not pin (it pins 1.85.0, 1.95.0): the derived form builds with a pinned release (a release of buildrules-pins.toml is the table form's; docs/design/cargo-units.md, question 8)");
    try expectStepRefused(.{ .overrides = "{\"reg 0.1.0\": {\"why\": \"w\", \"native_deps\": [\"//native:z\"]}}" }, "//crates/a:lib", "fail: root//crates/a:lib: the unit reg-0.1.0:1111111111 links the native_deps of its override (//native:z), labels a step cannot depend on: not in the derived form");
}

test "cargo_package derived: a member directory units.json does not name fails its targets, naming it and the members units.json has (defect: an empty build)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    var files: std.ArrayList([2][]const u8) = .empty;
    try smallFiles(a, &files, .{});
    try files.appendSlice(a, &.{
        .{ "crates/new/RULES", try std.mem.replaceOwned(u8, a, small_member, "{args}", "") },
        .{ "crates/new/BUCK", "" },
    });
    try f.initRules(a, try rulesToml(a, "dynamic"), files.items, true);
    defer f.deinit();
    const d = try f.analyse("//crates/new:debug");
    var sources: Sources = .{ .f = &f };
    try t.expectError(error.AnalysisFailed, dynamic.step(a, d.pending[0], sources.contents(), &f.failure));
    try t.expectEqualStrings("fail: root//crates/new:debug: crates/new is not a member in units.json (its members: crates/a, crates/b)", f.failure.message);
}

test "cargo_package derived: the key cargo_units chooses the form from one build file, `table` naming no derived target and another value refused naming the forms (defect: the key not read, or a value taken as a form)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{ .{ "dynamic", "_cargo_member" }, .{ "table", "units_file" } }) |c| {
        var f: kit.Fixture = undefined;
        try smallFixture(a, &f, .{ .form = c[0] });
        defer f.deinit();
        const d = try f.analyse("//crates/a:lib");
        try t.expectEqualStrings(c[1], d.node.node.rule.name.?);
    }
    var f: kit.Fixture = undefined;
    try smallFixture(a, &f, .{ .form = "derived" });
    defer f.deinit();
    try t.expectError(error.Refused, f.analyse("//crates/a:lib"));
    try t.expect(std.mem.indexOf(u8, f.graph.message, "cargo_units = derived: the form of cargo_package is one of table, dynamic (docs/design/cargo-units.md, section 4)") != null);
}

test "cargo_package derived: a third_party that is not the workspace's generated package, or a member outside the workspace, is refused by name (defect: a workspace guessed)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{
        .{ "//vendor", "cargo_package: third_party = //vendor: the derived form finds the workspace as the package above //<workspace>/third_party/buildrules" },
        .{ "//ws/third_party/buildrules", "cargo_package: the member crates/a is not in the workspace ws (third_party = //ws/third_party/buildrules)" },
    }) |c| {
        var files: std.ArrayList([2][]const u8) = .empty;
        try smallFiles(a, &files, .{});
        for (files.items) |*x| if (std.mem.eql(u8, x[0], "crates/a/RULES")) {
            x[1] = try std.mem.replaceOwned(u8, a, x[1], "\"//third_party/buildrules\"", "\"" ++ c[0] ++ "\"");
        };
        var f: kit.Fixture = undefined;
        try f.initRules(a, try rulesToml(a, "dynamic"), files.items, true);
        defer f.deinit();
        try t.expectError(error.Refused, f.analyse("//crates/a:lib"));
        try t.expect(std.mem.indexOf(u8, f.graph.message, c[1]) != null);
    }
}

test "cargo_package derived: a workspace that does not list its members is refused by name under the derived form (defect: every member target fails on a missing :cargo_members)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try smallFixture(a, &f, .{ .members = "None" });
    defer f.deinit();
    try t.expectError(error.Refused, f.analyse("//crates/a:lib"));
    try t.expect(std.mem.indexOf(u8, f.graph.message, "cargo_workspace: the derived form (cargo_units = dynamic) needs the workspace's members: give `members`, as Cargo.toml's [workspace] lists them") != null);
}

test "cargo_package derived: an extra source that names a target with other than one output is refused by name, from any member's target (defect: the first output taken, or the target passed on)" {
    try expectStepRefused(.{ .b_args = "extra_srcs = [\"//:two\"]" }, "//crates/a:lib", "fail: root//crates/b:sources: extra_srcs names root//:two, which has 2 default outputs; an extra source is one file or directory");
}
