//! `Loader`: the file a `load()` names, read from the tree of its cell. The load string is resolved by the cell resolver of labels
//! (`Resolver.load`: its cell alias to a cell, and the path of the file in that cell), then the file is read from the tree that holds the
//! cell: an external cell from the tree mounted for it (an `ExternalTree`, which reads nothing until its tree is the pinned one), any other
//! cell from the repository's tree, at the cell's path. Either tree can be a `Recording`, which keeps each file a load read and the digest
//! it saw.
//!
//! A load fails with a `LoadFailure` that names the load string and, once it resolved, the file (`cell//path`): a load string labels
//! refuses (`cause` is labels' class and the message labels'), an external cell with no tree mounted, or a file the tree cannot read
//! (`cause` is the tree's class, the message `cannot load `<file>`: ` and the tree's message).

const std = @import("std");
const labels = @import("labels");
const module = @import("tree.zig");
const Allocator = std.mem.Allocator;

/// The tree mounted for an external cell, by the cell's name.
pub const Mount = struct { cell: []const u8, tree: module.Tree };

/// Why a load failed.
pub const Cause = union(enum) {
    /// The load string did not resolve: labels' class.
    label: labels.Class,
    /// The string names an external cell that has no tree mounted.
    unmounted,
    /// The file could not be read: the tree's class.
    tree: module.Class,
};

pub const LoadFailure = struct {
    /// The load string as written.
    input: []const u8 = "",
    /// The file it names, `cell//path`; empty when the string did not resolve.
    file: []const u8 = "",
    cause: Cause = .unmounted,
    message: []const u8 = "",
};

pub const LoadError = error{ OutOfMemory, LoadFailed };

/// A loaded file: which file, and its bytes.
pub const Loaded = struct { file: labels.CellPath, bytes: []const u8 };

pub const Loader = struct {
    resolver: *const labels.Resolver,
    /// The tree of the repository, its root the repository's: where the cells of `[cells]` are read.
    repository: module.Tree,
    /// The tree of each external cell that can be loaded from.
    external: []const Mount,

    /// The file the load string `input` names, read in `ctx` (its package is the directory of the loading file), and its bytes. `relative`
    /// says whether a file relative to the loading file's directory may be named. Everything is allocated from `a`.
    pub fn load(self: *const Loader, a: Allocator, input: []const u8, relative: labels.label.Relative, ctx: labels.cells.Context, failure: *LoadFailure) LoadError!Loaded {
        var lf: labels.Failure = .{};
        const cp = self.resolver.load(a, input, relative, ctx, &lf) catch |e| return labelFail(a, failure, input, "", e, &lf);
        const file = try cp.text(a);
        const at = try self.locate(a, cp, input, file, failure);
        var tf: module.Failure = .{};
        const bytes = at.tree.read(a, at.path, &tf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TreeFailed => return fail(a, failure, input, file, .{ .tree = tf.class }, &.{ "cannot load `", file, "`: ", tf.message }),
        };
        return .{ .file = cp, .bytes = bytes };
    }

    const Located = struct { tree: module.Tree, path: []const u8 };

    /// The tree that holds the file `cp` (written `file`) and its path there.
    fn locate(self: *const Loader, a: Allocator, cp: labels.CellPath, input: []const u8, file: []const u8, failure: *LoadFailure) LoadError!Located {
        for (self.resolver.cells) |c| {
            if (!c.external or !std.mem.eql(u8, c.name, cp.cell)) continue;
            for (self.external) |m| {
                if (std.mem.eql(u8, m.cell, c.name)) return .{ .tree = m.tree, .path = cp.path };
            }
            return fail(a, failure, input, file, .unmounted, &.{ "cannot load `", file, "`: the external cell `", c.name, "` has no tree mounted" });
        }
        var lf: labels.Failure = .{};
        const path = self.resolver.projectPath(a, cp, &lf) catch |e| return labelFail(a, failure, input, file, e, &lf);
        return .{ .tree = self.repository, .path = path };
    }
};

/// Fills `failure` and answers `error.LoadFailed`; the message is the concatenation of `parts`.
fn fail(a: Allocator, failure: *LoadFailure, input: []const u8, file: []const u8, cause: Cause, parts: []const []const u8) LoadError {
    const message = std.mem.concat(a, u8, parts) catch return error.OutOfMemory;
    failure.* = .{ .input = input, .file = file, .cause = cause, .message = message };
    return error.LoadFailed;
}

/// The failure of labels `e` (with `lf`) as a load's.
fn labelFail(a: Allocator, failure: *LoadFailure, input: []const u8, file: []const u8, e: labels.Error, lf: *const labels.Failure) LoadError {
    return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidLabel => fail(a, failure, input, file, .{ .label = lf.class }, &.{lf.message}),
    };
}
