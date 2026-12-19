//! The actions the executor runs in-process (executor.zig): the writes, `copy` and `symlinked_dir`, each cached as a run is, and the
//! refusal of a download with no fetcher and of a blob of the store (`cas_artifact`).
const std = @import("std");
const Allocator = std.mem.Allocator;
const record = @import("actions").record;
const store = @import("store");
const ac = store.ac_record;
const records = store.records;
const executor = @import("executor.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// Runs `act` in `m` with a sandbox that must not run: the outputs, or the error with `failure` filled.
fn exec(a: Allocator, m: *kit.MemStore, act: executor.Action, failure: *executor.Failure) !executor.Outcome {
    var f: kit.Fake = .{ .behave = kit.echo };
    defer t.expectEqual(@as(usize, 0), f.runs) catch @panic("an in-process action ran a process");
    return executor.execute(a, act, m.store(), .shared, f.sandbox(), .{ .verify_repeat = true }, failure);
}

/// The outputs of an action that must have run.
fn ran(a: Allocator, m: *kit.MemStore, act: executor.Action) ![]const ac.Output {
    var failure: executor.Failure = .{};
    const o = try exec(a, m, act, &failure);
    try t.expect(o == .ran);
    return o.ran.outputs;
}

fn kindAction(a: Allocator, payload: record.Payload, inputs: []const executor.Input, outputs: []const record.Output) !executor.Action {
    return .{ .record = try kit.kindRecord(a, payload, inputs.len, outputs), .inputs = inputs };
}

test "in-process: a write stores its bytes with its mode, runs no process, and is a hit the second time" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};

    const script = try kindAction(a, .{ .write = .{ .content = "#!/bin/true\n", .is_executable = true } }, &.{}, &.{kit.out("out/run.sh", .file)});
    const outs = try ran(a, &m, script);
    try t.expectEqualDeep(ac.What{ .file = .{ .mode = 0o755, .blob = kit.blobOf("#!/bin/true\n") } }, outs[0].what);
    try t.expectEqualStrings("#!/bin/true\n", (try records.get_blob(a, m.store(), outs[0].what.file.blob)).?);
    try t.expect(try exec(a, &m, script, &failure) == .hit);
    try t.expectEqualStrings("write", failure.action);

    const plain = try kindAction(a, .{ .write = .{ .content = "data" } }, &.{}, &.{kit.out("out/data", .file)});
    try t.expectEqual(@as(executor.Mode, 0o644), (try ran(a, &m, plain))[0].what.file.mode);
    const json = try kindAction(a, .{ .write_json = .{ .content = "{}" } }, &.{}, &.{kit.out("out/x.json", .file)});
    try t.expectEqualDeep(ac.What{ .file = .{ .mode = 0o644, .blob = kit.blobOf("{}") } }, (try ran(a, &m, json))[0].what);
    // An empty file is the blob of size 0, which has no object, and its record is a hit all the same.
    const empty = try kindAction(a, .{ .write = .{ .content = "" } }, &.{}, &.{kit.out("out/empty", .file)});
    try t.expectEqualDeep(ac.Blob.empty, (try ran(a, &m, empty))[0].what.file.blob);
    try t.expect(try exec(a, &m, empty, &failure) == .hit);
}

test "in-process: write_macros_to_file writes each content to its output, the record sorted by path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const contents = try a.dupe([]const u8, &.{ "second", "first" });
    const act = try kindAction(a, .{ .write_macros_to_file = .{ .contents = contents } }, &.{}, &.{ kit.out("out/m2", .file), kit.out("out/m1", .file) });
    const outs = try ran(a, &m, act);
    try t.expectEqualStrings("out/m1", outs[0].path);
    try t.expectEqualDeep(kit.blobOf("first"), outs[0].what.file.blob);
    try t.expectEqualStrings("out/m2", outs[1].path);
    try t.expectEqualDeep(kit.blobOf("second"), outs[1].what.file.blob);
}

test "in-process: a write_macros_to_file without one content for each output, a write without one output, and a write to a directory output are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};
    const contents = try a.dupe([]const u8, &.{"one"});
    const macros = try kindAction(a, .{ .write_macros_to_file = .{ .contents = contents } }, &.{}, &.{ kit.out("out/m1", .file), kit.out("out/m2", .file) });
    try t.expectError(error.OutputsMismatch, exec(a, &m, macros, &failure));
    const two = try kindAction(a, .{ .write = .{ .content = "x" } }, &.{}, &.{ kit.out("out/a", .file), kit.out("out/b", .file) });
    try t.expectError(error.OutputsMismatch, exec(a, &m, two, &failure));
    const json = try kindAction(a, .{ .write_json = .{ .content = "{}" } }, &.{}, &.{ kit.out("out/a", .file), kit.out("out/b", .file) });
    try t.expectError(error.OutputsMismatch, exec(a, &m, json, &failure));
    // A write's output is a file.
    const to_dir = try kindAction(a, .{ .write = .{ .content = "x" } }, &.{}, &.{kit.out("out/dir", .directory)});
    try t.expectError(error.OutputWrongKind, exec(a, &m, to_dir, &failure));
    try t.expectEqualStrings("out/dir", failure.path);
    try t.expect(!m.holdsAny("ns/"));
}

test "in-process: a copy keeps a file's blob, its mode changed only by executable" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const src = try kit.fileInput(m.store(), "src/0", 0o640, "bytes");
    const dst: []const record.Output = &.{kit.out("out/copy", .file)};
    const cases = [_]struct { executable: ?bool, from: executor.Mode, want: executor.Mode }{
        .{ .executable = null, .from = 0o640, .want = 0o640 },
        .{ .executable = true, .from = 0o640, .want = 0o751 },
        .{ .executable = false, .from = 0o755, .want = 0o644 },
    };
    for (cases) |c| {
        var in = src;
        in.mode = c.from;
        const act = try kindAction(a, .{ .copy = .{ .mode = .copy, .executable = c.executable } }, &.{in}, dst);
        try t.expectEqualDeep(ac.What{ .file = .{ .mode = c.want, .blob = kit.blobOf("bytes") } }, (try ran(a, &m, act))[0].what);
    }
}

test "in-process: a copy of a directory gives its tree's digest, and of a link its text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const rec = try kit.folder(a, 0o755, &.{.{ .file = .{ .name = "f", .mode = 0o644, .bytes = "" } }});
    const key = store.tstr.keyOf(kit.sha(rec));
    try m.store().put_create_only(&key, rec);
    const dir: executor.Input = .{ .path = "src/0", .mode = 0o755, .what = .{ .directory = kit.sha(rec) } };
    const copy_dir = try kindAction(a, .{ .copy = .{ .mode = .copy, .executable = true } }, &.{dir}, &.{kit.out("out/dir", .directory)});
    try t.expectEqualDeep(ac.What{ .directory = kit.sha(rec) }, (try ran(a, &m, copy_dir))[0].what);

    const link: executor.Input = .{ .path = "src/0", .mode = 0o777, .what = .{ .symlink = "elsewhere" } };
    const copy_link = try kindAction(a, .{ .copy = .{ .mode = .copy } }, &.{link}, &.{kit.out("out/link", .file_or_directory)});
    try t.expectEqualDeep(ac.What{ .symlink = "elsewhere" }, (try ran(a, &m, copy_link))[0].what);
}

test "in-process: a copy in symlink mode is a link that climbs from the output's directory to the input" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const src = try kit.fileInput(m.store(), "src/a", 0o644, "a");
    const act = try kindAction(a, .{ .copy = .{ .mode = .symlink } }, &.{src}, &.{kit.out("out/x/link", .file)});
    try t.expectEqualDeep(ac.What{ .symlink = "../../src/a" }, (try ran(a, &m, act))[0].what);
}

test "in-process: a copy with no input, with two outputs, or of a directory to a file output, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};
    const none = try kindAction(a, .{ .copy = .{ .mode = .copy } }, &.{}, &.{kit.out("out/f", .file)});
    try t.expectError(error.InputsMismatch, exec(a, &m, none, &failure));
    const src = try kit.fileInput(m.store(), "src/0", 0o644, "a");
    const two = try kindAction(a, .{ .copy = .{ .mode = .copy } }, &.{src}, &.{ kit.out("out/f", .file), kit.out("out/g", .file) });
    try t.expectError(error.OutputsMismatch, exec(a, &m, two, &failure));

    const rec = try kit.folder(a, 0o755, &.{});
    const key = store.tstr.keyOf(kit.sha(rec));
    try m.store().put_create_only(&key, rec);
    const dir: executor.Input = .{ .path = "src/0", .mode = 0o755, .what = .{ .directory = kit.sha(rec) } };
    const to_file = try kindAction(a, .{ .copy = .{ .mode = .copy } }, &.{dir}, &.{kit.out("out/f", .file)});
    try t.expectError(error.OutputWrongKind, exec(a, &m, to_file, &failure));
    try t.expectEqualStrings("out/f", failure.path);
    try t.expect(!m.holdsAny("ns/"));
}

fn entries(a: Allocator, xs: []const record.Entry) ![]const record.Entry {
    return a.dupe(record.Entry, xs);
}

test "in-process: symlinked_dir in copy mode is a directory of its entries, the directories on their paths made once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const tree_rec = try kit.folder(a, 0o700, &.{});
    const tree_key = store.tstr.keyOf(kit.sha(tree_rec));
    try m.store().put_create_only(&tree_key, tree_rec);
    const inputs = [_]executor.Input{
        try kit.fileInput(m.store(), "src/a", 0o644, "A"),
        try kit.fileInput(m.store(), "src/b", 0o755, "B"),
        .{ .path = "src/t", .mode = 0o700, .what = .{ .directory = kit.sha(tree_rec) } },
    };
    const es = try entries(a, &.{ .{ .path = "tree", .input = 2 }, .{ .path = "sub/b.txt", .input = 1 }, .{ .path = "a.txt", .input = 0 }, .{ .path = "sub/c.txt", .input = 0 } });
    const act = try kindAction(a, .{ .symlinked_dir = .{ .mode = .copy, .entries = es } }, &inputs, &.{kit.out("out/d", .directory)});

    const sub = try kit.folder(a, 0o755, &.{ .{ .file = .{ .name = "b.txt", .mode = 0o755, .bytes = "B" } }, .{ .file = .{ .name = "c.txt", .mode = 0o644, .bytes = "A" } } });
    const root = try kit.folder(a, 0o755, &.{
        .{ .file = .{ .name = "a.txt", .mode = 0o644, .bytes = "A" } },
        .{ .dir = .{ .name = "sub", .digest = kit.sha(sub) } },
        .{ .dir = .{ .name = "tree", .digest = kit.sha(tree_rec) } },
    });
    try t.expectEqualDeep(ac.What{ .directory = kit.sha(root) }, (try ran(a, &m, act))[0].what);
    const sub_key = store.tstr.keyOf(kit.sha(sub));
    try t.expectEqualStrings(sub, m.objects.get(&sub_key).?);
}

test "in-process: symlinked_dir in symlink mode links each entry to its input, climbing from the entry's directory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const src = try kit.fileInput(m.store(), "src/a", 0o644, "A");
    const es = try entries(a, &.{ .{ .path = "x/y", .input = 0 }, .{ .path = "z", .input = 0 } });
    const act = try kindAction(a, .{ .symlinked_dir = .{ .mode = .symlink, .entries = es } }, &.{src}, &.{kit.out("out/d", .directory)});

    const x = try kit.folder(a, 0o755, &.{.{ .symlink = .{ .name = "y", .target = "../../../src/a" } }});
    const root = try kit.folder(a, 0o755, &.{ .{ .dir = .{ .name = "x", .digest = kit.sha(x) } }, .{ .symlink = .{ .name = "z", .target = "../../src/a" } } });
    try t.expectEqualDeep(ac.What{ .directory = kit.sha(root) }, (try ran(a, &m, act))[0].what);
}

test "in-process: a symlinked_dir entry whose path meets another entry's or is not below the directory is refused by its path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const tree_rec = try kit.folder(a, 0o755, &.{});
    const tree_key = store.tstr.keyOf(kit.sha(tree_rec));
    try m.store().put_create_only(&tree_key, tree_rec);
    const inputs = [_]executor.Input{
        try kit.fileInput(m.store(), "src/a", 0o644, "A"),
        .{ .path = "src/t", .mode = 0o755, .what = .{ .directory = kit.sha(tree_rec) } },
    };
    const cases = [_]struct { paths: []const []const u8, refused: []const u8 }{
        .{ .paths = &.{ "a", "a" }, .refused = "out/d/a" },
        .{ .paths = &.{ "a", "a/b" }, .refused = "out/d/a/b" },
        .{ .paths = &.{ "a/b", "a" }, .refused = "out/d/a" },
        .{ .paths = &.{"../x"}, .refused = "out/d/../x" },
        .{ .paths = &.{""}, .refused = "out/d/" },
        .{ .paths = &.{ "t", "t/x" }, .refused = "out/d/t/x" },
    };
    for (cases) |c| {
        const es = try a.alloc(record.Entry, c.paths.len);
        // An entry named `t` is the directory input; every other is the file.
        for (es, c.paths) |*e, p| e.* = .{ .path = p, .input = if (std.mem.eql(u8, p, "t")) 1 else 0 };
        const act = try kindAction(a, .{ .symlinked_dir = .{ .mode = .copy, .entries = es } }, &inputs, &.{kit.out("out/d", .directory)});
        var failure: executor.Failure = .{};
        try t.expectError(error.BadOutputEntry, exec(a, &m, act, &failure));
        try t.expectEqualStrings(c.refused, failure.path);
        try t.expectEqualStrings("symlinked_dir", failure.action);
    }
    const two = try kindAction(a, .{ .symlinked_dir = .{ .mode = .copy, .entries = &.{} } }, &.{}, &.{ kit.out("out/d", .directory), kit.out("out/e", .directory) });
    var failure: executor.Failure = .{};
    try t.expectError(error.OutputsMismatch, exec(a, &m, two, &failure));
    try t.expect(!m.holdsAny("ns/"));
}

test "in-process: a download_file with no fetcher, and a cas_artifact, are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var failure: executor.Failure = .{};
    const hexd = kit.hex(kit.sha("x"));
    const pin: record.Pin = .{ .kind = .sha256, .digest = &hexd };
    const pins = try a.dupe(record.Pin, &.{pin});
    const dl = try kindAction(a, .{ .download_file = .{ .url = "mirror/x", .pins = pins } }, &.{}, &.{kit.out("out/x", .file)});
    try t.expectError(error.FetchAction, exec(a, &m, dl, &failure));
    const cas = try kindAction(a, .{ .cas_artifact = .{ .pin = pin, .size = 1 } }, &.{}, &.{kit.out("out/y", .file)});
    try t.expectError(error.FetchAction, exec(a, &m, cas, &failure));
    try t.expect(!m.holdsAny("ns/"));
}
