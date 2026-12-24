//! The command line of `buildrules build`, `test` and `run`, read into `Args`: the patterns, the flags of the verb, and for `run` the
//! arguments after `--`. Nothing is resolved here (request.zig reads the patterns, `--platform` and `--config` against RULES.toml); a
//! command line that is not one of the verb's is refused with a message (`Refusal`), the command's usage error.

const std = @import("std");
const runner = @import("runner");
const Allocator = std.mem.Allocator;

pub const Verb = runner.Verb;

/// One `--config KEY=VALUE`, as written: the key before the first `=`, the value after it.
pub const Config = struct { key: []const u8, value: []const u8 };

pub const Args = struct {
    verb: Verb,
    /// The patterns, in the order of the command line: at least one for `build` and `test`, exactly one target for `run`.
    patterns: []const []const u8,
    /// `--tree T`: the digest of a captured tree.
    tree: ?[32]u8 = null,
    /// `--platform LABEL`, as written.
    platform: ?[]const u8 = null,
    /// Each `--config KEY=VALUE`, in the order of the command line.
    config: []const Config = &.{},
    /// False with `--no-keep-going`; `--keep-going` is the default.
    keep_going: bool = true,
    /// `--out DIR` (`build` only); `-` is standard output.
    out: ?[]const u8 = null,
    /// `--json` (`build` and `test`).
    json: bool = false,
    /// `--build-report FILE`.
    report: ?[]const u8 = null,
    /// `--jobs N`: how many target jobs run at once; null when not given.
    jobs: ?u32 = null,
    /// `--store DIR`, as written.
    store: ?[]const u8 = null,
    /// What follows `--` (`run` only), verbatim.
    args: []const []const u8 = &.{},
};

/// Why a command line was refused.
pub const Refusal = struct { message: []const u8 = "" };

pub const Error = error{ OutOfMemory, Usage };

/// The flags each verb takes. `run` builds one target and runs it, so it has no `--out`, no `--json` (its standard output is the
/// program's) and nothing to keep going past.
fn takes(verb: Verb, flag: []const u8) bool {
    const all = [_][]const u8{ "--tree", "--platform", "--config", "--build-report", "--jobs", "--store" };
    for (all) |f| if (std.mem.eql(u8, f, flag)) return true;
    if (verb == .run) return false;
    const many = [_][]const u8{ "--keep-going", "--no-keep-going", "--json" };
    for (many) |f| if (std.mem.eql(u8, f, flag)) return true;
    return verb == .build and std.mem.eql(u8, flag, "--out");
}

/// Reads `argv` (the arguments after the verb) for `verb`. A refusal is `error.Usage` with its message in `refusal`, made in `a`.
pub fn parse(a: Allocator, verb: Verb, argv: []const []const u8, refusal: *Refusal) Error!Args {
    var out: Args = .{ .verb = verb, .patterns = &.{} };
    var patterns: std.ArrayList([]const u8) = .empty;
    var config: std.ArrayList(Config) = .empty;
    var tree: ?[]const u8 = null;
    var keep: ?[]const u8 = null;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.eql(u8, arg, "--")) {
            if (verb != .run) return refuse(a, refusal, "ARGS after -- are for run only", .{});
            out.args = argv[i + 1 ..];
            break;
        }
        if (!std.mem.startsWith(u8, arg, "-")) {
            try patterns.append(a, arg);
            continue;
        }
        if (!takes(verb, arg)) return refuse(a, refusal, "unknown argument {s}", .{arg});
        if (std.mem.eql(u8, arg, "--json")) {
            if (out.json) return refuse(a, refusal, "--json given twice", .{});
            out.json = true;
            continue;
        }
        if (std.mem.endsWith(u8, arg, "keep-going")) {
            if (keep) |k| return refuse(a, refusal, "{s} after {s}: give one", .{ arg, k });
            keep = arg;
            out.keep_going = std.mem.eql(u8, arg, "--keep-going");
            continue;
        }
        if (i + 1 == argv.len) return refuse(a, refusal, "{s} needs a value", .{arg});
        i += 1;
        const value = argv[i];
        if (std.mem.eql(u8, arg, "--config")) {
            const eq = std.mem.indexOfScalar(u8, value, '=') orelse 0;
            if (eq == 0) return refuse(a, refusal, "--config takes KEY=VALUE, not {s}", .{value});
            try config.append(a, .{ .key = value[0..eq], .value = value[eq + 1 ..] });
            continue;
        }
        if (std.mem.eql(u8, arg, "--jobs")) {
            if (out.jobs != null) return refuse(a, refusal, "--jobs given twice", .{});
            out.jobs = jobCount(value) orelse return refuse(a, refusal, "--jobs takes a number from 1 to {d}, not {s}", .{ max_jobs, value });
            continue;
        }
        const slot: *?[]const u8 = if (std.mem.eql(u8, arg, "--tree")) &tree else if (std.mem.eql(u8, arg, "--platform")) &out.platform else if (std.mem.eql(u8, arg, "--out")) &out.out else if (std.mem.eql(u8, arg, "--store")) &out.store else &out.report;
        if (slot.* != null) return refuse(a, refusal, "{s} given twice", .{arg});
        slot.* = value;
    }
    if (tree) |text| out.tree = digest(text) orelse return refuse(a, refusal, "--tree takes the SHA-256 digest of a tree, 64 lowercase hexadecimal digits, not {s}", .{text});
    if (out.json and out.out != null and std.mem.eql(u8, out.out.?, "-")) return refuse(a, refusal, "--json and --out - both write standard output: give one", .{});
    out.patterns = patterns.items;
    out.config = config.items;
    if (verb == .run) {
        if (out.patterns.len != 1) return refuse(a, refusal, "run takes one TARGET, not {d}", .{out.patterns.len});
    } else if (out.patterns.len == 0) return refuse(a, refusal, "give at least one TARGET", .{});
    return out;
}

/// The most target jobs `--jobs` allows at once.
pub const max_jobs: u32 = 1024;

/// The decimal number `text` reads as, from 1 to `max_jobs`; null for any other text.
fn jobCount(text: []const u8) ?u32 {
    // parseInt takes a sign and `_` between digits; a count is decimal digits only.
    for (text) |c| if (!std.ascii.isDigit(c)) return null;
    const n = std.fmt.parseInt(u32, text, 10) catch return null;
    return if (n >= 1 and n <= max_jobs) n else null;
}

/// The 32 bytes of 64 lowercase hexadecimal digits; null for any other text.
fn digest(text: []const u8) ?[32]u8 {
    if (text.len != 64) return null;
    var out: [32]u8 = undefined;
    for (&out, 0..) |*b, k| b.* = (nibble(text[2 * k]) orelse return null) << 4 | (nibble(text[2 * k + 1]) orelse return null);
    return out;
}

fn nibble(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        else => null,
    };
}

fn refuse(a: Allocator, refusal: *Refusal, comptime fmt: []const u8, args: anytype) Error {
    refusal.message = std.fmt.allocPrint(a, fmt, args) catch return error.OutOfMemory;
    return error.Usage;
}
