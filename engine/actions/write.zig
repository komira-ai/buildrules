//! `ctx.actions.write` and `ctx.actions.write_json` (Buck2's app/buck2_action_impl/src/context/write.rs, at the commit analysis.zig
//! names), and the `write_macros_to_file` action a write registers before itself when its content holds macros that write to a file.
//!
//! `write(output, content, /, *, is_executable = False, allow_args = False, with_inputs = False, absolute = False,
//! has_content_based_path = None, ...)` writes `content`, a command-line argument or a list of them (a list is copied into a
//! `cmd_args` there and then; a `cmd_args` is kept, so what is added to it later is written), its arguments one to a line with no
//! newline after the last. It gives the artifact of the file it writes, which carries (as artifacts an action reads with it) what
//! `content` reads when `with_inputs = True`; with `allow_args = True` it gives that artifact and the list of the files its macros
//! write. A content that holds no macros writes none.
//!
//! `write_json(output, content, /, *, with_inputs = False, pretty = False, absolute = False, has_content_based_path = None, ...)`
//! writes `content` as JSON (json.zig). It gives the artifact of the file, or with `with_inputs = True` a `WriteJsonCliArgs`: a
//! command-line argument that writes the path of that file and reads it and every artifact of `content`.
//!
//! Each method checks its parameters' types first, with Buck2's words (``Type of parameter `content` doesn't match, expected `...`,
//! actual `...` ``). Then: the output (registry.zig, `output`), which a write wants to be a file; then what `content` reads: an output
//! of this analysis that is not bound to an action yet is refused (artifact.zig, `input`) when `with_inputs = True` (it would be read
//! with the file), or when its path is made from its content (the path written needs it); one that is not, and is not read, passes, as
//! it does in Buck2. A value in the content of `write_json` that it does not write is refused here (``Expected `<json type>`, but got
//! `...` ``), at any depth.
//!
//! `use_dep_files_placeholder_for_content_based_paths = True` writes, in Buck2, a fixed placeholder for the path of each artifact of the
//! content whose path is made from its content, so that the file does not change when only such a path does (the prelude's
//! `<argsfile>_redacted` files, cxx/compile.bzl's `write_for_dep_file_filtering`). No path of the engine is made from content
//! (engine/analysis's docs/output-paths.md): a write with it writes what one without it writes, as Buck2's does for a content whose
//! paths are not made from content.
//!
//! The parameters Buck2 has and the engine does not implement yet (`dep_files_fingerprint_using_canonical_paths`) are accepted at their
//! defaults and refused otherwise, by name. `exec_group` is the execution group the write runs in, the default one for None (registry.zig,
//! `execGroup`): the default group of a rule that does not declare it is refused before the output is read, and a named group as
//! registry.zig refuses it; a write's `write_macros_to_file` action runs in the write's group.
//!
//! **Category and identifier.** `write` and `write_json` register an action of the category `write` and `write_json`, identified by
//! the path the output was declared with. A `write_macros_to_file` action, identified by the short path of the write's output, has one
//! output for each macro: `__macros/<SHA-1 of the write's output path, in hexadecimal>/<i>.macro`.

const std = @import("std");
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const attrs = @import("attrs");
const registry = @import("registry.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Artifact = analysis.Artifact;
const typing = analysis.typing;
const checkParam = analysis.builtin.checkParam;

const none_or_bool = typing.noneOr(&typing.bool);

/// The parameters of `write`, in Buck2's order.
const write_params = [_]eval.args.Param{
    .{ .name = "output", .required = true, .positional_only = true },
    .{ .name = "content", .required = true, .positional_only = true },
    .{ .name = "is_executable", .named_only = true },
    .{ .name = "allow_args", .named_only = true },
    .{ .name = "with_inputs", .named_only = true },
    .{ .name = "dep_files_fingerprint_using_canonical_paths", .named_only = true },
    .{ .name = "absolute", .named_only = true },
    .{ .name = "has_content_based_path", .named_only = true },
    .{ .name = "use_dep_files_placeholder_for_content_based_paths", .named_only = true },
    .{ .name = "exec_group", .named_only = true },
};

/// `ctx.actions.write` (see the file comment).
pub fn write(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const x = registry.self(this);
    var given: [write_params.len]?Value = undefined;
    try eval.args.bind(ev, "write", args, &write_params, &given);
    try checkParam(ev, "output", &typing.output, given[0].?);
    try checkParam(ev, "content", &typing.arg_or_list, given[1].?);
    for (given[2..7], write_params[2..7]) |v, p| if (v) |b| try checkParam(ev, p.name, &typing.bool, b);
    if (given[7]) |v| try checkParam(ev, "has_content_based_path", &none_or_bool, v);
    if (given[8]) |v| try checkParam(ev, "use_dep_files_placeholder_for_content_based_paths", &typing.bool, v);
    try registry.unsupported(ev, "write", "dep_files_fingerprint_using_canonical_paths", given[5]);
    const group = try registry.execGroup(ev, "write", given[9]);
    try registry.defaultDeclared(ev, x, group);
    const out = try registry.output(ev, x, given[0].?, .file, registry.optBool(given[7]));
    return writeOf(ev, x, out, given[1].?, .{
        .is_executable = registry.flag(given[2]),
        .allow_args = registry.flag(given[3]),
        .with_inputs = registry.flag(given[4]),
        .absolute = registry.flag(given[6]),
        .group = group,
    }, 0);
}

/// The flags of a write.
pub const Flags = struct {
    is_executable: bool = false,
    allow_args: bool = false,
    with_inputs: bool = false,
    absolute: bool = false,
    /// The execution group the write runs in.
    group: attrs.types.GroupRef = .default,
};

/// Registers the write of `content` (checked: a command-line argument or a list of them) to the output `out`, after a
/// `write_macros_to_file` action of `macros` files when there are any, and gives what `write` gives. The rendering of a content refuses
/// a macro written to a file (`$(@...)`, engine/analysis's render.zig), so `write` passes 0; a caller that counts them passes their number.
pub fn writeOf(ev: *Eval, x: *registry.Actions, out: *const Artifact, content: Value, flags: Flags, macros: u32) Error!Value {
    const a = ev.arena;
    // A list is copied into a `cmd_args` now (Buck2's `StarlarkCmdArgs::try_from_value_typed`); a command-line argument is kept.
    const line = if (content == .list) (try analysis.cmd_args.make(ev, content)).toValue() else content;
    const read = try reads(ev, line, flags.with_inputs);
    const o = out.output().?;
    const files = try a.alloc(*const Artifact, macros);
    if (macros != 0) {
        var digest: [std.crypto.hash.Sha1.digest_length]u8 = undefined;
        std.crypto.hash.Sha1.hash(o.path, &digest, .{});
        const dir = try std.fmt.allocPrint(a, "__macros/{s}", .{&std.fmt.bytesToHex(digest, .lower)});
        const produced = try a.alloc(registry.Produced, macros);
        const contents = try a.alloc([]const u8, macros);
        for (files, produced, contents, 0..) |*f, *p, *c, i| {
            const name = try std.fmt.allocPrint(a, "{s}/{d}.macro", .{ dir, i });
            f.* = Artifact.fromValue(try x.outputs.declare(ev, null, name, false, o.content_based)).?;
            f.*.output().?.file = true;
            p.* = .{ .artifact = f.*, .type = .file };
            // What each macro writes is rendered with the macro, which the engine does not resolve yet: empty.
            c.* = "";
        }
        try registry.register(ev, x, .{ .category = "write_macros_to_file", .identifier = out.short, .outputs = produced, .work = .{ .write_macros_to_file = contents }, .group = flags.group });
    }
    try registry.register(ev, x, .{
        .category = "write",
        .identifier = o.path,
        .outputs = try a.dupe(registry.Produced, &.{.{ .artifact = out, .type = registry.typeOf(o) }}),
        .work = .{ .write = .{
            .content = line,
            .is_executable = flags.is_executable,
            .absolute = flags.absolute,
            .macro_files = if (flags.allow_args) files else null,
        } },
        .group = flags.group,
    });
    var associated: std.ArrayList(*const Artifact) = .empty;
    if (flags.with_inputs) try associated.appendSlice(a, read);
    if (flags.allow_args) try associated.appendSlice(a, files);
    const result = try analysis.artifact.withAssociated(a, out, associated.items);
    if (!flags.allow_args) return result.toValue();
    const list = try eval.ops.newList(ev, files.len);
    for (files) |f| list.items.appendAssumeCapacity(f.toValue());
    return .{ .tuple = try a.dupe(Value, &.{ result.toValue(), .{ .list = list } }) };
}

/// The artifacts the command line `line` reads, each once, checked as the file comment says.
fn reads(ev: *Eval, line: Value, with_inputs: bool) Error![]const *const Artifact {
    var c: analysis.cmd_args.Collected = .{ .lenient = !with_inputs };
    try analysis.cmd_args.walk(ev, line, &c);
    return artifacts(ev, c);
}

fn artifacts(ev: *Eval, c: analysis.cmd_args.Collected) Error![]const *const Artifact {
    const out = try ev.arena.alloc(*const Artifact, c.inputs.items.len);
    for (c.inputs.items, out) |m, *o| o.* = m.artifact;
    return out;
}

/// The parameters of `write_json`, in Buck2's order.
const json_params = [_]eval.args.Param{
    .{ .name = "output", .required = true, .positional_only = true },
    .{ .name = "content", .required = true, .positional_only = true },
    .{ .name = "with_inputs", .named_only = true },
    .{ .name = "dep_files_fingerprint_using_canonical_paths", .named_only = true },
    .{ .name = "pretty", .named_only = true },
    .{ .name = "absolute", .named_only = true },
    .{ .name = "has_content_based_path", .named_only = true },
    .{ .name = "use_dep_files_placeholder_for_content_based_paths", .named_only = true },
    .{ .name = "exec_group", .named_only = true },
};

/// `ctx.actions.write_json` (see the file comment).
pub fn writeJson(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const x = registry.self(this);
    var given: [json_params.len]?Value = undefined;
    try eval.args.bind(ev, "write_json", args, &json_params, &given);
    try checkParam(ev, "output", &typing.output, given[0].?);
    const content = given[1].?;
    try checkParam(ev, "content", &typing.json, content);
    for (given[2..6], json_params[2..6]) |v, p| if (v) |b| try checkParam(ev, p.name, &typing.bool, b);
    if (given[6]) |v| try checkParam(ev, "has_content_based_path", &none_or_bool, v);
    if (given[7]) |v| try checkParam(ev, "use_dep_files_placeholder_for_content_based_paths", &typing.bool, v);
    try registry.unsupported(ev, "write_json", "dep_files_fingerprint_using_canonical_paths", given[3]);
    const group = try registry.execGroup(ev, "write_json", given[8]);
    try registry.defaultDeclared(ev, x, group);
    const out = try registry.output(ev, x, given[0].?, .file, registry.optBool(given[6]));
    // What the content reads is checked now (Buck2's `CommandLineInputVisitor::new(false)`); nothing is collected.
    var c: analysis.cmd_args.Collected = .{ .lenient = true };
    try analysis.cmd_args.walkJson(ev, content, &c);
    const o = out.output().?;
    try registry.register(ev, x, .{
        .category = "write_json",
        .identifier = o.path,
        .outputs = try ev.arena.dupe(registry.Produced, &.{.{ .artifact = out, .type = registry.typeOf(o) }}),
        .work = .{ .write_json = .{ .content = content, .pretty = registry.flag(given[4]), .absolute = registry.flag(given[5]) } },
        .group = group,
    });
    if (!registry.flag(given[2])) return out.toValue();
    return analysis.cmd_args.jsonArgs(ev.arena, out.toValue(), content);
}
