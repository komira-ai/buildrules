//! The `dynamic` module of the build engine (engine/README.md): Buck2's dynamic outputs, a second analysis step of a target inside the
//! same job, once the artifacts it reads exist (Buck2's app/buck2_dynamic_actions and app/buck2_action_impl/src/context/dynamic_output.rs,
//! at the commit engine/analysis/analysis.zig names).
//!
//! | file | what |
//! |---|---|
//! | registry.zig | `ctx.actions.dynamic_output` and `dynamic_output_new`, and the record of each step an analysis registers (`Pending`): what it waits for, the outputs it binds, its function's module and name and what that captures, each value one a store can keep |
//! | callable.zig | `dynamic_actions(impl, attrs)`, the `DynamicActionCallable` it makes, and the `DynamicAction` a call of that gives |
//! | attrs.zig | `dynattrs`, the attribute types of `dynamic_actions`, and the coercion of an argument to one |
//! | values.zig | `ArtifactValue` (`read_string`, `read_json`), `DynamicValue` and `ResolvedDynamicValue` |
//! | capture.zig | what a function made by `def` or `lambda` captures from the functions around it |
//! | step.zig | a step run: `step(a, pending, contents, failure)`, given the content of what it reads, gives its actions' records, the steps it registered and its providers, or what it waits for |
//!
//! A caller makes a `Registry` over the analysis's `ctx.actions` (engine/actions, `Actions`) and gives the analysis its hook and its
//! `context`; once the analysis is done, `Registry.pending` holds the steps it registered. The job runs each step once what it reads
//! was built, with `step`, and so each step a step registered. A module after this one adds to each step's `ctx.actions` through
//! `Options.step_actions` (engine/anon: the anon targets a step asks for).

const eval = @import("starlark_eval");
const analysis = @import("analysis");
const std = @import("std");

pub const attrs = @import("attrs.zig");
pub const callable = @import("callable.zig");
pub const capture = @import("capture.zig");
pub const registry = @import("registry.zig");
pub const steps = @import("step.zig");
pub const values = @import("values.zig");

pub const Registry = registry.Registry;
pub const Options = registry.Options;
pub const Pending = registry.Pending;
pub const StepActions = registry.StepActions;
pub const Added = registry.Added;
pub const Contents = steps.Contents;
pub const Outcome = steps.Outcome;
pub const step = steps.run;

/// The kinds of host values of this module that a store keeps: a `DynamicValue`, which a provider may hold. A caller gives them to the
/// analysis (`Inputs.storable_kinds` of engine/analysis).
pub const storable_kinds = [_]analysis.storable.Kind{.{ .kind = &values.dynamic_value_kind }};

/// What a host gives a package evaluation whose rules are analysed with dynamic steps: engine/analysis's natives, with
/// `dynamic_actions` and `dynattrs`. Made in `a`.
pub fn natives(a: std.mem.Allocator) std.mem.Allocator.Error!@import("rule").package.Natives {
    var n = try analysis.natives(a);
    const added = [_]eval.value.Named{
        .{ .name = "dynamic_actions", .value = .{ .builtin = &callable.b_dynamic_actions } },
        .{ .name = "dynattrs", .value = .{ .structure = &attrs.namespace } },
    };
    const globals = try a.alloc(eval.value.Named, n.globals.len + added.len);
    @memcpy(globals[0..n.globals.len], n.globals);
    @memcpy(globals[n.globals.len..], &added);
    std.mem.sort(eval.value.Named, globals, {}, byName);
    n.globals = globals;
    return n;
}

fn byName(_: void, x: eval.value.Named, y: eval.value.Named) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "dynamic";
}
