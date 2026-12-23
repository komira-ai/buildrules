//! `check` (corpus.zig) over cells written here: a cell of the repository and an external cell pinned to its tree in a RULES.toml
//! written here (`Fixture`, which command_test.zig shares). A broken file's place, the files listed, the rules, the order, and each
//! refusal.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const corpus = @import("corpus.zig");
const eval = @import("starlark_eval");
const t = std.testing;

/// The repository: RULES.toml (the cells `root` and `lib`, `lib` ignored below `lib/skip`, and the external cell `ext` pinned to the tree
/// of `ext_files`) and `files`.
pub const Fixture = struct {
    a: Allocator,
    repo: tree.MemTree,
    ext: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    external: tree.ExternalTree,
    mounts: [1]tree.loader.Mount,
    rules_text: []const u8,

    pub fn init(f: *Fixture, a: Allocator, files: []const [2][]const u8, ext_files: []const [2][]const u8, extra: []const u8) !void {
        f.a = a;
        f.ext = try tree.MemTree.init(a);
        const listed = try a.alloc(rules_toml.TreeFile, ext_files.len);
        for (ext_files, listed) |x, *l| {
            try f.ext.addFile(x[0], x[1]);
            l.* = .{ .path = x[0], .sha256 = tree.sha256(x[1]) };
        }
        const digest = std.fmt.bytesToHex(rules_toml.treeDigest(listed), .lower);
        f.rules_text = try std.fmt.allocPrint(a,
            \\{s}
            \\[cells]
            \\root = "."
            \\lib = "lib"
            \\
            \\[external_cells.ext]
            \\git = "https://github.com/example/ext.git"
            \\commit = "0123456789abcdef0123456789abcdef01234567"
            \\sha256 = "{s}"
            \\
        , .{ extra, &digest });
        f.repo = try tree.MemTree.init(a);
        try f.repo.addFile("RULES.toml", f.rules_text);
        for (files) |x| try f.repo.addFile(x[0], x[1]);
        var refusal: rules_toml.Refusal = .{};
        f.rules = try a.create(rules_toml.Rules);
        f.rules.* = try rules_toml.load(a, "RULES.toml", f.rules_text, &refusal);
        var lf: labels.Failure = .{};
        f.resolver = try a.create(labels.Resolver);
        f.resolver.* = try labels.Resolver.init(a, f.rules, &lf);
        f.external = tree.ExternalTree.init(a, f.ext.tree(), f.rules, &f.rules.external_cells[0]);
        f.mounts = .{.{ .cell = "ext", .tree = f.external.tree() }};
    }

    pub fn options(f: *Fixture, gpa: Allocator, cell: []const u8) !corpus.Options {
        return .{
            .gpa = gpa,
            .rules = f.rules,
            .resolver = f.resolver,
            .repository = f.repo.tree(),
            .external = &f.mounts,
            .cell = cell,
            .natives = try corpus.natives(f.a),
        };
    }
};

const lib_files = [_][2][]const u8{
    .{ "lib/a.bzl", "def _impl(ctx):\n    return []\n\nlib_rule = rule(impl = _impl, attrs = {})\n" },
    .{ "lib/sub/b.bzl", "load(\"//:a.bzl\", \"lib_rule\")\n\ndef _impl(ctx):\n    return []\n\nb_rule = rule(impl = _impl, attrs = {})\nalias = lib_rule\n" },
    .{ "lib/sub/broken.bzl", "x = 1\n\ny = [1,\n  2\nz = 3\n" },
    .{ "lib/sub/z.txt", "not a .bzl file\n" },
    .{ "lib/BUCK", "" },
    .{ "root.bzl", "r = 1\n" },
};

/// `check` of `cell`, files listed with their outcome, one line each, then the rules.
fn outcome(a: Allocator, f: *Fixture, cell: []const u8, order: ?[]const usize) ![]const u8 {
    return outcomeOf(a, try f.options(t.allocator, cell), order);
}

/// `check` with the options `o`, written as `outcome` writes it.
fn outcomeOf(a: Allocator, o: corpus.Options, order: ?[]const usize) ![]const u8 {
    var r: corpus.Refusal = .{};
    var report = try corpus.check(a, o, order, &r);
    defer report.deinit();
    var out: std.Io.Writer.Allocating = .init(a);
    for (report.files) |x| {
        if (x.failure) |e| try out.writer.print("{s}: {s} [{s}]\n", .{ x.file, e.message, e.place }) else try out.writer.print("{s}: ok\n", .{x.file});
    }
    try out.writer.print("loaded {d}/{d} rules", .{ report.loaded(), report.files.len });
    for (report.rules) |n| try out.writer.print(" {s}", .{n});
    return out.written();
}

test "check_load: a broken .bzl in a fixture cell reports its file and the line and column of the error" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a, &lib_files, &.{}, "");
    try t.expectEqualStrings(
        \\lib//a.bzl: ok
        \\lib//sub/b.bzl: ok
        \\lib//sub/broken.bzl: Parse error: unexpected identifier 'z', expected symbol ']' [lib//sub/broken.bzl:5:1]
        \\loaded 2/3 rules b_rule lib_rule
    , try outcome(a, &f, "lib", null));
}

test "check_load: the files of a cell are its .bzl files in every directory, sorted byte for byte; a symlink is not followed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a, &.{ .{ "b.bzl", "" }, .{ "B/a.bzl", "" }, .{ "a.bzl.txt", "" }, .{ "a/x.bzl", "" } }, &.{}, "");
    try f.repo.addSymlink("link.bzl", "b.bzl");
    var r: corpus.Refusal = .{};
    const got = try corpus.files(a, try f.options(t.allocator, "root"), &r);
    try t.expectEqual(@as(usize, 3), got.len);
    for ([_][]const u8{ "B/a.bzl", "a/x.bzl", "b.bzl" }, got) |want, x| try t.expectEqualStrings(want, x);
}

test "check_load: the files of an external cell are read from its tree, checked against its pin" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a, &.{}, &.{ .{ "e.bzl", "load(\"//d:f.bzl\", \"G\")\nE = G\n" }, .{ "d/f.bzl", "G = fail(\"no\\nmore\") if False else 1\nfail(\"two\\nlines\")\n" } }, "");
    try t.expectEqualStrings(
        \\ext//d/f.bzl: fail: two lines [ext//d/f.bzl:2:1]
        \\ext//e.bzl: fail: two lines [ext//d/f.bzl:2:1]
        \\loaded 0/2 rules
    , try outcome(a, &f, "ext", null));
}

test "check_load: loading the files in another order gives each file the same outcome and the same rules" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a, &lib_files, &.{}, "");
    const sorted = try outcome(a, &f, "lib", null);
    try t.expectEqualStrings(sorted, try outcome(a, &f, "lib", &.{ 2, 1, 0 }));
    try t.expectEqualStrings(sorted, try outcome(a, &f, "lib", &.{ 1, 2, 0 }));
}

test "check_load: a cell RULES.toml does not have, and an external cell with no tree mounted, are refused by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a, &lib_files, &.{}, "");
    var r: corpus.Refusal = .{};
    try t.expectError(error.Refused, corpus.check(a, try f.options(t.allocator, "nope"), null, &r));
    try t.expectEqualStrings("no cell `nope` in RULES.toml", r.message);
    var o = try f.options(t.allocator, "ext");
    o.external = &.{};
    try t.expectError(error.Refused, corpus.check(a, o, null, &r));
    try t.expectEqualStrings("the external cell `ext` has no tree mounted", r.message);
}

test "check_load: an external cell whose tree is not the pinned one is refused before any file is loaded" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a, &.{}, &.{.{ "e.bzl", "E = 1\n" }}, "");
    try f.ext.addFile("extra.bzl", "X = 1\n");
    var r: corpus.Refusal = .{};
    try t.expectError(error.Refused, corpus.check(a, try f.options(t.allocator, "ext"), null, &r));
    try t.expect(std.mem.startsWith(u8, r.message, "cannot list ``: "));
}

test "check_load: the natives are engine/analyze's and engine/anon's, sorted by name, each once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const n = try corpus.natives(arena.allocator());
    var seen_anon = false;
    for (n.globals, 0..) |g, i| {
        if (i > 0) try t.expect(std.mem.lessThan(u8, n.globals[i - 1].name, g.name));
        if (std.mem.eql(u8, g.name, "AnonTarget")) seen_anon = true;
    }
    try t.expect(seen_anon);
}

test "check_load: each allocation refused in turn ends the check with OutOfMemory or with the files' errors, never a crash" {
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i });
        const a = failing.allocator();
        var f: Fixture = undefined;
        f.init(a, &lib_files, &.{}, "") catch continue;
        var r: corpus.Refusal = .{};
        const o = f.options(a, "lib") catch continue;
        var report = corpus.check(a, o, null, &r) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        defer report.deinit();
        if (!failing.has_induced_failure) {
            try t.expectEqual(@as(usize, 2), report.loaded());
            break;
        }
    }
}

test "check_load: joined globals keep the first of a name, add the others, and are sorted by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const first = [_]eval.value.Named{ .{ .name = "b", .value = .none }, .{ .name = "a", .value = .{ .bool = true } } };
    const more = [_]eval.value.Named{ .{ .name = "a", .value = .{ .bool = false } }, .{ .name = "c", .value = .none } };
    const got = try corpus.joined(arena.allocator(), &first, &more);
    try t.expectEqual(@as(usize, 3), got.len);
    for ([_][]const u8{ "a", "b", "c" }, got) |want, g| try t.expectEqualStrings(want, g.name);
    try t.expectEqual(true, got[0].value.bool);
}

test "check_load: a refusal whose message cannot be allocated ends the check with OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: Fixture = undefined;
    try f.init(arena.allocator(), &lib_files, &.{}, "");
    try sweptTo(try f.options(t.allocator, "nope"), error.Refused);
    var r: corpus.Refusal = .{};
    try t.expectError(error.Refused, corpus.check(arena.allocator(), try f.options(t.allocator, "nope"), null, &r));
    try t.expectEqualStrings("no cell `nope` in RULES.toml", r.message);
}

/// `check` of `o` with each allocation refused in turn: OutOfMemory, until a run with none refused ends with `want`.
fn sweptTo(o: corpus.Options, want: corpus.Error) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i });
        var r: corpus.Refusal = .{};
        const e = corpus.check(failing.allocator(), o, null, &r);
        if (!failing.has_induced_failure) return t.expectError(want, e);
        try t.expectError(error.OutOfMemory, e);
    }
}

test "check_load: an external cell with no tree mounted, and one whose tree is not the pinned one, are refused also when the refusal runs out of memory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a, &.{}, &.{.{ "e.bzl", "E = 1\n" }}, "");
    var o = try f.options(t.allocator, "ext");
    o.external = &.{};
    try sweptTo(o, error.Refused);
    try f.ext.addFile("extra.bzl", "X = 1\n");
    try sweptTo(try f.options(t.allocator, "ext"), error.Refused);
}

test "check_load: the tree of an external cell is found among the mounts of other cells, and its files load with each allocation refused in turn" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: Fixture = undefined;
    try f.init(a, &.{}, &.{ .{ "e.bzl", "E = 1\n" }, .{ "d/f.bzl", "F = 2\n" } }, "");
    var other = try tree.MemTree.init(a);
    const mounts = [_]tree.loader.Mount{ .{ .cell = "other", .tree = other.tree() }, f.mounts[0] };
    var o = try f.options(t.allocator, "ext");
    o.external = &mounts;
    try t.expectEqualStrings(
        \\ext//d/f.bzl: ok
        \\ext//e.bzl: ok
        \\loaded 2/2 rules
    , try outcomeOf(a, o, null));
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i });
        var r: corpus.Refusal = .{};
        o.gpa = failing.allocator();
        var report = corpus.check(failing.allocator(), o, null, &r) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        defer report.deinit();
        if (!failing.has_induced_failure) {
            try t.expectEqual(@as(usize, 2), report.loaded());
            break;
        }
    }
}

