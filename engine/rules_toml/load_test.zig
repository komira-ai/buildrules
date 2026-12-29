//! `load` on texts written for one rule each: what a valid file loads to, every refusal with its exact message, the config read, the
//! digest of the config keys, and every allocation failing in turn.

const std = @import("std");
const rt = @import("rules_toml.zig");
const t = std.testing;

const Case = struct { src: []const u8, class: rt.Class, message: []const u8 };

/// The outcome of loading `src`: null when it loads, else the refusal (its strings copied out of the arena the load used, which is freed).
/// With `fail_index`, that allocation of the load fails, and every one after it.
fn refusalOf(src: []const u8, fail_index: ?usize) !?rt.Refusal {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = fail_index orelse std.math.maxInt(usize) });
    var refusal: rt.Refusal = .{};
    if (rt.load(failing.allocator(), "RULES.toml", src, &refusal)) |_| {
        return null;
    } else |e| {
        if (e == error.OutOfMemory) return e;
        try t.expectEqual(error.InvalidRules, e);
    }
    return .{
        .class = refusal.class,
        .file = refusal.file,
        .line = refusal.line,
        .key = try t.allocator.dupe(u8, refusal.key),
        .message = try t.allocator.dupe(u8, refusal.message),
    };
}

fn expectRefused(c: Case) !void {
    errdefer std.debug.print("source:\n{s}\n", .{c.src});
    const r = (try refusalOf(c.src, null)) orelse return error.TestUnexpectedSuccess;
    defer t.allocator.free(r.key);
    defer t.allocator.free(r.message);
    try t.expectEqualStrings(c.message, r.message);
    try t.expectEqual(c.class, r.class);
    try t.expectEqualStrings("RULES.toml", r.file);
    // The message starts with the file, the line and the key the refusal holds.
    const head = if (r.key.len == 0)
        try std.fmt.allocPrint(t.allocator, "RULES.toml:{d}: ", .{r.line})
    else
        try std.fmt.allocPrint(t.allocator, "RULES.toml:{d}: {s}: ", .{ r.line, r.key });
    defer t.allocator.free(head);
    try t.expect(std.mem.startsWith(u8, r.message, head));
}

fn expectAll(cases: []const Case) !void {
    for (cases) |c| try expectRefused(c);
}

fn loadOk(a: std.mem.Allocator, src: []const u8) !rt.Rules {
    var refusal: rt.Refusal = .{};
    return rt.load(a, "RULES.toml", src, &refusal) catch |e| {
        std.debug.print("{s}: {s}\nsource:\n{s}\n", .{ @errorName(e), refusal.message, src });
        return e;
    };
}

const not_a_path = "is not a path: a path is relative, has `/` between its parts, and has no empty, `.` or `..` part (the root is `.`)";
const not_a_name = "is not a name: a name holds only letters, digits, `_` and `-`";

const zlib =
    \\[external_cells.zlib]
    \\git = "https://github.com/example/zlib.git"
    \\commit = "0123456789abcdef0123456789abcdef01234567"
    \\sha256 = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
    \\
;

const every_section =
    \\build_file_name = "BUCK"
    \\globals = "rules/globals.bzl"
    \\ignore = ["out", "third_party/big"]
    \\execution_platforms = ["linux-x86_64", "linux-arm64"]
    \\config.inline = { type = "bool", default = true, doc = "One line." }
    \\
    \\[cells]
    \\root = "."
    \\prelude = "prelude"
    \\nested = "prelude/inner"
    \\
++ zlib ++
    \\
    \\[cell_aliases]
    \\z = "zlib"
    \\zz = "z"
    \\p = "prelude"
    \\
    \\[platforms]
    \\linux-x86_64 = "root//platforms:linux-x86_64"
    \\linux-arm64 = "root//platforms:linux-arm64"
    \\
    \\[toolchains]
    \\zig = "root//toolchains:zig"
    \\
    \\[config.opt_level]
    \\type = "string"
    \\default = "2"
    \\doc = "The optimization level."
    \\
    \\[config.jobs]
    \\type = "int"
    \\default = -8
    \\doc = "Jobs."
    \\
    \\[config.strip]
    \\type = "bool"
    \\default = false
    \\doc = "Strip."
    \\
    \\[config.warnings]
    \\type = "list"
    \\default = ["-Wall", "-Wextra"]
    \\doc = "Warnings."
    \\
    \\[[platform_detectors]]
    \\path = "mobile/arm"
    \\platform = "linux-arm64"
    \\
    \\[[platform_detectors]]
    \\path = "."
    \\platform = "linux-x86_64"
    \\
;

test "a file with every section loads into typed values, each with the line of its key" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try loadOk(arena.allocator(), every_section);
    try t.expectEqualStrings("RULES.toml", r.file);
    try t.expectEqual(rt.BuildFileName.BUCK, r.build_file_name);
    try t.expectEqualStrings("rules/globals.bzl", r.globals.?);
    try t.expectEqual(@as(usize, 2), r.ignore.len);
    try t.expectEqualStrings("out", r.ignore[0]);
    try t.expectEqualStrings("third_party/big", r.ignore[1]);
    try t.expectEqual(@as(usize, 2), r.execution_platforms.len);
    try t.expectEqualStrings("linux-arm64", r.execution_platforms[1]);

    try t.expectEqual(@as(usize, 3), r.cells.len);
    try t.expectEqualDeep(rt.Cell{ .name = "root", .path = ".", .line = 8 }, r.cells[0]);
    try t.expectEqualDeep(rt.Cell{ .name = "nested", .path = "prelude/inner", .line = 10 }, r.cells[2]);

    try t.expectEqual(@as(usize, 1), r.external_cells.len);
    try t.expectEqualDeep(rt.ExternalCell{
        .name = "zlib",
        .git = "https://github.com/example/zlib.git",
        .commit = "0123456789abcdef0123456789abcdef01234567",
        .sha256 = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff",
        .line = 11,
        .sha256_line = 14,
    }, r.external_cells[0]);

    try t.expectEqual(@as(usize, 3), r.cell_aliases.len);
    try t.expectEqualDeep(rt.Named{ .name = "z", .target = "zlib", .line = 17 }, r.cell_aliases[0]);
    try t.expectEqualDeep(rt.Named{ .name = "zz", .target = "z", .line = 18 }, r.cell_aliases[1]);

    try t.expectEqual(@as(usize, 2), r.platforms.len);
    try t.expectEqualDeep(rt.Named{ .name = "linux-arm64", .target = "root//platforms:linux-arm64", .line = 23 }, r.platforms[1]);
    try t.expectEqual(@as(usize, 1), r.toolchains.len);
    try t.expectEqualDeep(rt.Named{ .name = "zig", .target = "root//toolchains:zig", .line = 26 }, r.toolchains[0]);

    // Sorted by name, whatever the order of the file.
    try t.expectEqual(@as(usize, 5), r.config.len);
    const names = [_][]const u8{ "inline", "jobs", "opt_level", "strip", "warnings" };
    for (names, r.config) |n, c| try t.expectEqualStrings(n, c.name);
    try t.expectEqualDeep(rt.ConfigKey{ .name = "inline", .type = .bool, .default = .{ .bool = true }, .doc = "One line.", .line = 5 }, r.config[0]);
    try t.expectEqualDeep(rt.ConfigKey{ .name = "jobs", .type = .int, .default = .{ .int = -8 }, .doc = "Jobs.", .line = 33 }, r.config[1]);
    try t.expectEqualDeep(rt.ConfigKey{ .name = "opt_level", .type = .string, .default = .{ .string = "2" }, .doc = "The optimization level.", .line = 28 }, r.config[2]);
    try t.expectEqualDeep(rt.ConfigValue{ .bool = false }, r.config[3].default);
    try t.expectEqual(rt.ConfigType.list, r.config[4].type);
    try t.expectEqual(@as(usize, 2), r.config[4].default.list.len);
    try t.expectEqualStrings("-Wextra", r.config[4].default.list[1]);

    try t.expectEqual(@as(usize, 2), r.platform_detectors.len);
    try t.expectEqualDeep(rt.PlatformDetector{ .path = "mobile/arm", .platform = "linux-arm64", .line = 48 }, r.platform_detectors[0]);
    try t.expectEqualDeep(rt.PlatformDetector{ .path = ".", .platform = "linux-x86_64", .line = 52 }, r.platform_detectors[1]);
}

test "an empty file loads, with RULES as the build file name and every list empty" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try loadOk(arena.allocator(), "# nothing yet\n");
    try t.expectEqual(rt.BuildFileName.RULES, r.build_file_name);
    try t.expect(r.globals == null);
    try t.expectEqual(@as(usize, 0), r.ignore.len + r.execution_platforms.len + r.cells.len + r.external_cells.len + r.cell_aliases.len +
        r.platforms.len + r.toolchains.len + r.config.len + r.platform_detectors.len);
}

test "an inline array of tables is a list of detectors too, each with the line of its brace" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try loadOk(arena.allocator(),
        \\platform_detectors = [
        \\  { path = "a", platform = "p" },
        \\  { path = "b", platform = "p" },
        \\]
        \\[platforms]
        \\p = "root//platforms:p"
        \\
    );
    try t.expectEqualDeep(rt.PlatformDetector{ .path = "b", .platform = "p", .line = 3 }, r.platform_detectors[1]);
}

test "a file that is not TOML is refused with the line and column of the parser's failure" {
    try expectRefused(.{ .src = "[cells]\nroot = \n", .class = .toml_syntax, .message = "RULES.toml:2: expected a value (column 8)" });
}

test "an unknown top-level key is refused and the message lists the keys there are" {
    try expectRefused(.{
        .src = "[cells]\nroot = \".\"\n\n[cell]\nother = \"other\"\n",
        .class = .unknown_key,
        .message = "RULES.toml:4: cell: `cell` is not a key of RULES.toml (the keys: build_file_name, globals, ignore, execution_platforms, cells, external_cells, cell_aliases, platforms, toolchains, config, npm, platform_detectors)",
    });
}

const gone_cases = [_]Case{
    .{
        .src = "[cells]\nroot = \".\"\n[buck2]\nfile_watcher = \"notify\"\n",
        .class = .gone_section,
        .message = "RULES.toml:3: buck2: [buck2] of .buckconfig is gone: it set options of the buck2 program; RULES.toml describes the build, not one program that runs it",
    },
    .{
        .src = "[http]\nmax_redirects = 3\n",
        .class = .gone_section,
        .message = "RULES.toml:1: http: [http] of .buckconfig is gone: it set the HTTP client of buck2; each download of the engine is a pinned file, and the engine needs no settings to get it",
    },
    .{
        .src = "[buck2_re_client]\ntls = true\n",
        .class = .gone_section,
        .message = "RULES.toml:1: buck2_re_client: [buck2_re_client] of .buckconfig is gone: it told buck2 where to send actions; the client that runs a build makes that choice, not the repository",
    },
};

test "the buckconfig sections with no equivalent ([buck2], [http], [buck2_re_client]) are refused with why they are gone" {
    try expectAll(&gone_cases);
}

const moved_cases = [_]Case{
    .{ .src = "[repositories]\nroot = \".\"\n", .class = .moved_section, .message = "RULES.toml:1: repositories: [repositories] of .buckconfig is [cells] in RULES.toml" },
    .{ .src = "[repository_aliases]\nr = \"root\"\n", .class = .moved_section, .message = "RULES.toml:1: repository_aliases: [repository_aliases] of .buckconfig is [cell_aliases] in RULES.toml" },
    .{ .src = "[buildfile]\nname = \"BUCK\"\n", .class = .moved_section, .message = "RULES.toml:1: buildfile: [buildfile] of .buckconfig is build_file_name in RULES.toml" },
    .{ .src = "[project]\nignore = \"out\"\n", .class = .moved_section, .message = "RULES.toml:1: project: [project] of .buckconfig is ignore in RULES.toml" },
};

test "a buckconfig section that a key replaces is refused with the key that replaces it" {
    try expectAll(&moved_cases);
}

const type_cases = [_]Case{
    .{ .src = "build_file_name = 1\n", .class = .wrong_type, .message = "RULES.toml:1: build_file_name: the value is an integer; it must be a string" },
    .{ .src = "build_file_name = 1.5\n", .class = .wrong_type, .message = "RULES.toml:1: build_file_name: the value is a float; it must be a string" },
    .{ .src = "build_file_name = true\n", .class = .wrong_type, .message = "RULES.toml:1: build_file_name: the value is a boolean; it must be a string" },
    .{ .src = "build_file_name = 2027-01-01\n", .class = .wrong_type, .message = "RULES.toml:1: build_file_name: the value is a date-time; it must be a string" },
    .{ .src = "build_file_name = []\n", .class = .wrong_type, .message = "RULES.toml:1: build_file_name: the value is an array; it must be a string" },
    .{ .src = "build_file_name = {}\n", .class = .wrong_type, .message = "RULES.toml:1: build_file_name: the value is a table; it must be a string" },
    .{ .src = "cells = \"root\"\n", .class = .wrong_type, .message = "RULES.toml:1: cells: the value is a string; it must be a table" },
};

test "a value of the wrong TOML type is refused with the type it is and the type it must be" {
    try expectAll(&type_cases);
}

const top_cases = [_]Case{
    .{ .src = "build_file_name = \"BUILD\"\n", .class = .bad_value, .message = "RULES.toml:1: build_file_name: `BUILD` is not a build file name: it is `RULES` (the default) or `BUCK`" },
    .{ .src = "globals = 1\n", .class = .wrong_type, .message = "RULES.toml:1: globals: the value is an integer; it must be a string" },
    .{ .src = "globals = \"/rules/globals.bzl\"\n", .class = .bad_value, .message = "RULES.toml:1: globals: `/rules/globals.bzl` " ++ not_a_path },
    .{ .src = "globals = \"rules/globals.py\"\n", .class = .bad_value, .message = "RULES.toml:1: globals: `rules/globals.py` is not a `.bzl` file" },
    .{ .src = "globals = \"prelude//prelude.py\"\n", .class = .bad_value, .message = "RULES.toml:1: globals: `prelude//prelude.py` is not a `.bzl` file" },
    .{ .src = "globals = \"//prelude.bzl\"\n", .class = .bad_value, .message = "RULES.toml:1: globals: `` " ++ not_a_name },
    .{ .src = "globals = \"a b//prelude.bzl\"\n", .class = .bad_value, .message = "RULES.toml:1: globals: `a b` " ++ not_a_name },
    .{ .src = "globals = \"prelude//..//x.bzl\"\n", .class = .bad_value, .message = "RULES.toml:1: globals: `..//x.bzl` " ++ not_a_path },
    .{ .src = "globals = \"prelude//\"\n", .class = .bad_value, .message = "RULES.toml:1: globals: `` " ++ not_a_path },
    .{ .src = "ignore = \"out\"\n", .class = .wrong_type, .message = "RULES.toml:1: ignore: the value is a string; it must be an array" },
    .{ .src = "ignore = [\"out\", 1]\n", .class = .wrong_type, .message = "RULES.toml:1: ignore[1]: the value is an integer; it must be a string" },
    .{ .src = "ignore = [\"out\", \"a/../b\"]\n", .class = .bad_value, .message = "RULES.toml:1: ignore[1]: `a/../b` " ++ not_a_path },
};

test "build_file_name other than RULES or BUCK, globals that is not a relative .bzl path, and ignore that is not a list of paths are refused" {
    try expectAll(&top_cases);
}

test "BUCK is accepted as the build file name while both systems run side by side" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqual(rt.BuildFileName.BUCK, (try loadOk(arena.allocator(), "build_file_name = \"BUCK\"\n")).build_file_name);
    try t.expectEqual(rt.BuildFileName.RULES, (try loadOk(arena.allocator(), "build_file_name = \"RULES\"\n")).build_file_name);
}

const path_cases = [_]Case{
    .{ .src = "[cells]\nx = \"\"\n", .class = .bad_value, .message = "RULES.toml:2: cells.x: `` " ++ not_a_path },
    .{ .src = "[cells]\nx = \"a//b\"\n", .class = .bad_value, .message = "RULES.toml:2: cells.x: `a//b` " ++ not_a_path },
    .{ .src = "[cells]\nx = \"./a\"\n", .class = .bad_value, .message = "RULES.toml:2: cells.x: `./a` " ++ not_a_path },
    .{ .src = "[cells]\nx = \"a/..\"\n", .class = .bad_value, .message = "RULES.toml:2: cells.x: `a/..` " ++ not_a_path },
    .{ .src = "[cells]\nx = \"a/\"\n", .class = .bad_value, .message = "RULES.toml:2: cells.x: `a/` " ++ not_a_path },
    .{ .src = "[cells]\nx = \"/a\"\n", .class = .bad_value, .message = "RULES.toml:2: cells.x: `/a` " ++ not_a_path },
};

test "a path that is empty, absolute, or has an empty, . or .. part is refused" {
    try expectAll(&path_cases);
}

const cell_cases = [_]Case{
    .{ .src = "[cells]\n\"a b\" = \"x\"\n", .class = .bad_value, .message = "RULES.toml:2: cells.a b: `a b` " ++ not_a_name },
    .{ .src = "[cells]\n\"\" = \"x\"\n", .class = .bad_value, .message = "RULES.toml:2: cells.: `` " ++ not_a_name },
    .{ .src = "[cells]\nroot = 1\n", .class = .wrong_type, .message = "RULES.toml:2: cells.root: the value is an integer; it must be a string" },
};

test "a cell with a name that is not a name, or a path that is not a string, is refused" {
    try expectAll(&cell_cases);
}

test "two cells with one path are refused at the second" {
    try expectRefused(.{
        .src = "[cells]\nroot = \".\"\nlib = \"lib\"\nmain = \".\"\n",
        .class = .duplicate_path,
        .message = "RULES.toml:4: cells.main: the path `.` is the path of the cell `root` too",
    });
}

test "a cell inside the directory of another cell is not two cells with one path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try loadOk(arena.allocator(), "[cells]\nouter = \"x\"\ninner = \"x/y\"\nsibling = \"xy\"\n");
    try t.expectEqual(@as(usize, 3), r.cells.len);
}

const external_cases = [_]Case{
    .{ .src = "external_cells = []\n", .class = .wrong_type, .message = "RULES.toml:1: external_cells: the value is an array; it must be a table" },
    .{
        .src = "[external_cells.\"z lib\"]\ngit = \"g\"\n",
        .class = .bad_value,
        .message = "RULES.toml:1: external_cells.z lib: `z lib` " ++ not_a_name,
    },
    .{ .src = "[cells]\nzlib = \"zlib\"\n" ++ zlib, .class = .duplicate_name, .message = "RULES.toml:3: external_cells.zlib: `zlib` is the name of a cell too" },
    .{ .src = "[external_cells]\nzlib = \"https://github.com/example/zlib.git\"\n", .class = .wrong_type, .message = "RULES.toml:2: external_cells.zlib: the value is a string; it must be a table" },
    .{ .src = zlib ++ "branch = \"main\"\n", .class = .unknown_key, .message = "RULES.toml:5: external_cells.zlib.branch: `branch` is not a key of external_cells.zlib (the keys: git, commit, sha256, subdir)" },
    .{
        .src = "[external_cells.zlib]\ncommit = \"0123456789abcdef0123456789abcdef01234567\"\nsha256 = \"00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff\"\n",
        .class = .missing_key,
        .message = "RULES.toml:1: external_cells.zlib.git: the entry has no `git`",
    },
    .{
        .src = "[external_cells.zlib]\ngit = \"https://github.com/example/zlib.git\"\nsha256 = \"00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff\"\n",
        .class = .missing_key,
        .message = "RULES.toml:1: external_cells.zlib.commit: the entry has no `commit`",
    },
    .{
        .src = "[external_cells.zlib]\ngit = \"https://github.com/example/zlib.git\"\ncommit = \"0123456789abcdef0123456789abcdef01234567\"\n",
        .class = .missing_key,
        .message = "RULES.toml:1: external_cells.zlib.sha256: the entry has no `sha256`",
    },
    .{
        .src = "# One line.\n\nexternal_cells.zlib = { git = \"https://github.com/example/zlib.git\", commit = \"0123456789abcdef0123456789abcdef01234567\" }\n",
        .class = .missing_key,
        .message = "RULES.toml:3: external_cells.zlib.sha256: the entry has no `sha256`",
    },
    .{ .src = replace(zlib, "git = \"https://github.com/example/zlib.git\"", "git = 1"), .class = .wrong_type, .message = "RULES.toml:2: external_cells.zlib.git: the value is an integer; it must be a string" },
    .{ .src = replace(zlib, "git = \"https://github.com/example/zlib.git\"", "git = \"\""), .class = .bad_value, .message = "RULES.toml:2: external_cells.zlib.git: the value is empty" },
    .{ .src = replace(zlib, "commit = \"0123456789abcdef0123456789abcdef01234567\"", "commit = 1"), .class = .wrong_type, .message = "RULES.toml:3: external_cells.zlib.commit: the value is an integer; it must be a string" },
    .{ .src = replace(zlib, "sha256 = \"00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff\"", "sha256 = 1"), .class = .wrong_type, .message = "RULES.toml:4: external_cells.zlib.sha256: the value is an integer; it must be a string" },
};

test "an external cell that is not a table of git, commit and sha256, or that is named as a cell, is refused" {
    try expectAll(&external_cases);
}

const pin_cases = [_]Case{
    .{ .src = replace(zlib, "0123456789abcdef0123456789abcdef01234567", "main"), .class = .bad_value, .message = "RULES.toml:3: external_cells.zlib.commit: `main` is not a commit: a commit is 40 lowercase hexadecimal digits" },
    .{
        .src = replace(zlib, "0123456789abcdef0123456789abcdef01234567", "0123456789ABCDEF0123456789abcdef01234567"),
        .class = .bad_value,
        .message = "RULES.toml:3: external_cells.zlib.commit: `0123456789ABCDEF0123456789abcdef01234567` is not a commit: a commit is 40 lowercase hexadecimal digits",
    },
    .{
        .src = replace(zlib, "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff", "g0112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"),
        .class = .bad_value,
        .message = "RULES.toml:4: external_cells.zlib.sha256: `g0112233445566778899aabbccddeeff00112233445566778899aabbccddeeff` is not a SHA-256: it is 64 lowercase hexadecimal digits",
    },
};

test "an external cell whose commit is not 40 lowercase hex digits, or whose sha256 is not 64, is refused" {
    try expectAll(&pin_cases);
}

const subdir_cases = [_]Case{
    .{ .src = zlib ++ "subdir = 1\n", .class = .wrong_type, .message = "RULES.toml:5: external_cells.zlib.subdir: the value is an integer; it must be a string" },
    .{ .src = zlib ++ "subdir = \"../prelude\"\n", .class = .bad_value, .message = "RULES.toml:5: external_cells.zlib.subdir: `../prelude` " ++ not_a_path },
    .{ .src = zlib ++ "subdir = \"/prelude\"\n", .class = .bad_value, .message = "RULES.toml:5: external_cells.zlib.subdir: `/prelude` " ++ not_a_path },
    .{ .src = zlib ++ "subdir = \"\"\n", .class = .bad_value, .message = "RULES.toml:5: external_cells.zlib.subdir: `` " ++ not_a_path },
};

test "an external cell whose subdir is not a path of the commit is refused" {
    try expectAll(&subdir_cases);
}

test "an external cell's subdir is the directory of the commit that is the cell; none, or `.`, is the root of the commit" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "", "" },
        .{ "subdir = \".\"\n", "" },
        .{ "subdir = \"prelude\"\n", "prelude" },
        .{ "subdir = \"third_party/prelude\"\n", "third_party/prelude" },
    };
    for (cases) |c| {
        const r = try loadOk(a, try std.mem.concat(a, u8, &.{ zlib, c[0] }));
        try t.expectEqualStrings(c[1], r.external_cells[0].subdir);
        try t.expectEqual(@as(u32, 1), r.external_cells[0].line);
        try t.expectEqual(@as(u32, 4), r.external_cells[0].sha256_line);
    }
}

const alias_cases = [_]Case{
    .{ .src = "cell_aliases = 1\n", .class = .wrong_type, .message = "RULES.toml:1: cell_aliases: the value is an integer; it must be a table" },
    .{ .src = "[cells]\nroot = \".\"\n[cell_aliases]\n\"a.b\" = \"root\"\n", .class = .bad_value, .message = "RULES.toml:4: cell_aliases.a.b: `a.b` " ++ not_a_name },
    .{ .src = "[cells]\nroot = \".\"\n[cell_aliases]\nroot = \"root\"\n", .class = .duplicate_name, .message = "RULES.toml:4: cell_aliases.root: `root` is the name of a cell too" },
    .{ .src = zlib ++ "[cell_aliases]\nzlib = \"z\"\n", .class = .duplicate_name, .message = "RULES.toml:6: cell_aliases.zlib: `zlib` is the name of a cell too" },
    .{ .src = "[cells]\nroot = \".\"\n[cell_aliases]\nr = 1\n", .class = .wrong_type, .message = "RULES.toml:4: cell_aliases.r: the value is an integer; it must be a string" },
    .{ .src = "[cells]\nroot = \".\"\n[cell_aliases]\nr = \"root\"\nn = \"nowhere\"\n", .class = .unknown_name, .message = "RULES.toml:5: cell_aliases.n: `nowhere` is not a cell, an external cell or an alias" },
};

test "a cell alias named as a cell, or of a name that is no cell, external cell or alias, is refused" {
    try expectAll(&alias_cases);
}

const cycle_cases = [_]Case{
    .{ .src = "[cell_aliases]\na = \"b\"\nb = \"a\"\n", .class = .alias_cycle, .message = "RULES.toml:2: cell_aliases.a: the aliases make a cycle: a -> b -> a" },
    .{ .src = "[cell_aliases]\na = \"a\"\n", .class = .alias_cycle, .message = "RULES.toml:2: cell_aliases.a: the aliases make a cycle: a -> a" },
    // `a` leads into the cycle and is not on it: the cycle is named from `b`, the first alias on it.
    .{ .src = "[cell_aliases]\na = \"b\"\nb = \"c\"\nc = \"b\"\n", .class = .alias_cycle, .message = "RULES.toml:3: cell_aliases.b: the aliases make a cycle: b -> c -> b" },
};

test "cell aliases that make a cycle are refused with the cycle" {
    try expectAll(&cycle_cases);
}

const platform_cases = [_]Case{
    .{ .src = "platforms = [\"linux\"]\n", .class = .wrong_type, .message = "RULES.toml:1: platforms: the value is an array; it must be a table" },
    .{ .src = "[platforms]\n\"linux/x86\" = \"root//p:x\"\n", .class = .bad_value, .message = "RULES.toml:2: platforms.linux/x86: `linux/x86` " ++ not_a_name },
    .{ .src = "[platforms]\nlinux = 1\n", .class = .wrong_type, .message = "RULES.toml:2: platforms.linux: the value is an integer; it must be a string" },
    .{ .src = "[platforms]\nlinux = \"\"\n", .class = .bad_value, .message = "RULES.toml:2: platforms.linux: the value is empty" },
    .{ .src = "[toolchains]\nzig = \"\"\n", .class = .bad_value, .message = "RULES.toml:2: toolchains.zig: the value is empty" },
    .{ .src = "execution_platforms = \"linux\"\n", .class = .wrong_type, .message = "RULES.toml:1: execution_platforms: the value is a string; it must be an array" },
    .{ .src = "execution_platforms = [1]\n", .class = .wrong_type, .message = "RULES.toml:1: execution_platforms[0]: the value is an integer; it must be a string" },
    .{ .src = "execution_platforms = [\"linux\"]\n", .class = .unknown_name, .message = "RULES.toml:1: execution_platforms[0]: `linux` is not a platform of [platforms]" },
    .{
        .src = "execution_platforms = [\"linux\", \"linux\"]\n[platforms]\nlinux = \"root//p:linux\"\n",
        .class = .duplicate_name,
        .message = "RULES.toml:1: execution_platforms[1]: `linux` is in the list two times",
    },
};

test "platforms and toolchains that are not names with targets, and execution platforms not in [platforms] or listed twice, are refused" {
    try expectAll(&platform_cases);
}

const jobs =
    \\[config.jobs]
    \\type = "int"
    \\default = 8
    \\doc = "Jobs."
    \\
;

const config_cases = [_]Case{
    .{ .src = "config = 1\n", .class = .wrong_type, .message = "RULES.toml:1: config: the value is an integer; it must be a table" },
    .{ .src = replace(jobs, "jobs", "\"jo bs\""), .class = .bad_value, .message = "RULES.toml:1: config.jo bs: `jo bs` " ++ not_a_name },
    .{ .src = "[config]\njobs = 8\n", .class = .wrong_type, .message = "RULES.toml:2: config.jobs: the value is an integer; it must be a table" },
    .{ .src = jobs ++ "value = 9\n", .class = .unknown_key, .message = "RULES.toml:5: config.jobs.value: `value` is not a key of config.jobs (the keys: type, default, doc)" },
    .{ .src = replace(jobs, "type = \"int\"", ""), .class = .missing_key, .message = "RULES.toml:1: config.jobs.type: the entry has no `type`" },
    .{ .src = replace(jobs, "default = 8", ""), .class = .missing_key, .message = "RULES.toml:1: config.jobs.default: the entry has no `default`" },
    .{ .src = replace(jobs, "doc = \"Jobs.\"", ""), .class = .missing_key, .message = "RULES.toml:1: config.jobs.doc: the entry has no `doc`" },
    .{ .src = replace(jobs, "type = \"int\"", "type = 1"), .class = .wrong_type, .message = "RULES.toml:2: config.jobs.type: the value is an integer; it must be a string" },
    .{ .src = replace(jobs, "type = \"int\"", "type = \"float\""), .class = .bad_value, .message = "RULES.toml:2: config.jobs.type: `float` is not a config type: it is `string`, `int`, `bool` or `list`" },
    .{ .src = replace(jobs, "doc = \"Jobs.\"", "doc = \"\""), .class = .bad_value, .message = "RULES.toml:4: config.jobs.doc: the value is empty" },
};

test "a config key that is not a table of type, default and doc, or whose type is not one of the four, is refused" {
    try expectAll(&config_cases);
}

const mismatch_cases = [_]Case{
    .{ .src = replace(jobs, "type = \"int\"", "type = \"string\""), .class = .config_type_mismatch, .message = "RULES.toml:3: config.jobs.default: the value is an integer, and the declared type is `string`" },
    .{ .src = replace(jobs, "default = 8", "default = \"8\""), .class = .config_type_mismatch, .message = "RULES.toml:3: config.jobs.default: the value is a string, and the declared type is `int`" },
    .{ .src = replace(jobs, "default = 8", "default = 8.0"), .class = .config_type_mismatch, .message = "RULES.toml:3: config.jobs.default: the value is a float, and the declared type is `int`" },
    .{ .src = replace(jobs, "type = \"int\"", "type = \"bool\""), .class = .config_type_mismatch, .message = "RULES.toml:3: config.jobs.default: the value is an integer, and the declared type is `bool`" },
    .{ .src = replace(jobs, "type = \"int\"", "type = \"list\""), .class = .config_type_mismatch, .message = "RULES.toml:3: config.jobs.default: the value is an integer, and the declared type is `list`" },
    .{
        .src = replace(replace(jobs, "type = \"int\"", "type = \"list\""), "default = 8", "default = [\"-j\", 8]"),
        .class = .config_type_mismatch,
        .message = "RULES.toml:3: config.jobs.default[1]: the value is an integer, and the declared type is `list`",
    },
};

test "a config default outside its declared type is refused with the type it is" {
    try expectAll(&mismatch_cases);
}

const platforms_head = "[platforms]\nlinux = \"root//platforms:linux\"\n";

const detector_cases = [_]Case{
    .{ .src = "platform_detectors = 1\n", .class = .wrong_type, .message = "RULES.toml:1: platform_detectors: the value is an integer; it must be an array" },
    .{ .src = "platform_detectors = [\"linux\"]\n", .class = .wrong_type, .message = "RULES.toml:1: platform_detectors[0]: the value is a string; it must be a table" },
    .{
        .src = platforms_head ++ "[[platform_detectors]]\npath = \".\"\nplatform = \"linux\"\nos = \"linux\"\n",
        .class = .unknown_key,
        .message = "RULES.toml:6: platform_detectors[0].os: `os` is not a key of platform_detectors[0] (the keys: path, platform)",
    },
    .{ .src = platforms_head ++ "[[platform_detectors]]\nplatform = \"linux\"\n", .class = .missing_key, .message = "RULES.toml:3: platform_detectors[0].path: the entry has no `path`" },
    .{ .src = platforms_head ++ "[[platform_detectors]]\npath = \".\"\n", .class = .missing_key, .message = "RULES.toml:3: platform_detectors[0].platform: the entry has no `platform`" },
    .{ .src = platforms_head ++ "[[platform_detectors]]\npath = \".\"\nplatform = 1\n", .class = .wrong_type, .message = "RULES.toml:5: platform_detectors[0].platform: the value is an integer; it must be a string" },
    .{ .src = platforms_head ++ "[[platform_detectors]]\npath = 1\nplatform = \"linux\"\n", .class = .wrong_type, .message = "RULES.toml:4: platform_detectors[0].path: the value is an integer; it must be a string" },
    .{ .src = platforms_head ++ "[[platform_detectors]]\npath = \"/abs\"\nplatform = \"linux\"\n", .class = .bad_value, .message = "RULES.toml:4: platform_detectors[0].path: `/abs` " ++ not_a_path },
};

test "a platform detector that is not a table of a path and a platform is refused" {
    try expectAll(&detector_cases);
}

test "a platform detector naming a platform not in [platforms] is refused" {
    try expectRefused(.{
        .src = platforms_head ++ "[[platform_detectors]]\npath = \"mobile\"\nplatform = \"linux\"\n[[platform_detectors]]\npath = \".\"\nplatform = \"macos\"\n",
        .class = .unknown_name,
        .message = "RULES.toml:8: platform_detectors[1].platform: `macos` is not a platform of [platforms]",
    });
}

test "a declared config key reads as its default, and an undeclared one is refused with the file and line of the read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try loadOk(a, jobs);
    var refusal: rt.Refusal = .{};
    try t.expectEqualDeep(rt.ConfigValue{ .int = 8 }, try r.readConfig(a, "jobs", .{ .file = "cxx/RULES", .line = 12 }, &refusal));
    try t.expectError(error.InvalidRules, r.readConfig(a, "job", .{ .file = "cxx/RULES", .line = 12 }, &refusal));
    try t.expectEqualStrings("cxx/RULES:12: job: the key is read, but RULES.toml does not declare it in [config]", refusal.message);
    try t.expectEqual(rt.Class.undeclared_config_key, refusal.class);
    try t.expectEqualStrings("cxx/RULES", refusal.file);
    try t.expectEqual(@as(u32, 12), refusal.line);
    try t.expectEqualStrings("job", refusal.key);

    // The read's message is allocated too: each allocation of it failing in turn gives `error.OutOfMemory`, never a wrong answer.
    var i: usize = 0;
    while (true) : (i += 1) {
        var failing = std.testing.FailingAllocator.init(a, .{ .fail_index = i });
        if (r.readConfig(failing.allocator(), "job", .{ .file = "cxx/RULES", .line = 12 }, &refusal)) |_| {
            return error.TestUnexpectedSuccess;
        } else |e| if (e == error.InvalidRules) break else try t.expectEqual(error.OutOfMemory, e);
    }
    try t.expect(i > 0);
}

fn digestOf(src: []const u8) ![32]u8 {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const r = try loadOk(arena.allocator(), src);
    return rt.configKeysDigest(&r);
}

const two_keys =
    \\[config.jobs]
    \\type = "int"
    \\default = 8
    \\doc = "Jobs."
    \\
    \\[config.flags]
    \\type = "list"
    \\default = ["-O2"]
    \\doc = "Flags."
    \\
;

test "configKeysDigest: reordering the keys does not change it, and changing a default, a type or a name does" {
    const base = try digestOf(two_keys);
    const reordered = try digestOf(
        \\config.flags = { doc = "Flags.", default = ["-O2"], type = "list" }
        \\[config.jobs]
        \\default = 8
        \\doc = "Jobs."
        \\type = "int"
        \\
    );
    try t.expectEqualSlices(u8, &base, &reordered);

    // A `doc` is not part of the digest.
    try t.expectEqualSlices(u8, &base, &try digestOf(replace(two_keys, "Jobs.", "How many jobs.")));

    const changed = [_][]const u8{
        replace(two_keys, "default = 8", "default = 9"),
        replace(two_keys, "[\"-O2\"]", "[\"-O3\"]"),
        replace(two_keys, "[\"-O2\"]", "[\"-O2\", \"-g\"]"),
        replace(two_keys, "[\"-O2\"]", "[\"-O\", \"2\"]"),
        replace(two_keys, "[config.jobs]", "[config.jobz]"),
        replace(replace(two_keys, "type = \"int\"", "type = \"string\""), "default = 8", "default = \"8\""),
        jobs,
    };
    for (changed) |src| {
        errdefer std.debug.print("source:\n{s}\n", .{src});
        try t.expect(!std.mem.eql(u8, &base, &try digestOf(src)));
    }
}

test "configKeysDigest is SHA-256 over the encoding docs/rules-toml.md gives" {
    const src =
        \\[config.s]
        \\type = "string"
        \\default = "ab"
        \\doc = "S."
        \\[config.i]
        \\type = "int"
        \\default = -2
        \\doc = "I."
        \\[config.t]
        \\type = "bool"
        \\default = true
        \\doc = "T."
        \\[config.f]
        \\type = "bool"
        \\default = false
        \\doc = "F."
        \\[config.l]
        \\type = "list"
        \\default = ["x", ""]
        \\doc = "L."
        \\
    ;
    // In byte order of the names: f, i, l, s, t.
    const bytes = "rules-config-keys-1\x00" ++
        "f\x00bool\x00\x00" ++
        "i\x00int\x00\xfe\xff\xff\xff\xff\xff\xff\xff" ++
        "l\x00list\x00\x02\x00\x00\x00\x00\x00\x00\x00" ++ "\x01\x00\x00\x00\x00\x00\x00\x00x" ++ "\x00\x00\x00\x00\x00\x00\x00\x00" ++
        "s\x00string\x00\x02\x00\x00\x00\x00\x00\x00\x00ab" ++
        "t\x00bool\x00\x01";
    var want: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &want, .{});
    try t.expectEqualSlices(u8, &want, &try digestOf(src));

    var empty: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash("rules-config-keys-1\x00", &empty, .{});
    try t.expectEqualSlices(u8, &empty, &try digestOf(""));
}

test "[npm] absent, or empty, gives the default registry and max_download_bytes (256 MiB)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_][]const u8{ "", "[cells]\nroot = \".\"\n", "[npm]\n" }) |src| {
        const r = try loadOk(arena.allocator(), src);
        try t.expectEqualStrings("https://registry.npmjs.org", r.npm.registry);
        try t.expectEqual(@as(u64, 268435456), r.npm.max_download_bytes);
    }
}

test "[npm] gives each key set, and the default of the key not set" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const both = try loadOk(a, "[npm]\nregistry = \"https://npm.mirror.example:8443/repository/npm\"\nmax_download_bytes = 1\n");
    try t.expectEqualDeep(rt.Npm{ .registry = "https://npm.mirror.example:8443/repository/npm", .max_download_bytes = 1 }, both.npm);
    const registry = try loadOk(a, "npm = { registry = \"https://npm.mirror.example\" }\n");
    try t.expectEqualDeep(rt.Npm{ .registry = "https://npm.mirror.example", .max_download_bytes = 256 << 20 }, registry.npm);
    // The largest a TOML integer can be.
    const cap = try loadOk(a, "[npm]\nmax_download_bytes = 9223372036854775807\n");
    try t.expectEqualDeep(rt.Npm{ .max_download_bytes = std.math.maxInt(i64) }, cap.npm);
}

const not_https = "is not an https URL: one is `https://`, a host and its port if any, and a path if any, with no user, query or fragment, in visible ASCII";

const npm_cases = [_]Case{
    .{ .src = "npm = \"https://registry.npmjs.org\"\n", .class = .wrong_type, .message = "RULES.toml:1: npm: the value is a string; it must be a table" },
    .{ .src = "[npm]\nregistry = \"https://registry.npmjs.org\"\nmirror = \"x\"\n", .class = .unknown_key, .message = "RULES.toml:3: npm.mirror: `mirror` is not a key of npm (the keys: registry, max_download_bytes)" },
    .{ .src = "[npm]\nregistry = 1\n", .class = .wrong_type, .message = "RULES.toml:2: npm.registry: the value is an integer; it must be a string" },
    .{ .src = "[npm]\nregistry = \"\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `` " ++ not_https },
    .{ .src = "[npm]\nregistry = \"http://registry.npmjs.org\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `http://registry.npmjs.org` " ++ not_https },
    .{ .src = "[npm]\nregistry = \"HTTPS://registry.npmjs.org\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `HTTPS://registry.npmjs.org` " ++ not_https },
    .{ .src = "[npm]\nregistry = \"registry.npmjs.org\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `registry.npmjs.org` " ++ not_https },
    .{ .src = "[npm]\nregistry = \"https://\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `https://` " ++ not_https },
    .{ .src = "[npm]\nregistry = \"https:///npm\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `https:///npm` " ++ not_https },
    .{ .src = "[npm]\nregistry = \"https://host:port\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `https://host:port` " ++ not_https },
    .{ .src = "[npm]\nregistry = \"https://me@registry.example\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `https://me@registry.example` " ++ not_https },
    .{ .src = "[npm]\nregistry = \"https://registry.example?a=1\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `https://registry.example?a=1` " ++ not_https },
    .{ .src = "[npm]\nregistry = \"https://registry.example#top\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `https://registry.example#top` " ++ not_https },
    .{ .src = "[npm]\nregistry = \"https://registry.example/a b\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `https://registry.example/a b` " ++ not_https },
    .{ .src = "[npm]\nregistry = \"https://registry.example/\\u007f\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `https://registry.example/\x7f` " ++ not_https },
    .{ .src = "[npm]\nregistry = \"https://registry.example/\"\n", .class = .bad_value, .message = "RULES.toml:2: npm.registry: `https://registry.example/` ends with `/`: write it without, as each package's path is joined to it with a `/`" },
    .{ .src = "[npm]\nmax_download_bytes = \"256MiB\"\n", .class = .wrong_type, .message = "RULES.toml:2: npm.max_download_bytes: the value is a string; it must be an integer" },
    .{ .src = "[npm]\nmax_download_bytes = 0\n", .class = .bad_value, .message = "RULES.toml:2: npm.max_download_bytes: `0` is not a number of bytes a download may have: it is 1 or more" },
    .{ .src = "[npm]\nmax_download_bytes = -1\n", .class = .bad_value, .message = "RULES.toml:2: npm.max_download_bytes: `-1` is not a number of bytes a download may have: it is 1 or more" },
};

test "[npm]: a key that is not registry or max_download_bytes, a registry that is not an https URL or ends with /, and a cap below 1 are refused" {
    try expectAll(&npm_cases);
}

const all_cases = gone_cases ++ moved_cases ++ type_cases ++ top_cases ++ path_cases ++ cell_cases ++ external_cases ++ pin_cases ++ subdir_cases ++
    alias_cases ++ cycle_cases ++ platform_cases ++ config_cases ++ mismatch_cases ++ detector_cases ++
    npm_cases;

test "each allocation failing in turn gives error.OutOfMemory, and then the same result as with no failure" {
    var sources: [all_cases.len + 2][]const u8 = undefined;
    for (all_cases, 0..) |c, i| sources[i] = c.src;
    sources[all_cases.len] = every_section;
    sources[all_cases.len + 1] = "[cells]\nroot = \n";
    for (sources) |src| {
        errdefer std.debug.print("source:\n{s}\n", .{src});
        const want = try refusalOf(src, null);
        defer if (want) |w| {
            t.allocator.free(w.key);
            t.allocator.free(w.message);
        };
        var i: usize = 0;
        while (true) : (i += 1) {
            const got = refusalOf(src, i) catch |e| {
                try t.expectEqual(error.OutOfMemory, e);
                continue;
            };
            defer if (got) |g| {
                t.allocator.free(g.key);
                t.allocator.free(g.message);
            };
            try t.expectEqual(want == null, got == null);
            if (want) |w| try t.expectEqualStrings(w.message, got.?.message);
            break;
        }
        try t.expect(i > 0);
    }
}

/// `s` with its one `old` replaced by `new`, at compile time.
fn replace(comptime s: []const u8, comptime old: []const u8, comptime new: []const u8) []const u8 {
    return comptime blk: {
        @setEvalBranchQuota(100_000);
        const at = std.mem.indexOf(u8, s, old) orelse @compileError("not in the text: " ++ old);
        break :blk s[0..at] ++ new ++ s[at + old.len ..];
    };
}

test "globals is a path of the repository, or cell//path for a file of a cell, as Buck2's prelude import" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("rules/globals.bzl", (try loadOk(a, "globals = \"rules/globals.bzl\"\n")).globals.?);
    try t.expectEqualStrings("prelude//prelude.bzl", (try loadOk(a, "globals = \"prelude//prelude.bzl\"\n")).globals.?);
    try t.expectEqualStrings("my-cell//a/b.bzl", (try loadOk(a, "globals = \"my-cell//a/b.bzl\"\n")).globals.?);
}
