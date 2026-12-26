//! The derived form of `cargo_package`, its checks (rules/rust/derived.bzl; docs/design/cargo-units.md, section 5, task 8b): `:lint`,
//! `:typecheck` and `:flycheck` of a member, each a dynamic step over units.json that asks for a twin of each of the member's units that
//! `cargo clippy -p <member> --all-targets` checks, and `:fmt`, a dynamic step that asks for one `rustfmt_check` over the roots
//! `cargo fmt -p <member>` hands rustfmt.
//!
//! Over the example workspaces, in the repository cargo_package_test.zig makes of each: every member's `:lint`, `:typecheck` and
//! `:flycheck` run the actions of the table form's (the twins `cargo_package` declares from the committed table, rules/rust/cargo.bzl,
//! here `table_checks`), unit by unit, and give its outputs; its `:fmt` runs rustfmt with the roots, editions, config and inputs of the
//! table form's plan (`fmt_plan` over the table's units).
//!
//! Over a member written here: what each target runs on the defect it is for. These tests analyse in a repository in memory with a fake
//! toolchain and run no action, so a test here holds the command a target runs and what it reads, not its exit: a clippy warning is denied
//! by `:lint` (clippy-driver under `-D warnings`) and passed by `:typecheck` (the pinned rustc alone); a type error in code only a test
//! target compiles is checked by `:typecheck` (`--test`); a file rustfmt would change, reached by `mod`, is read by `:fmt`'s
//! `rustfmt --check`. That those commands are red on such files is held by ci/negative.bzl's FAULTY rows (`lint_of_a_clippy_warning`,
//! `typecheck_of_a_type_error_in_its_tests`, `fmt_of_a_badly_formatted_module`), which run the same rules. And each refusal of the steps.

const std = @import("std");
const Allocator = std.mem.Allocator;
const record = @import("actions").record;
const dynamic = @import("dynamic");
const pkg = @import("cargo_package_test.zig");
const kit = pkg.kit;
const t = std.testing;

/// The table form of a member's checks, as `cargo_package` (rules/rust/cargo.bzl) declares them from the committed table: the `_lint`,
/// `_typecheck` and `_flycheck` twins of each unit of the member its build and test roots reach but its build scripts, and `:table_lint`,
/// `:table_typecheck` and `:table_flycheck`, which write each output they give into `outputs.json` under the name the derived form gives
/// it (`<twin>/<file>`; `<twin>.json` for `:flycheck`, as cargo.bzl's `_flycheck_step` names it). `:table_fmt` writes `fmt_plan`'s plan
/// and the sources `:fmt`'s rustfmt reads into `plan.json`: the engine does not resolve an `attrs.source` that names a target, which
/// `rustfmt_check`'s `config` is when the member has no config of its own.
const table_checks_bzl =
    \\load("@buildrules//rules/rust:cargo_unit.bzl", "cargo_unit")
    \\load("@buildrules//rules/rust:fmt.bzl", "AUTO_ROOTS", "CONFIG_NAMES", "fmt_plan")
    \\load("@buildrules//rules/rust:unit_attrs.bzl", "NOT_SOURCES", "cargo_unit_attrs", "unit_name")
    \\load("//:buildrules.lock.bzl", "MEMBERS", "PACKAGES", "RUSTC", "UNITS", "WORKSPACE")
    \\
    \\def _twins_impl(ctx):
    \\    outs = {}
    \\    for d in ctx.attrs.deps:
    \\        for o in d[DefaultInfo].default_outputs:
    \\            outs[(d.label.name + ".json") if ctx.attrs.flat else (d.label.name + "/" + o.basename)] = o
    \\    ctx.actions.write_json("outputs.json", outs)
    \\    return [DefaultInfo()]
    \\
    \\_twins = rule(impl = _twins_impl, attrs = {"deps": attrs.list(attrs.dep()), "flat": attrs.bool(default = False)})
    \\
    \\def _plan_impl(ctx):
    \\    ctx.actions.write_json("plan.json", {"config": ctx.attrs.config, "roots": ctx.attrs.roots, "srcs": ctx.attrs.srcs})
    \\    return [DefaultInfo()]
    \\
    \\_plan = rule(impl = _plan_impl, attrs = {
    \\    "config": attrs.option(attrs.string(), default = None),
    \\    "roots": attrs.dict(attrs.string(), attrs.list(attrs.string())),
    \\    "srcs": attrs.list(attrs.string()),
    \\})
    \\
    \\def _label(did):
    \\    d = UNITS[did]
    \\    return ("//third_party/buildrules:" if d["source"] != "path" else "//" + d["path"] + ":") + unit_name(did)
    \\
    \\# `coverage_branches`, an argument of the line no check reads, is taken so each member's table arguments can be given.
    \\def table_checks(extra_srcs = [], stamp_env = {}, stamp_rustc_env = {}, coverage_branches = True):
    \\    if WORKSPACE["clippy_conf"]:
    \\        fail("table_checks: a workspace with a clippy.toml is not an example's")
    \\    here = native.package_name()
    \\    name = [n for n, row in PACKAGES.items() if row["path"] == here][0]
    \\    row = PACKAGES[name]
    \\    mine = {k: u for k, u in UNITS.items() if u["source"] == "path" and u["crate"] == name and u["mode"] != "doctest"}
    \\    reach, todo = {}, list(MEMBERS[name]["build"]["roots"]) + list(MEMBERS[name]["test"]["roots"])
    \\    for _ in range(100000):
    \\        if not todo:
    \\            break
    \\        k = todo.pop()
    \\        if k not in reach:
    \\            reach[k] = True
    \\            todo += [d for _e, d in UNITS[k]["deps"]]
    \\    ids = sorted([k for k in reach if k in mine and mine[k]["target_kind"] != ["custom-build"] and mine[k]["mode"] in ("build", "test")])
    \\    for mode in ["lint", "typecheck"]:
    \\        for uid in ids:
    \\            kw = cargo_unit_attrs(uid, mine[uid], UNITS, _label, row = row, sources = lambda g: native.glob(g, exclude = NOT_SOURCES), rustc = RUSTC, twin = mode)
    \\            if extra_srcs:
    \\                kw["extra_srcs"] = list(extra_srcs)
    \\            cargo_unit(name = unit_name(uid) + "_" + mode, **kw)
    \\            if mode == "lint":
    \\                cargo_unit(name = unit_name(uid) + "_flycheck", diag = True, **kw)
    \\        _twins(name = "table_" + mode, deps = [":" + unit_name(r) + "_" + mode for r in ids])
    \\    _twins(name = "table_flycheck", flat = True, deps = [":" + unit_name(r) + "_flycheck" for r in ids])
    \\    plan = fmt_plan(
    \\        [mine[k] for k in sorted(mine)],
    \\        native.glob(AUTO_ROOTS, exclude = ["target/**"]),
    \\        native.glob(["**/" + n for n in CONFIG_NAMES], exclude = ["target/**"]),
    \\    )
    \\    _plan(name = "table_fmt", config = plan["config"], roots = plan["roots"], srcs = native.glob(["**/*.rs"], exclude = ["target/**"]) + list(extra_srcs))
    \\
;

const more: pkg.More = .{ .files = &.{.{ "table_checks.bzl", table_checks_bzl }}, .load = .{ "//:table_checks.bzl", "table_checks" } };

/// The steps of the twins, as the derived form names its targets.
const checks = [_][]const u8{ "flycheck", "lint", "typecheck" };

/// The text of a run action, as cargo_package_test.zig's `compilesOf` writes it: its executable, arguments and environment, and its
/// inputs sorted, each path `plain`.
fn runText(a: Allocator, r: record.Record) ![]const u8 {
    const x = r.payload.run;
    var text: std.ArrayList(u8) = .empty;
    for (x.exe) |s| try text.print(a, "exe {s}\n", .{try pkg.plain(a, s)});
    for (x.arguments) |s| try text.print(a, "arg {s}\n", .{try pkg.plain(a, s)});
    for (x.env) |p| try text.print(a, "env {s}={s}\n", .{ p.key, try pkg.plain(a, p.value) });
    var ins: std.ArrayList([]const u8) = .empty;
    for (r.inputs) |in| try ins.append(a, try pkg.plain(a, pkg.inputPath(in)));
    std.mem.sort([]const u8, ins.items, {}, pkg.lessStr);
    for (ins.items) |in| try text.print(a, "in {s}\n", .{in});
    return text.items;
}

/// The rustfmt runs of `records`, by edition: each one's text (`runText`).
fn rustfmtRuns(a: Allocator, records: []const record.Record) !std.StringArrayHashMapUnmanaged(record.Record) {
    var out: std.StringArrayHashMapUnmanaged(record.Record) = .empty;
    for (records) |r| {
        if (!std.mem.eql(u8, r.category, "rustfmt")) continue;
        const id = r.identifier.?;
        try t.expect(std.mem.startsWith(u8, id, "edition_"));
        try out.put(a, id["edition_".len..], r);
    }
    return out;
}

/// The members of the set `m`, sorted.
fn setKeys(a: Allocator, m: std.StringArrayHashMapUnmanaged(void)) ![]const []const u8 {
    const keys = try a.dupe([]const u8, m.keys());
    std.mem.sort([]const u8, keys, {}, pkg.lessStr);
    return keys;
}

/// Holds `:fmt` of the member `m` of `ex` to the table form's plan (see the file comment): one rustfmt run per edition of the plan, its
/// arguments after `--check` the edition, the config and the roots, its source inputs those of the plan's sources (with the member's
/// `extra_inputs`, which the table form is declared without) and the config's, and one marker per edition in `fmt/`.
fn expectFmt(a: Allocator, f: *kit.Fixture, ex: pkg.Example, m: pkg.Member) !void {
    const what = try std.fmt.allocPrint(a, "{s} //{s}:fmt", .{ ex.cell, m.path });
    const got = try pkg.derived(f, try std.fmt.allocPrint(a, "//{s}:fmt", .{m.path}));
    const table = try f.analyse(try std.fmt.allocPrint(a, "//{s}:table_fmt", .{m.path}));
    const plan_json = for (table.actions.records) |r| {
        if (r.payload == .write_json) break r.payload.write_json.content;
    } else return error.TestExpectedPlanJson;
    const plan = (try std.json.parseFromSliceLeaky(std.json.Value, a, plan_json, .{})).object;
    const roots = plan.get("roots").?.object;
    // The config rustfmt reads: the member's own, or the root's `:rustfmt_config` (its source, or the empty file it writes).
    const config: []const u8 = switch (plan.get("config").?) {
        .string => |c| try std.fmt.allocPrint(a, "{s}/{s}", .{ m.path, c }),
        else => if (std.mem.eql(u8, ex.fmt_config, "None")) "{rustfmt_config}/defaults/rustfmt.toml" else ex.fmt_config[1 .. ex.fmt_config.len - 1],
    };
    var want_in: std.StringArrayHashMapUnmanaged(void) = .empty;
    for (plan.get("srcs").?.array.items) |s| try want_in.put(a, try std.fmt.allocPrint(a, "{s}/{s}", .{ m.path, s.string }), {});
    for (m.extra_inputs) |p| try want_in.put(a, p, {});
    if (std.mem.indexOfScalar(u8, config, '{') == null) try want_in.put(a, config, {});
    const want_sorted = try setKeys(a, want_in);

    const runs = try rustfmtRuns(a, got.records);
    try t.expectEqual(roots.count(), runs.count());
    var markers: std.ArrayList(u8) = .empty;
    const editions = try a.dupe([]const u8, roots.keys());
    std.mem.sort([]const u8, editions, {}, pkg.lessStr);
    for (editions) |e| {
        const r = runs.get(e) orelse {
            std.debug.print("{s}: no rustfmt run of edition {s}\n", .{ what, e });
            return error.TestExpectedEqual;
        };
        var want: std.ArrayList([]const u8) = .empty;
        try want.appendSlice(a, &.{ "--check", "--edition", e, "--config-path", config });
        for (roots.get(e).?.array.items) |root| try want.append(a, try std.fmt.allocPrint(a, "{s}/{s}", .{ m.path, root.string }));
        const args = r.payload.run.arguments;
        const at = for (args, 0..) |s, i| {
            if (std.mem.eql(u8, s, "--check")) break i;
        } else return error.TestExpectedCheck;
        var got_args: std.ArrayList([]const u8) = .empty;
        // A source of the root package is `./<path>` on a command line.
        for (args[at..]) |s| try got_args.append(a, try pkg.plain(a, if (std.mem.startsWith(u8, s, "./")) s[2..] else s));
        if (got_args.items.len != want.items.len) {
            std.debug.print("{s}: edition {s} runs rustfmt with {any}, the plan says {any}\n", .{ what, e, got_args.items, want.items });
            return error.TestExpectedEqual;
        }
        for (want.items, got_args.items) |w, g| try t.expectEqualStrings(w, g);
        var got_in: std.StringArrayHashMapUnmanaged(void) = .empty;
        for (r.inputs) |in| {
            if (in.base != .source) continue;
            const p = pkg.inputPath(in);
            try got_in.put(a, if (std.mem.startsWith(u8, p, "./")) p[2..] else p, {});
        }
        const got_sorted = try setKeys(a, got_in);
        if (got_sorted.len != want_sorted.len) {
            std.debug.print("{s}: edition {s} reads {any}, the plan {any}\n", .{ what, e, got_sorted, want_sorted });
            return error.TestExpectedEqual;
        }
        for (want_sorted, got_sorted) |w, g| try t.expectEqualStrings(w, g);
        try markers.print(a, "edition_{s}.formatted {{fmt_rustfmt}}/edition_{s}.formatted\n", .{ e, e });
    }
    try t.expectEqualStrings(markers.items, try pkg.entriesOf(a, got.done, "fmt", got.records));
}

/// Holds `:lint`, `:typecheck`, `:flycheck` and `:fmt` of every member of `ex` to the table form's (see the file comment); the number of
/// twins compared.
fn expectChecks(ex: pkg.Example) !usize {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try pkg.exampleFixtureWith(a, &f, ex, more);
    defer f.deinit();
    var twins: usize = 0;
    for (ex.members) |m| {
        for (checks) |step| {
            const what = try std.fmt.allocPrint(a, "{s} //{s}:{s}", .{ ex.cell, m.path, step });
            const got = try pkg.derived(&f, try std.fmt.allocPrint(a, "//{s}:{s}", .{ m.path, step }));
            var derived_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
            try pkg.compilesOf(a, got.records, &derived_compiles);
            try pkg.withoutExtraInputs(a, what, m, &derived_compiles);
            var table_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
            const want_outputs = try pkg.tableForm(a, &f, m.path, step, &table_compiles);
            try pkg.expectSameCompiles(a, what, derived_compiles, table_compiles);
            const got_outputs = try pkg.entriesOf(a, got.done, step, got.records);
            if (!std.mem.eql(u8, want_outputs, got_outputs)) {
                std.debug.print("{s}: the outputs differ:\nderived:\n{s}\ntable:\n{s}\n", .{ what, got_outputs, want_outputs });
                return error.TestExpectedEqual;
            }
            twins += std.mem.count(u8, got_outputs, "\n");
        }
        try expectFmt(a, &f, ex, m);
    }
    return twins;
}

test "cargo_package derived: :lint, :typecheck, :flycheck and :fmt of every member of examples/crates run the table form's commands, twin by twin, and give its outputs (defect: a twin, a flag, a dependency, a root, an edition, a config or an input that is not the table form's)" {
    try t.expect(try expectChecks(pkg.crates) >= 3 * pkg.crates.members.len);
}

test "cargo_package derived: :lint, :typecheck, :flycheck and :fmt of the member of examples/gitcrates run the table form's commands and give its outputs (defect: a git package's unit checked, or its source read otherwise)" {
    try t.expect(try expectChecks(pkg.gitcrates) >= 3);
}

// ---- a member written here ----------------------------------------------------------------------------------------------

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
    try pkg.common(a, &files);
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
    try f.initRules(a, try pkg.rulesToml(a, "dynamic"), files.items, true);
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
    var sources: pkg.Sources = .{ .f = &f };
    const o = dynamic.step(a, d.pending[0], sources.contents(), &f.failure) catch |e| switch (e) {
        error.AnalysisFailed => return .{ .failure = try a.dupe(u8, f.failure.message) },
        else => return e,
    };
    const records = try pkg.doneRecords(label, o);
    var compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
    try pkg.compilesOf(a, records, &compiles);
    return .{ .ran = .{ .compiles = compiles, .entries = try pkg.entriesOf(a, d, step, records), .records = records } };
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
    for (try pkg.sortedKeys(a, m)) |k| try out.print(a, "{s}\n", .{k});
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
