//! The tables of the harness (README.md): buck2/PINS.tsv, the pins of the files of Buck2 copied here, and a group's cases.tsv and
//! exclusions.tsv, written by hand from Buck2's tests.
//!
//! A table is lines of tab-separated fields, every field non-empty; an empty line and a line starting with `#` are skipped. A line with
//! another number of fields than its table has, a field the table does not accept, or an id given twice is an error naming the table and
//! the line.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;

pub const Error = error{ OutOfMemory, Refused };

/// Why a call answered `error.Refused`: the message, allocated from `a`.
pub const Diag = struct {
    a: Allocator,
    message: []const u8 = "",

    pub fn fail(d: *Diag, comptime fmt: []const u8, args: anytype) Error {
        return d.refuse(std.fmt.allocPrint(d.a, fmt, args));
    }

    /// The one place a refusal's message is kept, or its allocation's failure answered, whatever the message's format.
    fn refuse(d: *Diag, message: Allocator.Error![]u8) Error {
        d.message = try message;
        return error.Refused;
    }
};

/// A row of PINS.tsv: one file of Buck2.
pub const Pin = struct {
    line: usize,
    /// Its path under buck2/, or `-` for a file pinned but not copied.
    file: []const u8,
    /// `owner/repository:path`.
    upstream: []const u8,
    commit: []const u8,
    /// Lowercase hex.
    sha256: []const u8,
    size: u64,
};

/// What a case reads: the command's stdout or stderr; or, of a `build`, the bytes of the one default output of a target (`output:LABEL`,
/// what Buck2's `output_for_target` gives a test to read) or its permission bits as three octal digits (`mode:LABEL`, `644` or `755`:
/// the executor writes no other). LABEL is `cell//package:name`, or `//package:name` in the root cell.
pub const Stream = union(enum) {
    stdout,
    stderr,
    output: []const u8,
    mode: []const u8,

    /// The stream as cases.tsv writes it, or null when `s` is none.
    pub fn parse(s: []const u8) ?Stream {
        if (std.mem.eql(u8, s, "stdout")) return .stdout;
        if (std.mem.eql(u8, s, "stderr")) return .stderr;
        inline for (.{ "output", "mode" }) |kind| {
            const prefix = kind ++ ":";
            if (std.mem.startsWith(u8, s, prefix)) {
                const label = s[prefix.len..];
                if (std.mem.indexOf(u8, label, "//") == null or std.mem.indexOfScalar(u8, label, ':') == null) return null;
                return @unionInit(Stream, kind, label);
            }
        }
        return null;
    }
};

/// How a case reads its stream: holds the text, lacks it, is exactly it, is exactly it once each configuration hash is `<HASH>` (`hashed`,
/// Buck2's `replace_hash()`), matches a golden file of the data directory as Buck2's `golden()` compares one, is the JSON value of the
/// text (`json`), or lists the targets of the text (`labels`, Buck2's `target_list()`) (verdict.zig). `exit` reads no stream: the exit
/// status is all the test asserts.
pub const Match = enum { contains, lacks, exact, hashed, golden, json, labels, exit };

/// A change a test makes to its data directory before it runs the command: the text written to a file of the copy (`path=text`), or
/// appended to it (`path+=text`, the file made when it is not there).
pub const Setup = struct {
    path: []const u8,
    text: []const u8,
    append: bool,
};

/// The exit status a case expects: one code, or any but 0 (Buck2's `expect_failure()`).
pub const Exit = union(enum) { code: u8, nonzero };

/// A row of cases.tsv: one command run over one data directory, and one thing its result must show.
pub const Case = struct {
    line: usize,
    id: []const u8,
    /// The data directory, a path under the group's directory of buck2/.
    dir: []const u8,
    /// Buck2's command line without `buck2`, its words separated by one space in the table; a word's `\s` is a space of the word, and
    /// its other escapes are read as the text's are.
    argv: []const []const u8,
    /// What the test changes in its data directory first, or null (`-`).
    setup: ?Setup,
    exit: Exit,
    /// Null for `exit`, which reads no stream.
    stream: ?Stream,
    match: Match,
    /// The text, its escapes read (`\n`, `\t`, `\s`, `\\`); for `golden`, the path of the golden file under the data directory; for `labels`,
    /// the labels separated by one space; for `exit`, empty.
    text: []const u8,
    /// The Rust test the row was written from: `test_x.rs:LINE`.
    source: []const u8,
};

/// The later work of the engine a test needs (README.md, "The tables"): the reason `later:<name>` of exclusions.tsv.
pub const Later = enum {
    /// `buck2 audit` and its subcommands (`cells`, `config`, `providers`, `visibility`, ...), which the engine has no command for over a
    /// tree.
    audit,
    /// A `.buckconfig` the translation refuses: a section, a key or an include RULES.toml has no form for, a cell's own `.buckconfig`.
    buckconfig,
    /// What the harness's build (build.zig: the engine's target jobs, executor and sandbox) does not do: a flag or a pattern of `buck2
    /// build` it does not take (`-c`, `--show-output`, `--out`, `--build-report`, a recursive pattern, a sub-target, ...), the build
    /// report, an action kind or a field the executor does not run (a remote-only or local-only executor, a cache probe),
    /// a configuration the target job cannot build a target in, a provider value its store cannot keep, a global or a check of analysis
    /// the target job lacks for anon targets (`PromiseArtifact`, the checks of an anon rule's attributes, a promise resolved in a
    /// dependency's analysis), `run`, `test`, `install`, `clean`, `bxl`, `expand-external-cell` and `aquery`.
    build,
    /// What the engine's `ctargets`, the text form of `buck2 ctargets`, does not do (`--json`, `--json-report`, `--output-attribute`,
    /// `--keep-going`, `--skip-missing-targets`, `--show-target-hash` and the target hash), configuration modifiers given on the command
    /// line (`?modifier` on a pattern, `--modifier`) and `.bucksettings.toml`; the configuration dependencies a configured dependency or a
    /// transition adds, and the checks Buck2 makes of what a transition gives; a transition function read with the analysis natives, whose
    /// `PlatformInfo` is not the one engine/config gives it.
    configurations,
    /// A `download_file` action: the target job refuses one, for it gives the executor no fetcher (engine/fetch has one, which the
    /// target job does not run yet), nor does the harness give it a network.
    download,
    /// A program of the host an action runs (`fbpython`, `python3`, `sh`, `bash`, `echo`, ...): Buck2 runs an action's command on the
    /// host, the engine's sandbox has only its declared inputs and the harness's toolbox (toolbox.zig: `cp`, `true`, `false`).
    @"host-programs",
    /// `load()` of a `.json` or `.toml` file, bound as its value.
    @"load-data",
    /// The arguments of `package()` beyond `visibility` and `within_view`: `visibility_exempt_targets` and its checks; what a PACKAGE
    /// file's `visibility` and `within_view` leave each target of its package; `enforce_within_view_intersection()`.
    @"package-visibility",
    /// What the engine's `uquery` and `cquery` do not take: a flag or an output form they do not have (`--output-format=starlark`,
    /// `--stack`, ...), a command run from a directory below the root, the output of a configuration rule's own target; a function or
    /// attribute type of the build files a query reads that the engine lacks (`oncall()`, `attrs.configuration_label()`), and a check or
    /// a canonical form Buck2 gives what it reads (a buck1 flavor, a type check at load, an `owner()` across a package boundary).
    query,
    /// `__internal__.sub_packages()`.
    @"sub-packages",
    /// A flag or an output form of `buck2 targets` the engine's `targets --json` does not have.
    targets,
};

/// Why a test is excluded: one of a closed list. The reasons are counted in the report, in this order.
pub const Reason = union(enum) {
    /// The test is about Buck2's daemon: preemption, cancellation, a restart, state kept from one command to the next.
    daemon,
    /// The test reads what Buck2's console shows.
    console,
    /// The test reads Buck2's event log, `buck2 log` or `buck2 rage`.
    log,
    /// The engine needs later work first.
    later: Later,

    /// The reason as exclusions.tsv writes it.
    pub fn text(r: Reason) []const u8 {
        return switch (r) {
            .daemon => "daemon-only",
            .console => "console-only",
            .log => "rage/log-only",
            .later => |l| switch (l) {
                inline else => |k| "later:" ++ @tagName(k),
            },
        };
    }

    /// The reason exclusions.tsv writes as `s`, or null when it is not one of the list.
    pub fn parse(s: []const u8) ?Reason {
        if (std.mem.eql(u8, s, "daemon-only")) return .daemon;
        if (std.mem.eql(u8, s, "console-only")) return .console;
        if (std.mem.eql(u8, s, "rage/log-only")) return .log;
        if (!std.mem.startsWith(u8, s, "later:")) return null;
        return .{ .later = std.meta.stringToEnum(Later, s["later:".len..]) orelse return null };
    }

    /// The position of the reason in the report's counts: the three of Buck2's own, then each later work in the order of `Later`.
    pub fn index(r: Reason) usize {
        return switch (r) {
            .daemon => 0,
            .console => 1,
            .log => 2,
            .later => |l| 3 + @as(usize, @intFromEnum(l)),
        };
    }

    /// Every reason, in the order of `index`.
    pub const all: [3 + @typeInfo(Later).@"enum".fields.len]Reason = blk: {
        var out: [3 + @typeInfo(Later).@"enum".fields.len]Reason = undefined;
        out[0] = .daemon;
        out[1] = .console;
        out[2] = .log;
        for (@typeInfo(Later).@"enum".fields, 3..) |f, i| out[i] = .{ .later = @enumFromInt(f.value) };
        break :blk out;
    };
};

/// A row of exclusions.tsv: a test of Buck2 the harness does not run, the reason from the closed list, and what in the test needs it.
pub const Exclusion = struct {
    line: usize,
    id: []const u8,
    source: []const u8,
    reason: Reason,
    /// The first thing in the test the engine cannot do, or what the test is about.
    why: []const u8,
};

const Row = struct { line: usize, fields: []const []const u8 };

/// The rows of the table `name`, each of `n` fields.
fn rows(a: Allocator, name: []const u8, bytes: []const u8, n: usize, d: *Diag) Error![]Row {
    var out: std.ArrayList(Row) = .empty;
    var it = std.mem.splitScalar(u8, bytes, '\n');
    var number: usize = 0;
    while (it.next()) |line| {
        number += 1;
        if (line.len == 0 or line[0] == '#') continue;
        var fields: std.ArrayList([]const u8) = .empty;
        var f = std.mem.splitScalar(u8, line, '\t');
        while (f.next()) |field| {
            if (field.len == 0) return d.fail("{s}:{d}: an empty field", .{ name, number });
            try fields.append(a, field);
        }
        if (fields.items.len != n) return d.fail("{s}:{d}: {d} fields, want {d}, separated by tabs", .{ name, number, fields.items.len, n });
        try out.append(a, .{ .line = number, .fields = try fields.toOwnedSlice(a) });
    }
    return out.toOwnedSlice(a);
}

fn isHex(s: []const u8, n: usize) bool {
    if (s.len != n) return false;
    for (s) |c| {
        if (!std.ascii.isDigit(c) and (c < 'a' or c > 'f')) return false;
    }
    return true;
}

/// Whether `p` is a relative path below a directory: not empty, no leading `/`, and no empty, `.` or `..` part.
pub fn isPath(p: []const u8) bool {
    if (p.len == 0 or p[0] == '/') return false;
    var parts = std.mem.splitScalar(u8, p, '/');
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

/// The rows of PINS.tsv.
pub fn pins(a: Allocator, bytes: []const u8, d: *Diag) Error![]Pin {
    var out: std.ArrayList(Pin) = .empty;
    for (try rows(a, "PINS.tsv", bytes, 5, d)) |r| {
        const f = r.fields;
        if (!std.mem.eql(u8, f[0], "-") and !isPath(f[0])) return d.fail("PINS.tsv:{d}: `{s}` is not a path under buck2/", .{ r.line, f[0] });
        if (std.mem.indexOfScalar(u8, f[1], ':') == null) return d.fail("PINS.tsv:{d}: the upstream `{s}` is not owner/repository:path", .{ r.line, f[1] });
        if (!isHex(f[2], 40)) return d.fail("PINS.tsv:{d}: the commit {s} is not 40 lowercase hex digits", .{ r.line, f[2] });
        if (!isHex(f[3], 64)) return d.fail("PINS.tsv:{d}: the sha256 {s} is not 64 lowercase hex digits", .{ r.line, f[3] });
        const size = std.fmt.parseUnsigned(u64, f[4], 10) catch return d.fail("PINS.tsv:{d}: the size {s} is not a number of bytes", .{ r.line, f[4] });
        if (!std.mem.eql(u8, f[0], "-")) {
            for (out.items) |p| {
                if (std.mem.eql(u8, p.file, f[0])) return d.fail("PINS.tsv:{d}: {s} is pinned on line {d} already", .{ r.line, f[0], p.line });
            }
        }
        try out.append(a, .{ .line = r.line, .file = f[0], .upstream = f[1], .commit = f[2], .sha256 = f[3], .size = size });
    }
    return out.toOwnedSlice(a);
}

/// Refuses `bytes`, the file `p.file`, unless it has the size and the sha256 of its row.
pub fn check(p: Pin, bytes: []const u8, d: *Diag) Error!void {
    if (bytes.len != p.size) return d.fail("{s} is {d} bytes, and PINS.tsv:{d} pins {d}: it is not the upstream file", .{ p.file, bytes.len, p.line, p.size });
    var digest: [Sha256.digest_length]u8 = undefined;
    Sha256.hash(bytes, &digest, .{});
    const hex = std.fmt.bytesToHex(digest, .lower);
    if (!std.mem.eql(u8, &hex, p.sha256)) return d.fail("{s} has sha256 {s}, and PINS.tsv:{d} pins {s}: it is not the upstream file", .{ p.file, &hex, p.line, p.sha256 });
}

/// Refuses a source that is not `test_x.rs:LINE`.
fn source(name: []const u8, line: usize, s: []const u8, d: *Diag) Error!void {
    const colon = std.mem.lastIndexOfScalar(u8, s, ':') orelse return d.fail("{s}:{d}: the source `{s}` is not FILE.rs:LINE", .{ name, line, s });
    const valid = std.mem.endsWith(u8, s[0..colon], ".rs") and (std.fmt.parseUnsigned(u32, s[colon + 1 ..], 10) catch 0) > 0;
    if (!valid) return d.fail("{s}:{d}: the source `{s}` is not FILE.rs:LINE", .{ name, line, s });
}

/// `s` with its escapes read: `\n`, `\t`, `\s` (a space) and `\\`.
fn unescape(a: Allocator, line: usize, s: []const u8, d: *Diag) Error![]const u8 {
    // What is read is never longer than `s`: an escape is two bytes for one.
    var out: std.ArrayList(u8) = try .initCapacity(a, s.len);
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] != '\\') {
            out.appendAssumeCapacity(s[i]);
            continue;
        }
        i += 1;
        const c: u8 = if (i < s.len) switch (s[i]) {
            'n' => '\n',
            't' => '\t',
            's' => ' ',
            '\\' => '\\',
            else => 0,
        } else 0;
        if (c == 0) return d.fail("cases.tsv:{d}: `{s}` holds a backslash that is not \\n, \\t, \\s or \\\\", .{ line, s });
        out.appendAssumeCapacity(c);
    }
    return out.toOwnedSlice(a);
}

/// The setup field of cases.tsv: `-`, `path=text` or `path+=text`.
fn setup(a: Allocator, line: usize, s: []const u8, d: *Diag) Error!?Setup {
    if (std.mem.eql(u8, s, "-")) return null;
    const eq = std.mem.indexOfScalar(u8, s, '=') orelse return d.fail("cases.tsv:{d}: the setup `{s}` is not -, PATH=TEXT or PATH+=TEXT", .{ line, s });
    const append = eq > 0 and s[eq - 1] == '+';
    const path = s[0 .. eq - @intFromBool(append)];
    if (!isPath(path)) return d.fail("cases.tsv:{d}: the setup `{s}` writes `{s}`, which is not a path under the data directory", .{ line, s, path });
    return .{ .path = path, .text = try unescape(a, line, s[eq + 1 ..], d), .append = append };
}

/// The text field of cases.tsv for the match `m`, checked: a golden path, a JSON value, labels, `-` for `exit`, or escaped text.
fn caseText(a: Allocator, line: usize, m: Match, s: []const u8, d: *Diag) Error![]const u8 {
    switch (m) {
        .exit => {
            if (!std.mem.eql(u8, s, "-")) return d.fail("cases.tsv:{d}: the match exit reads no text, and the text is `{s}`, not -", .{ line, s });
            return "";
        },
        // Buck2's golden() refuses a path without `golden` in it; so does the table.
        .golden => {
            if (!(isPath(s) and std.mem.indexOf(u8, s, "golden") != null)) {
                return d.fail("cases.tsv:{d}: the golden `{s}` is not a path under the data directory holding `golden`", .{ line, s });
            }
            return s;
        },
        .labels => {
            var words = std.mem.splitScalar(u8, s, ' ');
            while (words.next()) |w| {
                if (std.mem.indexOf(u8, w, "//") == null or std.mem.indexOfScalar(u8, w, ':') == null) {
                    return d.fail("cases.tsv:{d}: `{s}` is not labels (cell//package:name) separated by one space", .{ line, s });
                }
            }
            return s;
        },
        // JSON has escapes of its own (a newline in a string is `\n`), so the text is read as written.
        .json => {
            _ = std.json.parseFromSliceLeaky(std.json.Value, a, s, .{}) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return d.fail("cases.tsv:{d}: the text `{s}` is not JSON", .{ line, s }),
            };
            return s;
        },
        .contains, .lacks, .exact, .hashed => return unescape(a, line, s, d),
    }
}

/// The rows of cases.tsv: id, data directory, command, setup, exit, stream, match, text and source.
pub fn cases(a: Allocator, bytes: []const u8, d: *Diag) Error![]Case {
    var out: std.ArrayList(Case) = .empty;
    for (try rows(a, "cases.tsv", bytes, 9, d)) |r| {
        const f = r.fields;
        for (out.items) |c| {
            if (std.mem.eql(u8, c.id, f[0])) return d.fail("cases.tsv:{d}: the id {s} is on line {d} already", .{ r.line, f[0], c.line });
        }
        if (!isPath(f[1])) return d.fail("cases.tsv:{d}: `{s}` is not a path under the group's directory", .{ r.line, f[1] });
        var argv: std.ArrayList([]const u8) = .empty;
        var words = std.mem.splitScalar(u8, f[2], ' ');
        while (words.next()) |w| {
            if (w.len == 0) return d.fail("cases.tsv:{d}: the command `{s}` has an empty word; its words are separated by one space", .{ r.line, f[2] });
            try argv.append(a, try unescape(a, r.line, w, d));
        }
        const before = try setup(a, r.line, f[3], d);
        const exit: Exit = if (std.mem.eql(u8, f[4], "nonzero")) .nonzero else .{
            .code = std.fmt.parseUnsigned(u8, f[4], 10) catch return d.fail("cases.tsv:{d}: the exit `{s}` is not 0 to 255 or `nonzero`", .{ r.line, f[4] }),
        };
        const match = std.meta.stringToEnum(Match, f[6]) orelse return d.fail("cases.tsv:{d}: the match `{s}` is not contains, lacks, exact, hashed, golden, json, labels or exit", .{ r.line, f[6] });
        const stream: ?Stream = if (match == .exit) null else Stream.parse(f[5]) orelse return d.fail("cases.tsv:{d}: the stream `{s}` is not stdout, stderr, output:LABEL or mode:LABEL", .{ r.line, f[5] });
        if (match == .exit and !std.mem.eql(u8, f[5], "-")) return d.fail("cases.tsv:{d}: the match exit reads no stream, and the stream is `{s}`, not -", .{ r.line, f[5] });
        const text = try caseText(a, r.line, match, f[7], d);
        try source("cases.tsv", r.line, f[8], d);
        try out.append(a, .{
            .line = r.line,
            .id = f[0],
            .dir = f[1],
            .argv = try argv.toOwnedSlice(a),
            .setup = before,
            .exit = exit,
            .stream = stream,
            .match = match,
            .text = text,
            .source = f[8],
        });
    }
    return out.toOwnedSlice(a);
}

/// The rows of exclusions.tsv: id, source, reason (one of `Reason`) and why.
pub fn exclusions(a: Allocator, bytes: []const u8, d: *Diag) Error![]Exclusion {
    var out: std.ArrayList(Exclusion) = .empty;
    for (try rows(a, "exclusions.tsv", bytes, 4, d)) |r| {
        const f = r.fields;
        for (out.items) |x| {
            if (std.mem.eql(u8, x.id, f[0])) return d.fail("exclusions.tsv:{d}: the id {s} is on line {d} already", .{ r.line, f[0], x.line });
        }
        try source("exclusions.tsv", r.line, f[1], d);
        const reason = Reason.parse(f[2]) orelse return d.fail("exclusions.tsv:{d}: the reason `{s}` is not daemon-only, console-only, rage/log-only or later:WORK (README.md)", .{ r.line, f[2] });
        try out.append(a, .{ .line = r.line, .id = f[0], .source = f[1], .reason = reason, .why = f[3] });
    }
    return out.toOwnedSlice(a);
}
