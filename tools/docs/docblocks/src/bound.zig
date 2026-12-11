// SPDX-License-Identifier: Apache-2.0
//! What docs.toml adds to the runner table of `docblocks run` (cli.zig) for one page: the runners a repository binds and the languages
//! it skips. Pure: no I/O.
//!
//! docs.toml names a runner by its `[[binding]]` (`[code] runner = { sql = "demo-sql" }`, or a section's `runner`), never by a path;
//! the build binds each name to a program with `--bind NAME=PROGRAM`, so a runner whose binding is not given is `runner-unbound` at its
//! line of docs.toml, and nothing runs (`unbound`). A bound runner runs a block as `RUNNER FILE DIR` (run.zig, `Runner.binding`).
//!
//! The row of a language, the first of these that has it (`table`):
//!
//! 1. `[code] skip`: no block of the language runs; each is the row `skipped` with the reason.
//! 2. the `runner` of the first section that lists the page;
//! 3. `[code] runner`;
//! 4. the rows the flags give (`--runner`, the flags of the language runners of langs.zig, `--mojo`) and the languages that are only
//!    shown;
//! 5. toml and json, which docblocks checks itself (syntax.zig).
//!
//! So a runner bound to a language replaces its check or the runner a flag gives it, and a skip replaces them all. docs.toml gives no
//! runner and no skip to a language that is only shown (schema.zig refuses one), so the shown languages keep their rows.

const std = @import("std");
const run = @import("run.zig");
const schema = @import("schema.zig");
const syntax = @import("syntax.zig");
const Allocator = std.mem.Allocator;

/// A `--bind NAME=PROGRAM` of `run`: the program of the `[[binding]]` NAME, an absolute path.
pub const Bind = struct { name: []const u8, program: []const u8 };

fn find(binds: []const Bind, name: []const u8) ?Bind {
    for (binds) |b| {
        if (std.mem.eql(u8, b.name, name)) return b;
    }
    return null;
}

/// Adds to `f` the refusal `runner-unbound` of each runner of docs.toml (`file`, decoded as `m`) whose binding is not one of `binds`:
/// every runner, not only those of the page, as a fault of docs.toml is a fault of every page.
pub fn unbound(f: *schema.Found, file: []const u8, m: schema.Manifest, binds: []const Bind) Allocator.Error!void {
    for (m.runners) |r| {
        if (find(binds, r.value.text) != null) continue;
        try f.add(file, r.value.line, .@"runner-unbound", std.fmt.allocPrint(f.arena, "the runner of `{s}` is `{s}`, which the build does not bind: " ++
            "it binds a runner as `--bind {s}=PROGRAM`", .{ r.key, r.value.text, r.value.text }));
    }
}

/// Appends `row` to `out` unless a row of its language is there already.
fn add(out: *std.ArrayList(run.Runner), row: run.Runner) void {
    for (out.items) |r| {
        if (std.mem.eql(u8, r.lang, row.lang)) return;
    }
    out.appendAssumeCapacity(row);
}

/// Appends the bound row of each of `pairs` (each bound: `unbound` found no fault).
fn addBound(alloc: Allocator, out: *std.ArrayList(run.Runner), pairs: []const schema.Pair, binds: []const Bind) Allocator.Error!void {
    for (pairs) |p| {
        const b = find(binds, p.value.text).?;
        add(out, .{ .lang = p.key, .run = try alloc.dupe([]const u8, &.{b.program}), .binding = b.name });
    }
}

/// The runner table of `page` (relative to the repository): the rows of docs.toml (`m`) over `flags`, the rows the flags give, as the
/// file comment says. Every runner of `m` is one of `binds` (`unbound` found no fault). Allocates with `alloc`, an arena.
pub fn table(alloc: Allocator, m: schema.Manifest, page: []const u8, binds: []const Bind, flags: []const run.Runner) Allocator.Error![]const run.Runner {
    const own: []const schema.Pair = for (m.sections) |s| {
        const listed = for (s.pages) |p| {
            if (std.mem.eql(u8, p.text, page)) break true;
        } else false;
        if (listed) break s.runners;
    } else &.{};
    var out: std.ArrayList(run.Runner) = try .initCapacity(alloc, m.skips.len + own.len + m.code_runners.len + flags.len + syntax.table.len);
    for (m.skips) |s| add(&out, .{ .lang = s.key, .skip = s.value.text });
    try addBound(alloc, &out, own, binds);
    try addBound(alloc, &out, m.code_runners, binds);
    for (flags) |r| add(&out, r);
    for (syntax.table) |r| add(&out, r);
    return out.items;
}
