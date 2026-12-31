//! The cell resolver (cells.zig) over RULES.toml texts: aliases, the cell and package of a path, ignored paths, nested and external cells,
//! patterns, labels, configured labels and load strings resolved through one resolver, checkouts at two absolute paths, every refusal
//! with its message, and every allocation failing in turn.

const std = @import("std");
const rules_toml = @import("rules_toml");
const labels = @import("labels.zig");
const cells = labels.cells;
const t = std.testing;
const Allocator = std.mem.Allocator;

const zlib =
    \\[external_cells.zlib]
    \\git = "https://github.com/example/zlib.git"
    \\commit = "0123456789abcdef0123456789abcdef01234567"
    \\sha256 = "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff"
    \\
;

const rules_text =
    \\ignore = ["out", "third_party/big", "**/*.tmp", "gen/*/cache"]
    \\
    \\[cells]
    \\root = "."
    \\prelude = "prelude"
    \\nested = "src/nested"
    \\toolchains = "toolchains"
    \\
++ zlib ++
    \\
    \\[cell_aliases]
    \\config = "prelude"
    \\cfg = "config"
    \\z = "zlib"
    \\
;

fn loadRules(a: Allocator, text: []const u8) !rules_toml.Rules {
    var refusal: rules_toml.Refusal = .{};
    return rules_toml.load(a, "RULES.toml", text, &refusal) catch |e| {
        std.debug.print("{s}\n", .{refusal.message});
        return e;
    };
}

fn resolver(a: Allocator, text: []const u8) !cells.Resolver {
    const rules = try a.create(rules_toml.Rules);
    rules.* = try loadRules(a, text);
    var f: labels.Failure = .{};
    return cells.Resolver.init(a, rules, &f) catch |e| {
        std.debug.print("{s}\n", .{f.message});
        return e;
    };
}

/// The failure of building the resolver of `text`, as `<class>: <input>: <message>`.
fn refusalOf(a: Allocator, text: []const u8) ![]const u8 {
    const rules = try loadRules(a, text);
    var f: labels.Failure = .{};
    _ = cells.Resolver.init(a, &rules, &f) catch |e| {
        if (e != error.InvalidLabel) return e;
        return std.mem.concat(a, u8, &.{ @tagName(f.class), ": ", f.input, ": ", f.message });
    };
    return error.TestUnexpectedSuccess;
}

test "cells: an alias to a cell resolves, and an alias to an alias of a cell resolves to that cell" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try resolver(a, rules_text);
    var f: labels.Failure = .{};
    const ctx: cells.Context = .{ .cell = "root" };
    try t.expectEqualStrings("prelude", try r.cellOf(a, "config", ctx, "", &f));
    try t.expectEqualStrings("prelude", try r.cellOf(a, "cfg", ctx, "", &f));
    try t.expectEqualStrings("zlib", try r.cellOf(a, "z", ctx, "", &f));
    try t.expectEqualStrings("zlib", try r.cellOf(a, "zlib", ctx, "", &f));
    try t.expectEqualStrings("nested", try r.cellOf(a, "nested", ctx, "", &f));
    try t.expectEqualStrings("root", try r.cellOf(a, "", ctx, "", &f));
    try t.expectEqualStrings("root", r.root);
    // A label and a load string go through the one resolver.
    try t.expectEqualStrings("prelude//foo:bar", try (try r.pattern(a, "cfg//foo:bar", .absolute, ctx, &f)).text(a));
    try t.expectEqualStrings("prelude//rules/defs.bzl", try (try r.load(a, "@cfg//rules:defs.bzl", .disallow, ctx, &f)).text(a));
    try t.expectEqualStrings("zlib//:z", try (try r.label(a, "@z//:z", .absolute, ctx, &f)).text(a));
}

test "cells: an alias of an alias of an alias is refused with Buck2's AliasOnlyCell message, at the first alias of the chain" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const chain =
        \\[cells]
        \\root = "."
        \\prelude = "prelude"
        \\
        \\[cell_aliases]
        \\a = "b"
        \\b = "c"
        \\c = "prelude"
        \\
    ;
    try t.expectEqualStrings("alias_only_cell: a: Cell name `a` should be an alias for an existing cell, but `b` isn't a known alias", try refusalOf(a, chain));
    // Two steps, an alias of an alias of a cell, resolve whatever the order of the file.
    const two =
        \\[cells]
        \\root = "."
        \\prelude = "prelude"
        \\
        \\[cell_aliases]
        \\b = "c"
        \\c = "prelude"
        \\
    ;
    const r = try resolver(a, two);
    var f: labels.Failure = .{};
    try t.expectEqualStrings("prelude", try r.cellOf(a, "b", .{ .cell = "root" }, "", &f));
}

test "cells: an alias whose value names nothing is refused with Buck2's AliasOnlyCell message, whoever built the rules" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // RULES.toml refuses such an alias when it loads; a resolver built from rules made another way refuses it too.
    const rules: rules_toml.Rules = .{
        .file = "made.toml",
        .cells = &.{.{ .name = "root", .path = ".", .line = 1 }},
        .cell_aliases = &.{.{ .name = "a", .target = "nothing", .line = 2 }},
    };
    var f: labels.Failure = .{};
    try t.expectError(error.InvalidLabel, cells.Resolver.init(a, &rules, &f));
    try t.expectEqual(labels.Class.alias_only_cell, f.class);
    try t.expectEqualStrings("Cell name `a` should be an alias for an existing cell, but `nothing` isn't a known alias", f.message);
}

test "cells: an unknown alias is refused with Buck2's message, which lists every name in byte order (Buck2: parse_pattern_failure)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try resolver(a, rules_text);
    var f: labels.Failure = .{};
    try t.expectError(error.InvalidLabel, r.pattern(a, "bad_alias//package/path:", .absolute, .{ .cell = "root" }, &f));
    try t.expectEqual(labels.Class.unknown_cell_alias, f.class);
    try t.expectEqualStrings("bad_alias//package/path:", f.input);
    try t.expectEqualStrings("unknown cell alias: `bad_alias`. In cell `root`, known aliases are: `cfg, config, nested, prelude, root, toolchains, z, zlib`", f.message);
    try t.expectError(error.InvalidLabel, r.load(a, "@nope//:x.bzl", .allow, .{ .cell = "nested" }, &f));
    try t.expectEqualStrings("unknown cell alias: `nope`. In cell `nested`, known aliases are: `cfg, config, nested, prelude, root, toolchains, z, zlib`", f.message);
    try t.expectEqualStrings("@nope//:x.bzl", f.input);
}

test "cells: RULES.toml with no root cell, or a cell at or below an external cell's mount point, is refused with Buck2's message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("no_root_cell: RULES.toml: No cell name for the root path, add an entry for `.`", try refusalOf(a, "[cells]\nother = \"other\"\n"));
    try t.expectEqualStrings("no_root_cell: RULES.toml: No cell name for the root path, add an entry for `.`", try refusalOf(a, ""));
    try t.expectEqualStrings(
        "duplicate_paths: shadow: Two cells, `shadow` and `zlib`, share the same path `.external/zlib`",
        try refusalOf(a, "[cells]\nroot = \".\"\nshadow = \".external/zlib\"\n" ++ zlib),
    );
    try t.expectEqualStrings(
        "nested_in_external_cell: inner: External cell `zlib` cannot have a nested cell `inner`",
        try refusalOf(a, "[cells]\nroot = \".\"\ninner = \".external/zlib/inner\"\n" ++ zlib),
    );
    // A cell above the mount point, or beside it, is not inside the external cell.
    const r = try resolver(a, "[cells]\nroot = \".\"\nhidden = \".external\"\nzlib2 = \".external/zlib2\"\n" ++ zlib);
    try t.expectEqualStrings("zlib//a.h", try r.locate(".external/zlib/a.h").text(a));
    try t.expectEqualStrings("zlib2//a.h", try r.locate(".external/zlib2/a.h").text(a));
    try t.expectEqualStrings("hidden//other", try r.locate(".external/other").text(a));
    try t.expectEqualStrings(
        "bad_ignore: a/{b: ignore entry `a/{b`: a `{` with no `}`",
        try refusalOf(a, "ignore = [\"a/{b\"]\n[cells]\nroot = \".\"\n"),
    );
}

test "cells: a path belongs to the cell with the longest root above it, part by part, and maps back to its path" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try resolver(a, rules_text);
    var f: labels.Failure = .{};
    const cases = [_]struct { []const u8, []const u8 }{
        .{ "", "root//" },
        .{ "src/x/y.c", "root//src/x/y.c" },
        .{ "src/nested", "nested//" },
        .{ "src/nested/a/b", "nested//a/b" },
        .{ "src/nestedx/a", "root//src/nestedx/a" },
        .{ "prelude", "prelude//" },
        .{ "prelude/defs.bzl", "prelude//defs.bzl" },
        .{ ".external/zlib/z.h", "zlib//z.h" },
    };
    for (cases) |c| {
        const cp = r.locate(c[0]);
        try t.expectEqualStrings(c[1], try cp.text(a));
        try t.expectEqualStrings(c[0], try r.projectPath(a, cp, &f));
    }
    try t.expectError(error.InvalidLabel, r.projectPath(a, .{ .cell = "nope", .path = "x" }, &f));
    try t.expectEqual(labels.Class.unknown_cell_name, f.class);
    try t.expectEqualStrings("nope", f.input);
    try t.expectEqualStrings("unknown cell name: `nope`. known cell names are `nested, prelude, root, toolchains, zlib`", f.message);
}

const package_dirs = [_][]const u8{ "", "src", "src/nested", "src/nested/lib", "prelude/x", "out", "out/sub", "third_party", "third_party/big", "lib", "gen/a/cache" };

test "cells: a path under an ignored directory resolves to no package, and every other file to the nearest package of its cell" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try resolver(a, rules_text);
    const cases = [_]struct { []const u8, ?[]const u8 }{
        .{ "RULES", "root//" },
        .{ "src/a/b.c", "root//src" },
        .{ "src/nested/lib/x/y.c", "nested//lib" },
        .{ "src/nested/q/z.c", "nested//" },
        .{ "third_party/k.c", "root//third_party" },
        // A cell whose root holds no build file: the walk stops at its root and does not reach the package of the outer cell.
        .{ "toolchains/x/y", null },
        // Ignored by a path entry, below it, by a glob, and by a glob of a directory above it.
        .{ "out/x.o", null },
        .{ "out/sub/x.o", null },
        .{ "third_party/big/k.c", null },
        .{ "src/a.tmp", null },
        .{ "gen/a/cache/x", null },
    };
    for (cases) |c| {
        errdefer std.debug.print("path: {s}\n", .{c[0]});
        const got = r.packageOf(c[0], &package_dirs);
        if (c[1]) |want| try t.expectEqualStrings(want, try (got orelse return error.TestExpectedPackage).text(a)) else try t.expect(got == null);
    }
    try t.expectEqualStrings("out", r.ignored("out/x.o").?);
    try t.expectEqualStrings("**/*.tmp", r.ignored("src/a.tmp").?);
    try t.expectEqualStrings("gen/*/cache", r.ignored("gen/a/cache/x").?);
    try t.expect(r.ignored("third_party/bigger") == null);
    try t.expect(r.ignored("gen/a/b/cache") == null);
}

fn under(r: *const cells.Resolver, a: Allocator, pattern: []const u8, ctx: cells.Context) ![]const u8 {
    var f: labels.Failure = .{};
    const p = try r.pattern(a, pattern, .relative, ctx, &f);
    const found = try r.packagesUnder(a, p.recursive, &package_dirs);
    var parts: std.ArrayList([]const u8) = .empty;
    for (found) |cp| try parts.appendSlice(a, &.{ try cp.text(a), " " });
    return std.mem.concat(a, u8, parts.items);
}

test "cells: `//...` of the outer cell does not cross into a nested cell, and the nested cell's own `//...` lists its packages" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try resolver(a, rules_text);
    try t.expectEqualStrings("root// root//src root//third_party root//lib ", try under(&r, a, "//...", .{ .cell = "root" }));
    try t.expectEqualStrings("root//src ", try under(&r, a, "//src/...", .{ .cell = "root" }));
    try t.expectEqualStrings("nested// nested//lib ", try under(&r, a, "//...", .{ .cell = "nested" }));
    try t.expectEqualStrings("nested//lib ", try under(&r, a, "...", .{ .cell = "nested", .package = "lib" }));
    try t.expectEqualStrings("prelude//x ", try under(&r, a, "cfg//...", .{ .cell = "root" }));
    try t.expectEqualStrings("", try under(&r, a, "//nope/...", .{ .cell = "root" }));
}

const Op = enum { pattern, label, configured, load };

/// `input` resolved in `ctx` by `op` (a load string: `mode` `.absolute` disallows a relative one), printed; or `<class>: <message>`.
fn resolved(r: *const cells.Resolver, a: Allocator, op: Op, input: []const u8, mode: labels.label.Mode, ctx: cells.Context) ![]const u8 {
    var f: labels.Failure = .{};
    const got: anyerror![]const u8 = switch (op) {
        .pattern => if (r.pattern(a, input, mode, ctx, &f)) |p| p.text(a) else |e| e,
        .label => if (r.label(a, input, mode, ctx, &f)) |l| l.text(a) else |e| e,
        .configured => if (r.configured(a, input, mode, ctx, &f)) |c| c.text(a) else |e| e,
        .load => if (r.load(a, input, if (mode == .absolute) .disallow else .allow, ctx, &f)) |c| c.text(a) else |e| e,
    };
    if (got) |s| return s else |e| {
        if (e != error.InvalidLabel) return e;
        try t.expectEqualStrings(input, f.input);
        return std.mem.concat(a, u8, &.{ @tagName(f.class), ": ", f.message });
    }
}

const nested_lib: cells.Context = .{ .cell = "nested", .package = "lib" };
const root_src: cells.Context = .{ .cell = "root", .package = "src" };
const root_top: cells.Context = .{ .cell = "root" };

const Resolve = struct { Op, []const u8, labels.label.Mode, cells.Context, []const u8 };

const resolve_cases = [_]Resolve{
    // `//` is the cell the text is read in; `:name` and a relative path are below the package it is read in.
    .{ .pattern, ":x", .limited_relative, nested_lib, "nested//lib:x" },
    .{ .pattern, "//a:b", .limited_relative, nested_lib, "nested//a:b" },
    .{ .pattern, "root//a:b", .limited_relative, nested_lib, "root//a:b" },
    .{ .pattern, "cfg//p:", .limited_relative, nested_lib, "prelude//p:" },
    .{ .pattern, "//...", .limited_relative, nested_lib, "nested//..." },
    .{ .pattern, ":t[a][b]", .limited_relative, nested_lib, "nested//lib:t[a][b]" },
    .{ .pattern, "foo/...", .relative, root_src, "root//src/foo/..." },
    .{ .pattern, "...", .relative, root_src, "root//src/..." },
    .{ .pattern, "foo", .relative, root_src, "root//src/foo:foo" },
    .{ .pattern, ":", .relative, root_src, "root//src:" },
    .{ .pattern, "foo:bar", .relative, root_top, "root//foo:bar" },
    .{ .pattern, "...", .relative, root_top, "root//..." },
    .{ .pattern, "", .relative, root_top, "unexpected_format: " ++ labels.label.msg.unexpected_format },
    .{ .label, "//a:b[c]", .absolute, root_top, "root//a:b[c]" },
    .{ .label, "//a:", .absolute, root_top, "literal_required: Required a target literal, but got a non-literal pattern `//a:`" },
    .{ .label, "//a/...", .absolute, root_top, "literal_required: Required a target literal, but got a non-literal pattern `//a/...`" },
    .{ .label, "nope//a:b", .absolute, root_top, "unknown_cell_alias: unknown cell alias: `nope`. In cell `root`, known aliases are: `cfg, config, nested, prelude, root, toolchains, z, zlib`" },
    .{ .configured, "//p:n (cfg//:linux#0123456789abcdef)", .absolute, nested_lib, "nested//p:n (cfg//:linux#0123456789abcdef)" },
    .{ .configured, ":tc[x] (<unbound>) (exec#fedcba9876543210)", .limited_relative, nested_lib, "nested//lib:tc[x] (<unbound>) (exec#fedcba9876543210)" },
    .{ .configured, "z//:a (p)", .absolute, root_top, "zlib//:a (p)" },
    .{ .configured, "nope//:a (p)", .absolute, root_top, "unknown_cell_alias: unknown cell alias: `nope`. In cell `root`, known aliases are: `cfg, config, nested, prelude, root, toolchains, z, zlib`" },
    // Buck2 resolves the cell alias before it checks the path, so an unknown alias is named first.
    .{ .pattern, "nope//a/../b:t", .absolute, root_top, "unknown_cell_alias: unknown cell alias: `nope`. In cell `root`, known aliases are: `cfg, config, nested, prelude, root, toolchains, z, zlib`" },
    .{ .pattern, "nope//a:t?m", .absolute, root_top, "unknown_cell_alias: unknown cell alias: `nope`. In cell `root`, known aliases are: `cfg, config, nested, prelude, root, toolchains, z, zlib`" },
    .{ .load, "@nope//a/../b:x.bzl", .absolute, root_top, "unknown_cell_alias: unknown cell alias: `nope`. In cell `root`, known aliases are: `cfg, config, nested, prelude, root, toolchains, z, zlib`" },
    .{ .pattern, "z//a/../b:t", .absolute, root_top, "path: " ++ labels.label.msg.not_normalized ++ ": `a/../b`" },
    .{ .load, "@z//a/../b:x.bzl", .absolute, root_top, "path: " ++ labels.label.msg.not_normalized ++ ": `a/../b`" },
    .{ .pattern, "z//a:t?m", .absolute, root_top, "modifiers: " ++ labels.label.msg.modifiers },
    .{ .configured, "//a:b? (<unspecified>)", .absolute, root_top, "modifiers: " ++ labels.label.msg.modifiers },
    .{ .configured, "//a: (<unspecified>)", .absolute, root_top, "literal_required: Configuration is not supported on package or recursive pattern `//a: (<unspecified>)`" },
    .{ .configured, "//:a", .absolute, root_top, "configuration: " ++ labels.label.msg.no_configuration },
    // A load string: the package of the context is the directory of the loading file.
    .{ .load, ":defs.bzl", .relative, nested_lib, "nested//lib/defs.bzl" },
    .{ .load, "sub/defs.bzl", .relative, nested_lib, "nested//lib/sub/defs.bzl" },
    .{ .load, "defs.bzl", .relative, root_top, "root//defs.bzl" },
    .{ .load, "//:x.bzl", .absolute, nested_lib, "nested//x.bzl" },
    .{ .load, "@root//rules:x.bzl", .absolute, nested_lib, "root//rules/x.bzl" },
    .{ .load, ":defs.bzl", .absolute, nested_lib, "load_string: Unexpected relative import spec. Got `:defs.bzl`" },
};

fn runResolve(r: *const cells.Resolver, a: Allocator, c: Resolve) ![]const u8 {
    return resolved(r, a, c[0], c[1], c[2], c[3]);
}

test "cells: patterns, labels, configured labels and load strings resolved in a context, and each refusal with its message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try resolver(a, rules_text);
    for (resolve_cases) |c| {
        errdefer std.debug.print("input: {s}\n", .{c[1]});
        try t.expectEqualStrings(c[4], try runResolve(&r, a, c));
    }
}

test "cells: the same file and label from two checkouts at different absolute paths print equal" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = try resolver(a, rules_text);
    var f: labels.Failure = .{};
    const one = try cells.relativize(a, "/work/one/checkout", "/work/one/checkout/src/nested/lib/x/y.c", &f);
    const two = try cells.relativize(a, "/srv/b/", "/srv/b/src/nested/lib/x/y.c", &f);
    try t.expectEqualStrings(one, two);
    const file_one = r.locate(one);
    const file_two = r.locate(two);
    try t.expectEqualStrings("nested//lib/x/y.c", try file_one.text(a));
    try t.expect(file_one.eql(file_two));
    const pkg_one = r.packageOf(one, &package_dirs).?;
    const pkg_two = r.packageOf(two, &package_dirs).?;
    const l_one = try r.label(a, ":y", .limited_relative, .{ .cell = pkg_one.cell, .package = pkg_one.path }, &f);
    const l_two = try r.label(a, ":y", .limited_relative, .{ .cell = pkg_two.cell, .package = pkg_two.path }, &f);
    try t.expectEqualStrings("nested//lib:y", try l_one.text(a));
    try t.expectEqualStrings(try l_one.text(a), try l_two.text(a));
    try t.expectEqualStrings("", try cells.relativize(a, "/work/one", "/work/one", &f));
    try t.expectEqualStrings("x", try cells.relativize(a, "/", "/x", &f));
    const refused = [_]struct { []const u8, []const u8, []const u8 }{
        .{ "/work/one", "/work/two/x", "`/work/two/x` is not below the root `/work/one` of the checkout" },
        .{ "/work/one", "/work/one2/x", "`/work/one2/x` is not below the root `/work/one` of the checkout" },
        .{ "/work/one", "/work/on", "`/work/on` is not below the root `/work/one` of the checkout" },
        .{ "/work/one", "/work/one/a//b", labels.label.msg.empty_component ++ ": `a//b`" },
        .{ "/work/one", "/work/one/a/../b", labels.label.msg.not_normalized ++ ": `a/../b`" },
    };
    for (refused) |c| {
        try t.expectError(error.InvalidLabel, cells.relativize(a, c[0], c[1], &f));
        try t.expectEqual(labels.Class.outside_root, f.class);
        try t.expectEqualStrings(c[1], f.input);
        try t.expectEqualStrings(c[2], f.message);
    }
}

test "cells: each allocation failing in turn gives error.OutOfMemory, and then the same result as with no failure" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const rules = try loadRules(a, rules_text);
    const bad = [_][]const u8{
        "[cells]\nroot = \".\"\nprelude = \"prelude\"\n[cell_aliases]\na = \"b\"\nb = \"c\"\nc = \"prelude\"\n",
        "[cells]\nother = \"other\"\n",
        "[cells]\nroot = \".\"\nshadow = \".external/zlib\"\n" ++ zlib,
        "[cells]\nroot = \".\"\ninner = \".external/zlib/inner\"\n" ++ zlib,
        "ignore = [\"a/{b\"]\n[cells]\nroot = \".\"\n",
    };
    var texts: [bad.len + 1][]const u8 = undefined;
    texts[0] = rules_text;
    for (bad, 1..) |b, i| texts[i] = b;
    for (texts) |text| {
        const loaded = try loadRules(a, text);
        var i: usize = 0;
        while (true) : (i += 1) {
            var inner = std.heap.ArenaAllocator.init(t.allocator);
            defer inner.deinit();
            var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = i });
            var f: labels.Failure = .{};
            if (cells.Resolver.init(failing.allocator(), &loaded, &f)) |_| {} else |e| {
                if (e == error.OutOfMemory) continue;
                try t.expectEqual(error.InvalidLabel, e);
            }
            break;
        }
    }
    var f: labels.Failure = .{};
    const r = try cells.Resolver.init(a, &rules, &f);
    for (resolve_cases) |c| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var inner = std.heap.ArenaAllocator.init(t.allocator);
            defer inner.deinit();
            var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = i });
            const got = runResolve(&r, failing.allocator(), c) catch |e| {
                try t.expectEqual(error.OutOfMemory, e);
                continue;
            };
            try t.expectEqualStrings(c[4], got);
            break;
        }
    }
    for ([_]labels.CellPath{ .{ .cell = "nested", .path = "lib" }, .{ .cell = "nope", .path = "" } }) |cp| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var inner = std.heap.ArenaAllocator.init(t.allocator);
            defer inner.deinit();
            var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = i });
            if (r.projectPath(failing.allocator(), cp, &f)) |_| {} else |e| {
                if (e == error.OutOfMemory) continue;
                try t.expectEqual(error.InvalidLabel, e);
            }
            break;
        }
    }
    var i: usize = 0;
    while (true) : (i += 1) {
        var inner = std.heap.ArenaAllocator.init(t.allocator);
        defer inner.deinit();
        var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = i });
        _ = r.packagesUnder(failing.allocator(), .{ .cell = "root", .path = "" }, &package_dirs) catch continue;
        break;
    }
    for ([_][]const u8{ "/work/one/x", "/elsewhere" }) |abs| {
        i = 0;
        while (true) : (i += 1) {
            var inner = std.heap.ArenaAllocator.init(t.allocator);
            defer inner.deinit();
            var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = i });
            if (cells.relativize(failing.allocator(), "/work/one", abs, &f)) |_| {} else |e| {
                if (e == error.OutOfMemory) continue;
                try t.expectEqual(error.InvalidLabel, e);
            }
            break;
        }
    }
}
