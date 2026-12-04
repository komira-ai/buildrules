// SPDX-License-Identifier: Apache-2.0
//! What docblocks does for the doc_examples rules (rules/docs/defs.bzl):
//!
//!  - `check` (the verb `examples`): every file under a root of `[examples]` in docs.toml is listed by a doc_examples target, or it is
//!    refused as `example-untested`, at its line 1. The files on disk are the `files` the build names (it globs the roots), the listed
//!    ones the `listed` names (the srcs of every doc_examples target). Only names are compared: the check reads docs.toml and no other
//!    file. docs.toml is read and decoded as manifest.zig reads it (toml.zig, schema.zig), and every refusal of that is in the result too,
//!    so a docs.toml that does not decode never passes on the roots that could be read.
//!  - `digest` (the verb `digest`): the sha256 of the srcs of a doc_examples target, which the rule writes as its marker once its run
//!    passed. Each file is fed as manifest.zig feeds a page (`manifest.feed`: the kind `src`, its path, its length, its bytes), in the
//!    order given; the caller sorts them.

const std = @import("std");
const docs = @import("toml.zig");
const schema = @import("schema.zig");
const report = @import("report.zig");
const manifest = @import("manifest.zig");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;

/// The code of a file under an example root that no doc_examples target lists.
pub const untested = "example-untested";

pub const Input = struct {
    /// The docs.toml, relative to the repository.
    docs: []const u8,
    /// The files on disk the build names, relative to the repository; those under no root of `[examples]` are not judged.
    files: []const []const u8,
    /// The files the doc_examples targets list, relative to the repository.
    listed: []const []const u8,
};

pub const Result = union(enum) {
    /// The refusals, in the order found (report.render sorts them); none when every file under a root is listed.
    refusals: []report.Refusal,
    /// A file the run was given that cannot be read, said for a person: the run stops (exit 2).
    unreadable: []const u8,
};

/// The root of `roots` that `file` is under, or null.
fn rootOf(roots: []const schema.Text, file: []const u8) ?schema.Text {
    for (roots) |r| {
        if (manifest.under(file, r.text)) return r;
    }
    return null;
}

fn contains(names: []const []const u8, name: []const u8) bool {
    for (names) |n| {
        if (std.mem.eql(u8, n, name)) return true;
    }
    return false;
}

/// Holds the files of `input` to the example roots of its docs.toml, read from `dir`.
pub fn check(arena: Allocator, dir: std.fs.Dir, input: Input) Allocator.Error!Result {
    const src = switch (try manifest.readFile(arena, dir, input.docs)) {
        .bytes => |b| b,
        .failed => |e| return .{ .unreadable = try std.fmt.allocPrint(arena, "cannot read --docs {s}: {s}", .{ input.docs, @errorName(e) }) },
    };
    const root = switch (try docs.read(arena, input.docs, src, .{})) {
        .refused => |r| return .{ .refusals = r },
        .doc => |root| root,
    };
    var f: schema.Found = .{ .arena = arena };
    const m = try schema.decode(&f, input.docs, root);
    for (input.files) |file| {
        const r = rootOf(m.examples, file) orelse continue;
        if (contains(input.listed, file)) continue;
        try f.list.append(arena, .{
            .file = file,
            .line = 1,
            .code = untested,
            .message = try std.fmt.allocPrint(arena, "no doc_examples target lists this file, which is under the example root `{s}` " ++
                "({s}:{d}): list it in the `srcs` of the doc_examples target whose run tests it", .{ r.text, input.docs, r.line }),
        });
    }
    return .{ .refusals = f.list.items };
}

pub const Digest = union(enum) {
    sha256: [32]u8,
    /// A src that cannot be read, said for a person: the run stops (exit 2).
    unreadable: []const u8,
};

/// The sha256 of `srcs`, each read from `dir`, in the order given.
pub fn digest(arena: Allocator, dir: std.fs.Dir, srcs: []const []const u8) Allocator.Error!Digest {
    var hash = Sha256.init(.{});
    for (srcs) |path| {
        const bytes = switch (try manifest.readFile(arena, dir, path)) {
            .bytes => |b| b,
            .failed => |e| return .{ .unreadable = try std.fmt.allocPrint(arena, "cannot read --src {s}: {s}", .{ path, @errorName(e) }) },
        };
        manifest.feed(&hash, "src", path, bytes);
    }
    return .{ .sha256 = hash.finalResult() };
}
