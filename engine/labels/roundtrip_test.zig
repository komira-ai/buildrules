//! Round trip over the labels and patterns of roundtrip.txt, a table written by hand from the BUCK files, rules and documents of this
//! repository and of the repository its rules came from: each parses in a build file of the root cell, prints back as written, and
//! resolves to the same text with `//` read as the root cell.

const std = @import("std");
const rules_toml = @import("rules_toml");
const labels = @import("labels.zig");
const t = std.testing;

const table = @embedFile("roundtrip.txt");

/// The cells the labels of the table name.
const rules_text =
    \\[cells]
    \\root = "."
    \\buildrules = "buildrules"
    \\crates = "examples/crates"
    \\gitcrates = "examples/gitcrates"
    \\prelude = "prelude"
    \\tests = "tests"
    \\toolchains = "toolchains"
    \\
;

test "roundtrip: every label and pattern of roundtrip.txt prints back as written, and resolves with `//` read as root//" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var refusal: rules_toml.Refusal = .{};
    const rules = try rules_toml.load(a, "RULES.toml", rules_text, &refusal);
    var f: labels.Failure = .{};
    const r = try labels.Resolver.init(a, &rules, &f);
    var count: usize = 0;
    var forms = std.EnumArray(std.meta.Tag(labels.Pattern), usize).initFill(0);
    var with_sub: usize = 0;
    var lines = std.mem.splitScalar(u8, table, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        errdefer std.debug.print("label: {s}\n{s}\n", .{ line, f.message });
        count += 1;
        const w = try labels.label.parsePattern(a, line, .limited_relative, &f);
        try t.expectEqualStrings(line, try w.text(a));
        const p = try r.resolve(a, w, .{ .cell = "root", .package = "elsewhere" }, line, &f);
        const want = if (std.mem.startsWith(u8, line, "//")) try std.mem.concat(a, u8, &.{ "root", line }) else line;
        try t.expectEqualStrings(want, try p.text(a));
        forms.getPtr(std.meta.activeTag(p)).* += 1;
        if (p == .target and p.target.sub.len > 0) with_sub += 1;
    }
    // The table holds at least 200 labels, and every form: targets, sub-targets, packages and recursive patterns.
    try t.expect(count >= 200);
    try t.expect(forms.get(.target) > 0 and forms.get(.package) > 0 and forms.get(.recursive) > 0 and with_sub > 0);
}
