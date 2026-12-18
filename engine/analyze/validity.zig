//! The validity set of one analysis: what its result was made from besides the providers of its dependencies, so that a later build can
//! tell whether the stored result still holds.
//!
//! - `files`: every call the evaluation of the target's package made of the repository's tree (engine/rule's `Package.validity`): the
//!   build file, each package file read or looked for, each `.bzl` file read, each listing of `glob()` and each source stat-ed, with what
//!   the call saw, in the order of the calls;
//! - `modules`: each `.bzl` file the package's session loaded (RULES.toml's `globals` file too), `cell//path`, sorted, each once;
//! - `toolchains`: each `toolchain_dep` of the target, its configured label and the digest of the record its providers were read from
//!   (`DepProviders`), in the order of the target's dependencies;
//! - `config_keys`: each config key `read_config` read for the target, sorted, each once: those its package's evaluation read, and those
//!   its rule's implementation read; not those another target's analysis read in the same session.
//!
//! The analysis reads nothing else of the machine: no clock, no network, no process, no file but through the package's tree.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const rule = @import("rule");

pub const Toolchain = struct {
    /// Its configured label, with its execution configuration.
    label: []const u8,
    digest: [32]u8,
};

pub const Validity = struct {
    files: []const tree.Recording.Record,
    modules: []const []const u8,
    toolchains: []const Toolchain,
    config_keys: []const []const u8,
};

/// The validity set of an analysis of a target of the package `h` evaluated, whose implementation's config reads are those of
/// `h.config_reads` from `from` on, and whose toolchains are `toolchains`. Made in `a`.
pub fn of(a: Allocator, h: *const rule.package.Host, from: usize, toolchains: []const Toolchain) Allocator.Error!Validity {
    const reads = h.config_reads.items;
    const keys = try a.alloc([]const u8, h.package_config_reads + (reads.len - from));
    @memcpy(keys[0..h.package_config_reads], reads[0..h.package_config_reads]);
    @memcpy(keys[h.package_config_reads..], reads[from..]);
    return .{
        .files = try a.dupe(tree.Recording.Record, h.recording.records.items),
        .modules = sortedSet(try a.dupe([]const u8, h.loaded.items)),
        .toolchains = toolchains,
        .config_keys = sortedSet(keys),
    };
}

/// `xs` sorted, each once: a prefix of `xs`, sorted in place.
fn sortedSet(xs: [][]const u8) []const []const u8 {
    std.mem.sort([]const u8, xs, {}, less);
    var n: usize = 0;
    for (xs) |x| {
        if (n != 0 and std.mem.eql(u8, xs[n - 1], x)) continue;
        xs[n] = x;
        n += 1;
    }
    return xs[0..n];
}

fn less(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}
