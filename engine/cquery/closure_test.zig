//! The queries of an analysis over the configured graph (closure.zig, `queries()`): an `attrs.query()` value that is the dependencies the
//! query selects, in the order of its result; the query macros expanded over them; and the refusals, a literal that is none of the
//! target's dependencies and a query that needs a node its literals do not reach. Each analysis runs after those of its dependencies, in
//! the configuration `//cfg:linux` (kit_test.zig, `Fixture`).
//!
//! The repository: `pkg/defs.bzl` declares `lib` (`deps`, `tests`) and `r`, which has `deps`, the queries `q` and `q2`, the arg `a`, and
//! returns `OutInfo(out = [ctx.attrs.q, ctx.attrs.q2, get_args(ctx.attrs.a)])`. The libraries `a`, `b` and `c` are a chain, `c` on `b` on
//! `a`.

const std = @import("std");
const attrs = @import("attrs");
const query = @import("query");
const labels = @import("labels");
const analysis = @import("analysis");
const kit = @import("kit_test.zig");
const cquery = @import("cquery.zig");
const t = std.testing;

const defs =
    \\OutInfo = provider(fields = ["out"])
    \\def _lib(ctx):
    \\    return [DefaultInfo()]
    \\lib = rule(impl = _lib, attrs = {
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\})
    \\def _r(ctx):
    \\    return [DefaultInfo(), OutInfo(out = [ctx.attrs.q, ctx.attrs.q2, get_args(ctx.attrs.a)])]
    \\r = rule(impl = _r, attrs = {
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "q": attrs.option(attrs.query(), default = None),
    \\    "q2": attrs.option(attrs.query(), default = None),
    \\    "a": attrs.arg(default = ""),
    \\})
    \\
;

const chain =
    \\load("//pkg:defs.bzl", "lib", "r")
    \\lib(name = "a")
    \\lib(name = "b", deps = [":a"])
    \\lib(name = "c", deps = [":b"], tests = ["//pkg:tst"])
    \\lib(name = "tst")
    \\
;

fn files(comptime app: []const u8) [2][2][]const u8 {
    return .{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", chain ++ "r(name = \"app\", " ++ app ++ ")\n" } };
}

/// The value `OutInfo(out=...)` of the providers the text `repr` is of.
fn outOf(repr: []const u8) []const u8 {
    const start = std.mem.indexOf(u8, repr, "OutInfo(out=") orelse return repr;
    return repr[start + "OutInfo(out=".len .. repr.len - ")])".len];
}

fn expectOut(comptime app: []const u8, want: []const u8) !void {
    try kit.expectOutcome(&files(app), "//pkg:app", want, outOf);
}

test "a query attr yields the expected targets for a fixture" {
    // `deps(:c)` is `a`, `b`, `c`; without `:a`, the others. The result is in the order of the evaluator's, which is the order of the labels.
    try expectOut(
        \\deps = [":c", ":a"], q = "deps(:c) - :a", q2 = "kind(lib, deps(:c)) ^ (:a + :b)", a = "$(query_targets 'deps(:c)')"
    ,
        \\[[<dependency root//pkg:b ({L})>, <dependency root//pkg:c ({L})>], [<dependency root//pkg:a ({L})>, <dependency root//pkg:b ({L})>], ["root//pkg:a root//pkg:b root//pkg:c"]]
    );
}

test "a query attr that walks beyond the dep closure refused" {
    const q = "testsof(:c)";
    const limit = "Query `testsof(root//pkg:c)` of `root//pkg:app ({L})` needs `root//pkg:tst ({L})`, which is not in the configured graph its literals reach: " ++
        "a target's analysis reads only its dependencies. `cquery` evaluates the query over the whole configured graph.";
    try kit.expectOutcome(&files("deps = [\":c\"], q = \"" ++ q ++ "\""), "//pkg:app", "error: " ++ limit, null);
    // With the test among the dependencies, the query reaches it.
    try expectOut("deps = [\":c\", \":tst\"], q = \"" ++ q ++ "\"", "[[<dependency root//pkg:tst ({L})>], None, [\"\"]]");
}

/// Resolves `q_in` for `//pkg:app` of the chain, and expects the refusal `want` (unless an allocation was refused).
fn expectRefused(f: *kit.Fixture, a: std.mem.Allocator, q_in: attrs.node_value.Query, want: []const u8, refused: bool) !void {
    const app = try f.node("//pkg:app");
    var refusal: []const u8 = "";
    const q = cquery.queries();
    if (q.resolve(q.ctx, a, app, &q_in, &refusal)) |_| return error.TestUnexpectedResult else |e| if (e != error.Refused) return e;
    if (!refused) try t.expectEqualStrings(want, refusal);
}

const Refusal = struct {
    f: *kit.Fixture,
    query: attrs.node_value.Query,
    want: []const u8,
    fn run(r: Refusal, a: std.mem.Allocator, refused: bool) !void {
        return expectRefused(r.f, a, r.query, r.want, refused);
    }
};

test "closure: a literal that is none of the target's dependencies is refused by name, whichever text names it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &files("deps = [\":c\"]"));
    defer f.deinit();
    const zzz = try f.repo.label(a, "//pkg:zzz");
    const lit: attrs.node_value.QueryLiteral = .{ .start = 0, .end = 4, .target = .{ .label = zzz, .text = ":zzz" } };
    try kit.sweepAll(Refusal{
        .f = &f,
        .query = .{ .text = ":zzz", .literals = &.{lit} },
        .want = "Error evaluating expression:\n    :zzz\n    ^--^\n\nLiteral `:zzz` not found in `deps`",
    }, Refusal.run);
    // A pattern none of the query's literals names is no literal either: it is named as it reads.
    try kit.sweepAll(Refusal{
        .f = &f,
        .query = .{ .text = "//pkg:b" },
        .want = "Error evaluating expression:\n    //pkg:b\n    ^-----^\n\nLiteral `root//pkg:b` not found in `deps`",
    }, Refusal.run);
}

test "closure: a function the analysis lacks and a result of files are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try f.init(arena.allocator(), &files("deps = [\":c\"]"));
    defer f.deinit();
    try kit.sweepAll(Refusal{ .f = &f, .query = .{ .text = "inputs(set())" }, .want = "expected value of type `targets`, got `FileSet`" }, Refusal.run);
    try kit.sweepAll(Refusal{
        .f = &f,
        .query = .{ .text = "owner(pkg/RULES)" },
        .want = "Error evaluating expression:\n    owner(pkg/RULES)\n    ^--------------^\n\nError evaluating expression:\n    owner(pkg/RULES)\n          ^-------^\n\nfile literals aren't supported in query attributes (got `pkg/RULES`)",
    }, Refusal.run);
    try kit.sweepAll(Refusal{
        .f = &f,
        .query = .{ .text = "nonesuch(1)" },
        .want = "unknown function `nonesuch`:\n    nonesuch(1)\n    ^---------^\n",
    }, Refusal.run);
}

test "closure: the view holds the dependencies' closure, answers dependencies, dependents and owners over it, and refuses a node outside it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try f.init(arena.allocator(), &files("deps = [\":c\"]"));
    defer f.deinit();
    const Run = struct {
        f: *kit.Fixture,
        fn run(r: @This(), a: std.mem.Allocator, refused: bool) !void {
            const app = try r.f.node("//pkg:app");
            const q: attrs.node_value.Query = .{ .text = "" };
            var c = try cquery.closure.Closure.init(a, app, &q);
            const v = c.view();
            var failure: query.graph.Failure = .{};
            const c_id = cquery.nodes.idOf(app.deps[0]);
            const below = try v.deps(a, c_id, &failure);
            const a_id = try v.deps(a, below[0], &failure);
            const dependents = try v.rdeps(a, a_id[0], &failure);
            const owners = try v.owner(a, .{ .cell = "root", .path = "pkg/RULES" }, &failure);
            const named = v.byPattern(a, .{ .package = .{ .cell = "root", .path = "pkg" } }, &failure);
            const named_text = if (named) |_| "" else |e| if (e == error.OutOfMemory) return e else failure.chain[0];
            const outside = v.node(a, cquery.nodes.idOf(app), &failure);
            const outside_text = if (outside) |_| "" else |e| if (e == error.OutOfMemory) return e else failure.chain[0];
            if (refused) return;
            var check = std.heap.ArenaAllocator.init(t.allocator);
            defer check.deinit();
            const c2 = check.allocator();
            try t.expectEqualStrings("root//pkg:b ({L})", try r.f.plainIn(c2, try idText(c2, below)));
            try t.expectEqualStrings("root//pkg:b ({L})", try r.f.plainIn(c2, try idText(c2, dependents)));
            try t.expectEqualStrings("", try idText(c2, owners));
            try t.expectEqualStrings("Literal `root//pkg:` not found in `deps`", named_text);
            try t.expectEqualStrings(try r.f.plainIn(c2, "Query `` of `root//pkg:app ({L})` needs `root//pkg:app ({L})`, which is not in the configured graph its literals reach: a target's analysis reads only its dependencies. `cquery` evaluates the query over the whole configured graph."), try r.f.plainIn(c2, outside_text));
        }
    };
    try kit.sweepAll(Run{ .f = &f }, Run.run);
}

fn idText(a: std.mem.Allocator, xs: []const query.graph.Id) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (xs, 0..) |x, i| try out.print(a, "{s}{s}", .{ if (i == 0) "" else ",", try x.text(a) });
    return out.items;
}

test "closure: a literal names the dependency in the target's own configuration, not the one a transition moved it to" {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.initConfig(a, &kit.moved_files);
    defer f.deinit();
    // The forward node of `m` in `//cfg:linux` depends on `m` as the transition moved it.
    const m = try f.node("//pkg:m");
    var refusal: []const u8 = "";
    const q: attrs.node_value.Query = .{ .text = ":m", .literals = &.{.{ .start = 0, .end = 2, .target = .{ .label = m.label.label, .text = ":m" } }} };
    const queries = cquery.queries();
    try t.expectError(error.Refused, queries.resolve(queries.ctx, a, m, &q, &refusal));
    try t.expectEqualStrings("Error evaluating expression:\n    :m\n    ^\n\nLiteral `:m` not found in `deps`", refusal);
}

test "closure: the dependencies and the dependents of a node outside the closure are refused, with the message that names the query" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &files("deps = [\":c\"]"));
    defer f.deinit();
    const app = try f.node("//pkg:app");
    const q: attrs.node_value.Query = .{ .text = "q" };
    var c = try cquery.closure.Closure.init(a, app, &q);
    const v = c.view();
    var failure: query.graph.Failure = .{};
    const outside = cquery.nodes.idOf(app);
    try t.expectError(error.QueryFailed, v.deps(a, outside, &failure));
    try t.expect(std.mem.startsWith(u8, c.limit.?, "Query `q` of `"));
    c.limit = null;
    try t.expectError(error.QueryFailed, v.rdeps(a, outside, &failure));
    try t.expect(std.mem.startsWith(u8, c.limit.?, "Query `q` of `"));
}
