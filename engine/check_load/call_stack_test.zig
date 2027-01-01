//! `call_stack()` as the engine gives it against the text the pinned Buck2 release gives for the same files: the fixture project
//! testdata/call_stack, whose build file `pkg/BUCK` (`BUCK.fixture` in this repository) calls it at its top level and through the functions
//! of `pkg/defs.bzl` (nested, through `partial` and `map`, in a lambda, with `strip_frames`, from calls whose line Buck2 cuts). Each text
//! is printed as `PRINT <what> <the text as JSON>`; `:buck2_call_stack` (tools/buck2_cases/prelude_prints.zig) keeps Buck2's lines in this
//! build, and the engine evaluates the same package with its `print` output kept. Each text, its JSON decoded, must be Buck2's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const t = std.testing;

fn work(a: Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.path.join(a, &.{ w, sub });
}

/// The RULES.toml of the project: a root cell whose build files are named BUCK, as Buck2's project (tools/buck2_cases/buck2_run.zig) has them.
const rules_text =
    \\build_file_name = "BUCK"
    \\
    \\[cells]
    \\root = "."
    \\
;

/// `<what> <text>` for each line of `lines` that is neither empty nor a comment (`#`), its JSON text decoded; one line each.
fn decoded(a: Allocator, lines: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    var it = std.mem.splitScalar(u8, lines, '\n');
    while (it.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        const space = std.mem.indexOfScalar(u8, line, ' ') orelse return error.NoText;
        const text = try std.json.parseFromSliceLeaky([]const u8, a, line[space + 1 ..], .{});
        try out.writer.print("{s}:\n{s}", .{ line[0..space], text });
    }
    return out.written();
}

/// What the engine prints, as `buck2_call_stack.txt` holds Buck2's lines: each line of `print` that starts with `PRINT `, without it.
fn engineLines(a: Allocator) ![]const u8 {
    var mem = try tree.MemTree.init(a);
    try mem.addFile("RULES.toml", rules_text);
    var dir = try std.fs.cwd().openDir(try work(a, "call_stack"), .{ .iterate = true });
    defer dir.close();
    var walker = try dir.walk(a);
    defer walker.deinit();
    while (try walker.next()) |entry| {
        if (entry.kind != .file) continue;
        const name = if (std.mem.endsWith(u8, entry.path, ".fixture")) entry.path[0 .. entry.path.len - ".fixture".len] else entry.path;
        try mem.addFile(try a.dupe(u8, name), try dir.readFileAlloc(a, entry.path, 1 << 20));
    }
    var refusal: rules_toml.Refusal = .{};
    const rules = try a.create(rules_toml.Rules);
    rules.* = try rules_toml.load(a, "RULES.toml", rules_text, &refusal);
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = try labels.Resolver.init(a, rules, &lf);
    var printed: std.Io.Writer.Allocating = .init(a);
    var failure: rule.package.Failure = .{};
    var p = rule.package.evalPackage(a, .{ .gpa = t.allocator, .resolver = resolver, .rules = rules, .repository = mem.tree(), .package = .{ .cell = "root", .path = "pkg" }, .print = &printed.writer }, &failure) catch |e| {
        std.debug.print("{s}\n", .{failure.rendered});
        return e;
    };
    defer p.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    var it = std.mem.splitScalar(u8, printed.written(), '\n');
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, "PRINT ")) try out.writer.print("{s}\n", .{line["PRINT ".len..]});
    }
    return out.written();
}

test "call_stack: each text the engine gives for the fixture's build file and .bzl file is the one the pinned Buck2 release gives" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const buck2 = try decoded(a, try std.fs.cwd().readFileAlloc(a, try work(a, "buck2_call_stack.txt"), 1 << 20));
    // Buck2's texts go to the test's log, the engine's beside them when they differ.
    std.debug.print("{s}", .{buck2});
    try t.expectEqualStrings(buck2, try decoded(a, try engineLines(a)));
}
