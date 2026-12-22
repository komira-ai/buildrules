//! What a host gives an evaluation (package.zig, `Natives`): its globals, which values are providers, and what reads a value of its own
//! in a target's value and in an attribute's default, only where the attribute is configurable.

const std = @import("std");
const eval = @import("starlark_eval");
const attrs = @import("attrs");
const rule = @import("rule.zig");
const kit = @import("kit_test.zig");
const t = std.testing;
const Value = eval.value.Value;

/// A value of the host's own: what the host's selector reads (as engine/select's reads a `select()`).
const picked_kind: eval.value.HostKind = .{ .name = "Picked", .repr = writePicked };

fn writePicked(_: *const anyopaque, w: *std.Io.Writer, _: usize) std.Io.Writer.Error!void {
    return w.writeAll("picked()");
}

var picked_state: u8 = 0;
const picked: Value = .{ .host = .{ .kind = &picked_kind, .ptr = &picked_state } };

/// The host's provider: `Info`.
const info_kind: eval.value.HostKind = .{ .name = "Provider", .repr = writeInfo };

fn writeInfo(_: *const anyopaque, w: *std.Io.Writer, _: usize) std.Io.Writer.Error!void {
    return w.writeAll("Info");
}

var info_state: u8 = 0;
const info: Value = .{ .host = .{ .kind = &info_kind, .ptr = &info_state } };

fn provider(v: Value) ?attrs.types.ProviderId {
    if (v != .host or v.host.kind != &info_kind) return null;
    return .{ .name = "Info" };
}

/// Reads `picked` as the string `"picked"`, and refuses it in an attribute that is not configurable (as engine/select refuses a
/// `select()` there).
fn coercePicked(ctx: *attrs.coerce.Ctx, _: *const attrs.AttrType, v: Value, _: ?attrs.NodeValue) attrs.coerce.Error!?attrs.NodeValue {
    if (v != .host or v.host.kind != &picked_kind) return null;
    if (!ctx.configurable) return ctx.fail("picked() in an attribute that is not configurable", &.{});
    return .{ .string = "picked" };
}

const selector: attrs.coerce.Selector = .{ .coerce = coercePicked };

const globals = [_]eval.value.Named{
    .{ .name = "Info", .value = info },
    .{ .name = "picked", .value = picked },
};

const host: rule.package.Natives = .{ .globals = &globals, .provider = provider, .selector = &selector };

const defs =
    \\def _impl(ctx):
    \\    return [Info()]
    \\
    \\r = rule(impl = _impl, attrs = {
    \\    "out": attrs.string(default = picked),
    \\    "dep": attrs.option(attrs.dep(providers = [Info]), default = None),
    \\})
    \\
;

fn files(build: []const u8) [2][2][]const u8 {
    return .{ .{ "rules/defs.bzl", defs }, .{ "pkg/RULES", build } };
}

test "host: its globals, its provider and its selector reach a build file and the defaults of a .bzl file" {
    const fs = files("load(\"//rules:defs.bzl\", \"r\")\nr(name = \"a\")\nr(name = \"b\", out = picked, dep = \":a\")\n");
    try kit.expectJson(&fs, .{ .natives = host },
        \\[
        \\  {
        \\    "buck.type":"root//rules/defs.bzl:r",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"a",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"]
        \\  },
        \\  {
        \\    "buck.type":"root//rules/defs.bzl:r",
        \\    "buck.deps":["root//pkg:a"],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"b",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"],
        \\    "dep":"root//pkg:a",
        \\    "out":"picked"
        \\  }
        \\]
        \\
    );
    // The default of `out` is the selector's value too (the JSON holds only what a target gave).
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var repo = try kit.Repo.init(arena.allocator(), &fs, kit.rules_src);
    var failure: rule.package.Failure = .{};
    var p = try repo.evalFailing(t.allocator, "root", "pkg", null, host, &failure);
    defer p.deinit();
    try t.expectEqualStrings("picked", p.node("a").?.get("out").?.string);
}

test "host: an attribute that is not configurable refuses what the selector reads" {
    // Buck2's `AttrIsConfigurable::No`: name, default_target_platform, visibility, within_view, metadata, modifiers.
    const not_configurable = [_][]const u8{ "name", "default_target_platform", "visibility", "within_view", "metadata", "modifiers" };
    for (not_configurable) |attr| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const call = if (std.mem.eql(u8, attr, "name")) "r(name = picked)\n" else try std.fmt.allocPrint(a, "r(name = \"a\", {s} = picked)\n", .{attr});
        const build = try std.mem.concat(a, u8, &.{ "load(\"//rules:defs.bzl\", \"r\")\n", call });
        const fs = files(build);
        const got = try kit.evaluate(a, &fs, .{ .natives = host });
        // `visibility` and `within_view` are read as a list of patterns before any coercion (package.zig), and refuse it as no list;
        // the others refuse it through the selector, under Buck2's context.
        if (std.mem.eql(u8, attr, "visibility") or std.mem.eql(u8, attr, "within_view")) {
            try t.expectEqualStrings("error: Expected `list`, but got `Picked (repr: picked())`", got);
            continue;
        }
        errdefer std.debug.print("{s}: {s}\n", .{ attr, got });
        try t.expect(std.mem.startsWith(u8, got, try std.fmt.allocPrint(a, "error: Error coercing attribute `{s}` of type `", .{attr})));
        try t.expect(std.mem.endsWith(u8, got, "`: picked() in an attribute that is not configurable"));
    }
}

test "host: the configurable implicit attributes read what the selector reads" {
    // target_compatible_with, compatible_with, exec_compatible_with and tests are configurable: the selector's value is kept, and
    // refused only as the attribute's type refuses a string.
    const fs = files("load(\"//rules:defs.bzl\", \"r\")\nr(name = \"a\", tests = picked)\n");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.evaluate(arena.allocator(), &fs, .{ .natives = host });
    try t.expect(std.mem.indexOf(u8, got, "not configurable") == null);
}

test "host: with none, its names are not globals" {
    const fs = files("r(name = \"a\")\n");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.evaluate(arena.allocator(), &fs, .{});
    try t.expect(std.mem.startsWith(u8, got, "error: "));
    try t.expect(std.mem.indexOf(u8, got, "Variable `") != null);
}

test "host: a global of the host replaces the language's and the engine's of its name, in a file and in __buck2_builtins__" {
    const mine = [_]eval.value.Named{
        .{ .name = "len", .value = .{ .string = "host len" } },
        .{ .name = "sha1", .value = .{ .string = "host sha1" } },
    };
    const fs = [_][2][]const u8{
        .{ "rules/defs.bzl", kit.defs_bzl },
        .{ "pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"x\", out = \" \".join([len, sha1, str(__buck2_builtins__.sha1 == sha1), str(hasattr(__buck2_builtins__, \"len\"))]))\n" },
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const o: kit.Options = .{ .natives = .{ .globals = &mine } };
    const got = try kit.evaluate(arena.allocator(), &fs, o);
    try t.expect(std.mem.indexOf(u8, got, "\"out\":\"host len host sha1 True False\"") != null);
    try kit.sweep(&fs, o, got);
}
