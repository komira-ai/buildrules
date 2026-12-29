//! The executor's refusals and errors (executor.zig), each by its name and the path it names: inputs the key refuses or the store lacks,
//! outputs missing, of the wrong kind or with an entry that cannot be stored, a sandbox that breaks its contract or fails; and two sweeps
//! over a set of scenarios, every allocation failing in turn and every store call failing in turn.
const std = @import("std");
const Allocator = std.mem.Allocator;
const ObjectStore = @import("buck2_graph").graph.ObjectStore;
const record = @import("actions").record;
const store = @import("store");
const records = store.records;
const executor = @import("executor.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// A `run` named `cc a.o` with one source input at `src/0` holding "int a;" (not stored), a file output `out/a.o` and a directory output
/// `out/d`.
fn runWithInput(a: Allocator) anyerror!executor.Action {
    const r = try kit.runRecord(a, "cc", "a.o", try a.dupe([]const u8, &.{ "/bin/cc", "a.c" }), 1, &.{ kit.out("out/a.o", .file), kit.out("out/d", .directory) });
    return .{ .record = r, .inputs = try a.dupe(executor.Input, &.{.{ .path = "src/0", .mode = 0o644, .what = .{ .file = kit.blobOf("int a;") } }}) };
}

fn stockInput(_: Allocator, s: ObjectStore) anyerror!void {
    _ = try records.put_blob(s, "int a;");
}

fn noStock(_: Allocator, _: ObjectStore) anyerror!void {}

test "failures: an input count unlike the record's and an input path the key refuses are refused by name, naming the action" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f: kit.Fake = .{ .behave = kit.echo };
    var failure: executor.Failure = .{};

    var act = try runWithInput(a);
    act.inputs = &.{};
    try t.expectError(error.InputsMismatch, executor.execute(a, act, m.store(), .shared, f.sandbox(), .{}, &failure));
    try t.expectEqualStrings("cc a.o", failure.action);

    act = try runWithInput(a);
    act.inputs = try a.dupe(executor.Input, &.{.{ .path = "/abs/a.c", .mode = 0o644, .what = .{ .symlink = "x" } }});
    try t.expectError(error.BadInputPath, executor.execute(a, act, m.store(), .shared, f.sandbox(), .{}, &failure));
    try t.expectEqualStrings("/abs/a.c", failure.path);
    try t.expectEqual(@as(usize, 0), f.runs);
}

test "failures: an input the store lacks is refused by its path before anything runs, a file below a directory input too" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f: kit.Fake = .{ .behave = kit.echo };
    var failure: executor.Failure = .{};

    try t.expectError(error.InputMissing, executor.execute(a, try runWithInput(a), m.store(), .shared, f.sandbox(), .{}, &failure));
    try t.expectEqualStrings("src/0", failure.path);

    const rec = try kit.folder(a, 0o755, &.{.{ .file = .{ .name = "f", .mode = 0o644, .bytes = "gone" } }});
    const key = store.tstr.keyOf(kit.sha(rec));
    try m.store().put_create_only(&key, rec);
    var act = try runWithInput(a);
    act.inputs = try a.dupe(executor.Input, &.{.{ .path = "src/d", .mode = 0o755, .what = .{ .directory = kit.sha(rec) } }});
    try t.expectError(error.InputMissing, executor.execute(a, act, m.store(), .shared, f.sandbox(), .{}, &failure));
    try t.expectEqualStrings("src/d/f", failure.path);
    try t.expectEqual(@as(usize, 0), f.runs);
}

/// A command that exits 0 and writes nothing.
fn writesNothing(_: *kit.Fake, a: Allocator, req: executor.Request) anyerror!executor.Finished {
    const outs = try a.alloc(executor.Produced, req.outputs.len);
    @memset(outs, .missing);
    return .{ .status = .{ .exited = 0 }, .outputs = outs };
}

/// A command that exits 0 and answers for no output.
fn answersNone(_: *kit.Fake, _: Allocator, _: executor.Request) anyerror!executor.Finished {
    return .{ .status = .{ .exited = 0 }, .outputs = &.{} };
}

/// A command whose one output is an empty directory.
fn givesDir(_: *kit.Fake, a: Allocator, _: executor.Request) anyerror!executor.Finished {
    return .{ .status = .{ .exited = 0 }, .outputs = try a.dupe(executor.Produced, &.{.{ .directory = .{ .entries = &.{} } }}) };
}

/// A command whose one output is a link to `target`.
fn givesLink(_: *kit.Fake, a: Allocator, _: executor.Request) anyerror!executor.Finished {
    return .{ .status = .{ .exited = 0 }, .outputs = try a.dupe(executor.Produced, &.{.{ .symlink = "target" }}) };
}

fn oneOutput(a: Allocator, o: record.Output) anyerror!executor.Action {
    return .{ .record = try kit.runRecord(a, "genrule", null, try a.dupe([]const u8, &.{"/bin/gen"}), 0, &.{o}), .inputs = &.{} };
}

test "failures: an output the command left unwritten, or a sandbox that answers for not every output, is refused and stores no record" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};

    var nothing: kit.Fake = .{ .behave = writesNothing };
    try t.expectError(error.OutputMissing, executor.execute(a, try runWithInputStocked(a, &m), m.store(), .shared, nothing.sandbox(), .{}, &failure));
    try t.expectEqualStrings("out/a.o", failure.path);
    var none: kit.Fake = .{ .behave = answersNone };
    try t.expectError(error.OutputsMismatch, executor.execute(a, try oneOutput(a, kit.out("out/x", .file)), m.store(), .shared, none.sandbox(), .{}, &failure));
    try t.expect(!m.holdsAny("ns/"));
}

fn runWithInputStocked(a: Allocator, m: *kit.MemStore) !executor.Action {
    try stockInput(a, m.store());
    return runWithInput(a);
}

test "failures: a file where a directory was declared, or a directory where a file was, is refused by the output's path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};

    var file: kit.Fake = .{ .behave = kit.gives, .text = "x" };
    try t.expectError(error.OutputWrongKind, executor.execute(a, try oneOutput(a, kit.out("out/dir", .directory)), m.store(), .shared, file.sandbox(), .{}, &failure));
    try t.expectEqualStrings("out/dir", failure.path);
    var dir: kit.Fake = .{ .behave = givesDir };
    try t.expectError(error.OutputWrongKind, executor.execute(a, try oneOutput(a, kit.out("out/file", .file)), m.store(), .shared, dir.sandbox(), .{}, &failure));
    try t.expectEqualStrings("out/file", failure.path);
    try t.expect(!m.holdsAny("ns/"));
    // Either kind is a file or a directory.
    try t.expect(try executor.execute(a, try oneOutput(a, kit.out("out/any", .file_or_directory)), m.store(), .shared, dir.sandbox(), .{}, &failure) == .ran);
}

test "failures: a link output is recorded as its text, whatever type was declared" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};
    var f: kit.Fake = .{ .behave = givesLink };
    for ([_]record.OutputType{ .file, .directory }) |ty| {
        const o = try executor.execute(a, try oneOutput(a, kit.out(@tagName(ty), ty)), m.store(), .shared, f.sandbox(), .{}, &failure);
        try t.expectEqualStrings("target", o.ran.outputs[0].what.symlink);
    }
}

/// A command whose one output is a directory with a bad entry, the case `f.text` names.
fn badDir(f: *kit.Fake, a: Allocator, _: executor.Request) anyerror!executor.Finished {
    const file: executor.Produced = .{ .file = .{ .mode = 0o644, .bytes = "x" } };
    const gone = try a.dupe(executor.Entry, &.{ .{ .name = "ok", .node = file }, .{ .name = "gone", .node = .missing } });
    const es: []const executor.Entry = if (std.mem.eql(u8, f.text, "missing"))
        gone
    else if (std.mem.eql(u8, f.text, "slash"))
        try a.dupe(executor.Entry, &.{.{ .name = "a/b", .node = file }})
    else if (std.mem.eql(u8, f.text, "twice"))
        try a.dupe(executor.Entry, &.{ .{ .name = "x", .node = file }, .{ .name = "x", .node = .{ .symlink = "y" } } })
    else if (std.mem.eql(u8, f.text, "text"))
        try a.dupe(executor.Entry, &.{.{ .name = "l", .node = .{ .symlink = "\xff" } }})
    else
        try a.dupe(executor.Entry, &.{.{ .name = "sub", .node = .{ .directory = .{ .entries = gone } } }});
    return .{ .status = .{ .exited = 0 }, .outputs = try a.dupe(executor.Produced, &.{.{ .directory = .{ .entries = es } }}) };
}

test "failures: a directory entry missing, misnamed, named twice or a link whose text is not UTF-8 is refused by its path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const cases = [_]struct { case: []const u8, refused: []const u8 }{
        .{ .case = "missing", .refused = "out/d/gone" },
        .{ .case = "slash", .refused = "out/d/a/b" },
        .{ .case = "twice", .refused = "out/d/x" },
        .{ .case = "text", .refused = "out/d/l" },
        .{ .case = "nested", .refused = "out/d/sub/gone" },
    };
    for (cases) |c| {
        var f: kit.Fake = .{ .behave = badDir, .text = c.case };
        var failure: executor.Failure = .{};
        try t.expectError(error.BadOutputEntry, executor.execute(a, try oneOutput(a, kit.out("out/d", .directory)), m.store(), .shared, f.sandbox(), .{}, &failure));
        try t.expectEqualStrings(c.refused, failure.path);
    }
    try t.expect(!m.holdsAny("ns/"));
}

test "failures: an error of the sandbox is given unchanged, at the first run and at the repeat run, and stores no record" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};
    for ([_]usize{ 0, 1 }) |n| {
        var f: kit.Fake = .{ .behave = kit.echo, .fail_run = n };
        try t.expectError(error.SandboxBroke, executor.execute(a, try runWithInputStocked(a, &m), m.store(), .shared, f.sandbox(), .{ .verify_repeat = true }, &failure));
        try t.expectEqual(n + 1, f.runs);
    }
    try t.expect(!m.holdsAny("ns/"));
}

test "failures: an output path not below the project's root, or one two outputs have, is refused by its path before anything runs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f: kit.Fake = .{ .behave = kit.echo };
    const cases = [_]struct { paths: []const []const u8, refused: []const u8 }{
        .{ .paths = &.{""}, .refused = "" },
        .{ .paths = &.{"/abs/x"}, .refused = "/abs/x" },
        .{ .paths = &.{"out//a"}, .refused = "out//a" },
        .{ .paths = &.{"out/./a"}, .refused = "out/./a" },
        .{ .paths = &.{"out/../a"}, .refused = "out/../a" },
        .{ .paths = &.{ "out/a", "out/b", "out/a" }, .refused = "out/a" },
    };
    for (cases) |c| {
        const outs = try a.alloc(record.Output, c.paths.len);
        for (outs, c.paths) |*o, p| o.* = kit.out(p, .file);
        const act: executor.Action = .{ .record = try kit.runRecord(a, "genrule", null, try a.dupe([]const u8, &.{"/bin/gen"}), 0, outs), .inputs = &.{} };
        var failure: executor.Failure = .{ .path = "unset" };
        try t.expectError(error.BadOutputPath, executor.execute(a, act, m.store(), .shared, f.sandbox(), .{}, &failure));
        try t.expectEqualStrings(c.refused, failure.path);
    }
    try t.expectEqual(@as(usize, 0), f.runs);
    try t.expectEqual(@as(usize, 0), m.objects.count());
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Sweeps.

/// What a scenario's run must give: an outcome of that kind, or that error of the executor.
const Want = union(enum) { outcome: std.meta.Tag(executor.Outcome), err: anyerror };

/// One action through the executor: made by `act`, the store filled by `stock` (and, when `prime`, by one run of it first, so the run is
/// a hit), the sandbox answering by `behave`.
const Scenario = struct {
    act: *const fn (a: Allocator) anyerror!executor.Action,
    stock: *const fn (a: Allocator, s: ObjectStore) anyerror!void = noStock,
    behave: kit.Fake.Behave = kit.echo,
    text: []const u8 = "",
    opts: executor.Options = .{},
    prime: bool = false,
    want: Want,

    pub fn setup(c: Scenario, a: Allocator, s: ObjectStore) !void {
        try c.stock(a, s);
        if (!c.prime) return;
        var f: kit.Fake = .{ .behave = c.behave, .text = c.text };
        var failure: executor.Failure = .{};
        _ = try executor.execute(a, try c.act(a), s, .shared, f.sandbox(), c.opts, &failure);
    }

    pub fn run(c: Scenario, y: Allocator, s: ObjectStore) !void {
        var f: kit.Fake = .{ .behave = c.behave, .text = c.text };
        var failure: executor.Failure = .{};
        const act = try c.act(y);
        const got = executor.execute(y, act, s, .shared, f.sandbox(), c.opts, &failure) catch |e| {
            if (c.want == .err and e == c.want.err) return;
            return e;
        };
        switch (c.want) {
            .err => return error.TestUnexpectedResult,
            .outcome => |tag| try t.expectEqual(tag, std.meta.activeTag(got)),
        }
    }
};

fn badPath(a: Allocator) anyerror!executor.Action {
    var act = try runWithInput(a);
    act.inputs = try a.dupe(executor.Input, &.{.{ .path = "../a.c", .mode = 0o644, .what = .{ .symlink = "x" } }});
    return act;
}

/// A `symlinked_dir` at `out/d` in `mode`: entries `x/a` and `x/b` (the file `src/a`, "A") and `t` (the directory `src/t`, holding `f`, "F").
fn dirOf(a: Allocator, mode: record.Mode) anyerror!executor.Action {
    const es = try a.dupe(record.Entry, &.{ .{ .path = "x/a", .input = 0 }, .{ .path = "x/b", .input = 0 }, .{ .path = "t", .input = 1 } });
    const inputs = try a.dupe(executor.Input, &.{
        .{ .path = "src/a", .mode = 0o644, .what = .{ .file = kit.blobOf("A") } },
        .{ .path = "src/t", .mode = 0o755, .what = .{ .directory = kit.sha(try kit.folder(a, 0o755, &.{.{ .file = .{ .name = "f", .mode = 0o644, .bytes = "F" } }})) } },
    });
    return .{ .record = try kit.kindRecord(a, .{ .symlinked_dir = .{ .mode = mode, .entries = es } }, 2, &.{kit.out("out/d", .directory)}), .inputs = inputs };
}

fn copiedDir(a: Allocator) anyerror!executor.Action {
    return dirOf(a, .copy);
}

fn linkedDir(a: Allocator) anyerror!executor.Action {
    return dirOf(a, .symlink);
}

/// `copiedDir` with an entry `x` after `x/a`, which meets it.
fn clashingDir(a: Allocator) anyerror!executor.Action {
    var act = try dirOf(a, .copy);
    act.record.payload.symlinked_dir.entries = try a.dupe(record.Entry, &.{ .{ .path = "x/a", .input = 0 }, .{ .path = "x", .input = 0 } });
    return act;
}

fn stockDir(a: Allocator, s: ObjectStore) anyerror!void {
    _ = try records.put_blob(s, "A");
    _ = try records.put_blob(s, "F");
    const rec = try kit.folder(a, 0o755, &.{.{ .file = .{ .name = "f", .mode = 0o644, .bytes = "F" } }});
    const key = store.tstr.keyOf(kit.sha(rec));
    try s.put_create_only(&key, rec);
}

fn macros(a: Allocator) anyerror!executor.Action {
    const contents = try a.dupe([]const u8, &.{ "b", "a" });
    return .{ .record = try kit.kindRecord(a, .{ .write_macros_to_file = .{ .contents = contents } }, 0, &.{ kit.out("out/m2", .file), kit.out("out/m1", .file) }), .inputs = &.{} };
}

fn stampTwo(a: Allocator) anyerror!executor.Action {
    return .{ .record = try kit.runRecord(a, "genrule", "stamp", try a.dupe([]const u8, &.{"/bin/date"}), 0, &.{ kit.out("out/same.txt", .file), kit.out("out/t", .file) }), .inputs = &.{} };
}

fn writeExec(a: Allocator) anyerror!executor.Action {
    return .{ .record = try kit.kindRecord(a, .{ .write = .{ .content = "#!x", .is_executable = true } }, 0, &.{kit.out("out/w", .file)}), .inputs = &.{} };
}

fn writeJson(a: Allocator) anyerror!executor.Action {
    return .{ .record = try kit.kindRecord(a, .{ .write_json = .{ .content = "[]" } }, 0, &.{kit.out("out/j", .file)}), .inputs = &.{} };
}

/// A `copy` of the file `src/a` ("A") to `out/x/c` in `mode`.
fn copyOf(a: Allocator, mode: record.Mode) anyerror!executor.Action {
    const inputs = try a.dupe(executor.Input, &.{.{ .path = "src/a", .mode = 0o644, .what = .{ .file = kit.blobOf("A") } }});
    return .{ .record = try kit.kindRecord(a, .{ .copy = .{ .mode = mode, .executable = true } }, 1, &.{kit.out("out/x/c", .file)}), .inputs = inputs };
}

fn copyFile(a: Allocator) anyerror!executor.Action {
    return copyOf(a, .copy);
}

fn linkFile(a: Allocator) anyerror!executor.Action {
    return copyOf(a, .symlink);
}

/// A `run` whose two outputs have one path.
fn twoPaths(a: Allocator) anyerror!executor.Action {
    return .{ .record = try kit.runRecord(a, "genrule", null, try a.dupe([]const u8, &.{"/bin/gen"}), 0, &.{ kit.out("out/a", .file), kit.out("out/a", .file) }), .inputs = &.{} };
}

fn badEntry(a: Allocator) anyerror!executor.Action {
    return oneOutput(a, kit.out("out/d", .directory));
}

/// The tarball of `delta` at 1.0.0 the npm scenarios unpack: a directory, an executable file with a bin, a link, and a package.json.
fn deltaTar(a: Allocator) ![]u8 {
    return kit.packageTar(a, "delta", "1.0.0", &.{
        .{ .path = "package/bin/d.js", .data = "#!d", .mode = 0o755 },
        .{ .path = "package/soft", .kind = .symlink, .link = "bin" },
        .{ .path = "package/node_modules/k/package.json", .data = "{}" },
    });
}

fn stockTar(a: Allocator, s: ObjectStore) anyerror!void {
    _ = try records.put_blob(s, try deltaTar(a));
}

fn unpackDelta(a: Allocator) anyerror!executor.Action {
    const tarball = try deltaTar(a);
    const input: executor.Input = .{ .path = "dl/delta.tgz", .mode = 0o644, .what = .{ .file = kit.blobOf(tarball) } };
    return .{
        .record = try kit.kindRecord(a, .{ .npm_unpack = .{ .name = "delta", .version = "1.0.0" } }, 1, &.{kit.out("out/delta", .directory)}),
        .inputs = try a.dupe(executor.Input, &.{input}),
    };
}

/// `unpackDelta` with the name another package's.
fn unpackOther(a: Allocator) anyerror!executor.Action {
    var act = try unpackDelta(a);
    act.record.payload.npm_unpack.name = "other";
    return act;
}

/// `unpackDelta` of a tarball that holds `bin/d.js` as a file and then as a directory.
fn unpackConflict(a: Allocator) anyerror!executor.Action {
    var act = try unpackDelta(a);
    const tarball = try kit.packageTar(a, "delta", "1.0.0", &.{
        .{ .path = "package/bin/d.js", .data = "#!d", .mode = 0o755 },
        .{ .path = "package/bin/d.js/x", .data = "x", .mode = 0o644 },
    });
    act.inputs = try a.dupe(executor.Input, &.{.{ .path = "dl/delta.tgz", .mode = 0o644, .what = .{ .file = kit.blobOf(tarball) } }});
    return act;
}

fn stockConflict(a: Allocator, s: ObjectStore) anyerror!void {
    _ = try records.put_blob(s, try kit.packageTar(a, "delta", "1.0.0", &.{
        .{ .path = "package/bin/d.js", .data = "#!d", .mode = 0o755 },
        .{ .path = "package/bin/d.js/x", .data = "x", .mode = 0o644 },
    }));
}

/// The `delta` unpacked, and `npm_tree` inputs made of it in a store of its own (the digests are the same in every store).
fn deltaInput(a: Allocator, s: ObjectStore) anyerror!executor.Input {
    return kit.unpacked(a, s, "delta", "1.0.0", &.{
        .{ .path = "package/bin/d.js", .data = "#!d", .mode = 0o755 },
        .{ .path = "package/node_modules/k/package.json", .data = "{}" },
    });
}

fn stockDelta(a: Allocator, s: ObjectStore) anyerror!void {
    _ = try deltaInput(a, s);
}

/// An `npm_tree` of `delta` at `node_modules/delta` with its bin, a copy of it nested in itself and the bundled `k` with a bin.
fn treeOfDelta(a: Allocator) anyerror!executor.Action {
    var scratch: kit.MemStore = .{ .a = a };
    const input = try deltaInput(a, scratch.store());
    const packages = try a.dupe(record.NpmPackage, &.{
        .{ .path = "node_modules/delta", .input = 0, .bin = try a.dupe(record.Pair, &.{.{ .key = "d", .value = "bin/d.js" }}) },
        .{ .path = "node_modules/delta/node_modules/delta", .input = 0, .bin = try a.dupe(record.Pair, &.{.{ .key = "d", .value = "bin/d.js" }}) },
        .{ .path = "node_modules/delta/node_modules/k", .input = null, .bin = try a.dupe(record.Pair, &.{.{ .key = "k", .value = "package.json" }}) },
    });
    return kit.treeAction(a, packages, try a.dupe(executor.Input, &.{input}));
}

/// `treeOfDelta` with its bundled package missing from the tarball above it.
fn treeLacksBundled(a: Allocator) anyerror!executor.Action {
    var act = try treeOfDelta(a);
    act.record.payload.npm_tree.packages = try a.dupe(record.NpmPackage, &.{
        .{ .path = "node_modules/delta", .input = 0 },
        .{ .path = "node_modules/delta/node_modules/z", .input = null },
    });
    return act;
}

/// `treeOfDelta` with links to workspace members: one beside it, one scoped, one beside it to a directory below its own (its text with
/// no `..`), one inside delta's own node_modules (its directory read from the store), one to the root and one to its own directory.
fn treeWithLinks(a: Allocator) anyerror!executor.Action {
    var act = try treeOfDelta(a);
    act.record.payload.npm_tree.links = try a.dupe(record.NpmLink, &.{
        .{ .path = "node_modules/one", .target = "packages/one" },
        .{ .path = "node_modules/@s/two", .target = "packages/two" },
        .{ .path = "node_modules/alias", .target = "node_modules/delta" },
        .{ .path = "node_modules/delta/node_modules/m", .target = "packages/m" },
        .{ .path = "node_modules/self", .target = "" },
        .{ .path = "node_modules/delta/node_modules/here", .target = "node_modules/delta/node_modules" },
    });
    return act;
}

/// `treeOfDelta` with a link where its package is.
fn treeLinkCollides(a: Allocator) anyerror!executor.Action {
    var act = try treeOfDelta(a);
    act.record.payload.npm_tree.links = try a.dupe(record.NpmLink, &.{.{ .path = "node_modules/delta", .target = "packages/delta" }});
    return act;
}

const scenarios = [_]Scenario{
    .{ .act = unpackDelta, .stock = stockTar, .want = .{ .outcome = .ran } },
    .{ .act = unpackDelta, .stock = stockTar, .prime = true, .want = .{ .outcome = .hit } },
    .{ .act = unpackOther, .stock = stockTar, .want = .{ .err = error.NpmRefused } },
    .{ .act = unpackConflict, .stock = stockConflict, .want = .{ .err = error.NpmRefused } },
    .{ .act = treeOfDelta, .stock = stockDelta, .want = .{ .outcome = .ran } },
    .{ .act = treeOfDelta, .stock = stockDelta, .prime = true, .want = .{ .outcome = .hit } },
    .{ .act = treeLacksBundled, .stock = stockDelta, .want = .{ .err = error.NpmRefused } },
    .{ .act = treeWithLinks, .stock = stockDelta, .want = .{ .outcome = .ran } },
    .{ .act = treeLinkCollides, .stock = stockDelta, .want = .{ .err = error.NpmRefused } },
    .{ .act = runWithInput, .stock = stockInput, .opts = .{ .verify_repeat = true }, .want = .{ .outcome = .ran } },
    .{ .act = runWithInput, .stock = stockInput, .prime = true, .want = .{ .outcome = .hit } },
    .{ .act = runWithInput, .stock = stockInput, .behave = kit.fails, .want = .{ .outcome = .failed } },
    .{ .act = copiedDir, .stock = stockDir, .want = .{ .outcome = .ran } },
    .{ .act = linkedDir, .stock = stockDir, .want = .{ .outcome = .ran } },
    .{ .act = macros, .want = .{ .outcome = .ran } },
    .{ .act = badEntry, .behave = badDir, .text = "nested", .want = .{ .err = error.BadOutputEntry } },
    .{ .act = badEntry, .behave = badDir, .text = "twice", .want = .{ .err = error.BadOutputEntry } },
    .{ .act = clashingDir, .stock = stockDir, .want = .{ .err = error.BadOutputEntry } },
    .{ .act = stampTwo, .behave = kit.stamp, .opts = .{ .verify_repeat = true }, .want = .{ .err = error.NotRepeatable } },
    .{ .act = badPath, .want = .{ .err = error.BadInputPath } },
    .{ .act = runWithInput, .want = .{ .err = error.InputMissing } },
    .{ .act = runWithInput, .stock = stockInput, .behave = kit.echoWarns, .want = .{ .outcome = .ran } },
    .{ .act = writeExec, .want = .{ .outcome = .ran } },
    .{ .act = writeJson, .want = .{ .outcome = .ran } },
    .{ .act = copyFile, .stock = stockDir, .want = .{ .outcome = .ran } },
    .{ .act = linkFile, .stock = stockDir, .want = .{ .outcome = .ran } },
    .{ .act = twoPaths, .want = .{ .err = error.BadOutputPath } },
};

test "failures: every allocation failing in turn gives OutOfMemory, in each scenario, and the last run gives what the scenario wants" {
    for (scenarios) |c| try kit.everyAllocationFails(c);
}

test "failures: every store call failing in turn gives the store's error unchanged, in each scenario, and the last run gives what it wants" {
    for (scenarios) |c| try kit.everyStoreCallFails(c);
}
