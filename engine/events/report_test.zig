//! The build report (report.zig): it parses, with Buck2's field names where a reader of Buck2's report reads them and the engine's own
//! per target; its text has the layout line-based readers depend on; a skip does not hide a job's result; a log that is not held or not
//! UTF-8 keeps its digests; and the strings it holds are UTF-8.
const std = @import("std");
const Allocator = std.mem.Allocator;
const json = std.json;
const store = @import("store");
const records = store.records;
const record = @import("record.zig");
const writer = @import("writer.zig");
const log = @import("log.zig");
const report = @import("report.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

fn arena() std.heap.ArenaAllocator {
    return std.heap.ArenaAllocator.init(t.allocator);
}

const k1: record.Digest = [_]u8{0x11} ** 32;
const k2: record.Digest = [_]u8{0x22} ** 32;
const cc: record.Action = .{ .category = "cc", .identifier = "a" };

fn stream(a: Allocator, m: *kit.MemStore, job: []const u8, bodies: []const record.Body) !void {
    var w = try writer.Writer.init(m.store(), kit.id("r"), kit.id(job), kit.zero());
    for (bodies) |b| try w.emit(a, b);
}

fn start(target: []const u8, key: record.Digest) record.Body {
    return .{ .job_start = .{ .target = target, .platform = "//cfg:linux", .key = key, .principal = "ci", .trusted = true } };
}

/// The report of the request `r` of `m`, read to its end.
fn rendered(a: Allocator, m: *kit.MemStore) ![]const u8 {
    var f = log.Follower.init(a, m.store(), kit.id("r"));
    _ = try f.poll();
    return report.render(a, m.store(), &f);
}

fn get(v: json.Value, key: []const u8) json.Value {
    return v.object.get(key) orelse {
        std.debug.print("no field `{s}`\n", .{key});
        @panic("missing field");
    };
}

fn str(v: json.Value, key: []const u8) []const u8 {
    return get(v, key).string;
}

/// A request with a target of each status: a failed command (its log stored), a hit, a build with outputs of each kind, a refusal, a job
/// with no finish, and a target the client skipped (and one it skipped that a job also finished).
fn request(a: Allocator, m: *kit.MemStore) !void {
    const stdout = try records.put_blob(m.store(), "partial\n");
    const stderr = try records.put_blob(m.store(), "boom\n");
    try stream(a, m, "jz", &.{
        start("//p:z", k1),
        .{ .action_start = cc },
        .{ .action_end = .{ .action = cc, .key = k2, .duration_us = 7, .status = .{ .exited = 3 } } },
        .{ .failure = .{ .action = cc, .status = .{ .exited = 3 }, .stdout = stdout, .stderr = stderr } },
        .{ .finish = .{ .outcome = .failed, .label = "root//p:z (cfg)" } },
    });
    try stream(a, m, "ja", &.{
        start("//p:a", k2),
        .{ .target_hit = .{ .result = k1, .namespace = "shared" } },
        .{ .finish = .{ .outcome = .hit, .label = "//p:a", .result = k1 } },
    });
    const outputs = [_]record.Output{
        .{ .path = "out/b.o", .what = .{ .file = .{ .mode = 0o755, .blob = .{ .size = 3, .sha256 = k1 } } } },
        .{ .path = "out/d", .what = .{ .directory = k2 } },
        .{ .path = "out/l", .what = .{ .symlink = "b.o" } },
    };
    try stream(a, m, "jb", &.{
        start("//p:b", k1),
        .{ .finish = .{ .outcome = .built, .label = "root//p:b (cfg)", .result = k2, .ran = 1, .outputs = &outputs } },
    });
    try stream(a, m, "jc", &.{ start("//p:c", k1), .{ .finish = .{ .outcome = .refused, .label = "root//p:c (cfg)", .message = "no key" } } });
    try stream(a, m, "jd", &.{start("//p:d", k1)});
    try stream(a, m, writer.client_job, &.{
        .{ .request_start = .{ .targets = 6 } },
        .{ .skip = .{ .target = "//p:e", .key = k2, .reason = "a dependency failed" } },
        .{ .skip = .{ .target = "//p:a", .reason = "skipped too late" } },
        .request_end,
    });
}

test "events report: the report parses with the field names the CI reads (defect: a reader of Buck2's report finds no target, or a failure without its log)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    try request(a, &m);
    const text = try rendered(a, &m);
    const parsed = try json.parseFromSlice(json.Value, a, text, .{});
    const root = parsed.value;
    try t.expectEqual(false, get(root, "success").bool);
    const strings = get(root, "strings");
    const jobs = get(root, "jobs");
    try t.expectEqual(@as(i64, 5), get(jobs, "jobs").integer);
    try t.expectEqual(@as(i64, 1), get(jobs, "cached").integer);
    try t.expectEqual(@as(i64, 1), get(jobs, "ran").integer);
    try t.expectEqual(@as(i64, 2), get(jobs, "failed").integer);
    const results = get(root, "results");
    try t.expectEqual(@as(usize, 6), results.object.count());

    // The failed command: Buck2's error with its action and its log's texts, and the engine's fields.
    const z = get(results, "//p:z");
    try t.expectEqualStrings("FAIL", str(z, "success"));
    try t.expectEqualStrings("failed", str(z, "status"));
    try t.expectEqualStrings("root//p:z (cfg)", str(z, "label"));
    try t.expectEqualStrings(&kit.hex(k1), str(z, "key"));
    try t.expect(get(z, "result") == .null);
    try t.expectEqualStrings("cc a", str(z, "failing_action"));
    try t.expect(get(z, "message") == .null);
    const lg = get(z, "log");
    try t.expectEqualStrings(&kit.hex(kit.sha("partial\n")), str(get(lg, "stdout"), "sha256"));
    try t.expectEqual(@as(i64, 8), get(get(lg, "stdout"), "size").integer);
    try t.expectEqualStrings(&kit.hex(kit.sha("boom\n")), str(get(lg, "stderr"), "sha256"));
    const errors = get(z, "errors").array.items;
    try t.expectEqual(@as(usize, 1), errors.len);
    const ae = get(errors[0], "action_error");
    try t.expectEqualStrings("root//p:z (cfg)", str(get(ae, "key"), "owner"));
    try t.expectEqualStrings("cc", str(get(ae, "name"), "category"));
    try t.expectEqualStrings("a", str(get(ae, "name"), "identifier"));
    try t.expectEqualStrings("partial\n", str(strings, str(ae, "stdout_content")));
    try t.expectEqualStrings("boom\n", str(strings, str(ae, "stderr_content")));
    try t.expectEqual(@as(i64, 5), get(get(ae, "stderr_digest"), "size").integer);
    try t.expectEqualStrings("action `cc a` exited 3", str(strings, str(errors[0], "message_content")));
    const zc = get(get(z, "configured"), "//cfg:linux");
    try t.expectEqualStrings("FAIL", str(zc, "success"));
    try t.expectEqual(@as(usize, 0), get(get(zc, "outputs"), "DEFAULT").array.items.len);
    try t.expectEqual(@as(usize, 1), get(zc, "errors").array.items.len);

    // A hit: cached, its result, no error; the client's late skip of it changes nothing.
    const hit = get(results, "//p:a");
    try t.expectEqualStrings("SUCCESS", str(hit, "success"));
    try t.expectEqualStrings("hit", str(hit, "status"));
    try t.expectEqualStrings(&kit.hex(k1), str(hit, "result"));
    try t.expect(get(hit, "failing_action") == .null);
    try t.expect(get(hit, "log") == .null);
    try t.expectEqual(@as(usize, 0), get(hit, "errors").array.items.len);

    // A build: each output by its path, and Buck2's DEFAULT outputs.
    const b = get(results, "//p:b");
    try t.expectEqualStrings("ran", str(b, "status"));
    try t.expectEqualStrings(&kit.hex(k2), str(b, "result"));
    const outs = get(b, "outputs");
    const file = get(outs, "out/b.o");
    try t.expectEqualStrings("file", str(file, "kind"));
    try t.expectEqualStrings(&kit.hex(k1), str(file, "digest"));
    try t.expectEqual(@as(i64, 3), get(file, "size").integer);
    try t.expectEqualStrings("0755", str(file, "mode"));
    try t.expectEqualStrings("directory", str(get(outs, "out/d"), "kind"));
    try t.expectEqualStrings(&kit.hex(k2), str(get(outs, "out/d"), "digest"));
    try t.expectEqualStrings("symlink", str(get(outs, "out/l"), "kind"));
    try t.expectEqualStrings("b.o", str(get(outs, "out/l"), "target"));
    const default = get(get(get(get(b, "configured"), "//cfg:linux"), "outputs"), "DEFAULT").array.items;
    try t.expectEqual(@as(usize, 3), default.len);
    try t.expectEqualStrings("out/b.o", default[0].string);
    try t.expectEqualStrings("out/l", default[2].string);

    // A refusal: its message, as Buck2's message.
    const c = get(results, "//p:c");
    try t.expectEqualStrings("failed", str(c, "status"));
    try t.expectEqualStrings("no key", str(c, "message"));
    try t.expectEqualStrings("no key", str(strings, str(get(c, "errors").array.items[0], "message_content")));

    // A job with no finish is failed, and says why.
    const d = get(results, "//p:d");
    try t.expectEqualStrings("failed", str(d, "status"));
    try t.expectEqualStrings("//p:d", str(d, "label"));
    try t.expectEqualStrings("the job has not finished: it is still running, or it ended in an error that left no finish event", str(d, "message"));

    // A skipped target: the key the client had, and the reason.
    const e = get(results, "//p:e");
    try t.expectEqualStrings("FAIL", str(e, "success"));
    try t.expectEqualStrings("skipped", str(e, "status"));
    try t.expectEqualStrings(&kit.hex(k2), str(e, "key"));
    try t.expect(get(e, "result") == .null);
    try t.expectEqualStrings("a dependency failed", str(e, "message"));
    try t.expectEqualStrings("a dependency failed", str(strings, str(get(e, "errors").array.items[0], "message_content")));
    try t.expectEqual(@as(usize, 0), get(e, "configured").object.count());

    // The layout the line-based readers of Buck2's report read: two spaces of indent, a key per line, the targets sorted.
    try t.expect(std.mem.startsWith(u8, text, "{\n  \"success\": false,\n  \"results\": {\n    \"//p:a\": {\n      \"success\": \"SUCCESS\",\n"));
    try t.expect(std.mem.indexOf(u8, text, "\n    \"//p:z\": {\n      \"success\": \"FAIL\",\n") != null);
    var last: usize = 0;
    for ([_][]const u8{ "//p:a", "//p:b", "//p:c", "//p:d", "//p:e", "//p:z" }) |name| {
        const at = std.mem.indexOf(u8, text, try std.fmt.allocPrint(a, "\n    \"{s}\": {{\n", .{name})).?;
        try t.expect(at > last);
        last = at;
    }
    try t.expect(std.mem.endsWith(u8, text, "}\n"));
}

test "events report: a log the store lacks or that is not UTF-8 keeps its digests and has no text (defect: a report that is not JSON)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    const stderr = try records.put_blob(m.store(), "\xff\xfe");
    try stream(a, &m, "jz", &.{
        start("//p:z", k1),
        .{ .failure = .{ .action = .{ .category = "ld" }, .status = .{ .signaled = 9 }, .stdout = .{ .size = 4, .sha256 = kit.sha("gone") }, .stderr = stderr } },
        .{ .finish = .{ .outcome = .failed, .label = "L" } },
    });
    const parsed = try json.parseFromSlice(json.Value, a, try rendered(a, &m), .{});
    const z = get(get(parsed.value, "results"), "//p:z");
    const ae = get(get(z, "errors").array.items[0], "action_error");
    try t.expect(ae.object.get("stdout_content") == null);
    try t.expect(ae.object.get("stderr_content") == null);
    try t.expectEqualStrings(&kit.hex(kit.sha("gone")), str(get(ae, "stdout_digest"), "sha256"));
    try t.expectEqualStrings(&kit.hex(kit.sha("\xff\xfe")), str(get(ae, "stderr_digest"), "sha256"));
    try t.expectEqualStrings("", str(get(ae, "name"), "identifier"));
    try t.expectEqualStrings("ld", str(z, "failing_action"));
    try t.expectEqualStrings("action `ld` killed by signal 9", str(get(parsed.value, "strings"), "0"));
}

test "events report: a failure of an earlier run is not the failing action of a later run that was refused, pending or built (defect: a stale log reported)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    const fail: record.Body = .{ .failure = .{ .action = cc, .status = .timed_out, .stdout = record.Blob.empty, .stderr = record.Blob.empty } };
    try stream(a, &m, "jp", &.{ start("//p:p", k1), fail, .{ .finish = .{ .outcome = .failed, .label = "L" } }, .{ .finish = .{ .outcome = .pending, .label = "L", .message = "1 step" } } });
    try stream(a, &m, "jq", &.{ start("//p:q", k1), fail, .{ .finish = .{ .outcome = .built, .label = "L" } } });
    // A stream with no start (its start was lost): no key, no configuration.
    try stream(a, &m, "jr", &.{.{ .finish = .{ .outcome = .built, .label = "L", .outputs = &.{
        .{ .path = "big", .what = .{ .file = .{ .mode = 0o644, .blob = .{ .size = std.math.maxInt(u64), .sha256 = k1 } } } },
    } } }});
    const text = try rendered(a, &m);
    const parsed = try json.parseFromSlice(json.Value, a, text, .{});
    const results = get(parsed.value, "results");
    const p = get(results, "//p:p");
    try t.expectEqualStrings("failed", str(p, "status"));
    try t.expect(get(p, "failing_action") == .null);
    try t.expectEqualStrings("1 step", str(p, "message"));
    const q = get(results, "//p:q");
    try t.expectEqualStrings("ran", str(q, "status"));
    try t.expect(get(q, "log") == .null);
    try t.expect(get(q, "result") == .null);
    const r = get(results, "jr");
    try t.expect(get(r, "key") == .null);
    try t.expectEqual(@as(usize, 0), get(r, "configured").object.count());
    // A size past the largest JSON integer is the largest.
    try t.expectEqual(@as(i64, std.math.maxInt(i64)), get(get(get(r, "outputs"), "big"), "size").integer);
}

test "events report: every string is made UTF-8, each byte that does not begin a valid sequence a `?`" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    const ok = "plain é";
    try t.expectEqualStrings(ok, try report.utf8(a, ok));
    try t.expectEqualStrings("a?b\xc3\xa9??", try report.utf8(a, "a\xffb\xc3\xa9\xe2\x82"));
    try t.expectEqualStrings("?(", try report.utf8(a, "\xc3("));

    var m: kit.MemStore = .{ .a = a };
    try stream(a, &m, "jx", &.{ start("//p:\xff", k1), .{ .finish = .{ .outcome = .refused, .label = "\xff", .message = "bad \xfe" } } });
    try stream(a, &m, "jy", &.{ start("//p:y", k1), .{ .finish = .{ .outcome = .refused, .label = "y", .message = "bad \xfe" } } });
    const parsed = try json.parseFromSlice(json.Value, a, try rendered(a, &m), .{});
    const x = get(get(parsed.value, "results"), "//p:?");
    try t.expectEqualStrings("?", str(x, "label"));
    try t.expectEqualStrings("bad ?", str(x, "message"));
    // One text is one string, named by one id.
    const y = get(get(parsed.value, "results"), "//p:y");
    try t.expectEqualStrings(str(get(x, "errors").array.items[0], "message_content"), str(get(y, "errors").array.items[0], "message_content"));
    try t.expectEqual(@as(usize, 1), get(parsed.value, "strings").object.count());
}

test "events report: a log blob whose bytes are not its digest's, and an error of the store, are given unchanged" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    const out = try records.put_blob(m.store(), "real");
    // The object of another blob holds bytes that are not its own.
    const lie: record.Blob = .{ .size = 4, .sha256 = kit.sha("fake") };
    try m.put(&store.ac_record.blobKey(lie.sha256), "real");
    try stream(a, &m, "jz", &.{
        start("//p:z", k1),
        .{ .failure = .{ .action = cc, .status = .{ .exited = 1 }, .stdout = out, .stderr = lie } },
        .{ .finish = .{ .outcome = .failed, .label = "L" } },
    });
    var f = log.Follower.init(a, m.store(), kit.id("r"));
    _ = try f.poll();
    try t.expectError(error.BlobWrongDigest, report.render(a, m.store(), &f));
    m.fail_at = m.calls;
    try t.expectError(error.Transport, report.render(a, m.store(), &f));
}

test "events report: every allocation refused in turn is out of memory" {
    const S = struct {
        pub fn setup(_: @This(), a: Allocator, m: *kit.MemStore) !void {
            try request(a, m);
        }

        pub fn run(_: @This(), a: Allocator, m: *kit.MemStore) !void {
            _ = try rendered(a, m);
        }
    };
    try kit.everyAllocationFails(S{});
}

test "events report: a target the client skipped before it had a key has a null key and is skipped (defect: a skip shown with another target's key)" {
    var ar = arena();
    defer ar.deinit();
    const a = ar.allocator();
    var m: kit.MemStore = .{ .a = a };
    try stream(a, &m, writer.client_job, &.{
        .{ .request_start = .{ .targets = 1 } },
        .{ .skip = .{ .target = "//p:f", .reason = "its dependency was refused" } },
        .request_end,
    });
    const parsed = try json.parseFromSlice(json.Value, a, try rendered(a, &m), .{});
    try t.expectEqual(false, get(parsed.value, "success").bool);
    const f = get(get(parsed.value, "results"), "//p:f");
    try t.expect(get(f, "key") == .null);
    try t.expectEqualStrings("skipped", str(f, "status"));
    try t.expectEqualStrings("FAIL", str(f, "success"));
    try t.expectEqualStrings("its dependency was refused", str(f, "message"));
    // The client's stream is not a job.
    try t.expectEqual(@as(i64, 0), get(get(parsed.value, "jobs"), "jobs").integer);
}

test "events report: every allocation refused in turn while strings are made UTF-8 is out of memory" {
    const S = struct {
        pub fn setup(_: @This(), a: Allocator, m: *kit.MemStore) !void {
            try stream(a, m, "jx", &.{ start("//p:\xff", k1), .{ .finish = .{ .outcome = .refused, .label = "\xff\xc3", .message = "bad \xfe" } } });
            try stream(a, m, "jy", &.{ start("//p:y", k1), .{ .finish = .{ .outcome = .refused, .label = "y\xe2\x82", .message = "bad \xfe" } } });
        }

        pub fn run(_: @This(), a: Allocator, m: *kit.MemStore) !void {
            _ = try rendered(a, m);
        }
    };
    try kit.everyAllocationFails(S{});
}
