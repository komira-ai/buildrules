//! `buildrules rust-project develop` over each example workspace's units.json writes byte for byte the rust-project.json it writes over the
//! committed table (docs/design/cargo-units.md, section 5, task 9). Both runs use the same inputs, `<cell>//:rust_analyzer_inputs`, and the same
//! workspace directory, so every path in the two files is the same:
//!
//!   1. over units.json: the inputs as built (their index.json names `units.json`, the cell's `:units`), and a workspace directory with no
//!      table and no overrides file in it, so nothing but units.json can give the units;
//!   2. over the table: the same inputs without units.json (the index without `units_json`, as a workspace without `members` makes them),
//!      and the workspace directory given the cell's `buildrules.lock.bzl` (and its overrides file, when it has one).
//!
//! A difference is reported by cell and first differing line. The test's data, in its work directory: `<cell>/workspace`, the copy of the
//! workspace `<cell>//:sync` starts from (it holds the table); the environment: `CRATES_INPUTS` and `GITCRATES_INPUTS`, the inputs, and
//! `BUILDRULES`, the program.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

fn getenv(a: Allocator, name: []const u8) ![]u8 {
    return std.process.getEnvVarOwned(a, name) catch |e| {
        std.debug.print("{s} is not in the environment (the zig_test's data / exec_tools / env_tools)\n", .{name});
        return e;
    };
}

/// The first line at which `x` and `y` differ (from 1), or null when they are the same bytes.
fn firstDifference(x: []const u8, y: []const u8) ?usize {
    if (std.mem.eql(u8, x, y)) return null;
    var line: usize = 1;
    for (x[0..@min(x.len, y.len)], 0..) |c, i| {
        if (c != y[i]) return line;
        if (c == '\n') line += 1;
    }
    return line;
}

/// The text of the line `n` (from 1) of `s`, or "" past its end.
fn lineOf(s: []const u8, n: usize) []const u8 {
    var it = std.mem.splitScalar(u8, s, '\n');
    var i: usize = 1;
    while (it.next()) |l| : (i += 1) if (i == n) return l;
    return "";
}

/// `buildrules rust-project develop --dir ws --inputs ra --project project`: what it printed, and the file it wrote.
fn develop(a: Allocator, buildrules: []const u8, ws: []const u8, ra: []const u8, project: []const u8) !struct { out: []const u8, text: []const u8 } {
    const r = try std.process.Child.run(.{ .allocator = a, .argv = &.{ buildrules, "rust-project", "develop", "--dir", ws, "--inputs", ra, "--project", project }, .max_output_bytes = 16 << 20 });
    const ok = switch (r.term) {
        .Exited => |c| c == 0,
        else => false,
    };
    if (!ok) {
        std.debug.print("buildrules rust-project develop --dir {s} --inputs {s} failed:\n{s}{s}\n", .{ ws, ra, r.stdout, r.stderr });
        return error.DevelopFailed;
    }
    return .{ .out = r.stdout, .text = try std.fs.cwd().readFileAlloc(a, project, 1 << 28) };
}

fn expectSays(out: []const u8, want: []const u8) !void {
    if (std.mem.indexOf(u8, out, want) == null) {
        std.debug.print("expected `{s}` in what develop printed:\n{s}\n", .{ want, out });
        return error.WrongSource;
    }
}

/// The two runs for one cell; returns the problem, or null when the files are the same bytes.
fn compareCell(a: Allocator, cell: []const u8, inputs_env: []const u8) !?[]const u8 {
    const cwd = try std.process.getCwdAlloc(a);
    // The data is staged in the test's work directory; this test's own files go in `develop/<cell>` beside it.
    const test_work = try std.fs.path.resolve(a, &.{ cwd, try getenv(a, "BUILDRULES_TEST_WORK") });
    const work = try std.fs.path.join(a, &.{ test_work, "develop", cell });
    const buildrules = try getenv(a, "BUILDRULES");
    const inputs = try std.fs.path.resolve(a, &.{ cwd, try getenv(a, inputs_env) });
    const workspace = try std.fs.path.join(a, &.{ test_work, cell, "workspace" });
    const ws = try std.fs.path.join(a, &.{ work, "ws" });
    const ra = try std.fs.path.join(a, &.{ work, "ra" });
    // A directory of this test's own, made afresh.
    try std.fs.cwd().deleteTree(work);
    try std.fs.cwd().makePath(ws);
    try std.fs.cwd().makePath(ra);

    // The inputs, linked entry by entry, so that index.json can be rewritten and units.json taken away.
    var src = try std.fs.cwd().openDir(inputs, .{ .iterate = true });
    defer src.close();
    var dst = try std.fs.cwd().openDir(ra, .{});
    defer dst.close();
    var it = src.iterate();
    while (try it.next()) |e| {
        if (std.mem.eql(u8, e.name, "index.json")) continue;
        try dst.symLink(try std.fs.path.join(a, &.{ inputs, e.name }), e.name, .{ .is_directory = e.kind == .directory });
    }
    const index_text = try src.readFileAlloc(a, "index.json", 1 << 24);
    try dst.writeFile(.{ .sub_path = "index.json", .data = index_text });

    // 1. Over units.json, with no table in the workspace directory.
    const over_units = try develop(a, buildrules, ws, ra, try std.fs.path.join(a, &.{ work, "units.rust-project.json" }));
    try expectSays(over_units.out, try std.fmt.allocPrint(a, " crates of {s}/units.json, ", .{ra}));

    // 2. Over the table: the index without `units_json`, no units.json, and the cell's table (and overrides) in the workspace directory.
    var index = try std.json.parseFromSliceLeaky(Value, a, index_text, .{});
    if (!index.object.orderedRemove("units_json")) {
        return try std.fmt.allocPrint(a, "{s}: the index of {s} names no units.json: :rust_analyzer_inputs does not carry the cell's :units\n", .{ cell, inputs_env });
    }
    try dst.writeFile(.{ .sub_path = "index.json", .data = try std.json.Stringify.valueAlloc(a, index, .{ .whitespace = .indent_2 }) });
    try dst.deleteFile("units.json");
    for ([_][]const u8{ "buildrules.lock.bzl", "third_party/buildrules/overrides.json" }) |f| {
        const text = std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ workspace, f }), 1 << 28) catch |e| switch (e) {
            error.FileNotFound => if (std.mem.eql(u8, f, "buildrules.lock.bzl")) return e else continue,
            else => return e,
        };
        const to = try std.fs.path.join(a, &.{ ws, f });
        try std.fs.cwd().makePath(std.fs.path.dirname(to).?);
        try std.fs.cwd().writeFile(.{ .sub_path = to, .data = text });
    }
    const over_table = try develop(a, buildrules, ws, ra, try std.fs.path.join(a, &.{ work, "table.rust-project.json" }));
    try expectSays(over_table.out, " crates of buildrules.lock.bzl, ");

    const doc = try std.json.parseFromSliceLeaky(Value, a, over_table.text, .{});
    if (doc.object.get("crates").?.array.items.len < 2) return try std.fmt.allocPrint(a, "{s}: rust-project.json over the table has fewer than two crates\n", .{cell});
    const n = firstDifference(over_units.text, over_table.text) orelse return null;
    return try std.fmt.allocPrint(a, "{s}: rust-project.json over units.json differs from the one over the table at line {d}:\n  units.json: {s}\n  table:      {s}\n", .{ cell, n, lineOf(over_units.text, n), lineOf(over_table.text, n) });
}

test "for both example workspaces, rust-project.json over units.json is byte for byte rust-project.json over the table" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var problems = std.ArrayList(u8).empty;
    for ([_][2][]const u8{ .{ "crates", "CRATES_INPUTS" }, .{ "gitcrates", "GITCRATES_INPUTS" } }) |c| {
        if (try compareCell(a, c[0], c[1])) |p| try problems.appendSlice(a, p);
    }
    if (problems.items.len != 0) {
        std.debug.print("{s}", .{problems.items});
        return error.NotTheSame;
    }
}

test "firstDifference: the same bytes have none; otherwise the line of the first byte that differs, or of the end of the shorter" {
    try std.testing.expectEqual(@as(?usize, null), firstDifference("a\nb\n", "a\nb\n"));
    try std.testing.expectEqual(@as(?usize, 2), firstDifference("a\nb\n", "a\nc\n"));
    try std.testing.expectEqual(@as(?usize, 3), firstDifference("a\nb\n", "a\nb\nc\n"));
    try std.testing.expectEqualStrings("b", lineOf("a\nb\n", 2));
    try std.testing.expectEqualStrings("", lineOf("a\n", 5));
}
