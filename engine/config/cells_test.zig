//! A graph over a repository with an external cell mounted (`Graph.Options.external`): the packages of the cell are evaluated from its
//! tree, with RULES.toml's `globals` naming a file of the cell (`prelude//prelude.bzl`) so that their build files see its `native` members
//! (`config_setting(...)`, `constraint(...)`), and `host_info()` describes the machine the graph is given. The cell `prelude` here is shaped as
//! Buck2's prelude is where the configuration of a target reads it: the constraint `os` and `cpu` with their values as sub-targets, the
//! config settings over them, and a rule whose attributes select on those config settings through the alias `config` of the cell.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const kit = @import("kit_test.zig");
const config = @import("config.zig");
const t = std.testing;

const rules_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\constraint = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "values": attrs.list(attrs.string()),
    \\    "default": attrs.string(),
    \\    "aliases": attrs.dict(attrs.string(), attrs.string(), default = {}),
    \\})
    \\config_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConstraintValueInfo]), default = []),
    \\    "values": attrs.dict(attrs.string(), attrs.string(), default = {}),
    \\})
    \\platform = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),
    \\})
    \\os_lookup = rule(impl = _impl, attrs = {
    \\    "cpu": attrs.option(attrs.string(), default = None),
    \\    "os": attrs.string(),
    \\    "host": attrs.string(default = ""),
    \\})
    \\
;

const prelude_bzl =
    \\load("//:rules.bzl", "config_setting", "constraint", "platform")
    \\
    \\native = struct(config_setting = config_setting, constraint = constraint, platform = platform)
    \\
;

const listing_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\_source_listing = rule(impl = _impl, attrs = {"deps": attrs.list(attrs.dep()), "srcs": attrs.list(attrs.source())})
    \\
    \\def source_listing():
    \\    package = package_name()
    \\    if package != "":
    \\        package += "/"
    \\    _source_listing(
    \\        name = "source_listing",
    \\        srcs = glob(["**/*"]),
    \\        deps = ["//" + package + s + ":source_listing" for s in __internal__.sub_packages()],
    \\        visibility = ["PUBLIC"],
    \\    )
    \\
;

const header =
    \\load("//:listing.bzl", "source_listing")
    \\
    \\oncall("build_infra")
    \\
    \\source_listing()
    \\
;

const prelude_files = [_][2][]const u8{
    .{ "rules.bzl", rules_bzl },
    .{ "prelude.bzl", prelude_bzl },
    .{ "listing.bzl", listing_bzl },
    .{ "os/constraints/BUCK", header ++
        \\
        \\constraint(
        \\    name = "os",
        \\    values = ["linux", "macos", "windows", "unspecified"],
        \\    default = "unspecified",
        \\    visibility = ["PUBLIC"],
        \\)
        \\
    },
    .{ "os/BUCK", header ++
        \\
        \\config_setting(name = "linux", constraint_values = ["//os/constraints:os[linux]"])
        \\config_setting(name = "macos", constraint_values = ["//os/constraints:os[macos]"])
        \\
    },
    .{ "cpu/constraints/BUCK", header ++
        \\
        \\constraint(name = "cpu", values = ["x86_64", "arm64", "unspecified"], default = "unspecified")
        \\
    },
    .{ "cpu/BUCK", header ++
        \\
        \\config_setting(name = "x86_64", constraint_values = ["prelude//cpu/constraints:cpu[x86_64]"])
        \\config_setting(name = "arm64", constraint_values = ["prelude//cpu/constraints:cpu[arm64]"])
        \\
    },
    .{ "os_lookup/targets/BUCK", "load(\"//:rules.bzl\", \"os_lookup\")\n" ++ header ++
        \\
        \\os_lookup(
        \\    name = "os_lookup",
        \\    cpu = select({
        \\        "DEFAULT": None,
        \\        "config//cpu:arm64": "arm64",
        \\        "config//cpu:x86_64": "x86_64",
        \\    }),
        \\    os = select({
        \\        "DEFAULT": "linux",
        \\        "config//os:linux": "linux",
        \\        "config//os:macos": "macos",
        \\    }),
        \\    host = "macos" if host_info().os.is_macos else "other",
        \\    visibility = ["PUBLIC"],
        \\)
        \\
    },
};

const repository_files = [_][2][]const u8{
    .{
        "platforms/BUCK",
        \\platform(name = "mac_arm", constraint_values = ["prelude//os/constraints:os[macos]", "prelude//cpu/constraints:cpu[arm64]"])
        \\platform(name = "linux_only", constraint_values = ["prelude//os/constraints:os[linux]"])
        \\platform(name = "bare")
        \\
    },
};

/// The repository (`platforms/BUCK`), the tree of the external cell `prelude`, RULES.toml that pins it and names `prelude//prelude.bzl` its
/// `globals`, and the graph's mounts.
const Mounted = struct {
    repo: kit.Repo,
    prelude: tree.MemTree,
    external: tree.ExternalTree,
    mounts: [1]tree.loader.Mount,

    fn init(m: *Mounted, a: Allocator) !void {
        m.prelude = try tree.MemTree.init(a);
        const listed = try a.alloc(rules_toml.TreeFile, prelude_files.len);
        for (prelude_files, listed) |f, *l| {
            try m.prelude.addFile(f[0], f[1]);
            l.* = .{ .path = f[0], .sha256 = tree.sha256(f[1]) };
        }
        const digest = std.fmt.bytesToHex(rules_toml.treeDigest(listed), .lower);
        const text = try std.fmt.allocPrint(a,
            \\globals = "prelude//prelude.bzl"
            \\build_file_name = "BUCK"
            \\
            \\[cells]
            \\root = "."
            \\
            \\[cell_aliases]
            \\config = "prelude"
            \\
            \\[external_cells.prelude]
            \\git = "https://github.com/example/prelude.git"
            \\commit = "0123456789abcdef0123456789abcdef01234567"
            \\sha256 = "{s}"
            \\
        , .{&digest});
        m.repo = try kit.Repo.init(a, &repository_files, text);
        m.external = tree.ExternalTree.init(a, m.prelude.tree(), m.repo.rules, &m.repo.rules.external_cells[0]);
        m.mounts = .{.{ .cell = "prelude", .tree = m.external.tree() }};
    }

    fn graph(m: *Mounted, a: Allocator, mounted: bool) !config.Graph {
        return config.Graph.init(a, .{
            .gpa = t.allocator,
            .rules = m.repo.rules,
            .resolver = m.repo.resolver,
            .repository = m.repo.mem.tree(),
            .natives = try config.providers.natives(a),
            .external = if (mounted) &m.mounts else &.{},
            .machine = .{ .system = .macos, .arch = .aarch64 },
        });
    }

    fn label(m: *Mounted, a: Allocator, text: []const u8) !labels.Label {
        return kit.label(&m.repo, a, text);
    }
};


/// The `os`, `cpu` and `host` attributes of `prelude//os_lookup/targets:os_lookup` configured for the platform `platform`, as `os cpu host`.
fn lookup(a: Allocator, m: *Mounted, g: *config.Graph, platform: []const u8) ![]const u8 {
    const node = try g.node(try m.label(a, "prelude//os_lookup/targets:os_lookup"));
    const p = try config.rules.platformOf(g, try m.label(a, platform));
    const got = try config.configure(g, node, &p.configuration);
    const c = got.configured;
    const cpu = switch (c.get("cpu").?) {
        .string => |s| s,
        else => "none",
    };
    return std.fmt.allocPrint(a, "{s} {s} {s}", .{ c.get("os").?.string, cpu, c.get("host").?.string });
}

test "graph: a target of an external cell is configured for a platform: its select, over config settings of the cell, takes the platform's constraints" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Mounted = undefined;
    try m.init(a);
    var g = try m.graph(a, true);
    defer g.deinit();
    try t.expectEqualStrings("macos arm64 macos", try lookup(a, &m, &g, "//platforms:mac_arm"));
    // Linux, and no cpu: the cpu of the platform is unset and its default `unspecified` matches no key, so the select takes DEFAULT.
    try t.expectEqualStrings("linux none macos", try lookup(a, &m, &g, "//platforms:linux_only"));
    // No os: the default of `os` is `unspecified`, which matches no key either.
    try t.expectEqualStrings("linux none macos", try lookup(a, &m, &g, "//platforms:bare"));
}

test "graph: a package of the external cell has the oncall of its build file, its source listing the packages below it, and its files read through the mount" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Mounted = undefined;
    try m.init(a);
    var g = try m.graph(a, true);
    defer g.deinit();
    const os = try g.package(.{ .cell = "prelude", .path = "os" });
    try t.expectEqualStrings("build_infra", os.oncall.?);
    const listing = os.node("source_listing").?;
    // `os/constraints` is a package below `os`: the listing depends on its listing, and holds only the files `os` owns.
    const deps = listing.get("deps").?.list;
    try t.expectEqual(@as(usize, 1), deps.len);
    const srcs = listing.get("srcs").?.list;
    try t.expectEqual(@as(usize, 1), srcs.len);
    const read = for (os.validity) |r| {
        if (r.op == .read and std.mem.eql(u8, r.path, ".external/prelude/os/BUCK")) break true;
    } else false;
    try t.expect(read);
}

test "graph: with no tree mounted for the external cell, a package of it is refused naming its build file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: Mounted = undefined;
    try m.init(a);
    var g = try m.graph(a, false);
    defer g.deinit();
    try t.expectError(error.Refused, g.package(.{ .cell = "prelude", .path = "os" }));
    try t.expect(std.mem.startsWith(u8, g.message, "Error evaluating build file: `prelude//os/BUCK`\n"));
}
