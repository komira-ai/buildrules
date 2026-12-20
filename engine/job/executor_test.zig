//! The executor on `run` actions (executor.zig): the repeat-run check, a command that writes a file named like a cache record, a failing
//! command, the digest of a directory output against one computed by hand, namespaces, what the record holds and what the sandbox is asked.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const record = @import("actions").record;
const store = @import("store");
const ac = store.ac_record;
const records = store.records;
const executor = @import("executor.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// A `run` with the outputs `outputs` and no input: category `genrule`, identifier `stamp`.
fn stampAction(a: Allocator, outputs: []const record.Output) !executor.Action {
    return .{ .record = try kit.runRecord(a, "genrule", "stamp", try a.dupe([]const u8, &.{ "/bin/date", "+%s" }), 0, outputs), .inputs = &.{} };
}

test "executor: an action that writes the time fails verify-repeat, naming the action and the output that differs (defect: no repeat run)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const s = m.store();
    var f: kit.Fake = .{ .behave = kit.stamp };
    const act = try stampAction(a, &.{ kit.out("out/same.txt", .file), kit.out("out/stamp.txt", .file) });
    var failure: executor.Failure = .{};

    try t.expectError(error.NotRepeatable, executor.execute(a, act, s, .shared, f.sandbox(), .{ .verify_repeat = true }, &failure));
    try t.expectEqualStrings("genrule stamp", failure.action);
    try t.expectEqualStrings("out/stamp.txt", failure.path);
    try t.expectEqual(@as(usize, 2), f.runs);
    // Nothing is stored: neither its outputs nor a record.
    try t.expectEqual(@as(usize, 0), m.objects.count());

    // Without the check the same action runs once and is stored.
    var once: kit.Fake = .{ .behave = kit.stamp };
    try t.expect(try executor.execute(a, act, s, .shared, once.sandbox(), .{}, &failure) == .ran);
    try t.expectEqual(@as(usize, 1), once.runs);
}

test "executor: an action that writes the same bytes passes verify-repeat, run twice and stored once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f: kit.Fake = .{ .behave = kit.echo };
    const act = try stampAction(a, &.{ kit.out("out/a", .file), kit.out("out/d", .directory) });
    var failure: executor.Failure = .{};

    const o = try executor.execute(a, act, m.store(), .shared, f.sandbox(), .{ .verify_repeat = true }, &failure);
    try t.expect(o == .ran);
    try t.expectEqual(records.Put.written, o.ran.put);
    try t.expectEqual(@as(usize, 2), f.runs);
    // A hit runs nothing, checked or not.
    try t.expect(try executor.execute(a, act, m.store(), .shared, f.sandbox(), .{ .verify_repeat = true }, &failure) == .hit);
    try t.expectEqual(@as(usize, 2), f.runs);
}

test "executor: under verify-repeat a second run that fails gives that failure and stores no record" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f: kit.Fake = .{ .behave = kit.failsSecond };
    const act = try stampAction(a, &.{kit.out("out/a", .file)});
    var failure: executor.Failure = .{};

    const o = try executor.execute(a, act, m.store(), .shared, f.sandbox(), .{ .verify_repeat = true }, &failure);
    try t.expectEqual(executor.Status{ .exited = 3 }, o.failed.status);
    try t.expect((try records.get_blob(a, m.store(), o.failed.stderr)) != null);
    try t.expect(!m.holdsAny("/ac/"));
}

/// A command whose one output is a directory holding `ac/<f.name>` and `ns/shared/ac/<f.name>`, each with the bytes `f.text`.
fn forges(f: *kit.Fake, a: Allocator, _: executor.Request) anyerror!executor.Finished {
    const file: executor.Produced = .{ .file = .{ .mode = 0o644, .bytes = f.text } };
    const named = try a.dupe(executor.Entry, &.{.{ .name = f.name, .node = file }});
    const ac_dir: executor.Produced = .{ .directory = .{ .entries = named } };
    const shared: executor.Produced = .{ .directory = .{ .entries = try a.dupe(executor.Entry, &.{.{ .name = "ac", .node = ac_dir }}) } };
    const ns: executor.Produced = .{ .directory = .{ .entries = try a.dupe(executor.Entry, &.{.{ .name = "shared", .node = shared }}) } };
    return .{ .status = .{ .exited = 0 }, .outputs = try a.dupe(executor.Produced, &.{.{ .directory = .{ .entries = try a.dupe(executor.Entry, &.{
        .{ .name = "ac", .node = ac_dir },
        .{ .name = "ns", .node = ns },
    }) } }}) };
}

test "executor: an action that writes a file named ac/<key> in its sandbox makes an ordinary output and no record of it (defect: the sandbox reaches the store)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    var dir = graph.DirStore.init(a, tmp.dir);
    const s = dir.store();
    const act: executor.Action = .{
        .record = try kit.runRecord(a, "genrule", "forge", try a.dupe([]const u8, &.{"/bin/forge"}), 0, &.{kit.out("out/d", .directory)}),
        .inputs = &.{},
    };
    var failure: executor.Failure = .{};
    const k = try executor.keyOf(a, act, &failure);
    const hexkey = kit.hex(k.digest);
    // A record that claims the action wrote `forged` as a file, its blob in the store: a hit, were it ever taken as the record.
    _ = try records.put_blob(s, "forged");
    const forged = try ac.encode(a, .{
        .key = k.digest,
        .outputs = &.{.{ .path = "out/d", .what = .{ .file = .{ .mode = 0o644, .blob = kit.blobOf("forged") } } }},
        .exit_code = 0,
        .stdout = ac.Blob.empty,
        .stderr = ac.Blob.empty,
        .duration_us = 1,
    });
    var f: kit.Fake = .{ .behave = forges, .name = &hexkey, .text = forged };

    const o = try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure);
    try t.expect(o == .ran);
    try t.expectEqualStrings("out/d", o.ran.outputs[0].path);
    try t.expect(o.ran.outputs[0].what == .directory);
    // The stored record is the executor's: the directory, not the forged file.
    const hit = (try records.get_ac(a, s, .shared, k)).?;
    try t.expectEqualDeep(o.ran.outputs, hit.record.outputs);
    // The forged bytes are an ordinary blob, a file of the directory.
    try t.expect(try records.get_blob(a, s, kit.blobOf(forged)) != null);
    // The store holds blobs, folder records and the one record the executor wrote; no object is the forged record.
    const own = try std.fmt.allocPrint(a, "ns/shared/ac/{s}", .{&hexkey});
    var walker = try tmp.dir.walk(a);
    defer walker.deinit();
    var records_seen: usize = 0;
    while (try walker.next()) |e| {
        if (e.kind != .file) continue;
        if (std.mem.startsWith(u8, e.path, "cas/l/") or std.mem.startsWith(u8, e.path, "trees/")) continue;
        try t.expectEqualStrings(own, e.path);
        try t.expect(!std.mem.eql(u8, forged, try tmp.dir.readFileAlloc(a, e.path, 1 << 20)));
        records_seen += 1;
    }
    try t.expectEqual(@as(usize, 1), records_seen);
}

test "executor: a failing action leaves no record, keeps its stdout and stderr as blobs and runs again (defect: a failure cached)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const s = m.store();
    var f: kit.Fake = .{ .behave = kit.fails };
    const act = try stampAction(a, &.{kit.out("out/a", .file)});
    var failure: executor.Failure = .{};

    const o = try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure);
    try t.expectEqual(executor.Status{ .exited = 3 }, o.failed.status);
    try t.expectEqualDeep(kit.blobOf("boom\n"), o.failed.stderr);
    try t.expectEqualStrings("boom\n", (try records.get_blob(a, s, o.failed.stderr)).?);
    try t.expectEqualStrings("partial\n", (try records.get_blob(a, s, o.failed.stdout)).?);
    try t.expectEqual(o.failed.key.digest, (try executor.keyOf(a, act, &failure)).digest);
    try t.expect(!m.holdsAny("ns/"));
    try t.expect(try records.get_ac(a, s, .shared, o.failed.key) == null);

    try t.expect(try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure) == .failed);
    try t.expectEqual(@as(usize, 2), f.runs);
}

test "executor: a command killed by a signal or out of time fails, and stores no record" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const act = try stampAction(a, &.{kit.out("out/a", .file)});
    var failure: executor.Failure = .{};

    var k: kit.Fake = .{ .behave = kit.killed };
    const o = try executor.execute(a, act, m.store(), .shared, k.sandbox(), .{}, &failure);
    try t.expectEqual(executor.Status{ .signaled = 9 }, o.failed.status);
    try t.expectEqualStrings("killed\n", (try records.get_blob(a, m.store(), o.failed.stderr)).?);
    var sl: kit.Fake = .{ .behave = kit.slow };
    try t.expectEqual(executor.Status.timed_out, (try executor.execute(a, act, m.store(), .shared, sl.sandbox(), .{}, &failure)).failed.status);
    try t.expect(!m.holdsAny("ns/"));
}

/// A command whose one output is a directory: `sub/x` an empty executable file, `b` a file holding "hi\n", `a` a link to `b`, handed out
/// of order.
fn tree(_: *kit.Fake, a: Allocator, _: executor.Request) anyerror!executor.Finished {
    const sub: executor.Produced = .{ .directory = .{ .entries = try a.dupe(executor.Entry, &.{.{ .name = "x", .node = .{ .file = .{ .mode = 0o755, .bytes = "" } } }}) } };
    return .{ .status = .{ .exited = 0 }, .outputs = try a.dupe(executor.Produced, &.{.{ .directory = .{ .entries = try a.dupe(executor.Entry, &.{
        .{ .name = "sub", .node = sub },
        .{ .name = "b", .node = .{ .file = .{ .mode = 0o644, .bytes = "hi\n" } } },
        .{ .name = "a", .node = .{ .symlink = "b" } },
    }) } }}) };
}

test "executor: a directory output's digest equals the digest of its folder record written by hand (defect: a tree digest not made from its entries)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f: kit.Fake = .{ .behave = tree };
    const act = try stampAction(a, &.{kit.out("out/d", .directory)});
    var failure: executor.Failure = .{};

    // "TSTR", version 1, mode 0755, one child: a file (1) named "x" (1 byte), mode 0755, size 0, the SHA-256 of nothing.
    const sub = try std.mem.concat(a, u8, &.{ "TSTR\x01\x01\xed\x01", "\x01\x01x\x01\xed\x00", &kit.sha("") });
    // Mode 0755, three children by name: a link (3) "a" to "b"; a file (1) "b", mode 0644, size 3, its SHA-256; a directory (2) "sub", the
    // SHA-256 of its record.
    const root = try std.mem.concat(a, u8, &.{ "TSTR\x01\x01\xed\x03", "\x03\x01a\x01b", "\x01\x01b\x01\xa4\x03", &kit.sha("hi\n"), "\x02\x03sub", &kit.sha(sub) });

    const o = try executor.execute(a, act, m.store(), .shared, f.sandbox(), .{}, &failure);
    try t.expectEqual(kit.sha(root), o.ran.outputs[0].what.directory);
    const root_key = store.tstr.keyOf(kit.sha(root));
    const sub_key = store.tstr.keyOf(kit.sha(sub));
    try t.expectEqualStrings(root, m.objects.get(&root_key).?);
    try t.expectEqualStrings(sub, m.objects.get(&sub_key).?);
    try t.expectEqualStrings("hi\n", (try records.get_blob(a, m.store(), kit.blobOf("hi\n"))).?);
    // The file kit.folder writes by hand is the same record.
    try t.expectEqualStrings(sub, try kit.folder(a, 0o755, &.{.{ .file = .{ .name = "x", .mode = 0o755, .bytes = "" } }}));
}

test "executor: a private record is a hit for its principal alone, and a principal's lookup finds a shared record" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const s = m.store();
    const mine: executor.Namespace = .{ .private = try records.Principal.init("dev-1") };
    var f: kit.Fake = .{ .behave = kit.echo };
    const act = try stampAction(a, &.{kit.out("out/a", .file)});
    var failure: executor.Failure = .{};

    const k = (try executor.execute(a, act, s, mine, f.sandbox(), .{}, &failure)).ran.key;
    const object = try std.fmt.allocPrint(a, "ns/private/dev-1/ac/{s}", .{&kit.hex(k.digest)});
    try t.expect(m.objects.contains(object));
    try t.expect((try executor.execute(a, act, s, mine, f.sandbox(), .{}, &failure)).hit.namespace == .private);
    // A shared lookup does not read the private record: it runs, and writes the shared one.
    try t.expect(try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure) == .ran);
    try t.expectEqual(@as(usize, 2), f.runs);

    const other = try stampAction(a, &.{kit.out("out/b", .file)});
    _ = try executor.execute(a, other, s, .shared, f.sandbox(), .{}, &failure);
    try t.expect((try executor.execute(a, other, s, mine, f.sandbox(), .{}, &failure)).hit.namespace == .shared);
    try t.expectEqual(@as(usize, 3), f.runs);
}

test "executor: the record holds the outputs sorted by path, stdout, stderr, exit code 0 and the sandbox's duration" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const s = m.store();
    var f: kit.Fake = .{ .behave = kit.echo };
    const act = try stampAction(a, &.{ kit.out("out/z", .file), kit.out("out/a", .file) });
    var failure: executor.Failure = .{};

    const o = try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure);
    const r = (try records.get_ac(a, s, .shared, o.ran.key)).?.record;
    try t.expectEqualStrings("out/a", r.outputs[0].path);
    try t.expectEqualStrings("out/z", r.outputs[1].path);
    try t.expectEqualDeep(r.outputs, o.ran.outputs);
    try t.expectEqual(@as(i32, 0), r.exit_code);
    try t.expectEqualDeep(kit.blobOf("echoed\n"), r.stdout);
    try t.expectEqualDeep(ac.Blob.empty, r.stderr);
    try t.expectEqual(@as(u64, 7), r.duration_us);
    try t.expectEqualStrings("echoed\n", (try records.get_blob(a, s, r.stdout)).?);
    const text = try kit.echoText(a, f.last.?, "out/a");
    try t.expectEqualDeep(kit.blobOf(text), r.outputs[0].what.file.blob);
}

test "executor: the sandbox is asked for exe then arguments, the environment, the inputs, the tools, the outputs and the timeout" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const s = m.store();
    var f: kit.Fake = .{ .behave = kit.echo };
    var r = try kit.runRecord(a, "cc", null, try a.dupe([]const u8, &.{"a.c"}), 1, &.{kit.out("out/a.o", .file)});
    r.payload.run.exe = try a.dupe([]const u8, &.{ "/tools/cc", "-c" });
    r.payload.run.env = try a.dupe(record.Pair, &.{.{ .key = "LANG", .value = "C" }});
    r.payload.run.timeout_seconds = 30;
    const input = try kit.fileInput(s, "src/a.c", 0o644, "int a;");
    const tool = kit.sha("toolchain");
    const act: executor.Action = .{ .record = r, .inputs = &.{input}, .tools = &.{tool}, .platform = &.{.{ .key = "os", .value = "linux" }} };
    var failure: executor.Failure = .{};

    try t.expect(try executor.execute(a, act, s, .shared, f.sandbox(), .{}, &failure) == .ran);
    try t.expectEqualStrings("cc", failure.action);
    const req = f.last.?;
    try t.expectEqualDeep(@as([]const []const u8, &.{ "/tools/cc", "-c", "a.c" }), req.argv);
    try t.expectEqualDeep(r.payload.run.env, req.env);
    try t.expectEqualDeep(act.inputs, req.inputs);
    try t.expectEqualDeep(act.tools, req.tools);
    try t.expectEqualDeep(r.outputs, req.outputs);
    try t.expectEqual(@as(?u32, 30), req.timeout_seconds);
}

test "executor: an action's category and identifier are not in its key: the same command under another name is a hit" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f: kit.Fake = .{ .behave = kit.echo };
    const argv = try a.dupe([]const u8, &.{"/bin/tool"});
    const outs: []const record.Output = &.{kit.out("out/a", .file)};
    const one: executor.Action = .{ .record = try kit.runRecord(a, "first", "x", argv, 0, outs), .inputs = &.{} };
    const two: executor.Action = .{ .record = try kit.runRecord(a, "second", null, argv, 0, outs), .inputs = &.{} };
    var failure: executor.Failure = .{};

    try t.expect(try executor.execute(a, one, m.store(), .shared, f.sandbox(), .{}, &failure) == .ran);
    try t.expect(try executor.execute(a, two, m.store(), .shared, f.sandbox(), .{}, &failure) == .hit);
    try t.expectEqual(@as(usize, 1), f.runs);
    // Another input is another key.
    const input = try kit.fileInput(m.store(), "src/0", 0o644, "x");
    const three: executor.Action = .{ .record = try kit.runRecord(a, "first", "x", argv, 1, outs), .inputs = &.{input} };
    try t.expect(try executor.execute(a, three, m.store(), .shared, f.sandbox(), .{}, &failure) == .ran);
    try t.expectEqual(@as(usize, 2), f.runs);
}

test "executor: a run that exits 0 keeps what it wrote to stderr in its record" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var f: kit.Fake = .{ .behave = kit.echoWarns };
    const act = try stampAction(a, &.{kit.out("out/a", .file)});
    var failure: executor.Failure = .{};

    const o = try executor.execute(a, act, m.store(), .shared, f.sandbox(), .{}, &failure);
    const r = (try records.get_ac(a, m.store(), .shared, o.ran.key)).?.record;
    try t.expectEqualDeep(kit.blobOf("warn\n"), r.stderr);
    try t.expectEqualStrings("warn\n", (try records.get_blob(a, m.store(), r.stderr)).?);
}
