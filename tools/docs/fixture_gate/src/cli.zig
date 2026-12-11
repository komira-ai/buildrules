// SPDX-License-Identifier: Apache-2.0
//! The command line of the gate (README.md):
//!
//!     fixture_gate --fixtures DIR --docblocks PROGRAM --runner PROGRAM --work DIR --readme FILE [--tool NAME=PROGRAM]...
//!
//! `--fixtures` is the fixture tree of docblocks (the files of //tools/docs/docblocks:gate_fixtures), `--docblocks` the docblocks it
//! runs them with, `--runner` the fixture runner of its `run` fixtures (tools/docs/docblocks/testdata/fixture_runner.zig), `--work` a
//! directory it makes and writes the reports of the runs in (it must not be there yet), `--readme` tools/docs/README.md and each
//! `--tool` a docs tool whose help it reads, by the name the README gives it. Each flag but --tool is given once, with one value that
//! is not empty; a relative path is taken from the directory the gate runs in.
//!
//! Exit 0 and nothing printed when the gate passes; 1 and each fault on a line of its own when it does not (gate.zig); 2 and the usage
//! on bad usage, or a --readme or --work it cannot read or make. Every setting is a flag; no environment variable is read.

const std = @import("std");
const gate = @import("gate.zig");
const plan = @import("plan.zig");
const Allocator = std.mem.Allocator;

pub const USAGE = "usage: fixture_gate --fixtures DIR --docblocks PROGRAM --runner PROGRAM --work DIR --readme FILE [--tool NAME=PROGRAM]...\n";

/// What the program prints on stdout and the status it exits with.
pub const Outcome = struct { code: u8, stdout: []const u8 };

/// The outcome of bad usage: `why`, formatted by the caller (its failure passed on here, so that the one branch on it is this
/// function's), then the usage.
fn usage(alloc: Allocator, why: Allocator.Error![]u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "fixture_gate: ", try why, "\n", USAGE }) };
}

/// The flags given once, in the order of their slots below.
const singles = [_][]const u8{ "--fixtures", "--docblocks", "--runner", "--work", "--readme" };

/// The path `p` as an absolute path: as it is when it is one, else under `cwd`.
fn absolute(alloc: Allocator, cwd: []const u8, p: []const u8) Allocator.Error![]const u8 {
    return if (std.fs.path.isAbsolute(p)) p else std.fs.path.join(alloc, &.{ cwd, p });
}

/// What the gate does with `argv` (its first word the program's name), run in the directory `cwd` (an absolute path), checking the
/// families and languages given (plan.families and plan.languages in main.zig).
pub fn run(alloc: Allocator, cwd: []const u8, argv: []const []const u8, families: []const plan.Family, languages: []const []const u8) Allocator.Error!Outcome {
    var got: [singles.len]?[]const u8 = @splat(null);
    var tools: std.ArrayList(gate.Tool) = .empty;
    var i: usize = 1;
    while (i < argv.len) : (i += 2) {
        const name = argv[i];
        const slot = for (singles, 0..) |s, k| {
            if (std.mem.eql(u8, s, name)) break k;
        } else null;
        if (slot == null and !std.mem.eql(u8, name, "--tool")) return usage(alloc, std.fmt.allocPrint(alloc, "unknown flag {s}", .{name}));
        if (i + 1 == argv.len or argv[i + 1].len == 0) return usage(alloc, std.fmt.allocPrint(alloc, "{s} needs a value", .{name}));
        const value = argv[i + 1];
        if (slot) |k| {
            if (got[k] != null) return usage(alloc, std.fmt.allocPrint(alloc, "{s} is given twice", .{name}));
            got[k] = try absolute(alloc, cwd, value);
            continue;
        }
        const eq = std.mem.indexOfScalar(u8, value, '=') orelse 0;
        if (eq == 0 or eq + 1 == value.len) return usage(alloc, std.fmt.allocPrint(alloc, "--tool {s} is not NAME=PROGRAM", .{value}));
        for (tools.items) |tl| {
            if (std.mem.eql(u8, tl.name, value[0..eq])) return usage(alloc, std.fmt.allocPrint(alloc, "--tool {s} is given twice", .{value[0..eq]}));
        }
        try tools.append(alloc, .{ .name = value[0..eq], .program = try absolute(alloc, cwd, value[eq + 1 ..]) });
    }
    var values: [singles.len][]const u8 = undefined;
    for (singles, got, &values) |s, g, *v| v.* = g orelse return usage(alloc, std.fmt.allocPrint(alloc, "{s} is required", .{s}));
    const readme = std.fs.cwd().readFileAlloc(alloc, values[4], 1 << 20) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return usage(alloc, std.fmt.allocPrint(alloc, "cannot read --readme: {s}", .{@errorName(e)})),
    };
    std.fs.makeDirAbsolute(values[3]) catch |e| return usage(alloc, std.fmt.allocPrint(alloc, "cannot make --work: {s}", .{@errorName(e)}));
    const faults = try gate.check(alloc, .{
        .fixtures = values[0],
        .families = families,
        .languages = languages,
        .docblocks = values[1],
        .runner = values[2],
        .work = values[3],
        .tools = tools.items,
        .readme = readme,
    });
    if (faults.len == 0) return .{ .code = 0, .stdout = "" };
    var out: std.ArrayList(u8) = .empty;
    for (faults) |f| try out.print(alloc, "{s}\n", .{f});
    return .{ .code = 1, .stdout = out.items };
}
