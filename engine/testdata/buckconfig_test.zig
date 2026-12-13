//! A data directory's `.buckconfig` as RULES.toml: each section translated, the build file renamed, the bundled cell placed, the prelude as
//! `globals`, and the exact refusal of everything else.

const std = @import("std");
const t = std.testing;
const tables = @import("tables.zig");
const buckconfig = @import("buckconfig.zig");
const kit = @import("kit_test.zig");

/// The names of the files of the bundled cell in most tests.
const bundle = [_][]const u8{ "asserts.bzl", "prelude.bzl" };

fn translated(a: std.mem.Allocator, text: []const u8, paths: []const []const u8) !buckconfig.Translation {
    return translatedWith(a, text, paths, &.{});
}

fn translatedWith(a: std.mem.Allocator, text: []const u8, paths: []const []const u8, files: []const []const u8) !buckconfig.Translation {
    var d: tables.Diag = .{ .a = a };
    return buckconfig.translate(a, text, paths, files, &d);
}

fn expectRefused(text: []const u8, paths: []const []const u8, want: []const u8) !void {
    try expectRefusedWith(text, paths, &bundle, want);
}

fn expectRefusedWith(text: []const u8, paths: []const []const u8, files: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d: tables.Diag = .{ .a = arena.allocator() };
    if (buckconfig.translate(arena.allocator(), text, paths, files, &d)) |_| return error.TestExpectedRefusal else |e| try t.expectEqual(error.Refused, e);
    try t.expectEqualStrings(want, d.message);
}

test "the .buckconfig of most data directories: the root cell, and TARGETS.fixture named BUCK" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tr = try translated(a, kit.buckconfig, &.{ ".buckconfig", "TARGETS.fixture", "sub/TARGETS.fixture", "sub/TARGETS.fixture.bzl" });
    try t.expectEqualStrings("build_file_name = \"BUCK\"\n\n[cells]\n\"root\" = \".\"\n", tr.rules_toml);
    try t.expectEqualStrings("BUCK", try tr.rename(a, "TARGETS.fixture"));
    try t.expectEqualStrings("sub/BUCK", try tr.rename(a, "sub/TARGETS.fixture"));
    try t.expectEqualStrings("sub/TARGETS.fixture.bzl", try tr.rename(a, "sub/TARGETS.fixture.bzl"));
    try t.expectEqualStrings("subTARGETS.fixture", try tr.rename(a, "subTARGETS.fixture"));
}

test "repositories, aliases, a second name for a path, continuation lines and comments" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const text =
        "# comment\n; also a comment\n[repositories]\n  root = ./\n  prelude = .\n  other = ./other/\n  deep = a/b\n" ++
        "[repository_aliases]\n  o = other\n[cell_aliases]\n  config = root\n" ++
        "[buildfile]\n  name = \\\n    TARGETS.v2\n";
    const tr = try translated(a, text, &.{ ".buckconfig", "TARGETS.v2" });
    try t.expectEqualStrings(
        "build_file_name = \"BUCK\"\n\n[cells]\n\"root\" = \".\"\n\"other\" = \"other\"\n\"deep\" = \"a/b\"\n\n" ++
            "[cell_aliases]\n\"prelude\" = \"root\"\n\"o\" = \"other\"\n\"config\" = \"root\"\n",
        tr.rules_toml,
    );
    try t.expectEqualStrings("BUCK", try tr.rename(a, "TARGETS.v2"));
}

test "without [buildfile], the build file is BUCK, as Buck2's default" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tr = try translated(a, "[cells]\nroot = .\n", &.{ ".buckconfig", "BUCK" });
    try t.expectEqualStrings("BUCK", tr.build_file);
    try t.expectEqualStrings("BUCK", try tr.rename(a, "BUCK"));
}

test "a prelude cell holding prelude.bzl is RULES.toml's globals; through an alias, and at the root; not without the file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const own = try translated(a, "[cells]\nroot = .\nprelude = prelude\n", &.{ ".buckconfig", "prelude/prelude.bzl" });
    try t.expectStringStartsWith(own.rules_toml, "build_file_name = \"BUCK\"\nglobals = \"prelude/prelude.bzl\"\n\n");
    const aliased = try translated(a, "[cells]\nroot = .\np = pre\n[cell_aliases]\nprelude = p\n", &.{ ".buckconfig", "pre/prelude.bzl" });
    try t.expectStringStartsWith(aliased.rules_toml, "build_file_name = \"BUCK\"\nglobals = \"pre/prelude.bzl\"\n\n");
    const root = try translated(a, "[cells]\nroot = .\nprelude = .\n", &.{ ".buckconfig", "prelude.bzl" });
    try t.expectStringStartsWith(root.rules_toml, "build_file_name = \"BUCK\"\nglobals = \"prelude.bzl\"\n\n");
    const none = try translated(a, "[cells]\nroot = .\nprelude = prelude\n", &.{ ".buckconfig", "prelude/other.bzl" });
    try t.expectStringStartsWith(none.rules_toml, "build_file_name = \"BUCK\"\n\n");
    const aliased_away = try translated(a, "[cells]\nroot = .\n[cell_aliases]\nprelude = gone\n", &.{ ".buckconfig", "prelude.bzl" });
    try t.expectStringStartsWith(aliased_away.rules_toml, "build_file_name = \"BUCK\"\n\n");
}

test "a quote, a backslash and a tab in a name or path are escaped in the TOML" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const tr = try translated(arena.allocator(), "[cells]\nroot = .\na\"b = x\\y\n[cell_aliases]\nc\td = root\n", &.{".buckconfig"});
    try t.expectEqualStrings("build_file_name = \"BUCK\"\n\n[cells]\n\"root\" = \".\"\n\"a\\\"b\" = \"x\\\\y\"\n\n[cell_aliases]\n\"c\\td\" = \"root\"\n", tr.rules_toml);
}

test "each .buckconfig the translation cannot carry is refused with its line" {
    const cells = "[cells]\nroot = .\n";
    const cases = [_][2][]const u8{
        .{ cells ++ "[buck2]\nx = 1\n", ".buckconfig:4: [buck2] has no RULES.toml translation" },
        .{ cells ++ "[external_cells]\nprelude = bundled\n", ".buckconfig:4: [external_cells] prelude = bundled has no RULES.toml translation: only `nano_prelude = bundled` is taken" },
        .{ cells ++ "[external_cells]\nnano_prelude = git\n", ".buckconfig:4: [external_cells] nano_prelude = git has no RULES.toml translation: only `nano_prelude = bundled` is taken" },
        .{ cells ++ "[external_cells]\nnano_prelude = bundled\nnano_prelude = bundled\n", ".buckconfig:5: the external cell nano_prelude is given twice" },
        .{ cells ++ "[external_cells]\nnano_prelude = bundled\n", ".buckconfig:4: the external cell nano_prelude is in no [cells] or [repositories] entry, so it has no path" },
        .{ cells ++ "[buildfile]\nextra = x\n", ".buckconfig:4: [buildfile] extra has no RULES.toml translation" },
        .{ cells ++ "[buildfile]\nname = BUCK,TARGETS\n", ".buckconfig:4: [buildfile] name `BUCK,TARGETS` is more than one name; RULES.toml has one build file name" },
        .{ cells ++ "<file:other.buckconfig>\n", ".buckconfig:3: the include `<file:other.buckconfig>` has no RULES.toml translation" },
        .{ cells ++ "[cells\n", ".buckconfig:3: `[cells` is not a section" },
        .{ cells ++ "just words\n", ".buckconfig:3: `just words` is not a section, a key or a comment" },
        .{ "root = .\n", ".buckconfig:1: the key `root = .` is in no section" },
        .{ cells ++ "root = other\n", ".buckconfig:3: the cell root is given twice" },
        .{ cells ++ "up = ../x\n", ".buckconfig:3: the cell path `../x` is not a directory below the root" },
        .{ cells ++ "abs = /x\n", ".buckconfig:3: the cell path `/x` is not a directory below the root" },
        .{ "[cells]\nother = other\n", ".buckconfig: no cell is at `.`, the root" },
        .{ "", ".buckconfig: no cell is at `.`, the root" },
    };
    for (cases) |c| try expectRefused(c[0], &.{".buckconfig"}, c[1]);
    try expectRefused(cells, &.{ ".buckconfig", "other/.buckconfig" }, "other/.buckconfig: a .buckconfig below the root has no RULES.toml translation");
}

test "a continuation on the last line ends the value; a `\\r\\n` file reads as a `\\n` one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tr = try translated(a, "[cells]\r\nroot = .\r\n[buildfile]\r\nname = T \\", &.{".buckconfig"});
    try t.expectEqualStrings("T", tr.build_file);
}

test "a translation answers OutOfMemory, never a wrong file, when an allocation fails" {
    const texts = [_][]const u8{
        "[cells]\nroot = .\nprelude = p\nsame = .\n[cell_aliases]\na = root\n[buildfile]\nname = \\\n X\n",
        "[cells]\nroot = .\nq\"b = x\\y\n[cell_aliases]\nc\td = root\n",
        "[cells]\nroot = .\n[nope]\nx = 1\n",
        "[cells]\nroot = .\nnano_prelude = n\nprelude = n\n[external_cells]\nnano_prelude = bundled\n",
    };
    for (texts) |text| {
        var fa = kit.Failing.init();
        defer fa.deinit();
        while (true) {
            const a = fa.allocator();
            var d: tables.Diag = .{ .a = a };
            const tr = buckconfig.translate(a, text, &.{ ".buckconfig", "p/prelude.bzl", "s/X" }, &bundle, &d) catch |e| {
                if (e == error.OutOfMemory) continue;
                try t.expectEqualStrings(".buckconfig:4: [nope] has no RULES.toml translation", d.message);
                break;
            };
            _ = tr.rename(a, "s/X") catch continue;
            break;
        }
    }
}

const nano = "[cells]\n  root = .\n  nano_prelude = nano_prelude\n\n[cell_aliases]\n  prelude = nano_prelude\n\n[external_cells]\n  nano_prelude = bundled\n";

test "[external_cells] nano_prelude = bundled is an ordinary cell at its path, and its prelude.bzl is RULES.toml's globals" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const tr = try translatedWith(a, nano, &.{ ".buckconfig", "TARGETS.fixture" }, &bundle);
    try t.expectEqualStrings("nano_prelude", tr.bundled_at.?);
    try t.expectEqualStrings(
        "build_file_name = \"BUCK\"\nglobals = \"nano_prelude/prelude.bzl\"\n\n[cells]\n\"root\" = \".\"\n\"nano_prelude\" = \"nano_prelude\"\n\n[cell_aliases]\n\"prelude\" = \"nano_prelude\"\n",
        tr.rules_toml,
    );
    // [repositories] and an [external_cells] section before [cells] place it as well.
    const early = try translatedWith(a, "[external_cells]\nnano_prelude = bundled\n[repositories]\nroot = .\nnano_prelude = deep/nano\n", &.{".buckconfig"}, &bundle);
    try t.expectEqualStrings("deep/nano", early.bundled_at.?);
    // At the root, the bundle's files are the root's.
    const at_root = try translatedWith(a, "[cells]\nroot = .\nnano_prelude = .\nprelude = .\n[external_cells]\nnano_prelude = bundled\n", &.{".buckconfig"}, &bundle);
    try t.expectEqualStrings(".", at_root.bundled_at.?);
    try t.expectStringStartsWith(at_root.rules_toml, "build_file_name = \"BUCK\"\nglobals = \"prelude.bzl\"\n\n");
}

test "the bundled cell's prelude is globals only when the bundle has prelude.bzl and the prelude is that cell" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const without = try translatedWith(a, nano, &.{".buckconfig"}, &.{"asserts.bzl"});
    try t.expectStringStartsWith(without.rules_toml, "build_file_name = \"BUCK\"\n\n");
    const other = try translatedWith(a, "[cells]\nroot = .\nnano_prelude = nano\nprelude = elsewhere\n[external_cells]\nnano_prelude = bundled\n", &.{".buckconfig"}, &bundle);
    try t.expectStringStartsWith(other.rules_toml, "build_file_name = \"BUCK\"\n\n");
    const none = try translatedWith(a, nano, &.{".buckconfig"}, &bundle);
    try t.expect(none.bundled_at != null);
    const unbundled = try translatedWith(a, "[cells]\nroot = .\nnano_prelude = nano_prelude\n", &.{".buckconfig"}, &.{});
    try t.expect(unbundled.bundled_at == null);
}

test "a bundled cell with no vendored files is refused, naming the directory" {
    try expectRefusedWith(nano, &.{".buckconfig"}, &.{}, ".buckconfig:9: nano_prelude = bundled, and the vendored files have no e2e_util/nano_prelude/*.bzl to copy there");
}
