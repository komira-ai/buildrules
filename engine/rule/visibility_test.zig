//! `visibility` and `within_view`: a dependency edge refused when the dependency's `visibility` does not hold the depender, a target
//! refused when a dependency it names is outside its `within_view`, each with Buck2's text, and the specifications themselves.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const attrs = @import("attrs");
const kit = @import("kit_test.zig");
const rule = @import("rule.zig");
const vis = rule.visibility;
const NodeValue = attrs.NodeValue;
const AttrType = attrs.AttrType;
const nv = attrs.node_value;
const t = std.testing;

const load_simple = "load(\"//rules:defs.bzl\", \"simple\")\n";
const load_lib = "load(\"//rules:defs.bzl\", \"lib\", \"simple\")\n";

/// The packages of one repository, each evaluated once.
const Packages = struct {
    a: Allocator,
    repo: kit.Repo,
    held: std.ArrayList(rule.Package) = .empty,

    fn init(a: Allocator, given: []const [2][]const u8) !Packages {
        var fs: std.ArrayList([2][]const u8) = .empty;
        try fs.append(a, .{ "rules/defs.bzl", kit.defs_bzl });
        try fs.appendSlice(a, given);
        return .{ .a = a, .repo = try kit.Repo.init(a, fs.items, kit.rules_src) };
    }

    fn deinit(ps: *Packages) void {
        for (ps.held.items) |*p| p.deinit();
    }

    /// The node `cell//path:name`.
    fn node(ps: *Packages, cell: []const u8, path: []const u8, name: []const u8) !*const rule.Node {
        for (ps.held.items) |*p| {
            if (std.mem.eql(u8, p.path.cell, cell) and std.mem.eql(u8, p.path.path, path)) return p.node(name).?;
        }
        var failure: rule.package.Failure = .{};
        try ps.held.append(ps.a, try ps.repo.eval(t.allocator, cell, path, &failure));
        return ps.held.items[ps.held.items.len - 1].node(name).?;
    }

    /// The refusal of the edge from `from` to `to`, or "" when it is made.
    fn edge(ps: *Packages, from: [3][]const u8, to: [3][]const u8) ![]const u8 {
        var refusal: vis.Refusal = .{};
        vis.checkEdge(ps.a, try ps.node(from[0], from[1], from[2]), try ps.node(to[0], to[1], to[2]), &refusal) catch |e| switch (e) {
            error.NotVisible => return refusal.message,
            error.OutOfMemory => return e,
        };
        return "";
    }
};

const files = [_][2][]const u8{
    .{ "a/RULES", load_simple ++
        \\simple(name = "lib", visibility = ["//b/..."])
        \\simple(name = "priv")
        \\simple(name = "pub", visibility = ["PUBLIC"])
        \\simple(name = "one", visibility = ["//c:user"])
        \\simple(name = "pkgonly", visibility = ["//b:"])
        \\simple(name = "cell", visibility = ["//..."])
        \\
    },
    .{ "b/RULES", load_simple ++ "simple(name = \"user\")\n" },
    .{ "b/sub/RULES", load_simple ++ "simple(name = \"deep\")\n" },
    .{ "bb/RULES", load_simple ++ "simple(name = \"near\")\n" },
    .{ "c/RULES", load_simple ++ "simple(name = \"user\")\nsimple(name = \"other\")\n" },
    .{ "p/RULES.defaults", "package(visibility = [\"//c/...\"])\n" },
    .{ "p/RULES", load_simple ++ "simple(name = \"x\")\nsimple(name = \"y\", visibility = [\"//b:user\"])\n" },
    .{ "other/o/RULES", "load(\"@root//rules:defs.bzl\", \"simple\")\nsimple(name = \"far\")\n" },
};

const b_user = .{ "root", "b", "user" };
const deep = .{ "root", "b/sub", "deep" };
const c_user = .{ "root", "c", "user" };
const c_other = .{ "root", "c", "other" };
const far = .{ "other", "o", "far" };

test "visibility: a dependency outside the dependency's visibility is refused when the edge is made, with Buck2's text naming both targets" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ps = try Packages.init(arena.allocator(), &files);
    defer ps.deinit();
    try t.expectEqualStrings("`root//a:priv` is not visible to `root//b:user` (run `buck2 uquery --output-attribute visibility root//a:priv` to check the visibility)", try ps.edge(b_user, .{ "root", "a", "priv" }));
    try t.expectEqualStrings("`root//a:one` is not visible to `root//c:other` (run `buck2 uquery --output-attribute visibility root//a:one` to check the visibility)", try ps.edge(c_other, .{ "root", "a", "one" }));
    // A target of the same package is visible whatever its visibility.
    try t.expectEqualStrings("", try ps.edge(.{ "root", "a", "lib" }, .{ "root", "a", "priv" }));
    // A target pattern holds that target only.
    try t.expectEqualStrings("", try ps.edge(c_user, .{ "root", "a", "one" }));
}

test "visibility: checkEdge stops cleanly when an allocation of its refusal is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ps = try Packages.init(arena.allocator(), &files);
    defer ps.deinit();
    const from = try ps.node("root", "b", "user");
    const to = try ps.node("root", "a", "priv");
    var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = 0 });
    var refusal: vis.Refusal = .{};
    try t.expectError(error.OutOfMemory, vis.checkEdge(failing.allocator(), from, to, &refusal));
    try t.expectError(error.NotVisible, vis.checkEdge(arena.allocator(), from, to, &refusal));
    // A visible edge allocates nothing.
    try vis.checkEdge(failing.allocator(), from, try ps.node("root", "a", "pub"), &refusal);
}

test "visibility: PUBLIC holds every target, of every cell" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ps = try Packages.init(arena.allocator(), &files);
    defer ps.deinit();
    for ([_][3][]const u8{ b_user, deep, c_other, far }) |from| try t.expectEqualStrings("", try ps.edge(from, .{ "root", "a", "pub" }));
}

test "visibility: a recursive pattern holds its directory and the directories below, not a sibling sharing its prefix nor another cell" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ps = try Packages.init(arena.allocator(), &files);
    defer ps.deinit();
    try t.expectEqualStrings("", try ps.edge(b_user, .{ "root", "a", "lib" }));
    try t.expectEqualStrings("", try ps.edge(deep, .{ "root", "a", "lib" }));
    try t.expectEqualStrings("`root//a:lib` is not visible to `root//bb:near` (run `buck2 uquery --output-attribute visibility root//a:lib` to check the visibility)", try ps.edge(.{ "root", "bb", "near" }, .{ "root", "a", "lib" }));
    // `//...` is every package of its cell.
    try t.expectEqualStrings("", try ps.edge(deep, .{ "root", "a", "cell" }));
    try t.expectEqualStrings("`root//a:cell` is not visible to `other//o:far` (run `buck2 uquery --output-attribute visibility root//a:cell` to check the visibility)", try ps.edge(far, .{ "root", "a", "cell" }));
}

test "visibility: a package pattern holds the targets of that package, not of the packages below it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ps = try Packages.init(arena.allocator(), &files);
    defer ps.deinit();
    try t.expectEqualStrings("", try ps.edge(b_user, .{ "root", "a", "pkgonly" }));
    try t.expectEqualStrings("`root//a:pkgonly` is not visible to `root//b/sub:deep` (run `buck2 uquery --output-attribute visibility root//a:pkgonly` to check the visibility)", try ps.edge(deep, .{ "root", "a", "pkgonly" }));
}

test "visibility: a package file's visibility is the visibility of a target that gives none, and a target's own replaces it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var ps = try Packages.init(arena.allocator(), &files);
    defer ps.deinit();
    try t.expectEqualStrings("", try ps.edge(c_user, .{ "root", "p", "x" }));
    try t.expectEqualStrings("`root//p:x` is not visible to `root//b:user` (run `buck2 uquery --output-attribute visibility root//p:x` to check the visibility)", try ps.edge(b_user, .{ "root", "p", "x" }));
    try t.expectEqualStrings("", try ps.edge(b_user, .{ "root", "p", "y" }));
    try t.expectEqualStrings("`root//p:y` is not visible to `root//c:user` (run `buck2 uquery --output-attribute visibility root//p:y` to check the visibility)", try ps.edge(c_user, .{ "root", "p", "y" }));
}

/// Expects the package `a` of a repository of `files_` to be refused with `message`.
fn refused(files_: []const [2][]const u8, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fs: std.ArrayList([2][]const u8) = .empty;
    try fs.append(a, .{ "rules/defs.bzl", kit.defs_bzl });
    try fs.appendSlice(a, files_);
    try kit.expectRefused(fs.items, .{ .path = "a" }, message);
}

/// Expects the package `a` of a repository of `files_` to be evaluated.
fn accepted(files_: []const [2][]const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fs: std.ArrayList([2][]const u8) = .empty;
    try fs.append(a, .{ "rules/defs.bzl", kit.defs_bzl });
    try fs.appendSlice(a, files_);
    const json = try kit.evaluate(a, fs.items, .{ .path = "a" });
    if (std.mem.startsWith(u8, json, "error: ")) {
        std.debug.print("refused: {s}\n", .{json});
        return error.TestUnexpectedRefusal;
    }
    try kit.sweep(fs.items, .{ .path = "a" }, json);
}

test "within_view: a dependency outside the target's within_view is refused when the target is declared, with Buck2's text" {
    try refused(&.{.{ "a/RULES", load_lib ++ "lib(name = \"x\", deps = [\":y\", \"//c/q:z\", \"//b:y\"], within_view = [\"//c/...\", \"//d:\", \"//e:f\"])\n" }},
        \\checking `within_view` for attribute `deps` of `root//a:x`: Target's `within_view` attribute does not allow dependency `root//b:y`. Allowed dependencies:
        \\  root//c/...
        \\  root//d:
        \\  root//e:f
        \\
    );
    // The package's within_view, when the target gives none; the first attribute in the rule's order (`deps` before `exec`).
    try refused(&.{ .{ "a/RULES.defaults", "package(within_view = [\"//c/...\"])\n" }, .{ "a/RULES", load_lib ++ "lib(name = \"x\", exec = \"//b:t\", deps = [\"//b:d\"])\n" } },
        \\checking `within_view` for attribute `deps` of `root//a:x`: Target's `within_view` attribute does not allow dependency `root//b:d`. Allowed dependencies:
        \\  root//c/...
        \\
    );
    // The label of a source, its sub-target aside.
    try refused(&.{.{ "a/RULES", load_lib ++ "lib(name = \"x\", src_label = \"//b:y[out]\", within_view = [\"//c/...\"])\n" }},
        \\checking `within_view` for attribute `src_label` of `root//a:x`: Target's `within_view` attribute does not allow dependency `root//b:y`. Allowed dependencies:
        \\  root//c/...
        \\
    );
    // The transition a transition_dep's attribute names, before the target.
    try refused(&.{.{ "a/RULES", load_lib ++ "lib(name = \"x\", tr = [\"//c:t\"], within_view = [\"//c/...\"])\n" }},
        \\checking `within_view` for attribute `tr` of `root//a:x`: Target's `within_view` attribute does not allow dependency `root//tr:t`. Allowed dependencies:
        \\  root//c/...
        \\
    );
    // A toolchain dependency other than the attribute's default.
    try refused(&.{.{ "a/RULES", load_lib ++ "lib(name = \"x\", tool = \"//tools:other\", within_view = [\"//c/...\"])\n" }},
        \\checking `within_view` for attribute `tool` of `root//a:x`: Target's `within_view` attribute does not allow dependency `root//tools:other`. Allowed dependencies:
        \\  root//c/...
        \\
    );
    // The view is checked before the name is found registered twice.
    try refused(&.{.{ "a/RULES", load_lib ++ "simple(name = \"x\")\nsimple(name = \"x\", deps = [\"//b:y\"], within_view = [\"//c:\"])\n" }},
        \\checking `within_view` for attribute `deps` of `root//a:x`: Target's `within_view` attribute does not allow dependency `root//b:y`. Allowed dependencies:
        \\  root//c:
        \\
    );
}

test "within_view: a dependency of the target's package, of the attribute's default, or held by within_view is allowed; a label is no dependency" {
    try accepted(&.{.{ "a/RULES", load_lib ++
        \\lib(name = "x", deps = [":y", "//a:z", "//c/q:z"], srcs = [":y"], src_label = "//c:s", tool = "//tools:cc", label = "//b:y",
        \\    tr = ["//c:t"], exec = "//d:e", within_view = ["//c/...", "//tr:t", "//d:e"])
        \\
    }});
    // A view of PUBLIC, given or by an empty list, allows every dependency.
    try accepted(&.{.{ "a/RULES", load_lib ++ "lib(name = \"x\", deps = [\"//b:y\"], within_view = [])\nlib(name = \"w\", deps = [\"//b:y\"], within_view = [\"//c:\", \"PUBLIC\"])\n" }});
}

/// The attribute `v` of the type `ty` (its default `default`) of a target of `root//p` whose `within_view` is `//ok/...`: the text of
/// the first dependency outside the view, or "".
fn outside(a: Allocator, ty: *const AttrType, v: NodeValue, default: ?NodeValue) ![]const u8 {
    const any: AttrType = .any;
    const name_attr = try a.create(attrs.Attr);
    name_attr.* = .{ .ty = &any, .default = null, .doc = "" };
    const at = try a.create(attrs.Attr);
    at.* = .{ .ty = ty, .default = default, .doc = "" };
    const r = try a.create(rule.Rule);
    const spec = try a.dupe(rule.spec.Entry, &.{ .{ .name = "name", .attr = name_attr }, .{ .name = "v", .attr = at } });
    r.* = .{ .impl = .none, .path = "root//r.bzl", .name = "r", .spec = spec, .doc = "", .kind = .normal, .cfg = null, .supports_incoming_transition = false, .uses_plugins = &.{}, .host = undefined, .module = undefined };
    const view: vis.Spec = .{ .list = &.{.{ .recursive = .{ .cell = "root", .path = "ok" } }} };
    const node: rule.Node = .{ .label = .{ .cell = "root", .package = "p", .name = "n" }, .text = "root//p:n", .rule = r, .given = try a.dupe(?NodeValue, &.{ .{ .string = "n" }, v }), .within_view = view };
    const o = vis.outsideView(&node, view) orelse return "";
    try t.expectEqualStrings("v", o.attribute);
    return std.fmt.allocPrint(a, "{s}//{s}:{s}", .{ o.dep.cell, o.dep.package, o.dep.name });
}

fn lv(cell: []const u8, package: []const u8, name: []const u8) nv.LabelValue {
    return .{ .label = .{ .cell = cell, .package = package, .name = name }, .text = "" };
}

const bad = lv("root", "bad", "x");
const good = lv("root", "ok/q", "x");
const mine = lv("root", "p", "y");

test "within_view: every kind of dependency Buck2's traversal reaches is read, at any depth, and nothing else" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const any: AttrType = .any;
    const d_bad: NodeValue = .{ .dep = &.{ .target = bad, .kind = .exec_dep } };
    const d_good: NodeValue = .{ .dep = &.{ .target = good, .kind = .dep } };
    const d_mine: NodeValue = .{ .dep = &.{ .target = mine, .kind = .toolchain_dep } };
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, d_bad, null));
    try t.expectEqualStrings("", try outside(a, &any, d_good, null));
    try t.expectEqualStrings("", try outside(a, &any, d_mine, null));
    // The kinds that name a target, and those that do not.
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .source_label = &bad }, null));
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .plugin_dep = &bad }, null));
    try t.expectEqualStrings("", try outside(a, &any, .{ .label = &bad }, null));
    // An arg names the target of each of its macros that names one (attrs' macros.zig).
    const arg_bad: attrs.macros.Arg = .{ .parts = &.{ .{ .literal = "-x " }, .{ .macro = .{ .what = .{ .unkeyed = "cc" } } }, .{ .macro = .{ .what = .{ .exe = .{ .target = bad, .kind = .exec_dep } } } } }, .text = "-x $(cc)$(exe root//bad:x)" };
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .arg = &arg_bad }, null));
    const arg_good: attrs.macros.Arg = .{ .parts = &.{ .{ .literal = "-x " }, .{ .macro = .{ .what = .{ .location = .{ .target = good, .kind = .dep } } } } }, .text = "-x $(location root//ok/q:x)" };
    try t.expectEqualStrings("", try outside(a, &any, .{ .arg = &arg_good }, null));
    try t.expectEqualStrings("", try outside(a, &any, .none, null));
    // A transition_dep: its own transition first, then its target.
    const tr_own: nv.TransitionDep = .{ .target = good, .transition = bad };
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .transition_dep = &tr_own }, null));
    const tr_target: nv.TransitionDep = .{ .target = bad, .transition = good };
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .transition_dep = &tr_target }, null));
    const tr_none: nv.TransitionDep = .{ .target = good };
    try t.expectEqualStrings("", try outside(a, &any, .{ .transition_dep = &tr_none }, null));
    // A configured_dep: its target first, then its platform (Buck2 traverses the dependency, then the platform as a configuration
    // dependency).
    const bad_y = lv("root", "bad", "y");
    const cd_both: nv.ConfiguredDep = .{ .target = bad, .platform = bad_y };
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .configured_dep = &cd_both }, null));
    const cd_platform: nv.ConfiguredDep = .{ .target = good, .platform = bad_y };
    try t.expectEqualStrings("root//bad:y", try outside(a, &any, .{ .configured_dep = &cd_platform }, null));
    const cd_none: nv.ConfiguredDep = .{ .target = good, .platform = mine };
    try t.expectEqualStrings("", try outside(a, &any, .{ .configured_dep = &cd_none }, null));
    // Containers, each element read in order.
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .list = &.{ d_good, d_bad } }, null));
    try t.expectEqualStrings("", try outside(a, &any, .{ .list = &.{ d_good, d_mine } }, null));
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .tuple = &.{ .{ .string = "s" }, d_bad } }, null));
    try t.expectEqualStrings("", try outside(a, &any, .{ .tuple = &.{d_good} }, null));
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .concat = &.{ d_good, d_bad } }, null));
    try t.expectEqualStrings("", try outside(a, &any, .{ .concat = &.{d_good} }, null));
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .dict = &.{.{ .key = d_bad, .value = .none }} }, null));
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .dict = &.{.{ .key = .{ .string = "k" }, .value = d_bad }} }, null));
    try t.expectEqualStrings("", try outside(a, &any, .{ .dict = &.{.{ .key = .{ .string = "k" }, .value = d_good }} }, null));
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .one_of = .{ .value = &d_bad, .index = 0 } }, null));
    // A select's values and its default are read, its conditions are not.
    const sel_branch: nv.Select = .{ .branches = &.{.{ .condition = "root//bad:cond", .value = d_bad }}, .default = null };
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .select = &sel_branch }, null));
    const sel_default: nv.Select = .{ .branches = &.{.{ .condition = "root//bad:cond", .value = d_good }}, .default = &d_bad };
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, .{ .select = &sel_default }, null));
    const sel_ok: nv.Select = .{ .branches = &.{.{ .condition = "root//bad:cond", .value = d_good }}, .default = &d_good };
    try t.expectEqualStrings("", try outside(a, &any, .{ .select = &sel_ok }, null));
    try t.expectEqualStrings("", try outside(a, &any, .{ .select = &.{ .branches = &.{}, .default = null } }, null));
}

test "within_view: the cfg of a transition_dep's type is read through lists, tuples, dicts, one_of and option" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const any: AttrType = .any;
    const str: AttrType = .string;
    const tr: AttrType = .{ .transition_dep = .{ .cfg = bad.label } };
    const v: NodeValue = .{ .transition_dep = &.{ .target = good } };
    try t.expectEqualStrings("root//bad:x", try outside(a, &tr, v, null));
    const opt: AttrType = .{ .option = &tr };
    const opt2: AttrType = .{ .option = &opt };
    try t.expectEqualStrings("root//bad:x", try outside(a, &opt2, v, null));
    const lst: AttrType = .{ .list = &tr };
    try t.expectEqualStrings("root//bad:x", try outside(a, &lst, .{ .list = &.{v} }, null));
    const tup: AttrType = .{ .tuple = &.{ &str, &tr } };
    try t.expectEqualStrings("root//bad:x", try outside(a, &tup, .{ .tuple = &.{ .{ .string = "s" }, v } }, null));
    // A tuple value longer than its type, or a type of another kind: no cfg is known.
    try t.expectEqualStrings("", try outside(a, &tup, .{ .tuple = &.{ .{ .string = "s" }, .{ .string = "t" }, v } }, null));
    try t.expectEqualStrings("", try outside(a, &str, .{ .tuple = &.{v} }, null));
    try t.expectEqualStrings("", try outside(a, &str, .{ .list = &.{v} }, null));
    try t.expectEqualStrings("", try outside(a, &str, v, null));
    const dct: AttrType = .{ .dict = .{ .key = &str, .value = &tr, .sorted = false } };
    try t.expectEqualStrings("root//bad:x", try outside(a, &dct, .{ .dict = &.{.{ .key = .{ .string = "k" }, .value = v }} }, null));
    try t.expectEqualStrings("", try outside(a, &any, .{ .dict = &.{.{ .key = .{ .string = "k" }, .value = v }} }, null));
    const one: AttrType = .{ .one_of = &.{ &str, &tr } };
    try t.expectEqualStrings("root//bad:x", try outside(a, &one, .{ .one_of = .{ .value = &v, .index = 1 } }, null));
    try t.expectEqualStrings("", try outside(a, &one, .{ .one_of = .{ .value = &v, .index = 2 } }, null));
    try t.expectEqualStrings("", try outside(a, &any, .{ .one_of = .{ .value = &v, .index = 1 } }, null));
    // Containers inside a value whose type is not known: no cfg is known below them.
    const in_list: NodeValue = .{ .list = &.{v} };
    try t.expectEqualStrings("", try outside(a, &str, .{ .list = &.{in_list} }, null));
    try t.expectEqualStrings("", try outside(a, &str, .{ .list = &.{.{ .tuple = &.{v} }} }, null));
    try t.expectEqualStrings("", try outside(a, &str, .{ .list = &.{.{ .dict = &.{.{ .key = v, .value = v }} }} }, null));
    try t.expectEqualStrings("", try outside(a, &str, .{ .list = &.{.{ .one_of = .{ .value = &v, .index = 0 } }} }, null));
}

test "within_view: a dependency the attribute's default names is allowed, its sub-targets aside, and no other" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const any: AttrType = .any;
    const d_bad: NodeValue = .{ .dep = &.{ .target = bad, .kind = .dep } };
    const sub: nv.LabelValue = .{ .label = .{ .cell = "root", .package = "bad", .name = "x", .sub = &.{"s"} }, .text = "" };
    const other = lv("root", "bad", "y");
    try t.expectEqualStrings("", try outside(a, &any, d_bad, .{ .list = &.{.{ .source_label = &sub }} }));
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, d_bad, .{ .list = &.{.{ .label = &bad }} }));
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, d_bad, .{ .dep = &.{ .target = other, .kind = .dep } }));
    try t.expectEqualStrings("root//bad:x", try outside(a, &any, d_bad, .{ .dep = &.{ .target = lv("other", "bad", "x"), .kind = .dep } }));
}

test "visibility: a specification holds PUBLIC or its patterns, extends as Buck2's extend_with, and prints as a node holds it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x: labels.Pattern = .{ .target = .{ .cell = "root", .package = "p", .name = "n", .sub = &.{"s"} } };
    const y: labels.Pattern = .{ .package = .{ .cell = "root", .path = "" } };
    const z: labels.Pattern = .{ .recursive = .{ .cell = "c", .path = "" } };
    const l: vis.Spec = .{ .list = &.{ x, y } };
    try t.expect(vis.build(&.{}, false, .visibility) == .list);
    try t.expect(vis.build(&.{}, false, .within_view) == .public);
    try t.expect(vis.build(&.{x}, true, .visibility) == .public);
    try t.expect((try l.extend(a, .public)) == .public);
    const public: vis.Spec = .public;
    try t.expect((try public.extend(a, l)) == .public);
    const both = try l.extend(a, .{ .list = &.{z} });
    try t.expectEqual(@as(usize, 3), both.list.len);
    var out: std.Io.Writer.Allocating = .init(a);
    try (try both.value(a)).writeDisplay(&out.writer);
    try t.expectEqualStrings("[\"root//p:n[s]\", \"root//:\", \"c//...\"]", out.written());
    try t.expect((try public.value(a)).eql(vis.public_list));
    try t.expect(both.matches(.{ .cell = "c", .package = "any/where", .name = "n" }));
    try t.expect(!vis.Spec.nothing.matches(.{ .cell = "c", .package = "", .name = "n" }));
}
