//! The derived form of `cargo_package` (rules/rust/derived.bzl) over the example workspaces, `examples/crates` and `examples/gitcrates`: each
//! step of each member held to the table form's. The rest of that form's tests are engine/anon/cargo_package_test.zig.
//!
//! The workspaces are the tests' data (BUCK): of each, the committed table (buildrules.lock.bzl), the glue's package
//! third_party/buildrules and every member's files, all sources. Over them, in one repository in memory:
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
//! the same step builds, unit by unit, and the outputs each step gives equal to the table form's.
//!
//! Every member's `:test` compiles the units the table form's `:test` compiles, each with the table form's actions, and gives one test
//! command that names each test binary and starts each as the table form's `test_run` starts it: the same `check` options, environment,
//! Postgres fixture and inputs.

const std = @import("std");
const Allocator = std.mem.Allocator;
const actions = @import("actions");
const config = @import("config");
const cargo_kit = @import("cargo_kit");
const kit = cargo_kit.kit;
const record = actions.record;
const t = std.testing;

const argvOf = cargo_kit.argvOf;
const common = cargo_kit.common;
const compilesOf = cargo_kit.compilesOf;
const derived = cargo_kit.derived;
const derivedCommand = cargo_kit.derivedCommand;
const entriesOf = cargo_kit.entriesOf;
const inputsOf = cargo_kit.inputsOf;
const lessStr = cargo_kit.lessStr;
const plain = cargo_kit.plain;
const rulesToml = cargo_kit.rulesToml;
const sortedKeys = cargo_kit.sortedKeys;
const startText = cargo_kit.startText;
const verbAt = cargo_kit.verbAt;
const work = cargo_kit.work;

test {
    _ = @import("cargo_coverage_examples_test.zig");
    _ = @import("cargo_lint_examples_test.zig");
}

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

/// The table form of a member's units, as `cargo_package` (rules/rust/cargo.bzl) declares them from the committed table: one `cargo_unit`
/// per unit of the member but a doctest, named by its id, with the line's arguments, and a test unit with its run's data and the row's
/// Postgres; and the roots of each step as `:table_<step>`, which writes the file name and the path of each output it gives into
/// `outputs.json`.
const table_form_bzl =
    \\load("@buildrules//rules/rust:cargo_unit.bzl", "cargo_unit")
    \\load("@buildrules//rules/rust:unit_attrs.bzl", "NOT_SOURCES", "cargo_unit_attrs", "run_data_globs", "test_timeout", "unit_name")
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
    \\# `coverage_branches`, which only the coverage twins read (cargo_coverage_examples_test.zig), is taken so each member's table arguments can be given.
    \\def table_form(extra_srcs = [], stamp_env = {}, stamp_rustc_env = {}, coverage_branches = True):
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
    \\            kw["timeout_seconds"] = test_timeout(row, u)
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
        .{ .path = "crates/protos", .args = "extra_srcs = [\"//shared:proto\"], coverage_branches = False", .table_args = "coverage_branches = False", .extra_inputs = &.{"shared/proto"} },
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

/// The repository of the example `ex` (see the file comment).
fn exampleFixture(a: Allocator, f: *kit.Fixture, ex: Example) !void {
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
fn outputsText(a: Allocator, json: []const u8) ![]const u8 {
    const v = try std.json.parseFromSliceLeaky(std.json.Value, a, json, .{});
    const keys = try a.dupe([]const u8, v.object.keys());
    std.mem.sort([]const u8, keys, {}, lessStr);
    var out: std.ArrayList(u8) = .empty;
    for (keys) |k| try out.print(a, "{s} {s}\n", .{ k, try plain(a, v.object.get(k).?.string) });
    return out.items;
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

/// The test binaries `:test` of each member of the example workspaces names, in the order it runs them: `<kind>-<target name>` of each
/// test unit of the member in the committed table.
const want_names = [_]struct { []const u8, []const []const u8 }{
    .{ "crates/covdemo", &.{ "bin-covdemo", "lib-covdemo", "test-runs" } },
    .{ "crates/hook", &.{ "bin-example_hook", "lib-hook", "test-cargo", "test-hook" } },
    .{ "crates/linked", &.{"lib-linked"} },
    .{ "crates/linkuser", &.{"lib-linkuser"} },
    .{ "crates/macros", &.{ "lib-macros", "test-macros" } },
    .{ "crates/pgdemo", &.{ "lib-pgdemo", "test-row" } },
    .{ "crates/protos", &.{ "lib-protos", "test-protos" } },
    .{ "crates/selfdev", &.{ "lib-selfdev", "test-pairs" } },
    .{ "crates/stamped", &.{"lib-stamped"} },
    .{ "crates/zdemo", &.{"lib-zdemo"} },
    .{ "crates/gdemo", &.{"lib-gdemo"} },
};

/// A test run's time limit: the file name of its binary (`<target name>`), and its action's `timeout_seconds` (null: none).
const Limit = struct { []const u8, ?u32 };

/// The table form's `:table_test` of `path`: the compile actions of every unit it builds (into `compiles`), and its `test_run` actions,
/// one per test, each read as `[FIXTURE...] CHECK marker --out MARKER --capture --stamp-log [OPTION...] -- BINARY` with its environment, and
/// the time limit of each by the file name of its binary (`<target name>`), null for a run without one.
fn tableTests(a: Allocator, f: *kit.Fixture, path: []const u8, compiles: *std.StringArrayHashMapUnmanaged([]const u8)) !struct { starts: []const []const u8, inputs: []const []const u8, limits: []const Limit } {
    const label = try std.fmt.allocPrint(a, "//{s}:table_test", .{path});
    const d = f.analyse(label) catch |e| {
        std.debug.print("{s}: {s}{s}\n", .{ label, f.failure.message, f.graph.message });
        return e;
    };
    var runs: std.ArrayList(record.Record) = .empty;
    var seen: std.AutoHashMapUnmanaged(*const config.configured.Node, void) = .empty;
    var todo: std.ArrayList(*const config.configured.Node) = .empty;
    try todo.append(a, d.node);
    while (todo.pop()) |n| {
        if ((try seen.getOrPut(a, n)).found_existing) continue;
        for (f.done.items) |x| if (x.node == n) {
            try cargo_kit.compilesOf(a, x.actions.records, compiles);
            for (x.actions.records) |r| if (std.mem.eql(u8, r.category, "rust_test")) try runs.append(a, r);
        };
        try todo.appendSlice(a, n.deps);
    }
    var starts: std.ArrayList([]const u8) = .empty;
    var limits: std.ArrayList(Limit) = .empty;
    for (runs.items) |r| {
        const argv = try argvOf(a, r);
        try limits.append(a, .{ std.fs.path.basename(argv[argv.len - 1]), r.payload.run.timeout_seconds });
        const k = try verbAt(argv, "marker");
        try t.expectEqualStrings("--out", argv[k + 1]);
        try t.expectEqualStrings("--capture", argv[k + 3]);
        try t.expectEqualStrings("--stamp-log", argv[k + 4]);
        try t.expectEqualStrings("--", argv[argv.len - 2]);
        var env: std.ArrayList([2][]const u8) = .empty;
        for (r.payload.run.env) |p| try env.append(a, .{ p.key, p.value });
        try starts.append(a, try startText(a, argv[0 .. k - 1], argv[k - 1], argv[k + 5 .. argv.len - 2], env.items, argv[argv.len - 1]));
    }
    return .{ .starts = starts.items, .inputs = try inputsOf(a, runs.items), .limits = limits.items };
}

/// The time limit of one action that runs, in turn, tests with the time limits `limits`: their sum when each has one, null when none has.
/// A member that names some and not others is refused by the derived form (cargo_test_step_test.zig), so no example may be one.
fn limitOfAll(limits: []const Limit) !?u32 {
    var total: u32 = 0;
    var named: usize = 0;
    for (limits) |l| if (l[1]) |n| {
        total += n;
        named += 1;
    };
    if (named == 0) return null;
    if (named != limits.len) return error.TestSomeTestsWithoutALimit;
    return total;
}

/// The time limits of examples/crates's tests (`test-timeouts` of their packages): pgdemo names both of its test targets, its library
/// `pgdemo` and its integration test `row`.
const want_limits = [_]struct { []const u8, []const u8, u32 }{
    .{ "crates/pgdemo", "pgdemo", 600 },
    .{ "crates/pgdemo", "row", 900 },
};

fn sortedCopy(a: Allocator, xs: []const []const u8) ![]const []const u8 {
    const c = try a.dupe([]const u8, xs);
    std.mem.sort([]const u8, c, {}, cargo_kit.lessStr);
    return c;
}

fn expectSameLines(what: []const u8, kind: []const u8, got: []const []const u8, want: []const []const u8) !void {
    var i: usize = 0;
    while (i < @max(got.len, want.len)) : (i += 1) {
        const g = if (i < got.len) got[i] else "(none)\n";
        const w = if (i < want.len) want[i] else "(none)\n";
        if (!std.mem.eql(u8, g, w)) {
            std.debug.print("{s}: {s} {d} differs:\nderived:\n{s}\ntable:\n{s}\n", .{ what, kind, i, g, w });
            return error.TestExpectedEqual;
        }
    }
}

/// Holds `:test` of each member of `ex` to the table form's (see the file comment); returns how many test binaries were compared.
fn expectTests(ex: Example) !usize {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try exampleFixture(a, &f, ex);
    defer f.deinit();
    var compared: usize = 0;
    for (ex.members) |m| {
        const what = try std.fmt.allocPrint(a, "{s} //{s}:test", .{ ex.cell, m.path });
        const got = try cargo_kit.derived(&f, try std.fmt.allocPrint(a, "//{s}:test", .{m.path}));
        var derived_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        try cargo_kit.compilesOf(a, got.records, &derived_compiles);
        try withoutExtraInputs(a, what, m, &derived_compiles);
        var table_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
        const table = try tableTests(a, &f, m.path, &table_compiles);
        try expectSameCompiles(a, what, derived_compiles, table_compiles);
        // Every member of the examples has a test: one command, the step's own directory its output.
        const cmd = (try derivedCommand(a, got.records)) orelse {
            std.debug.print("{s}: no test command\n", .{what});
            return error.TestExpectedTestCommand;
        };
        try t.expectEqualStrings("{test}/test", try cargo_kit.plain(a, cmd.out));
        const names = for (want_names) |w| {
            if (std.mem.eql(u8, w[0], m.path)) break w[1];
        } else return error.TestNoNamesForTheMember;
        try t.expectEqual(names.len, cmd.names.len);
        for (names, cmd.names) |w, g| try t.expectEqualStrings(w, g);
        try expectSameLines(what, "the start of test binary", try sortedCopy(a, cmd.starts), try sortedCopy(a, table.starts));
        // The command's inputs are the table form's runs' and the command's own program; a source of the line's `extra_srcs` that names a
        // target is one more input of the derived form, as of its compiles (`Member`).
        var inputs: std.ArrayList([]const u8) = .empty;
        for (cmd.inputs) |in| {
            if (std.mem.eql(u8, in, "{rust_tests}/rust_tests")) continue;
            for (m.extra_inputs) |x| {
                if (std.mem.eql(u8, in, x)) break;
            } else try inputs.append(a, in);
        }
        try expectSameLines(what, "input", inputs.items, table.inputs);
        // Each table run has the limit its package names for its target, or none; the one derived command runs them all, so it has their
        // sum when each has one, and none when none has.
        for (table.limits) |l| {
            const want: ?u32 = for (want_limits) |w| {
                if (std.mem.eql(u8, w[0], m.path) and std.mem.eql(u8, w[1], l[0])) break w[2];
            } else null;
            try t.expectEqual(want, l[1]);
        }
        try t.expectEqual(try limitOfAll(table.limits), cmd.timeout_seconds);
        compared += cmd.names.len;
    }
    return compared;
}

test "cargo_package derived: :test of every member of examples/crates compiles the table form's test units and runs every test binary in one command, each named and started as the table form's test_run starts it (defect: a binary left out, named otherwise, or run with other options, environment, fixture or inputs)" {
    // 19 test units in the table (`grep -c '"mode": "test"'` of examples/crates/buildrules.lock.bzl).
    try t.expectEqual(@as(usize, 19), try expectTests(crates));
}

test "cargo_package derived: :test of the member of examples/gitcrates runs its library's test binary (defect: a member whose dependencies are a git commit's packages has no test)" {
    try t.expectEqual(@as(usize, 1), try expectTests(gitcrates));
}
