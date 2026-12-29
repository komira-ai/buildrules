//! `:lint`, `:typecheck`, `:flycheck` and `:fmt` of the derived form of `cargo_package` (rules/rust/derived.bzl; docs/design/cargo-units.md,
//! section 5, task 8b) over the example workspaces, in the repository cargo_examples_test.zig makes of each: every member's `:lint`,
//! `:typecheck` and `:flycheck` run the actions of the table form's (the twins `cargo_package` declares from the committed table,
//! rules/rust/cargo.bzl, here `table_checks`), unit by unit, and give its outputs; its `:fmt` runs rustfmt with the roots, editions,
//! config and inputs of the table form's plan (`fmt_plan` over the table's units). The rest of these targets' tests are
//! engine/anon/cargo_package_lint_test.zig.

const std = @import("std");
const Allocator = std.mem.Allocator;
const cargo_kit = @import("cargo_kit");
const kit = cargo_kit.kit;
const examples = @import("cargo_examples_test.zig");
const t = std.testing;

const checks = cargo_kit.checks;
const rustfmtRuns = cargo_kit.rustfmtRuns;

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

const more: examples.More = .{ .files = &.{.{ "table_checks.bzl", table_checks_bzl }}, .load = .{ "//:table_checks.bzl", "table_checks" } };

/// The members of the set `m`, sorted.
fn setKeys(a: Allocator, m: std.StringArrayHashMapUnmanaged(void)) ![]const []const u8 {
    const keys = try a.dupe([]const u8, m.keys());
    std.mem.sort([]const u8, keys, {}, cargo_kit.lessStr);
    return keys;
}

/// Holds `:fmt` of the member `m` of `ex` to the table form's plan (see the file comment): one rustfmt run per edition of the plan, its
/// arguments after `--check` the edition, the config and the roots, its source inputs those of the plan's sources (with the member's
/// `extra_inputs`, which the table form is declared without) and the config's, and one marker per edition in `fmt/`.
fn expectFmt(a: Allocator, f: *kit.Fixture, ex: examples.Example, m: examples.Member) !void {
    const what = try std.fmt.allocPrint(a, "{s} //{s}:fmt", .{ ex.cell, m.path });
    const got = try cargo_kit.derived(f, try std.fmt.allocPrint(a, "//{s}:fmt", .{m.path}));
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
    std.mem.sort([]const u8, editions, {}, cargo_kit.lessStr);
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
        for (args[at..]) |s| try got_args.append(a, try cargo_kit.plain(a, if (std.mem.startsWith(u8, s, "./")) s[2..] else s));
        if (got_args.items.len != want.items.len) {
            std.debug.print("{s}: edition {s} runs rustfmt with {any}, the plan says {any}\n", .{ what, e, got_args.items, want.items });
            return error.TestExpectedEqual;
        }
        for (want.items, got_args.items) |w, g| try t.expectEqualStrings(w, g);
        var got_in: std.StringArrayHashMapUnmanaged(void) = .empty;
        for (r.inputs) |in| {
            if (in.base != .source) continue;
            const p = cargo_kit.inputPath(in);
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
    try t.expectEqualStrings(markers.items, try cargo_kit.entriesOf(a, got.done, "fmt", got.records));
}

/// Holds `:lint`, `:typecheck`, `:flycheck` and `:fmt` of every member of `ex` to the table form's (see the file comment); the number of
/// twins compared.
fn expectChecks(ex: examples.Example) !usize {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try examples.exampleFixtureWith(a, &f, ex, more);
    defer f.deinit();
    var twins: usize = 0;
    for (ex.members) |m| {
        for (checks) |step| {
            const what = try std.fmt.allocPrint(a, "{s} //{s}:{s}", .{ ex.cell, m.path, step });
            const got = try cargo_kit.derived(&f, try std.fmt.allocPrint(a, "//{s}:{s}", .{ m.path, step }));
            var derived_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
            try cargo_kit.compilesOf(a, got.records, &derived_compiles);
            try examples.withoutExtraInputs(a, what, m, &derived_compiles);
            var table_compiles: std.StringArrayHashMapUnmanaged([]const u8) = .empty;
            const want_outputs = try examples.tableForm(a, &f, m.path, step, &table_compiles);
            try examples.expectSameCompiles(a, what, derived_compiles, table_compiles);
            const got_outputs = try cargo_kit.entriesOf(a, got.done, step, got.records);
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
    try t.expect(try expectChecks(examples.crates) >= 3 * examples.crates.members.len);
}

test "cargo_package derived: :lint, :typecheck, :flycheck and :fmt of the member of examples/gitcrates run the table form's commands and give its outputs (defect: a git package's unit checked, or its source read otherwise)" {
    try t.expect(try expectChecks(examples.gitcrates) >= 3);
}
