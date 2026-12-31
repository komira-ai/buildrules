//! The grammar (label.zig) on texts written for one rule each: each form a pattern, configured label or load string takes, printed back;
//! each refusal with its class and exact message; and every allocation failing in turn.
//!
//! The cases marked "Buck2:" are the inputs and outcomes of Buck2's own unit tests at facebook/buck2
//! 5b3b13d3eacefe325bf971369197e33c5f4b3968, named by their file and test function: app/buck2_core/src/pattern/pattern.rs
//! (parse_absolute_pattern, parse_relative_pattern, test_relaxed, test_parsed_opt_absolute, parse_providers_pattern,
//! test_parse_configured_providers_pattern, parse_pattern_failure, bad_providers_label, test_parsed_pattern_display,
//! test_relative_pattern_with_parent, test_parsed_pattern_with_modifiers_relaxed, test_parsed_pattern_fails_with_modifiers,
//! test_split_cfg_with_spaces_in_path, hash_in_text_is_not_a_flavor, test_relative_pattern_with_qualified_modifier,
//! configuration_on_package_and_recursive_patterns), target/name.rs (test_name_length_bound, target_name_validation), provider/label.rs
//! (providers_name_validation), configuration/bound_label.rs and hash.rs, app/buck2_fs/src/paths/relative_path.rs (test_verify) and
//! app/buck2_interpreter/src/parse_import.rs. Buck2's tests assert a part of a message; these assert the whole of Buck2's message.
//! The other cases follow Buck2's code at that commit where it has no test, and this module's own decisions (labels.zig, label.zig).

const std = @import("std");
const labels = @import("labels.zig");
const g = labels.label;
const t = std.testing;
const Allocator = std.mem.Allocator;

pub const Op = union(enum) {
    pattern: g.Mode,
    configured: g.Mode,
    load: g.Relative,
};

/// The outcome of `op` on `input`, allocated from `a`: the printed written form (a load: `cell|path`, the cell `-` when relative), or
/// `<class>: <message>` of the refusal, whose input must be `input`.
pub fn outcome(a: Allocator, op: Op, input: []const u8) ![]const u8 {
    var f: labels.Failure = .{};
    const got: anyerror![]const u8 = switch (op) {
        .pattern => |m| if (g.parsePattern(a, input, m, &f)) |w| w.text(a) else |e| e,
        .configured => |m| if (g.parseConfigured(a, input, m, &f)) |w| configuredText(a, w) else |e| e,
        .load => |r| if (g.parseLoad(a, input, r, &f)) |w| std.mem.concat(a, u8, &.{ w.cell orelse "-", "|", w.path }) else |e| e,
    };
    if (got) |s| return s else |e| {
        if (e != error.InvalidLabel) return e;
        try t.expectEqualStrings(input, f.input);
        return std.mem.concat(a, u8, &.{ @tagName(f.class), ": ", f.message });
    }
}

fn configuredText(a: Allocator, w: g.WrittenConfigured) ![]const u8 {
    const target = try w.target.text(a);
    const c = try w.cfg.text(a);
    const exec = if (w.exec) |x| try x.text(a) else "-";
    return std.mem.concat(a, u8, &.{ target, " | ", c, " | ", exec });
}

fn expectOutcome(op: Op, input: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    errdefer std.debug.print("input: {s}\n", .{input});
    try t.expectEqualStrings(want, try outcome(arena.allocator(), op, input));
}

const Case = struct { op: Op, input: []const u8, want: []const u8 };

fn expectAll(cases: []const Case) !void {
    for (cases) |c| try expectOutcome(c.op, c.input, c.want);
}

const abs: Op = .{ .pattern = .absolute };
const build: Op = .{ .pattern = .limited_relative };
const cli: Op = .{ .pattern = .relative };
const query: Op = .{ .pattern = .relative_strict };

const unexpected = "unexpected_format: " ++ g.msg.unexpected_format;
const absolute = "absolute_required: " ++ g.msg.absolute_required;
const trailing = "package_trailing_slash: " ++ g.msg.package_trailing_slash;
const unclosed = "unclosed_providers: " ++ g.msg.unclosed_providers;
const many_modifiers = "modifiers: " ++ g.msg.many_modifiers;
const no_modifiers = "modifiers: " ++ g.msg.modifiers;

/// Buck2's refusal of a buck1 flavor (its `Buck1Flavor` error): the flavors after the first `#`, and the pattern text it was cut from.
fn flavorRefused(comptime flavors: []const u8, comptime full: []const u8) []const u8 {
    return "flavor: buck1 flavor `#" ++ flavors ++ "` on `" ++ full ++ "` is not supported: write a secondary output as a subtarget (`[name]`) and pick the platform with a mode file, `--target-platforms` or `-m`";
}

fn invalidName(comptime name: []const u8) []const u8 {
    return "target_name: Invalid target name `" ++ name ++ "`. Target names are non-empty strings and can only contain alpha numeric characters, and symbols `,`, `.`, `=`, `-`, `/`, `~`, `@`, `!`, `+`, `$`, and `_`. No other characters are allowed.";
}

fn invalidProvider(comptime name: []const u8) []const u8 {
    return "provider_name: Invalid provider name `" ++ name ++ "`. Inner providers names can only contain non-empty alpha numeric characters, and symbols `,`, `=`, `-`, `/`, `+` and `_`. No other characters are allowed.";
}

const pattern_cases = [_]Case{
    // Buck2: parse_absolute_pattern.
    .{ .op = abs, .input = "//package/path:", .want = "//package/path:" },
    .{ .op = abs, .input = "//:", .want = "//:" },
    .{ .op = abs, .input = "cell1//package/path:", .want = "cell1//package/path:" },
    .{ .op = abs, .input = "package/path:", .want = absolute },
    .{ .op = abs, .input = "alias2//package/path:", .want = "alias2//package/path:" },
    .{ .op = abs, .input = "@alias2//package/path:", .want = "alias2//package/path:" },
    .{ .op = abs, .input = "//package/path/...", .want = "//package/path/..." },
    .{ .op = cli, .input = "...", .want = "..." },
    .{ .op = cli, .input = "foo/...", .want = "foo/..." },
    // Buck2: parse_relative_pattern.
    .{ .op = abs, .input = "//package/path:target", .want = "//package/path:target" },
    .{ .op = cli, .input = "foo:target", .want = "foo:target" },
    // Buck2: test_relaxed (on the command line the last part of a path names the target; one trailing `/` is dropped).
    .{ .op = cli, .input = "path", .want = "path:path" },
    .{ .op = build, .input = "path", .want = unexpected },
    .{ .op = cli, .input = "//package/path", .want = "//package/path:path" },
    .{ .op = cli, .input = "path[provider]", .want = "path:path[provider]" },
    .{ .op = cli, .input = "path/subpath[provider]", .want = "path/subpath:subpath[provider]" },
    .{ .op = cli, .input = "path/subpath", .want = "path/subpath:subpath" },
    .{ .op = cli, .input = "//package/path/", .want = "//package/path:path" },
    .{ .op = cli, .input = "//package/path/:target", .want = "//package/path:target" },
    .{ .op = cli, .input = "/:foo", .want = ":foo" },
    .{ .op = cli, .input = "/", .want = "package_is_empty: " ++ g.msg.package_is_empty },
    // A literal of a query (Buck2's parse_not_relaxed with AllowRelative): relative forms, but no name taken from a path and no trailing `/`.
    .{ .op = query, .input = "foo:target", .want = "foo:target" },
    .{ .op = query, .input = "foo/...", .want = "foo/..." },
    .{ .op = query, .input = "...", .want = "..." },
    .{ .op = query, .input = ":target", .want = ":target" },
    .{ .op = query, .input = "//package/path:target", .want = "//package/path:target" },
    .{ .op = query, .input = "path", .want = unexpected },
    .{ .op = query, .input = "//package/path", .want = unexpected },
    .{ .op = query, .input = "foo/bar/:bar", .want = trailing },
    .{ .op = query, .input = "$(exe my macro)", .want = "possible_macro_usage: " ++ g.msg.possible_macro_usage },
    // Buck2: test_parsed_opt_absolute.
    .{ .op = build, .input = "//other:target", .want = "//other:target" },
    .{ .op = build, .input = ":target", .want = ":target" },
    .{ .op = abs, .input = ":target", .want = absolute },
    .{ .op = abs, .input = "cell1//:target", .want = "cell1//:target" },
    .{ .op = build, .input = "foo/bar", .want = unexpected },
    .{ .op = build, .input = "foo/bar:bar", .want = absolute },
    .{ .op = abs, .input = "foo/bar:bar", .want = absolute },
    // Buck2: parse_providers_pattern (a buck1 flavor is refused with Buck2's own text).
    .{ .op = abs, .input = "//package/path:target[java-output]", .want = "//package/path:target[java-output]" },
    .{ .op = abs, .input = "//package/path:target[FDSIcon+FDSInternal.h]", .want = "//package/path:target[FDSIcon+FDSInternal.h]" },
    .{ .op = abs, .input = "//package/path:target#flavor", .want = flavorRefused("flavor", "//package/path:target#flavor") },
    // Buck2: hash_in_text_is_not_a_flavor. Only a target name followed by comma-separated flavors of letters, digits and `-_.` is a flavor;
    // any other `#` stays in the text and the name is refused as invalid.
    .{ .op = abs, .input = "//package/path:target#shared", .want = flavorRefused("shared", "//package/path:target#shared") },
    .{ .op = abs, .input = "//package/path:target#a,b-c.d_e1", .want = flavorRefused("a,b-c.d_e1", "//package/path:target#a,b-c.d_e1") },
    .{ .op = abs, .input = "//package/path:target#not a flavor", .want = invalidName("target#not a flavor") },
    .{ .op = abs, .input = "//package/path:target#", .want = invalidName("target#") },
    .{ .op = abs, .input = "//package/path:target#a,,b", .want = invalidName("target#a,,b") },
    .{ .op = abs, .input = "//package/path:target#a,", .want = invalidName("target#a,") },
    .{ .op = abs, .input = "//package/path:target#a[x]", .want = invalidName("target#a") },
    .{ .op = abs, .input = "//package/path:not a target#flavor", .want = invalidName("not a target#flavor") },
    .{ .op = abs, .input = "//package/path:#flavor", .want = invalidName("#flavor") },
    // The text of the error is the pattern as it was given, with its cell and `?modifier`.
    .{ .op = abs, .input = "cell1//p:t#fl?m", .want = flavorRefused("fl", "cell1//p:t#fl?m") },
    .{ .op = cfg, .input = "//p:t#fl (cfg)", .want = flavorRefused("fl", "//p:t#fl") },
    // Buck2: parse_pattern_failure (bad_alias//package/path: is a resolver case, cells_test.zig).
    .{ .op = abs, .input = "", .want = unexpected },
    .{ .op = abs, .input = "//package/path", .want = unexpected },
    .{ .op = abs, .input = "//package...", .want = unexpected },
    .{ .op = abs, .input = "package", .want = unexpected },
    .{ .op = abs, .input = "//package/path/:target", .want = trailing },
    .{ .op = abs, .input = "//package/path/", .want = unexpected },
    .{ .op = abs, .input = "$(exe my macro)", .want = "possible_macro_usage: " ++ g.msg.possible_macro_usage },
    // Buck2: bad_providers_label.
    .{ .op = abs, .input = "//package/path:target[unclosed", .want = unclosed },
    .{ .op = abs, .input = "//package/path:target[out]wrong", .want = unclosed },
    // Buck2: test_parsed_pattern_display.
    .{ .op = abs, .input = "foo//bar:baz", .want = "foo//bar:baz" },
    .{ .op = abs, .input = "foo//bar:", .want = "foo//bar:" },
    .{ .op = abs, .input = "foo//bar/...", .want = "foo//bar/..." },
    .{ .op = abs, .input = "foo//:", .want = "foo//:" },
    .{ .op = abs, .input = "foo//...", .want = "foo//..." },
    // Buck2: test_relative_pattern_with_parent (no directory above the package is allowed on the command line).
    .{ .op = cli, .input = "../sibling:target", .want = "relative_path: Invalid path `../sibling` for file relative import path. Should be a forward relative path." },
    .{ .op = cli, .input = "../../not_allowed:target", .want = "relative_path: Invalid path `../../not_allowed` for file relative import path. Should be a forward relative path." },
    // Buck2: test_parsed_pattern_with_modifiers_relaxed and test_parsed_pattern_fails_with_modifiers.
    .{ .op = cli, .input = "root//package?/target?modifier", .want = "modifiers: " ++ g.msg.many_modifiers },
    .{ .op = abs, .input = "root//package/path:target?modifier", .want = "modifiers: " ++ g.msg.modifiers },
    .{ .op = cli, .input = "root//package/path:target?modifier", .want = "modifiers: " ++ g.msg.modifiers },
    // One `?modifier` is refused once the rest is checked: a bad path is named first.
    .{ .op = abs, .input = "root//a/../b:target?modifier", .want = "path: " ++ g.msg.not_normalized ++ ": `a/../b`" },
    .{ .op = cli, .input = "root//package/path/...?modifier", .want = "modifiers: " ++ g.msg.modifiers },
};

test "label: every form Buck2's pattern tests show parses and prints as Buck2 prints it, and each refusal has Buck2's message" {
    try expectAll(&pattern_cases);
}

const more_pattern_cases = [_]Case{
    // A sub-target path of several names.
    .{ .op = abs, .input = "//foo:t[a][b]", .want = "//foo:t[a][b]" },
    .{ .op = build, .input = ":t[a][b][c]", .want = ":t[a][b][c]" },
    .{ .op = abs, .input = "//foo:t[a]x", .want = unclosed },
    .{ .op = abs, .input = "//foo:t[a]x[b]", .want = unclosed },
    .{ .op = abs, .input = "//foo:t[a][b", .want = unclosed },
    .{ .op = abs, .input = "//foo:t[]", .want = invalidProvider("") },
    .{ .op = abs, .input = "//foo:t[a][]", .want = invalidProvider("") },
    .{ .op = abs, .input = "//foo:t[x:y]", .want = invalidProvider("x:y") },
    .{ .op = abs, .input = "//foo:t[a b]", .want = invalidProvider("a b") },
    // The sub-targets are read before the name, and the name before the package.
    .{ .op = abs, .input = "//foo/:bad name[x y]", .want = invalidProvider("x y") },
    .{ .op = abs, .input = "//foo/:bad name", .want = invalidName("bad name") },
    .{ .op = abs, .input = "//foo/:", .want = trailing },
    .{ .op = build, .input = "//foo//bar:", .want = "path: " ++ g.msg.empty_component ++ ": `foo//bar`" },
    // The name: the first `:` splits, every other character is checked.
    .{ .op = abs, .input = "//foo:a:b", .want = invalidName("a:b") },
    .{ .op = abs, .input = "//foo:...", .want = "target_name: Target name must not be equal to `...`" },
    .{ .op = abs, .input = "//foo:a,b", .want = "//foo:a,b" },
    .{ .op = abs, .input = "//foo:a$b", .want = "//foo:a$b" },
    .{ .op = abs, .input = "//foo:a_eqsb_b", .want = "target_name: Target name `a_eqsb_b` should not contain pattern: `_eqsb_`" },
    .{ .op = abs, .input = "//foo:a=b", .want = "//foo:a=b" },
    .{ .op = abs, .input = "//foo:.", .want = "//foo:." },
    .{ .op = abs, .input = "//foo:..", .want = "//foo:.." },
    .{ .op = abs, .input = "//foo:a\\b", .want = "//foo:a\\b" },
    // The package path, checked as Buck2 checks a forward relative path, in its order.
    .{ .op = abs, .input = "//foo/../bar:x", .want = "path: " ++ g.msg.not_normalized ++ ": `foo/../bar`" },
    .{ .op = abs, .input = "//./bar:x", .want = "path: " ++ g.msg.not_normalized ++ ": `./bar`" },
    .{ .op = abs, .input = "///foo:x", .want = "path: " ++ g.msg.not_relative ++ ": `/foo`" },
    .{ .op = abs, .input = "//foo\\bar:x", .want = "path: " ++ g.msg.backslash ++ ": `foo\\bar`" },
    .{ .op = abs, .input = "//./a//b:x", .want = "path: " ++ g.msg.not_normalized ++ ": `./a//b`" },
    .{ .op = abs, .input = "//foo//...", .want = "path: " ++ g.msg.empty_component ++ ": `foo/`" },
    .{ .op = abs, .input = "//foo/.../bar:x", .want = "//foo/.../bar:x" },
    // Recursive patterns on the command line keep their path as written.
    .{ .op = cli, .input = "/...", .want = "..." },
    .{ .op = cli, .input = "foo//...", .want = "foo//..." },
    .{ .op = cli, .input = "a/./b/...", .want = "relative_path: Invalid path `a/./b` for file relative import path. Should be a forward relative path." },
    .{ .op = build, .input = "...", .want = absolute },
    .{ .op = build, .input = ":", .want = absolute },
    .{ .op = cli, .input = ":", .want = ":" },
    .{ .op = cli, .input = "foo/:bar", .want = "foo:bar" },
    .{ .op = build, .input = "foo/:bar", .want = trailing },
    // On the command line the last part of a path names the target; `.` and `..` name none.
    .{ .op = cli, .input = "foo/..", .want = "package_is_empty: " ++ g.msg.package_is_empty },
    .{ .op = cli, .input = "./", .want = "package_is_empty: " ++ g.msg.package_is_empty },
    // Empty and `.` parts are passed over to the last part with a name, and the path is checked after.
    .{ .op = cli, .input = "foo/.", .want = "relative_path: Invalid path `foo/.` for file relative import path. Should be a forward relative path." },
    .{ .op = cli, .input = "foo/./bar", .want = "relative_path: Invalid path `foo/./bar` for file relative import path. Should be a forward relative path." },
    .{ .op = cli, .input = "foo/bar/", .want = "foo/bar:bar" },
    .{ .op = cli, .input = "//foo//", .want = "path: " ++ g.msg.empty_component ++ ": `foo/`" },
    .{ .op = cli, .input = "foo/b,r", .want = "foo/b,r:b,r" },
    .{ .op = cli, .input = "foo//", .want = unexpected },
    .{ .op = cli, .input = "a//b//c", .want = "path: " ++ g.msg.empty_component ++ ": `b//c`" },
    // A macro is named only when the text holds all of `$`, ` `, `(` and `)`.
    .{ .op = abs, .input = "$(exe)", .want = unexpected },
    .{ .op = abs, .input = "$ (exe", .want = unexpected },
    .{ .op = abs, .input = "//foo[x", .want = unclosed },
    // `@` is dropped once, before the first `//`.
    .{ .op = abs, .input = "@@x//foo:t", .want = "@x//foo:t" },
    .{ .op = abs, .input = "@//foo:t", .want = "//foo:t" },
    .{ .op = abs, .input = "a//b//c:t", .want = "path: " ++ g.msg.empty_component ++ ": `b//c`" },
    // Without a `:`, a `#` is looked at only when there is a `[`; otherwise it is a character of the last part of the path.
    .{ .op = cli, .input = "foo#bar", .want = invalidName("foo#bar") },
    .{ .op = cli, .input = "data#1.json", .want = invalidName("data#1.json") },
    .{ .op = cli, .input = "foo#bar[x]", .want = invalidName("foo#bar") },
    // Buck2: test_relative_pattern_with_qualified_modifier. The `?modifier` is cut off before the cell alias is split at `//`.
    .{ .op = cli, .input = "path:target?root//modifier:x", .want = no_modifiers },
    .{ .op = cli, .input = ":target?cell1//modifier:x", .want = no_modifiers },
    .{ .op = abs, .input = "a?b//c:d?m", .want = many_modifiers },
};

test "label: sub-target paths, every target name and package path rule, the command line's inferred names, and `@` before a cell" {
    try expectAll(&more_pattern_cases);
}

test "label: Written.text prints the cell as written, `//` for the cell read in, nothing for a relative pattern" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const w: g.Written = .{ .cell = null, .package = "", .kind = .recursive };
    try t.expectEqualStrings("...", try w.text(a));
    const p: g.Written = .{ .cell = "", .package = "a/b", .kind = .{ .target = .{ .name = "n", .sub = &.{ "x", "y" } } } };
    try t.expectEqualStrings("//a/b:n[x][y]", try p.text(a));
}

test "label: a target name of 65535 bytes is accepted, of 65536 refused with its length (Buck2: test_name_length_bound)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: labels.Failure = .{};
    const name = try a.alloc(u8, g.max_target_name + 1);
    @memset(name, 'x');
    try g.checkTargetName(a, name[0..g.max_target_name], "in", &f);
    try t.expectError(error.InvalidLabel, g.checkTargetName(a, name, "in", &f));
    try t.expectEqualStrings("Target name is 65536 bytes long, which exceeds the limit of 65535", f.message);
    try t.expectEqual(labels.Class.target_name, f.class);
    try t.expectEqualStrings("in", f.input);
    const long = try std.mem.concat(a, u8, &.{ "//p:", name[0..g.max_target_name] });
    const w = try g.parsePattern(a, long, .absolute, &f);
    try t.expectEqualStrings(long, try w.text(a));
    const too = try std.mem.concat(a, u8, &.{ "//p:", name });
    try expectEveryFailure(.{ .op = abs, .input = too, .want = "target_name: Target name is 65536 bytes long, which exceeds the limit of 65535" });
}

test "label: target names and sub-target names Buck2's name tests accept and refuse (Buck2: target_name_validation, providers_name_validation)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: labels.Failure = .{};
    try g.checkTargetName(a, "foo", "", &f);
    try g.checkTargetName(a, "foo.-/~@!+_1", "", &f);
    const refused = [_]struct { []const u8, []const u8 }{
        .{ "foo bar", invalidName("foo bar") },
        .{ "foo?bar", invalidName("foo?bar") },
        .{ "foo_eqsb_bar", "target_name: Target name `foo_eqsb_bar` should not contain pattern: `_eqsb_`" },
        .{ "foo(bar)", invalidName("foo(bar)") },
        .{ "foo(", invalidName("foo(") },
        .{ "foo)", invalidName("foo)") },
        .{ "", invalidName("") },
        .{ "t\xc3\xa9", invalidName("t\xc3\xa9") },
        .{ "target[label]", "target_name: found inner providers label when target names are expected. remove `[...]` portion of the target name from `target[label]`" },
        .{ "target[label", invalidName("target[label") },
        .{ "target]x[", invalidName("target]x[") },
    };
    for (refused) |r| {
        try t.expectError(error.InvalidLabel, g.checkTargetName(a, r[0], "", &f));
        try t.expectEqualStrings(r[1], try std.mem.concat(a, u8, &.{ @tagName(f.class), ": ", f.message }));
    }
    try g.checkProviderName(a, "foo", "", &f);
    try g.checkProviderName(a, "foo_-,.=+/1\\", "", &f);
    inline for (.{ "foo bar", "foo@bar", "", "a~b" }) |n| {
        try t.expectError(error.InvalidLabel, g.checkProviderName(a, n, "", &f));
        try t.expectEqualStrings(invalidProvider(n)["provider_name: ".len..], f.message);
    }
}

test "label: splitConfiguration takes one or two trailing ` (...)` groups and nothing else (Buck2: test_split_cfg_with_spaces_in_path)" {
    const none = [_][]const u8{
        "//fbobjc/Xcode Templates/File Templates/foo/...",
        "//path/dir name/sub dir/...",
        "//path/dir (stuff)/foo/...",
        "//path/dir(v2)/foo/...",
        "//path:target(v2)",
        "//path/to:target",
        "(cfg)",
        "x(cfg)",
        "x )",
    };
    for (none) |s| try t.expect(g.splitConfiguration(s) == null);
    const some = [_]struct { []const u8, []const u8, []const u8, ?[]const u8 }{
        .{ "//pkg:target (cfg:platform#abc123)", "//pkg:target", "cfg:platform#abc123", null },
        .{ "//pkg:target (<unbound>)", "//pkg:target", "<unbound>", null },
        .{ "//path/Xcode Templates/foo:target (cfg:platform)", "//path/Xcode Templates/foo:target", "cfg:platform", null },
        .{ "//pkg:target (cfg1) (cfg2)", "//pkg:target", "cfg1", "cfg2" },
        .{ "//path/Xcode Templates/foo:target (cfg) (exec_cfg)", "//path/Xcode Templates/foo:target", "cfg", "exec_cfg" },
        .{ "//pkg:target(a) (b)", "//pkg:target(a)", "b", null },
        .{ "x) (b)", "x)", "b", null },
    };
    for (some) |s| {
        const got = g.splitConfiguration(s[0]).?;
        try t.expectEqualStrings(s[1], got.target);
        try t.expectEqualStrings(s[2], got.cfg);
        if (s[3]) |e| try t.expectEqualStrings(e, got.exec.?) else try t.expect(got.exec == null);
    }
}

const cfg: Op = .{ .configured = .absolute };

fn badCfgLabel(comptime debug: []const u8) []const u8 {
    return "configuration: Invalid characters in configuration label: " ++ debug;
}

fn notOnPackage(comptime input: []const u8) []const u8 {
    return "literal_required: Configuration is not supported on package or recursive pattern `" ++ input ++ "`";
}

const configured_cases = [_]Case{
    // Buck2: test_parse_configured_providers_pattern.
    .{ .op = cfg, .input = "//package/path:target (<unspecified>)", .want = "//package/path:target | <unspecified> | -" },
    .{ .op = cfg, .input = "//package/path:target[P] (<foo>)", .want = "//package/path:target[P] | <foo> | -" },
    .{ .op = cfg, .input = "//package/path:target[P] (<foo>#0123456789abcdef)", .want = "//package/path:target[P] | <foo>#0123456789abcdef | -" },
    // A configured label as Buck2 prints it, with the execution configuration of a toolchain dependency.
    .{ .op = cfg, .input = "root//pkg:name (cfg_for//:testing_exec#39f3b844d3613e4f)", .want = "root//pkg:name | cfg_for//:testing_exec#39f3b844d3613e4f | -" },
    .{ .op = cfg, .input = "root//pkg:tc (cfgA#0123456789abcdef) (cfgB#fedcba9876543210)", .want = "root//pkg:tc | cfgA#0123456789abcdef | cfgB#fedcba9876543210" },
    .{ .op = cfg, .input = "root//pkg:n (<unbound>) (<unbound_exec>)", .want = "root//pkg:n | <unbound> | <unbound_exec>" },
    .{ .op = cfg, .input = "//foo:bar (cfg:x#0123456789ABCDEF)", .want = "//foo:bar | cfg:x#0123456789ABCDEF | -" },
    .{ .op = .{ .configured = .limited_relative }, .input = ":bar (cfg:x)", .want = ":bar | cfg:x | -" },
    // Configuration labels and hashes Buck2 refuses (Buck2: bound_label.rs and hash.rs).
    .{ .op = cfg, .input = "//foo:bar (cfg:x#abc)", .want = "configuration: Configuration hash must be 16 hex digits, got: `abc`" },
    .{ .op = cfg, .input = "//foo:bar (cfg:x#0123456789abcdeg)", .want = "configuration: Configuration hash must be 16 hex digits, got: `0123456789abcdeg`" },
    .{ .op = cfg, .input = "//foo:bar (cfg:x#0123456789abcdef0)", .want = "configuration: Configuration hash must be 16 hex digits, got: `0123456789abcdef0`" },
    .{ .op = cfg, .input = "//foo:bar (#0123456789abcdef)", .want = "configuration: Configuration label is empty" },
    .{ .op = cfg, .input = "//foo:bar ()", .want = "configuration: Configuration label is empty" },
    .{ .op = cfg, .input = "//foo:bar (<unbound>#0123456789abcdef)", .want = "configuration: Configuration label must not be equal to builtin configuration label: <unbound>" },
    .{ .op = cfg, .input = "//foo:bar (a\"b\\c)", .want = "//foo:bar | a\"b\\c | -" },
    .{ .op = cfg, .input = "//foo:bar (a\"b\\c d)", .want = badCfgLabel("\"a\\\"b\\\\c d\"") },
    .{ .op = cfg, .input = "//foo:bar (a\tb\nc\rd\x01e\x1bf\x7f)", .want = badCfgLabel("\"a\\tb\\nc\\rd\\u{1}e\\u{1b}f\\u{7f}\"") },
    .{ .op = cfg, .input = "//foo:bar (a\x00b)", .want = badCfgLabel("\"a\\0b\"") },
    .{ .op = cfg, .input = "//foo:bar (caf\xc3\xa9)", .want = badCfgLabel("\"caf\xc3\xa9\"") },
    .{ .op = cfg, .input = "//foo:bar (a#b#0123456789abcdef)", .want = "configuration: Configuration hash must be 16 hex digits, got: `b#0123456789abcdef`" },
    .{ .op = cfg, .input = "//foo:bar (a) (b c)", .want = badCfgLabel("\"b c\"") },
    // Buck2: test_rejects_parentheses. A `(` inside the group is not after a space, so the text has no configuration group at all.
    .{ .op = cfg, .input = "//foo:bar (foo(bar))", .want = "configuration: " ++ g.msg.no_configuration },
    // A configured label has a configuration, and names one target.
    .{ .op = cfg, .input = "//foo:bar", .want = "configuration: " ++ g.msg.no_configuration },
    // Buck2: configuration_on_package_and_recursive_patterns. The refusal quotes the whole text, and comes before the configuration, the
    // path and whether a relative form is accepted are looked at.
    .{ .op = cfg, .input = "//foo: (cfg)", .want = notOnPackage("//foo: (cfg)") },
    .{ .op = cfg, .input = "//foo/... (cfg)", .want = notOnPackage("//foo/... (cfg)") },
    .{ .op = cfg, .input = "//... (cfg)", .want = notOnPackage("//... (cfg)") },
    .{ .op = cfg, .input = "//foo: (cfg) (exec)", .want = notOnPackage("//foo: (cfg) (exec)") },
    .{ .op = cfg, .input = "//a/../b: (cfg)", .want = notOnPackage("//a/../b: (cfg)") },
    .{ .op = cfg, .input = "foo: (cfg)", .want = notOnPackage("foo: (cfg)") },
    .{ .op = cfg, .input = "//foo: (bad cfg)", .want = notOnPackage("//foo: (bad cfg)") },
    // A bad target is refused before the configuration is read, and a configuration before whether a relative form is accepted.
    .{ .op = cfg, .input = "//foo:bad name (bad cfg)", .want = invalidName("bad name") },
    .{ .op = cfg, .input = "foo:bar?m (cfg//:x)", .want = "modifiers: Modifiers incompatible with explicit configuration" },
    .{ .op = cfg, .input = "//foo (cfg)", .want = unexpected },
    // An ambiguous pattern is refused only after the configuration is read: Buck2 resolves it in the parse that follows the lex.
    .{ .op = cfg, .input = "//foo (a b)", .want = badCfgLabel("\"a b\"") },
    .{ .op = cfg, .input = "//foo?m (cfg//:x)", .want = "modifiers: Modifiers incompatible with explicit configuration" },
    .{ .op = cfg, .input = "//foo:bar (cfg) (a) (b)", .want = invalidName("bar (cfg)") },
    // A `?modifier` with a platform configuration, then with a built-in one, which is refused as on a pattern; a bad path comes first.
    .{ .op = cfg, .input = "//foo:bar?m (cfg//:x)", .want = "modifiers: Modifiers incompatible with explicit configuration" },
    .{ .op = cfg, .input = "//foo:bar?m (<unspecified>)", .want = "modifiers: " ++ g.msg.modifiers },
    .{ .op = cfg, .input = "//a/../b:bar?m (<unspecified>)", .want = "path: " ++ g.msg.not_normalized ++ ": `a/../b`" },
};

test "label: configured labels with a platform and its hash, a built-in configuration, an execution configuration, and Buck2's refusals" {
    try expectAll(&configured_cases);
}

test "label: a configuration label of 1000 bytes is accepted and of 1001 bytes refused, quoted as Rust quotes a string" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const long = try a.alloc(u8, g.max_configuration_label + 1);
    @memset(long, 'c');
    const ok = try std.mem.concat(a, u8, &.{ "//p:n (", long[0..g.max_configuration_label], ")" });
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ "//p:n | ", long[0..g.max_configuration_label], " | -" }), try outcome(a, cfg, ok));
    const too = try std.mem.concat(a, u8, &.{ "//p:n (", long, ")" });
    const want = try std.mem.concat(a, u8, &.{ "configuration: Configuration label is too long: \"", long, "\"" });
    try t.expectEqualStrings(want, try outcome(a, cfg, too));
    try expectEveryFailure(.{ .op = cfg, .input = too, .want = want });
}

const load_allow: Op = .{ .load = .allow };
const load_deny: Op = .{ .load = .disallow };

fn importSpec(comptime tail: []const u8) []const u8 {
    return "load_string: " ++ g.msg.import_format ++ tail;
}

const load_cases = [_]Case{
    // Buck2: parse_import.rs.
    .{ .op = load_allow, .input = "//package/path:import.bzl", .want = "|package/path/import.bzl" },
    .{ .op = load_allow, .input = "@cell1//package/path:import.bzl", .want = "cell1|package/path/import.bzl" },
    .{ .op = load_allow, .input = ":import.bzl", .want = "-|import.bzl" },
    .{ .op = load_allow, .input = "//package/path/import.bzl", .want = "|package/path/import.bzl" },
    .{ .op = load_allow, .input = "//package/path:", .want = importSpec(", but got an empty filename. Got `//package/path:`") },
    .{ .op = load_allow, .input = "bad_alias//package/path:x.bzl", .want = importSpec(". Got `bad_alias//package/path:x.bzl`") },
    .{ .op = load_allow, .input = "bar.bzl", .want = "-|bar.bzl" },
    .{ .op = load_allow, .input = "foo/bar.bzl", .want = "-|foo/bar.bzl" },
    .{ .op = load_deny, .input = ":bar.bzl", .want = "load_string: Unexpected relative import spec. Got `:bar.bzl`" },
    // The other forms and refusals of Buck2's `parse_import`.
    .{ .op = load_allow, .input = "@//:defs.bzl", .want = "|defs.bzl" },
    .{ .op = load_allow, .input = "//:defs.bzl", .want = "|defs.bzl" },
    .{ .op = load_allow, .input = "@prelude//:native.bzl", .want = "prelude|native.bzl" },
    .{ .op = load_allow, .input = "@cell1//dir/file.bzl", .want = "cell1|dir/file.bzl" },
    .{ .op = load_deny, .input = "bar.bzl", .want = "load_string: Unexpected relative import spec. Got `bar.bzl`" },
    .{ .op = load_allow, .input = "../defs.bzl", .want = "relative_path: Invalid path `../defs.bzl` for file relative import path. Should be a forward relative path." },
    .{ .op = load_allow, .input = "cell1//foo/bar.bzl", .want = "relative_path: Invalid path `cell1//foo/bar.bzl` for file relative import path. Should be a forward relative path." },
    .{ .op = load_allow, .input = "//pkg:a/b.bzl", .want = importSpec(", but got a path. Got `//pkg:a/b.bzl`") },
    .{ .op = load_allow, .input = "//pkg:a\\b.bzl", .want = importSpec(", but got a path. Got `//pkg:a\\b.bzl`") },
    .{ .op = load_allow, .input = "//pkg:.", .want = importSpec(", but got a path. Got `//pkg:.`") },
    .{ .op = load_allow, .input = "//pkg:..", .want = importSpec(", but got a path. Got `//pkg:..`") },
    .{ .op = load_allow, .input = "//pkg:a:b.bzl", .want = "|pkg/a:b.bzl" },
    .{ .op = load_allow, .input = "//pkg/:x.bzl", .want = "path: " ++ g.msg.empty_component ++ ": `pkg/`" },
    .{ .op = load_allow, .input = "//pkg/../x.bzl", .want = "path: " ++ g.msg.not_normalized ++ ": `pkg/../x.bzl`" },
    .{ .op = load_allow, .input = "pkg:x.bzl", .want = importSpec(". Got `pkg:x.bzl`") },
};

test "label: load strings of every form Buck2's parse_import accepts, and each of its refusals with its message" {
    try expectAll(&load_cases);
}

test "label: pathFault refuses as Buck2's verify_relative_path does, in its order (Buck2: test_verify)" {
    try t.expect(g.pathFault("foo/bar") == null);
    try t.expect(g.pathFault("") == null);
    try t.expect(g.pathFault("a/.../b") == null);
    try t.expectEqualStrings(g.msg.not_normalized, g.pathFault("../baz").?);
    try t.expectEqualStrings(g.msg.not_normalized, g.pathFault("foo/./bar").?);
    try t.expectEqualStrings(g.msg.backslash, g.pathFault("a\\b").?);
    try t.expectEqualStrings(g.msg.not_relative, g.pathFault("/a/b").?);
    try t.expectEqualStrings(g.msg.empty_component, g.pathFault("a/b/").?);
    try t.expectEqualStrings(g.msg.empty_component, g.pathFault("a//b").?);
    try t.expectEqualStrings(g.msg.not_relative, g.pathFault("/a\\b").?);
    try t.expectEqualStrings(g.msg.backslash, g.pathFault("a//\\b").?);
}

pub const all_cases = pattern_cases ++ more_pattern_cases ++ configured_cases ++ load_cases;

/// Runs `c` with each allocation failing in turn: each run gives error.OutOfMemory, until one with no failure gives `c.want`.
fn expectEveryFailure(c: Case) !void {
    errdefer std.debug.print("input: {s}\n", .{c.input});
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = i });
        const got = outcome(failing.allocator(), c.op, c.input) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expectEqualStrings(c.want, got);
        break;
    }
}

test "label: each allocation failing in turn gives error.OutOfMemory, and then the same outcome as with no failure" {
    for (all_cases) |c| try expectEveryFailure(c);
}
