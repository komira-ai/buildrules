//! This repository's `.buckconfig` (buckconfig.fixture, a copy byte for byte) converted: the result loads with the engine's reader of
//! RULES.toml, and gives the cells, cell aliases, external cell, ignored paths and globals of the RULES.toml checked in at the root (read
//! from the tests' data directory, BUILDRULES_TEST_WORK), and the platform of each cell that `target_platform_detector_spec` gives.
const std = @import("std");
const cc = @import("convert_config.zig");
const kit = @import("kit_test.zig");
const rules_toml = @import("rules_toml");
const t = std.testing;
const Allocator = std.mem.Allocator;

fn load(a: Allocator, file: []const u8, text: []const u8) !rules_toml.Rules {
    var refusal: rules_toml.Refusal = .{};
    return rules_toml.load(a, file, text, &refusal) catch |e| {
        std.debug.print("{s}\n", .{refusal.message});
        return e;
    };
}

fn checkedIn(a: Allocator) !rules_toml.Rules {
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const text = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, "RULES.toml" }), 1 << 20);
    return load(a, "RULES.toml", text);
}

fn expectNamed(want: []const rules_toml.Named, got: []const rules_toml.Named) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try t.expectEqualStrings(w.name, g.name);
        try t.expectEqualStrings(w.target, g.target);
    }
}

/// The platform label the first detector that matches `path` gives, as the engine takes it.
fn platformOf(rules: *const rules_toml.Rules, path: []const u8) ?[]const u8 {
    for (rules.platform_detectors) |d| {
        const matches = std.mem.eql(u8, d.path, ".") or std.mem.eql(u8, d.path, path) or
            (std.mem.startsWith(u8, path, d.path) and path.len > d.path.len and path[d.path.len] == '/');
        if (!matches) continue;
        for (rules.platforms) |p| if (std.mem.eql(u8, p.name, d.platform)) return p.target;
    }
    return null;
}

test "repo: this repository's .buckconfig converts to a RULES.toml that loads, with the cells, aliases, external cell, ignore and globals of the checked-in RULES.toml (defect: a cell or alias lost or renamed)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const a = h.a();
    try h.put(".buckconfig", @embedFile("buckconfig.fixture"));
    try h.put("BUCK", "load(\"//rules/rust:derived.bzl\", \"cargo_units_form\")\n");
    try h.put("rules/rust/derived.bzl", "def cargo_units_form():\n    return read_config(\"buildrules\", \"cargo_units\", \"table\")\n");
    const r = try h.run(&.{});
    try t.expectEqual(cc.exit_ok, r.code);
    try t.expectEqualStrings("", r.err);
    const got = try load(a, "converted", r.out);
    const want = try checkedIn(a);

    try t.expectEqual(want.cells.len, got.cells.len);
    for (want.cells, got.cells) |w, g| {
        try t.expectEqualStrings(w.name, g.name);
        try t.expectEqualStrings(w.path, g.path);
    }
    try expectNamed(want.cell_aliases, got.cell_aliases);
    try t.expectEqual(@as(usize, 1), got.external_cells.len);
    const wp = want.external_cells[0];
    const gp = got.external_cells[0];
    try t.expectEqualStrings(wp.name, gp.name);
    try t.expectEqualStrings(wp.git, gp.git);
    try t.expectEqualStrings(wp.commit, gp.commit);
    try t.expectEqualStrings(wp.sha256, gp.sha256);
    try t.expectEqualStrings(wp.subdir, gp.subdir);
    try t.expectEqual(want.ignore.len, got.ignore.len);
    for (want.ignore, got.ignore) |w, g| try t.expectEqualStrings(w, g);
    try t.expectEqualStrings(want.globals.?, got.globals.?);
    try t.expectEqual(want.build_file_name, got.build_file_name);

    // The key the scan found, typed from its default (the checked-in RULES.toml sets another default on purpose: rules/rust/derived.bzl).
    try t.expectEqual(@as(usize, 1), got.config.len);
    try t.expectEqualStrings("cargo_units", got.config[0].name);
    try t.expectEqualStrings("table", got.config[0].default.string);
}

test "repo: the converted detectors give each cell the platform target_platform_detector_spec gives it, and execution_platforms names [build] execution_platforms (defect: a nested cell gets its parent's platform)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const a = h.a();
    try h.put(".buckconfig", @embedFile("buckconfig.fixture"));
    const r = try h.run(&.{});
    try t.expectEqual(cc.exit_ok, r.code);
    const got = try load(a, "converted", r.out);
    const specs = [_]struct { []const u8, []const u8 }{
        .{ ".", "buildrules//platforms:linux_x86_64" },
        .{ "rules", "buildrules//platforms:linux_x86_64" },
        .{ "toolchains", "buildrules//platforms:linux_x86_64" },
        .{ "toolchains/zig", "buildrules//platforms:linux_x86_64" },
        .{ "examples/crates", "buildrules//platforms:linux_x86_64" },
        .{ "examples/gitcrates/a", "buildrules//platforms:linux_x86_64" },
        .{ "tests/docs_consumer", "docs_consumer//platforms:host" },
        .{ "tests/docs_consumer/platforms", "docs_consumer//platforms:host" },
    };
    for (specs) |s| try t.expectEqualStrings(s[1], platformOf(&got, s[0]).?);
    try t.expectEqual(@as(usize, 5), got.platform_detectors.len);
    try t.expectEqualStrings("tests/docs_consumer", got.platform_detectors[2].path);
    try t.expectEqual(@as(usize, 1), got.execution_platforms.len);
    for (got.platforms) |p| if (std.mem.eql(u8, p.name, got.execution_platforms[0])) {
        try t.expectEqualStrings("buildrules//platforms/exec:exec", p.target);
    };
    // The two cells no spec names get the root's platform from the detector of `.`, where Buck2 gave them none: listed.
    try t.expectEqualStrings(
        \\#   platform_detectors: cell rootcell (ci/rootcell): its packages that no deeper detector matches get the platform linux_x86_64 from the detector of ., where Buck2 gave them none
        \\#   platform_detectors: cell none (none): its packages that no deeper detector matches get the platform linux_x86_64 from the detector of ., where Buck2 gave them none
        \\
    , try kit.linesWith(a, r.out, "#   platform_detectors"));
    // [buck2], [http] and [buck2_re_client] are listed and left out.
    try t.expectEqualStrings(
        \\#   [buck2_re_client] max_total_batch_size (line 42): it told buck2 where to send actions; the client that runs a build makes that choice, not the repository, so it is never copied into RULES.toml
        \\#   [buck2] materializations (line 45): it set options of the buck2 program; RULES.toml describes the build, not one program that runs it
        \\#   [buck2] sqlite_materializer_state (line 46): it set options of the buck2 program; RULES.toml describes the build, not one program that runs it
        \\#   [buck2] defer_write_actions (line 47): it set options of the buck2 program; RULES.toml describes the build, not one program that runs it
        \\#   [http] connect_timeout_ms (line 50): it set the HTTP client of buck2; each download of the engine is a pinned file, and the engine needs no settings to get it
        \\#   [http] read_timeout_ms (line 51): it set the HTTP client of buck2; each download of the engine is a pinned file, and the engine needs no settings to get it
        \\
    , try std.mem.concat(a, u8, &.{ try kit.linesWith(a, r.out, "#   [buck2"), try kit.linesWith(a, r.out, "#   [http") }));
}
