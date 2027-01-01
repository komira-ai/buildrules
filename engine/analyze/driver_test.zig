//! `analyze`: a target's rule's implementation run alone, its dependencies' providers read from `DepProviders`; what it gives (the
//! providers, the action records, the pending dynamic steps, the validity set) and each named failure.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const analyze = @import("analyze.zig");
const tree = @import("tree");
const labels = @import("labels");
const config = @import("config");
const attrs = @import("attrs");
const t = std.testing;

const default_info = "DefaultInfo(sub_targets={}, default_outputs=[], other_outputs=[])";

/// A rule `r` whose implementation counts its call and returns `OutInfo(out = <the dependency d's P.x>)`; a rule `dep` that counts its
/// call and returns `P(x = "made")`; a rule `stand` that returns `P(x = "stored")`. `//:t` depends on `//:d`.
const with_dep = kit.pkg(
    \\P = provider(fields = ["x"])
    \\OutInfo = provider(fields = ["out"])
    \\def _dep(ctx):
    \\    count()
    \\    return [DefaultInfo(), P(x = "made")]
    \\dep = rule(impl = _dep, attrs = {})
    \\def _stand(ctx):
    \\    return [DefaultInfo(), P(x = "stored")]
    \\stand = rule(impl = _stand, attrs = {})
    \\def _r(ctx):
    \\    count()
    \\    return [DefaultInfo(), OutInfo(out = ctx.attrs.d[P].x)]
    \\r = rule(impl = _r, attrs = {"d": attrs.dep()})
    \\
,
    \\load(":defs.bzl", "dep", "stand")
    \\r(name = "t", d = ":d")
    \\dep(name = "d")
    \\stand(name = "s")
    \\
);

/// The outcome of `target` over `files` (`kit.outcome`), and how many times `count()` was called.
fn counted(a: Allocator, files: []const [2][]const u8, target: []const u8, options: kit.Options) !struct { []const u8, u32 } {
    var f: kit.Fixture = undefined;
    try f.init(a, files, options);
    defer f.deinit();
    const r = f.analyseTop(target) catch |e| switch (e) {
        error.AnalysisFailed => return .{ try f.plain(try std.fmt.allocPrint(a, "error: {s}", .{f.failure.message})), f.calls },
        else => return e,
    };
    return .{ try f.shown(r), f.calls };
}

test "analyze: a dependency's rule implementation is never run; its providers are those DepProviders gives (defect: deps analysed again)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `//:d`'s providers are `//:s`'s: its own implementation, which counts, never runs; `//:t`'s runs once.
    const got = try counted(a, &with_dep, "//:t", .{ .stand_ins = &.{.{ "root//:d", "//:s" }} });
    try t.expectEqual(@as(u32, 1), got[1]);
    try t.expect(std.mem.indexOf(u8, got[0], "OutInfo(out=\"stored\")") != null);
    try t.expect(std.mem.indexOf(u8, got[0], "made") == null);
    try kit.expectOutcome(&with_dep, "//:t", .{ .stand_ins = &.{.{ "root//:d", "//:s" }} },
        \\target root//:t ({L})
        \\execution -
        \\providers Providers([
    ++ default_info ++
        \\, OutInfo(out="stored")])
        \\module root//defs.bzl
        \\module root//prelude/prelude.bzl
        \\
    );
}

test "analyze: a dependency with no stored providers fails naming it, before the implementation runs (defect: a crash, or the rule run without it)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try counted(arena.allocator(), &with_dep, "//:t", .{ .withheld = &.{"root//:d"} });
    try t.expectEqualStrings("error: root//:t ({L}): the stored providers of its dependency `root//:d ({L})` are missing", got[0]);
    try t.expectEqual(@as(u32, 0), got[1]);
    try kit.expectOutcome(&with_dep, "//:t", .{ .withheld = &.{"root//:d"} }, "error: root//:t ({L}): the stored providers of its dependency `root//:d ({L})` are missing");
}

test "analyze: the analysis reads only the target's dependencies: another label has no providers (defect: any stored target readable)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &with_dep, .{});
    defer f.deinit();
    const s = try f.analyse("//:s");
    const d = try f.node("//:d");
    var read: analyze.driver.Read = .{ .deps = &.{.{ .label = d.label, .stored = .{ .collection = s.providers, .digest = @splat(0) } }} };
    const p = read.providers();
    try t.expect((try p.get(p.ctx, d.label)).? == s.providers);
    try t.expect(try p.get(p.ctx, s.label) == null);
    // The same target in another configuration, or as a toolchain (with an execution configuration), is another label.
    var other = d.label;
    other.cfg.hash = "0000000000000000";
    try t.expect(try p.get(p.ctx, other) == null);
    other = d.label;
    other.cfg.name = "root//cfg:exec";
    try t.expect(try p.get(p.ctx, other) == null);
    other = d.label;
    other.cfg.hash = null;
    try t.expect(try p.get(p.ctx, other) == null);
    other = d.label;
    other.exec = d.label.cfg;
    try t.expect(try p.get(p.ctx, other) == null);
    // Among a toolchain's label (an execution configuration) and one whose configuration's hash is unwritten, each is found by its
    // whole label alone.
    const dp = try f.analyse("//:d");
    var tc = d.label;
    tc.exec = d.label.cfg;
    var unhashed = d.label;
    unhashed.cfg.hash = null;
    var several: analyze.driver.Read = .{ .deps = &.{
        .{ .label = tc, .stored = .{ .collection = dp.providers, .digest = @splat(1) } },
        .{ .label = unhashed, .stored = .{ .collection = dp.providers, .digest = @splat(2) } },
        .{ .label = d.label, .stored = .{ .collection = s.providers, .digest = @splat(3) } },
    } };
    const q = several.providers();
    try t.expect((try q.get(q.ctx, d.label)).? == s.providers);
    try t.expect((try q.get(q.ctx, tc)).? == dp.providers);
    try t.expect((try q.get(q.ctx, unhashed)).? == dp.providers);
}

/// `//:t`, of a rule whose implementation runs `body` (indented four spaces) and returns `[DefaultInfo()]`; `defs.bzl` runs `top` at its
/// top level first.
fn body(comptime top: []const u8, comptime b: []const u8) [2][2][]const u8 {
    return kit.pkg(top ++ "def _r(ctx):\n" ++ b ++ "\n    return [DefaultInfo()]\nr = rule(impl = _r, attrs = {})\n", "r(name = \"t\")\n");
}

const looping = body("",
    \\    n = 0
    \\    for i in range(1000000000):
    \\        n += 1
);

test "analyze: a rule that loops is stopped at the step cap, which the failure names (defect: a runaway rule runs on)" {
    try kit.expectOutcome(&looping, "//:t", .{ .limits = .{ .max_steps = 1000 } }, "error: root//:t ({L}): rule `r`, implementation `_r` at root//defs.bzl:1, was stopped at the step cap --analysis-max-steps (1000)");
}

test "analyze: the step cap counts the analysis's own steps, not those its package's evaluation ran (defect: the cap spent at load)" {
    // The package's `.bzl` runs 500 steps when it loads; the implementation, a few.
    const files = body("N = len([i for i in range(500)])\n", "    n = N + 1");
    try kit.expectOutcome(&files, "//:t", .{ .limits = .{ .max_steps = 20 } },
        \\target root//:t ({L})
        \\execution -
        \\providers Providers([
    ++ default_info ++
        \\])
        \\module root//defs.bzl
        \\module root//prelude/prelude.bzl
        \\
    );
    // One step short of what the implementation runs is too few.
    try kit.expectOutcome(&files, "//:t", .{ .limits = .{ .max_steps = 1 } }, "error: root//:t ({L}): rule `r`, implementation `_r` at root//defs.bzl:2, was stopped at the step cap --analysis-max-steps (1)");
}

test "analyze: a rule that holds too much is stopped at the memory cap, which the failure names; the cap counts from what the session held" {
    const big = body("", "    x = [0] * 10000000");
    try kit.expectOutcome(&big, "//:t", .{ .limits = .{ .max_bytes = 1 << 20 } }, "error: root//:t ({L}): rule `r`, implementation `_r` at root//defs.bzl:1, was stopped at the memory cap --analysis-max-bytes (1048576 bytes)");
    // The package's `.bzl` holds more than the cap when it loads; the implementation holds little.
    const held = body("BIG = [0] * 300000\n", "    x = [0] * 10");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.outcome(arena.allocator(), &held, "//:t", .{ .limits = .{ .max_bytes = 1 << 20 } });
    try t.expect(std.mem.startsWith(u8, got, "target root//:t"));
}

test "analyze: the session's limits and counters are as they were once an analysis ends, stopped or not (defect: a cap left on the session)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &looping, .{ .limits = .{ .max_steps = 1000, .max_bytes = 1 << 30 } });
    defer f.deinit();
    const n = try f.node("//:t");
    const s = n.node.rule.host.session;
    const steps = s.ev.steps;
    const ev_limits = s.ev.limits;
    const options_limits = s.options.limits;
    const cap = s.budget.cap;
    try t.expectError(error.AnalysisFailed, f.analyseNode(n));
    try t.expectEqual(analyze.Kind.step_limit, f.failure.kind);
    try t.expectEqual(steps, s.ev.steps);
    try t.expectEqual(ev_limits, s.ev.limits);
    try t.expectEqual(options_limits, s.options.limits);
    try t.expectEqual(cap, s.budget.cap);
    try t.expect(s.budget.refused == null);
    try t.expectStringStartsWith(f.failure.rendered, "error: evaluation stopped: the step limit (1000) was exceeded");
}

test "analyze: a rule reading an undeclared config key is refused, naming the key, the file and the line (defect: an undeclared key read)" {
    const files = body("", "    x = 1\n    read_config(\"build\", \"nope\")");
    try kit.expectOutcome(&files, "//:t", .{}, "error: root//:t ({L}): rule `r`, implementation `_r` at root//defs.bzl:1, failed at root//defs.bzl:3: root//defs.bzl:3: nope: the key is read, but RULES.toml does not declare it in [config]");
}

test "analyze: a failure names the target, the rule, the implementation's file and line, and where the code failed (defect: an unplaced error)" {
    const files = [_][2][]const u8{
        .{ "defs.bzl", "load(\"//lib:help.bzl\", \"help\")\n\ndef _unused():\n    return 1\n\ndef _r(ctx):\n    return help(ctx)\n\nr = rule(impl = _r, attrs = {})\n" },
        .{ "lib/help.bzl", "def help(ctx):\n    x = 1\n    fail(\"no luck for\", ctx.label.name)\n" },
        .{ "RULES", "load(\":defs.bzl\", \"r\")\nr(name = \"t\")\n" },
    };
    try kit.expectOutcome(&files, "//:t", .{}, "error: root//:t ({L}): rule `r`, implementation `_r` at root//defs.bzl:6, failed at root//lib/help.bzl:3: fail: no luck for t");
    // A failure after the implementation returned, which no line of the code holds: an output never bound.
    const unbound = body("", "    ctx.actions.declare_output(\"out.txt\")");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.outcome(arena.allocator(), &unbound, "//:t", .{});
    try t.expectStringStartsWith(got, "error: root//:t ({L}): rule `r`, implementation `_r` at root//defs.bzl:1, failed: Artifact must be bound by now.");
}

test "analyze: a rule whose implementation is a builtin is named by its rule's file (defect: a crash on an impl with no def)" {
    const Run = struct {
        const files = kit.pkg("r = rule(impl = fail, attrs = {})\n", "r(name = \"t\")\n");
        fn run(_: void, a: Allocator, refused: bool) !void {
            const got = try kit.outcome(a, &files, "//:t", .{});
            const want = "error: root//:t ({L}): rule `r` of root//defs.bzl failed: fail: <ctx label=\"root//:t ({L})\"";
            if (!refused or std.mem.startsWith(u8, got, want)) return t.expectStringStartsWith(got, want);
            try t.expectStringStartsWith(got, "error: ");
        }
    };
    try kit.sweepRuns({}, Run.run);
}

/// A target with an action of each module that adds to `ctx.actions` (engine/actions's `write`, engine/tset's `tset`, engine/dynamic's
/// `dynamic_output`), a toolchain dependency, and a config key read by its implementation and by its package's `.bzl`.
const full = [_][2][]const u8{
    .{ "defs.bzl",
    \\MODE = read_config("x", "mode")
    \\T = transitive_set(args_projections = {"a": lambda v: v})
    \\def _tool(ctx):
    \\    return [DefaultInfo()]
    \\tool = rule(impl = _tool, attrs = {}, is_toolchain_rule = True)
    \\def _r(ctx):
    \\    src = ctx.actions.write("in.txt", "hello " + str(read_config("x", "jobs")))
    \\    s = ctx.actions.tset(T, value = "v", children = [ctx.actions.tset(T, value = "w")])
    \\    args = ctx.actions.write("args.txt", cmd_args(s.project_as_args("a")))
    \\    out = ctx.actions.declare_output("out.txt")
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[out].as_output(), artifacts[src].read_string() + "!")
    \\    ctx.actions.dynamic_output(dynamic = [src], outputs = [out.as_output()], f = f)
    \\    return [DefaultInfo(default_outputs = [out, args])]
    \\r = rule(impl = _r, attrs = {"tc": attrs.toolchain_dep(default = "//:tc")})
    \\
    },
    .{ "RULES", "load(\":defs.bzl\", \"r\", \"tool\")\nr(name = \"t\")\ntool(name = \"tc\")\n" },
};

test "analyze: the result holds the providers, each action's record, each dynamic step, the toolchains' digests and the config keys read" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &full, .{});
    defer f.deinit();
    const r = try f.analyse("//:t");
    const tc = f.done.items[0];
    try t.expectEqualStrings(try f.plain(try std.fmt.allocPrint(a,
        \\target root//:t ({{L}})
        \\execution exec
        \\providers Providers([DefaultInfo(sub_targets={{}}, default_outputs=[<build artifact out.txt bound to root//:t ({{L}})>, <build artifact args.txt bound to root//:t ({{L}})>], other_outputs=[])])
        \\action write in.txt -> {{t}}/in.txt
        \\action write args.txt -> {{t}}/args.txt
        \\dynamic 0 root//defs.bzl f reads {{t}}/in.txt waits binds {{t}}/out.txt captures out src
        \\file read RULES <digest>
        \\file read defs.bzl <digest>
        \\module root//defs.bzl
        \\module root//prelude/prelude.bzl
        \\toolchain {s} {s}
        \\config jobs
        \\config mode
        \\
    , .{ tc.label, &std.fmt.bytesToHex(tc.digest, .lower) })), try filesOf(a, try f.shown(r)));
    try t.expectEqual(@as(usize, 2), r.actions.len);
    try t.expectEqual(@as(usize, 1), r.pending.len);
    try t.expectEqualStrings("exec", r.execution.?);
    // A rule with no named group records no group.
    try t.expect(r.actions[0].exec_group == null);
    // Each allocation refused in turn: an error, never another result.
    try kit.expectOutcome(&full, "//:t", .{}, try kit.outcome(a, &full, "//:t", .{}));
}

test "analyze: a result's bytes are written whole or not at all: a writer out of room at any byte fails (defect: bytes cut short)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &full, .{});
    defer f.deinit();
    var r = try f.analyse("//:t");
    // A file record of each kind: a digest, a digest the tree did not know, a failed call.
    const files = [_]tree.Recording.Record{
        .{ .op = .read, .path = "a", .seen = .{ .digest = @splat(0xab) } },
        .{ .op = .digest, .path = "b", .seen = .unknown },
        .{ .op = .stat, .path = "c", .seen = .{ .failed = .not_found } },
    };
    r.validity.files = &files;
    const whole = try r.bytes(a);
    try t.expect(std.mem.indexOf(u8, whole, "\nfile read a " ++ "ab" ** 32 ++ "\nfile digest b unknown\nfile stat c failed not_found\n") != null);
    const room = try a.alloc(u8, whole.len);
    for (0..whole.len) |k| {
        var w: std.Io.Writer = .fixed(room[0..k]);
        try t.expectError(error.WriteFailed, r.write(a, &w));
    }
    var w: std.Io.Writer = .fixed(room);
    try r.write(a, &w);
    try t.expectEqualStrings(whole, w.buffered());
}

/// `text` with only the `file` lines of `RULES` and `defs.bzl` kept of the file lines.
fn filesOf(a: Allocator, text: []const u8) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        if (std.mem.startsWith(u8, line, "file ") and !std.mem.startsWith(u8, line, "file read RULES ") and !std.mem.startsWith(u8, line, "file read defs.bzl ")) continue;
        try out.writer.print("{s}\n", .{line});
    }
    return out.written();
}

test "analyze: two analyses of one target give byte-identical results, in two sessions and twice in one (defect: an order or an address in the result)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var bytes: [3][]const u8 = undefined;
    for (bytes[0..2]) |*b| {
        var f: kit.Fixture = undefined;
        try f.init(a, &full, .{});
        defer f.deinit();
        b.* = try (try f.analyse("//:t")).bytes(a);
    }
    var f: kit.Fixture = undefined;
    try f.init(a, &full, .{});
    defer f.deinit();
    _ = try f.analyse("//:t");
    // Again in the same session, over the dependencies the first analysis read.
    f.done.items.len -= 1;
    bytes[2] = try (try f.analyseNode(try f.node("//:t"))).bytes(a);
    try t.expectEqualStrings(bytes[0], bytes[1]);
    try t.expectEqualStrings(bytes[0], bytes[2]);
}

test "analyze: the validity set lists every .bzl the package loaded, and not one another package loaded (defect: a load left out)" {
    const files = [_][2][]const u8{
        .{ "defs.bzl", "load(\"//lib:a.bzl\", \"A\")\ndef _r(ctx):\n    return [DefaultInfo()]\nr = rule(impl = _r, attrs = {})\n" },
        .{ "lib/a.bzl", "load(\":b.bzl\", \"B\")\nA = B\n" },
        .{ "lib/b.bzl", "B = 1\n" },
        .{ "lib/c.bzl", "C = 1\n" },
        .{ "lib/RULES", "load(\"//:defs.bzl\", \"r\")\nload(\":c.bzl\", \"C\")\nr(name = \"l\")\n" },
        .{ "RULES", "load(\":defs.bzl\", \"r\")\nr(name = \"t\")\n" },
    };
    try kit.expectOutcome(&files, "//:t", .{},
        \\target root//:t ({L})
        \\execution -
        \\providers Providers([
    ++ default_info ++
        \\])
        \\module root//defs.bzl
        \\module root//lib/a.bzl
        \\module root//lib/b.bzl
        \\module root//prelude/prelude.bzl
        \\
    );
}

test "analyze: the config keys of the validity set are the package's and the implementation's, not another target's (defect: keys lost or leaked)" {
    const files = kit.pkg(
        \\MODE = read_config("x", "mode")
        \\def _r(ctx):
        \\    return [DefaultInfo(default_outputs = []), DefaultInfo()][0:1] if read_config("x", "jobs") else []
        \\r = rule(impl = _r, attrs = {"d": attrs.option(attrs.dep(), default = None)})
        \\def _o(ctx):
        \\    read_config("x", "level")
        \\    read_config("x", "level")
        \\    return [DefaultInfo()]
        \\o = rule(impl = _o, attrs = {})
        \\
    ,
        \\load(":defs.bzl", "o")
        \\r(name = "t", d = ":o")
        \\o(name = "o")
        \\
    );
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &files, .{});
    defer f.deinit();
    const r = try f.analyse("//:t");
    const o = f.done.items[0].result;
    try t.expectEqual(@as(usize, 2), r.validity.config_keys.len);
    try t.expectEqualStrings("jobs", r.validity.config_keys[0]);
    try t.expectEqualStrings("mode", r.validity.config_keys[1]);
    try t.expectEqual(@as(usize, 2), o.validity.config_keys.len);
    try t.expectEqualStrings("level", o.validity.config_keys[0]);
    try t.expectEqualStrings("mode", o.validity.config_keys[1]);
}

test "analyze: a forward node runs no implementation; its providers are those of the target it stands for (defect: its rule run in the wrong configuration)" {
    const files = kit.pkg(
        \\P = provider(fields = ["x"])
        \\def _r(ctx):
        \\    count()
        \\    return [DefaultInfo(), P(x = "made")]
        \\r = rule(impl = _r, attrs = {})
        \\
    , "r(name = \"t\")\n");
    const options: kit.Options = .{ .forward_from = "//cfg:exec" };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    // The target for `//cfg:linux` runs its implementation once; the forward node for `//cfg:exec` runs none.
    const got = try counted(arena.allocator(), &files, "//:t", options);
    try t.expectEqual(@as(u32, 1), got[1]);
    try kit.expectOutcome(&files, "//:t", options,
        \\target root//:t ({F})
        \\execution -
        \\providers Providers([
    ++ default_info ++
        \\, P(x="made")])
        \\module root//defs.bzl
        \\module root//prelude/prelude.bzl
        \\
    );
}

/// `//:t` holds an `attrs.query` whose literal `:d` makes `//:d` a dependency; its implementation reads the providers of the query's
/// result.
const with_query = kit.pkg(
    \\P = provider(fields = ["x"])
    \\OutInfo = provider(fields = ["out"])
    \\def _dep(ctx):
    \\    return [DefaultInfo(), P(x = "made")]
    \\dep = rule(impl = _dep, attrs = {})
    \\def _r(ctx):
    \\    return [DefaultInfo(), OutInfo(out = [d[P].x for d in ctx.attrs.q])]
    \\r = rule(impl = _r, attrs = {"q": attrs.query()})
    \\
,
    \\load(":defs.bzl", "dep")
    \\r(name = "t", q = "deps(:d)")
    \\dep(name = "d")
    \\
);

/// A `Queries` whose every query has the one result `label`, and that keeps the text of each query it is asked.
const OneResult = struct {
    label: labels.ConfiguredLabel,
    asked: ?[]const u8 = null,

    fn resolve(ctx: *anyopaque, a: Allocator, _: *const config.configured.Node, q: *const attrs.node_value.Query, _: *[]const u8) error{ OutOfMemory, Refused }![]const labels.ConfiguredLabel {
        const o: *OneResult = @ptrCast(@alignCast(ctx));
        o.asked = q.text;
        const out = try a.alloc(labels.ConfiguredLabel, 1);
        out[0] = o.label;
        return out;
    }
};

test "analyze: a query attribute is resolved through the Queries the job gives, with the stored providers of each result (defect: the interface dropped)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &with_query, .{});
    defer f.deinit();
    var one: OneResult = .{ .label = (try f.node("//:d")).label };
    f.options.queries = .{ .ctx = &one, .resolve = OneResult.resolve };
    const shown = try f.shown(try f.analyse("//:t"));
    try t.expect(std.mem.indexOf(u8, shown, "OutInfo(out=[\"made\"])") != null);
    try t.expectEqualStrings("deps(root//:d)", one.asked.?);
}

test "analyze: a query attribute with no Queries given fails naming the attribute and the target (defect: a crash or an empty result)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try counted(arena.allocator(), &with_query, "//:t", .{});
    try t.expect(std.mem.indexOf(u8, got[0], "attribute `q` of `root//:t ({L})` holds a query, and the analysis is given no way to evaluate queries") != null);
}

/// A target with a step that waits on another step's DynamicValue and reads a source file of the package.
const dyn_src = kit.pkg(
    \\def _a_impl(actions, out):
    \\    actions.write(out, "a")
    \\    return []
    \\A = dynamic_actions(impl = _a_impl, attrs = {"out": dynattrs.output()})
    \\def _s_impl(actions, v, f, out):
    \\    actions.write(out, "s")
    \\    return []
    \\S = dynamic_actions(impl = _s_impl, attrs = {"v": dynattrs.dynamic_value(), "f": dynattrs.artifact_value(), "out": dynattrs.output()})
    \\def _r(ctx):
    \\    a = ctx.actions.declare_output("a.txt")
    \\    s = ctx.actions.declare_output("s.txt")
    \\    va = ctx.actions.dynamic_output_new(A(out = a.as_output()))
    \\    ctx.actions.dynamic_output_new(S(v = va, f = ctx.attrs.file, out = s.as_output()))
    \\    return [DefaultInfo(default_outputs = [a, s])]
    \\r = rule(impl = _r, attrs = {"file": attrs.source()})
    \\
, "r(name = \"t\", file = \"VERSION\")\n");

test "analyze: a dynamic step's record names a source it reads as cell//path and the steps it waits for by number, whole or not at all (defect: a source or a wait left out of the bytes)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = dyn_src ++ [_][2][]const u8{.{ "VERSION", "0.8\n" }};
    var f: kit.Fixture = undefined;
    try f.init(a, &files, .{});
    defer f.deinit();
    const r = try f.analyse("//:t");
    try t.expectEqual(@as(usize, 2), r.pending.len);
    const shown = try f.shown(r);
    try t.expect(std.mem.indexOf(u8, shown, "\ndynamic 0 root//defs.bzl _a_impl reads waits binds {t}/a.txt captures\n") != null);
    try t.expect(std.mem.indexOf(u8, shown, "\ndynamic 1 root//defs.bzl _s_impl reads root//VERSION waits 0 binds {t}/s.txt captures\n") != null);
    // A writer out of room at any byte fails, so the print of the source and of the wait is cut at every point.
    const whole = try r.bytes(a);
    const room = try a.alloc(u8, whole.len);
    for (0..whole.len) |k| {
        var w: std.Io.Writer = .fixed(room[0..k]);
        try t.expectError(error.WriteFailed, r.write(a, &w));
    }
    // Each allocation refused in turn: an error, never another result.
    try kit.expectOutcome(&files, "//:t", .{}, try kit.outcome(a, &files, "//:t", .{}));
}

/// A rule `r` whose implementation makes a transitive set with an args projection, and registers a dynamic step whose function captures
/// a command line holding the set's projection, as the prelude's OCaml rules capture their C compiler's script (ocaml.bzl, `_mk_cc`).
const dyn_tset = kit.pkg(
    \\def _args(v):
    \\    return v
    \\S = transitive_set(args_projections = {"args": _args})
    \\def _r(ctx):
    \\    s = ctx.actions.tset(S, value = "-DX", children = [ctx.actions.tset(S, value = "-DY")])
    \\    c = cmd_args("cc", hidden = [s.project_as_args("args")])
    \\    out = ctx.actions.declare_output("out.txt")
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[out], c)
    \\    ctx.actions.dynamic_output(dynamic = [], outputs = [out.as_output()], f = f)
    \\    return [DefaultInfo(default_outputs = [out])]
    \\r = rule(impl = _r, attrs = {})
    \\
,
    \\r(name = "t")
    \\
);

test "analyze: a dynamic step's function may capture a command line holding a projection of a transitive set the same analysis made (defect: the set, not yet frozen, taken for one a store cannot keep)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &dyn_tset, .{});
    defer f.deinit();
    const r = try f.analyse("//:t");
    try t.expectEqual(@as(usize, 1), r.pending.len);
    const shown = try f.shown(r);
    try t.expect(std.mem.indexOf(u8, shown, "\ndynamic 0 root//defs.bzl f reads waits binds {t}/out.txt captures out c\n") != null);
}

/// An anon rule `a` that writes `a.txt` and promises it as `out`; a rule `r` whose implementation asks for one anon target of `a`, twice,
/// and writes `c.txt` holding the path of the promised artifact.
const with_anon = kit.pkg(
    \\def _a(ctx):
    \\    out = ctx.actions.write("a.txt", "anon", has_content_based_path = False)
    \\    return [DefaultInfo(default_output = out)]
    \\a = anon_rule(impl = _a, attrs = {}, artifact_promise_mappings = {"out": lambda p: p[DefaultInfo].default_outputs[0]})
    \\def _r(ctx):
    \\    x = ctx.actions.anon_target(a, {})
    \\    ctx.actions.anon_target(a, {})
    \\    y = ctx.actions.assert_short_path(x.artifact("out"), short_path = "a.txt")
    \\    ctx.actions.write("c.txt", y)
    \\    return [DefaultInfo()]
    \\r = rule(impl = _r, attrs = {})
    \\
,
    \\r(name = "t")
    \\
);

test "analyze: an implementation's anon target is analysed in the same run, once for its key; its records follow the target's own, and `anon` names it (defect: `ctx.actions` has no anon_target)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: kit.Fixture = undefined;
    try f.init(a, &with_anon, .{});
    defer f.deinit();
    const r = try f.analyse("//:t");
    try t.expectEqual(@as(usize, 1), r.anon.len);
    const dir = try std.fmt.allocPrint(a, "out/anon/a__{s}", .{&r.anon[0].digits});
    try t.expectEqual(@as(usize, 2), r.actions.len);
    try t.expectEqualStrings("c.txt", r.actions[0].identifier.?);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s}/a.txt", .{dir}), r.actions[0].payload.write.content);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "{s}/a.txt", .{dir}), r.actions[1].outputs[0].path);
    try t.expectEqual(@as(usize, 1), r.anon[0].actions.?.records.len);
}

/// A rule that declares the default group and `Link`, and runs one action in each.
const grouped = kit.pkg(
    \\Link = exec_group()
    \\def _r(ctx):
    \\    o = ctx.actions.declare_output("o")
    \\    ctx.actions.run(["ld", o.as_output()], category = "link", exec_group = Link)
    \\    ctx.actions.write("w", "x")
    \\    return [DefaultInfo(default_outputs = [o])]
    \\r = rule(impl = _r, attrs = {}, exec_groups = [DefaultExecGroup, Link])
    \\
, "r(name = \"t\")\n");

test "analyze: an action of a rule with named execution groups is recorded in its group, each group having the platform the node chose for it (defect: the node's groups not given to ctx.actions)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var f: kit.Fixture = undefined;
    try f.init(arena.allocator(), &grouped, .{});
    defer f.deinit();
    const r = try f.analyse("//:t");
    try t.expectEqual(@as(usize, 2), r.actions.len);
    try t.expectEqualStrings("Link", r.actions[0].exec_group.?);
    try t.expectEqualStrings("DefaultExecGroup", r.actions[1].exec_group.?);
}
