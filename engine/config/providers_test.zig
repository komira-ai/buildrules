//! The providers of providers.zig as globals: called with their named parameters, their fields read back, and refused as Buck2 refuses
//! a call that misses a required parameter or gives a positional one.

const std = @import("std");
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

test "providers: a provider's repr is its name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings("\"PlatformInfo\"", try out(arena.allocator(), "str(PlatformInfo)"));
}
