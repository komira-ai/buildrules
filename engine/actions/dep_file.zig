//! The dep files of a run (docs/dep-files.md): what the tool says it read, and the inputs of the action that the action's key may then
//! leave out (Buck2's `ConcreteDepFiles`, app/buck2_action_impl/src/actions/impls/run/dep_files.rs at the commit analysis.zig names).
//!
//! A dep file is one of the run's outputs, the one its `dep_files` entry's tag tags (run.zig); the record keeps, for each, the inputs
//! tagged with that tag (record.zig, `DepFile`). Its content is read as Buck2 reads it: split at each `\n`, each line trimmed of
//! whitespace at both ends, an empty line skipped, every other line a path relative to the root the action runs in, a forward relative
//! path (analysis/out_path.zig, `refusal`). A line that is not one is refused, with its number, counted from 1 (`parse`): the engine's
//! words, since Buck2's refusal names the dep file but not the line.
//!
//! `narrow` says which inputs the action's key keeps. When one of the run's dep files is missing (the tool did not write it), every
//! input is kept: nothing narrows, as Buck2's `DeclaredDepFiles::read` gives no dep files then. Otherwise an input no dep file tags is
//! kept, and a tagged one when a dep file that tags it names its path, a directory above it, or a path below it (a directory input
//! whose file was read). An input that every dep file tagging it leaves out is left out of the key (engine/key, `Resolution.inputs`):
//! the job that runs an action by its key calls `narrow` for that; no job does yet.

const std = @import("std");
const Allocator = std.mem.Allocator;
const out_path = @import("analysis").out_path;
const record = @import("record.zig");

/// Why a dep file was refused: the number of its bad line, counted from 1, the line (trimmed), and why it is not a path.
pub const Refusal = struct {
    line: usize = 0,
    text: []const u8 = "",
    why: []const u8 = "",

    /// `Invalid line <n> in dep file `<key>`: <why>: `<text>``.
    pub fn message(r: Refusal, a: Allocator, key: []const u8) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(a, "Invalid line {d} in dep file `{s}`: {s}: `{s}`", .{ r.line, key, r.why, r.text });
    }
};

pub const Error = Allocator.Error || error{BadLine};

/// The paths the dep file `content` names, in its order, borrowed from it; `error.BadLine` with `refusal` set for a line that is not a
/// path (see the file comment).
pub fn parse(a: Allocator, content: []const u8, refusal: *Refusal) Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, content, '\n');
    var n: usize = 0;
    while (it.next()) |raw| {
        n += 1;
        const line = std.mem.trim(u8, raw, &std.ascii.whitespace);
        if (line.len == 0) continue;
        if (out_path.refusal(line)) |why| {
            refusal.* = .{ .line = n, .text = line, .why = why };
            return error.BadLine;
        }
        try out.append(a, line);
    }
    return out.items;
}

/// Which inputs of the run `run` the action's key keeps (see the file comment): one flag for each of `paths`, the path of each of the
/// record's inputs below the root the action runs in, one for each input of the record (which holds each dep file's inputs below their
/// count: record.zig, `decode`). `contents` holds the content of each of the run's dep files, in the order of
/// `run.dep_files`, null for one the tool did not write. A bad line is refused (`parse`), `refusal` set, `key` its dep file's key.
pub fn narrow(a: Allocator, run: record.Run, paths: []const []const u8, contents: []const ?[]const u8, refusal: *Refusal, key: *[]const u8) Error![]const bool {
    std.debug.assert(contents.len == run.dep_files.len);
    const kept = try a.alloc(bool, paths.len);
    // A missing dep file: nothing narrows.
    for (contents) |c| if (c == null) {
        @memset(kept, true);
        return kept;
    };
    // An input no dep file tags is kept; a tagged one until a dep file that tags it is read and does not name it.
    const tagged = try a.alloc(bool, paths.len);
    @memset(tagged, false);
    @memset(kept, false);
    for (run.dep_files, contents) |d, content| {
        const names = parse(a, content.?, refusal) catch |e| {
            if (e == error.BadLine) key.* = d.key;
            return e;
        };
        for (d.inputs) |i| {
            tagged[i] = true;
            if (reads(names, paths[i])) kept[i] = true;
        }
    }
    for (kept, tagged) |*k, t| if (!t) {
        k.* = true;
    };
    return kept;
}

/// Whether one of `names` is `path`, a directory above it, or a path below it.
fn reads(names: []const []const u8, path: []const u8) bool {
    for (names) |n| {
        if (std.mem.eql(u8, n, path) or out_path.above(n, path) or out_path.above(path, n)) return true;
    }
    return false;
}
