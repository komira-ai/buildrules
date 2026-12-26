//! The derived form of `cargo_package` (rules/rust/derived.bzl; docs/design/cargo-units.md, sections 3.6 and 4, and section 5, task 7):
//! `:lib`, `:bin`, `:debug` and `:release` of a member, each a dynamic step over units.json that asks for one anon `cargo_unit` per unit.
//!
//! The example workspaces (`examples/crates` and `examples/gitcrates`) are the tests' data (engine/anon/BUCK): of each, the committed
//! table (buildrules.lock.bzl), the glue's package third_party/buildrules and every member's files, all sources. Over them, in one
//! repository in memory:
//!
//! - the derived form: each member's package calls `cargo_package_derived` with the arguments of its `cargo_package()` line, the root
//!   package declares `:cargo_members` and a `:units` that writes units.json from the table and the glue's `crate_src` records
//!   (`units_bzl`). The units, packages and roots of the table are those of the units.json `<cell>//:units` makes in the build, which
//!   `<cell>//:units_check` holds; units.json itself is not data, since making it needs the command line, which no target of engine/
//!   may depend on;
//! - the table form: the glue's package is the committed BUCK file of third_party/buildrules, evaluated as it is, and each member's
//!   package declares its units from the table as `cargo_package` does (`table_form_bzl`), with `:table_<step>` holding the roots of each
//!   step.
//!
//! The tests hold the compile and run actions of every unit a step of the derived form asks for equal to those of the table form's units
//! the same step builds, unit by unit, and the outputs each step gives equal to the table form's. The rest of the file holds a workspace
//! written here, for what the examples do not show: each refusal of the step, a unit of one member another member needs, an override,
//! and the key `cargo_units`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const actions = @import("actions");
const analysis = @import("analysis");
const config = @import("config");
const dynamic = @import("dynamic");
pub const kit = @import("kit_test.zig");
const record = actions.record;
const t = std.testing;

/// The repository's RULES.toml: the cells the rules name, and the keys they read. `{form}` is the value of `cargo_units`.
const rules_toml_src =
    \\execution_platforms = ["exec"]
    \\globals = "testing/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\buildrules = "buildrules"
    \\toolchains = "toolchains_cell"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
    \\[config]
    \\unit_nonce = { type = "string", default = "", doc = "rules/rust/cargo_unit.bzl's nonce." }
    \\cargo_units = { type = "string", default = "{form}", doc = "The form of cargo_package." }
    \\
;

/// The globals of every build file: kit_test.zig's configuration rules, and Buck2's `filegroup` and `export_file` as the glue's package
/// and `examples/crates/shared` use them.
const prelude_bzl = kit.prelude_bzl ++
    \\
    \\def _filegroup_impl(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.copied_dir(ctx.label.name, {s.short_path: s for s in ctx.attrs.srcs}))]
    \\
    \\filegroup = rule(impl = _filegroup_impl, attrs = {"srcs": attrs.list(attrs.source())})
    \\
    \\def _export_file_impl(ctx):
    \\    return [DefaultInfo(default_output = ctx.attrs.src)]
    \\
    \\export_file = rule(impl = _export_file_impl, attrs = {"src": attrs.source(allow_directory = True), "mode": attrs.string(default = "copy")})
    \\
;

/// The toolchains and tools the rules name by their default labels, and units.json as a target.
const testing_bzl =
    \\load("@buildrules//rules/rust:derived.bzl", "cargo_package_derived", "cargo_units_form")
    \\load("@buildrules//rules/rust:providers.bzl", "ExecIsaInfo", "RustToolchainInfo")
    \\
    \\def _tc_impl(ctx):
    \\    def w(n):
    \\        return ctx.actions.write(n, n)
    \\    return [DefaultInfo(), RustToolchainInfo(
    \\        busybox = w("busybox"),
    \\        sysroot = w("sysroot"),
    \\        zig = w("zig"),
    \\        cc_target = "x86_64-linux-gnu.2.34",
    \\        launcher = w("launcher"),
    \\        bs_runner = w("bs_runner"),
    \\        cargo = w("cargo"),
    \\        version_ok = w("version_ok"),
    \\        version = ctx.label.name,
    \\        clippy = w("clippy"),
    \\        rustfmt = w("rustfmt"),
    \\    )]
    \\
    \\tc = rule(impl = _tc_impl, attrs = {})
    \\
    \\def _tool_impl(ctx):
    \\    out = ctx.actions.write(ctx.label.name, ctx.label.name, is_executable = True)
    \\    return [DefaultInfo(default_output = out), RunInfo(args = cmd_args(out))]
    \\
    \\tool = rule(impl = _tool_impl, attrs = {})
    \\
    \\def _exec_isa_impl(ctx):
    \\    return [DefaultInfo(), ExecIsaInfo(level = "x86-64")]
    \\
    \\exec_isa = rule(impl = _exec_isa_impl, attrs = {})
    \\
    \\def _units_file_impl(ctx):
    \\    return [DefaultInfo(default_output = ctx.attrs.src)]
    \\
    \\units_file = rule(impl = _units_file_impl, attrs = {"src": attrs.source()})
    \\
    \\def _two_impl(ctx):
    \\    return [DefaultInfo(default_outputs = [ctx.actions.write("one", "1"), ctx.actions.write("two", "2")])]
    \\
    \\two_outputs = rule(impl = _two_impl, attrs = {})
    \\
    \\def small_member(third_party, **kw):
    \\    if cargo_units_form() == "dynamic":
    \\        cargo_package_derived(path = ".", third_party = third_party, **kw)
    \\    else:
    \\        units_file(name = "lib", src = "Cargo.toml")
    \\
;

/// units.json of an example workspace, written from its table and the `crate_src` calls of its glue (`GLUE`, `glueSources`) as
/// `buildrules cargo units` writes it (cli/src/cargo_units.zig): a registry crate's source by `<crate>-<version>`, a git commit's by
/// `<repo>@<rev>` with its archive's size and top directory.
const units_bzl =
    \\load("//:buildrules.lock.bzl", "MEMBERS", "PACKAGES", "RUSTC", "UNITS")
    \\load("//:glue_sources.bzl", "GLUE")
    \\
    \\def _units_impl(ctx):
    \\    glue = {g["name"]: g for g in GLUE}
    \\    sources = {}
    \\    for u in UNITS.values():
    \\        if u["source"] == "registry":
    \\            g = glue["src-{}-{}".format(u["crate"], u["version"])]
    \\            sources[u["crate"] + "-" + u["version"]] = {"url": g["url"], "sha256": g["sha256"]}
    \\        elif u["source"] == "git":
    \\            parts = u["repo"].split("/")
    \\            g = glue["git-{}_{}-{}".format(parts[-2], parts[-1], u["rev"])]
    \\            sources[u["repo"] + "@" + u["rev"]] = {"url": g["url"], "sha256": g["sha256"], "size": g["size_bytes"], "top": g["top"]}
    \\    members = {m: {v: {"roots": r["roots"]} for v, r in verbs.items()} for m, verbs in MEMBERS.items()}
    \\    out = ctx.actions.write_json("units.json", {
    \\        "schema": 1,
    \\        "rustc": RUSTC,
    \\        "packages": PACKAGES,
    \\        "members": members,
    \\        "units": UNITS,
    \\        "refused": {},
    \\        "sources": sources,
    \\        "overrides": {},
    \\    })
    \\    return [DefaultInfo(default_output = out)]
    \\
    \\table_units = rule(impl = _units_impl, attrs = {})
    \\
;

/// `GLUE = [dict(...), ...]`: each `crate_src(...)` call of the glue's build file `glue`, as the dict of its arguments.
fn glueSources(a: Allocator, glue: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "GLUE = [\n");
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, glue, i, "\ncrate_src(\n")) |at| {
        const end = std.mem.indexOfPos(u8, glue, at, "\n)\n") orelse return error.TestExpectedTheCallsEnd;
        try out.print(a, "    dict(\n{s}\n    ),\n", .{glue[at + "\ncrate_src(\n".len .. end]});
        i = end;
    }
    try out.appendSlice(a, "]\n");
    return out.items;
}

/// The packages of the labels the rules name by default: the constraints of the Rust release and the ISA level a `select` of
/// rules/rust/select.bzl and rules/isa.bzl reads, each pinned release's toolchain, and the tools.
const support = [_][2][]const u8{
    .{ "testing/RULES", "" },
    .{ "buildrules/platforms/RULES",
    \\load("@buildrules//rules:isa.bzl", "ISA_LEVELS")
    \\load("@buildrules//rules/rust:pins.bzl", "RUST_VERSIONS", "vname")
    \\
    \\constraint_setting(name = "rust_version")
    \\constraint_setting(name = "isa_level")
    \\
    \\[constraint_value(name = "rust_is_" + vname(v), constraint_setting = ":rust_version", visibility = ["PUBLIC"]) for v in RUST_VERSIONS]
    \\
    \\[constraint_value(name = "isa_is_" + l["id"], constraint_setting = ":isa_level", visibility = ["PUBLIC"]) for l in ISA_LEVELS.values()]
    \\
    },
    .{ "toolchains_cell/RULES",
    \\load("@buildrules//rules/rust:pins.bzl", "RUST_VERSIONS", "vname")
    \\load("@root//:testing.bzl", "tc")
    \\
    \\tc(name = "rust", visibility = ["PUBLIC"])
    \\
    \\[tc(name = "rust_" + vname(v), visibility = ["PUBLIC"]) for v in RUST_VERSIONS]
    \\
    },
    .{ "buildrules/rules/rust/RULES",
    \\load("@root//:testing.bzl", "exec_isa", "tool")
    \\
    \\tool(name = "crate_patch", visibility = ["PUBLIC"])
    \\exec_isa(name = "exec_isa", visibility = ["PUBLIC"])
    \\tool(name = "rust_tests", visibility = ["PUBLIC"])
    \\tool(name = "rustc_diag", visibility = ["PUBLIC"])
    \\
    },
    .{ "buildrules/rules/check/RULES",
    \\load("@root//:testing.bzl", "tool")
    \\
    \\tool(name = "check", visibility = ["PUBLIC"])
    \\
    },
    .{ "buildrules/rules/postgres/RULES",
    \\load("@root//:testing.bzl", "tool")
    \\
    \\tool(name = "pg_run", visibility = ["PUBLIC"])
    \\tool(name = "prefix", visibility = ["PUBLIC"])
    \\
    },
    .{ "buildrules/tools/graph_index/RULES",
    \\load("@root//:testing.bzl", "tool")
    \\
    \\tool(name = "graph_index_for_host", visibility = ["PUBLIC"])
    \\tool(name = "syntactic_for_host", visibility = ["PUBLIC"])
    \\
    },
    .{ "testing.bzl", testing_bzl },
};

/// The rules and what they load, at their paths below the data directory and in the cell `buildrules`.
const staged = [_][]const u8{
    "buildrules/rules/graph/graph.bzl",
    "buildrules/rules/isa.bzl",
    "buildrules/rules/rust/cargo_unit.bzl",
    "buildrules/rules/rust/derived.bzl",
    "buildrules/rules/rust/fmt.bzl",
    "buildrules/rules/rust/pins.bzl",
    "buildrules/rules/rust/providers.bzl",
    "buildrules/rules/rust/refusal.bzl",
    "buildrules/rules/rust/select.bzl",
    "buildrules/rules/rust/test_run.bzl",
    "buildrules/rules/rust/unit_attrs.bzl",
};

/// The table form of a member's units, as `cargo_package` (rules/rust/cargo.bzl) declares them from the committed table: one `cargo_unit`
/// per unit of the member but a doctest, named by its id, with the line's arguments, and a test unit with its run's data and the row's
/// Postgres; and the roots of each step as `:table_<step>`, which writes the file name and the path of each output it gives into
/// `outputs.json`.
const table_form_bzl =
    \\load("@buildrules//rules/rust:cargo_unit.bzl", "cargo_unit")
    \\load("@buildrules//rules/rust:unit_attrs.bzl", "NOT_SOURCES", "cargo_unit_attrs", "run_data_globs", "unit_name")
    \\load("//:buildrules.lock.bzl", "MEMBERS", "PACKAGES", "RUSTC", "UNITS")
    \\
    \\def _step_impl(ctx):
    \\    outs = []
    \\    for d in ctx.attrs.deps:
    \\        outs += d[DefaultInfo].default_outputs
    \\    ctx.actions.write_json("outputs.json", {o.basename: o for o in outs})
    \\    return [DefaultInfo(default_outputs = outs)]
    \\
    \\_step = rule(impl = _step_impl, attrs = {"deps": attrs.list(attrs.dep())})
    \\
    \\def _label(did):
    \\    d = UNITS[did]
    \\    return ("//third_party/buildrules:" if d["source"] != "path" else "//" + d["path"] + ":") + unit_name(did)
    \\
    \\def table_form(extra_srcs = [], stamp_env = {}, stamp_rustc_env = {}):
    \\    here = native.package_name()
    \\    name = [n for n, row in PACKAGES.items() if row["path"] == here][0]
    \\    row = PACKAGES[name]
    \\    mine = {uid: u for uid, u in UNITS.items() if u["source"] == "path" and u["crate"] == name and u["mode"] != "doctest"}
    \\    for uid, u in sorted(mine.items()):
    \\        kw = cargo_unit_attrs(uid, u, UNITS, _label, row = row, sources = lambda g: native.glob(g, exclude = NOT_SOURCES), rustc = RUSTC)
    \\        if extra_srcs:
    \\            kw["extra_srcs"] = list(extra_srcs)
    \\        if u["mode"] == "test":
    \\            kw["run_data"] = native.glob(run_data_globs(mine))
    \\            if row.get("postgres"):
    \\                kw["postgres_url_env"] = row["postgres"]["url_env"]
    \\        if u["mode"] == "run-custom-build":
    \\            if stamp_env:
    \\                kw["stamp_env"] = dict(stamp_env)
    \\            if stamp_rustc_env:
    \\                kw["stamp_rustc_env"] = dict(stamp_rustc_env)
    \\        cargo_unit(name = unit_name(uid), visibility = ["PUBLIC"], **kw)
    \\    build = MEMBERS[name]["build"]["roots"]
    \\    libs = [r for r in build if "lib" in UNITS[r]["target_kind"] or "proc-macro" in UNITS[r]["target_kind"]]
    \\    bins = [r for r in build if "bin" in UNITS[r]["target_kind"]]
    \\    tests = [r for r in MEMBERS[name]["test"]["roots"] if UNITS[r]["mode"] == "test"]
    \\    for step, roots in [("lib", libs), ("bin", bins), ("debug", build), ("release", MEMBERS[name]["release"]["roots"]), ("test", tests)]:
    \\        _step(name = "table_" + step, deps = [":" + unit_name(r) for r in roots])
    \\
;

/// One member of an example workspace: its directory, and the arguments of its `cargo_package()` line in its BUCK file (Starlark), with
/// what else that file declares that the line names.
///
/// `table_args` are the arguments the table form is given when they are not `args`: the engine does not resolve an `attrs.source` that
/// names a target (engine/analysis/context.zig), so the table form's units, whose `extra_srcs` is one, are declared without the entries
/// of `extra_srcs` that name a target. `extra_inputs` are the paths of those sources: each compile and run of the member's own units in
/// the derived form has each as one more input than the table form's, and nothing else differs.
pub const Member = struct {
    path: []const u8,
    args: []const u8 = "",
    head: []const u8 = "",
    table_args: ?[]const u8 = null,
    extra_inputs: []const []const u8 = &.{},
};

/// An example workspace: its cell, its members as its root BUCK file lists them (`_PATHS`), and the files of the cell outside the members
/// that a line names (`extra_srcs`) or the root's `:rustfmt_config` reads, with the build file that exports them; and the `src` of that
/// `:rustfmt_config` (Starlark: the root's config, or None for rustfmt's defaults).
pub const Example = struct { cell: []const u8, members: []const Member, outside: []const []const u8 = &.{}, outside_build: [2][]const u8 = .{ "", "" }, fmt_config: []const u8 = "None" };

pub const crates: Example = .{
    .cell = "crates",
    .members = &.{
        .{ .path = "crates/covdemo" },
        .{ .path = "crates/hook", .args = "extra_srcs = [\"tests/fixtures/usage.txt\"]" },
        .{ .path = "crates/linked" },
        .{ .path = "crates/linkuser" },
        .{ .path = "crates/macros" },
        .{ .path = "crates/pgdemo" },
        .{ .path = "crates/protos", .args = "extra_srcs = [\"//shared:proto\"]", .table_args = "", .extra_inputs = &.{"shared/proto"} },
        .{ .path = "crates/selfdev" },
        .{
            .path = "crates/stamped",
            .head = "load(\"@buildrules//rules/rust:cargo_unit.bzl\", \"stamp_file\")\n\nstamp_file(name = \"build_commit\", src = \"build_commit.txt\")\n",
            .args = "extra_srcs = [\"//shared:stamp.rs\"], stamp_env = {\"FIXTURE_BUILD_COMMIT_OVERRIDE\": \":build_commit\"}, stamp_rustc_env = {\"FIXTURE_BUILD_COMMIT\": \":build_commit\"}",
            .table_args = "stamp_env = {\"FIXTURE_BUILD_COMMIT_OVERRIDE\": \":build_commit\"}, stamp_rustc_env = {\"FIXTURE_BUILD_COMMIT\": \":build_commit\"}",
            .extra_inputs = &.{"shared/stamp.rs"},
        },
        .{ .path = "crates/zdemo" },
    },
    .outside = &.{ "rustfmt.toml", "shared/proto", "shared/stamp.rs" },
    .outside_build = .{ "shared/RULES", "export_file(name = \"stamp.rs\", src = \"stamp.rs\", mode = \"reference\", visibility = [\"PUBLIC\"])\nexport_file(name = \"proto\", src = \"proto\", mode = \"reference\", visibility = [\"PUBLIC\"])\n" },
    .fmt_config = "\"rustfmt.toml\"",
};

pub const gitcrates: Example = .{ .cell = "gitcrates", .members = &.{.{ .path = "crates/gdemo" }} };

/// The steps of this part, as the derived form names its targets.
const steps = [_][]const u8{ "bin", "debug", "lib", "release" };

/// Adds each file below the directory `dir` to `into`, at its path below `dir` after `prefix`.
fn addTree(a: Allocator, into: *std.ArrayList([2][]const u8), dir: []const u8, prefix: []const u8) !void {
    var d = try std.fs.cwd().openDir(dir, .{ .iterate = true });
    defer d.close();
    var walker = try d.walk(a);
    defer walker.deinit();
    while (try walker.next()) |e| {
        if (e.kind != .file and e.kind != .sym_link) continue;
        const bytes = try d.readFileAlloc(a, e.path, 64 << 20);
        try into.append(a, .{ try std.fs.path.join(a, &.{ prefix, e.path }), bytes });
    }
}

fn work(a: Allocator) ![]const u8 {
    return std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
}

/// `rules_toml_src` with `cargo_units` set to `form`.
pub fn rulesToml(a: Allocator, form: []const u8) ![]const u8 {
    return std.mem.replaceOwned(u8, a, rules_toml_src, "{form}", form);
}

/// The files every repository of these tests has: the globals, the packages of `support` and the staged rules.
pub fn common(a: Allocator, files: *std.ArrayList([2][]const u8)) !void {
    const w = try work(a);
    try files.append(a, .{ "testing/prelude.bzl", prelude_bzl });
    try files.appendSlice(a, &support);
    for (staged) |p| try files.append(a, .{ p, try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ w, p }), 1 << 20) });
}

/// The repository of the example `ex` (see the file comment).
pub fn exampleFixture(a: Allocator, f: *kit.Fixture, ex: Example) !void {
    return exampleFixtureWith(a, f, ex, .{});
}

/// What a test adds to the repository of an example: files, and a call each member's build file makes after `table_form`, given the same
/// arguments, which `load` names (`<file>`, `<symbol>`).
pub const More = struct { files: []const [2][]const u8 = &.{}, load: [2][]const u8 = .{ "", "" } };

/// The repository of the example `ex` with `more`.
pub fn exampleFixtureWith(a: Allocator, f: *kit.Fixture, ex: Example, more: More) !void {
    const w = try work(a);
    var files: std.ArrayList([2][]const u8) = .empty;
    try common(a, &files);
    const lock = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ w, ex.cell, "buildrules.lock.bzl" }), 16 << 20);
    try files.append(a, .{ "buildrules.lock.bzl", lock });
    for (ex.members) |m| try addTree(a, &files, try std.fs.path.join(a, &.{ w, ex.cell, m.path }), m.path);
    try addTree(a, &files, try std.fs.path.join(a, &.{ w, ex.cell, "third_party/buildrules" }), "third_party/buildrules");
    for (ex.outside) |p| {
        const at = try std.fs.path.join(a, &.{ w, ex.cell, p });
        if ((try std.fs.cwd().statFile(at)).kind == .directory) {
            try addTree(a, &files, at, p);
        } else try files.append(a, .{ p, try std.fs.cwd().readFileAlloc(a, at, 1 << 20) });
    }
    if (ex.outside_build[0].len != 0) try files.append(a, ex.outside_build);
    // The glue's package, as Buck2 reads it, and its sources for units.json.
    const glue = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ w, ex.cell, "third_party/buildrules/BUCK" }), 16 << 20);
    try files.appendSlice(a, &.{
        .{ "third_party/buildrules/RULES", glue },
        .{ "glue_sources.bzl", try glueSources(a, glue) },
        .{ "units.bzl", units_bzl },
        .{ "table_form.bzl", table_form_bzl },
    });
    try files.appendSlice(a, more.files);
    var paths: std.ArrayList(u8) = .empty;
    for (ex.members) |m| try paths.print(a, "\"{s}\", ", .{m.path});
    try files.append(a, .{ "RULES", try std.fmt.allocPrint(a,
        \\load("@buildrules//rules/rust:derived.bzl", "cargo_members")
        \\load("@buildrules//rules/rust:fmt.bzl", "rustfmt_config")
        \\load("//:units.bzl", "table_units")
        \\
        \\table_units(name = "units", visibility = ["PUBLIC"])
        \\cargo_members(name = "cargo_members", ws = "", members = [{s}])
        \\rustfmt_config(name = "rustfmt_config", src = {s}, visibility = ["PUBLIC"])
        \\
    , .{ paths.items, ex.fmt_config }) });
    for (ex.members) |m| {
        const sep = if (m.args.len == 0) "" else ", ";
        var text: std.ArrayList(u8) = .empty;
        try text.appendSlice(a, "load(\"@buildrules//rules/rust:derived.bzl\", \"cargo_package_derived\")\nload(\"//:table_form.bzl\", \"table_form\")\n");
        if (more.load[0].len != 0) try text.print(a, "load(\"{s}\", \"{s}\")\n", .{ more.load[0], more.load[1] });
        try text.print(a,
            \\{s}
            \\cargo_package_derived(path = ".", third_party = "//third_party/buildrules"{s}{s})
            \\table_form({s})
            \\
        , .{ m.head, sep, m.args, m.table_args orelse m.args });
        if (more.load[0].len != 0) try text.print(a, "{s}({s})\n", .{ more.load[1], m.table_args orelse m.args });
        try files.append(a, .{ try std.fmt.allocPrint(a, "{s}/RULES", .{m.path}), text.items });
    }
    try f.initRules(a, try rulesToml(a, "dynamic"), files.items, true);
}

/// The content of what a step reads: a source by its path, from the repository; an output, by its path, from what a write or a
/// `write_json` of a job analysed so far wrote.
pub const Sources = struct {
    f: *kit.Fixture,

    pub fn contents(s: *Sources) dynamic.Contents {
        return .{ .ctx = s, .get = get };
    }

    fn get(ctx: *anyopaque, a: Allocator, in: record.Input) Allocator.Error!?[]const u8 {
        const s: *Sources = @ptrCast(@alignCast(ctx));
        return switch (in.base) {
            .output => |x| {
                for (s.f.done.items) |d| for (d.actions.records) |r| switch (r.payload) {
                    .write => |y| if (std.mem.eql(u8, r.outputs[0].path, x.path)) return y.content,
                    .write_json => |y| if (std.mem.eql(u8, r.outputs[0].path, x.path)) return y.content,
                    else => {},
                };
                return null;
            },
            .source => |x| {
                var tf: @import("tree").Failure = .{};
                return s.f.mem.tree().read(a, x.path, &tf) catch |e| switch (e) {
                    error.OutOfMemory => error.OutOfMemory,
                    else => null,
                };
            },
            else => null,
        };
    }
};

/// The analysis of `label` and the run of its one step; a failure shows its message. The records are the step's, the anon targets'
/// following its own.
pub fn derived(f: *kit.Fixture, label: []const u8) !struct { done: kit.Fixture.Done, records: []const record.Record } {
    const d = f.analyse(label) catch |e| {
        std.debug.print("{s}: {s}{s}\n", .{ label, f.failure.message, f.graph.message });
        return e;
    };
    try t.expectEqual(@as(usize, 1), d.pending.len);
    var sources: Sources = .{ .f = f };
    const o = dynamic.step(f.a, d.pending[0], sources.contents(), &f.failure) catch |e| {
        std.debug.print("{s}, its step: {s}\n", .{ label, f.failure.message });
        return e;
    };
    return .{ .done = d, .records = try doneRecords(label, o) };
}

/// The records of the step that ran, or, for one that waits, what it waits for, shown.
pub fn doneRecords(label: []const u8, o: dynamic.Outcome) ![]const record.Record {
    return switch (o) {
        .done => |x| x.records,
        .waiting => |w| {
            std.debug.print("{s}: its step waits for {any}\n", .{ label, w });
            return error.TestStepWaits;
        },
    };
}

/// `s` with each output directory of a configured or anon target that starts a path, `out/<cell>/<package>/<name>__<digits>` or
/// `out/anon/<name>__<digits>` (engine/analysis's docs/output-paths.md), written `{<name>}`: a unit's anon target and its target in the
/// table form, which have one name, alike.
pub fn plain(a: Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, s, i, "out/")) |at| {
        try out.appendSlice(a, s[i..at]);
        if (at != 0 and s[at - 1] != '=' and s[at - 1] != '/' and s[at - 1] != ' ' and s[at - 1] != '"') {
            try out.appendSlice(a, "out/");
            i = at + 4;
            continue;
        }
        // The first part of the path after `out/` that is `<name>__<16 hex>`, with `-<16 hex>` for an execution configuration.
        var k = at + 4;
        const found: ?[2]usize = while (k < s.len) {
            const end = std.mem.indexOfAnyPos(u8, s, k, "/\"\n ") orelse s.len;
            const part = s[k..end];
            if (std.mem.lastIndexOf(u8, part, "__")) |u| if (isDigits(part[u + 2 ..])) break .{ k + u, end };
            if (end == s.len or s[end] != '/') break null;
            k = end + 1;
        } else null;
        if (found) |x| {
            const name_at = std.mem.lastIndexOfScalar(u8, s[at..x[0]], '/').? + at + 1;
            try out.print(a, "{{{s}}}", .{s[name_at..x[0]]});
            i = x[1];
        } else {
            try out.appendSlice(a, "out/");
            i = at + 4;
        }
    }
    try out.appendSlice(a, s[i..]);
    return out.items;
}

/// `<16 hex>` or `<16 hex>-<16 hex>`.
fn isDigits(s: []const u8) bool {
    if (s.len != 16 and s.len != 33) return false;
    for (s, 0..) |c, i| {
        if (i == 16) {
            if (c != '-') return false;
        } else if (!std.ascii.isHex(c)) return false;
    }
    return true;
}

/// The categories of the actions that compile a unit, run a build script, and unpack and patch a crate's sources.
const compiles = [_][]const u8{ "build_script", "crate_patch", "crate_unpack", "rustc" };

/// Adds to `into` each action of `records` in `compiles`, by `<category> <identifier>`: its inputs, arguments and environment, one a
/// line, each `plain`. An action met twice must be the same.
pub fn compilesOf(a: Allocator, records: []const record.Record, into: *std.StringArrayHashMapUnmanaged([]const u8)) !void {
    for (records) |r| {
        for (compiles) |c| {
            if (std.mem.eql(u8, c, r.category)) break;
        } else continue;
        const x = r.payload.run;
        var text: std.ArrayList(u8) = .empty;
        for (x.exe) |s| try text.print(a, "exe {s}\n", .{try plain(a, s)});
        for (x.arguments) |s| try text.print(a, "arg {s}\n", .{try plain(a, s)});
        for (x.env) |p| try text.print(a, "env {s}={s}\n", .{ p.key, try plain(a, p.value) });
        // In the order of their paths as written, which differ between the forms (a table unit's outputs are below its package, an
        // anon unit's below out/anon): sorted once written `plain`.
        var ins: std.ArrayList([]const u8) = .empty;
        for (r.inputs) |in| try ins.append(a, try plain(a, inputPath(in)));
        std.mem.sort([]const u8, ins.items, {}, lessStr);
        for (ins.items) |in| try text.print(a, "in {s}\n", .{in});
        const key = try std.fmt.allocPrint(a, "{s} {s}", .{ r.category, r.identifier.? });
        if (into.get(key)) |was| {
            try t.expectEqualStrings(was, text.items);
        } else try into.put(a, key, text.items);
    }
}

pub fn inputPath(in: record.Input) []const u8 {
    return switch (in.base) {
        .source => |s| s.path,
        .output => |o| o.path,
        .dynamic => |o| o.path,
    };
}

/// The compile actions of every unit the table form's `:table_<step>` of `pkg` builds: the actions of each target it depends on, at any
/// depth; and the outputs it gives, `name path` a line, each path `plain`.
pub fn tableForm(a: Allocator, f: *kit.Fixture, pkg: []const u8, step: []const u8, into: *std.StringArrayHashMapUnmanaged([]const u8)) ![]const u8 {
    const label = try std.fmt.allocPrint(a, "//{s}:table_{s}", .{ pkg, step });
    const d = f.analyse(label) catch |e| {
        std.debug.print("{s}: {s}{s}\n", .{ label, f.failure.message, f.graph.message });
        return e;
    };
    var seen: std.AutoHashMapUnmanaged(*const config.configured.Node, void) = .empty;
    var todo: std.ArrayList(*const config.configured.Node) = .empty;
    try todo.append(a, d.node);
    while (todo.pop()) |n| {
        if ((try seen.getOrPut(a, n)).found_existing) continue;
        for (f.done.items) |x| if (x.node == n) try compilesOf(a, x.actions.records, into);
        try todo.appendSlice(a, n.deps);
    }
    for (d.actions.records) |r| if (r.payload == .write_json) return outputsText(a, r.payload.write_json.content);
    return error.TestExpectedOutputsJson;
}

/// `{"name": "path", ...}` as `name path` lines, sorted by name.
pub fn outputsText(a: Allocator, json: []const u8) ![]const u8 {
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, json, .{});
    const keys = try a.dupe([]const u8, v.object.keys());
    std.mem.sort([]const u8, keys, {}, lessStr);
    var out: std.ArrayList(u8) = .empty;
    for (keys) |k| try out.print(a, "{s} {s}\n", .{ k, try plain(a, v.object.get(k).?.string) });
    return out.items;
}

pub fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The entries of the directory a derived step fills: `name path` a line, in the order the directory lays them out, each path `plain`.
pub fn entriesOf(a: Allocator, d: kit.Fixture.Done, step: []const u8, records: []const record.Record) ![]const u8 {
    const path = try analysis.out_path.output(a, d.node.label, step);
    for (records) |r| {
        if (r.payload != .symlinked_dir or !std.mem.eql(u8, r.outputs[0].path, path)) continue;
        var out: std.ArrayList(u8) = .empty;
        for (r.payload.symlinked_dir.entries) |e| try out.print(a, "{s} {s}\n", .{ e.path, try plain(a, inputPath(r.inputs[e.input])) });
        return out.items;
    }
    return error.TestExpectedTheStepsDirectory;
}

/// The keys of `m`, sorted.
pub fn sortedKeys(a: Allocator, m: std.StringArrayHashMapUnmanaged([]const u8)) ![]const []const u8 {
    const keys = try a.dupe([]const u8, m.keys());
    std.mem.sort([]const u8, keys, {}, lessStr);
    return keys;
}

/// Expects the actions of `got` (the derived form's) to be those of `want` (the table form's), action by action; shows the first that
/// differs.
pub fn expectSameCompiles(a: Allocator, what: []const u8, got: std.StringArrayHashMapUnmanaged([]const u8), want: std.StringArrayHashMapUnmanaged([]const u8)) !void {
    const g = try sortedKeys(a, got);
    const w = try sortedKeys(a, want);
    var i: usize = 0;
    while (i < @max(g.len, w.len)) : (i += 1) {
        const gk = if (i < g.len) g[i] else "(none)";
        const wk = if (i < w.len) w[i] else "(none)";
        if (!std.mem.eql(u8, gk, wk)) {
            std.debug.print("{s}: the derived form has the action `{s}` where the table form has `{s}`\n", .{ what, gk, wk });
            return error.TestExpectedEqual;
        }
        if (!std.mem.eql(u8, got.get(gk).?, want.get(wk).?)) {
            std.debug.print("{s}: `{s}` differs:\nderived:\n{s}\ntable:\n{s}\n", .{ what, gk, got.get(gk).?, want.get(wk).? });
            return error.TestExpectedEqual;
        }
    }
}

/// What holding every member and step of `ex` to the table form saw: how many steps had no output, how many had some, and the number
/// of actions compared.
const Seen = struct { empty: usize = 0, filled: usize = 0, compiles: usize = 0 };

/// Holds each step of each member of `ex` in the derived form to the same step in the table form (see the file comment).
/// `into` (the derived form's compiles) with each of `m.extra_inputs` taken out of the inputs of the compiles and runs of `m`'s own units
/// (`rustc` and `build_script`, identified `<crate>-<version>_<hash>`, the crate the member directory's name); each of those actions
/// must have each, and no other action any.
pub fn withoutExtraInputs(a: Allocator, what: []const u8, m: Member, into: *std.StringArrayHashMapUnmanaged([]const u8)) !void {
    if (m.extra_inputs.len == 0) return;
    const crate = std.fs.path.basename(m.path);
    var it = into.iterator();
    while (it.next()) |e| {
        const key = e.key_ptr.*;
        const own = for ([_][]const u8{ "rustc ", "build_script " }) |c| {
            if (std.mem.startsWith(u8, key, c) and std.mem.startsWith(u8, key[c.len..], crate) and key.len > c.len + crate.len and key[c.len + crate.len] == '-') break true;
        } else false;
        for (m.extra_inputs) |p| {
            const line = try std.fmt.allocPrint(a, "in {s}\n", .{p});
            const at = std.mem.indexOf(u8, e.value_ptr.*, line);
            if (own != (at != null)) {
                std.debug.print("{s}: `{s}` {s} the input {s}\n", .{ what, key, if (own) "lacks" else "has", p });
                return error.TestExpectedEqual;
            }
            if (at) |i| e.value_ptr.* = try std.mem.concat(a, u8, &.{ e.value_ptr.*[0..i], e.value_ptr.*[i + line.len ..] });
        }
    }
}

fn expectExample(ex: Example) !Seen {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try exampleFixture(a, &f, ex);
    defer f.deinit();
    var seen: Seen = .{};
    for (ex.members) |m| for (steps) |step| {
        const what = try std.fmt.allocPrint(a, "{s} //{s}:{s}", .{ ex.cell, m.path, step });
        const got = try derived(&f, try std.fmt.allocPrint(a, "//{s}:{s}", .{ m.path, step }));
        var derived_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        try compilesOf(a, got.records, &derived_compiles);
        try withoutExtraInputs(a, what, m, &derived_compiles);
        var table_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        const want_outputs = try tableForm(a, &f, m.path, step, &table_compiles);
        try expectSameCompiles(a, what, derived_compiles, table_compiles);
        const got_outputs = try entriesOf(a, got.done, step, got.records);
        if (!std.mem.eql(u8, want_outputs, got_outputs)) {
            std.debug.print("{s}: the outputs differ:\nderived:\n{s}\ntable:\n{s}\n", .{ what, got_outputs, want_outputs });
            return error.TestExpectedEqual;
        }
        if (got_outputs.len == 0) seen.empty += 1 else seen.filled += 1;
        seen.compiles += derived_compiles.count();
    };
    return seen;
}

test "cargo_package derived: every step of every member of examples/crates asks for the table form's units, each unit's actions the table form's, and gives the table form's outputs (defect: a unit, an edge, a flag, a source or an output that is not the table's)" {
    const seen = try expectExample(crates);
    // `:bin` of a member with no binary is empty, and of one with binaries is not; `:lib`, `:debug` and `:release` are never empty.
    try t.expect(seen.empty > 0);
    try t.expect(seen.filled >= 3 * crates.members.len);
    try t.expect(seen.compiles > 0);
}

test "cargo_package derived: the member of examples/gitcrates, whose dependencies are a git commit's packages, builds the table form's units and outputs (defect: a git source named, laid out or pinned otherwise)" {
    const seen = try expectExample(gitcrates);
    try t.expect(seen.compiles > 0);
}

test "cargo_package derived: every member target depends on every member's :sources, through the workspace's :cargo_members (defect: a member's files missing from another member's target)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try exampleFixture(a, &f, crates);
    defer f.deinit();
    for (crates.members) |m| for (steps) |step| {
        const d = try f.analyse(try std.fmt.allocPrint(a, "//{s}:{s}", .{ m.path, step }));
        var reached: std.StringHashMapUnmanaged(void) = .empty;
        var todo: std.ArrayList(*const config.configured.Node) = .empty;
        try todo.append(a, d.node);
        while (todo.pop()) |n| {
            const l = n.label.label;
            if ((try reached.getOrPut(a, try std.fmt.allocPrint(a, "{s}//{s}:{s}", .{ l.cell, l.package, l.name }))).found_existing) continue;
            try todo.appendSlice(a, n.deps);
        }
        for (crates.members) |other| {
            const want = try std.fmt.allocPrint(a, "root//{s}:sources", .{other.path});
            if (!reached.contains(want)) {
                std.debug.print("//{s}:{s} does not depend on {s}\n", .{ m.path, step, want });
                return error.TestExpectedDependency;
            }
        }
    };
}

// ---- a workspace written here ----------------------------------------------------------------------------------------

/// A unit body as units.json has it (cli/src/cargo_units.zig), the fields `cargo_unit_attrs` reads: `extra` (JSON members, each
/// followed by a comma) before the profile.
pub fn unitJson(comptime crate: []const u8, comptime source: []const u8, comptime kind: []const u8, comptime mode: []const u8, comptime extra: []const u8) []const u8 {
    return "{\"crate\": \"" ++ crate ++ "\", \"version\": \"0.1.0\", \"source\": \"" ++ source ++ "\", \"target_kind\": [\"" ++ kind ++ "\"], " ++
        "\"target_name\": \"" ++ crate ++ "\", \"crate_types\": [\"" ++ (if (std.mem.eql(u8, kind, "lib")) "lib" else "bin") ++ "\"], \"mode\": \"" ++ mode ++ "\", " ++
        "\"side\": \"" ++ (if (std.mem.eql(u8, kind, "custom-build")) "host" else "target") ++ "\", \"edition\": \"2021\", \"crate_root\": \"" ++
        (if (std.mem.eql(u8, kind, "custom-build")) "build.rs" else if (std.mem.eql(u8, kind, "bin")) "src/main.rs" else if (std.mem.eql(u8, kind, "test")) "tests/" ++ crate ++ ".rs" else "src/lib.rs") ++ "\", \"cfgs\": [], " ++ extra ++
        "\"profile\": {\"lto\": \"false\", \"codegen_backend\": null, \"rpath\": false, \"incremental\": false, \"strip\": \"none\", \"opt_level\": \"0\", " ++
        "\"debuginfo\": 2, \"debug_assertions\": true, \"overflow_checks\": true, \"panic\": \"unwind\", \"codegen_units\": null}}";
}

/// The units.json of a workspace of two members, `a` (crates/a) and `b` (crates/b): `a`'s library depends on `b`'s and on the registry
/// crate `reg`, whose build script and its run an override may drop; `b` has a binary too. `a` has two tests, of its library and an
/// integration test, both of the name `a`; `b` has none. `{refused}`, `{overrides}`, `{schema}`, `{rustc}` and `{postgres}` (members
/// of `a`'s row) are filled by each test.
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

const row_a = "{\"path\": \"crates/a\", \"check_cfg\": [], \"lints\": {\"rust\": [], \"clippy\": []}, \"deny_warnings\": false, \"actions\": {}{postgres}}";
const row_b = "{\"path\": \"crates/b\", \"check_cfg\": [\"--check-cfg\", \"cfg(b)\"], \"lints\": {\"rust\": [], \"clippy\": []}, \"deny_warnings\": false, \"actions\": {}}";

/// What a test of the small workspace changes: units.json's fields, the members `:cargo_members` lists, the value of `cargo_units` and
/// the arguments of `b`'s line.
pub const Small = struct {
    schema: []const u8 = "1",
    rustc: []const u8 = "1.95.0",
    refused: []const u8 = "{}",
    overrides: []const u8 = "{}",
    postgres: []const u8 = "",
    members: []const u8 = "[\"crates/a\", \"crates/b\"]",
    form: []const u8 = "dynamic",
    b_args: []const u8 = "extra_srcs = [\"data/b.txt\"]",
};

/// A member's build file of the small workspace: `small_member` of testing.bzl (a build file has no `if`), which declares the derived
/// form when `cargo_units` says so, else a target `:lib` that says `table`.
pub const small_member =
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
    for ([_][2][]const u8{ .{ "{schema}", s.schema }, .{ "{rustc}", s.rustc }, .{ "{refused}", s.refused }, .{ "{overrides}", s.overrides }, .{ "{postgres}", s.postgres } }) |r|
        units = try std.mem.replaceOwned(u8, a, units, r[0], r[1]);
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
        .{ "crates/a/RULES", try std.mem.replaceOwned(u8, a, small_member, "{args}", "") },
        .{ "crates/a/BUCK", "" },
        .{ "crates/a/Cargo.toml", "" },
        .{ "crates/a/src/lib.rs", "" },
        .{ "crates/a/tests/a.rs", "" },
        .{ "crates/b/RULES", try std.mem.replaceOwned(u8, a, small_member, "{args}", try std.fmt.allocPrint(a, ", {s}", .{s.b_args})) },
        .{ "crates/b/BUCK", "" },
        .{ "crates/b/Cargo.toml", "" },
        .{ "crates/b/src/lib.rs", "" },
        .{ "crates/b/src/main.rs", "" },
        .{ "crates/b/data/b.txt", "" },
        .{ "crates/b/target/debug/stale.rlib", "" },
    });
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
