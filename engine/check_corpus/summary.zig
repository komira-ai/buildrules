//! The summary of a comparison (`check-corpus --summary FILE`, command.zig): the report again, as Markdown for the page of a CI check
//! (`$GITHUB_STEP_SUMMARY`, docs/side-by-side.md). A heading naming the repository (`--name`), the counts line the report ends with, then
//! one row per difference and per stale row of the page of listed differences, with the repository, the package, the target, the kind, the
//! attribute, the two texts and whether the page lists it (the package of a target is its label up to the `:`, compare.zig's `packageOf`;
//! a failed package's is itself):
//!
//! ```
//! ### Target nodes of `owner/repo`: the build engine against Buck2
//!
//! packages 12, nodes 40, differences 1 (listed 0, unlisted 1, stale 0)
//!
//! | repo | package | node | kind | attribute | Buck2 | engine | status |
//! |---|---|---|---|---|---|---|---|
//! | `owner/repo` | `root//pkg` | `root//pkg:a` | attribute | `out` | `"x"` | `"y"` | unlisted |
//! ```
//!
//! With no row, the line `No differences.` stands in place of the table. A run that compared no node and fails for it (no `--allow-empty`)
//! has the line `no_node` says after its counts. Each name and text is a code span as the page writes it (listed.zig's `span`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const compare = @import("compare.zig");
const listed = @import("listed.zig");

/// What the page of listed differences says of a row: a difference it lists, one it does not, or a row of it no difference matches.
pub const Status = enum { listed, unlisted, stale };

/// A row of the summary.
pub const Row = struct { difference: compare.Difference, status: Status };

pub const head = "| repo | package | node | kind | attribute | Buck2 | engine | status |\n|---|---|---|---|---|---|---|---|\n";

/// The line of a run that compared no node and fails for it.
pub const no_node_line = "**Failed: no node was compared.** Buck2's output names no target; give `--allow-empty` when the checkout is meant to have none.";

/// Writes the summary of the repository `name`, whose report ended with `counts` (without its newline), and flushes `w`. `no_node`: the
/// run compared no node and fails for it, said by `no_node_line` after the counts.
pub fn write(a: Allocator, w: *Writer, name: []const u8, counts: []const u8, no_node: bool, rows: []const Row) (Allocator.Error || Writer.Error)!void {
    const repo = try listed.span(a, name);
    try w.print("### Target nodes of {s}: the build engine against Buck2\n\n{s}\n\n", .{ repo, counts });
    if (no_node) try w.writeAll(no_node_line ++ "\n\n");
    if (rows.len == 0) {
        try w.writeAll("No differences.\n\n");
        return w.flush();
    }
    try w.writeAll(head);
    for (rows) |r| {
        const d = r.difference;
        const attribute = if (d.attribute.len == 0) "" else try listed.span(a, d.attribute);
        try w.print("| {s} | {s} | {s} | {s} | {s} | {s} | {s} | {s} |\n", .{
            repo,
            try listed.span(a, compare.packageOf(d.node)),
            try listed.span(a, d.node),
            d.kind.word(),
            attribute,
            try listed.span(a, d.buck2),
            try listed.span(a, d.engine),
            @tagName(r.status),
        });
    }
    try w.writeAll("\n");
    return w.flush();
}
