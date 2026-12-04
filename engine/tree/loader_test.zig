//! `Loader` over the fixture of external_test.zig: the prelude mounted as an `ExternalTree` behind a `Recording`, beside a repository tree
//! written here. A load from the prelude, from it through an alias, from a cell of `[cells]`; and every way a load fails, each with its exact
//! message: a missing file, an edited prelude, a load string labels refuses, an external cell with no tree, a cell RULES.toml does not
//! declare, and every allocation failing in turn.

const std = @import("std");
const module = @import("tree.zig");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const fx = @import("external_test.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// The mounts of a test: the resolver of the fixture's RULES.toml, the repository's tree, and the prelude (edited or not) checked by an
/// `ExternalTree` and recorded. Built in place: the loader points at its parts.
const Mounted = struct {
    rules: rules_toml.Rules,
    resolver: labels.Resolver,
    repository: module.MemTree,
    prelude: module.MemTree,
    external: module.ExternalTree,
    recording: module.Recording,
    mounts: [1]module.loader.Mount,
    loader: module.Loader,

    fn init(self: *Mounted, a: Allocator, edited: bool) !void {
        self.rules = try fx.loadRules(a);
        var lf: labels.Failure = .{};
        self.resolver = try labels.Resolver.init(a, &self.rules, &lf);
        self.repository = try module.MemTree.init(a);
        try self.repository.addFile("defs.bzl", "D = 1\n");
        try self.repository.addFile("lib/lib.bzl", "L = 2\n");
        try self.repository.addFile("lib/sub/x.bzl", "X = 3\n");
        self.prelude = try fx.prelude(a, edited);
        self.external = module.ExternalTree.init(a, self.prelude.tree(), &self.rules, try fx.cellOf(&self.rules, "prelude"));
        self.recording = module.Recording.init(a, self.external.tree());
        self.mounts = .{.{ .cell = "prelude", .tree = self.recording.tree() }};
        self.loader = .{ .resolver = &self.resolver, .repository = self.repository.tree(), .external = &self.mounts };
    }
};

const root: labels.cells.Context = .{ .cell = "root" };

/// The outcome of a load as one line: `ok <cell//path> <bytes>` or `failed <file> <cause>: <message>`.
fn outcome(a: Allocator, m: *const Mounted, input: []const u8, relative: labels.label.Relative, ctx: labels.cells.Context) Allocator.Error![]const u8 {
    var f: module.loader.LoadFailure = .{};
    const loaded = m.loader.load(a, input, relative, ctx, &f) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.LoadFailed => {
            std.debug.assert(std.mem.eql(u8, f.input, input));
            const cause = switch (f.cause) {
                .label => |c| try std.mem.concat(a, u8, &.{ "label ", @tagName(c) }),
                .unmounted => "unmounted",
                .tree => |c| try std.mem.concat(a, u8, &.{ "tree ", @tagName(c) }),
            };
            return std.mem.concat(a, u8, &.{ "failed ", f.file, " ", cause, ": ", f.message });
        },
    };
    return std.mem.concat(a, u8, &.{ "ok ", try loaded.file.text(a), " ", loaded.bytes });
}

test "load: @prelude//:rules.bzl reads the prelude's file through the recording, once its tree is the pinned one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Mounted = undefined;
    try m.init(a, false);
    try t.expectEqualStrings("ok prelude//rules.bzl def f():\n    pass\n", try outcome(a, &m, "@prelude//:rules.bzl", .disallow, root));
    // Through the alias of the prelude, from a package of another cell.
    try t.expectEqualStrings("ok prelude//cxx/cxx.bzl x = 1\n", try outcome(a, &m, "@config//cxx:cxx.bzl", .disallow, .{ .cell = "lib", .package = "sub" }));
    // The recording holds the two files read, with the digest each read saw; the check of the pin is not among them.
    try t.expectEqual(@as(usize, 2), m.recording.records.items.len);
    const first = m.recording.records.items[0];
    try t.expectEqual(module.Recording.Op.read, first.op);
    try t.expectEqualStrings("rules.bzl", first.path);
    try t.expectEqualSlices(u8, &module.sha256("def f():\n    pass\n"), &first.seen.digest);
    try t.expectEqualStrings("cxx/cxx.bzl", m.recording.records.items[1].path);
}

test "load: a load of a missing prelude file names the file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Mounted = undefined;
    try m.init(a, false);
    try t.expectEqualStrings(
        "failed prelude//missing.bzl tree not_found: cannot load `prelude//missing.bzl`: `missing.bzl` does not exist in the tree",
        try outcome(a, &m, "@prelude//:missing.bzl", .disallow, root),
    );
    try t.expectEqualStrings(
        "failed prelude//cxx/missing.bzl tree not_found: cannot load `prelude//cxx/missing.bzl`: `cxx/missing.bzl` does not exist in the tree",
        try outcome(a, &m, "@prelude//cxx:missing.bzl", .disallow, root),
    );
    // A directory of the prelude is not a file to load.
    try t.expectEqualStrings(
        "failed prelude//cxx tree not_file: cannot load `prelude//cxx`: `cxx` is a directory, not a file",
        try outcome(a, &m, "@prelude//:cxx", .disallow, root),
    );
}

test "load: a load from a prelude with one byte edited is refused, naming both digests" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Mounted = undefined;
    try m.init(a, true);
    try t.expectEqualStrings(
        "failed prelude//rules.bzl tree unpinned: cannot load `prelude//rules.bzl`: " ++ fx.edited_refusal,
        try outcome(a, &m, "@prelude//:rules.bzl", .disallow, root),
    );
    // The cells of [cells] are not the prelude: they still load.
    try t.expectEqualStrings("ok root//defs.bzl D = 1\n", try outcome(a, &m, "//:defs.bzl", .disallow, root));
}

test "load: a cell of [cells] is read from the repository's tree at the cell's path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Mounted = undefined;
    try m.init(a, false);
    try t.expectEqualStrings("ok root//defs.bzl D = 1\n", try outcome(a, &m, "//:defs.bzl", .disallow, root));
    try t.expectEqualStrings("ok lib//lib.bzl L = 2\n", try outcome(a, &m, "@lib//:lib.bzl", .disallow, root));
    try t.expectEqualStrings("ok lib//sub/x.bzl X = 3\n", try outcome(a, &m, "x.bzl", .allow, .{ .cell = "lib", .package = "sub" }));
    try t.expectEqualStrings(
        "failed lib//nope.bzl tree not_found: cannot load `lib//nope.bzl`: `lib/nope.bzl` does not exist in the tree",
        try outcome(a, &m, "@lib//:nope.bzl", .disallow, root),
    );
    // None of these reads went to the prelude.
    try t.expectEqual(@as(usize, 0), m.recording.records.items.len);
}

test "load: a load string labels refuses fails with labels' class and message, and names no file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Mounted = undefined;
    try m.init(a, false);
    try t.expectEqualStrings(
        "failed  label unknown_cell_alias: unknown cell alias: `nope`. In cell `root`, known aliases are: `config, lib, other, prelude, root`",
        try outcome(a, &m, "@nope//:x.bzl", .disallow, root),
    );
    try t.expectEqualStrings("failed  label load_string: Unexpected relative import spec. Got `x.bzl`", try outcome(a, &m, "x.bzl", .disallow, root));
}

test "load: an external cell with no tree mounted is refused, naming the file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Mounted = undefined;
    try m.init(a, false);
    try t.expectEqualStrings(
        "failed other//x.bzl unmounted: cannot load `other//x.bzl`: the external cell `other` has no tree mounted",
        try outcome(a, &m, "@other//:x.bzl", .disallow, root),
    );
}

test "load: a load read in a cell RULES.toml does not declare fails with labels' unknown cell name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Mounted = undefined;
    try m.init(a, false);
    try t.expectEqualStrings(
        "failed ghost//x.bzl label unknown_cell_name: unknown cell name: `ghost`. known cell names are `lib, other, prelude, root`",
        try outcome(a, &m, "x.bzl", .allow, .{ .cell = "ghost" }),
    );
}

fn everyLoad(edited: bool, a: Allocator) anyerror!void {
    var m: Mounted = undefined;
    try m.init(a, edited);
    const cases = [_]struct { []const u8, labels.label.Relative, labels.cells.Context }{
        .{ "@prelude//:rules.bzl", .disallow, root },
        .{ "@prelude//:missing.bzl", .disallow, root },
        .{ "//:defs.bzl", .disallow, root },
        .{ "@nope//:x.bzl", .disallow, root },
        .{ "@other//:x.bzl", .disallow, root },
        .{ "x.bzl", .allow, .{ .cell = "ghost" } },
    };
    for (cases) |c| {
        const got = try outcome(a, &m, c[0], c[1], c[2]);
        try t.expect(std.mem.startsWith(u8, got, if (std.mem.eql(u8, c[0], "//:defs.bzl") or (!edited and std.mem.eql(u8, c[0], "@prelude//:rules.bzl"))) "ok " else "failed "));
    }
}

test "load: each allocation failing in turn gives error.OutOfMemory, and then the same outcomes as with no failure" {
    for ([_]bool{ false, true }) |edited| try kit.everyAllocationFails(edited, everyLoad);
}
