//! `analyze` over a repository in memory (command.zig): what it prints, what `--build` refuses, its flags and its refusals; and each run
//! again with allocations refused, one call stack at a time (kit_test.zig's `sweepRuns`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const tree = @import("tree");
const kit = @import("kit_test.zig");
const command = @import("command.zig");
const t = std.testing;

const rules_src =
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\other = "other"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
;

/// The rules the tests analyse: `num` gives one more than the sum of its dependencies' `NumInfo`; `out` a declared output as its default
/// output; `src` its sources as its default and other outputs; `other` a declared output as an other output, or a command line holding
/// one (`wrap`); `valid` a validation, optional
/// or not, and a `NumInfo` of 0 for the `num` that depends on it; `reads` writes a file of the paths of its sources and of an output, an action the build does not need; `failing` fails.
const defs_bzl =
    \\NumInfo = provider(fields = ["v"])
    \\
    \\def _num(ctx):
    \\    v = 1
    \\    for d in ctx.attrs.deps:
    \\        v += d[NumInfo].v
    \\    return [DefaultInfo(), NumInfo(v = v)]
    \\
    \\num = rule(impl = _num, attrs = {"deps": attrs.list(attrs.dep(), default = [])})
    \\
    \\def _out(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.write("o.txt", "x"))]
    \\
    \\out = rule(impl = _out, attrs = {})
    \\
    \\def _src(ctx):
    \\    return [DefaultInfo(default_outputs = ctx.attrs.srcs, other_outputs = ctx.attrs.others)]
    \\
    \\src = rule(impl = _src, attrs = {"srcs": attrs.list(attrs.source(), default = []), "others": attrs.list(attrs.source(), default = [])})
    \\
    \\def _other(ctx):
    \\    o = ctx.actions.write("o.txt", "x")
    \\    return [DefaultInfo(other_outputs = [cmd_args(o)] if ctx.attrs.wrap else [o])]
    \\
    \\other = rule(impl = _other, attrs = {"wrap": attrs.bool(default = False)})
    \\
    \\def _valid(ctx):
    \\    specs = [ValidationSpec(name = n, validation_result = ctx.actions.write(n + ".json", "{}"), optional = ctx.attrs.optional) for n in ctx.attrs.checks]
    \\    return [DefaultInfo(), NumInfo(v = 0), ValidationInfo(validations = specs)]
    \\
    \\valid = rule(impl = _valid, attrs = {"checks": attrs.list(attrs.string()), "optional": attrs.bool(default = False)})
    \\
    \\def _reads(ctx):
    \\    w = ctx.actions.write("w.txt", "x")
    \\    ctx.actions.write("r.txt", cmd_args(ctx.attrs.srcs, w))
    \\    return [DefaultInfo()]
    \\
    \\reads = rule(impl = _reads, attrs = {"srcs": attrs.list(attrs.source(), default = [])})
    \\
    \\def _fail(ctx):
    \\    fail("boom")
    \\
    \\failing = rule(impl = _fail, attrs = {})
    \\
;

const pkg_build =
    \\load("//:defs.bzl", "num", "other", "out", "reads", "src", "valid")
    \\num(name = "leaf")
    \\num(name = "mid", deps = [":leaf"])
    \\num(name = "top", deps = [":mid", ":leaf"])
    \\out(name = "o")
    \\src(name = "s", srcs = ["a.txt"], others = ["b.txt"])
    \\other(name = "x", wrap = True)
    \\other(name = "y")
    \\valid(name = "opt", checks = ["lint"], optional = True)
    \\valid(name = "must", checks = ["fmt"])
    \\num(name = "uses_opt", deps = [":opt", ":top"])
    \\num(name = "uses_must", deps = [":uses_opt", ":must"])
    \\reads(name = "r", srcs = ["a.txt"])
    \\
;

const files = [_][2][]const u8{
    .{ "RULES.toml", rules_src },
    .{ "prelude/prelude.bzl", kit.prelude_bzl },
    .{ "cfg/RULES", kit.cfg_build },
    .{ "defs.bzl", defs_bzl },
    .{ "pkg/RULES", pkg_build },
    .{ "pkg/a.txt", "a" },
    .{ "pkg/b.txt", "b" },
    .{ "other/RULES", "load(\"@root//:defs.bzl\", \"reads\")\nreads(name = \"r\", srcs = [\"c.txt\"])\n" },
    .{ "other/c.txt", "c" },
    .{ "bad/RULES", "load(\"//:defs.bzl\", \"failing\", \"num\")\nfailing(name = \"f\")\nnum(name = \"on_f\", deps = [\":f\"])\n" },
    .{ "compat/RULES", "load(\"//:defs.bzl\", \"num\")\nnum(name = \"c\", target_compatible_with = [\"//cfg:linux_os\"])\nnum(name = \"d\")\n" },
};

/// `analyze argv` over `over`: `exit N`, then `out:` and the output stream, then `err:` and the error stream.
fn analysed(a: Allocator, over: []const [2][]const u8, argv: []const []const u8) ![]const u8 {
    var mem = try tree.MemTree.init(a);
    for (over) |f| try mem.addFile(f[0], f[1]);
    var out: Writer.Allocating = .init(a);
    var err: Writer.Allocating = .init(a);
    const code = try command.runIn(a, .{ .gpa = a, .out = &out.writer, .err = &err.writer, .tree = mem.tree() }, argv, false);
    return std.fmt.allocPrint(a, "exit {d}\nout:\n{s}err:\n{s}", .{ code, out.written(), err.written() });
}

/// What a run must show: its whole text (`analysed`) exactly, or each of `parts` in it, in order.
const Want = union(enum) { exact: []const u8, parts: []const []const u8 };

fn holds(got: []const u8, want: Want) bool {
    switch (want) {
        .exact => |x| return std.mem.eql(u8, got, x),
        .parts => |ps| {
            var at: usize = 0;
            for (ps) |p| at = (std.mem.indexOfPos(u8, got, at, p) orelse return false) + p.len;
            return true;
        },
    }
}

/// Expects `analyze argv` over `files` to show `want`; and, with allocations refused (`sweepRuns`), to fail with `error.OutOfMemory`,
/// to exit 1 (an allocation the interpreter or the graph turned into a refusal), or to show `want`.
fn expect(argv: []const []const u8, want: Want) !void {
    const Run = struct {
        argv: []const []const u8,
        want: Want,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            const got = try analysed(a, &files, r.argv);
            if (holds(got, r.want)) return;
            if (refused and std.mem.startsWith(u8, got, "exit 1\n")) return;
            std.debug.print("got:\n{s}\n", .{got});
            return error.TestUnexpectedResult;
        }
    };
    try kit.sweepRuns(Run{ .argv = argv, .want = want }, Run.run);
}

test "analyze: each target is one line, its configured label and its providers; a dependency's providers are read by the target (defect: a dependency not analysed first)" {
    try expect(&.{ "//pkg:mid", "//pkg:leaf" }, .{ .parts = &.{ "exit 0\nout:\nroot//pkg:mid (<unspecified>): ", "NumInfo(v=2)", "\nroot//pkg:leaf (<unspecified>): ", "NumInfo(v=1)", "\nerr:\n" } });
}

test "analyze: a dependency reached twice gives its providers to each dependant, and a target the patterns give twice is printed once (defect: a second line)" {
    try expect(&.{ "//pkg:top", "//pkg:top" }, .{ .parts = &.{ "exit 0\nout:\nroot//pkg:top (<unspecified>): ", "NumInfo(v=4)", "\nerr:\n" } });
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try analysed(arena.allocator(), &files, &.{ "//pkg:top", "//pkg:top" });
    try t.expectEqual(@as(usize, 1), std.mem.count(u8, got, "root//pkg:top"));
}

test "analyze: --build of targets whose build runs no action prints nothing and exits 0: no output, source outputs, an optional validation, an action nothing needs (defect: a refusal)" {
    try expect(&.{ "--build", "//pkg:top", "//pkg:s", "//pkg:uses_opt" }, .{ .exact = "exit 0\nout:\nerr:\n" });
    // An action no output or validation needs is not run, here one reading sources of two cells and an output.
    try expect(&.{ "--build", "//pkg:r", "other//:r" }, .{ .exact = "exit 0\nout:\nerr:\n" });
}

test "analyze: --build refuses a declared default output, naming the target, with exit_actions (defect: a build passed with no action run)" {
    try expect(&.{ "//pkg:o", "--build" }, .{ .exact = "exit 3\nout:\nerr:\nroot//pkg:o (<unspecified>): its build runs an action (a default output that is not a source file), and this command runs none\n" });
}

test "analyze: --build refuses an other output that is a declared output or a command line (defect: other outputs not read)" {
    try expect(&.{ "--build", "//pkg:y" }, .{ .exact = "exit 3\nout:\nerr:\nroot//pkg:y (<unspecified>): its build runs an action (an other output that is not a source file), and this command runs none\n" });
    try expect(&.{ "--build", "//pkg:x" }, .{ .exact = "exit 3\nout:\nerr:\nroot//pkg:x (<unspecified>): its build runs an action (an other output that is not a source file), and this command runs none\n" });
}

test "analyze: --build refuses a validation that is not optional of a target analysed for it, past an optional one (defect: a dependency's validation not run)" {
    try expect(&.{ "--build", "//pkg:uses_must" }, .{ .exact = "exit 3\nout:\nerr:\nroot//pkg:uses_must (<unspecified>): its build runs an action (the validation `fmt` of `root//pkg:must (<unspecified>)`), and this command runs none\n" });
}

test "analyze: a failing analysis names the target, its rule and implementation, then the interpreter's error, and exits 1; a dependant is not analysed (defect: an unnamed failure)" {
    try expect(&.{ "//bad:on_f", "//pkg:leaf" }, .{ .parts = &.{ "exit 1\nout:\nerr:\nroot//bad:f (<unspecified>): rule `failing`, implementation `_fail` at ", "defs.bzl:", "failed at ", ": fail: boom\nerror: fail: boom\n" } });
}

test "analyze: one of a package's targets incompatible with the platform is left out, and said; named, it is refused (defect: an incompatible target analysed)" {
    try expect(&.{ "//compat:", "--target-platforms", "exec" }, .{ .parts = &.{ "exit 0\nout:\nroot//compat:d (", "\nerr:\nSkipped 1 incompatible targets:\n  root//compat:c (" } });
    try expect(&.{ "--target-platforms=//cfg:exec", "//compat:c" }, .{ .parts = &.{ "exit 1\nout:\nerr:\n", "root//compat:c" } });
}

test "analyze: a pattern, a platform or RULES.toml it cannot read is refused with exit 1 (defect: a crash, or exit 0)" {
    try expect(&.{"//pkg:nope"}, .{ .parts = &.{ "exit 1\nout:\nerr:\n", "nope" } });
    try expect(&.{"//pkg/..."}, .{ .exact = "exit 1\nout:\nerr:\nanalyze: the recursive pattern `//pkg/...` is not taken: give a target or a package\n" });
    try expect(&.{ "--target-platforms", "//cfg:nowhere", "//pkg:leaf" }, .{ .parts = &.{ "exit 1\nout:\nerr:\n", "nowhere" } });
    try expect(&.{ "--target-platforms", "nocell//cfg:linux", "//pkg:leaf" }, .{ .parts = &.{ "exit 1\nout:\nerr:\n--target-platforms `nocell//cfg:linux`: " } });
    try expect(&.{"nocell//pkg:leaf"}, .{ .parts = &.{ "exit 1\nout:\nerr:\nError parsing target pattern `nocell//pkg:leaf`: " } });
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expect(std.mem.startsWith(u8, try analysed(a, files[1..], &.{"//pkg:leaf"}), "exit 1\nout:\nerr:\ncannot read RULES.toml: "));
    const bad_rules = [_][2][]const u8{.{ "RULES.toml", "[cells\n" }};
    try t.expect(std.mem.startsWith(u8, try analysed(a, &bad_rules, &.{"//pkg:leaf"}), "exit 1\nout:\nerr:\n"));
    const bad_cell = [_][2][]const u8{.{ "RULES.toml", "[cells]\nroot = \".\"\nRoot = \".\"\n" }};
    try t.expect(std.mem.startsWith(u8, try analysed(a, &bad_cell, &.{"//pkg:leaf"}), "exit 1\nout:\nerr:\n"));
    const no_root = [_][2][]const u8{.{ "RULES.toml", "[cells]\nother = \"o\"\n" }};
    const got_no_root = try analysed(a, &no_root, &.{"//pkg:leaf"});
    try t.expect(std.mem.startsWith(u8, got_no_root, "exit 1\nout:\nerr:\n") and std.mem.indexOf(u8, got_no_root, "No cell name for the root path") != null);
}

test "analyze: a usage error is its reason and the usage, with exit 2 (defect: a flag taken as a pattern)" {
    const usage = command.usage_text;
    try expect(&.{}, .{ .exact = "exit 2\nout:\nerr:\ngive at least one PATTERN\n" ++ usage });
    try expect(&.{ "-c", "a.b=c", "//pkg:leaf" }, .{ .exact = "exit 2\nout:\nerr:\nunknown flag -c\n" ++ usage });
    try expect(&.{ "//pkg:leaf", "--target-platforms" }, .{ .exact = "exit 2\nout:\nerr:\nno value for --target-platforms\n" ++ usage });
    try expect(&.{ "--target-platforms=linux", "--target-platforms", "exec", "//pkg:leaf" }, .{ .exact = "exit 2\nout:\nerr:\n--target-platforms given twice\n" ++ usage });
}

test "analyze: run frees what it made, and says why it stopped when memory or a stream fails (defect: a leak, or a silent exit)" {
    // The tree's files live in an arena of their own; what `run` makes is from `t.allocator`, which checks it is all freed.
    var files_arena = std.heap.ArenaAllocator.init(t.allocator);
    defer files_arena.deinit();
    var mem = try tree.MemTree.init(files_arena.allocator());
    for (files) |f| try mem.addFile(f[0], f[1]);
    var out: Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    var err: Writer.Allocating = .init(t.allocator);
    defer err.deinit();
    try t.expectEqual(command.exit_ok, command.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = mem.tree() }, &.{"//pkg:top"}));
    try t.expectStringStartsWith(out.written(), "root//pkg:top (<unspecified>): ");

    err.clearRetainingCapacity();
    var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = failing.allocator(), .out = &out.writer, .err = &err.writer, .tree = mem.tree() }, &.{"//pkg:top"}));
    try t.expectEqualStrings("cannot analyse the targets: OutOfMemory\n", err.written());

    err.clearRetainingCapacity();
    try t.expectEqual(command.exit_actions, command.runBuild(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = mem.tree() }, &.{"//pkg:o"}));
    try t.expectStringStartsWith(err.written(), "root//pkg:o (<unspecified>): its build runs an action");

    err.clearRetainingCapacity();
    var none: [0]u8 = undefined;
    var full: Writer = .fixed(&none);
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = t.allocator, .out = &full, .err = &err.writer, .tree = mem.tree() }, &.{"//pkg:top"}));
    try t.expectEqualStrings("cannot analyse the targets: WriteFailed\n", err.written());

    // A stream that takes the text but cannot pass it on fails when the run flushes it: the output, then the error stream (which
    // holds the note of a skipped target).
    var out_buf: [1024]u8 = undefined;
    var late_out: Writer = .{ .vtable = Writer.failing.vtable, .buffer = &out_buf };
    err.clearRetainingCapacity();
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = t.allocator, .out = &late_out, .err = &err.writer, .tree = mem.tree() }, &.{"//pkg:top"}));
    try t.expectEqualStrings("cannot analyse the targets: WriteFailed\n", err.written());
    var err_buf: [1024]u8 = undefined;
    var late_err: Writer = .{ .vtable = Writer.failing.vtable, .buffer = &err_buf };
    out.clearRetainingCapacity();
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &late_err, .tree = mem.tree() }, &.{ "//compat:", "--target-platforms", "exec" }));
    try t.expectStringStartsWith(late_err.buffered(), "Skipped 1 incompatible targets:\n");

    // An error stream that refuses the message still leaves the exit status.
    var refusing = std.Io.Writer.failing;
    try t.expectEqual(command.exit_fail, command.run(.{ .gpa = t.allocator, .out = &full, .err = &refusing, .tree = mem.tree() }, &.{"//pkg:top"}));
}

const Stream = enum { out, err };

/// Runs `argv` over `over` once with streams that take everything, then once for each length short of what `stream` took, that stream
/// a fixed buffer of that length: each run must stop with exit 1 when a write does not fit.
fn expectStreamFails(over: []const [2][]const u8, argv: []const []const u8, build: bool, stream: Stream) !void {
    var files_arena = std.heap.ArenaAllocator.init(t.allocator);
    defer files_arena.deinit();
    var mem = try tree.MemTree.init(files_arena.allocator());
    for (over) |f| try mem.addFile(f[0], f[1]);
    const runner: *const fn (command.Io, []const []const u8) u8 = if (build) &command.runBuild else &command.run;
    var out: Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    var err: Writer.Allocating = .init(t.allocator);
    defer err.deinit();
    _ = runner(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = mem.tree() }, argv);
    const full = if (stream == .out) out.written().len else err.written().len;
    try t.expect(full > 0);
    for (0..full) |cap| {
        const buf = try t.allocator.alloc(u8, cap);
        defer t.allocator.free(buf);
        var small: Writer = .fixed(buf);
        var other: Writer.Allocating = .init(t.allocator);
        defer other.deinit();
        const io: command.Io = .{
            .gpa = t.allocator,
            .out = if (stream == .out) &small else &other.writer,
            .err = if (stream == .err) &small else &other.writer,
            .tree = mem.tree(),
        };
        try t.expectEqual(command.exit_fail, runner(io, argv));
    }
}

test "analyze: a stream that fills up part way through any text the run writes ends the run with exit 1 (defect: a write error ignored)" {
    // The providers' lines; then on the error stream: the usage, a refusal, a failing analysis, RULES.toml unread, refused, and with no
    // root cell (which the label resolver refuses), the note of a skipped target, and a build that would run an action.
    try expectStreamFails(&files, &.{ "//pkg:top", "//pkg:leaf" }, false, .out);
    try expectStreamFails(&files, &.{}, false, .err);
    try expectStreamFails(&files, &.{"//pkg:nope"}, false, .err);
    try expectStreamFails(&files, &.{"//bad:on_f"}, false, .err);
    try expectStreamFails(files[1..], &.{"//pkg:leaf"}, false, .err);
    const bad_rules = [_][2][]const u8{.{ "RULES.toml", "[cells\n" }};
    try expectStreamFails(&bad_rules, &.{"//pkg:leaf"}, false, .err);
    const no_root = [_][2][]const u8{.{ "RULES.toml", "[cells]\nother = \"o\"\n" }};
    try expectStreamFails(&no_root, &.{"//pkg:leaf"}, false, .err);
    try expectStreamFails(&files, &.{ "//compat:", "--target-platforms", "exec" }, false, .err);
    try expectStreamFails(&files, &.{"//pkg:o"}, true, .err);
}
