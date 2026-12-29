//! Whether the machine's CPU runs the x86-64 level a platform with no ISA level compiles for: `DEFAULT_X86_64_LEVEL` of rules/isa.bzl, which every
//! Rust, Zig, C and Mojo compile of such a platform targets (docs/contract.md sections 11 and 14). The public CI runs `//ci:cpu_check`
//! (ci/cpu_check_main.zig) on rules/isa.bzl and `/proc/cpuinfo` before it builds, so a runner without the level fails naming the missing flags, not a
//! test. The level is read from rules/isa.bzl, so raising it there raises this check with it.

const std = @import("std");
const t = std.testing;

/// The name of the constant of rules/isa.bzl.
pub const constant = "DEFAULT_X86_64_LEVEL";

/// The flags `/proc/cpuinfo` names for what each x86-64 level adds to the one below; a level needs its own and every lower level's (`flagsOf`).
const v2_adds = [_][]const u8{ "cx16", "popcnt", "sse4_1", "sse4_2", "ssse3" };
const v3_adds = [_][]const u8{ "avx2", "bmi1", "bmi2", "fma", "movbe", "abm" };
const v4_adds = [_][]const u8{ "avx512f", "avx512bw", "avx512cd", "avx512dq", "avx512vl" };

const levels = [_]struct { name: []const u8, flags: []const []const u8 }{
    .{ .name = "x86-64-v1", .flags = &.{} },
    .{ .name = "x86-64-v2", .flags = &v2_adds },
    .{ .name = "x86-64-v3", .flags = &(v2_adds ++ v3_adds) },
    .{ .name = "x86-64-v4", .flags = &(v2_adds ++ v3_adds ++ v4_adds) },
};

/// The flags a CPU of `level` (a key of rules/isa.bzl `ISA_LEVELS` of the x86_64 family) names; null for any other name.
pub fn flagsOf(level: []const u8) ?[]const []const u8 {
    for (levels) |l| {
        if (std.mem.eql(u8, l.name, level)) return l.flags;
    }
    return null;
}

pub const ParseError = error{ NoDefaultLevel, TwoDefaultLevels };

/// The level `isa_bzl` (the text of rules/isa.bzl) assigns to `DEFAULT_X86_64_LEVEL`: the string of the one line `DEFAULT_X86_64_LEVEL = "<level>"`
/// (a comment or an indented line is not it).
pub fn defaultLevel(isa_bzl: []const u8) ParseError![]const u8 {
    const prefix = constant ++ " = \"";
    var found: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, isa_bzl, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trimRight(u8, raw, " \t\r");
        if (!std.mem.startsWith(u8, line, prefix) or !std.mem.endsWith(u8, line, "\"") or line.len <= prefix.len) continue;
        const value = line[prefix.len .. line.len - 1];
        if (value.len == 0 or std.mem.indexOfScalar(u8, value, '"') != null) continue;
        if (found != null) return error.TwoDefaultLevels;
        found = value;
    }
    return found orelse error.NoDefaultLevel;
}

/// The flags of `wanted` that no `flags` line of `cpuinfo` (the text of `/proc/cpuinfo`) names as a whole word, in the order of `wanted`.
/// A text with no `flags` line lacks them all.
pub fn missing(a: std.mem.Allocator, cpuinfo: []const u8, wanted: []const []const u8) ![]const []const u8 {
    var out = std.ArrayList([]const u8).init(a);
    for (wanted) |w| {
        if (!hasFlag(cpuinfo, w)) try out.append(w);
    }
    return out.toOwnedSlice();
}

fn hasFlag(cpuinfo: []const u8, flag: []const u8) bool {
    var lines = std.mem.splitScalar(u8, cpuinfo, '\n');
    while (lines.next()) |line| {
        const colon = std.mem.indexOfScalar(u8, line, ':') orelse continue;
        if (!std.mem.eql(u8, std.mem.trim(u8, line[0..colon], " \t"), "flags")) continue;
        var words = std.mem.tokenizeAny(u8, line[colon + 1 ..], " \t\r");
        while (words.next()) |w| {
            if (std.mem.eql(u8, w, flag)) return true;
        }
    }
    return false;
}

/// The one line the check prints for `level`: "" when nothing is missing.
pub fn report(a: std.mem.Allocator, level: []const u8, lacking: []const []const u8) ![]const u8 {
    if (lacking.len == 0) return "";
    return std.fmt.allocPrint(a, "this runner's CPU lacks {s} ({s})", .{ try std.mem.join(a, ", ", lacking), level });
}

/// What the check does with the texts of rules/isa.bzl and of `/proc/cpuinfo`: the line it prints ("" when the CPU runs the level) and its exit code
/// (0 runs it, 1 lacks a flag, 2 cannot tell which level rules/isa.bzl names).
pub const Outcome = struct { line: []const u8, code: u8 };

pub fn check(a: std.mem.Allocator, isa_bzl: []const u8, cpuinfo: []const u8) !Outcome {
    const level = defaultLevel(isa_bzl) catch |e| return .{ .code = 2, .line = switch (e) {
        error.NoDefaultLevel => "rules/isa.bzl has no line `" ++ constant ++ " = \"<level>\"`",
        error.TwoDefaultLevels => "rules/isa.bzl has two lines `" ++ constant ++ " = \"<level>\"`",
    } };
    const wanted = flagsOf(level) orelse return .{
        .code = 2,
        .line = try std.fmt.allocPrint(a, "rules/isa.bzl names " ++ constant ++ " = \"{s}\", which is not an x86-64 level this check knows (x86-64-v1 .. x86-64-v4)", .{level}),
    };
    const line = try report(a, level, try missing(a, cpuinfo, wanted));
    return .{ .line = line, .code = if (line.len == 0) 0 else 1 };
}

const v3_flags = "processor\t: 0\nflags\t\t: fpu vme sse sse2 ssse3 sse4_1 sse4_2 cx16 popcnt avx avx2 bmi1 bmi2 fma movbe abm lzcnt\nbugs\t\t:\n";
const isa_at = "ISA_LEVELS = {}\n\n# The x86-64 level of a platform with no ISA level.\nDEFAULT_X86_64_LEVEL = \"x86-64-v3\"\n";

test "a CPU with every x86-64-v3 flag lacks nothing at x86-64-v3" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const lacking = try missing(a, v3_flags, flagsOf("x86-64-v3").?);
    try t.expectEqual(@as(usize, 0), lacking.len);
    try t.expectEqualStrings("", try report(a, "x86-64-v3", lacking));
    try t.expectEqualDeep(Outcome{ .line = "", .code = 0 }, try check(a, isa_at, v3_flags));
}

test "a CPU without avx2 and fma lacks both, named in order in the report with the level" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const text = "flags\t\t: fpu sse avx ssse3 sse4_1 sse4_2 cx16 popcnt bmi1 bmi2 movbe abm\n";
    const lacking = try missing(a, text, flagsOf("x86-64-v3").?);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "avx2", "fma" }), lacking);
    try t.expectEqualStrings("this runner's CPU lacks avx2, fma (x86-64-v3)", try report(a, "x86-64-v3", lacking));
    try t.expectEqualDeep(Outcome{ .line = "this runner's CPU lacks avx2, fma (x86-64-v3)", .code = 1 }, try check(a, isa_at, text));
}

test "a flag is a whole word: avx512f is not avx2, and a flag outside a flags line does not count" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const text = "model name\t: avx2 bmi1 bmi2 fma movbe abm\nflags\t\t: ssse3 sse4_1 sse4_2 cx16 popcnt avx512f avx2x fma\n";
    try t.expectEqualDeep(@as([]const []const u8, &.{ "avx2", "bmi1", "bmi2", "movbe", "abm" }), try missing(a, text, flagsOf("x86-64-v3").?));
}

test "a text with no flags line lacks every flag" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const v3 = flagsOf("x86-64-v3").?;
    try t.expectEqual(v3.len, (try missing(a, "", v3)).len);
    try t.expectEqual(v3.len, (try missing(a, "no colon here\n", v3)).len);
}

test "each level needs the flags of the levels below it, and a v3 CPU lacks the AVX-512 of v4" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqual(@as(usize, 0), flagsOf("x86-64-v1").?.len);
    try t.expectEqualDeep(@as([]const []const u8, &v2_adds), flagsOf("x86-64-v2").?);
    try t.expectEqualDeep(@as([]const []const u8, &(v2_adds ++ v3_adds)), flagsOf("x86-64-v3").?);
    try t.expectEqualDeep(@as([]const []const u8, &(v2_adds ++ v3_adds ++ v4_adds)), flagsOf("x86-64-v4").?);
    const at_v4 = "DEFAULT_X86_64_LEVEL = \"x86-64-v4\"\n";
    try t.expectEqualDeep(Outcome{ .line = "this runner's CPU lacks avx512f, avx512bw, avx512cd, avx512dq, avx512vl (x86-64-v4)", .code = 1 }, try check(a, at_v4, v3_flags));
    try t.expectEqualDeep(Outcome{ .line = "", .code = 0 }, try check(a, "DEFAULT_X86_64_LEVEL = \"x86-64-v1\"\n", ""));
}

test "an Arm level, a misspelt one and an empty name are no x86-64 level" {
    try t.expect(flagsOf("armv8.0-a") == null);
    try t.expect(flagsOf("x86-64-v5") == null);
    try t.expect(flagsOf("x86_64_v3") == null);
    try t.expect(flagsOf("") == null);
}

test "the level is the value of the one unindented assignment, not of a comment, an indented line or a longer name" {
    try t.expectEqualStrings("x86-64-v3", try defaultLevel(isa_at));
    try t.expectEqualStrings("x86-64-v4", try defaultLevel("# DEFAULT_X86_64_LEVEL = \"x86-64-v2\"\n    DEFAULT_X86_64_LEVEL = \"x86-64-v1\"\nDEFAULT_X86_64_LEVEL_OLD = \"x86-64-v1\"\nDEFAULT_X86_64_LEVEL = \"x86-64-v4\"  \r\n"));
    try t.expectError(error.NoDefaultLevel, defaultLevel(""));
    try t.expectError(error.NoDefaultLevel, defaultLevel("DEFAULT_X86_64_LEVEL = x86_64\nDEFAULT_X86_64_LEVEL = \"\nDEFAULT_X86_64_LEVEL = \"\"\nDEFAULT_X86_64_LEVEL = \"a\" + \"b\"\n"));
    try t.expectError(error.TwoDefaultLevels, defaultLevel("DEFAULT_X86_64_LEVEL = \"x86-64-v3\"\nDEFAULT_X86_64_LEVEL = \"x86-64-v4\"\n"));
}

test "a rules/isa.bzl the check cannot read a level from, or one naming an unknown level, exits 2 saying which" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualDeep(Outcome{ .line = "rules/isa.bzl has no line `DEFAULT_X86_64_LEVEL = \"<level>\"`", .code = 2 }, try check(a, "", v3_flags));
    try t.expectEqualDeep(Outcome{ .line = "rules/isa.bzl has two lines `DEFAULT_X86_64_LEVEL = \"<level>\"`", .code = 2 }, try check(a, isa_at ++ isa_at, v3_flags));
    try t.expectEqualDeep(Outcome{ .line = "rules/isa.bzl names DEFAULT_X86_64_LEVEL = \"armv8.2-a\", which is not an x86-64 level this check knows (x86-64-v1 .. x86-64-v4)", .code = 2 }, try check(a, "DEFAULT_X86_64_LEVEL = \"armv8.2-a\"\n", v3_flags));
}

test "the real rules/isa.bzl names a level this check knows" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const text = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ w, "rules/isa.bzl" }), 1 << 20);
    try t.expect(flagsOf(try defaultLevel(text)) != null);
}
