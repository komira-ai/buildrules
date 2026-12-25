//! The check that no rule hard-codes an x86-64 level outside rules/isa.bzl (`//ci:x86_64_level_only_in_isa_bzl`). rules/isa.bzl holds the one table of
//! levels and the one constant a platform with no level compiles for (`DEFAULT_X86_64_LEVEL`); a rule that wrote its own `-mcpu=x86_64_v3` or
//! `target_cpu = "x86-64"` would stay behind when the constant is raised. Read from the path and text of every package's file (the `scrub_files` of each, as
//! the no-shell lint reads them), a file of the rules is
//!
//!   - a `.bzl`, `.bxl` or `BUCK` file under rules/, toolchains/ or platforms/, but rules/isa.bzl and the files of a `tests/` directory (a test writes
//!     the values it expects);
//!
//! and a line of one is red (a line whose first character other than a space is `#` is a comment, and is not read) when it holds
//!
//!   - a CPU flag naming an x86 CPU: `mcpu`, `target-cpu` or `target_cpu`, then `=`, `:` or `,` (a quote and spaces around it allowed), then `x86`:
//!     zig's `-mcpu=x86_64`, rustc's `target-cpu=x86-64-v3`, Mojo's `"--target-cpu", "x86-64"`, a `target_cpu = "x86-64"` default;
//!   - a level of `ISA_LEVELS` as a string: `"x86-64-vN"` or `'x86-64-vN'`.
//!
//! A rule names a level through rules/isa.bzl instead: `ISA_LEVELS`, `DEFAULT_X86_64_LEVEL`, `ZIG_X86_64_BASELINE`, and the selects there.
const std = @import("std");

/// The file of the table, the one place a level is written.
pub const table = "rules/isa.bzl";

const roots = [_][]const u8{ "rules/", "toolchains/", "platforms/" };
const flag_keys = [_][]const u8{ "mcpu", "target-cpu", "target_cpu" };

fn baseName(path: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| path[i + 1 ..] else path;
}

/// Whether the file at `path` (from the repository root) is a file of the rules the check reads.
pub fn isRuleFile(path: []const u8) bool {
    const under = for (roots) |r| {
        if (std.mem.startsWith(u8, path, r)) break true;
    } else false;
    if (!under or std.mem.eql(u8, path, table) or std.mem.indexOf(u8, path, "/tests/") != null) return false;
    const base = baseName(path);
    return std.mem.eql(u8, base, "BUCK") or std.mem.endsWith(u8, base, ".bzl") or std.mem.endsWith(u8, base, ".bxl");
}

fn isQuote(c: u8) bool {
    return c == '"' or c == '\'';
}

fn skipSpaces(line: []const u8, from: usize) usize {
    var j = from;
    while (j < line.len and line[j] == ' ') j += 1;
    return j;
}

/// Whether `line` gives a CPU flag an x86 value (the first rule of the file comment).
pub fn hasCpuFlag(line: []const u8) bool {
    for (flag_keys) |key| {
        var from: usize = 0;
        while (std.mem.indexOfPos(u8, line, from, key)) |i| {
            from = i + 1;
            var j = i + key.len;
            if (j < line.len and isQuote(line[j])) j += 1;
            j = skipSpaces(line, j);
            if (j >= line.len or std.mem.indexOfScalar(u8, "=:,", line[j]) == null) continue;
            j = skipSpaces(line, j + 1);
            if (j < line.len and isQuote(line[j])) j += 1;
            if (std.mem.startsWith(u8, line[j..], "x86")) return true;
        }
    }
    return false;
}

/// Whether `line` holds a quoted level of `ISA_LEVELS`, `"x86-64-vN"` (the second rule of the file comment).
pub fn hasLevelName(line: []const u8) bool {
    const stem = "x86-64-v";
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, line, from, stem)) |i| {
        from = i + 1;
        const end = i + stem.len;
        if (i == 0 or !isQuote(line[i - 1]) or end + 1 >= line.len) continue;
        if (std.ascii.isDigit(line[end]) and line[end + 1] == line[i - 1]) return true;
    }
    return false;
}

/// A file the check is given: its path from the repository root, and its text.
pub const Entry = struct { path: []const u8, text: []const u8 };

pub const Report = struct {
    /// The files of the rules that were read.
    read: usize,
    errors: std.ArrayList([]const u8),
};

/// Reads every file of the rules among `entries` and reports each red line as `path:line: what: the line`.
pub fn run(a: std.mem.Allocator, entries: []const Entry) !Report {
    var rep = Report{ .read = 0, .errors = std.ArrayList([]const u8).init(a) };
    for (entries) |e| {
        if (!isRuleFile(e.path)) continue;
        rep.read += 1;
        var lines = std.mem.splitScalar(u8, e.text, '\n');
        var n: usize = 0;
        while (lines.next()) |line| {
            n += 1;
            const code = std.mem.trim(u8, line, " \t\r");
            if (code.len == 0 or code[0] == '#') continue;
            const what: ?[]const u8 = if (hasCpuFlag(code)) "a CPU flag naming an x86-64 CPU" else if (hasLevelName(code)) "an x86-64 level written out" else null;
            if (what) |w| try rep.errors.append(try std.fmt.allocPrint(a, "{s}:{d}: {s}: {s}", .{ e.path, n, w, code }));
        }
    }
    return rep;
}

pub const usage = "usage: isa_literal <out> [--require <path>]... (<path> <file>)...";

/// What the command line comes to: the report's text, the file it is written to (null when the command line was refused) and the exit code (0 green,
/// 1 red, 2 a refused command line).
pub const Outcome = struct { code: u8, out: ?[]const u8, text: []const u8 };

/// How the driver reads a file the command line names.
pub const ReadFn = *const fn (std.mem.Allocator, []const u8) anyerror![]const u8;

/// The check run on a command line `isa_literal <out> [--require <path>]... (<path> <file>)...`: each `<path>` (from the repository root) is read from
/// `<file>`. `--require` names a path that must be among them, so a rule whose packages came up empty is red, and no file of the rules read is red too.
pub fn cli(a: std.mem.Allocator, args: []const []const u8, read: ReadFn) !Outcome {
    if (args.len < 1) return .{ .code = 2, .out = null, .text = "isa_literal: " ++ usage ++ "\n" };
    var required = std.ArrayList([]const u8).init(a);
    var entries = std.ArrayList(Entry).init(a);
    var k: usize = 1;
    while (k < args.len) : (k += 2) {
        if (k + 1 >= args.len) return .{ .code = 2, .out = null, .text = "isa_literal: the arguments after <out> are pairs: " ++ usage ++ "\n" };
        if (std.mem.eql(u8, args[k], "--require")) {
            try required.append(args[k + 1]);
            continue;
        }
        const text = read(a, args[k + 1]) catch |e| return .{ .code = 2, .out = null, .text = try std.fmt.allocPrint(a, "isa_literal: cannot read {s} ({s}): {s}\n", .{ args[k], args[k + 1], @errorName(e) }) };
        try entries.append(.{ .path = args[k], .text = text });
    }
    for (required.items) |r| {
        const found = for (entries.items) |e| {
            if (std.mem.eql(u8, e.path, r)) break true;
        } else false;
        if (!found) return .{ .code = 2, .out = null, .text = try std.fmt.allocPrint(a, "isa_literal: the required file {s} is not among the inputs: a package is missing its scrub_files\n", .{r}) };
    }
    const rep = try run(a, entries.items);
    var text = std.ArrayList(u8).init(a);
    try text.writer().print("isa_literal: {d} files of the rules read, {d} red\n", .{ rep.read, rep.errors.items.len });
    for (rep.errors.items) |e| try text.writer().print("RED: {s} (name the level through " ++ table ++ ")\n", .{e});
    if (rep.read == 0) try text.writer().print("RED: no file of the rules was read\n", .{});
    return .{ .code = if (rep.errors.items.len == 0 and rep.read > 0) 0 else 1, .out = args[0], .text = text.items };
}

// ---- tests ---------------------------------------------------------------------------------------------------------------------------------

const t = std.testing;

test "the files of the rules: .bzl, .bxl and BUCK under rules/, toolchains/ and platforms/, but the table and a tests/ directory" {
    for ([_][]const u8{ "rules/cxx/toolchain.bzl", "rules/rust/BUCK", "rules/x.bxl", "toolchains/BUCK", "platforms/BUCK", "platforms/exec/BUCK" }) |p| try t.expect(isRuleFile(p));
    for ([_][]const u8{ "rules/isa.bzl", "rules/mojo/tests/BUCK", "rules/mojo/tests/target_cpu.bzl", "ci/BUCK", "ci/mojo_target_cpu.bzl", "examples/isa/BUCK", "rules/zig/zig_launch.zig", "rules/README.md", "rules/BUCK.v2", "toolchains", "BUCK" }) |p| try t.expect(!isRuleFile(p));
}

test "a CPU flag naming an x86 CPU, in each spelling, is red" {
    for ([_][]const u8{
        "\"DEFAULT\": isa_select(lambda l: [\"-mcpu=x86_64\"], [\"-mcpu=x86_64\"]),",
        "cmd.add(\"-mcpu=x86_64_v3\")",
        "f += [\"-C\", \"target-cpu=x86-64-v3\"]",
        "return [\"--target-cpu\", \"x86-64\"]",
        "target_cpu = \"x86-64\",",
        "\"target_cpu\": \"x86-64-v4\",",
        "-mcpu = 'x86_64'",
        "a = 1; mcpu=x86_64",
    }) |line| try t.expect(hasCpuFlag(line));
}

test "a flag naming another CPU, a CPU key that is not a flag, and a flag read from the table are not red" {
    for ([_][]const u8{
        "\"macos_aarch64\": [\"-mcpu=generic\"],",
        "cpu = \"x86_64\" if info.arch.is_x86_64 else \"other\"",
        "x86_64_cpu = zig_x86_64_cpu()",
        "kwargs[\"x86_64_cpu\"] = zig_x86_64_cpu()",
        "target_cpu = zig_cpu()",
        "\"DEFAULT\": isa_select(lambda l: [ZIG_X86_64_BASELINE], [ZIG_X86_64_BASELINE]),",
        "check_target_cpu(who, kind, build_args)",
        "mcpu",
        "target_cpu =",
        "target_cpu = \"",
        "\"-mcpu=\" + cpu",
    }) |line| try t.expect(!hasCpuFlag(line));
}

test "a quoted level is red, in either quote; a level in prose, an id, a property or a broken quote is not" {
    try t.expect(hasLevelName("ISA_LEVELS[\"x86-64-v3\"][\"rustc\"]"));
    try t.expect(hasLevelName("level = 'x86-64-v4'"));
    try t.expect(hasLevelName("a, \"x86-64-v1\""));
    for ([_][]const u8{ "the level x86-64-v3 (AVX2)", "`x86-64-v3`", "\"x86_64_v3\"", "DEFAULT = \"x86-64\",", "\"x86-64-v3'", "\"x86-64-vN\"", "\"x86-64-v", "\"x86-64-v3", "x86-64-v3\"" }) |line| try t.expect(!hasLevelName(line));
}

fn expectRun(entries: []const Entry, read: usize, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const rep = try run(arena.allocator(), entries);
    try t.expectEqual(read, rep.read);
    try t.expectEqualDeep(want, @as([]const []const u8, rep.errors.items));
}

test "the lines the rules hard-coded before the constant are red, each with its file and line; a comment is not read" {
    try expectRun(&.{
        .{ .path = "rules/cxx/toolchain.bzl", .text = "def cxx_toolchains(\n        # zig's -mcpu=x86_64 is the baseline\n        target_cpu = \"x86-64\",\n" },
        .{ .path = "rules/native/defs.bzl", .text = "x = 1\n\n    \"DEFAULT\": [\"-mcpu=x86_64\"],\r\n" },
        .{ .path = "rules/rust/rust.bzl", .text = "    lvl = \"x86-64-v4\"\n" },
    }, 3, &.{
        "rules/cxx/toolchain.bzl:3: a CPU flag naming an x86-64 CPU: target_cpu = \"x86-64\",",
        "rules/native/defs.bzl:3: a CPU flag naming an x86-64 CPU: \"DEFAULT\": [\"-mcpu=x86_64\"],",
        "rules/rust/rust.bzl:1: an x86-64 level written out: lvl = \"x86-64-v4\"",
    });
}

test "the table, a test, and a file outside the rules may write a level; a rule that reads the table is green" {
    try expectRun(&.{
        .{ .path = "rules/isa.bzl", .text = "DEFAULT_X86_64_LEVEL = \"x86-64-v3\"\n" },
        .{ .path = "rules/mojo/tests/BUCK", .text = "args = [\"--target-cpu\", \"x86-64-v3\"]\n" },
        .{ .path = "ci/mojo_target_cpu.bzl", .text = "_X86_64_V3 = [\"--target-cpu\", \"x86-64-v3\"]\n" },
        .{ .path = "rules/mojo/target_cpu.bzl", .text = "load(\"//rules:isa.bzl\", \"ISA_LEVELS\")\nreturn isa_select(lambda l: list(ISA_LEVELS[l][\"mojo\"]), d)\n" },
    }, 1, &.{});
}

fn fakeRead(a: std.mem.Allocator, file: []const u8) anyerror![]const u8 {
    if (std.mem.eql(u8, file, "missing")) return error.FileNotFound;
    if (std.mem.eql(u8, file, "red")) return "target_cpu = \"x86-64\"\n";
    return a.dupe(u8, "x = 1\n");
}

fn expectCli(args: []const []const u8, code: u8, out: ?[]const u8, text: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o = try cli(arena.allocator(), args, fakeRead);
    try t.expectEqual(code, o.code);
    try t.expectEqualDeep(out, o.out);
    try t.expectEqualStrings(text, o.text);
}

test "the command line: a green tree writes its report, a red one names each line and the fix" {
    try expectCli(&.{ "r.txt", "--require", "rules/zig/zig.bzl", "rules/zig/zig.bzl", "green", "README.md", "red" }, 0, "r.txt", "isa_literal: 1 files of the rules read, 0 red\n");
    try expectCli(&.{ "r.txt", "rules/cxx/toolchain.bzl", "red" }, 1, "r.txt", "isa_literal: 1 files of the rules read, 1 red\nRED: rules/cxx/toolchain.bzl:1: a CPU flag naming an x86-64 CPU: target_cpu = \"x86-64\" (name the level through rules/isa.bzl)\n");
}

test "the command line: no file of the rules read is red, so a rule whose packages came up empty cannot pass" {
    try expectCli(&.{"r.txt"}, 1, "r.txt", "isa_literal: 0 files of the rules read, 0 red\nRED: no file of the rules was read\n");
    try expectCli(&.{ "r.txt", "README.md", "green" }, 1, "r.txt", "isa_literal: 0 files of the rules read, 0 red\nRED: no file of the rules was read\n");
}

test "the command line: no <out>, an odd argument, an unreadable file or a required path that is absent is refused" {
    try expectCli(&.{}, 2, null, "isa_literal: " ++ usage ++ "\n");
    try expectCli(&.{ "r.txt", "rules/a.bzl" }, 2, null, "isa_literal: the arguments after <out> are pairs: " ++ usage ++ "\n");
    try expectCli(&.{ "r.txt", "--require" }, 2, null, "isa_literal: the arguments after <out> are pairs: " ++ usage ++ "\n");
    try expectCli(&.{ "r.txt", "rules/a.bzl", "missing" }, 2, null, "isa_literal: cannot read rules/a.bzl (missing): FileNotFound\n");
    try expectCli(&.{ "r.txt", "--require", "rules/zig/zig.bzl", "rules/a.bzl", "green" }, 2, null, "isa_literal: the required file rules/zig/zig.bzl is not among the inputs: a package is missing its scrub_files\n");
}
