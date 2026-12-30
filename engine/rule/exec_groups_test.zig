//! The execution groups a rule declares (`rule(exec_groups = ...)`, spec.zig): the shape of the argument, each of Buck2's checks of the
//! groups against the rule's attributes with its text and in its order, a rule with groups that loads, and the refusal of an `attrs.arg`
//! with no group that holds a tool in a target of such a rule.

const std = @import("std");
const kit = @import("kit_test.zig");
const t = std.testing;

const load_r = "load(\"//rules:r.bzl\", \"r\")\n";

fn refused(bzl: []const u8, message: []const u8) !void {
    const fs = [2][2][]const u8{ .{ "rules/r.bzl", bzl }, .{ "pkg/RULES", load_r } };
    try kit.expectRefused(&fs, .{}, message);
}

/// The rule `r` is made by `bzl`, which starts with the two groups `Link` and `Cc`.
fn refusedGroups(body: []const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const bzl = try std.mem.concat(arena.allocator(), u8, &.{ "Link = exec_group()\nCc = exec_group()\n", body, "\n" });
    try refused(bzl, message);
}

/// The package loads: its rule has groups and its targets are made.
fn loads(build: []const u8, bzl: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = [2][2][]const u8{ .{ "rules/r.bzl", bzl }, .{ "pkg/RULES", build } };
    const got = try kit.evaluate(arena.allocator(), &fs, .{});
    if (std.mem.startsWith(u8, got, "error: ")) {
        std.debug.print("the package was refused: {s}\n", .{got});
        return error.TestUnexpectedResult;
    }
    try kit.sweep(&fs, .{}, got);
}

const dep_msg = "Attribute `d` contains an `attrs.exec_dep()` without `exec_group`. A rule that declares named execution groups must give every exec dep and toolchain dep an execution group: add `exec_group = DefaultExecGroup` (and list `DefaultExecGroup` in `exec_groups`) or a named execution group";

test "exec_groups: a value that is not a list or tuple of groups is refused as the parameter" {
    const want = "Type of parameter `exec_groups` doesn't match, expected `list[ExecGroup] | tuple[ExecGroup, ...]`, actual ";
    try refused("r = rule(impl = len, attrs = {}, exec_groups = 1)\n", want ++ "`int (repr: 1)`");
    try refused("r = rule(impl = len, attrs = {}, exec_groups = [1])\n", want ++ "`list (repr: [1])`");
    try refused("r = rule(impl = len, attrs = {}, exec_groups = {})\n", want ++ "`dict (repr: {})`");
    try refused("r = rule(impl = len, attrs = {}, exec_groups = (\"g\",))\n", want ++ "`tuple (repr: (\"g\",))`");
}

test "exec_groups: a group no global names, and one assigned to DefaultExecGroup, are refused" {
    try refused("r = rule(impl = len, attrs = {}, exec_groups = [exec_group()])\n", "Execution group has not yet been assigned to a global");
    try refused("DefaultExecGroup = exec_group()\nr = rule(impl = len, attrs = {}, exec_groups = [DefaultExecGroup])\n", "`DefaultExecGroup` names the built-in default execution group and cannot be assigned an `exec_group()`");
}

test "exec_groups: toolchain rules and configuration rules declare none, and the attributes of a toolchain rule use none" {
    const toolchain = "Toolchain rules cannot use execution groups; their exec deps belong to the execution group of the rule depending on the toolchain";
    const configuration = "Configuration rules cannot use execution groups; their targets are configured without an execution platform";
    try refusedGroups("r = rule(impl = len, attrs = {}, is_toolchain_rule = True, exec_groups = [Link])", toolchain);
    try refusedGroups("r = rule(impl = len, attrs = {}, is_configuration_rule = True, exec_groups = [DefaultExecGroup])", configuration);
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.exec_dep(exec_group = Link)}, is_toolchain_rule = True)", toolchain);
    try refusedGroups("r = rule(impl = len, attrs = {\"c\": attrs.exec_compatible_with(exec_group = DefaultExecGroup, default = [])}, is_toolchain_rule = True)", toolchain);
    // The default group is the only group of a toolchain rule.
    try loads(load_r, "r = rule(impl = len, attrs = {\"d\": attrs.exec_dep(), \"c\": attrs.exec_compatible_with(exec_group = DefaultExecGroup, default = [])}, is_toolchain_rule = True)\n");
    try loads(load_r, "r = rule(impl = len, attrs = {}, is_configuration_rule = True)\n");
}

test "exec_groups: a group listed twice is refused, the default group by its name" {
    try refusedGroups("r = rule(impl = len, attrs = {}, exec_groups = [Link, Cc, Link])", "Execution groups of a rule must have distinct names; `Link` is listed more than once");
    try refusedGroups("r = rule(impl = len, attrs = {}, exec_groups = [DefaultExecGroup, Link, DefaultExecGroup])", "Execution groups of a rule must have distinct names; `DefaultExecGroup` is listed more than once");
}

test "exec_groups: two groups of one name defined in two files are refused with the files" {
    const fs = [3][2][]const u8{
        .{ "rules/s.bzl", "Link = exec_group()\n" },
        .{ "rules/r.bzl", "load(\"//rules:s.bzl\", S = \"Link\")\nLink = exec_group()\nr = rule(impl = len, attrs = {}, exec_groups = [S, Link])\n" },
        .{ "pkg/RULES", load_r },
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.evaluate(arena.allocator(), &fs, .{});
    try t.expect(std.mem.startsWith(u8, got, "error: Execution groups of a rule must have distinct names; `Link` is listed more than once (defined in `"));
    try t.expect(std.mem.indexOf(u8, got, "s.bzl` and in `") != null);
    try t.expect(std.mem.endsWith(u8, got, "r.bzl`)"));
    try kit.sweep(&fs, .{}, got);
}

test "exec_groups: an attribute in a group the rule does not declare is refused with the groups it declares" {
    const base = "Attribute `d` uses execution group `Cc`, which the rule does not declare. Declared execution groups: [";
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.exec_dep(exec_group = Cc)}, exec_groups = [Link, DefaultExecGroup])", base ++ "`Link`]");
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.toolchain_dep(exec_group = Cc)})", base ++ "]");
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.arg(exec_group = Cc)}, exec_groups = [Link])", base ++ "`Link`]");
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.list(attrs.exec_dep(exec_group = Cc))}, exec_groups = [Link])", base ++ "`Link`]");
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.exec_compatible_with(exec_group = Cc, default = [])}, exec_groups = [Link])", base ++ "`Link`]");
}

test "exec_groups: the attribute that is first by name is the one named, and a same-named group of another file is told apart" {
    try refusedGroups("r = rule(impl = len, attrs = {\"z\": attrs.exec_dep(exec_group = Cc), \"b\": attrs.exec_dep(exec_group = Cc)}, exec_groups = [Link])", "Attribute `b` uses execution group `Cc`, which the rule does not declare. Declared execution groups: [`Link`]");
    const fs = [3][2][]const u8{
        .{ "rules/s.bzl", "Link = exec_group()\n" },
        .{ "rules/r.bzl", "load(\"//rules:s.bzl\", S = \"Link\")\nLink = exec_group()\nr = rule(impl = len, attrs = {\"d\": attrs.exec_dep(exec_group = S)}, exec_groups = [Link])\n" },
        .{ "pkg/RULES", load_r },
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.evaluate(arena.allocator(), &fs, .{});
    try t.expect(std.mem.startsWith(u8, got, "error: Attribute `d` uses execution group `Link`, which the rule does not declare. Declared execution groups: [`Link`]. The declared `Link` is defined in `"));
    try t.expect(std.mem.indexOf(u8, got, "`, this one in `") != null);
    try kit.sweep(&fs, .{}, got);
}

test "exec_groups: a group has one attrs.exec_compatible_with" {
    try refusedGroups("r = rule(impl = len, attrs = {\"x\": attrs.exec_compatible_with(exec_group = Link, default = []), \"y\": attrs.exec_compatible_with(exec_group = Link, default = [])}, exec_groups = [Link])", "Execution group `Link` has more than one `attrs.exec_compatible_with()` attribute: `x` and `y`");
    try refusedGroups("r = rule(impl = len, attrs = {\"y\": attrs.exec_compatible_with(exec_group = DefaultExecGroup, default = []), \"x\": attrs.exec_compatible_with(exec_group = DefaultExecGroup, default = [])})", "Execution group `DefaultExecGroup` has more than one `attrs.exec_compatible_with()` attribute: `y` and `x`");
    try loads(load_r, "Link = exec_group()\nr = rule(impl = len, attrs = {\"x\": attrs.exec_compatible_with(exec_group = Link, default = []), \"y\": attrs.exec_compatible_with(exec_group = DefaultExecGroup, default = [])}, exec_groups = [Link, DefaultExecGroup])\n");
}

test "exec_groups: in a rule with named groups, an exec dep or toolchain dep with no group is refused, an arg's tool in a default too" {
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.exec_dep()}, exec_groups = [Link])", dep_msg);
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.toolchain_dep(exec_group = None)}, exec_groups = [Link])", "Attribute `d` contains an `attrs.toolchain_dep()` without `exec_group`. A rule that declares named execution groups must give every exec dep and toolchain dep an execution group: add `exec_group = DefaultExecGroup` (and list `DefaultExecGroup` in `exec_groups`) or a named execution group");
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.list(attrs.exec_dep())}, exec_groups = [Link])", dep_msg);
    const arg = "The default of attribute `a` contains `$(exe root//tools:t)`, a tool, in an `attrs.arg()` without `exec_group`. In a rule that declares named execution groups, an `attrs.arg()` that refers to tools must name its execution group: give it `exec_group = DefaultExecGroup` (and list `DefaultExecGroup` in `exec_groups`) or a named execution group";
    try refusedGroups("r = rule(impl = len, attrs = {\"a\": attrs.arg(default = \"$(exe //tools:t)\")}, exec_groups = [Link])", arg);
    try refusedGroups("r = rule(impl = len, attrs = {\"a\": attrs.list(attrs.arg(), default = [\"$(exe //tools:t)\"])}, exec_groups = [Link])", arg);
}

test "exec_groups: a rule that declares named groups loads with grouped deps and args, and a rule with none keeps the default group of everything" {
    try loads(load_r,
        \\Link = exec_group()
        \\r = rule(impl = len, attrs = {
        \\  "d": attrs.exec_dep(exec_group = Link, default = "//tools:t"),
        \\  "e": attrs.exec_dep(exec_group = DefaultExecGroup, default = "//tools:t"),
        \\  "t": attrs.toolchain_dep(exec_group = Link, default = "//tools:t"),
        \\  "a": attrs.arg(default = "-x $(location //tools:t)"),
        \\  "g": attrs.arg(exec_group = Link, default = "$(exe //tools:t)"),
        \\  "p": attrs.arg(exec_group = DefaultExecGroup, default = "$(exe //tools:t)"),
        \\  "c": attrs.exec_compatible_with(exec_group = Link, default = []),
        \\}, exec_groups = [Link, DefaultExecGroup])
        \\
    );
    try loads(load_r, "r = rule(impl = len, attrs = {\"d\": attrs.exec_dep(), \"a\": attrs.arg(default = \"$(exe //tools:t)\"), \"c\": attrs.exec_compatible_with(exec_group = DefaultExecGroup, default = [])})\n");
    try loads(load_r, "Link = exec_group()\nr = rule(impl = len, attrs = {}, exec_groups = (Link,))\n");
    try loads(load_r, "r = rule(impl = len, attrs = {}, exec_groups = [])\n");
}

test "exec_groups: the default group a rule with named groups uses is declared, whichever attribute uses it" {
    const named = "Add `DefaultExecGroup` to `exec_groups`";
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.exec_dep(exec_group = DefaultExecGroup)}, exec_groups = [Link])", "Attribute `d` uses the default execution group, which the rule does not declare. " ++ named ++ ", or put the dependency in a named execution group");
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.toolchain_dep(exec_group = DefaultExecGroup)}, exec_groups = [Link])", "Attribute `d` uses the default execution group, which the rule does not declare. " ++ named ++ ", or put the dependency in a named execution group");
    try refusedGroups("r = rule(impl = len, attrs = {\"a\": attrs.arg(exec_group = DefaultExecGroup)}, exec_groups = [Link])", "Attribute `a` uses the default execution group, which the rule does not declare. " ++ named ++ ", or put the dependency in a named execution group");
    try refusedGroups("r = rule(impl = len, attrs = {\"c\": attrs.exec_compatible_with(exec_group = DefaultExecGroup, default = [])}, exec_groups = [Link])", "Attribute `c` constrains the default execution group, which the rule does not declare. " ++ named ++ ", or constrain a named execution group");
    try refusedGroups("P = plugins.kind()\nr = rule(impl = len, attrs = {}, uses_plugins = [P], exec_groups = [Link])", "The rule uses plugins, which are dependencies in the default execution group, but does not declare it. " ++ named);
    try loads(load_r, "Link = exec_group()\nP = plugins.kind()\nr = rule(impl = len, attrs = {}, uses_plugins = [P], exec_groups = [Link, DefaultExecGroup])\n");
    try loads(load_r, "P = plugins.kind()\nr = rule(impl = len, attrs = {}, uses_plugins = [P])\n");
}

test "exec_groups: the checks run in Buck2's order" {
    // Undeclared group before an ungrouped exec dep, before the default group's declaration.
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.exec_dep(), \"e\": attrs.exec_dep(exec_group = Cc)}, exec_groups = [Link])", "Attribute `e` uses execution group `Cc`, which the rule does not declare. Declared execution groups: [`Link`]");
    // More than one exec_compatible_with before an ungrouped exec dep.
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.exec_dep(), \"x\": attrs.exec_compatible_with(exec_group = Link, default = []), \"y\": attrs.exec_compatible_with(exec_group = Link, default = [])}, exec_groups = [Link])", "Execution group `Link` has more than one `attrs.exec_compatible_with()` attribute: `x` and `y`");
    // An ungrouped exec dep before the default group's declaration.
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.exec_dep(), \"e\": attrs.exec_dep(exec_group = DefaultExecGroup)}, exec_groups = [Link])", dep_msg);
    // The groups' own checks, before the attributes'.
    try refusedGroups("r = rule(impl = len, attrs = {\"d\": attrs.exec_dep(exec_group = Cc)}, exec_groups = [Link, Link])", "Execution groups of a rule must have distinct names; `Link` is listed more than once");
}

test "exec_groups: anon_rule checks its attributes' groups, and declares none" {
    try refusedGroups("r = anon_rule(impl = len, attrs = {\"d\": attrs.exec_dep(exec_group = Cc)}, artifact_promise_mappings = {})", "Attribute `d` uses execution group `Cc`, which the rule does not declare. Declared execution groups: []");
    try refusedGroups("r = anon_rule(impl = len, attrs = {\"a\": attrs.arg(exec_group = DefaultExecGroup)}, artifact_promise_mappings = {})", "Attribute `a` uses the default execution group, which the rule does not declare. Add `DefaultExecGroup` to `exec_groups`, or put the dependency in a named execution group");
}

test "exec_groups: a target of a rule with named groups refuses a tool in an attrs.arg that names no group, in each branch of a select" {
    const bzl =
        \\Link = exec_group()
        \\r = rule(impl = len, attrs = {
        \\  "d": attrs.exec_dep(exec_group = Link, default = "//tools:t"),
        \\  "a": attrs.arg(default = ""),
        \\  "g": attrs.arg(exec_group = Link, default = ""),
        \\}, exec_groups = [Link])
        \\
    ;
    const fs = struct {
        fn of(b: []const u8, build: []const u8) [2][2][]const u8 {
            return .{ .{ "rules/r.bzl", b }, .{ "pkg/RULES", build } };
        }
    };
    const refusal = "Target `root//pkg:x`: attribute `a` contains `$(exe root//pkg:t)`, a tool, in an `attrs.arg()` without `exec_group`. The rule declares named execution groups, so an `attrs.arg()` that refers to tools must name its execution group; this is fixed in the rule, by giving that `attrs.arg()` an `exec_group`, not in the BUCK file";
    const direct = fs.of(bzl, load_r ++ "r(name = \"x\", a = \"$(exe :t)\")\n");
    try kit.expectRefused(&direct, .{}, refusal);
    const chosen = fs.of(bzl, load_r ++ "r(name = \"x\", a = select({\"DEFAULT\": \"-c\", \"//c:a\": \"$(exe :t)\"}))\n");
    try kit.expectRefused(&chosen, .{}, refusal);
    // A tool in an arg that names its group, or no tool, is accepted.
    try loads(load_r ++ "r(name = \"x\", a = \"-c $(location :t)\", g = \"$(exe :t)\")\n", bzl);
}
