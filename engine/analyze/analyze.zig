//! The `analyze` module of the build engine (engine/README.md): the analysis of one configured target as the job that builds it runs it,
//! from the stored providers of its dependencies alone.
//!
//! | file | what |
//! |---|---|
//! | driver.zig | `analyze(a, inputs, failure)`: the target's rule's implementation run once, its dependencies' providers read from `DepProviders`; the providers, the action records, the pending dynamic steps and the validity set it gives (`Result`), as bytes too, or the named failure |
//! | limits.zig | the step and memory caps of one analysis (`Limits`), their flags and their defaults |
//! | validity.zig | the validity set: the files, the `.bzl` modules, the toolchains' digests and the config keys an analysis read |
//! | command.zig | `analyze PATTERN...` over a tree: the targets of the patterns configured and analysed after their dependencies, in memory, no action run; with `--build`, the analysis half of `buck2 build`, a build that would run an action refused |
//!
//! A package whose targets are analysed so is evaluated with `natives` (engine/config's `Graph` takes them): engine/analysis's natives
//! with those of engine/tset and engine/dynamic.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const rule = @import("rule");
const tset = @import("tset");
const dynamic = @import("dynamic");

pub const command = @import("command.zig");
pub const driver = @import("driver.zig");
pub const limits = @import("limits.zig");
pub const transitions = @import("transitions.zig");
pub const validity = @import("validity.zig");

pub const analyze = driver.analyze;
pub const Inputs = driver.Inputs;
pub const DepProviders = driver.DepProviders;
pub const Stored = driver.Stored;
pub const Result = driver.Result;
pub const Failure = driver.Failure;
pub const Kind = driver.Kind;
pub const Limits = limits.Limits;
pub const Validity = validity.Validity;

/// What a host gives a package evaluation whose targets are analysed: engine/analysis's natives with `transitive_set` and the types of
/// engine/tset, and `dynamic_actions` and `dynattrs` of engine/dynamic, sorted by name. Made in `a`.
pub fn natives(a: Allocator) Allocator.Error!rule.package.Natives {
    var n = try dynamic.natives(a);
    const more = (try tset.natives(a)).globals;
    // Room for every name at once: the names of `more` that `n` lacks go in without another allocation.
    var globals: std.ArrayList(eval.value.Named) = try .initCapacity(a, n.globals.len + more.len);
    globals.appendSliceAssumeCapacity(n.globals);
    for (more) |g| {
        for (n.globals) |h| {
            if (std.mem.eql(u8, g.name, h.name)) break;
        } else globals.appendAssumeCapacity(g);
    }
    std.mem.sort(eval.value.Named, globals.items, {}, byName);
    n.globals = globals.items;
    return n;
}

fn byName(_: void, x: eval.value.Named, y: eval.value.Named) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "analyze";
}
