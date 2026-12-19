//! The `anon` module of the build engine (engine/README.md): Buck2's anon targets and artifact promises. An analysis asks for a target
//! by its rule and attributes, not by its label (`ctx.actions.anon_target`); the anon target is analysed inside the analysing job, once,
//! for each key of rule, attributes and execution configuration, and its providers resolve the promise the analysis was given. An
//! `anon_rule` (engine/rule) promises artifacts by name, which the analysis may pass on before they exist (Buck2's
//! app/buck2_anon_target and the promises of app/buck2_build_api and app/buck2_interpreter, at the commit engine/analysis/analysis.zig
//! names).
//!
//! | file | what |
//! |---|---|
//! | promise.zig | `Promise`: `map`, `join`, and its resolution |
//! | attr.zig | an anon target's attributes: the name, the coercion of each value to its attribute's type, defaults, and the bytes its digest is taken of |
//! | cache.zig | the anon targets of one job, each by its key, and the analysis of each, once, or its stored result found |
//! | registry.zig | `ctx.actions.anon_target`, `anon_targets`, `assert_short_path` and `assert_has_content_based_path`; `AnonTarget` and `AnonTargets`; running an analysis's promises |
//!
//! Promise artifacts themselves are engine/analysis's (artifact.zig): an `Artifact` to every action, fulfilled by the anon target's
//! analysis.
//!
//! A job makes one `Cache` and, for its target's analysis, a `Registry` over the analysis's `ctx.actions`, and gives the analysis the
//! registry's `value` as its `ctx.actions`, its `promisesHook` and its `finishHook`; and it gives engine/dynamic `registry.stepActions`
//! over the same cache, so that each dynamic step may ask for anon targets too, whose records follow the step's own. An anon target's
//! attribute may be another's request, analysed first (attr.zig, cache.zig). The records of each anon target analysed follow the
//! target's own in its action list; their outputs and actions are owned by the anon target (`anon//:name (anon: <digits>) (<cfg>)`), whose
//! digest names its output directory. A job whose cache has `results` finds an anon target's stored result before it analyses it, and
//! then does not (cache.zig): engine/job's anon_results.zig binds it to a store, under the key engine/key's anon_key.zig makes, which
//! holds no anon target's name.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const tset = @import("tset");
const rule = @import("rule");
const Value = eval.value.Value;

pub const attr = @import("attr.zig");
pub const cache = @import("cache.zig");
pub const promise = @import("promise.zig");
pub const registry = @import("registry.zig");

pub const Cache = cache.Cache;
pub const Entry = cache.Entry;
pub const Results = cache.Results;
pub const Found = cache.Found;
pub const Registry = registry.Registry;
pub const Promise = promise.Promise;

/// What a host gives a package evaluation whose rules are analysed with anon targets: engine/tset's natives, with the types `AnonTarget`,
/// `AnonTargets` and `Promise` (each matches the values of its name).
pub fn natives(a: Allocator) Allocator.Error!rule.package.Natives {
    var n = try tset.natives(a);
    const globals = try a.alloc(eval.value.Named, n.globals.len + types.len);
    @memcpy(globals[0..n.globals.len], n.globals);
    @memcpy(globals[n.globals.len..], &types);
    std.mem.sort(eval.value.Named, globals, {}, struct {
        fn less(_: void, x: eval.value.Named, y: eval.value.Named) bool {
            return std.mem.lessThan(u8, x.name, y.name);
        }
    }.less);
    n.globals = globals;
    return n;
}

const type_names = [_][]const u8{ "AnonTarget", "AnonTargets", "Promise" };

const types = blk: {
    var out: [type_names.len]eval.value.Named = undefined;
    for (&out, type_names, 0..) |*o, n, i| {
        const ty: eval.types.Type = .{ .custom = &.{ .name = n, .id = i, .matches = isNamed } };
        o.* = .{ .name = n, .value = .{ .type = &ty } };
    }
    break :blk out;
};

/// Whether `v` is a value of the type `type_names[id]`.
fn isNamed(id: u64, v: Value) bool {
    return analysis.typing.isHost(v, type_names[id]);
}

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "anon";
}
