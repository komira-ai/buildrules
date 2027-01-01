//! The `[config]` keys declared from reads (keys.zig): the type each default gives, the value `.buckconfig` sets, and each read that
//! declares nothing, with the reason.
const std = @import("std");
const keys = @import("keys.zig");
const scan = @import("scan.zig");
const bc = @import("buckconfig.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// keys.declare, run through the allocation sweep (kit_test.zig).
fn declare(a: std.mem.Allocator, reads: []const scan.Read, cfg: bc.Config, root: ?[]const u8) !keys.Keys {
    return kit.sweep(a, keys.declare, .{ reads, cfg, root });
}

fn read(file: []const u8, line: u32, section: ?[]const u8, key: ?[]const u8, default: scan.Default) scan.Read {
    return .{ .file = file, .line = line, .func = "read_config", .section = section, .key = key, .default = default, .cell = "root" };
}

fn config(a: std.mem.Allocator, src: []const u8) !bc.Config {
    return (try bc.parse(a, src)).config;
}

/// `NAME: WHY` for each declared key, then `WHAT: WHY` for each undeclared read, a line each.
fn listing(a: std.mem.Allocator, k: keys.Keys) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (k.declared) |d| try out.print(a, "{s}: {s}\n", .{ d.name, d.why });
    for (k.undeclared) |u| try out.print(a, "- {s}: {s}\n", .{ u.what, u.why });
    return out.items;
}

test "keys: a literal default gives the key its type and value, each listed with the read it came from; keys sorted by name (defect: typed silently)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const k = try declare(a, &.{
        read("a.bzl", 3, "s", "str", .{ .string = "table" }),
        read("a.bzl", 4, "s", "num", .{ .int = -8 }),
        read("a.bzl", 5, "s", "flag", .{ .bool = false }),
        read("a.bzl", 6, "s", "flags", .{ .list = &.{ "-a", "-b" } }),
        read("a.bzl", 7, "s", "empty", .{ .list = &.{} }),
    }, try config(a, ""), "root");
    try t.expectEqualStrings(
        \\empty: list [], typed from its default: read_config("s", "empty") at a.bzl:7
        \\flag: bool false, typed from its default: read_config("s", "flag") at a.bzl:5
        \\flags: list ["-a", "-b"], typed from its default: read_config("s", "flags") at a.bzl:6
        \\num: int -8, typed from its default: read_config("s", "num") at a.bzl:4
        \\str: string "table", typed from its default: read_config("s", "str") at a.bzl:3
        \\
    , try listing(a, k));
    try t.expectEqualStrings("Read as [s] str at a.bzl:3; typed by buildrules convert-config (string \"table\", typed from its default: read_config(\"s\", \"str\") at a.bzl:3). Say here what the key does.", k.declared[4].doc);
    try t.expect(k.declares("s", "str"));
    try t.expect(!k.declares("other", "str"));
    try t.expect(!k.declares("s", "nope"));
}

test "keys: with no default or None, a read under int() is declared int 0 and any other string \"\", each saying why (defect: None typed silently)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var under_int = read("b.bzl", 2, "s", "jobs", .absent);
    under_int.int_use = true;
    const k = try declare(a, &.{ under_int, read("b.bzl", 9, "s", "name", .none), read("b.bzl", 12, "s", "name", .absent) }, try config(a, ""), "root");
    try t.expectEqualStrings(
        \\jobs: int 0, typed from no default, read as int(...): read_config("s", "jobs") at b.bzl:2
        \\name: string "", typed from no default (Buck2 gives None when nothing sets the key, and RULES.toml has no None): read_config("s", "name") at b.bzl:9 (and 1 more reads)
        \\
    , try listing(a, k));
}

test "keys: a value .buckconfig sets is the default, read as the type; one that is not of the type, holds $( or is set for a list is not declared" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const cfg = try config(a,
        \\[s]
        \\  str = set
        \\  num = 12
        \\  yes = TRUE
        \\  no = false
        \\  badnum = twelve
        \\  badbool = maybe
        \\  list = a,b
        \\  dollar = $(config s.str)
        \\
    );
    const k = try declare(a, &.{
        read("c.bzl", 1, "s", "str", .{ .string = "" }),
        read("c.bzl", 2, "s", "num", .{ .int = 0 }),
        read("c.bzl", 3, "s", "yes", .{ .bool = false }),
        read("c.bzl", 4, "s", "no", .{ .bool = true }),
        read("c.bzl", 5, "s", "badnum", .{ .int = 0 }),
        read("c.bzl", 6, "s", "badbool", .{ .bool = false }),
        read("c.bzl", 7, "s", "list", .{ .list = &.{} }),
        read("c.bzl", 8, "s", "dollar", .{ .string = "" }),
    }, cfg, "root");
    try t.expectEqualStrings(
        \\no: bool false, the value .buckconfig sets at line 5, typed from its default: read_config("s", "no") at c.bzl:4
        \\num: int 12, the value .buckconfig sets at line 3, typed from its default: read_config("s", "num") at c.bzl:2
        \\str: string "set", the value .buckconfig sets at line 2, typed from its default: read_config("s", "str") at c.bzl:1
        \\yes: bool true, the value .buckconfig sets at line 4, typed from its default: read_config("s", "yes") at c.bzl:3
        \\- key `badbool`, read at c.bzl:6: the value set in .buckconfig is not true or false, and its reads give the key the type bool
        \\- key `badnum`, read at c.bzl:5: the value set in .buckconfig is not an int, the type its reads give the key
        \\- key `dollar`, read at c.bzl:8: the value set in .buckconfig holds a $(...), which convert-config does not expand
        \\- key `list`, read at c.bzl:7: its reads give the key the type list, and Buck2 answers them the text set in .buckconfig, not a list
        \\
    , try listing(a, k));
}

test "keys: a read of [buildrules_re] or [buck2_re_client], one whose section or key is no literal, and one whose key is no name declare nothing (defect: a worker property declared as a key)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var root = read("d.bzl", 4, "buildrules_re", "linux_x86_64_properties", .{ .string = "" });
    root.func = "read_root_config";
    const k = try declare(a, &.{
        read("d.bzl", 1, null, "k", .{ .string = "" }),
        read("d.bzl", 2, "s", null, .{ .string = "" }),
        read("d.bzl", 3, "buck2_re_client", "override_use_case", .absent),
        root,
        read("d.bzl", 5, "s", "has.dot", .{ .string = "" }),
        read("d.bzl", 6, "s", "", .{ .string = "" }),
    }, try config(a, "[buildrules_re]\n  linux_x86_64_properties = OSFamily=Linux\n"), "root");
    try t.expectEqualStrings(
        \\- read_config(...) at d.bzl:1: its section or key is not a string literal, so no key can be declared from it: declare the key in [config] by hand if the build reads it
        \\- read_config(...) at d.bzl:2: its section or key is not a string literal, so no key can be declared from it: declare the key in [config] by hand if the build reads it
        \\- read_config("buck2_re_client", "override_use_case") at d.bzl:3: it says where a build runs (worker properties, endpoints): the client that runs a build chooses that, so it is never copied into RULES.toml
        \\- read_root_config("buildrules_re", "linux_x86_64_properties") at d.bzl:4: it says where a build runs (worker properties, endpoints): the client that runs a build chooses that, so it is never copied into RULES.toml
        \\- read_config("s", "has.dot") at d.bzl:5: a key of RULES.toml is a name: letters, digits, `_` and `-`
        \\- read_config("s", "") at d.bzl:6: a key of RULES.toml is a name: letters, digits, `_` and `-`
        \\
    , try listing(a, k));
    try t.expect(!std.mem.containsAtLeast(u8, try listing(a, k), 1, "OSFamily"));
}

test "keys: a key read from two sections, with two values, or with a default that is no literal is not declared, each naming the reads (defect: the first read wins)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const k = try declare(a, &.{
        read("e.bzl", 1, "one", "split", .{ .string = "" }),
        read("e.bzl", 2, "two", "split", .{ .string = "" }),
        read("e.bzl", 3, "s", "values", .{ .string = "a" }),
        read("e.bzl", 4, "s", "values", .{ .string = "b" }),
        read("e.bzl", 5, "s", "types", .{ .string = "1" }),
        read("e.bzl", 6, "s", "types", .{ .int = 1 }),
        read("e.bzl", 7, "s", "opaque", .other),
        read("e.bzl", 8, "s", "later", .{ .string = "" }),
        read("e.bzl", 9, "s", "later", .other),
        read("e.bzl", 10, "s", "lists", .{ .list = &.{"a"} }),
        read("e.bzl", 11, "s", "lists", .{ .list = &.{"b"} }),
        read("e.bzl", 12, "s", "longer", .{ .list = &.{"a"} }),
        read("e.bzl", 13, "s", "longer", .{ .list = &.{ "a", "b" } }),
        read("e.bzl", 14, "s", "bools", .{ .bool = true }),
        read("e.bzl", 15, "s", "bools", .{ .bool = false }),
        read("e.bzl", 16, "s", "ints", .{ .int = 1 }),
        read("e.bzl", 17, "s", "ints", .{ .int = 2 }),
        read("e.bzl", 18, "s", "same", .{ .list = &.{ "x", "y" } }),
        read("e.bzl", 19, "s", "same", .{ .list = &.{ "x", "y" } }),
        read("e.bzl", 20, "s", "same", .{ .list = &.{ "x", "y" } }),
        read("e.bzl", 21, "s", "twice_bool", .{ .bool = true }),
        read("e.bzl", 22, "s", "twice_bool", .{ .bool = true }),
        read("e.bzl", 23, "s", "twice_int", .{ .int = 3 }),
        read("e.bzl", 24, "s", "twice_int", .{ .int = 3 }),
    }, try config(a, ""), "root");
    try t.expectEqualStrings(
        \\same: list ["x", "y"], typed from its default: read_config("s", "same") at e.bzl:18 (and 2 more reads)
        \\twice_bool: bool true, typed from its default: read_config("s", "twice_bool") at e.bzl:21 (and 1 more reads)
        \\twice_int: int 3, typed from its default: read_config("s", "twice_int") at e.bzl:23 (and 1 more reads)
        \\- key `bools`, read at e.bzl:14, e.bzl:15: its reads give it two values, bool true (read_config("s", "bools") at e.bzl:14) and bool false (read_config("s", "bools") at e.bzl:15): declare it in [config] by hand
        \\- key `ints`, read at e.bzl:16, e.bzl:17: its reads give it two values, int 1 (read_config("s", "ints") at e.bzl:16) and int 2 (read_config("s", "ints") at e.bzl:17): declare it in [config] by hand
        \\- key `later`, read at e.bzl:8, e.bzl:9: the default of read_config("s", "later") at e.bzl:9 is not a literal, so it gives the key no type: declare it in [config] by hand
        \\- key `lists`, read at e.bzl:10, e.bzl:11: its reads give it two values, list ["a"] (read_config("s", "lists") at e.bzl:10) and list ["b"] (read_config("s", "lists") at e.bzl:11): declare it in [config] by hand
        \\- key `longer`, read at e.bzl:12, e.bzl:13: its reads give it two values, list ["a"] (read_config("s", "longer") at e.bzl:12) and list ["a", "b"] (read_config("s", "longer") at e.bzl:13): declare it in [config] by hand
        \\- key `opaque`, read at e.bzl:7: the default of read_config("s", "opaque") at e.bzl:7 is not a literal, so it gives the key no type: declare it in [config] by hand
        \\- key `split`, read at e.bzl:1, e.bzl:2: it is read from the sections [one] and [two], and a key of RULES.toml has no section: one key cannot give both
        \\- key `types`, read at e.bzl:5, e.bzl:6: its reads give it two values, string "1" (read_config("s", "types") at e.bzl:5) and int 1 (read_config("s", "types") at e.bzl:6): declare it in [config] by hand
        \\- key `values`, read at e.bzl:3, e.bzl:4: its reads give it two values, string "a" (read_config("s", "values") at e.bzl:3) and string "b" (read_config("s", "values") at e.bzl:4): declare it in [config] by hand
        \\
    , try listing(a, k));
}

test "keys: a value the root .buckconfig sets is the default only of a key whose every read Buck2 answers from it, a read_root_config or a read_config of the root cell (defect: a nested cell's read given the root's value)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const cfg = try config(a, "[s]\n  nested = 1\n  rooted = 2\n  loose = 3\n");
    var nested = read("sub/a.bzl", 1, "s", "nested", .{ .int = 0 });
    nested.cell = "sub";
    var rooted = read("sub/a.bzl", 2, "s", "rooted", .{ .int = 0 });
    rooted.cell = "sub";
    rooted.func = "read_root_config";
    var loose = read("x.bzl", 3, "s", "loose", .{ .int = 0 });
    loose.cell = null;
    const k = try declare(a, &.{ nested, rooted, loose, read("b.bzl", 4, "s", "nested", .{ .int = 0 }) }, cfg, "root");
    try t.expectEqualStrings(
        \\rooted: int 2, the value .buckconfig sets at line 3, typed from its default: read_root_config("s", "rooted") at sub/a.bzl:2
        \\- key `loose`, read at x.bzl:3: read_config("s", "loose") at x.bzl:3 is not in the root cell (no cell holds it), and Buck2 answers a read_config from the configuration of its own cell, not from the value the root .buckconfig sets at line 4: declare it in [config] by hand
        \\- key `nested`, read at sub/a.bzl:1, b.bzl:4: read_config("s", "nested") at sub/a.bzl:1 is not in the root cell (it is in the cell `sub`), and Buck2 answers a read_config from the configuration of its own cell, not from the value the root .buckconfig sets at line 2: declare it in [config] by hand
        \\
    , try listing(a, k));
    // With no cell at the root, no read_config is answered from the root's .buckconfig.
    const none = try declare(a, &.{read("b.bzl", 4, "s", "nested", .{ .int = 0 })}, cfg, null);
    try t.expectEqualStrings(
        \\- key `nested`, read at b.bzl:4: read_config("s", "nested") at b.bzl:4 is not in the root cell (it is in the cell `root`), and Buck2 answers a read_config from the configuration of its own cell, not from the value the root .buckconfig sets at line 2: declare it in [config] by hand
        \\
    , try listing(a, none));
}

test "keys: isFarm names the two sections that say where a build runs and no other" {
    try t.expect(keys.isFarm("buildrules_re"));
    try t.expect(keys.isFarm("buck2_re_client"));
    try t.expect(!keys.isFarm("buildrules"));
    try t.expect(!keys.isFarm("buck2"));
}
