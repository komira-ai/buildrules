// SPDX-License-Identifier: Apache-2.0
//! The checks of the gate (README.md), each fault one line:
//!
//!  1. For each family of codes (plan.zig), each directory under its root in the fixture tree is a fixture: its `expect.json`, written by
//!     hand, must be a report of docblocks (expect.zig) that names only codes of the family, and docblocks run on the fixture
//!     (plan.argv) must write that report byte for byte. Each code of the family must be named by the expect.json of a fixture.
//!  2. Each language of the runner table has the fixtures `pass`, `syntax_error` and `run_error` under `langs/<language>/`, each a
//!     `page.md` and the `expect.txt` its rows are held to; each directory there is a language of the table.
//!  3. Each program the first table of tools/docs/README.md names is given as a tool, and no flag in the help of a tool given holds
//!     `update`, `bless`, `accept` or `regenerate` (help.zig). A help that names no flag is a fault too: it could not be checked.
//!
//! A directory of the tree is what its files say: a fixture is a directory that holds a file. The faults are sorted, so the same tree
//! gives the same bytes; none holds the absolute path of the tree or of a program.

const std = @import("std");
const plan = @import("plan.zig");
const expect = @import("expect.zig");
const help = @import("help.zig");
const proc = @import("proc.zig");
const Allocator = std.mem.Allocator;

/// A tool whose help is checked: its name, as the README names it, and the program, by an absolute path.
pub const Tool = struct { name: []const u8, program: []const u8 };

pub const Input = struct {
    /// The fixture tree, by an absolute path.
    fixtures: []const u8,
    families: []const plan.Family,
    languages: []const []const u8,
    /// docblocks, and the fixture runner of the `run` fixtures, by absolute paths.
    docblocks: []const u8,
    runner: []const u8,
    /// A directory the gate writes the reports and work directories of the runs in, by an absolute path; it is there and empty.
    work: []const u8,
    tools: []const Tool,
    /// The text of tools/docs/README.md.
    readme: []const u8,
};

/// The largest expect.json, bind.txt, cli.txt and report the gate reads.
const max_file = 1 << 20;

/// A directory under a root of the tree, and its files (paths relative to it, sorted).
const Dir = struct { name: []const u8, files: []const []const u8 };

const Gate = struct {
    alloc: Allocator,
    in: Input,
    faults: std.ArrayList([]const u8) = .empty,
    /// The runs of docblocks so far: run n writes `<work>/<n>.json` and works in `<work>/<n>`.
    runs: usize = 0,
    /// An allocation of a fault failed: `check` gives error.OutOfMemory when it ends.
    oom: bool = false,

    /// Adds the fault `text`, formatted by the caller (`std.fmt.allocPrint`, its failure passed on here), so that the one branch on a
    /// failed allocation of a fault is this function's and a check goes on to its end.
    fn fault(g: *Gate, text: Allocator.Error![]u8) void {
        const line = text catch {
            g.oom = true;
            return;
        };
        g.faults.append(g.alloc, line) catch {
            g.oom = true;
        };
    }

    /// `text`, written by docblocks, as a fault quotes it: the work directory, which it was given by an absolute path, as `<work>`.
    fn shown(g: *Gate, text: []const u8) Allocator.Error![]const u8 {
        return std.mem.replaceOwned(u8, g.alloc, text, g.in.work, "<work>");
    }

    fn path(g: *Gate, parts: []const []const u8) Allocator.Error![]const u8 {
        return std.fs.path.join(g.alloc, parts);
    }
};

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn contains(list: []const []const u8, x: []const u8) bool {
    for (list) |y| {
        if (std.mem.eql(u8, x, y)) return true;
    }
    return false;
}

/// The directories under `rel` (a directory of the tree) that hold a file, sorted, each with its files; null when `rel` cannot be
/// listed, the reason a fault.
fn dirs(g: *Gate, rel: []const u8) Allocator.Error!?[]const Dir {
    var d = std.fs.openDirAbsolute(try g.path(&.{ g.in.fixtures, rel }), .{ .iterate = true }) catch |e| {
        g.fault(std.fmt.allocPrint(g.alloc, "{s}: cannot open the directory: {s}", .{ rel, @errorName(e) }));
        return null;
    };
    defer d.close();
    var files: std.ArrayList([]const u8) = .empty;
    var walker = try d.walk(g.alloc);
    defer walker.deinit();
    while (walker.next() catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => {
            g.fault(std.fmt.allocPrint(g.alloc, "{s}: cannot list the directory: {s}", .{ rel, @errorName(e) }));
            return null;
        },
    }) |entry| {
        if (entry.kind != .directory) try files.append(g.alloc, try g.alloc.dupe(u8, entry.path));
    }
    std.mem.sort([]const u8, files.items, {}, lessThan);
    // Sorted, the files of one directory are one run: a path that sorts between two that start with `a/` starts with it too.
    var out: std.ArrayList(Dir) = .empty;
    var i: usize = 0;
    while (i < files.items.len) {
        const slash = std.mem.indexOfScalar(u8, files.items[i], '/') orelse {
            // A file directly under `rel` is no directory's.
            i += 1;
            continue;
        };
        const prefix = files.items[i][0 .. slash + 1];
        var mine: std.ArrayList([]const u8) = .empty;
        while (i < files.items.len and std.mem.startsWith(u8, files.items[i], prefix)) : (i += 1) {
            try mine.append(g.alloc, files.items[i][prefix.len..]);
        }
        try out.append(g.alloc, .{ .name = prefix[0..slash], .files = mine.items });
    }
    return out.items;
}

/// Reads `file` (an absolute path); null when it cannot, the reason a fault naming it as `rel`.
fn readFile(g: *Gate, file: []const u8, rel: []const u8) Allocator.Error!?[]const u8 {
    return std.fs.cwd().readFileAlloc(g.alloc, file, max_file) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => {
            g.fault(std.fmt.allocPrint(g.alloc, "{s}: cannot read: {s}", .{ rel, @errorName(e) }));
            return null;
        },
    };
}

/// The first line of `text`, for a fault.
fn firstLine(text: []const u8) []const u8 {
    return std.mem.sliceTo(text, '\n');
}

/// Runs docblocks on the fixture `rel` (in the directory `dir`, holding `files`) of `family` and holds its report to `want`, the
/// fixture's expect.json.
fn runFixture(g: *Gate, family: plan.Family, dir: []const u8, rel: []const u8, files: []const []const u8, want: []const u8) Allocator.Error!void {
    var binds: std.ArrayList([]const u8) = .empty;
    if (contains(files, "bind.txt")) {
        const text = try readFile(g, try g.path(&.{ dir, "bind.txt" }), try g.path(&.{ rel, "bind.txt" })) orelse return;
        var lines = std.mem.tokenizeScalar(u8, text, '\n');
        while (lines.next()) |line| try binds.append(g.alloc, line);
    }
    var cli_reference: ?[]const u8 = null;
    if (contains(files, "cli.txt")) {
        const text = try readFile(g, try g.path(&.{ dir, "cli.txt" }), try g.path(&.{ rel, "cli.txt" })) orelse return;
        cli_reference = firstLine(text);
    }
    g.runs += 1;
    const n = try std.fmt.allocPrint(g.alloc, "{d}", .{g.runs});
    const report = try g.path(&.{ g.in.work, try std.fmt.allocPrint(g.alloc, "{s}.json", .{n}) });
    const paths: plan.Paths = .{ .docblocks = g.in.docblocks, .runner = g.in.runner, .report = report, .work = try g.path(&.{ g.in.work, n }) };
    const argv = try plan.argv(g.alloc, family.verb, .{ .files = files, .binds = binds.items, .cli_reference = cli_reference }, paths);
    const ran = switch (try proc.run(g.alloc, argv, dir)) {
        .ran => |r| r,
        .failed => |why| return g.fault(std.fmt.allocPrint(g.alloc, "{s}: docblocks {s}", .{ rel, why })),
    };
    // Exit 0 is a report of no refusal, 1 one of some; any other end wrote no report.
    const status = ran.status orelse return g.fault(std.fmt.allocPrint(g.alloc, "{s}: docblocks was ended by a signal", .{rel}));
    if (status > 1) return g.fault(std.fmt.allocPrint(g.alloc, "{s}: docblocks exited {d}: {s}", .{ rel, status, try g.shown(firstLine(ran.stdout)) }));
    const got = try readFile(g, report, try std.fmt.allocPrint(g.alloc, "{s}: the report of docblocks", .{rel})) orelse return;
    if (expect.difference(want, got)) |d| {
        g.fault(std.fmt.allocPrint(g.alloc, "{s}: the report of docblocks differs from expect.json from line {d}: expect.json has `{s}`, the report `{s}`", .{ rel, d.line, d.want, try g.shown(d.got) }));
    }
}

/// Check 1 for `family`.
fn checkFamily(g: *Gate, family: plan.Family) Allocator.Error!void {
    var named: std.ArrayList([]const u8) = .empty;
    for (try dirs(g, family.root) orelse &.{}) |fixture| {
        const rel = try g.path(&.{ family.root, fixture.name });
        const dir = try g.path(&.{ g.in.fixtures, rel });
        if (!contains(fixture.files, "expect.json")) {
            g.fault(std.fmt.allocPrint(g.alloc, "{s}: no expect.json, the report the fixture gives, written by hand", .{rel}));
            continue;
        }
        const want = try readFile(g, try g.path(&.{ dir, "expect.json" }), try g.path(&.{ rel, "expect.json" })) orelse continue;
        const these = switch (try expect.names(g.alloc, want, family.key)) {
            .names => |x| x,
            .bad => |why| {
                g.fault(std.fmt.allocPrint(g.alloc, "{s}/expect.json: not a report of docblocks: {s}", .{ rel, why }));
                continue;
            },
        };
        for (these) |code| {
            if (!contains(family.codes, code)) g.fault(std.fmt.allocPrint(g.alloc, "{s}/expect.json: names {s}, which is no {s} code of docblocks", .{ rel, code, family.name }));
        }
        try named.appendSlice(g.alloc, these);
        try runFixture(g, family, dir, rel, fixture.files, want);
    }
    for (family.codes) |code| {
        if (!contains(named.items, code)) g.fault(std.fmt.allocPrint(g.alloc, "{s} {s}: no fixture under {s}/ whose expect.json names it", .{ family.name, code, family.root }));
    }
}

/// Check 2.
fn checkLanguages(g: *Gate) Allocator.Error!void {
    const found = try dirs(g, plan.langs) orelse return;
    var names: std.ArrayList([]const u8) = .empty;
    for (found) |d| {
        try names.append(g.alloc, d.name);
        if (!contains(g.in.languages, d.name)) g.fault(std.fmt.allocPrint(g.alloc, "{s}/{s}: no language of the runner table", .{ plan.langs, d.name }));
    }
    for (g.in.languages) |lang| {
        const files: []const []const u8 = for (found) |d| {
            if (std.mem.eql(u8, d.name, lang)) break d.files;
        } else &.{};
        for (plan.cases) |case| {
            for (plan.case_files) |file| {
                const rel = try g.path(&.{ case, file });
                if (!contains(files, rel)) g.fault(std.fmt.allocPrint(g.alloc, "language {s}: no {s} fixture: {s}/{s}/{s} is not there", .{ lang, case, plan.langs, lang, rel }));
            }
        }
    }
}

/// Check 3.
fn checkTools(g: *Gate) Allocator.Error!void {
    var given: std.ArrayList([]const u8) = .empty;
    for (g.in.tools) |tool| try given.append(g.alloc, tool.name);
    switch (try help.readmeTools(g.alloc, g.in.readme)) {
        .tools => |programs| for (programs) |p| {
            if (!contains(given.items, p)) g.fault(std.fmt.allocPrint(g.alloc, "tool {s}: tools/docs/README.md names it, and it is not given (--tool {s}=PROGRAM)", .{ p, p }));
        },
        .bad => |why| g.fault(std.fmt.allocPrint(g.alloc, "tools/docs/README.md: {s}", .{why})),
    }
    for (g.in.tools) |tool| {
        const ran = switch (try proc.run(g.alloc, &.{ tool.program, "--help" }, g.in.work)) {
            .ran => |r| r,
            .failed => |why| {
                g.fault(std.fmt.allocPrint(g.alloc, "tool {s}: {s}", .{ tool.name, why }));
                continue;
            },
        };
        const flags = try help.flags(g.alloc, try std.mem.concat(g.alloc, u8, &.{ ran.stdout, "\n", ran.stderr }));
        if (flags.len == 0) g.fault(std.fmt.allocPrint(g.alloc, "tool {s}: its --help names no flag, so none can be checked", .{tool.name}));
        for (flags) |flag| {
            const word = help.banned(flag) orelse continue;
            g.fault(std.fmt.allocPrint(g.alloc, "tool {s}: the flag {s} holds `{s}`: no docs tool has an update or bless flag, an expected file is written by hand", .{ tool.name, flag, word }));
        }
    }
}

/// The faults of the fixture tree and the tools of `in`, sorted; none when the gate passes.
pub fn check(alloc: Allocator, in: Input) Allocator.Error![]const []const u8 {
    var g: Gate = .{ .alloc = alloc, .in = in };
    for (in.families) |family| try checkFamily(&g, family);
    try checkLanguages(&g);
    try checkTools(&g);
    if (g.oom) return error.OutOfMemory;
    std.mem.sort([]const u8, g.faults.items, {}, lessThan);
    return g.faults.items;
}
