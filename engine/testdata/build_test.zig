//! The harness's build (build.zig) over a repository in memory and the fake sandbox: what it builds and keeps, what it writes for a
//! failed command, a failed analysis and each refusal, its flags, a sandbox that cannot open or run, and every allocation's failure.

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const build = @import("build.zig");
const engine = @import("engine.zig");
const kit = @import("kit_test.zig");
const job = @import("job");
const executor = job.executor;
const graph = @import("buck2_graph").graph;
const query = @import("query");
const sandboxes = @import("sandboxes.zig");
const store = @import("store");
const tree = @import("tree");
const ac = store.ac_record;

const rules_toml =
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
;

const prelude_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\constraint_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {})
    \\constraint_value = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_setting": attrs.dep(providers = [ConstraintSettingInfo]),
    \\})
    \\platform = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),
    \\})
    \\
;

const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

/// `w` writes its text (executable or not); `cp` copies its dependency's default output with the toolbox's `cp`; `cmd` runs its
/// command with its output last; `srcs` gives its sources; `dir` a directory of its dependency's output, `link` a link to it; `again`
/// gives on its dependency's default output, `part` the file `x.txt` inside it; `failing` fails its analysis.
const defs_bzl =
    \\def _w(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.write("w.txt", ctx.attrs.text, is_executable = ctx.attrs.x))]
    \\
    \\w = rule(impl = _w, attrs = {"text": attrs.string(), "x": attrs.bool(default = False)})
    \\
    \\def _cp(ctx):
    \\    o = ctx.actions.declare_output("copy.txt")
    \\    ctx.actions.run(cmd_args("cp", ctx.attrs.src[DefaultInfo].default_outputs[0], o.as_output()), category = "cp")
    \\    return [DefaultInfo(default_output = o)]
    \\
    \\cp = rule(impl = _cp, attrs = {"src": attrs.dep()})
    \\
    \\def _cmd(ctx):
    \\    o = ctx.actions.declare_output("out.txt")
    \\    ctx.actions.run(cmd_args(ctx.attrs.cmd, o.as_output()), category = "cmd", identifier = ctx.label.name)
    \\    return [DefaultInfo(default_output = o)]
    \\
    \\cmd = rule(impl = _cmd, attrs = {"cmd": attrs.list(attrs.string())})
    \\
    \\def _srcs(ctx):
    \\    return [DefaultInfo(default_outputs = ctx.attrs.srcs)]
    \\
    \\srcs = rule(impl = _srcs, attrs = {"srcs": attrs.list(attrs.source())})
    \\
    \\def _dir(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.copied_dir("d", {"x.txt": ctx.attrs.src[DefaultInfo].default_outputs[0]}))]
    \\
    \\dir = rule(impl = _dir, attrs = {"src": attrs.dep()})
    \\
    \\def _link(ctx):
    \\    return [DefaultInfo(default_output = ctx.actions.symlink_file("l", ctx.attrs.src[DefaultInfo].default_outputs[0]))]
    \\
    \\link = rule(impl = _link, attrs = {"src": attrs.dep()})
    \\
    \\def _again(ctx):
    \\    return [DefaultInfo(default_output = ctx.attrs.src[DefaultInfo].default_outputs[0])]
    \\
    \\again = rule(impl = _again, attrs = {"src": attrs.dep()})
    \\
    \\def _part(ctx):
    \\    return [DefaultInfo(default_output = ctx.attrs.src[DefaultInfo].default_outputs[0].project("x.txt"))]
    \\
    \\part = rule(impl = _part, attrs = {"src": attrs.dep()})
    \\
    \\def _failing(ctx):
    \\    fail("boom")
    \\
    \\failing = rule(impl = _failing, attrs = {})
    \\
;

const files = [_][2][]const u8{
    .{ "RULES.toml", rules_toml },
    .{ "prelude/prelude.bzl", prelude_bzl },
    .{ "cfg/RULES", cfg_build },
    .{ "defs.bzl", defs_bzl },
    .{ "ok/RULES", "load(\"//:defs.bzl\", \"cp\", \"w\")\nw(name = \"w\", text = \"hello\\n\", x = True)\ncp(name = \"copy\", src = \":w\")\n" },
    .{ "kinds/RULES", "load(\"//:defs.bzl\", \"dir\", \"link\", \"srcs\", \"w\")\nw(name = \"w\", text = \"x\")\nsrcs(name = \"s\", srcs = [\"a.txt\"])\ndir(name = \"d\", src = \":w\")\nlink(name = \"l\", src = \":w\")\n" },
    .{ "kinds/a.txt", "a" },
    .{ "given/RULES", "load(\"//:defs.bzl\", \"again\", \"dir\", \"part\", \"w\")\nw(name = \"w\", text = \"given\")\nagain(name = \"again\", src = \":w\")\ndir(name = \"d\", src = \":w\")\npart(name = \"part\", src = \":d\")\n" },
    .{ "bad/RULES", "load(\"//:defs.bzl\", \"cmd\", \"cp\", \"failing\")\ncmd(name = \"nope\", cmd = [\"cp\", \"nope\"])\ncmd(name = \"false\", cmd = [\"false\"])\nfailing(name = \"f\")\ncp(name = \"on_f\", src = \":f\")\n" },
    .{ "compat/RULES", "load(\"//:defs.bzl\", \"w\")\nw(name = \"c\", text = \"c\", target_compatible_with = [\"//cfg:linux_os\"])\nw(name = \"d\", text = \"d\")\n" },
};

const Ran = struct { code: u8, out: []const u8, err: []const u8, built: *build.Built };

/// `build argv` over `files` (and `over`, replacing or adding files), its actions in the sandbox `opener` opens.
fn built(a: Allocator, over: []const [2][]const u8, argv: []const []const u8, opener: build.Opener) !Ran {
    var all: std.ArrayList([2][]const u8) = .empty;
    for (files) |f| {
        for (over) |o| {
            if (std.mem.eql(u8, o[0], f[0])) break;
        } else try all.append(a, f);
    }
    try all.appendSlice(a, over);
    const m = try kit.memTree(a, all.items);
    var out: Writer.Allocating = .init(a);
    var err: Writer.Allocating = .init(a);
    const b = try a.create(build.Built);
    b.* = .{ .a = a };
    const code = build.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = m.tree(), .sandbox = opener, .built = b }, argv);
    return .{ .code = code, .out = out.written(), .err = err.written(), .built = b };
}

test "build: a target is built after its dependency, its command run in the sandbox; nothing is written, its default output kept with its mode" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try built(a, &.{}, &.{"//ok:copy"}, engine.fake_opener);
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(build.exit_ok, r.code);
    try t.expectEqualStrings("", r.out);
    try t.expectEqualStrings("root", r.built.root);
    // Only the target the pattern gave is kept, by its unconfigured label.
    try t.expectEqual(@as(usize, 1), r.built.made.items.len);
    const m = (try r.built.find(a, "//ok:copy")).?;
    try t.expectEqualStrings("root//ok:copy", m.label);
    try t.expectEqual(@as(usize, 1), m.outputs.len);
    try t.expectEqualStrings("hello\n", m.outputs[0].what.file.bytes);
    try t.expectEqual(@as(u12, 0o755), m.outputs[0].what.file.mode);
    try t.expect(try r.built.find(a, "root//ok:w") == null);
}

test "build: a package's targets are each built once; a source is no default output; a directory and a link are kept as such" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try built(a, &.{}, &.{ "//kinds:", "//kinds:w" }, engine.fake_opener);
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(build.exit_ok, r.code);
    try t.expectEqual(@as(usize, 4), r.built.made.items.len);
    try t.expectEqual(@as(usize, 0), (try r.built.find(a, "//kinds:s")).?.outputs.len);
    try t.expect((try r.built.find(a, "//kinds:d")).?.outputs[0].what == .directory);
    try t.expect((try r.built.find(a, "//kinds:l")).?.outputs[0].what == .symlink);
    try t.expectEqual(@as(u12, 0o644), (try r.built.find(a, "//kinds:w")).?.outputs[0].what.file.mode);
}

test "build: a default output a dependency made is kept as the dependency's; one inside a directory output is kept as inside it (defect: a build that crashed on either)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try built(a, &.{}, &.{ "//given:again", "//given:part" }, engine.fake_opener);
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(build.exit_ok, r.code);
    try t.expectEqualStrings("given", (try r.built.find(a, "//given:again")).?.outputs[0].what.file.bytes);
    const part = (try r.built.find(a, "//given:part")).?.outputs[0];
    try t.expect(part.what == .inside);
    try t.expect(std.mem.endsWith(u8, part.path, "/x.txt"));
}

test "outputAt: a path a record holds is what it is, a path below a directory output is inside it; any other path, or a file whose bytes the store lacks, is error.OutputNotMade" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var ms: query.write_graph.MemoryStore = .{ .a = a };
    const blob = try store.records.put_blob(ms.store(), "abc");
    // Bytes of another store: the record names them, the build's store lacks them.
    var other: query.write_graph.MemoryStore = .{ .a = a };
    const lost = try store.records.put_blob(other.store(), "lost");
    const outputs = [_]ac.Output{
        .{ .path = "o/d", .what = .{ .directory = ac.empty_sha256 } },
        .{ .path = "o/f", .what = .{ .file = .{ .mode = 0o755, .blob = blob } } },
        .{ .path = "o/gone", .what = .{ .file = .{ .mode = 0o644, .blob = lost } } },
        .{ .path = "o/l", .what = .{ .symlink = "f" } },
    };
    const records = [_][]const ac.Output{ &.{}, &outputs };
    const f = try build.outputAt(a, ms.store(), &records, "o/f");
    try t.expectEqualStrings("abc", f.file.bytes);
    try t.expectEqual(@as(u12, 0o755), f.file.mode);
    try t.expect(try build.outputAt(a, ms.store(), &records, "o/d") == .directory);
    try t.expectEqualStrings("f", (try build.outputAt(a, ms.store(), &records, "o/l")).symlink);
    try t.expect(try build.outputAt(a, ms.store(), &records, "o/d/x/y") == .inside);
    // A sibling whose name starts with the directory's is not inside it, nor is a path below a file.
    try t.expectError(error.OutputNotMade, build.outputAt(a, ms.store(), &records, "o/dx"));
    try t.expectError(error.OutputNotMade, build.outputAt(a, ms.store(), &records, "o/f/x"));
    try t.expectError(error.OutputNotMade, build.outputAt(a, ms.store(), &records, "o"));
    try t.expectError(error.OutputNotMade, build.outputAt(a, ms.store(), &records, "o/gone"));
}

test "build: a command that fails is Buck2's action failure, with its logs, then BUILD FAILED; nothing is kept (defect: a failed command passed)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try built(a, &.{}, &.{"//bad:nope"}, engine.fake_opener);
    try t.expectEqual(build.exit_fail, r.code);
    try t.expectStringStartsWith(r.err, "Action failed: root//bad:nope (<unspecified>) (");
    try t.expect(std.mem.endsWith(u8, r.err, ")\nLocal command returned non-zero exit code 1\nstderr:\ncp: cannot stat 'nope': No such file or directory\nBUILD FAILED\nFailed to build 'root//bad:nope (<unspecified>)'\n"));
    try t.expectEqual(@as(usize, 0), r.built.made.items.len);
    // A command with no output writes no log.
    const f = try built(a, &.{}, &.{"//bad:false"}, engine.fake_opener);
    try t.expectEqual(build.exit_fail, f.code);
    try t.expect(std.mem.endsWith(u8, f.err, ")\nLocal command returned non-zero exit code 1\nBUILD FAILED\nFailed to build 'root//bad:false (<unspecified>)'\n"));
}

test "build: a failed analysis is the job's message and Buck2's `error:` diagnostic, of the dependency when it is the dependency's" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try built(a, &.{}, &.{"//bad:on_f"}, engine.fake_opener);
    try t.expectEqual(build.exit_fail, r.code);
    try t.expectStringStartsWith(r.err, "root//bad:f (<unspecified>): ");
    try t.expect(std.mem.indexOf(u8, r.err, "\nerror: fail: boom") != null);
    try t.expect(std.mem.endsWith(u8, r.err, "\nBUILD FAILED\nFailed to build 'root//bad:f (<unspecified>)'\n"));
}

test "build: --target-platforms by name or label configures each target; an incompatible target of a package is skipped and said" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const named = try built(a, &.{}, &.{ "//compat:", "--target-platforms", "exec" }, engine.fake_opener);
    try t.expectEqual(build.exit_ok, named.code);
    try t.expectStringStartsWith(named.err, "Skipped 1 incompatible targets:\n  root//compat:c (root//cfg:exec#");
    try t.expectEqual(@as(usize, 1), named.built.made.items.len);
    try t.expectEqualStrings("d", (try named.built.find(a, "//compat:d")).?.outputs[0].what.file.bytes);
    const label = try built(a, &.{}, &.{ "--target-platforms=//cfg:linux", "//compat:c" }, engine.fake_opener);
    try t.expectEqualStrings("", label.err);
    try t.expectEqual(build.exit_ok, label.code);
    try t.expectEqualStrings("c", (try label.built.find(a, "root//compat:c")).?.outputs[0].what.file.bytes);
}

test "build: a pattern, a platform or a target that is none, and a recursive pattern, are refused: exit 1, the refusal written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // `whole`: the refusal is the whole error stream.
    const cases = [_]struct { argv: []const []const u8, starts: []const u8, whole: bool = false }{
        .{ .argv = &.{"//ok:a:b"}, .starts = "Error parsing target pattern `//ok:a:b`: " },
        .{ .argv = &.{"//..."}, .starts = "build: the recursive pattern `//...` is not taken: give a target or a package\n" },
        .{ .argv = &.{ "//ok:w", "--target-platforms", "//cfg:a:b" }, .starts = "--target-platforms `//cfg:a:b`: " },
        .{ .argv = &.{"//ok:nope"}, .starts = "Unknown target `nope` from package `root//ok`.\n", .whole = true },
    };
    for (cases) |c| {
        const r = try built(a, &.{}, c.argv, engine.fake_opener);
        try t.expectEqual(build.exit_fail, r.code);
        if (c.whole) try t.expectEqualStrings(c.starts, r.err) else try t.expectStringStartsWith(r.err, c.starts);
    }
}

test "build: the repository's RULES.toml missing or refused is exit 1 with why" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bad = try built(a, &.{.{ "RULES.toml", "[cells\n" }}, &.{"//ok:w"}, engine.fake_opener);
    try t.expectEqual(build.exit_fail, bad.code);
    try t.expectStringStartsWith(bad.err, "RULES.toml");
    var out: Writer.Allocating = .init(a);
    var err: Writer.Allocating = .init(a);
    const empty = try kit.memTree(a, &.{.{ "x", "" }});
    try t.expectEqual(build.exit_fail, build.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = empty.tree(), .sandbox = engine.fake_opener }, &.{"//:x"}));
    try t.expectStringStartsWith(err.written(), "cannot read RULES.toml: ");
}

test "build: no pattern, an unknown flag, --target-platforms without a value or given twice: exit 2 with the usage" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_]struct { argv: []const []const u8, why: []const u8 }{
        .{ .argv = &.{}, .why = "give at least one PATTERN" },
        .{ .argv = &.{ "//ok:w", "--show-output" }, .why = "unknown flag --show-output" },
        .{ .argv = &.{ "//ok:w", "--target-platforms" }, .why = "no value for --target-platforms" },
        .{ .argv = &.{ "--target-platforms=exec", "//ok:w", "--target-platforms", "linux" }, .why = "--target-platforms given twice" },
    };
    for (cases) |c| {
        const r = try built(a, &.{}, c.argv, engine.fake_opener);
        try t.expectEqual(build.exit_usage, r.code);
        try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ c.why, "\n", build.usage_text }), r.err);
    }
}

/// A sandbox that cannot be opened, or whose every run answers `finished` or fails with `error.Boom`.
const Scripted = struct {
    open_fails: bool = false,
    finished: ?executor.Finished = null,

    fn opener(s: *Scripted) build.Opener {
        return .{ .ctx = s, .open = open };
    }

    fn open(ctx: *anyopaque, _: Allocator, _: graph.ObjectStore) anyerror!executor.Sandbox {
        const s: *Scripted = @ptrCast(@alignCast(ctx));
        if (s.open_fails) return error.NoLinuxSandbox;
        return .{ .ctx = s, .vtable = &.{ .run = run } };
    }

    fn run(ctx: *anyopaque, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        const s: *Scripted = @ptrCast(@alignCast(ctx));
        var f = s.finished orelse return error.Boom;
        f.outputs = try a.alloc(executor.Produced, req.outputs.len);
        for (@constCast(f.outputs)) |*o| o.* = .missing;
        return f;
    }
};

test "build: a sandbox that cannot open or run is the build's error, exit 4 with its name, never a failure of the build (defect: a sandbox's error read as a failed command)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var closed: Scripted = .{ .open_fails = true };
    const c = try built(a, &.{}, &.{"//ok:w"}, closed.opener());
    try t.expectEqual(build.exit_error, c.code);
    try t.expectEqualStrings("cannot open the sandbox: NoLinuxSandbox\n", c.err);
    var boom: Scripted = .{};
    const b = try built(a, &.{}, &.{"//ok:copy"}, boom.opener());
    try t.expectEqual(build.exit_error, b.code);
    try t.expectEqualStrings("cannot build root//ok:copy (<unspecified>): SandboxFailed (Boom) in the step actions (action cp)\n", b.err);
}

test "build: an error of the job names the step, and the sandbox's own error and the action only when the job gave them" {
    var w: std.Io.Writer.Allocating = .init(t.allocator);
    defer w.deinit();
    try build.jobError(&w.writer, "root//p:t (<unspecified>)", error.SandboxFailed, .{ .step = "actions", .action = "cp", .sandbox = error.SpawnFailed });
    try t.expectEqualStrings("cannot build root//p:t (<unspecified>): SandboxFailed (SpawnFailed) in the step actions (action cp)\n", w.written());
    w.clearRetainingCapacity();
    try build.jobError(&w.writer, "root//p:t (<unspecified>)", error.NotFound, .{ .step = "probe" });
    try t.expectEqualStrings("cannot build root//p:t (<unspecified>): NotFound in the step probe\n", w.written());
}

test "build: a command killed by a signal or past its timeout is said as Buck2 says it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var killed: Scripted = .{ .finished = .{ .status = .{ .signaled = 9 }, .stdout = "partial", .outputs = &.{} } };
    const k = try built(a, &.{}, &.{"//bad:false"}, killed.opener());
    try t.expectEqual(build.exit_fail, k.code);
    try t.expect(std.mem.endsWith(u8, k.err, ")\nLocal command was killed by signal 9\nstdout:\npartial\nBUILD FAILED\nFailed to build 'root//bad:false (<unspecified>)'\n"));
    var late: Scripted = .{ .finished = .{ .status = .timed_out, .outputs = &.{} } };
    const l = try built(a, &.{}, &.{"//bad:false"}, late.opener());
    try t.expectEqual(build.exit_fail, l.code);
    try t.expect(std.mem.endsWith(u8, l.err, ")\nLocal command timed out\nBUILD FAILED\nFailed to build 'root//bad:false (<unspecified>)'\n"));
}

/// One build the sweep below runs: `files` with `over`, `argv`, in the sandbox `opener` opens.
const Swept = struct {
    over: []const [2][]const u8 = &.{},
    argv: []const []const u8,
    opener: build.Opener = engine.fake_opener,
    /// Every file but `RULES.toml` instead of `files` with `over`.
    no_rules: bool = false,
};

/// What one run of `build.runIn` answered, made in `a`.
const Answer = struct { code: u8, out: []const u8, err: []const u8, made: []const build.Made };

fn answer(a: Allocator, m: tree.Tree, s: Swept) !Answer {
    var out: Writer.Allocating = .init(a);
    var err: Writer.Allocating = .init(a);
    var b: build.Built = .{ .a = a };
    const code = try build.runIn(a, .{ .gpa = a, .out = &out.writer, .err = &err.writer, .tree = m, .sandbox = s.opener, .built = &b }, s.argv);
    return .{ .code = code, .out = out.written(), .err = err.written(), .made = b.made.items };
}

fn treeOf(a: Allocator, s: Swept) !tree.Tree {
    var all: std.ArrayList([2][]const u8) = .empty;
    for (files) |f| {
        if (s.no_rules and std.mem.eql(u8, f[0], "RULES.toml")) continue;
        for (s.over) |o| {
            if (std.mem.eql(u8, o[0], f[0])) break;
        } else try all.append(a, f);
    }
    try all.appendSlice(a, s.over);
    return (try kit.memTree(a, all.items)).tree();
}

test "build: under each allocation's failure in turn a build is out of memory or a failed write, and the first run with memory enough answers as one that had all it needs: the exit, both streams, the outputs kept (defect: a failure taken for another answer)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var closed: Scripted = .{ .open_fails = true };
    var boom: Scripted = .{};
    var killed: Scripted = .{ .finished = .{ .status = .{ .signaled = 9 }, .stdout = "partial", .stderr = "no newline", .outputs = &.{} } };
    var late: Scripted = .{ .finished = .{ .status = .timed_out, .outputs = &.{} } };
    const builds = [_]Swept{
        .{ .argv = &.{ "//ok:copy", "//kinds:", "//given:part", "//given:again" } },
        .{ .argv = &.{"//bad:nope"} },
        .{ .argv = &.{"//bad:on_f"} },
        .{ .argv = &.{ "//compat:", "--target-platforms", "exec" } },
        .{ .argv = &.{ "//ok:w", "--show-output" } },
        .{ .argv = &.{"//ok:a:b"} },
        .{ .argv = &.{"//ok:nope"} },
        .{ .argv = &.{ "//ok:w", "--target-platforms", "//cfg:a:b" } },
        .{ .argv = &.{"//ok:w"}, .over = &.{.{ "RULES.toml", "[cells\n" }} },
        .{ .argv = &.{"//ok:w"}, .over = &.{.{ "RULES.toml", "globals = \"prelude/prelude.bzl\"\n\n[cells]\nother = \"other\"\n" }} },
        .{ .argv = &.{"//ok:w"}, .no_rules = true },
        .{ .argv = &.{"//ok:w"}, .opener = closed.opener() },
        .{ .argv = &.{"//ok:copy"}, .opener = boom.opener() },
        .{ .argv = &.{"//bad:false"}, .opener = killed.opener() },
        .{ .argv = &.{"//bad:false"}, .opener = late.opener() },
    };
    for (builds) |s| {
        const m = try treeOf(a, s);
        const want = try answer(a, m, s);
        var fa = kit.Failing.init();
        defer fa.deinit();
        while (fa.i < 1_000_000) {
            const got = answer(fa.allocator(), m, s) catch |e| {
                try t.expect(e == error.OutOfMemory or e == error.WriteFailed);
                continue;
            };
            try t.expectEqual(want.code, got.code);
            try t.expectEqualStrings(want.out, got.out);
            try t.expectEqualStrings(want.err, got.err);
            try t.expectEqual(want.made.len, got.made.len);
            for (want.made, got.made) |w, g| {
                try t.expectEqualStrings(w.label, g.label);
                try t.expectEqual(w.outputs.len, g.outputs.len);
                for (w.outputs, g.outputs) |wo, go| try t.expectEqualStrings(wo.path, go.path);
            }
            break;
        } else return error.TestNeverHadMemoryEnough;
    }
}

/// The error stream of a build that fails its `k`th write (counted from 0): every write before it is kept in `got`, whole.
const FailAt = struct {
    a: Allocator,
    k: usize,
    calls: usize = 0,
    got: std.ArrayList(u8) = .empty,
    empty: [0]u8 = .{},
    w: Writer = undefined,

    fn init(f: *FailAt) *Writer {
        // No buffer: each write of the build reaches `drain`, one call each.
        f.w = .{ .vtable = &.{ .drain = drain }, .buffer = &f.empty };
        return &f.w;
    }

    fn drain(w: *Writer, data: []const []const u8, splat: usize) Writer.Error!usize {
        const f: *FailAt = @alignCast(@fieldParentPtr("w", w));
        if (f.calls == f.k) return error.WriteFailed;
        f.calls += 1;
        var n: usize = 0;
        for (data[0 .. data.len - 1]) |d| {
            f.got.appendSlice(f.a, d) catch return error.WriteFailed;
            n += d.len;
        }
        for (0..splat) |_| {
            f.got.appendSlice(f.a, data[data.len - 1]) catch return error.WriteFailed;
            n += data[data.len - 1].len;
        }
        return n;
    }
};

/// RULES.toml with a platform whose target is no label.
const bad_platform_rules =
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\
    \\[platforms]
    \\bad = "root//cfg:a:b"
    \\
;

test "build: a platform RULES.toml names whose target is no label is refused, naming the platform: exit 1 (defect: the refusal taken for a platform)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try built(a, &.{.{ "RULES.toml", bad_platform_rules }}, &.{ "//ok:w", "--target-platforms", "bad" }, engine.fake_opener);
    try t.expectEqual(build.exit_fail, r.code);
    try t.expectStringStartsWith(r.err, "RULES.toml: the platform `bad`: ");
}

test "build: a write of the error stream that fails, at each write in turn, ends the build with error.WriteFailed after the writes before it, and with no failed write the build answers as it does (defect: a failed write ignored, or the build answered as if it was written)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var boom: Scripted = .{};
    var killed: Scripted = .{ .finished = .{ .status = .{ .signaled = 9 }, .stdout = "partial", .stderr = "no newline", .outputs = &.{} } };
    var late: Scripted = .{ .finished = .{ .status = .timed_out, .outputs = &.{} } };
    const builds = [_]Swept{
        .{ .argv = &.{"//bad:on_f"} },
        .{ .argv = &.{"//bad:false"} },
        .{ .argv = &.{"//bad:false"}, .opener = killed.opener() },
        .{ .argv = &.{"//bad:false"}, .opener = late.opener() },
        .{ .argv = &.{"//ok:copy"}, .opener = boom.opener() },
        .{ .argv = &.{ "//compat:", "--target-platforms", "exec" } },
        .{ .argv = &.{ "//ok:w", "--target-platforms", "bad" }, .over = &.{.{ "RULES.toml", bad_platform_rules }} },
    };
    for (builds) |s| {
        const m = try treeOf(a, s);
        const want = try answer(a, m, s);
        try t.expect(want.err.len != 0);
        var k: usize = 0;
        while (k < 10_000) : (k += 1) {
            var f: FailAt = .{ .a = a, .k = k };
            var out: Writer.Allocating = .init(a);
            var b: build.Built = .{ .a = a };
            const got = build.runIn(a, .{ .gpa = a, .out = &out.writer, .err = f.init(), .tree = m, .sandbox = s.opener, .built = &b }, s.argv);
            if (got) |code| {
                try t.expectEqual(want.code, code);
                try t.expectEqualStrings(want.err, f.got.items);
                break;
            } else |e| {
                try t.expectEqual(error.WriteFailed, e);
                try t.expectEqual(k, f.calls);
                try t.expectStringStartsWith(want.err, f.got.items);
            }
        } else return error.TestNeverWroteAll;
        // Every write was failed once before the build wrote all of it.
        try t.expect(k > 0);
    }
}

test "build: a repository whose RULES.toml names no root cell is exit 1, the resolver's refusal written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try built(a, &.{.{ "RULES.toml", "globals = \"prelude/prelude.bzl\"\n\n[cells]\nother = \"other\"\n" }}, &.{"//ok:w"}, engine.fake_opener);
    try t.expectEqual(build.exit_fail, r.code);
    try t.expectEqualStrings("No cell name for the root path, add an entry for `.`\n", r.err);
}

test "build: an error of the machine is exit 4 and written; a write or a flush that fails is not the build's answer" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    const m = try kit.memTree(arena.allocator(), &files);
    // Each stream holds one byte it cannot flush: the message does not fit, and each flush fails.
    var out_buf: [1]u8 = undefined;
    var err_buf: [1]u8 = undefined;
    var out: Writer = .{ .vtable = &.{ .drain = Writer.failingDrain }, .buffer = &out_buf, .end = 1 };
    var err: Writer = .{ .vtable = &.{ .drain = Writer.failingDrain }, .buffer = &err_buf, .end = 1 };
    try t.expectEqual(build.exit_error, build.run(.{ .gpa = failing.allocator(), .out = &out, .err = &err, .tree = m.tree(), .sandbox = engine.fake_opener }, &.{"//ok:w"}));
    var ok_out: Writer.Allocating = .init(t.allocator);
    defer ok_out.deinit();
    var ok_err: Writer.Allocating = .init(t.allocator);
    defer ok_err.deinit();
    var oom = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectEqual(build.exit_error, build.run(.{ .gpa = oom.allocator(), .out = &ok_out.writer, .err = &ok_err.writer, .tree = m.tree(), .sandbox = engine.fake_opener }, &.{"//ok:w"}));
    try t.expectEqualStrings("cannot build the targets: OutOfMemory\n", ok_err.written());
}

/// The fake sandbox with one more input than the command declares: `leak` (its path, its bytes), as an executor that gave a command an
/// undeclared file would.
const Leaky = struct {
    leak: [2][]const u8,
    fake: sandboxes.Fake = undefined,

    fn opener(l: *Leaky) build.Opener {
        return .{ .ctx = l, .open = open };
    }

    fn open(ctx: *anyopaque, _: Allocator, s: graph.ObjectStore) anyerror!executor.Sandbox {
        const l: *Leaky = @ptrCast(@alignCast(ctx));
        l.fake = .{ .store = s };
        return .{ .ctx = l, .vtable = &.{ .run = run } };
    }

    fn run(ctx: *anyopaque, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        const l: *Leaky = @ptrCast(@alignCast(ctx));
        const blob = try store.records.put_blob(l.fake.store, l.leak[1]);
        var more = req;
        more.inputs = try std.mem.concat(a, executor.Input, &.{ req.inputs, &.{.{ .path = l.leak[0], .mode = 0o644, .what = .{ .file = blob } }} });
        return l.fake.sandbox().run(a, more);
    }
};

test "build: a command sees only its declared inputs: a source of its package it does not declare is not there (defect: a sandbox or the executor gives a command an undeclared file)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const over = [_][2][]const u8{
        .{ "leak/RULES", "load(\"//:defs.bzl\", \"cmd\")\ncmd(name = \"reads\", cmd = [\"cp\", \"leak/secret.txt\"])\n" },
        .{ "leak/secret.txt", "secret\n" },
    };
    const r = try built(a, &over, &.{"//leak:reads"}, engine.fake_opener);
    try t.expectEqual(build.exit_fail, r.code);
    try t.expect(std.mem.endsWith(u8, r.err, ")\nLocal command returned non-zero exit code 1\nstderr:\ncp: cannot stat 'leak/secret.txt': No such file or directory\nBUILD FAILED\nFailed to build 'root//leak:reads (<unspecified>)'\n"));
    // The same build where the file leaks into the sandbox passes and copies it: the check above is what tells the two apart.
    var leaky: Leaky = .{ .leak = .{ "leak/secret.txt", "secret\n" } };
    const l = try built(a, &over, &.{"//leak:reads"}, leaky.opener());
    try t.expectEqualStrings("", l.err);
    try t.expectEqual(build.exit_ok, l.code);
    try t.expectEqualStrings("secret\n", (try l.built.find(a, "//leak:reads")).?.outputs[0].what.file.bytes);
}
