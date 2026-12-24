//! The build report of a request (docs/events.md, "The build report"): one JSON object, made from the request's log, with an entry per
//! target under `results`. It keeps the names of Buck2's `--build-report` where a reader of that report reads them (`results`, and per
//! target `success`, `configured` with its `outputs` and `errors`, and `errors` whose `action_error` names the action's `category`,
//! `identifier` and `owner` and whose `message_content`, `stdout_content` and `stderr_content` are ids in `strings`), and adds the
//! engine's own per target: `status` (`hit`, `ran`, `failed` or `skipped`), `label`, `key`, `result`, `outputs` (each output's kind and
//! digest by its path), `failing_action` and `log` (the digests of its stdout and stderr).
//!
//! A target's entry comes from the last `finish` of its job's stream and the last `failure` before it; a target the client skipped (a
//! `skip` of the client's stream) and that no job finished is `skipped`. A job with no finish (still running, or ended in an error) is
//! `failed`, its message saying so. The text of a failed action's stdout and stderr is put in `strings` when the store holds its blob and
//! the bytes are UTF-8; its digests are there either way. Every other string the report holds is made UTF-8, each byte that is not
//! replaced by `?`. The report prints with two spaces of indent, a key per line, as Buck2 prints its own.

const std = @import("std");
const Allocator = std.mem.Allocator;
const json = std.json;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const store = @import("store");
const records = store.records;
const record = @import("record.zig");
const log = @import("log.zig");

/// What the report says of one target.
pub const Status = enum { hit, ran, failed, skipped };

/// The report of the request `f` has read (`Follower.poll` until it is done), as text, made in `a`. Reads the blobs of failed actions'
/// logs from `s`; an error of the store is the store's, unchanged, and a blob whose bytes are not its digest's is `error.BlobWrongDigest`.
pub fn render(a: Allocator, s: ObjectStore, f: *const log.Follower) anyerror![]const u8 {
    var b: Builder = .{ .a = a, .store = s, .strings = json.ObjectMap.init(a) };
    var res = json.ObjectMap.init(a);
    var all_ok = true;
    for (f.streams.items) |*st| {
        if (st.isClient()) continue;
        const entry = try b.job(st);
        all_ok = all_ok and entry.ok;
        try res.put(try utf8(a, st.target()), entry.value);
    }
    for (f.streams.items) |*st| {
        if (!st.isClient()) continue;
        for (st.events.items) |e| {
            if (e.body != .skip) continue;
            const x = e.body.skip;
            const name = try utf8(a, x.target);
            if (res.contains(name)) continue;
            all_ok = false;
            try res.put(name, try b.skipped(x));
        }
    }
    res.sort(ByKey{ .keys = res.keys() });
    const sum = f.summary();
    const value = try object(a, &.{
        .{ "success", .{ .bool = all_ok } },
        .{ "results", .{ .object = res } },
        .{ "strings", .{ .object = b.strings } },
        .{ "jobs", try object(a, &.{
            .{ "jobs", int(sum.jobs) },
            .{ "cached", int(sum.cached) },
            .{ "ran", int(sum.ran) },
            .{ "failed", int(sum.failed) },
        }) },
    });
    return std.mem.concat(a, u8, &.{ try json.Stringify.valueAlloc(a, value, .{ .whitespace = .indent_2 }), "\n" });
}

const Entry = struct { ok: bool, value: json.Value };

/// A field of an object: its name and its value.
const Field = struct { []const u8, json.Value };

/// The object of `fields`, in their order. Its room is made once, so a field is never the one whose room fails.
fn object(a: Allocator, fields: []const Field) Allocator.Error!json.Value {
    var o = json.ObjectMap.init(a);
    try o.ensureTotalCapacity(fields.len);
    for (fields) |x| o.putAssumeCapacity(x[0], x[1]);
    return .{ .object = o };
}

/// An object with no field: it holds no room.
fn empty(a: Allocator) json.Value {
    return .{ .object = json.ObjectMap.init(a) };
}

/// The array of `items`.
fn array(a: Allocator, items: []const json.Value) Allocator.Error!json.Value {
    var l = json.Array.init(a);
    try l.appendSlice(items);
    return .{ .array = l };
}

/// Orders the results by their target, bytewise: the report does not depend on the order the jobs took their slots in.
const ByKey = struct {
    keys: []const []const u8,

    pub fn lessThan(c: ByKey, x: usize, y: usize) bool {
        return std.mem.order(u8, c.keys[x], c.keys[y]) == .lt;
    }
};

/// `n` as a JSON integer; past the largest one, the largest.
fn int(n: u64) json.Value {
    return .{ .integer = std.math.cast(i64, n) orelse std.math.maxInt(i64) };
}

const Builder = struct {
    a: Allocator,
    store: ObjectStore,
    strings: json.ObjectMap,

    /// The id of `text` in `strings`: its number, given once for each text.
    fn id(b: *Builder, s: []const u8) Allocator.Error!json.Value {
        const t = try utf8(b.a, s);
        var it = b.strings.iterator();
        while (it.next()) |kv| if (std.mem.eql(u8, kv.value_ptr.string, t)) return .{ .string = kv.key_ptr.* };
        const key = try std.fmt.allocPrint(b.a, "{d}", .{b.strings.count()});
        try b.strings.put(key, .{ .string = t });
        return .{ .string = key };
    }

    /// The entry of the target of the job stream `st`.
    fn job(b: *Builder, st: *const log.Stream) anyerror!Entry {
        const a = b.a;
        var start: ?record.JobStart = null;
        var fin: ?record.Finish = null;
        var failure: ?record.Failure = null;
        for (st.events.items) |e| switch (e.body) {
            .job_start => |x| start = x,
            .failure => |x| failure = x,
            .finish => |x| fin = x,
            else => {},
        };
        const status: Status = if (fin) |x| switch (x.outcome) {
            .hit => .hit,
            .built => .ran,
            .failed, .refused, .pending => .failed,
        } else .failed;
        // A failure counts only for the run that finished failed.
        if (fin == null or fin.?.outcome != .failed) failure = null;
        const ok = status == .hit or status == .ran;
        const label = try utf8(a, if (fin) |x| x.label else st.target());

        var outputs = json.ObjectMap.init(a);
        var paths = json.Array.init(a);
        if (fin) |x| for (x.outputs) |out| {
            const p = try utf8(a, out.path);
            try paths.append(.{ .string = p });
            try outputs.put(p, try outputValue(a, out.what));
        };

        var message: ?[]const u8 = null;
        if (fin) |x| {
            if (x.message.len != 0) message = x.message;
        } else message = "the job has not finished: it is still running, or it ended in an error that left no finish event";

        var err: ?json.Value = null;
        var failing: json.Value = .null;
        var lg: json.Value = .null;
        if (failure) |x| {
            const name = try record.actionName(a, x.action);
            var ae: [6]Field = undefined;
            var n: usize = 0;
            ae[n] = .{ "key", try object(a, &.{.{ "owner", .{ .string = label } }}) };
            n += 1;
            ae[n] = .{ "name", try object(a, &.{
                .{ "category", .{ .string = try utf8(a, x.action.category) } },
                .{ "identifier", .{ .string = try utf8(a, x.action.identifier) } },
            }) };
            n += 1;
            if (try b.content(x.stdout)) |text| {
                ae[n] = .{ "stdout_content", try b.id(text) };
                n += 1;
            }
            if (try b.content(x.stderr)) |text| {
                ae[n] = .{ "stderr_content", try b.id(text) };
                n += 1;
            }
            ae[n] = .{ "stdout_digest", try blobValue(a, x.stdout) };
            ae[n + 1] = .{ "stderr_digest", try blobValue(a, x.stderr) };
            n += 2;
            const said = try std.fmt.allocPrint(a, "action `{s}` {s}", .{ name, try log.statusText(a, x.status) });
            err = try object(a, &.{
                .{ "message_content", try b.id(said) },
                .{ "action_error", try object(a, ae[0..n]) },
            });
            failing = .{ .string = try utf8(a, name) };
            lg = try object(a, &.{
                .{ "stdout", try blobValue(a, x.stdout) },
                .{ "stderr", try blobValue(a, x.stderr) },
            });
        } else if (message) |m| err = try object(a, &.{.{ "message_content", try b.id(m) }});
        var one: [1]json.Value = undefined;
        var errs: []const json.Value = &.{};
        if (err) |e| {
            one[0] = e;
            errs = &one;
        }
        const errors = try array(a, errs);

        const value = try object(a, &.{
            .{ "success", .{ .string = if (ok) "SUCCESS" else "FAIL" } },
            .{ "status", .{ .string = @tagName(status) } },
            .{ "label", .{ .string = label } },
            .{ "key", if (start) |x| try hexValue(a, x.key) else .null },
            .{ "result", if (fin) |x| (if (x.result) |d| try hexValue(a, d) else .null) else .null },
            .{ "outputs", .{ .object = outputs } },
            .{ "failing_action", failing },
            .{ "log", lg },
            .{ "message", if (message) |m| .{ .string = try utf8(a, m) } else .null },
            .{ "configured", try configured(a, if (start) |x| x.platform else "", ok, .{ .array = paths }, errors) },
            .{ "errors", errors },
        });
        return .{ .ok = ok, .value = value };
    }

    /// The entry of a target the client skipped.
    fn skipped(b: *Builder, x: record.Skip) anyerror!json.Value {
        const a = b.a;
        return object(a, &.{
            .{ "success", .{ .string = "FAIL" } },
            .{ "status", .{ .string = @tagName(Status.skipped) } },
            .{ "label", .{ .string = try utf8(a, x.target) } },
            .{ "key", if (x.key) |d| try hexValue(a, d) else .null },
            .{ "result", .null },
            .{ "outputs", empty(a) },
            .{ "failing_action", .null },
            .{ "log", .null },
            .{ "message", .{ .string = try utf8(a, x.reason) } },
            .{ "configured", empty(a) },
            .{ "errors", try array(a, &.{try object(a, &.{.{ "message_content", try b.id(x.reason) }})}) },
        });
    }

    /// The text of the blob `blob`, when the store holds it and it is UTF-8.
    fn content(b: *Builder, blob: record.Blob) anyerror!?[]const u8 {
        const bytes = try records.get_blob(b.a, b.store, blob) orelse return null;
        if (!std.unicode.utf8ValidateSlice(bytes)) return null;
        return bytes;
    }
};

/// `configured`: the platform's entry, as Buck2 has one per configuration (none when the platform is not known).
fn configured(a: Allocator, platform: []const u8, ok: bool, paths: json.Value, errors: json.Value) Allocator.Error!json.Value {
    if (platform.len == 0) return empty(a);
    return object(a, &.{.{ try utf8(a, platform), try object(a, &.{
        .{ "success", .{ .string = if (ok) "SUCCESS" else "FAIL" } },
        .{ "outputs", try object(a, &.{.{ "DEFAULT", paths }}) },
        .{ "errors", errors },
    }) }});
}

fn outputValue(a: Allocator, w: store.ac_record.What) Allocator.Error!json.Value {
    return switch (w) {
        .file => |f| object(a, &.{
            .{ "kind", .{ .string = "file" } },
            .{ "digest", try hexValue(a, f.blob.sha256) },
            .{ "size", int(f.blob.size) },
            .{ "mode", .{ .string = try std.fmt.allocPrint(a, "{o:0>4}", .{f.mode}) } },
        }),
        .directory => |d| object(a, &.{
            .{ "kind", .{ .string = "directory" } },
            .{ "digest", try hexValue(a, d) },
        }),
        .symlink => |t| object(a, &.{
            .{ "kind", .{ .string = "symlink" } },
            .{ "target", .{ .string = try utf8(a, t) } },
        }),
    };
}

fn blobValue(a: Allocator, b: record.Blob) Allocator.Error!json.Value {
    return object(a, &.{
        .{ "sha256", try hexValue(a, b.sha256) },
        .{ "size", int(b.size) },
    });
}

fn hexValue(a: Allocator, d: record.Digest) Allocator.Error!json.Value {
    return .{ .string = try a.dupe(u8, &log.hex(d)) };
}

/// A copy of `s` in `a`, each byte that does not begin a valid UTF-8 sequence replaced by `?`.
pub fn utf8(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    if (std.unicode.utf8ValidateSlice(s)) return a.dupe(u8, s);
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < s.len) {
        const n = std.unicode.utf8ByteSequenceLength(s[i]) catch 0;
        if (n != 0 and i + n <= s.len and std.unicode.utf8ValidateSlice(s[i..][0..n])) {
            try out.appendSlice(a, s[i..][0..n]);
            i += n;
        } else {
            try out.append(a, '?');
            i += 1;
        }
    }
    return out.items;
}
