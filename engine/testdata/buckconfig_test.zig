//! A data directory's `.buckconfig` as RULES.toml: each section translated, the build file read as `BUCK`, the prelude as `globals`, and the
//! exact refusal of everything else.

const std = @import("std");
const t = std.testing;
const tables = @import("tables.zig");
const buckconfig = @import("buckconfig.zig");
const kit = @import("kit_test.zig");

fn translated(a: std.mem.Allocator, text: []const u8, paths: []const []const u8) !buckconfig.Translation {
    return translatedWith(a, text, paths, &.{});
}

/// The translation of `text` with `bundled`, the files of Buck2's bundled cells (`NAME/PATH`).
fn translatedWith(a: std.mem.Allocator, text: []const u8, paths: []const []const u8, bundled: []const []const u8) !buckconfig.Translation {
    var d: tables.Diag = .{ .a = a };
    return buckconfig.translate(a, text, paths, &.{}, bundled, &d);
}

fn expectRefused(text: []const u8, paths: []const []const u8, want: []const u8) !void {
    return expectRefusedWith(text, paths, &.{}, want);
}

fn expectRefusedWith(text: []const u8, paths: []const []const u8, bundled: []const []const u8, want: []const u8) !void {
    return expectRefusedOwn(text, paths, &.{}, bundled, want);
}

fn expectRefusedOwn(text: []const u8, paths: []const []const u8, own: []const buckconfig.Own, bundled: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d: tables.Diag = .{ .a = arena.allocator() };
    if (buckconfig.translate(arena.allocator(), text, paths, own, bundled, &d)) |_| return error.TestExpectedRefusal else |e| try t.expectEqual(error.Refused, e);
    try t.expectEqualStrings(want, d.message);
}

test "a cell's own .buckconfig that repeats the root's [buildfile] name is translated; any other below the root is refused with its line" {
    const root = "[cells]\nroot = .\nspecial = special\n[buildfile]\nname = TARGETS.fixture\n";
    const paths = [_][]const u8{ ".buckconfig", "special/.buckconfig", "TARGETS.fixture" };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var d: tables.Diag = .{ .a = arena.allocator() };
    // Its comments and blank lines are nothing: the translation is the root's alone.
    const own = [_]buckconfig.Own{.{ .path = "special/.buckconfig", .text = "# the cell's\n[buildfile]\n  name = TARGETS.fixture\n" }};
    const tr = try buckconfig.translate(arena.allocator(), root, &paths, &own, &.{}, &d);
    try t.expectEqualStrings("build_file_name = \"BUCK\"\n\n[cells]\n\"root\" = \".\"\n\"special\" = \"special\"\n", tr.rules_toml);
    try expectRefusedOwn(root, &paths, &.{.{ .path = "special/.buckconfig", .text = "[buildfile]\nname = BUCK\n" }}, &.{}, "special/.buckconfig:2: a cell's own .buckconfig has a RULES.toml translation only when it holds nothing but the root's [buildfile] name");
    try expectRefusedOwn(root, &paths, &.{.{ .path = "special/.buckconfig", .text = "[buildfile]\nname = TARGETS.fixture\n[project]\nignore = x\n" }}, &.{}, "special/.buckconfig:4: a cell's own .buckconfig has a RULES.toml translation only when it holds nothing but the root's [buildfile] name");
    try expectRefusedOwn(root, &paths, &.{.{ .path = "special/.buckconfig", .text = "[buildfile\n" }}, &.{}, ".buckconfig:1: `[buildfile` is not a section");
    try expectRefusedOwn(root, &.{ ".buckconfig", "other/.buckconfig" }, &.{.{ .path = "other/.buckconfig", .text = "" }}, &.{}, "other/.buckconfig: a .buckconfig below the root that is no cell's own has no RULES.toml translation");
    try expectRefusedOwn(root, &.{ ".buckconfig", "special/deeper/.buckconfig" }, &.{.{ .path = "special/deeper/.buckconfig", .text = "" }}, &.{}, "special/deeper/.buckconfig: a .buckconfig below the root that is no cell's own has no RULES.toml translation");
}

test "the .buckconfig of most data directories: the root cell, and TARGETS.fixture read as BUCK" {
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
    // Buck2 reads the cells by name: `prelude` comes before `root`, so the cell at `.` is `prelude` and `root` is its alias, and the
    // alias `config` of `root` is an alias of `prelude`.
    try t.expectEqualStrings(
        "build_file_name = \"BUCK\"\n\n[cells]\n\"deep\" = \"a/b\"\n\"other\" = \"other\"\n\"prelude\" = \".\"\n\n" ++
            "[cell_aliases]\n\"root\" = \"prelude\"\n\"o\" = \"other\"\n\"config\" = \"prelude\"\n",
        tr.rules_toml,
    );
    try t.expectEqualStrings("BUCK", try tr.rename(a, "TARGETS.v2"));
}

test "of the names of one path, the first in byte order is the cell, whatever the order of the file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const first = try translated(a, "[cells]\nroot = .\nprelude = .\n", &.{".buckconfig"});
    try t.expectEqualStrings("build_file_name = \"BUCK\"\n\n[cells]\n\"prelude\" = \".\"\n\n[cell_aliases]\n\"root\" = \"prelude\"\n", first.rules_toml);
    const later = try translated(a, "[cells]\nzed = z\nroot = .\nalso = z\n", &.{".buckconfig"});
    try t.expectEqualStrings("build_file_name = \"BUCK\"\n\n[cells]\n\"also\" = \"z\"\n\"root\" = \".\"\n\n[cell_aliases]\n\"zed\" = \"also\"\n", later.rules_toml);
}

test "[project] ignore: each comma-separated path, blanks trimmed and empty items skipped, as RULES.toml's ignore" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const tr = try translated(arena.allocator(), "[cells]\nroot = .\n[project]\nignore = ignored, a} ,,b/c\n", &.{".buckconfig"});
    try t.expectEqualStrings("build_file_name = \"BUCK\"\nignore = [\"ignored\", \"a}\", \"b/c\"]\n\n[cells]\n\"root\" = \".\"\n", tr.rules_toml);
    const empty = try translated(arena.allocator(), "[cells]\nroot = .\n[project]\nignore = ,\n", &.{".buckconfig"});
    try t.expectEqualStrings("build_file_name = \"BUCK\"\n\n[cells]\n\"root\" = \".\"\n", empty.rules_toml);
}

test "a bundled external cell is served from Buck2's bundled cell of its name, through an alias too; its prelude.bzl is the globals" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bundled = [_][]const u8{ "nano_prelude/prelude.bzl", "nano_prelude/stub_rules.bzl", "nano/x.bzl", "with_config/.buckconfig", "with_config/x" };
    const text = "[cells]\nroot = .\nnano_prelude = nano_prelude\nlib = lib\n[cell_aliases]\nprelude = nano_prelude\n[external_cells]\nprelude = bundled\nlib = disabled\n";
    const tr = try translatedWith(a, text, &.{".buckconfig"}, &bundled);
    try t.expectEqual(@as(usize, 1), tr.bundled.len);
    try t.expectEqualStrings("nano_prelude", tr.bundled[0].name);
    try t.expectEqualStrings("nano_prelude", tr.bundled[0].path);
    try t.expectEqualStrings(
        "build_file_name = \"BUCK\"\nglobals = \"nano_prelude/prelude.bzl\"\n\n[cells]\n\"lib\" = \"lib\"\n\"nano_prelude\" = \"nano_prelude\"\n\"root\" = \".\"\n\n" ++
            "[cell_aliases]\n\"prelude\" = \"nano_prelude\"\n",
        tr.rules_toml,
    );
    // Of two bundled cells, the prelude's is the one whose prelude.bzl is the globals.
    const two = try translatedWith(a, "[cells]\nroot = .\naaa = aaa\nnano_prelude = nano_prelude\n[cell_aliases]\nprelude = nano_prelude\n[external_cells]\naaa = bundled\nnano_prelude = bundled\n", &.{".buckconfig"}, &(bundled ++ [_][]const u8{"aaa/x.bzl"}));
    try t.expectEqual(@as(usize, 2), two.bundled.len);
    try t.expectStringStartsWith(two.rules_toml, "build_file_name = \"BUCK\"\nglobals = \"nano_prelude/prelude.bzl\"\n");
    // A bundled cell at another path, and one without prelude.bzl: served, and no globals.
    const nano = try translatedWith(a, "[cells]\nroot = .\nnano = some/dir\nprelude = some/dir\n[external_cells]\nnano = bundled\n", &.{ ".buckconfig", "some/dir/prelude.bzl" }, &bundled);
    try t.expectEqualStrings("nano", nano.bundled[0].name);
    try t.expectEqualStrings("some/dir", nano.bundled[0].path);
    try t.expectStringStartsWith(nano.rules_toml, "build_file_name = \"BUCK\"\n\n");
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
    try t.expectEqualStrings("build_file_name = \"BUCK\"\n\n[cells]\n\"a\\\"b\" = \"x\\\\y\"\n\"root\" = \".\"\n\n[cell_aliases]\n\"c\\td\" = \"root\"\n", tr.rules_toml);
}

test "each .buckconfig the translation cannot carry is refused with its line" {
    const cells = "[cells]\nroot = .\n";
    const cases = [_][2][]const u8{
        .{ cells ++ "[buck2]\nx = 1\n", ".buckconfig:4: [buck2] has no RULES.toml translation" },
        .{ cells ++ "lib = lib\n[external_cells]\nlib = git\n", ".buckconfig:5: [external_cells] lib = git has no RULES.toml translation" },
        .{ cells ++ "[external_cells]\nprelude = bundled\n", ".buckconfig:4: [external_cells] prelude is not a cell" },
        .{ cells ++ "[external_cells]\nroot = bundled\n", ".buckconfig:4: [external_cells] root is the root cell, which cannot be external" },
        .{ cells ++ "[project]\nother = x\n", ".buckconfig:4: [project] other has no RULES.toml translation" },
        // `zed`, read after `root`, is the second name of `.` (an alias) when [repositories] gives it again.
        .{ cells ++ "zed = .\n[repositories]\nzed = x\n", ".buckconfig:5: the cell zed is given twice" },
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
    const external = cells ++ "p = p\n[external_cells]\np = bundled\n";
    try expectRefusedWith(external, &.{".buckconfig"}, &.{ "pp/x", "q/p/x" }, ".buckconfig:5: the bundled cell p is not copied in buck2/bundled/");
    try expectRefusedWith(external, &.{".buckconfig"}, &.{ "p/x", "p/.buckconfig" }, ".buckconfig:5: the bundled cell p has a .buckconfig of its own, which has no RULES.toml translation");
    // Only the .buckconfig at the root of the bundled cell is its own.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const nested = try translatedWith(arena.allocator(), external, &.{".buckconfig"}, &.{ "p/x", "p/sub/.buckconfig", "o" });
    try t.expectEqualStrings("p", nested.bundled[0].name);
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
        "[cells]\nroot = .\nn = n\nprelude = n\n[project]\nignore = a, b\n[external_cells]\nn = bundled\n",
        "[cells]\nroot = .\nn = n\n[cell_aliases]\nprelude = n\nq = root\n[external_cells]\nprelude = bundled\n",
    };
    for (texts) |text| {
        var fa = kit.Failing.init();
        defer fa.deinit();
        while (true) {
            const a = fa.allocator();
            var d: tables.Diag = .{ .a = a };
            const tr = buckconfig.translate(a, text, &.{ ".buckconfig", "p/prelude.bzl", "s/X" }, &.{}, &.{ "n/prelude.bzl", "n/a.bzl" }, &d) catch |e| {
                if (e == error.OutOfMemory) continue;
                try t.expectEqualStrings(".buckconfig:4: [nope] has no RULES.toml translation", d.message);
                break;
            };
            _ = tr.rename(a, "s/X") catch continue;
            break;
        }
    }
}
