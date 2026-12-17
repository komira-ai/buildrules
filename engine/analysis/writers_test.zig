//! The values of this module that an analysis cannot make fail as a test wants them to: each repr written to writers of every length
//! short of its text (kit `expectWritten`), and whether a `cmd_args` or a dict holding a value of a kind the caller does not name is
//! storable (storable.zig).

const std = @import("std");
const eval = @import("starlark_eval");
const kit = @import("kit_test.zig");
const cmd_args = @import("cmd_args.zig");
const build_info = @import("build_info.zig");
const config_info = @import("config_info.zig");
const storable = @import("storable.zig");
const Value = eval.value.Value;
const t = std.testing;

/// A host value of a kind no module makes: storable only where the caller names its kind.
const opaque_kind: eval.value.HostKind = .{ .name = "Opaque", .repr = writeOpaque };
const opaque_value: Value = .{ .host = .{ .kind = &opaque_kind, .ptr = &opaque_kind } };

fn writeOpaque(_: *const anyopaque, w: *std.Io.Writer, _: usize) std.Io.Writer.Error!void {
    return w.writeAll("<opaque>");
}

test "writers: a cmd_args with every part, a ValidationSpec and a CommandExecutorConfig are written whole or fail with the writer" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const artifact = try kit.sourceArtifact(arena.allocator(), "a");
    var items = [_]Value{ .{ .string = "x" }, artifact };
    var hidden = [_]Value{ .{ .string = "h" }, .{ .string = "i" } };
    var options: cmd_args.Options = .{
        .relative_to = artifact,
        .relative_to_parent = 1,
        .absolute_prefix = "ap",
        .absolute_suffix = "as",
        .parent = 2,
        .ignore_artifacts = true,
        .salt_hidden = true,
        .delimiter = ",",
        .format = "f{}",
        .prepend = "p",
        .quote = true,
    };
    const c: cmd_args.CmdArgs = .{ .items = .{ .items = &items, .capacity = items.len }, .hidden = .{ .items = &hidden, .capacity = hidden.len }, .options = &options };
    try kit.expectWritten(c.toValue());
    var full: std.Io.Writer.Allocating = .init(t.allocator);
    defer full.deinit();
    try eval.value.writeRepr(&full.writer, c.toValue(), 0);
    try t.expectEqualStrings("cmd_args(\"x\", <source artifact a>, hidden=[\"h\", \"i\"], relative_to=<source artifact a>, relative_to_parent=1, absolute_prefix=\"ap\", absolute_suffix=\"as\", parent=2, ignore_artifacts=True, experimental_salt_hidden=True, delimiter=\",\", format=\"f{}\", prepend=\"p\", quote=\"shell\")", full.written());

    const spec: build_info.ValidationSpec = .{ .name = "v", .result = artifact, .optional = false };
    try kit.expectWritten(.{ .host = .{ .kind = &build_info.validation_spec_kind, .ptr = &spec } });

    var values = [_]Value{ .{ .bool = true }, .{ .bool = false } };
    const executor: eval.value.Struct = .{ .names = &.{ "local_enabled", "remote_enabled" }, .values = &values };
    try kit.expectWritten(.{ .host = .{ .kind = &config_info.executor_kind, .ptr = &executor } });
}

test "storable: a cmd_args is storable when its arguments, hidden arguments and origin are; a dict when its keys and values are" {
    const named = [_]storable.Kind{.{ .kind = &opaque_kind }};
    var good = [_]Value{.{ .string = "x" }};
    var bad = [_]Value{opaque_value};
    var with_origin: cmd_args.Options = .{ .relative_to = opaque_value };
    var no_origin: cmd_args.Options = .{ .delimiter = "," };
    const cases = [_]struct { c: cmd_args.CmdArgs, want: bool }{
        .{ .c = .{}, .want = true },
        .{ .c = .{ .items = .{ .items = &bad, .capacity = 1 } }, .want = false },
        .{ .c = .{ .hidden = .{ .items = &bad, .capacity = 1 } }, .want = false },
        .{ .c = .{ .items = .{ .items = &good, .capacity = 1 }, .options = &with_origin }, .want = false },
        .{ .c = .{ .items = .{ .items = &good, .capacity = 1 }, .options = &no_origin }, .want = true },
    };
    for (cases) |case| {
        try t.expectEqual(case.want, storable.storable(case.c.toValue(), &.{}));
        try t.expect(storable.storable(case.c.toValue(), &named));
    }
    var d: eval.value.Dict = .{};
    defer d.map.deinit(t.allocator);
    try d.map.put(t.allocator, .{ .value = Value.of(1), .hash = 1 }, opaque_value);
    try t.expect(!storable.storable(.{ .dict = &d }, &.{}));
    try t.expect(storable.storable(.{ .dict = &d }, &named));
    // Inputs are storable when each group in them is.
    const groups = [_]Value{opaque_value};
    const in: cmd_args.Inputs = .{ .artifacts = &.{}, .groups = &groups };
    const in_value: Value = .{ .host = .{ .kind = &cmd_args.inputs_kind, .ptr = &in } };
    try t.expect(!storable.storable(in_value, &.{}));
    try t.expect(storable.storable(in_value, &named));
}
