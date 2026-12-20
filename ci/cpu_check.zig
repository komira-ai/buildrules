//! Whether the machine's CPU has the x86-64-v3 features the tests of //ci:matrix run with (docs/contract.md section 14): the public CI runs
//! `//ci:cpu_check` (ci/cpu_check_main.zig) on `/proc/cpuinfo` before it builds, so a runner without them fails naming the feature, not a test.

const std = @import("std");
const t = std.testing;

/// The flags `/proc/cpuinfo` names for the x86-64-v3 features the CI needs.
pub const x86_64_v3 = [_][]const u8{ "avx2", "bmi1", "bmi2", "fma", "movbe", "abm" };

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

/// The one line the check prints: "" when nothing is missing.
pub fn report(a: std.mem.Allocator, lacking: []const []const u8) ![]const u8 {
    if (lacking.len == 0) return "";
    return std.fmt.allocPrint(a, "this runner's CPU lacks {s} (x86-64-v3)", .{try std.mem.join(a, ", ", lacking)});
}

const v3_flags = "processor\t: 0\nflags\t\t: fpu vme sse sse2 avx avx2 bmi1 bmi2 fma movbe abm lzcnt\nbugs\t\t:\n";

test "a CPU with every x86-64-v3 flag lacks nothing" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const lacking = try missing(a, v3_flags, &x86_64_v3);
    try t.expectEqual(@as(usize, 0), lacking.len);
    try t.expectEqualStrings("", try report(a, lacking));
}

test "a CPU without avx2 and fma lacks both, named in order in the report" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const text = "flags\t\t: fpu sse avx bmi1 bmi2 movbe abm\n";
    const lacking = try missing(a, text, &x86_64_v3);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "avx2", "fma" }), lacking);
    try t.expectEqualStrings("this runner's CPU lacks avx2, fma (x86-64-v3)", try report(a, lacking));
}

test "a flag is a whole word: avx512f is not avx2, and a flag outside a flags line does not count" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const text = "model name\t: avx2 bmi1 bmi2 fma movbe abm\nflags\t\t: avx512f avx2x fma\n";
    try t.expectEqualDeep(@as([]const []const u8, &.{ "avx2", "bmi1", "bmi2", "movbe", "abm" }), try missing(a, text, &x86_64_v3));
}

test "a text with no flags line lacks every flag" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqual(x86_64_v3.len, (try missing(a, "", &x86_64_v3)).len);
    try t.expectEqual(x86_64_v3.len, (try missing(a, "no colon here\n", &x86_64_v3)).len);
}
