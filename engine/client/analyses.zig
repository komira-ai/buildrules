//! The providers a target job reads for each of its dependencies (engine/job's `target_job.Providers`), as a runner hands them back: the
//! providers the analysis of each dependency gave when the runner made its key (`target_job.finalKey`), kept by configured label. A
//! dependency found in the store then needs no build to give them, and no reader of the stored provider blob.
//!
//! A dependency the table does not hold is analysed here, once (`finalKey` of its label at the platform its configuration names, with the
//! keys of `Analyses.base.deps`), and its configured label and key checked against the key the job was given for it: a child
//! `buildrules job-build`, which holds no table, reads its dependencies' providers so. A dependency that cannot be analysed so (one
//! configured with an execution configuration or by a transition, or whose key is not the one given) is answered with null, which the
//! job refuses by name.
//!
//! The analysis of a dependency reads the providers of its own dependencies through the same table, so a chain of dependencies is
//! analysed from the nearest to the farthest, each once. A refusal of the analysis (any error but running out of memory) is a null
//! answer too: the job's `Providers.read` has no other error to give.

const std = @import("std");
const Allocator = std.mem.Allocator;
const job = @import("job");
const labels = @import("labels");
const target_job = job.target_job;

pub const Analyses = struct {
    /// Where the analyses and the table are made: an arena that outlives every job the providers are handed to.
    a: Allocator,
    /// The inputs a dependency is analysed with (`target`, `platform` and `expected` set for each): the tree, the store, who runs the job
    /// and the key of every target the job may read.
    base: target_job.Inputs,
    by_label: std.StringHashMapUnmanaged(*const target_job.Collection) = .empty,

    pub fn init(a: Allocator, base: target_job.Inputs) Analyses {
        return .{ .a = a, .base = base };
    }

    /// Keeps the providers of the target of configured label `label`.
    pub fn keep(s: *Analyses, label: []const u8, collection: *const target_job.Collection) Allocator.Error!void {
        try s.by_label.put(s.a, label, collection);
    }

    /// The table as a target job reads it.
    pub fn providers(s: *Analyses) target_job.Providers {
        return .{ .ctx = s, .read = read };
    }

    fn read(ctx: *anyopaque, _: Allocator, dep: target_job.ConfiguredLabel, _: []const u8) Allocator.Error!?*const target_job.Collection {
        const s: *Analyses = @ptrCast(@alignCast(ctx));
        const text = try dep.text(s.a);
        if (s.by_label.get(text)) |c| return c;
        return s.analyse(dep, text);
    }

    /// The providers of the dependency `dep` (its configured label's text `text`), analysed as the job that built it analysed it, or null
    /// when it cannot be: the key `base.deps` holds for it is not the key its analysis makes.
    fn analyse(s: *Analyses, dep: target_job.ConfiguredLabel, text: []const u8) Allocator.Error!?*const target_job.Collection {
        // A configuration that is no platform's (a toolchain's execution configuration, a built-in one) names no platform to build for.
        if (dep.exec != null or dep.cfg.hash == null) return null;
        const expected = for (s.base.deps) |d| {
            if (std.mem.eql(u8, d.label, text)) break d.key;
        } else return null;
        const bare: labels.Label = .{ .cell = dep.label.cell, .package = dep.label.package, .name = dep.label.name };
        var in = s.base;
        in.target = try bare.text(s.a);
        in.platform = dep.cfg.name;
        in.expected = expected;
        in.providers = s.providers();
        var failure: target_job.Failure = .{};
        const keyed = target_job.finalKey(s.a, in, &failure) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        const k = switch (keyed) {
            .key => |x| x,
            .refused => return null,
        };
        if (!std.mem.eql(u8, k.label, text) or !std.mem.eql(u8, &k.digest, &expected)) return null;
        try s.keep(text, k.providers);
        return k.providers;
    }
};
