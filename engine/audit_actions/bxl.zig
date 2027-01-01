//! The BXL script that prints Buck2's side of `buildrules audit-actions` (`buildrules audit-actions --bxl [--sample FILE]` prints it; run with
//! `buck2 bxl //<file>:main`). Buck2's `aquery` command prints an action's attributes, its command line among them, but neither its outputs nor
//! the outputs it reads; the script reads all three from Buck2's aquery through BXL (`ctx.aquery()`), and writes them as engine/aquery's
//! listing.zig reads a listing:
//!
//!     target <configured label>
//!     action <index>                                   for each action `aquery().all_actions` gives the target
//!     attr <name> <value>                              for each attribute of its query node, by name
//!     owner <configured label>                         the target its outputs belong to
//!     output <short path>                              for each output
//!     input <configured label> <short path>            for each output of each action of its `aquery().deps(.., 1)`, but itself
//!     input "" <path>                                  for such an output that has no owning target (an anon target's): its path below
//!                                                      the project, `buck-out/v2/art-anon/...`, as the command line spells it
//!     end
//!
//! and, for a target whose analysis fails, `failed <first line of the error>` after its `target` line, in the place of its actions. Every
//! value is a JSON string.
//!
//! The targets are those the script is written with: each target of the sample (`--sample`), or `//...`, every target of the root cell.
//! `ctx.configured_targets` configures each for the target platform its line of the sample names, else for its default platform, and leaves
//! out, with a warning, one that is incompatible with it: the comparison refuses a listing that leaves out a target of the sample
//! (command.zig).

const std = @import("std");
const Allocator = std.mem.Allocator;

/// A target of the script: a label or pattern, as Buck2's command line reads it, and the target platform to configure it for (its default
/// one when null).
pub const Target = struct { label: []const u8, platform: ?[]const u8 = null };

/// The targets of the script when no sample is given: every target of the root cell.
pub const every_target: Target = .{ .label = "//..." };

const head =
    \\# Buck2's actions of the targets below, as `buildrules audit-actions --against` reads them (written by `buildrules audit-actions --bxl`).
    \\TARGETS = [
    \\
;

const body =
    \\]
    \\
    \\def _owner(artifact):
    \\    return str(artifact.owner) if artifact.owner else ""
    \\
    \\def _action(ctx, index, action):
    \\    ctx.output.print("action " + str(index))
    \\    for name in dir(action.attrs):
    \\        ctx.output.print("attr " + json.encode(name) + " " + json.encode(getattr(action.attrs, name).value()))
    \\    outputs = action.action().outputs()
    \\    ctx.output.print("owner " + json.encode(_owner(outputs[0]) if outputs else ""))
    \\    for output in outputs:
    \\        ctx.output.print("output " + json.encode(output.short_path))
    \\    key = str(action)
    \\    for dep in ctx.aquery().deps([action], 1):
    \\        if str(dep) == key or dep.action() == None:
    \\            continue
    \\        for output in dep.action().outputs():
    \\            owner = _owner(output)
    \\            path = output.short_path if owner else get_path_without_materialization(output, ctx)
    \\            ctx.output.print("input " + json.encode(owner) + " " + json.encode(path))
    \\    ctx.output.print("end")
    \\
    \\def _impl(ctx):
    \\    for label, platform in TARGETS:
    \\        for node in ctx.configured_targets([label], target_platform = platform):
    \\            _target(ctx, node)
    \\
    \\def _target(ctx, node):
    \\    ctx.output.print("target " + json.encode(str(node.label)))
    \\    analysed = ctx.lazy.analysis(node.label).catch().resolve()
    \\    if not analysed.is_ok():
    \\        ctx.output.print("failed " + json.encode(str(analysed.unwrap_err()).strip().split("\n")[0]))
    \\        return
    \\    for index, action in enumerate(ctx.aquery().all_actions(node)):
    \\        _action(ctx, index, action)
    \\
    \\main = bxl_main(impl = _impl, cli_args = {})
    \\
;

/// The script over `targets`, each a pair `(label, platform)` of TARGETS, the platform `None` when the target has none.
pub fn script(a: Allocator, targets: []const Target) Allocator.Error![]const u8 {
    // The parts of the text, then the text in one allocation.
    var parts: std.ArrayList([]const u8) = try .initCapacity(a, 2 + 5 * targets.len);
    parts.appendAssumeCapacity(head);
    for (targets) |t| {
        const label = try std.json.Stringify.valueAlloc(a, t.label, .{});
        const platform = if (t.platform) |p| try std.json.Stringify.valueAlloc(a, p, .{}) else "None";
        parts.appendSliceAssumeCapacity(&.{ "    (", label, ", ", platform, "),\n" });
    }
    parts.appendAssumeCapacity(body);
    return std.mem.concat(a, u8, parts.items);
}
