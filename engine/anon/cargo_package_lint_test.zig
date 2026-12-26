//! The derived form of `cargo_package`, its checks (rules/rust/derived.bzl; docs/design/cargo-units.md, section 5, task 8b): `:lint`,
//! `:typecheck` and `:flycheck` of a member, each a dynamic step over units.json that asks for a twin of each of the member's units that
//! `cargo clippy -p <member> --all-targets` checks, and `:fmt`, a dynamic step that asks for one `rustfmt_check` over the roots
//! `cargo fmt -p <member>` hands rustfmt.
//!
//! The tests here are over a member written here: what each target runs on the defect it is for. These tests analyse in a repository in
//! memory with a fake toolchain and run no action, so a test here holds the command a target runs and what it reads, not its exit: a clippy warning is denied
//! by `:lint` (clippy-driver under `-D warnings`) and passed by `:typecheck` (the pinned rustc alone); a type error in code only a test
//! target compiles is checked by `:typecheck` (`--test`); a file rustfmt would change, reached by `mod`, is read by `:fmt`'s
//! `rustfmt --check`. That those commands are red on such files is held by ci/negative.bzl's FAULTY rows (`lint_of_a_clippy_warning`,
//! `typecheck_of_a_type_error_in_its_tests`, `fmt_of_a_badly_formatted_module`), which run the same rules. And each refusal of the steps.
//! The example workspaces, each check held to the table form's, are examples/cargo_lint_examples_test.zig's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const actions = @import("actions");
const dynamic = @import("dynamic");
const cargo_kit = @import("cargo_kit_test.zig");
const kit = cargo_kit.kit;
const record = actions.record;
const t = std.testing;

const checks = cargo_kit.checks;
const rustfmtRuns = cargo_kit.rustfmtRuns;

/// The text of a run action, as cargo_kit_test.zig's `compilesOf` writes it: its executable, arguments and environment, and its
/// inputs sorted, each path `plain`.
fn runText(a: Allocator, r: record.Record) ![]const u8 {
    const x = r.payload.run;
    var text: std.ArrayList(u8) = .empty;
    for (x.exe) |s| try text.print(a, "exe {s}\n", .{try cargo_kit.plain(a, s)});
    for (x.arguments) |s| try text.print(a, "arg {s}\n", .{try cargo_kit.plain(a, s)});
    for (x.env) |p| try text.print(a, "env {s}={s}\n", .{ p.key, try cargo_kit.plain(a, p.value) });
    var ins: std.ArrayList([]const u8) = .empty;
    for (r.inputs) |in| try ins.append(a, try cargo_kit.plain(a, cargo_kit.inputPath(in)));
    std.mem.sort([]const u8, ins.items, {}, cargo_kit.lessStr);
    for (ins.items) |in| try text.print(a, "in {s}\n", .{in});
    return text.items;
}

/// A unit body as units.json has it (cli/src/cargo_units.zig), the fields `cargo_unit_attrs` reads; `extra` (JSON members, each
/// followed by a comma) before the profile.
fn unitJson(comptime crate: []const u8, comptime target: []const u8, comptime source: []const u8, comptime kind: []const u8, comptime mode: []const u8, comptime root: []const u8, comptime edition: []const u8, comptime extra: []const u8) []const u8 {
    return "{\"crate\": \"" ++ crate ++ "\", \"version\": \"0.1.0\", \"source\": \"" ++ source ++ "\", \"target_kind\": [\"" ++ kind ++ "\"], " ++
        "\"target_name\": \"" ++ target ++ "\", \"crate_types\": [\"" ++ (if (std.mem.eql(u8, kind, "lib")) "lib" else "bin") ++ "\"], \"mode\": \"" ++ mode ++ "\", " ++
        "\"side\": \"" ++ (if (std.mem.eql(u8, kind, "custom-build")) "host" else "target") ++ "\", \"edition\": \"" ++ edition ++ "\", \"crate_root\": \"" ++
        root ++ "\", \"cfgs\": [], " ++ extra ++
        "\"profile\": {\"lto\": \"false\", \"codegen_backend\": null, \"rpath\": false, \"incremental\": false, \"strip\": \"none\", \"opt_level\": \"0\", " ++
        "\"debuginfo\": 2, \"debug_assertions\": true, \"overflow_checks\": true, \"panic\": \"unwind\", \"codegen_units\": null}}";
}

const sha = "\"sha256\": \"" ++ ("ab" ** 32) ++ "\", ";

/// The units.json of a workspace of one member, `a` (crates/a): its library (edition 2021), which its build script's run and the
/// registry crate `reg` build; the library's test target, which needs the registry crate `dev` too (a dev-dependency); and an
/// integration test `tests/it.rs` of edition 2018. `{refused}` is filled by each test.
const units_src =
    "{\"schema\": 1, \"rustc\": \"1.95.0\", \"toolchain\": {}, \"workspace\": {}, " ++
    "\"packages\": {\"a\": {\"path\": \"crates/a\", \"check_cfg\": [], \"lints\": {\"rust\": [], \"clippy\": [\"-W\", \"clippy::pedantic\"]}, \"deny_warnings\": true, \"actions\": {}}}, " ++
    "\"members\": {\"a\": {\"build\": {\"roots\": [\"a-0.1.0:aaaaaaaaaa\"], \"units\": []}, " ++
    "\"test\": {\"roots\": [\"a-0.1.0:dddddddddd\", \"a-0.1.0:eeeeeeeeee\"], \"units\": []}, \"release\": {\"roots\": [\"a-0.1.0:aaaaaaaaaa\"], \"units\": []}}}, " ++
    "\"units\": {" ++
    "\"a-0.1.0:aaaaaaaaaa\": " ++ unitJson("a", "a", "path", "lib", "build", "src/lib.rs", "2021", "\"path\": \"crates/a\", \"deps\": [[\"build_script_build\", \"a-0.1.0:6666666666\"], [\"reg\", \"reg-0.1.0:1111111111\"]], ") ++ ", " ++
    "\"a-0.1.0:dddddddddd\": " ++ unitJson("a", "a", "path", "lib", "test", "src/lib.rs", "2021", "\"path\": \"crates/a\", \"deps\": [[\"build_script_build\", \"a-0.1.0:6666666666\"], [\"dev\", \"dev-0.1.0:4444444444\"], [\"reg\", \"reg-0.1.0:1111111111\"]], ") ++ ", " ++
    "\"a-0.1.0:eeeeeeeeee\": " ++ unitJson("a", "it", "path", "test", "test", "tests/it.rs", "2018", "\"path\": \"crates/a\", \"deps\": [[\"a\", \"a-0.1.0:aaaaaaaaaa\"]], ") ++ ", " ++
    "\"a-0.1.0:5555555555\": " ++ unitJson("a", "build-script-build", "path", "custom-build", "build", "build.rs", "2021", "\"path\": \"crates/a\", \"deps\": [], ") ++ ", " ++
    "\"a-0.1.0:6666666666\": " ++ unitJson("a", "build-script-build", "path", "custom-build", "run-custom-build", "build.rs", "2021", "\"path\": \"crates/a\", \"deps\": [[\"build_script_build\", \"a-0.1.0:5555555555\"]], ") ++ ", " ++
    "\"reg-0.1.0:1111111111\": " ++ unitJson("reg", "reg", "registry", "lib", "build", "src/lib.rs", "2021", sha ++ "\"deps\": [], ") ++ ", " ++
    "\"dev-0.1.0:4444444444\": " ++ unitJson("dev", "dev", "registry", "lib", "build", "src/lib.rs", "2021", sha ++ "\"deps\": [], ") ++
    "}, \"refused\": {refused}, " ++
    "\"sources\": {\"reg-0.1.0\": {\"url\": \"https://example.com/reg-0.1.0.crate\", " ++ sha[0 .. sha.len - 2] ++ "}, " ++
    "\"dev-0.1.0\": {\"url\": \"https://example.com/dev-0.1.0.crate\", " ++ sha[0 .. sha.len - 2] ++ "}}, " ++
    "\"overrides\": {}}\n";

/// What a test of the member written here changes: units.json's refusals, the root's clippy.toml and rustfmt config (the `src` of its
/// `:rustfmt_config`), and files it adds.
const Written = struct {
    refused: []const u8 = "{}",
    members: []const u8 = "[\"crates/a\"]",
    clippy: bool = false,
    root_config: []const u8 = "None",
    files: []const [2][]const u8 = &.{},
};

/// The repository of the member written here. Its files carry the defect each check is for: src/lib.rs a clippy warning (an unneeded
/// `return`, as ci/faulty/typecheck/clippy_warning.rs), tests/it.rs a type error in a test, src/inner.rs, reached only by `mod`, a
/// layout rustfmt would change.
fn writtenFixture(a: Allocator, f: *kit.Fixture, w: Written) !void {
    var files: std.ArrayList([2][]const u8) = .empty;
    try cargo_kit.common(a, &files);
    try files.appendSlice(a, &.{
        .{ "units.json", try std.mem.replaceOwned(u8, a, units_src, "{refused}", w.refused) },
        .{ "RULES", try std.fmt.allocPrint(a,
            \\load("@buildrules//rules/rust:derived.bzl", "cargo_members")
            \\load("@buildrules//rules/rust:fmt.bzl", "rustfmt_config")
            \\load("//:testing.bzl", "units_file")
            \\
            \\units_file(name = "units", src = "units.json", visibility = ["PUBLIC"])
            \\cargo_members(name = "cargo_members", ws = "", members = {s}, clippy_conf = {s})
            \\rustfmt_config(name = "rustfmt_config", src = {s}, visibility = ["PUBLIC"])
            \\
        , .{ w.members, if (w.clippy) "\"clippy.toml\"" else "None", w.root_config }) },
        .{ "clippy.toml", "" },
        .{ "rustfmt.toml", "max_width = 100\n" },
        .{ "crates/a/RULES", "load(\"@buildrules//rules/rust:derived.bzl\", \"cargo_package_derived\")\n\ncargo_package_derived(path = \".\", third_party = \"//third_party/buildrules\")\n" },
        .{ "crates/a/BUCK", "" },
        .{ "crates/a/Cargo.toml", "" },
        .{ "crates/a/build.rs", "fn main() {}\n" },
        .{ "crates/a/src/lib.rs", "mod inner;\n\npub fn one() -> u32 {\n    return 1;\n}\n" },
        .{ "crates/a/src/inner.rs", "pub fn  two( )->u32{2}\n" },
        .{ "crates/a/tests/it.rs", "#[test]\nfn adds() {\n    let _: u32 = 1 + \"x\";\n}\n" },
        .{ "crates/a/examples/demo.rs", "fn main() {}\n" },
    });
    try files.appendSlice(a, w.files);
    try f.initRules(a, try cargo_kit.rulesToml(a, "dynamic"), files.items, true);
}

/// The analysis of `label` in the repository of `w` and its step: its run actions (`compilesOf`) and the entries of its directory, or
/// its failure.
const Ran = union(enum) {
    ran: struct { compiles: std.StringArrayHashMapUnmanaged([]const u8), entries: []const u8, records: []const record.Record },
    failure: []const u8,
};

fn run(a: Allocator, w: Written, step: []const u8) !Ran {
    var f: kit.Fixture = undefined;
    try writtenFixture(a, &f, w);
    defer f.deinit();
    const label = try std.fmt.allocPrint(a, "//crates/a:{s}", .{step});
    const d = f.analyse(label) catch |e| switch (e) {
        error.AnalysisFailed => return .{ .failure = try a.dupe(u8, f.failure.message) },
        else => return e,
    };
    var sources: cargo_kit.Sources = .{ .f = &f };
    const o = dynamic.step(a, d.pending[0], sources.contents(), &f.failure) catch |e| switch (e) {
        error.AnalysisFailed => return .{ .failure = try a.dupe(u8, f.failure.message) },
        else => return e,
    };
    const records = try cargo_kit.doneRecords(label, o);
    var compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    try cargo_kit.compilesOf(a, records, &compiles);
    return .{ .ran = .{ .compiles = compiles, .entries = try cargo_kit.entriesOf(a, d, step, records), .records = records } };
}

fn ran(a: Allocator, w: Written, step: []const u8) !@FieldType(Ran, "ran") {
    return switch (try run(a, w, step)) {
        .ran => |r| r,
        .failure => |m| {
            std.debug.print("//crates/a:{s}: {s}\n", .{ step, m });
            return error.TestUnexpectedFailure;
        },
    };
}

fn has(text: []const u8, part: []const u8) bool {
    return std.mem.indexOf(u8, text, part) != null;
}

/// The keys of `m`, sorted, one a line.
fn keysText(a: Allocator, m: std.StringArrayHashMapUnmanaged([]const u8)) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (try cargo_kit.sortedKeys(a, m)) |k| try out.print(a, "{s}\n", .{k});
    return out.items;
}

/// The run actions of a check whose twins are named `<unit>_<step>`, sorted: the plain units both checks build (the build script, its
/// run and the two registry crates; of the member's own units only the library, which the integration test depends on), and the twins of
/// the library, its test target and the integration test.
fn checkKeys(comptime step: []const u8) []const u8 {
    return "build_script a-0.1.0_6666666666\ncrate_unpack dev-0.1.0\ncrate_unpack reg-0.1.0\nrustc a-0.1.0_5555555555\nrustc a-0.1.0_aaaaaaaaaa\n" ++
        "rustc a-0.1.0_aaaaaaaaaa_" ++ step ++ "\nrustc a-0.1.0_dddddddddd_" ++ step ++ "\nrustc a-0.1.0_eeeeeeeeee_" ++ step ++ "\n" ++
        "rustc dev-0.1.0_4444444444\nrustc reg-0.1.0_1111111111\n";
}

test "cargo_package derived: a clippy warning is denied by :lint and passed by :typecheck: :lint runs clippy-driver with the row's clippy flags and -D warnings, :typecheck the pinned rustc with neither (defect: the warning passed by :lint, or failing :typecheck)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lint = try ran(a, .{}, "lint");
    const typecheck = try ran(a, .{}, "typecheck");
    // The twins of the library, its test target and the integration test; not of the build script or its run, which are built plain, as
    // the library is.
    try t.expectEqualStrings(checkKeys("lint"), try keysText(a, lint.compiles));
    try t.expectEqualStrings(checkKeys("typecheck"), try keysText(a, typecheck.compiles));
    const l = lint.compiles.get("rustc a-0.1.0_aaaaaaaaaa_lint").?;
    const c = typecheck.compiles.get("rustc a-0.1.0_aaaaaaaaaa_typecheck").?;
    for ([_][]const u8{ l, c }) |x| {
        try t.expect(has(x, "arg --emit=metadata\n"));
        try t.expect(has(x, "in crates/a/src/lib.rs\n"));
    }
    try t.expect(has(l, "env BR_DRIVER="));
    try t.expect(has(l, "arg -W\narg clippy::pedantic\n"));
    try t.expect(has(l, "arg -D\narg warnings\n"));
    try t.expect(!has(c, "BR_DRIVER"));
    try t.expect(!has(c, "clippy::pedantic"));
    try t.expect(!has(c, "arg warnings\n"));
    // Each twin's output, at `<twin>/<file>`.
    try t.expectEqualStrings(
        "a-0.1.0_aaaaaaaaaa_lint/a.rmeta {a-0.1.0_aaaaaaaaaa_lint}/a-0.1.0_aaaaaaaaaa_lint/a.rmeta\n" ++
            "a-0.1.0_dddddddddd_lint/a.rmeta {a-0.1.0_dddddddddd_lint}/a-0.1.0_dddddddddd_lint/a.rmeta\n" ++
            "a-0.1.0_eeeeeeeeee_lint/it.rmeta {a-0.1.0_eeeeeeeeee_lint}/a-0.1.0_eeeeeeeeee_lint/it.rmeta\n",
        lint.entries,
    );
}

test "cargo_package derived: a type error in code only a test target compiles fails :typecheck: the test targets are checked with --test, against the dev-dependencies (defect: the library alone checked)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const typecheck = try ran(a, .{}, "typecheck");
    const lib = typecheck.compiles.get("rustc a-0.1.0_aaaaaaaaaa_typecheck").?;
    const unit_test = typecheck.compiles.get("rustc a-0.1.0_dddddddddd_typecheck").?;
    const it = typecheck.compiles.get("rustc a-0.1.0_eeeeeeeeee_typecheck").?;
    try t.expect(!has(lib, "arg --test\n"));
    try t.expect(!has(lib, "arg dev="));
    try t.expect(has(unit_test, "arg --test\n"));
    try t.expect(has(unit_test, "arg dev="));
    try t.expect(has(it, "arg --test\n"));
    try t.expect(has(it, "in crates/a/tests/it.rs\n"));
    try t.expect(has(it, "arg --edition\narg 2018\n"));
}

test "cargo_package derived: :flycheck runs :lint's twins as diagnostics runs, one <unit>_flycheck.json each (defect: a failed action on an error, or a name the editor's check does not read)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fly = try ran(a, .{}, "flycheck");
    try t.expectEqualStrings(checkKeys("flycheck"), try keysText(a, fly.compiles));
    const x = fly.compiles.get("rustc a-0.1.0_aaaaaaaaaa_flycheck").?;
    try t.expect(has(x, "rustc_diag"));
    try t.expect(has(x, "env BR_DRIVER="));
    try t.expect(has(x, "arg -D\narg warnings\n"));
    try t.expectEqualStrings(
        "a-0.1.0_aaaaaaaaaa_flycheck.json {a-0.1.0_aaaaaaaaaa_flycheck}/a-0.1.0_aaaaaaaaaa_flycheck/a.diagnostics.json\n" ++
            "a-0.1.0_dddddddddd_flycheck.json {a-0.1.0_dddddddddd_flycheck}/a-0.1.0_dddddddddd_flycheck/a.diagnostics.json\n" ++
            "a-0.1.0_eeeeeeeeee_flycheck.json {a-0.1.0_eeeeeeeeee_flycheck}/a-0.1.0_eeeeeeeeee_flycheck/it.diagnostics.json\n",
        fly.entries,
    );
}

test "cargo_package derived: the workspace root's clippy.toml is clippy's config in :lint and :flycheck and is not given to :typecheck (defect: clippy run with its defaults, or a type check given clippy's settings)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "lint", "flycheck" }) |step| {
        const with = try ran(a, .{ .clippy = true }, step);
        const key = try std.fmt.allocPrint(a, "rustc a-0.1.0_aaaaaaaaaa_{s}", .{step});
        try t.expect(has(with.compiles.get(key).?, "env CLIPPY_CONF_DIR="));
        try t.expect(has(with.compiles.get(key).?, "in clippy.toml\n"));
        const without = try ran(a, .{}, step);
        try t.expect(!has(without.compiles.get(key).?, "CLIPPY_CONF_DIR"));
    }
    const typecheck = try ran(a, .{ .clippy = true }, "typecheck");
    try t.expect(!has(typecheck.compiles.get("rustc a-0.1.0_aaaaaaaaaa_typecheck").?, "clippy.toml"));
}

test "cargo_package derived: a unit units.json refuses that only the test targets need fails :lint, :typecheck and :flycheck by name, and not :lib (defect: checked without it, or every target failed)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w: Written = .{ .refused = "{\"dev-0.1.0:4444444444\": \"lto=fat is not in v0\"}" };
    for (checks) |step| switch (try run(a, w, step)) {
        .failure => |m| try t.expectEqualStrings(try std.fmt.allocPrint(a, "fail: root//crates/a:{s}: needs the unit dev-0.1.0:4444444444, which units.json refuses: lto=fat is not in v0", .{step}), m),
        .ran => return error.TestExpectedRefusal,
    };
    try t.expect((try run(a, w, "lib")) == .ran);
}

test "cargo_package derived: a check that needs a unit of a member :cargo_members does not list fails by name (defect: the member's files guessed)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (checks) |step| switch (try run(a, .{ .members = "[]" }, step)) {
        .failure => |m| try t.expectEqualStrings(try std.fmt.allocPrint(a, "fail: root//crates/a:{s}: the unit a-0.1.0:5555555555 is of the member crates/a, which the workspace's :cargo_members does not list (cargo_workspace's `members`)", .{step}), m),
        .ran => return error.TestExpectedRefusal,
    };
}

/// The rustfmt run of `edition` among `records`, its text.
fn fmtRun(a: Allocator, records: []const record.Record, edition: []const u8) ![]const u8 {
    const runs = try rustfmtRuns(a, records);
    return runText(a, runs.get(edition) orelse return error.TestExpectedTheRun);
}

test "cargo_package derived: a file rustfmt would change, reached only by mod, is read by :fmt's rustfmt --check, which has every root of the member under its edition (defect: a module, a discovered root or an edition left out)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fmt = try ran(a, .{}, "fmt");
    try t.expectEqual(@as(usize, 2), (try rustfmtRuns(a, fmt.records)).count());
    const e2021 = try fmtRun(a, fmt.records, "2021");
    // The roots of the units, and examples/demo.rs, which no unit has, under the edition most of the units have.
    try t.expect(has(e2021, "arg --check\narg --edition\narg 2021\narg --config-path\narg {rustfmt_config}/defaults/rustfmt.toml\narg crates/a/build.rs\narg crates/a/examples/demo.rs\narg crates/a/src/lib.rs\n"));
    try t.expect(has(e2021, "in crates/a/src/inner.rs\n"));
    try t.expect(!has(e2021, "Cargo.toml"));
    const e2018 = try fmtRun(a, fmt.records, "2018");
    try t.expect(has(e2018, "arg --edition\narg 2018\narg --config-path\narg {rustfmt_config}/defaults/rustfmt.toml\narg crates/a/tests/it.rs\n"));
    try t.expectEqualStrings("edition_2018.formatted {fmt_rustfmt}/edition_2018.formatted\nedition_2021.formatted {fmt_rustfmt}/edition_2021.formatted\n", fmt.entries);
}

test "cargo_package derived: :fmt reads the member directory's rustfmt config, else the workspace root's (defect: rustfmt's defaults, or the other config, read)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const root = try fmtRun(a, (try ran(a, .{ .root_config = "\"rustfmt.toml\"" }, "fmt")).records, "2021");
    try t.expect(has(root, "arg --config-path\narg ./rustfmt.toml\n"));
    const own = try fmtRun(a, (try ran(a, .{ .root_config = "\"rustfmt.toml\"", .files = &.{.{ "crates/a/rustfmt.toml", "hard_tabs = true\n" }} }, "fmt")).records, "2021");
    try t.expect(has(own, "arg --config-path\narg crates/a/rustfmt.toml\n"));
}

test "cargo_package derived: :fmt refuses, naming it, a rustfmt config cargo fmt would read for a root and :fmt would not (defect: a different verdict than cargo fmt's, silently)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    switch (try run(a, .{ .files = &.{.{ "crates/a/src/rustfmt.toml", "" }} }, "fmt")) {
        .failure => |m| try t.expectEqualStrings("fail: root//crates/a:fmt: src/rustfmt.toml is the rustfmt config of src/lib.rs under `cargo fmt`, and `:fmt` reads one config per member, the member directory's or the workspace root's: move its settings to one of those", m),
        .ran => return error.TestExpectedRefusal,
    }
}
