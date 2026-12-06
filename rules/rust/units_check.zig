//! units_check: `units.json` (`:units`, rules/rust/units.bzl) held against the committed table, buildrules.lock.bzl
//! (docs/design/cargo-units.md, section 4, check 1). While Buck2 builds the crates from the table, the two must name the same units:
//!   - the same unit ids, and for each id the same body (the table's UNITS against units.json's `units`);
//!   - the same members, the same verbs of each, and for each member and verb the same roots (MEMBERS against `members`).
//! Nothing else of either file is compared. A table that is stale, or a generator that writes a unit other than the table's, fails by
//! unit id: one line per difference, sorted by unit id, then by member and verb.
//!
//! usage: units_check --units FILE --table FILE --out FILE
//!
//! Status 0 when the two agree, and `--out` is written (one line: how many units and members were compared); 1 for a difference or a
//! file that cannot be read as what it should be, each named, with nothing written; 2 for a wrong flag, with the usage.

const std = @import("std");
const val = @import("val");
const Allocator = std.mem.Allocator;
const Value = val.Value;

pub const usage =
    \\usage: units_check --units FILE --table FILE --out FILE
    \\
;

/// What a stale table is fixed with, in the workspace root (a difference can also be the generator's, which this does not fix).
pub const fix = "if the table is stale, `buck2 build //:sync --out .` writes it again";

pub const Args = struct { units: []const u8, table: []const u8, out: []const u8 };

pub const Error = error{ Usage, Refused, OutOfMemory };

fn say(a: Allocator, why: *std.ArrayList(u8), e: Error, comptime fmt: []const u8, args: anytype) Error {
    try why.print(a, fmt, args);
    return e;
}

pub fn parseArgs(a: Allocator, argv: []const []const u8, why: *std.ArrayList(u8)) Error!Args {
    var slots = [_]?[]const u8{ null, null, null };
    const names = [_][]const u8{ "--units", "--table", "--out" };
    var i: usize = 0;
    while (i < argv.len) : (i += 2) {
        const at = for (names, 0..) |n, k| {
            if (std.mem.eql(u8, argv[i], n)) break k;
        } else return say(a, why, error.Usage, "unknown argument {s}", .{argv[i]});
        if (i + 1 >= argv.len) return say(a, why, error.Usage, "{s} needs a value", .{argv[i]});
        if (slots[at] != null) return say(a, why, error.Usage, "{s} given twice", .{argv[i]});
        slots[at] = argv[i + 1];
    }
    for (slots, names) |s, n| if (s == null) return say(a, why, error.Usage, "{s} is required", .{n});
    return .{ .units = slots[0].?, .table = slots[1].?, .out = slots[2].? };
}

/// The differences between the units and members of `units.json` (`got`) and of the table (`want`): one line each, in the order of the
/// file's comment, empty when they agree.
pub fn compare(a: Allocator, want_units: Value, want_members: Value, got_units: Value, got_members: Value) Error![]const []const u8 {
    var out = std.ArrayList([]const u8).empty;
    for (try keysOf(a, want_units, got_units)) |id| {
        const w = val.get(want_units, id);
        const g = val.get(got_units, id);
        if (g == null) {
            try out.append(a, try std.fmt.allocPrint(a, "unit {s}: in the table, not in units.json", .{id}));
        } else if (w == null) {
            try out.append(a, try std.fmt.allocPrint(a, "unit {s}: in units.json, not in the table", .{id}));
        } else if (!val.eql(w.?, g.?)) {
            try out.append(a, try std.fmt.allocPrint(a, "unit {s}: the bodies differ{s}", .{ id, try fieldsDiffering(a, w.?, g.?) }));
        }
    }
    for (try keysOf(a, want_members, got_members)) |m| {
        const w = val.get(want_members, m);
        const g = val.get(got_members, m);
        if (g == null) {
            try out.append(a, try std.fmt.allocPrint(a, "member {s}: in the table, not in units.json", .{m}));
            continue;
        }
        if (w == null) {
            try out.append(a, try std.fmt.allocPrint(a, "member {s}: in units.json, not in the table", .{m}));
            continue;
        }
        if (w.? != .object and g.? != .object) {
            // neither has verbs to compare: the two values themselves
            if (!val.eql(w.?, g.?)) try out.append(a, try std.fmt.allocPrint(a, "member {s}: the records differ", .{m}));
            continue;
        }
        for (try keysOf(a, w.?, g.?)) |verb| {
            const wv = val.get(w.?, verb);
            const gv = val.get(g.?, verb);
            if (gv == null) {
                try out.append(a, try std.fmt.allocPrint(a, "member {s} {s}: in the table, not in units.json", .{ m, verb }));
            } else if (wv == null) {
                try out.append(a, try std.fmt.allocPrint(a, "member {s} {s}: in units.json, not in the table", .{ m, verb }));
            } else if (wv.? != .object and gv.? != .object) {
                if (!val.eql(wv.?, gv.?)) try out.append(a, try std.fmt.allocPrint(a, "member {s} {s}: the records differ", .{ m, verb }));
            } else {
                const wr = rootsOf(wv.?);
                const gr = rootsOf(gv.?);
                if (!val.eql(wr, gr)) try out.append(a, try std.fmt.allocPrint(a, "member {s} {s}: the roots differ: the table has {s}, units.json has {s}", .{ m, verb, try json(a, wr), try json(a, gr) }));
            }
        }
    }
    return out.items;
}

/// The roots of a member's record for one verb; null when it has none.
fn rootsOf(rec: Value) Value {
    return val.get(rec, "roots") orelse .null;
}

/// The keys of two objects, each once, sorted. A value that is not an object has none.
fn keysOf(a: Allocator, x: Value, y: Value) Error![]const []const u8 {
    var seen = std.StringArrayHashMap(void).init(a);
    for ([_]Value{ x, y }) |v| if (v == .object) for (v.object.keys()) |k| try seen.put(k, {});
    const keys = try a.dupe([]const u8, seen.keys());
    std.mem.sort([]const u8, keys, {}, lessStr);
    return keys;
}

fn lessStr(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// ` in f, g`: the fields of two unit bodies whose values differ, or that one of them lacks; empty when a body is not an object.
fn fieldsDiffering(a: Allocator, w: Value, g: Value) Error![]const u8 {
    if (w != .object or g != .object) return "";
    var names = std.ArrayList([]const u8).empty;
    for (try keysOf(a, w, g)) |f| {
        const x = val.get(w, f) orelse .null;
        const y = val.get(g, f) orelse .null;
        if (val.get(w, f) == null or val.get(g, f) == null or !val.eql(x, y)) try names.append(a, f);
    }
    return std.fmt.allocPrint(a, " in {s}", .{try std.mem.join(a, ", ", names.items)});
}

fn json(a: Allocator, v: Value) Error![]const u8 {
    return std.json.Stringify.valueAlloc(a, v, .{}) catch return error.OutOfMemory;
}

fn read(a: Allocator, cwd: std.fs.Dir, path: []const u8, flag: []const u8, why: *std.ArrayList(u8)) Error![]const u8 {
    return cwd.readFileAlloc(a, path, 1 << 30) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => say(a, why, error.Refused, "{s} {s}: cannot be read ({s})", .{ flag, path, @errorName(e) }),
    };
}

/// `name` of `doc`, an object, or a refusal naming the file.
fn objectAt(a: Allocator, doc: ?Value, path: []const u8, name: []const u8, why: *std.ArrayList(u8)) Error!Value {
    const v = doc orelse return say(a, why, error.Refused, "{s}: no {s}", .{ path, name });
    if (v != .object) return say(a, why, error.Refused, "{s}: {s} is not a dict", .{ path, name });
    return v;
}

/// The check of `args`: the line `--out` gets when the two agree, or `error.Refused` with every difference in `why`.
pub fn check(a: Allocator, cwd: std.fs.Dir, args: Args, why: *std.ArrayList(u8)) Error![]const u8 {
    const units_text = try read(a, cwd, args.units, "--units", why);
    const table_text = try read(a, cwd, args.table, "--table", why);
    const doc = std.json.parseFromSliceLeaky(Value, a, units_text, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return say(a, why, error.Refused, "{s}: not JSON ({s})", .{ args.units, @errorName(e) }),
    };
    const got_units = try objectAt(a, val.get(doc, "units"), args.units, "units", why);
    const got_members = try objectAt(a, val.get(doc, "members"), args.units, "members", why);
    const want_units = try objectAt(a, try named(a, table_text, args.table, "UNITS", why), args.table, "UNITS", why);
    const want_members = try objectAt(a, try named(a, table_text, args.table, "MEMBERS", why), args.table, "MEMBERS", why);
    const diffs = try compare(a, want_units, want_members, got_units, got_members);
    if (diffs.len != 0) {
        try why.print(a, "{d} difference(s) between {s} and the table {s} ({s}):", .{ diffs.len, args.units, args.table, fix });
        for (diffs) |d| try why.print(a, "\n  {s}", .{d});
        return error.Refused;
    }
    return std.fmt.allocPrint(a, "units.json is the table: {d} unit(s), {d} member(s)\n", .{ got_units.object.count(), got_members.object.count() });
}

fn named(a: Allocator, text: []const u8, path: []const u8, name: []const u8, why: *std.ArrayList(u8)) Error!?Value {
    return val.readNamed(a, text, name) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.BadLiteral => say(a, why, error.Refused, "{s}: {s} is not a literal", .{ path, name }),
    };
}

/// The command: 0 when units.json is the table (and `--out` is written), 1 for a difference or a file that cannot be read, 2 for a
/// wrong flag, its message in `err`; an error writing `--out` is returned.
pub fn run(a: Allocator, cwd: std.fs.Dir, argv: []const []const u8, err: *std.ArrayList(u8)) !u8 {
    var why = std.ArrayList(u8).empty;
    const args = parseArgs(a, argv, &why) catch |e| switch (e) {
        error.Usage => {
            try err.print(a, "units_check: {s}\n{s}", .{ why.items, usage });
            return 2;
        },
        else => return e,
    };
    const line = check(a, cwd, args, &why) catch |e| {
        if (e != error.Refused) return e;
        try err.print(a, "units_check: {s}\n", .{why.items});
        return 1;
    };
    try cwd.writeFile(.{ .sub_path = args.out, .data = line });
    return 0;
}
