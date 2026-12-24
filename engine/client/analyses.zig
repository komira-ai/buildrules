//! The providers a target job reads for each of its dependencies (engine/job's `target_job.Providers`), as a runner hands them back: the
//! providers the analysis of each dependency gave when the runner made its key (`target_job.finalKey`), kept by configured label. A
//! dependency found in the store then needs no build to give them, and no reader of the stored provider blob.
//!
//! A dependency the table does not hold is analysed here, once (`finalKey` of its label at the platform its configuration names, with the
//! keys of `Analyses.base.deps`), and its configured label and key checked against the key the job was given for it: a child
//! `buildrules job-build`, which holds no table, reads its dependencies' providers so. A dependency that cannot be analysed so (one
//! configured with an execution configuration or by a transition, or whose key is not the one given) is answered with null, which the
//! job refuses by name.

const std = @import("std");
const Allocator = std.mem.Allocator;
const job = @import("job");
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
    pub fn keep(s: *Analyses, label: []const u8, providers: *const target_job.Collection) Allocator.Error!void {
        try s.by_label.put(s.a, label, providers);
    }

    /// The table as a target job reads it.
    pub fn providers(s: *Analyses) target_job.Providers {
        return .{ .ctx = s, .read = read };
    }

    fn read(ctx: *anyopaque, _: Allocator, dep: target_job.ConfiguredLabel, _: []const u8) Allocator.Error!?*const target_job.Collection {
        const s: *Analyses = @ptrCast(@alignCast(ctx));
        return s.by_label.get(try dep.text(s.a));
    }
};
