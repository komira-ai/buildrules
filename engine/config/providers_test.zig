//! The providers of providers.zig as globals: called with their named parameters, their fields read back, and refused as Buck2 refuses
//! a call that misses a required parameter or gives a positional one.

const std = @import("std");
const eval = @import("starlark_eval");
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const t = std.testing;

/// The `out` of `//pkg:t`, declared `stub(name = "t", out = <expr>)`, or the refusal.
/// The provider of `all` named `name`.
fn named(name: []const u8) *const config.providers.Provider {
    for (&config.providers.all) |*p| if (std.mem.eql(u8, p.name, name)) return p;
    unreachable;
}

fn out(a: std.mem.Allocator, expr: []const u8) ![]const u8 {
    const build = try std.fmt.allocPrint(a, "stub(name = \"t\", out = {s})\n", .{expr});
    const files = [_][2][]const u8{.{ "pkg/RULES", build }};
    const got = try kit.cquery(a, &files, kit.rules_src, &.{ "//pkg:t", "-a", "out" });
    try kit.expectCquery(&files, &.{ "//pkg:t", "-a", "out" }, got);
    if (std.mem.startsWith(u8, got, "exit 1\n")) return got["exit 1\nout:\nerr:\n".len..];
    const key = "\"out\": ";
    const at = std.mem.indexOf(u8, got, key).?;
    return got[at + key.len .. std.mem.indexOf(u8, got, "\n  }\n}\n").?];
}

test "providers: each is a global, called with named parameters, its fields read back, an optional one None or its default" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("\"x\"", try out(a, "PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {}, values = {})).label"));
    try t.expectEqualStrings("\"{}\"", try out(a, "str(ConfigurationInfo(constraints = {}, values = {}).root_values)"));
    try t.expectEqualStrings("\"None\"", try out(a, "str(ConstraintSettingInfo(label = \"s\").default)"));
    try t.expectEqualStrings("\"None\"", try out(a, "str(ExecutionPlatformRegistrationInfo(platforms = []).fallback)"));
    try t.expectEqualStrings("\"True\"", try out(a, "str(CommandExecutorConfig(local_enabled = True, remote_enabled = False).local_enabled)"));
    // The engine runs no analysis: a DefaultInfo field not given is None.
    try t.expectEqualStrings("\"None\"", try out(a, "str(DefaultInfo().other_outputs)"));
    try t.expectEqualStrings("\"None\"", try out(a, "str(TransitionInfo(impl = len).attrs)"));
    for (config.providers.all) |p| {
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "\"{s}\"", .{p.name}), try out(a, try std.fmt.allocPrint(a, "repr({s})", .{p.name})));
        try t.expectEqualStrings("\"Provider\"", try out(a, try std.fmt.allocPrint(a, "type({s})", .{p.name})));
    }
}

test "providers: a missing required parameter and a positional argument are refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const missing = try out(a, "PlatformInfo(label = \"x\").label");
    try t.expect(std.mem.startsWith(u8, missing, "Error evaluating build file: `root//pkg/RULES`\n"));
    try t.expect(std.mem.indexOf(u8, missing, "configuration") != null);
    const positional = try out(a, "ConstraintSettingInfo(\"s\").label");
    try t.expect(std.mem.startsWith(u8, positional, "Error evaluating build file: `root//pkg/RULES`\n"));
}

test "providers: CommandExecutorConfig keeps a named argument it has no parameter for, still requires its two, and another provider refuses one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The others are kept as given, in any position among the named arguments, beside the two parameters.
    const call = "CommandExecutorConfig(use_limited_hybrid = \"yes\", local_enabled = True, priority = \"high\", remote_enabled = False)";
    try t.expectEqualStrings("\"yes\"", try out(a, call ++ ".use_limited_hybrid"));
    try t.expectEqualStrings("\"high\"", try out(a, call ++ ".priority"));
    try t.expectEqualStrings("\"False\"", try out(a, "str(" ++ call ++ ".remote_enabled)"));
    // With no other, the struct has the two.
    try t.expectEqualStrings("\"False\"", try out(a, "str(CommandExecutorConfig(remote_enabled = False, local_enabled = True).remote_enabled)"));
    // A kept argument does not stand in for a required one.
    const missing = try out(a, "CommandExecutorConfig(local_enabled = True, remote = False).remote");
    try t.expect(std.mem.startsWith(u8, missing, "Error evaluating build file: `root//pkg/RULES`\n"));
    try t.expect(std.mem.indexOf(u8, missing, "missing argument for remote_enabled") != null);
    // Every other provider refuses a named argument it has no parameter for.
    const extra = try out(a, "ConstraintSettingInfo(label = \"s\", local_enabled = True).label");
    try t.expect(std.mem.startsWith(u8, extra, "Error evaluating build file: `root//pkg/RULES`\n"));
    try t.expect(std.mem.indexOf(u8, extra, "ConstraintSettingInfo: unexpected keyword argument \"local_enabled\"") != null);
}

test "providers: an attrs.dep names them; CommandExecutorConfig is no provider of a dependency" {
    try t.expectEqualStrings("PlatformInfo", config.providers.provider(named("PlatformInfo").toValue()).?.name);
    try t.expectEqual(@as(?@import("attrs").types.ProviderId, null), config.providers.provider(named("CommandExecutorConfig").toValue()));
    try t.expectEqual(@as(?@import("attrs").types.ProviderId, null), config.providers.provider(.none));
}

test "providers: cmd_args is a name a rule's implementation may use, and a call of it is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("\"True\"", try out(a, "str(cmd_args != None)"));
    const called = try out(a, "str(cmd_args(\"x\"))");
    try t.expect(std.mem.startsWith(u8, called, "Error evaluating build file: `root//pkg/RULES`\n"));
    try t.expect(std.mem.indexOf(u8, called, "`cmd_args()` is called by a rule's analysis, which the engine does not run") != null);
}

test "providers: dir() of an instance names its fields" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("\"True\"", try out(arena.allocator(), "str(sorted(dir(PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {}, values = {})))) == [\"configuration\", \"label\"])"));
}

test "providers: a provider's repr is its name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("\"PlatformInfo\"", try out(arena.allocator(), "str(PlatformInfo)"));
}

test "providers: a provider call stops cleanly at each allocation the interpreter refuses" {
    // The call's struct, its fields and the split of a CommandExecutorConfig's named arguments are made in the interpreter's arena.
    const files = [_][2][]const u8{.{
        "pkg/RULES",
        "stub(name = \"t\", out = str(CommandExecutorConfig(use_limited_hybrid = \"yes\", local_enabled = True, remote_enabled = False)) + str(PlatformInfo(label = \"x\", configuration = ConfigurationInfo(constraints = {}, values = {}))))\n",
    }};
    try kit.sweepInterpreter(&files, "//pkg:t");
}

test "providers: CommandExecutorConfig with no argument is refused for its first required one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const missing = try out(arena.allocator(), "str(CommandExecutorConfig())");
    try t.expect(std.mem.startsWith(u8, missing, "Error evaluating build file: `root//pkg/RULES`\n"));
    try t.expect(std.mem.indexOf(u8, missing, "missing argument for local_enabled") != null);
}

test "providers: a provider's repr written to a stream with less room than its name fails with error.WriteFailed" {
    var room: [16]u8 = undefined;
    for (0..room.len) |n| {
        var w: std.Io.Writer = .fixed(room[0..n]);
        const got = config.providers.kind.repr(named("PlatformInfo"), &w, 0);
        if (n < "PlatformInfo".len) {
            try t.expectError(error.WriteFailed, got);
        } else {
            try got;
            try t.expectEqualStrings("PlatformInfo", w.buffered());
        }
    }
}

/// What `cquery //pkg:t -a out` gives with `pkg/defs.bzl` holding `defs` and `//pkg:t` a stub whose `out` is `OUT` of it.
fn outOf(a: std.mem.Allocator, defs: []const u8) ![]const u8 {
    const files = [_][2][]const u8{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", "load(\":defs.bzl\", \"OUT\")\nstub(name = \"t\", out = OUT)\n" } };
    const got = try kit.cquery(a, &files, kit.rules_src, &.{ "//pkg:t", "-a", "out" });
    try kit.expectCquery(&files, &.{ "//pkg:t", "-a", "out" }, got);
    return got;
}

test "providers: a provider is the type of its instances, which a frozen module holds; CommandExecutorConfig, which gives a struct, is no type" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ok =
        \\def ok(x: PlatformInfo) -> PlatformInfo:
        \\    return x
        \\P = ok(PlatformInfo(label = "x", configuration = ConfigurationInfo(constraints = {}, values = {})))
        \\
    ;
    // `P`, an instance, is a global of the frozen module `defs.bzl` that the package reads.
    const held = try outOf(a, ok ++ "OUT = P.label + str(type(P))\n");
    try t.expect(std.mem.indexOf(u8, held, "\"out\": \"xPlatformInfo\"") != null);
    const wrong = try outOf(a, ok ++ "OUT = ok(ConfigurationInfo(constraints = {}, values = {})).label\n");
    try t.expect(std.mem.startsWith(u8, wrong, "exit 1\n"));
    try t.expect(std.mem.indexOf(u8, wrong, "PlatformInfo") != null);
    // A value that is no host value at all is no instance either.
    const int_given = try outOf(a, ok ++ "OUT = ok(1).label\n");
    try t.expect(std.mem.startsWith(u8, int_given, "exit 1\n"));
    try t.expect(std.mem.indexOf(u8, int_given, "PlatformInfo") != null);
    const not_type = try outOf(a, "def f(x: CommandExecutorConfig):\n    return x\nOUT = \"\"\n");
    try t.expect(std.mem.indexOf(u8, not_type, "Type `CommandExecutorConfig` is not a valid type annotation") != null);
}

test "providers: Instance.fromValue gives the instance a value is, and null for a value that is no host value, a provider, or another module's instance" {
    const platform = named("PlatformInfo");
    const configuration = named("ConfigurationInfo");
    const values = [_]eval.value.Value{ .none, .none };
    const i: config.providers.Instance = .{ .provider = platform, .fields = .{ .names = config.providers.fieldNames(platform), .values = &values } };
    try t.expectEqual(@as(?*const config.providers.Instance, &i), config.providers.Instance.fromValue(i.toValue()));
    const c: config.providers.Instance = .{ .provider = configuration, .fields = .{ .names = config.providers.fieldNames(configuration), .values = &values } };
    try t.expectEqual(@as(?*const config.providers.Instance, &c), config.providers.Instance.fromValue(c.toValue()));
    try t.expectEqual(@as(?*const config.providers.Instance, null), config.providers.Instance.fromValue(.none));
    try t.expectEqual(@as(?*const config.providers.Instance, null), config.providers.Instance.fromValue(.{ .string = "x" }));
    try t.expectEqual(@as(?*const config.providers.Instance, null), config.providers.Instance.fromValue(platform.toValue()));
}
