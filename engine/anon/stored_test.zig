//! A stored result found before an anon target is analysed (cache.zig, `Results`), here from a table in place of a store: found, the anon
//! target is not analysed, its requester reads the found providers and its promise artifacts resolve from them; a request among its
//! attributes is found or analysed first and gives it its result; a failure to read one fails the analysis. And the references among an
//! anon target's attributes (attr.zig, `Reference`): each names the bytes of the encoding that name it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const anon = @import("anon.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// `u` writes `<v>.txt` and gives `P(x = "<v>(<x of each dep>)")`, its mapping `out` that output. `r` asks for `u` with `v`, with
/// `chain` first for `u` with `v = "dep"` as its dependency, copies the unit's `out` to `o.txt`, and gives `OutInfo(out = <x>)`.
const defs_bzl =
    \\P = provider(fields = ["x"])
    \\OutInfo = provider(fields = ["out"])
    \\
    \\def _u_impl(ctx):
    \\    deps = ",".join([d[P].x for d in ctx.attrs.deps])
    \\    out = ctx.actions.write(ctx.attrs.v + ".txt", ctx.attrs.v, has_content_based_path = False)
    \\    return [DefaultInfo(default_output = out), P(x = ctx.attrs.v + "(" + deps + ")")]
    \\
    \\u = anon_rule(impl = _u_impl, attrs = {
    \\    "v": attrs.string(),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\}, artifact_promise_mappings = {"out": lambda p: p[DefaultInfo].default_outputs[0]})
    \\
    \\def _r_impl(ctx):
    \\    kw = {"v": ctx.attrs.v}
    \\    if ctx.attrs.chain:
    \\        kw["deps"] = [ctx.actions.anon_target(u, {"v": "dep"})]
    \\    x = ctx.actions.anon_target(u, kw)
    \\    ctx.actions.copy_file("o.txt", x.artifact("out"))
    \\    return x.promise.map(lambda p: [DefaultInfo(), OutInfo(out = p[P].x)])
    \\
    \\r = rule(impl = _r_impl, attrs = {"v": attrs.string(), "chain": attrs.bool(default = False)})
    \\
;

const build =
    \\load(":defs.bzl", "r")
    \\r(name = "a", v = "x")
    \\r(name = "b", v = "x")
    \\r(name = "c", v = "top", chain = True)
    \\r(name = "d", v = "top", chain = True)
    \\
;

/// Stored results in a table: the providers of each anon target analysed in an earlier job (`keep`), by its attributes' encoding, which
/// holds no name; the digest of a result is the SHA-256 of that encoding. It notes, for each anon target it is asked for, whether each of
/// its requests had a result then (`asked`). With `refuse`, it fails each find.
const Table = struct {
    a: Allocator,
    kept: std.ArrayList(Kept) = .empty,
    asked: std.ArrayList([]const bool) = .empty,
    refuse: bool = false,

    const Kept = struct { encoding: []const u8, collection: *const analysis.Collection };

    fn results(tb: *Table) anon.Results {
        return .{ .ctx = tb, .find = find };
    }

    fn find(ctx: *anyopaque, ev: *eval.interp.Eval, e: *const anon.Entry) eval.interp.Error!?anon.Found {
        const tb: *Table = @ptrCast(@alignCast(ctx));
        if (tb.refuse) return ev.fail("table: refused `{}`", &.{.{ .s = e.text }});
        const had = try tb.a.alloc(bool, e.coerced.requests.len);
        for (e.coerced.requests, had) |q, *h| h.* = q.entry.result != null;
        try tb.asked.append(tb.a, had);
        for (tb.kept.items) |k| if (std.mem.eql(u8, k.encoding, e.coerced.encoding)) {
            var d: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(k.encoding, &d, .{});
            return .{ .collection = k.collection, .digest = d };
        };
        return null;
    }

    /// Keeps the providers of each anon target `cache` analysed.
    fn keep(tb: *Table, cache: *const anon.Cache) !void {
        for (cache.analysed.items) |e| try tb.kept.append(tb.a, .{ .encoding = e.coerced.encoding, .collection = e.collection.? });
    }
};

/// The `out` of the `OutInfo` `d` gave.
fn outOf(d: kit.Fixture.Done) []const u8 {
    for (d.collection.providers) |p| {
        if (std.mem.eql(u8, p.provider.name orelse "", "OutInfo")) return p.values[0].string;
    }
    return "-";
}

/// What the sweep runs: `//:a` analysed, its anon target kept; `//:b` finding it; then `//:c`, a chain, kept, and `//:d` finding both.
fn scenario(a: Allocator, refused: bool) !void {
    var tb: Table = .{ .a = a };
    var f: kit.Fixture = undefined;
    try f.init(a, &.{ .{ "defs.bzl", defs_bzl }, .{ "RULES", build } });
    defer f.deinit();
    f.results = tb.results();
    const fail = struct {
        fn as(e: anyerror, r: bool) anyerror {
            return if (r and e == error.AnalysisFailed) error.OutOfMemory else e;
        }
    };
    _ = f.analyse("//:a") catch |e| return fail.as(e, refused);
    try tb.keep(f.caches.items[0]);
    const b = f.analyse("//:b") catch |e| return fail.as(e, refused);
    try t.expectEqualStrings("x()", outOf(b));
    _ = f.analyse("//:c") catch |e| return fail.as(e, refused);
    try tb.keep(f.caches.items[2]);
    const d = f.analyse("//:d") catch |e| return fail.as(e, refused);
    try t.expectEqualStrings("top(dep())", outOf(d));
}

test "stored: an anon target whose result the job finds is not analysed; its requester reads the found providers, and its promise artifact resolves from them (defect: the anon target analysed anyway, or its mapping not called)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tb: Table = .{ .a = a };
    var f: kit.Fixture = undefined;
    try f.init(a, &.{ .{ "defs.bzl", defs_bzl }, .{ "RULES", build } });
    defer f.deinit();
    f.results = tb.results();

    const first = try f.analyse("//:a");
    try t.expectEqual(@as(usize, 1), f.caches.items[0].analysed.items.len);
    try t.expectEqual(@as(usize, 0), f.caches.items[0].found.items.len);
    // Its records: the copy of the target, then the write of its anon target.
    try t.expectEqual(@as(usize, 2), first.actions.records.len);
    try tb.keep(f.caches.items[0]);

    const second = try f.analyse("//:b");
    const cache = f.caches.items[1];
    try t.expectEqual(@as(usize, 0), cache.analysed.items.len);
    try t.expectEqual(@as(usize, 1), cache.found.items.len);
    const e = cache.found.items[0];
    try t.expect(e.actions == null);
    try t.expect(e.result != null);
    try t.expectEqualStrings("x()", outOf(second));
    // The copy reads the output the first job's anon target declared: the promise resolved from the found providers. The anon target
    // wrote nothing in this job.
    try t.expectEqual(@as(usize, 1), second.actions.records.len);
    const copied = second.actions.records[0].inputs[0].base.output;
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "out/anon/u__{s}/x.txt", .{&f.caches.items[0].analysed.items[0].digits}), copied.path);
}

test "stored: a request among the attributes is found or analysed before the anon target that names it is looked up, and gives it its result when found (defect: the dependent asked first, or the request's result not set)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tb: Table = .{ .a = a };
    var f: kit.Fixture = undefined;
    try f.init(a, &.{ .{ "defs.bzl", defs_bzl }, .{ "RULES", build } });
    defer f.deinit();
    f.results = tb.results();

    _ = try f.analyse("//:c");
    // Asked for `dep` (no request), then `top`, whose request was analysed: no result.
    try t.expectEqual(@as(usize, 2), tb.asked.items.len);
    try t.expectEqualSlices(bool, &.{false}, tb.asked.items[1]);
    try tb.keep(f.caches.items[0]);

    const d = try f.analyse("//:d");
    try t.expectEqual(@as(usize, 4), tb.asked.items.len);
    try t.expectEqualSlices(bool, &.{true}, tb.asked.items[3]);
    try t.expectEqual(@as(usize, 2), f.caches.items[1].found.items.len);
    try t.expectEqualStrings("top(dep())", outOf(d));
}

test "stored: a failure of the job's results fails the analysis that asked, with the message it gave" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tb: Table = .{ .a = a, .refuse = true };
    var f: kit.Fixture = undefined;
    try f.init(a, &.{ .{ "defs.bzl", defs_bzl }, .{ "RULES", build } });
    defer f.deinit();
    f.results = tb.results();

    try t.expectError(error.AnalysisFailed, f.analyse("//:a"));
    const text = f.caches.items[0].entries.items[0].text;
    try t.expect(std.mem.indexOf(u8, f.failure.message, try std.fmt.allocPrint(a, "table: refused `{s}`", .{text})) != null);
}

test "stored: with each allocation refused in turn, finding stored results fails with OutOfMemory or as it would" {
    try kit.sweepRuns({}, struct {
        fn run(_: void, a: Allocator, refused: bool) !void {
            return scenario(a, refused);
        }
    }.run);
}

/// `w` takes a value of each kind of reference: `d` a dependency, `o` an output artifact, `p` a promise artifact, `pair` a dependency
/// within a `one_of` whose first alternative takes the dependency and then refuses, `q` a request, `s` a source artifact.
const refs_bzl =
    \\def _w_impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\w = anon_rule(impl = _w_impl, attrs = {
    \\    "d": attrs.dep(),
    \\    "o": attrs.source(),
    \\    "p": attrs.source(),
    \\    "pair": attrs.one_of(attrs.tuple(attrs.dep(), attrs.int()), attrs.tuple(attrs.dep(), attrs.string())),
    \\    "q": attrs.dep(),
    \\    "s": attrs.source(),
    \\}, artifact_promise_mappings = {})
    \\
    \\def _u_impl(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.write("u.txt", "u", has_content_based_path = False))]
    \\
    \\u = anon_rule(impl = _u_impl, attrs = {}, artifact_promise_mappings = {"out": lambda p: p[DefaultInfo].default_outputs[0]})
    \\
    \\def _r_impl(ctx):
    \\    q = ctx.actions.anon_target(u, {})
    \\    o = ctx.actions.write("o.txt", "o")
    \\    ctx.actions.anon_target(w, {"d": ctx.attrs.tool, "o": o, "p": q.artifact("out"), "pair": (ctx.attrs.tool, "s"), "q": q, "s": ctx.attrs.src})
    \\    return [DefaultInfo()]
    \\
    \\r = rule(impl = _r_impl, attrs = {"tool": attrs.dep(), "src": attrs.source()})
    \\
    \\def _tool_impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\tool = rule(impl = _tool_impl, attrs = {})
    \\
;

test "stored: each reference among an anon target's attributes names the bytes of the encoding that name it, and an alternative of a one_of refused after taking a reference leaves none (defect: a span off by its length prefix, or a refused alternative's reference kept)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &.{
        .{ "defs.bzl", refs_bzl },
        .{ "RULES", "load(\":defs.bzl\", \"r\", \"tool\")\ntool(name = \"tool\")\nr(name = \"t\", tool = \":tool\", src = \"a.txt\")\n" },
        .{ "a.txt", "a" },
    });
    defer f.deinit();
    _ = try f.analyse("//:t");
    const cache = f.caches.items[f.caches.items.len - 1];
    const e = for (cache.entries.items) |x| {
        if (std.mem.eql(u8, x.rule.name.?, "w")) break x;
    } else unreachable;
    const refs = e.coerced.references;
    const kinds = [_]std.meta.Tag(anon.attr.Reference.What){ .dependency, .artifact, .promise, .dependency, .request, .artifact };
    try t.expectEqual(kinds.len, refs.len);
    for (refs, kinds) |r, k| {
        try t.expectEqual(k, std.meta.activeTag(r.what));
        const named: []const u8 = switch (r.what) {
            .dependency => |x| x.label.text,
            .request => |x| &x.digest,
            .artifact => |x| x.key,
            .promise => |x| x.promise.id,
        };
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "{d}:{s}", .{ named.len, named }), e.coerced.encoding[r.start..r.end]);
    }
    try t.expect(refs[1].what.artifact.base == .output);
    try t.expect(refs[5].what.artifact.base == .source);
}
