//! The toml-test corpus (toml-lang/toml-test, MIT; pinned in PINS.tsv) run over the parser and the writer.
//!
//! The corpus is not in this repository: the test reads the pinned archive (`toml-test.tar.gz`) and the directory it unpacks to
//! (`toml-test/`, its top directory stripped) from its data directory, BUILDRULES_TEST_WORK (engine/toml/BUCK). The cases run are the ones
//! upstream lists for TOML 1.0 (`tests/files-toml-1.0.0`), less the ones exclusions.tsv names with upstream's reason:
//!
//! - a valid case parses, its tree equals the tagged JSON beside it, and its tree emitted and parsed again is an equal tree that emits the
//!   same text;
//! - an invalid case fails with `error.InvalidToml` and a failure in its report: neither a success nor a crash.
//!
//! The counts are printed as `toml-test <version>: valid N/N invalid N/N`.

const std = @import("std");
const toml = @import("toml.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

const pins_tsv = @embedFile("PINS.tsv");
const exclusions_tsv = @embedFile("exclusions.tsv");

const Pin = struct {
    version: []const u8,
    commit: []const u8,
    url: []const u8,
    sha256: []const u8,
    size: u64,
};

/// The `toml-test` row of PINS.tsv.
fn pin() !Pin {
    var lines = std.mem.splitScalar(u8, pins_tsv, '\n');
    const head = lines.next() orelse return error.EmptyPins;
    try t.expectEqualStrings("name\tversion\tcommit\turl\tsha256\tsize\tlicense", head);
    while (lines.next()) |line| {
        var f = std.mem.splitScalar(u8, line, '\t');
        if (!std.mem.eql(u8, f.next() orelse continue, "toml-test")) continue;
        const p: Pin = .{
            .version = f.next() orelse return error.ShortRow,
            .commit = f.next() orelse return error.ShortRow,
            .url = f.next() orelse return error.ShortRow,
            .sha256 = f.next() orelse return error.ShortRow,
            .size = try std.fmt.parseInt(u64, f.next() orelse return error.ShortRow, 10),
        };
        try t.expectEqualStrings("MIT", f.next() orelse return error.ShortRow);
        return p;
    }
    return error.NoTomlTestRow;
}

fn work(a: Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.path.join(a, &.{ w, sub });
}

test "toml-test: the archive the corpus comes from is the one PINS.tsv pins, at its commit" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try pin();
    const bytes = try std.fs.cwd().readFileAlloc(a, try work(a, "toml-test.tar.gz"), 64 * 1024 * 1024);
    try t.expectEqual(p.size, bytes.len);
    var digest: [32]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    try t.expectEqualStrings(p.sha256, &hex);
    const want_url = try std.fmt.allocPrint(a, "https://github.com/toml-lang/toml-test/archive/{s}.tar.gz", .{p.commit});
    try t.expectEqualStrings(want_url, p.url);
    // The licence the corpus is used under is the archive's own.
    const license = try std.fs.cwd().readFileAlloc(a, try work(a, "toml-test/LICENSE"), 1 << 20);
    try t.expect(std.mem.indexOf(u8, license, "The MIT License") != null);
}

/// The cases exclusions.tsv names (`<valid|invalid>/<path>` without `.toml`), each with a reason.
fn excluded(a: Allocator) !std.StringHashMapUnmanaged([]const u8) {
    var out: std.StringHashMapUnmanaged([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, exclusions_tsv, '\n');
    try t.expectEqualStrings("case\tupstream reason", lines.next() orelse "");
    while (lines.next()) |line| {
        if (line.len == 0) continue;
        var f = std.mem.splitScalar(u8, line, '\t');
        const case = f.next().?;
        const reason = f.next() orelse "";
        if (reason.len == 0) {
            std.debug.print("exclusions.tsv: {s} has no reason\n", .{case});
            return error.ExclusionWithoutReason;
        }
        try out.put(a, case, reason);
    }
    return out;
}

const Outcome = union(enum) { pass, fail: []const u8 };

fn parseIn(a: Allocator, src: []const u8, report: *toml.Report) toml.Error!*toml.Table {
    return toml.parse(a, src, .{}, report);
}

fn emitted(a: Allocator, root: *const toml.Table) ![]u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    try toml.emit(&out.writer, a, root);
    return out.written();
}

fn runValid(a: Allocator, dir: std.fs.Dir, case: []const u8) !Outcome {
    const src = try dir.readFileAlloc(a, try std.fmt.allocPrint(a, "{s}.toml", .{case}), 16 << 20);
    const json_text = try dir.readFileAlloc(a, try std.fmt.allocPrint(a, "{s}.json", .{case}), 16 << 20);
    var report: toml.Report = .{};
    const root = parseIn(a, src, &report) catch |e| {
        const f = report.failure orelse return .{ .fail = @errorName(e) };
        return .{ .fail = try std.fmt.allocPrint(a, "{s} at {d}:{d}: {s}", .{ @errorName(e), f.line, f.column, f.class.message() }) };
    };
    const json = try std.json.parseFromSliceLeaky(std.json.Value, a, json_text, .{});
    if (json != .object or !matchTable(root, json.object)) return .{ .fail = "the tree differs from the expected JSON" };
    const text = try emitted(a, root);
    var again_report: toml.Report = .{};
    const again = parseIn(a, text, &again_report) catch {
        return .{ .fail = try std.fmt.allocPrint(a, "the emitted text does not parse ({any}):\n{s}", .{ again_report.failure, text }) };
    };
    if (!toml.Value.eql(.{ .table = root }, .{ .table = again })) return .{ .fail = try std.fmt.allocPrint(a, "the emitted text parses to another tree:\n{s}", .{text}) };
    if (!std.mem.eql(u8, text, try emitted(a, again))) return .{ .fail = "the emitted text does not emit as itself" };
    return .pass;
}

fn runInvalid(a: Allocator, dir: std.fs.Dir, case: []const u8) !Outcome {
    const src = try dir.readFileAlloc(a, try std.fmt.allocPrint(a, "{s}.toml", .{case}), 16 << 20);
    var report: toml.Report = .{};
    if (parseIn(a, src, &report)) |_| {
        return .{ .fail = "parsed" };
    } else |e| switch (e) {
        error.InvalidToml => if (report.failure == null) return .{ .fail = "no failure in the report" },
        error.OutOfMemory => return .{ .fail = "out of memory" },
    }
    return .pass;
}

/// A JSON object that encodes a scalar: exactly the keys `type` and `value`, both strings.
fn tagged(obj: std.json.ObjectMap) ?struct { type: []const u8, value: []const u8 } {
    if (obj.count() != 2) return null;
    const ty = obj.get("type") orelse return null;
    const v = obj.get("value") orelse return null;
    if (ty != .string or v != .string) return null;
    return .{ .type = ty.string, .value = v.string };
}

fn matchTable(table: *const toml.Table, obj: std.json.ObjectMap) bool {
    if (table.count() != obj.count()) return false;
    var it = obj.iterator();
    while (it.next()) |e| {
        const v = table.get(e.key_ptr.*) orelse return false;
        if (!matchValue(v, e.value_ptr.*)) return false;
    }
    return true;
}

fn matchValue(v: toml.Value, j: std.json.Value) bool {
    switch (j) {
        .array => |arr| {
            if (v != .array or v.array.items.items.len != arr.items.len) return false;
            for (v.array.items.items, arr.items) |x, y| {
                if (!matchValue(x, y)) return false;
            }
            return true;
        },
        .object => |obj| {
            if (tagged(obj)) |s| return matchScalar(v, s.type, s.value);
            return v == .table and matchTable(v.table, obj);
        },
        else => return false,
    }
}

fn matchScalar(v: toml.Value, ty: []const u8, s: []const u8) bool {
    const eq = std.mem.eql;
    if (eq(u8, ty, "string")) return v == .string and eq(u8, v.string, s);
    if (eq(u8, ty, "integer")) return v == .integer and v.integer == (std.fmt.parseInt(i64, s, 10) catch return false);
    if (eq(u8, ty, "bool")) return v == .boolean and eq(u8, s, if (v.boolean) "true" else "false");
    if (eq(u8, ty, "float")) {
        if (v != .float) return false;
        const want = std.fmt.parseFloat(f64, s) catch return false;
        if (std.math.isNan(want)) return std.math.isNan(v.float);
        return want == v.float;
    }
    const kind: toml.Datetime.Kind = if (eq(u8, ty, "datetime"))
        .offset_datetime
    else if (eq(u8, ty, "datetime-local"))
        .local_datetime
    else if (eq(u8, ty, "date-local"))
        .local_date
    else if (eq(u8, ty, "time-local"))
        .local_time
    else
        return false;
    return v == .datetime and v.datetime.kind == kind and sameDatetime(v.datetime.text, s);
}

/// The parts of a date-time's text that toml-test's JSON may spell differently from the source: the fraction of a second is compared
/// without its trailing zeros (`.6` is `.600`), and a zero offset is `Z` however written.
const DatetimeParts = struct { head: []const u8, fraction: []const u8, offset: []const u8 };

fn datetimeParts(s: []const u8) DatetimeParts {
    // The time starts after the date and its separator, or at 0 for a local time; the offset starts after the seconds and fraction.
    const time_at: usize = if (s.len >= 10 and s[4] == '-') @min(s.len, 11) else 0;
    var i = @min(s.len, time_at + 8);
    const head = s[0..i];
    var fraction: []const u8 = "";
    if (i < s.len and s[i] == '.') {
        const first = i + 1;
        i = first;
        while (i < s.len and std.ascii.isDigit(s[i])) i += 1;
        fraction = std.mem.trimEnd(u8, s[first..i], "0");
    }
    var offset = s[i..];
    if (std.mem.eql(u8, offset, "+00:00") or std.mem.eql(u8, offset, "-00:00") or std.mem.eql(u8, offset, "z")) offset = "Z";
    return .{ .head = head, .fraction = fraction, .offset = offset };
}

fn sameDatetime(got: []const u8, want: []const u8) bool {
    var buf: [64]u8 = undefined;
    if (want.len > buf.len) return false;
    // The JSON may write the separator as a space or a lower-case `t`, as the source may; the parser writes `T`.
    const w = buf[0..want.len];
    @memcpy(w, want);
    for (w) |*c| {
        if (c.* == 't' or c.* == ' ') c.* = 'T';
    }
    const g = datetimeParts(got);
    const x = datetimeParts(w);
    return std.mem.eql(u8, g.head, x.head) and std.mem.eql(u8, g.fraction, x.fraction) and std.mem.eql(u8, g.offset, x.offset);
}

test "toml-test: every TOML 1.0 case passes: valid cases parse to their JSON and round-trip through emit, invalid cases fail" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const p = try pin();
    var root = try std.fs.cwd().openDir(try work(a, "toml-test"), .{});
    defer root.close();
    var tests_dir = try root.openDir("tests", .{});
    defer tests_dir.close();
    const list = try tests_dir.readFileAlloc(a, "files-toml-1.0.0", 1 << 20);
    var skip = try excluded(a);
    var used = std.StringHashMapUnmanaged(void).empty;

    var valid_total: usize = 0;
    var valid_pass: usize = 0;
    var invalid_total: usize = 0;
    var invalid_pass: usize = 0;
    var failures: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, list, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (!std.mem.endsWith(u8, line, ".toml")) continue;
        const case = line[0 .. line.len - ".toml".len];
        const is_valid = std.mem.startsWith(u8, case, "valid/");
        if (!is_valid and !std.mem.startsWith(u8, case, "invalid/")) {
            std.debug.print("files-toml-1.0.0 lists {s}, neither valid/ nor invalid/\n", .{line});
            return error.UnknownCaseKind;
        }
        // Each case gets an arena of its own, so the memory of 600 cases is not held at once.
        var case_arena = std.heap.ArenaAllocator.init(t.allocator);
        defer case_arena.deinit();
        const ca = case_arena.allocator();
        const outcome = if (is_valid) try runValid(ca, tests_dir, case) else try runInvalid(ca, tests_dir, case);
        if (skip.get(case)) |reason| {
            try used.put(a, case, {});
            if (outcome == .pass) {
                try failures.print(a, "{s}: excluded ({s}) but passes; remove it from exclusions.tsv\n", .{ case, reason });
            }
            continue;
        }
        if (is_valid) valid_total += 1 else invalid_total += 1;
        switch (outcome) {
            .pass => if (is_valid) {
                valid_pass += 1;
            } else {
                invalid_pass += 1;
            },
            .fail => |why| try failures.print(a, "{s}: {s}\n", .{ case, why }),
        }
    }
    var it = skip.keyIterator();
    while (it.next()) |k| {
        if (!used.contains(k.*)) try failures.print(a, "{s}: in exclusions.tsv but not a TOML 1.0 case upstream\n", .{k.*});
    }
    std.debug.print("toml-test {s}: valid {d}/{d} invalid {d}/{d} (excluded {d})\n", .{ p.version, valid_pass, valid_total, invalid_pass, invalid_total, skip.count() });
    if (failures.items.len != 0) {
        std.debug.print("{s}", .{failures.items});
        return error.TomlTestCasesFailed;
    }
    // Upstream lists the TOML 1.0 cases: a list this short means the corpus was not found where it is looked for.
    try t.expect(valid_total > 100 and invalid_total > 300);
}
