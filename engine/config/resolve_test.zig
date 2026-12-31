//! `select()` resolved for a platform by the most specific match (resolve.zig), through `cquery` over a repository in memory: the
//! platforms and config settings of the kit's `cfg/RULES`.

const std = @import("std");
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const t = std.testing;

/// The JSON of the attribute `attr` of `//pkg:t`, declared `stub(name = "t", <attr> = <expr>)`, configured for `//cfg:<platform>`;
/// or the refusal (`error: ...`) when the command fails. The command is also run with allocations refused (kit `expectCquery`).
fn configured(a: std.mem.Allocator, attr: []const u8, expr: []const u8, platform: []const u8, more: []const u8) ![]const u8 {
    return configuredFor(a, attr, expr, try std.fmt.allocPrint(a, "//cfg:{s}", .{platform}), more, true);
}

/// `configured` for the platform target `platform` (a label), also with allocations refused when `swept`.
fn configuredFor(a: std.mem.Allocator, attr: []const u8, expr: []const u8, platform: []const u8, more: []const u8, swept: bool) ![]const u8 {
    const load = if (std.mem.indexOf(u8, more, "constraint(") != null)
        kit.constraint_load
    else if (std.mem.indexOf(u8, more, "none_rule(") != null)
        "load(\":c.bzl\", \"none_rule\")\n"
    else
        "";
    const build = try std.fmt.allocPrint(a, "{s}{s}stub(name = \"t\", {s} = {s})\n", .{ load, more, attr, expr });
    const files = [_][2][]const u8{ .{ "pkg/RULES", build }, .{ "pkg/c.bzl", kit.constraint_bzl } };
    const plat = try std.fmt.allocPrint(a, "--target-platforms={s}", .{platform});
    const argv = [_][]const u8{ "//pkg:t", plat, "-a", attr };
    const got = try kit.cquery(a, &files, kit.rules_src, &argv);
    if (swept) try kit.expectCquery(&files, &argv, got);
    if (std.mem.startsWith(u8, got, "exit 1\n")) return std.fmt.allocPrint(a, "error: {s}", .{std.mem.trimEnd(u8, got["exit 1\nout:\nerr:\n".len..], "\n")});
    try t.expect(std.mem.startsWith(u8, got, "exit 0\n"));
    const key = try std.fmt.allocPrint(a, "\"{s}\": ", .{attr});
    const at = std.mem.indexOf(u8, got, key).?;
    const rest = got[at + key.len ..];
    return rest[0 .. std.mem.indexOf(u8, rest, "\n  }\n}\n").?];
}

fn expectValue(want: []const u8, attr: []const u8, expr: []const u8, platform: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try configured(arena.allocator(), attr, expr, platform, ""));
}

test "resolve: a none_rule key matches no platform, so the default is taken (the prelude's `config//:none`)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const expr = "select({\":none\": \"never\", \"DEFAULT\": \"default\"})";
    for ([_][]const u8{ "linux_x86_64", "macos_arm64" }) |p| {
        try t.expectEqualStrings("\"default\"", try configured(a, "out", expr, p, "none_rule(name = \"none\")\n"));
    }
}

test "resolve: refinement beats a shorter key, wherever it is in the dict" {
    // `is_linux_arm64` has each constraint of `is_linux` and one more: it wins on linux arm64 though `is_linux` is first. A resolver
    // that took the first key that matches would answer "linux".
    const expr = "select({\"//cfg:is_linux\": \"linux\", \"//cfg:is_linux_arm64\": \"linux-arm64\", \"DEFAULT\": \"other\"})";
    try expectValue("\"linux-arm64\"", "out", expr, "linux_arm64");
    try expectValue("\"linux\"", "out", expr, "linux_x86_64");
    try expectValue("\"other\"", "out", expr, "macos_arm64");
    // A constraint value is a key too, with its one constraint.
    try expectValue("\"arm\"", "out", "select({\"//cfg:arm64\": \"arm\", \"//cfg:is_linux_arm64\": \"both\", \"DEFAULT\": \"\"})", "macos_arm64");
    try expectValue("\"both\"", "out", "select({\"//cfg:arm64\": \"arm\", \"//cfg:is_linux_arm64\": \"both\", \"DEFAULT\": \"\"})", "linux_arm64");
    // The more specific key first: a later key it refines does not displace it.
    try expectValue("\"linux-arm64\"", "out", "select({\"//cfg:is_linux_arm64\": \"linux-arm64\", \"//cfg:is_linux\": \"linux\"})", "linux_arm64");
}

test "resolve: two keys that match, neither more specific, with different values, are refused naming both" {
    try expectValue(
        "error: Both select keys `root//cfg:is_linux` and `root//cfg:is_arm64` match the configuration, but neither is more specific and they have different values",
        "out",
        "select({\"//cfg:is_linux\": \"a\", \"//cfg:is_arm64\": \"b\"})",
        "linux_arm64",
    );
    // With the same value they agree: no refusal.
    try expectValue("\"same\"", "out", "select({\"//cfg:is_linux\": \"same\", \"//cfg:is_arm64\": \"same\"})", "linux_arm64");
    // A third key that refines both settles it.
    try expectValue("\"c\"", "out", "select({\"//cfg:is_linux\": \"a\", \"//cfg:is_arm64\": \"b\", \"//cfg:is_linux_arm64\": \"c\"})", "linux_arm64");
}

test "resolve: no key matching takes DEFAULT, and with no DEFAULT is refused with each key" {
    try expectValue("\"d\"", "out", "select({\"//cfg:is_linux\": \"l\", \"DEFAULT\": \"d\"})", "macos_arm64");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try configured(a, "out", "select({\"//cfg:is_linux\": \"l\", \"//cfg:is_linux_arm64\": \"la\"})", "macos_arm64", "");
    try t.expect(std.mem.startsWith(u8, got, "error: None of 2 conditions matched configuration `root//cfg:macos_arm64#"));
    try t.expect(std.mem.endsWith(u8, got, "` and no default was set:\n  root//cfg:is_linux\n  root//cfg:is_linux_arm64"));
}

test "resolve: a select_fail taken fails, a select_incompatible taken leaves the target out" {
    try expectValue("error: select resolved to select_fail(): no macos", "out", "select({\"//cfg:is_linux\": \"l\", \"DEFAULT\": select_fail(\"no macos\")})", "macos_arm64");
    try expectValue("\"l\"", "out", "select({\"//cfg:is_linux\": \"l\", \"DEFAULT\": select_fail(\"no macos\")})", "linux_x86_64");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const files = [_][2][]const u8{.{ "pkg/RULES", "stub(name = \"t\", out = select({\"//cfg:is_linux\": \"l\", \"DEFAULT\": select_incompatible(\"linux only\")}))\n" }};
    const argv = [_][]const u8{ "//pkg:t", "--target-platforms", "//cfg:macos_arm64" };
    const got = try kit.cquery(arena.allocator(), &files, kit.rules_src, &argv);
    try t.expect(std.mem.startsWith(u8, got, "exit 0\nout:\nerr:\nSkipped 1 incompatible targets:\n  root//pkg:t (root//cfg:macos_arm64#"));
    try kit.expectCquery(&files, &argv, got);
}

test "resolve: a select in a list, a dict, a tuple, an option and a one_of is resolved where it is" {
    try expectValue("[\n      \"a\",\n      \"l\"\n    ]", "labels", "[\"a\", select({\"//cfg:is_linux\": \"l\", \"DEFAULT\": \"d\"})]", "linux_arm64");
    try expectValue("{\n      \"k\": \"d\"\n    }", "env", "{\"k\": select({\"//cfg:is_linux\": \"l\", \"DEFAULT\": \"d\"})}", "macos_arm64");
    try expectValue("[\n      \"l\",\n      []\n    ]", "pair", "(select({\"//cfg:is_linux\": \"l\", \"DEFAULT\": \"d\"}), [])", "linux_arm64");
    try expectValue("[\n      \"m\"\n    ]", "maybe", "select({\"//cfg:is_linux\": [\"l\"], \"DEFAULT\": [\"m\"]})", "macos_arm64");
    try expectValue("7", "bar", "select({\"//cfg:is_linux\": 7, \"DEFAULT\": [\"m\"]})", "linux_arm64");
}

test "resolve: a sum is concatenated after each side is resolved" {
    try expectValue("[\n      \"a\",\n      \"l\"\n    ]", "labels", "[\"a\"] + select({\"//cfg:is_linux\": [\"l\"], \"DEFAULT\": []})", "linux_x86_64");
    try expectValue("\"x-l\"", "out", "\"x-\" + select({\"//cfg:is_linux\": \"l\", \"DEFAULT\": \"d\"})", "linux_x86_64");
    try expectValue("\"run d\"", "cmd", "\"run \" + select({\"//cfg:is_linux\": \"l\", \"DEFAULT\": \"d\"})", "macos_arm64");
    try expectValue("{\n      \"a\": \"1\",\n      \"b\": \"2\"\n    }", "env", "{\"a\": \"1\"} + select({\"DEFAULT\": {\"b\": \"2\"}})", "macos_arm64");
    // A sorted dict's merged entries are sorted by key.
    try expectValue("{\n      \"a\": \"1\",\n      \"b\": \"2\"\n    }", "ordered", "{\"b\": \"2\"} + select({\"DEFAULT\": {\"a\": \"1\"}})", "macos_arm64");
    try expectValue("error: got same key in both sides of dictionary concat (key `\"a\"`)", "env", "{\"a\": \"1\"} + select({\"DEFAULT\": {\"a\": \"2\"}})", "macos_arm64");
    // Buck2's test_select_concat: a sum of one_of values, nested in a select's branch.
    try expectValue("[]", "bar", "[] + select({\"DEFAULT\": [] + select({\"DEFAULT\": []})})", "macos_arm64");
    try expectValue("[\n      \"a\",\n      \"b\"\n    ]", "bar", "[\"a\"] + select({\"DEFAULT\": [\"b\"]})", "macos_arm64");
    try expectValue("error: Cannot concatenate values coerced/configured to different oneof variants: `attrs.list(attrs.string())` and `attrs.int()`", "bar", "[\"a\"] + select({\"DEFAULT\": 1})", "macos_arm64");
}

test "resolve: config setting values compare the config keys RULES.toml declares" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const settings =
        \\config_setting(name = "opt", values = {"mode": "opt"})
        \\config_setting(name = "dbg", values = {"mode": "dbg"})
        \\config_setting(name = "opt_linux", constraint_values = ["//cfg:linux"], values = {"mode": "opt"})
        \\config_setting(name = "jobs4", values = {"jobs": "4", "strict": "true"})
        \\config_setting(name = "nojobs", values = {"jobs": "5"})
        \\config_setting(name = "flags", values = {"flags": "-g"})
        \\config_setting(name = "undeclared", values = {"build.mode": "opt"})
        \\
    ;
    try t.expectEqualStrings("\"o\"", try configured(a, "out", "select({\":opt\": \"o\", \":dbg\": \"d\"})", "macos_arm64", settings));
    try t.expectEqualStrings("\"ol\"", try configured(a, "out", "select({\":opt\": \"o\", \":opt_linux\": \"ol\"})", "linux_x86_64", settings));
    try t.expectEqualStrings("\"j\"", try configured(a, "out", "select({\":jobs4\": \"j\", \":nojobs\": \"n\"})", "linux_x86_64", settings));
    try t.expectEqualStrings(
        "error: config_setting `values`: the config key `flags` is a list, and a value compares one string",
        try configured(a, "out", "select({\":flags\": \"f\", \"DEFAULT\": \"\"})", "linux_x86_64", settings),
    );
    const got = try configured(a, "out", "select({\":undeclared\": \"u\", \"DEFAULT\": \"\"})", "linux_x86_64", settings);
    try t.expect(std.mem.startsWith(u8, got, "error: config_setting `values`: "));
    try t.expect(std.mem.indexOf(u8, got, "build.mode") != null);
}

test "resolve: a select key that is not a config setting or a constraint value is refused" {
    try expectValue(
        "error: `root//cfg:linux_x86_64` target doesn't have a `ConfigurationInfo` provider so it can't be selected. Possible selectable rules are `config_setting` and `constraint_value`.",
        "out",
        "select({\"//cfg:linux_x86_64\": \"p\"})",
        "linux_x86_64",
    );
}

test "resolve: keys none refines all of: one a later key refines is dropped, one it does not is kept" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const settings =
        \\config_setting(name = "opt", values = {"mode": "opt"})
        \\config_setting(name = "opt_linux", constraint_values = ["//cfg:linux"], values = {"mode": "opt"})
        \\config_setting(name = "strict_off", values = {"strict": "false"})
        \\
    ;
    // is_linux_arm64 and opt neither refine the other; is_linux, after them, is refined by is_linux_arm64 and dropped.
    try t.expectEqualStrings(
        "error: Both select keys `root//cfg:is_linux_arm64` and `root//pkg:opt` match the configuration, but neither is more specific and they have different values",
        try configured(a, "out", "select({\"//cfg:is_linux_arm64\": \"la\", \":opt\": \"o\", \"//cfg:is_linux\": \"l\"})", "linux_arm64", settings),
    );
    // is_linux and is_arm64 kept; opt_linux refines is_linux (dropped) but not is_arm64 (kept).
    try t.expectEqualStrings(
        "error: Both select keys `root//cfg:is_arm64` and `root//pkg:opt_linux` match the configuration, but neither is more specific and they have different values",
        try configured(a, "out", "select({\"//cfg:is_linux\": \"l\", \"//cfg:is_arm64\": \"a\", \":opt_linux\": \"ol\"})", "linux_arm64", settings),
    );
    // A bool config key compares `true` or `false`.
    try t.expectEqualStrings("\"d\"", try configured(a, "out", "select({\":strict_off\": \"s\", \"DEFAULT\": \"d\"})", "linux_arm64", settings));
}

test "resolve: an attrs.any() value is kept (it holds no select), a sum of it concatenated, and a sum of other kinds refused" {
    try expectValue("[\n      \"l\"\n    ]", "anything", "[\"l\"]", "linux_arm64");
    try expectValue("{\n      \"k\": \"d\"\n    }", "anything", "{\"k\": \"d\"}", "macos_arm64");
    try expectValue("{\n      \"a\": \"1\",\n      \"b\": \"2\"\n    }", "anything", "{\"b\": \"2\"} + select({\"DEFAULT\": {\"a\": \"1\"}})", "macos_arm64");
    try expectValue("error: addition not supported for this attribute type `1`", "anything", "1 + select({\"DEFAULT\": 2})", "macos_arm64");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try configured(arena.allocator(), "anything", "[\"a\"] + select({\"DEFAULT\": \"b\"})", "macos_arm64", "");
    try t.expectEqualStrings("error: addition not supported for these attribute type `list` and value `\"b\"`", got);
}

test "resolve: a target whose target_compatible_with or compatible_with does not match is left out" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const build =
        \\stub(name = "linux_only", target_compatible_with = ["//cfg:linux"])
        \\stub(name = "linux_arm64", target_compatible_with = ["//cfg:linux", "//cfg:is_arm64"])
        \\stub(name = "linux_or_arm64", compatible_with = ["//cfg:linux", "//cfg:arm64"])
        \\stub(name = "any")
        \\
    ;
    const files = [_][2][]const u8{.{ "pkg/RULES", build }};
    const Want = struct { platform: []const u8, kept: []const []const u8, skipped: []const []const u8 };
    const cases = [_]Want{
        .{ .platform = "linux_x86_64", .kept = &.{ "any", "linux_only", "linux_or_arm64" }, .skipped = &.{"linux_arm64"} },
        .{ .platform = "linux_arm64", .kept = &.{ "any", "linux_arm64", "linux_only", "linux_or_arm64" }, .skipped = &.{} },
        .{ .platform = "macos_arm64", .kept = &.{ "any", "linux_or_arm64" }, .skipped = &.{ "linux_only", "linux_arm64" } },
    };
    for (cases) |c| {
        const plat = try std.fmt.allocPrint(a, "--target-platforms=//cfg:{s}", .{c.platform});
        const got = try kit.cquery(a, &files, kit.rules_src, &.{ "//pkg:", plat });
        try kit.expectCquery(&files, &.{ "//pkg:", plat }, got);
        for (c.kept) |k| try t.expect(std.mem.indexOf(u8, got, try std.fmt.allocPrint(a, "\nroot//pkg:{s} (", .{k})) != null);
        for (c.skipped) |k| try t.expect(std.mem.indexOf(u8, got, try std.fmt.allocPrint(a, "\n  root//pkg:{s} (", .{k})) != null);
        const note = try std.fmt.allocPrint(a, "err:\nSkipped {d} incompatible targets:\n", .{c.skipped.len});
        try t.expectEqual(c.skipped.len != 0, std.mem.indexOf(u8, got, note) != null);
    }
}

test "resolve: a select_incompatible taken in a list, a dict, a tuple, a one_of or a sum leaves the target out" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const never = "select({\"//cfg:is_linux\": select_incompatible(\"linux only\"), \"DEFAULT\": \"d\"})";
    const values = [_][2][]const u8{
        .{ "labels", "[\"a\", " ++ never ++ "]" },
        .{ "env", "{\"k\": " ++ never ++ "}" },
        .{ "pair", "(" ++ never ++ ", [])" },
        .{ "bar", "[" ++ never ++ "]" },
        .{ "out", "\"a\" + " ++ never },
    };
    for (values) |v| {
        const build = try std.fmt.allocPrint(a, "stub(name = \"t\", {s} = {s})\n", .{ v[0], v[1] });
        const files = [_][2][]const u8{.{ "pkg/RULES", build }};
        const argv = [_][]const u8{ "//pkg:t", "--target-platforms", "//cfg:linux_arm64" };
        const got = try kit.cquery(a, &files, kit.rules_src, &argv);
        errdefer std.debug.print("{s} = {s}:\n{s}\n", .{ v[0], v[1], got });
        try t.expect(std.mem.startsWith(u8, got, "exit 0\nout:\nerr:\nSkipped 1 incompatible targets:\n  root//pkg:t (root//cfg:linux_arm64#"));
        try kit.expectCquery(&files, &argv, got);
    }
}

test "resolve: a tuple in an attrs.any() value is kept" {
    try expectValue("[\n      \"a\",\n      1\n    ]", "anything", "(\"a\", 1)", "linux_arm64");
}

test "resolve: a bool config value compares as `true`" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const on = "config_setting(name = \"strict_on\", values = {\"strict\": \"true\"})\n";
    try t.expectEqualStrings("\"s\"", try configured(arena.allocator(), "out", "select({\":strict_on\": \"s\", \"DEFAULT\": \"d\"})", "linux_arm64", on));
}

test "resolve: a target_compatible_with or compatible_with naming a target that is no setting is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "target_compatible_with", "compatible_with" }) |attr| {
        const build = try std.fmt.allocPrint(a, "stub(name = \"s\")\nstub(name = \"t\", {s} = [\":s\"])\n", .{attr});
        const files = [_][2][]const u8{.{ "pkg/RULES", build }};
        try t.expectEqualStrings(
            "`root//pkg:s` is a `stub` target, which has no configuration provider",
            try kit.cqueryRefusal(a, &files, &.{ "//pkg:t", "--target-platforms=//cfg:linux_arm64" }),
        );
    }
}

test "resolve: a bool config value compares as `false` when RULES.toml's default is false" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = try std.mem.replaceOwned(u8, a, kit.rules_src, "strict = { type = \"bool\", default = true", "strict = { type = \"bool\", default = false");
    const files = [_][2][]const u8{.{ "pkg/RULES", "config_setting(name = \"strict_off\", values = {\"strict\": \"false\"})\nstub(name = \"t\", out = select({\":strict_off\": \"s\", \"DEFAULT\": \"d\"}))\n" }};
    const argv = [_][]const u8{ "//pkg:t", "-a", "out" };
    const got = try kit.cquery(a, &files, rules, &argv);
    try t.expect(std.mem.indexOf(u8, got, "\"out\": \"s\"") != null);
    try kit.expectCqueryWith(&files, rules, &argv, got);
}

test "resolve: target_compatible_with and compatible_with keys may be config settings with config values" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const build =
        \\config_setting(name = "opt", values = {"mode": "opt"})
        \\config_setting(name = "dbg", values = {"mode": "dbg"})
        \\stub(name = "opt_only", target_compatible_with = [":opt"])
        \\stub(name = "dbg_only", target_compatible_with = [":dbg"])
        \\stub(name = "either", compatible_with = [":dbg", ":opt"])
        \\
    ;
    const files = [_][2][]const u8{.{ "pkg/RULES", build }};
    const argv = [_][]const u8{ "//pkg:", "--target-platforms=//cfg:linux_arm64" };
    const got = try kit.cquery(a, &files, kit.rules_src, &argv);
    try t.expect(std.mem.indexOf(u8, got, "\nroot//pkg:opt_only (") != null);
    try t.expect(std.mem.indexOf(u8, got, "\nroot//pkg:either (") != null);
    try t.expect(std.mem.indexOf(u8, got, "\n  root//pkg:dbg_only (") != null);
    try kit.expectCquery(&files, &argv, got);
}

test "resolve: a target_compatible_with or compatible_with key comparing a list config key is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "target_compatible_with", "compatible_with" }) |attr| {
        const build = try std.fmt.allocPrint(a, "config_setting(name = \"f\", values = {{\"flags\": \"-g\"}})\nstub(name = \"t\", {s} = [\":f\"])\n", .{attr});
        const files = [_][2][]const u8{.{ "pkg/RULES", build }};
        try t.expectEqualStrings(
            "config_setting `values`: the config key `flags` is a list, and a value compares one string",
            try kit.cqueryRefusal(a, &files, &.{ "//pkg:t", "--target-platforms=//cfg:linux_arm64" }),
        );
    }
}

fn configuredGet(_: void, a: std.mem.Allocator) !void {
    const files = [_][2][]const u8{.{ "pkg/RULES", "stub(name = \"t\", out = select({\"//cfg:is_linux\": \"l\", \"DEFAULT\": \"d\"}))\n" }};
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var g = try repo.graph(a, a);
    defer g.deinit();
    const n = try g.node(try kit.label(&repo, a, "//pkg:t"));
    const cfg = try a.create(config.Configuration);
    cfg.* = try config.platform.configurationOf(&g, try kit.label(&repo, a, "//cfg:linux_x86_64"));
    const c = switch (try config.configure(&g, n, cfg)) {
        .configured => |x| x,
        .incompatible => return error.TestUnexpectedResult,
    };
    try t.expectEqualStrings("l", c.get("out").?.string);
    try t.expect(c.get("no_such_attribute") == null);
}

test "resolve: a configured target's attribute is its value for the configuration, and an attribute its rule has not is null" {
    try kit.sweep({}, configuredGet);
}

const constraint_build =
    \\constraint(name = "os", values = ["linux", "macos", "none"], default = "none", aliases = {"mac": "macos"})
    \\config_setting(name = "is_linux", constraint_values = [":os[linux]"])
    \\config_setting(name = "is_none", constraint_values = [":os[none]"])
    \\platform(name = "on_linux", constraint_values = [":os[linux]"])
    \\platform(name = "on_mac", constraint_values = [":os[mac]"])
    \\platform(name = "bare")
    \\
;

fn expectChosen(want: []const u8, expr: []const u8, platform: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try configuredFor(arena.allocator(), "out", expr, platform, constraint_build, false));
}

test "resolve: a select key that is a constraint value with a sub-target, and a config setting over one, take the platform's value of the setting" {
    const expr = "select({\":os[linux]\": \"l\", \":os[mac]\": \"m\", \"DEFAULT\": \"d\"})";
    try expectChosen("\"l\"", expr, "//pkg:on_linux");
    try expectChosen("\"m\"", expr, "//pkg:on_mac");
    try expectChosen("\"d\"", expr, "//pkg:bare");
    try expectChosen("\"l\"", "select({\":is_linux\": \"l\", \"DEFAULT\": \"d\"})", "//pkg:on_linux");
    try expectChosen("\"d\"", "select({\":is_linux\": \"l\", \"DEFAULT\": \"d\"})", "//pkg:on_mac");
}

test "resolve: a platform that sets no value for a constraint setting has its default, which a key naming the default value matches" {
    // The platform sets no `os`: the default `none` is its value, for the key `:os[none]`, the config setting over it and `:os[default]`,
    // and not for the key of another value.
    try expectChosen("\"n\"", "select({\":os[none]\": \"n\", \":os[linux]\": \"l\", \"DEFAULT\": \"d\"})", "//pkg:bare");
    try expectChosen("\"n\"", "select({\":is_none\": \"n\", \"DEFAULT\": \"d\"})", "//pkg:bare");
    try expectChosen("\"n\"", "select({\":os[default]\": \"n\", \"DEFAULT\": \"d\"})", "//pkg:bare");
    try expectChosen("\"d\"", "select({\":is_none\": \"n\", \"DEFAULT\": \"d\"})", "//pkg:on_linux");
}
