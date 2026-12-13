//! `cquery` over a repository in memory (cquery.zig): its output, its flags and its refusals.

const std = @import("std");
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const t = std.testing;

const build =
    \\stub(name = "b", labels = ["x"], default_target_platform = "//cfg:linux_arm64")
    \\stub(name = "a", labels = ["y"], out = "o")
    \\
;

const files = [_][2][]const u8{.{ "pkg/RULES", build }};

/// The configured label of `target` for the platform `platform` of the kit's `cfg/RULES`.
fn configuredText(a: std.mem.Allocator, target: []const u8, platform: []const u8) ![]const u8 {
    var repo = try kit.Repo.init(a, &.{}, kit.rules_src);
    var g = try repo.graph(a, t.allocator);
    defer g.deinit();
    const c = try config.platform.configurationOf(&g, try kit.label(&repo, a, platform));
    const held = try a.create(config.Configuration);
    held.* = c;
    return config.data.configured(try kit.label(&repo, a, target), held).text(a);
}

test "cquery: each target of the patterns is one line, its configured label, sorted and once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = try std.fmt.allocPrint(a, "exit 0\nout:\nroot//pkg:a (<unspecified>)\n{s}\nerr:\n", .{try configuredText(a, "//pkg:b", "//cfg:linux_arm64")});
    try kit.expectCquery(&files, &.{ "//pkg:", "//pkg:b" }, want);
}

test "cquery: -a prints the attributes whose name holds it, as Buck2's JSON" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const want = try std.fmt.allocPrint(a,
        \\exit 0
        \\out:
        \\{{
        \\  "{s}": {{
        \\    "labels": [
        \\      "y"
        \\    ],
        \\    "out": "o"
        \\  }},
        \\  "{s}": {{
        \\    "labels": [
        \\      "x"
        \\    ],
        \\    "out": ""
        \\  }}
        \\}}
        \\err:
        \\
    , .{ try configuredText(a, "//pkg:a", "//cfg:macos_arm64"), try configuredText(a, "//pkg:b", "//cfg:macos_arm64") });
    try kit.expectCquery(&files, &.{ "--target-platforms=//cfg:macos_arm64", "//pkg:a", "--output-attribute=out", "-a", "labels", "//pkg:b" }, want);
}

test "cquery: no target is an empty JSON object; every target incompatible prints nothing" {
    const inc = [_][2][]const u8{.{ "pkg/RULES", "stub(name = \"t\", out = select({\"DEFAULT\": select_incompatible(\"never\")}))\n" }};
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.cquery(arena.allocator(), &inc, kit.rules_src, &.{ "//pkg:t", "-a", "out" });
    try t.expectEqualStrings("exit 0\nout:\n{}\nerr:\nSkipped 1 incompatible targets:\n  root//pkg:t (<unspecified>)\n", got);
}

test "cquery: usage errors" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { argv: []const []const u8, why: []const u8 }{
        .{ .argv = &.{}, .why = "give at least one PATTERN" },
        .{ .argv = &.{ "//pkg:a", "--json" }, .why = "unknown flag --json" },
        .{ .argv = &.{ "//pkg:a", "-a" }, .why = "no value for -a" },
        .{ .argv = &.{ "//pkg:a", "--target-platforms=x", "--target-platforms", "y" }, .why = "--target-platforms given twice" },
        .{ .argv = &.{ "//pkg:a", "-a", "lab.*" }, .why = "-a lab.*: only an attribute name, with no special character of a regular expression, is taken" },
    };
    for (cases) |c| {
        try kit.expectCquery(&files, c.argv, try std.fmt.allocPrint(a, "exit 2\nout:\nerr:\n{s}\n{s}", .{ c.why, config.cquery.usage_text }));
    }
}

test "cquery: refusals of the repository, the patterns and the platform" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("Unknown target `c` from package `root//pkg`.", try kit.cqueryRefusal(a, &files, &.{"//pkg:c"}));
    try t.expectEqualStrings("cquery: the recursive pattern `//...` is not taken: give a target or a package", try kit.cqueryRefusal(a, &files, &.{"//..."}));
    try t.expect(std.mem.startsWith(u8, try kit.cqueryRefusal(a, &files, &.{"//pkg:a:b"}), "Error parsing target pattern `//pkg:a:b`: "));
    try t.expect(std.mem.startsWith(u8, try kit.cqueryRefusal(a, &files, &.{ "//pkg:a", "--target-platforms", "//:a:b" }), "--target-platforms `//:a:b`: "));
    try t.expectEqualStrings(
        "Expected `root//cfg:linux` to be a `platform()` target, but it had no `PlatformInfo` provider.",
        try kit.cqueryRefusal(a, &files, &.{ "//pkg:a", "--target-platforms", "//cfg:linux" }),
    );
    const broken = [_][2][]const u8{.{ "pkg/RULES", "stub(name = \"t\"\n" }};
    try t.expect(std.mem.startsWith(u8, try kit.cqueryRefusal(a, &broken, &.{"//pkg:t"}), "Error evaluating build file: `root//pkg/RULES`\n"));
}

test "cquery: a RULES.toml that cannot be read or names no root cell is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var mem = try @import("tree").MemTree.init(a);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 1), config.cquery.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = mem.tree() }, &.{"//pkg:a"}));
    try t.expect(std.mem.startsWith(u8, err.written(), "cannot read RULES.toml: "));
    // A RULES.toml that does not load, and one whose cells the labels refuse.
    for ([_][]const u8{ "[cells]\nroot = \".\"\nnope = 1\n", "[cells]\nother = \"o\"\n" }) |text| {
        var bad = try @import("tree").MemTree.init(a);
        try bad.addFile("RULES.toml", text);
        err.clearRetainingCapacity();
        try t.expectEqual(@as(u8, 1), config.cquery.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = bad.tree() }, &.{"//pkg:a"}));
        try t.expect(err.written().len != 0);
    }
}

/// The two streams of a text `kit.cquery` gave.
fn streams(got: []const u8) struct { out: []const u8, err: []const u8 } {
    const o = std.mem.indexOf(u8, got, "out:\n").? + "out:\n".len;
    const e = std.mem.lastIndexOf(u8, got, "err:\n").?;
    return .{ .out = got[o..e], .err = got[e + "err:\n".len ..] };
}

test "cquery: an output or error stream that refuses a write, at any byte, fails the command" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const inc = [_][2][]const u8{.{ "pkg/RULES", "stub(name = \"a\", labels = [\"y\"])\nstub(name = \"i\", out = select({\"DEFAULT\": select_incompatible(\"never\")}))\n" }};
    // Each command line, and its exit code when its error stream refuses a write: 1 when the refused write was the note of the targets
    // left out (an error the command could not say), the usage error's 2 for a usage error.
    const runs = [_]struct { argv: []const []const u8, code: u8 }{
        .{ .argv = &.{"//pkg:"}, .code = 1 },
        .{ .argv = &.{ "//pkg:", "-a", "labels" }, .code = 1 },
        .{ .argv = &.{ "//pkg:a", "--json" }, .code = 2 },
    };
    for (runs) |r| {
        const argv = r.argv;
        const whole = streams(try kit.cquery(a, &inc, kit.rules_src, argv));
        var repo = try kit.Repo.init(a, &inc, kit.rules_src);
        // The output stream refusing its byte n: exit 1, and the error stream says why.
        for (0..whole.out.len) |n| {
            var full: std.Io.Writer = .fixed(try a.alloc(u8, n));
            var err: std.Io.Writer.Allocating = .init(a);
            try t.expectEqual(@as(u8, 1), config.cquery.run(.{ .gpa = t.allocator, .out = &full, .err = &err.writer, .tree = repo.mem.tree() }, argv));
            try t.expect(std.mem.endsWith(u8, err.written(), "cannot configure the targets: WriteFailed\n"));
        }
        // The error stream refusing its byte n.
        for (0..whole.err.len) |n| {
            var out: std.Io.Writer.Allocating = .init(a);
            var short: std.Io.Writer = .fixed(try a.alloc(u8, n));
            const code = config.cquery.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &short, .tree = repo.mem.tree() }, argv);
            try t.expectEqual(r.code, code);
        }
    }
}

test "cquery: an attribute JSON cannot write, a dict with a key that is not a string, is refused where the output reached it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const keyed = [_][2][]const u8{.{ "pkg/RULES", "stub(name = \"t\", anything = {1: \"one\"})\n" }};
    const argv = [_][]const u8{ "//pkg:t", "-a", "anything" };
    const got = try kit.cquery(arena.allocator(), &keyed, kit.rules_src, &argv);
    try t.expectEqualStrings(try std.fmt.allocPrint(arena.allocator(), "exit 1\nout:\n{{\n  \"root//pkg:t (<unspecified>)\": {{\n    \"anything\": err:\n{s}\n", .{@import("select").json.non_string_key}), got);
    try kit.expectCquery(&keyed, &argv, got);
}

test "cquery: an output stream that cannot take all of the output fails the command with error.WriteFailed, at each byte" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    const argv = [_][]const u8{ "//pkg:a", "-a", "out" };
    var whole: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 0), try config.cquery.runIn(a, .{ .gpa = a, .out = &whole.writer, .err = &err.writer, .tree = repo.mem.tree() }, &argv));
    const text = whole.written();
    // The JSON, then its newline: a stream that takes every byte but the last fails at the newline, one that takes fewer within the JSON.
    try t.expect(std.mem.endsWith(u8, text, "}\n"));
    const buf = try a.alloc(u8, text.len);
    for (0..text.len + 1) |room| {
        var out: std.Io.Writer = .fixed(buf[0..room]);
        const got = config.cquery.runIn(a, .{ .gpa = a, .out = &out, .err = &err.writer, .tree = repo.mem.tree() }, &argv);
        if (room < text.len) {
            try t.expectError(error.WriteFailed, got);
        } else {
            try t.expectEqual(@as(u8, 0), try got);
            try t.expectEqualStrings(text, out.buffered());
        }
    }
}
