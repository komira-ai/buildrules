//! The storable flag of each provider instance and collection (storable.zig): plain data, labels, providers, dependencies and the
//! host kinds the caller names are storable, and so are a top-level def its module's global holds and a rule, kept by reference;
//! lambdas, closures and other functions, types and other host values are not.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const pt = @import("provider_test.zig");
const analysis = @import("analysis.zig");
const eval = @import("starlark_eval");
const t = std.testing;

/// `//pkg:b` returns `DefaultInfo()` and `FooInfo(a = 1)`; `//pkg:t` depends on it and returns `DefaultInfo()` and `InInfo(v = [...])`,
/// the list holding `ItemInfo(v = <value>)` for each value of `values` (read with `ctx`, `dep` and the globals of the file).
fn holding(comptime values: []const u8) [2][2][]const u8 {
    return pt.files(
        \\FooInfo = provider(fields = ["a"])
        \\InInfo = provider(fields = ["v"])
        \\ItemInfo = provider(fields = ["v"])
        \\R = record(a = int)
        \\E = enum("x", "y")
        \\def named():
        \\    return 1
        \\def _factory():
        \\    def inner():
        \\        return 1
        \\    return inner
        \\closure = _factory()
        \\def _capturing(x):
        \\    def reads():
        \\        return x
        \\    return reads
        \\capturing = _capturing(1)
        \\top_lambda = lambda: 1
        \\def redefined():
        \\    return 1
        \\first_redefined = redefined
        \\def redefined():
        \\    return 2
        \\def shadowed():
        \\    return 1
        \\shadowed_fn = shadowed
        \\shadowed = 1
        \\def self_holding():
        \\    l = []
        \\    l.append(l)
        \\    return l
        \\def _b(ctx):
        \\    return [DefaultInfo(), FooInfo(a = 1)]
        \\b = rule(impl = _b, attrs = {})
        \\def _t(ctx):
        \\    dep = ctx.attrs.d
        \\    return [DefaultInfo(), InInfo(v = [ItemInfo(v = v) for v in
    ++ " " ++ values ++ "])]\n" ++
        \\t = rule(impl = _t, attrs = {"d": attrs.dep()})
        \\
    ,
        \\load("//pkg:defs.bzl", "b", "t")
        \\b(name = "b")
        \\t(name = "t", d = ":b")
        \\
    );
}

/// The storable flag of each `ItemInfo` of `//pkg:t` (`holding`), and of its collection.
fn flags(a: Allocator, fs: []const [2][]const u8, in: anytype) !struct { each: []const bool, all: bool } {
    var f: kit.Fixture = undefined;
    f.init(a, fs) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    _ = f.analyse("//pkg:b") catch |e| return if (e == error.Refused or e == error.AnalysisFailed) error.OutOfMemory else e;
    const n = try f.node("//pkg:t");
    const c = analysis.run(a, .{ .node = n, .deps = f.depProviders(), .actions = in.actions, .storable_kinds = in.kinds }, &f.failure) catch |e| return if (e == error.AnalysisFailed) error.OutOfMemory else e;
    const items = c.providers[1].values[0].list.items.items;
    const each = try a.alloc(bool, items.len);
    for (items, each) |i, *e| e.* = analysis.Instance.fromValue(i).?.storable;
    try t.expect(c.providers[0].storable);
    try t.expectEqual(c.storable, c.providers[1].storable);
    return .{ .each = each, .all = c.storable };
}

const Case = struct {
    values: []const u8,
    want: []const bool,
    actions: ?eval.value.Value = null,
    kinds: []const analysis.storable.Kind = &.{},
};

fn expectFlags(comptime case: Case) !void {
    const Run = struct {
        fn run(_: void, a: Allocator, refused: bool) !void {
            const fs = comptime holding(case.values);
            const got = try flags(a, &fs, case);
            if (refused) return;
            try t.expectEqualSlices(bool, case.want, got.each);
            try t.expectEqual(std.mem.indexOfScalar(bool, case.want, false) == null, got.all);
        }
    };
    try kit.sweepRuns({}, Run.run);
}

test "storable: provider with a lambda field flagged not storable" {
    try expectFlags(.{ .values = "[lambda: 1, 1]", .want = &.{ false, true } });
}

test "storable: plain data, labels, providers and dependencies are storable" {
    try expectFlags(.{
        .values = "[None, True, 1, 1.5, \"s\", range(3), E(\"x\"), [1, [2]], (1, \"x\"), {\"k\": [1]}, set([1, 2]), struct(a = 1), R(a = 1), ctx.label, ctx.label.path, ctx.label.raw_target(), FooInfo(a = (1,)), dep, dep[FooInfo]]",
        .want = &([_]bool{true} ** 19),
    });
}

test "storable: lambdas, closures, builtins, bound methods, partials, types, namespaces, provider types and other host values are not, at any depth" {
    try expectFlags(.{
        .values = "[closure, capturing, top_lambda, lambda: 1, len, \"\".join, partial(named), int, R, E, field(int), json, FooInfo, ctx.actions, ctx, [closure], {closure: 1}, set([closure]), (1, closure), struct(f = closure), FooInfo(a = FooInfo(a = closure))]",
        .want = &([_]bool{false} ** 21),
    });
}

test "storable: a def at the top level of a module, held by its global, and a rule are kept by reference, at any depth" {
    try expectFlags(.{
        .values = "[named, redefined, b, [named], {named: 1}, set([named]), (1, b), struct(f = named), FooInfo(a = FooInfo(a = named))]",
        .want = &([_]bool{true} ** 9),
    });
}

test "storable: an artifact tag, and a value a tag tagged when what it tags is, are storable at any depth; a tag tagging a function a store cannot keep is not" {
    try expectFlags(.{
        .values = "[test_tag(0), test_tag(0).tag_artifacts([1, \"s\"]), test_tag(1).tag_inputs(\"a\"), [test_tag(0)], {test_tag(0): test_tag(1).tag_inputs(named)}, test_tag(0).tag_artifacts(lambda: 1), test_tag(0).tag_inputs([closure]), test_tag(0).tag_artifacts(test_tag(1).tag_artifacts(closure)), {test_tag(1): test_tag(0).tag_inputs(len)}]",
        .want = &.{ true, true, true, true, true, false, false, false, false },
    });
}

test "storable: a top-level def no global holds any more has no reference and is not storable" {
    try expectFlags(.{ .values = "[first_redefined, shadowed_fn]", .want = &.{ false, false } });
}

test "storable: a value that holds itself is not storable; the providers beside it keep their own flags" {
    try expectFlags(.{ .values = "[self_holding(), 1]", .want = &.{ false, true } });
}

/// A host kind a caller names storable (as the modules after this one name an artifact's).
const Handle = struct {
    const kind: eval.value.HostKind = .{ .name = "Handle", .repr = write };
    fn write(_: *const anyopaque, w: *std.Io.Writer, _: usize) std.Io.Writer.Error!void {
        try w.writeAll("<handle>");
    }
    const one: u8 = 0;
    const value: eval.value.Value = .{ .host = .{ .kind = &kind, .ptr = &one } };
    /// What a caller names: every handle is storable, or none is (the kind's own test).
    const named: analysis.storable.Kind = .{ .kind = &kind };
    const refused: analysis.storable.Kind = .{ .kind = &kind, .storable = never };
    fn never(_: eval.value.Value) bool {
        return false;
    }
};

test "storable: ctx.actions is the handle the caller gives, storable when the caller names its kind" {
    try expectFlags(.{ .values = "[ctx.actions, repr(ctx.actions)]", .want = &.{ false, true }, .actions = Handle.value });
    try expectFlags(.{ .values = "[ctx.actions]", .want = &.{true}, .actions = Handle.value, .kinds = &.{Handle.named} });
    // A host value of a kind other than the named ones stays not storable.
    try expectFlags(.{ .values = "[ctx.actions, ctx]", .want = &.{ true, false }, .actions = Handle.value, .kinds = &.{Handle.named} });
}

test "storable: a named kind's own test decides each of its values" {
    try expectFlags(.{ .values = "[ctx.actions, [ctx.actions], 1]", .want = &.{ false, false, true }, .actions = Handle.value, .kinds = &.{Handle.refused} });
}

test "storable: a value that is no host, or a host of another kind, is none of the analysis's values" {
    for ([_]eval.value.Value{ .none, Handle.value }) |v| {
        try t.expect(analysis.Provider.fromValue(v) == null);
        try t.expect(analysis.Instance.fromValue(v) == null);
        try t.expect(analysis.provider.FieldSpec.fromValue(v) == null);
        try t.expect(analysis.Collection.fromValue(v) == null);
        try t.expect(analysis.collection.Dependency.fromValue(v) == null);
        try t.expect(analysis.label.Label.fromValue(v) == null);
        try t.expect(analysis.provider.providerId(v) == null);
    }
}

fn collectionsRun(_: void, a: Allocator, refused: bool) !void {
    const fs = comptime holding("[closure]");
    var f: kit.Fixture = undefined;
    f.init(a, &fs) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
    defer f.deinit();
    const good = f.analyse("//pkg:b") catch |e| return if (e == error.Refused or e == error.AnalysisFailed) error.OutOfMemory else e;
    const bad = f.analyse("//pkg:t") catch |e| return if (e == error.Refused or e == error.AnalysisFailed) error.OutOfMemory else e;
    const on_bad = try analysis.collection.dependency(a, (try f.node("//pkg:t")).label, bad);
    if (refused) return;
    try t.expect(good.storable);
    try t.expect(!bad.storable);
    // A collection held in a value is storable when its providers are; a dependency when its collection is.
    try t.expect(analysis.storable.storable(good.toValue(), &.{}));
    try t.expect(!analysis.storable.storable(bad.toValue(), &.{}));
    try t.expect(!analysis.storable.storable(on_bad, &.{}));
}

test "storable: a collection and a dependency are storable when their providers are" {
    try kit.sweepRuns({}, collectionsRun);
}

test "storable: an artifact is storable while its associated artifacts, each a level below, nest less than 1000 deep" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const leaf = analysis.Artifact.fromValue(try analysis.artifact.source(a, .{ .package = .{ .cell = "root", .path = "" }, .path = "x" })).?;
    // A chain of 1000 artifacts, each but the last associated with the next.
    var x = leaf;
    for (0..999) |_| x = try analysis.artifact.withAssociated(a, leaf, try a.dupe(*const analysis.Artifact, &.{x}));
    try t.expect(analysis.storable.within(x, 0));
    try t.expect(!analysis.storable.within(x, 1));
    // As a value: kept on its own, not one level down.
    try t.expect(analysis.storable.storable(x.toValue(), &.{}));
    try t.expect(!analysis.storable.storable(.{ .tuple = &.{x.toValue()} }, &.{}));
}

/// The `attrs.arg` value of `parts`, inside `n` tuples.
fn argIn(a: Allocator, parts: []const analysis.macros.Part, n: usize) !eval.value.Value {
    const r = try a.create(analysis.macros.Resolved);
    r.* = .{ .parts = parts };
    var v = r.toValue();
    for (0..n) |_| {
        // Copied out first: `v` is the result location of the tuple, so its tag would be written before it is read.
        const inner = try a.dupe(eval.value.Value, &.{v});
        v = .{ .tuple = inner };
    }
    return v;
}

test "storable: an attrs.arg value is storable when what its macros resolved to is, while a reader reads its parts, two levels below it, and what its macros resolved to, a query's outputs six levels below it (defect: refused as a value a store cannot keep)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try analysis.artifact.source(a, .{ .package = .{ .cell = "root", .path = "" }, .path = "x" });
    // A source artifact whose associated artifacts nest 999 deep: refused three levels below an attrs.arg value.
    const leaf = analysis.Artifact.fromValue(x).?;
    var chain = leaf;
    for (0..999) |_| chain = try analysis.artifact.withAssociated(a, leaf, try a.dupe(*const analysis.Artifact, &.{chain}));
    // The storable flag reads what each macro resolved to, not the macro: each here is `$(cc)`.
    const outputs = [_]eval.value.Value{x};
    const results = [_][]const eval.value.Value{&outputs};
    const q: analysis.macros.QueryValue = .{ .expansion = .outputs, .separator = " ", .targets = &.{"root//pkg:t"}, .outputs = &results };
    const literal = [_]analysis.macros.Part{.{ .literal = "-O2" }};
    const arg = [_]analysis.macros.Part{ .{ .literal = "-I" }, .{ .macro = .{ .macro = .{ .what = .{ .unkeyed = "cc" } }, .value = .{ .arg = .{ .string = "clang" } } } } };
    const source = [_]analysis.macros.Part{.{ .macro = .{ .macro = .{ .what = .{ .unkeyed = "cc" } }, .value = .{ .source = x } } }};
    const deep_source = [_]analysis.macros.Part{.{ .macro = .{ .macro = .{ .what = .{ .unkeyed = "cc" } }, .value = .{ .source = chain.toValue() } } }};
    const query = [_]analysis.macros.Part{.{ .macro = .{ .macro = .{ .what = .{ .unkeyed = "cc" } }, .value = .{ .query = &q } } }};
    for ([_]struct { []const analysis.macros.Part, usize, bool }{
        .{ &literal, 0, true },
        .{ &literal, 997, true },
        .{ &literal, 998, false },
        .{ &arg, 993, true },
        .{ &arg, 994, false },
        .{ &source, 0, true },
        .{ &deep_source, 0, false },
        .{ &query, 0, true },
        .{ &query, 993, true },
        .{ &query, 994, false },
    }) |c| try t.expectEqual(c[2], analysis.storable.storable(try argIn(a, c[0], c[1]), &.{}));
}

test "storable: an artifact is told a promise by its base, not its kind (defect: an artifact that is no promise, its kind at the address of `promise_kind` as an optimised build that merges the two alike kinds gives it, read as a promise)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = analysis.Artifact.fromValue(try analysis.artifact.source(a, .{ .package = .{ .cell = "root", .path = "" }, .path = "x" })).?;
    const v: eval.value.Value = .{ .host = .{ .kind = &analysis.artifact.promise_kind, .ptr = x } };
    try t.expect(analysis.storable.storable(v, &.{}));
}
