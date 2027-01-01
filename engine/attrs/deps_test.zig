//! Properties of the dependency kinds beyond one case of cases.tsv (deps.zig): a relative label is the absolute one, an unknown cell is
//! named, a missing source is refused, `exec_dep` and `dep` differ in the node, `toolchain_dep` keeps its kind, each path a source check
//! reads is read once and through the recording tree, a tree that cannot be read is named, a value read with no labels is refused, the
//! kinds a later part of the engine cannot read yet say so, `attrs.dep` keeps its plugin kinds, `configuration_label` is a `dep`, and the
//! namespace stops cleanly when an allocation is refused.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const kit = @import("kit_test.zig");
const attrs = @import("attrs.zig");
const eval = @import("starlark_eval");

test "dep given a relative label resolves to the same label as the absolute form" {
    try kit.expectRuns(
        \\a = attrs.dep()
        \\assert_eq(coerced(a, ":lib"), coerced(a, "//foo:lib"))
        \\assert_eq(coerced(a, ":lib"), coerced(a, "root//foo:lib"))
        \\assert_eq(canonical(a, ":lib[out]"), canonical(a, "@root//foo:lib[out]"))
        \\assert_eq(same(a, ":lib", a, "//foo:lib"), True)
        \\assert_eq(same(a, ":lib", a, "//foo:other"), False)
        \\assert_eq(same(a, ":lib", attrs.dep(providers = [RunInfo]), ":lib"), False)
    );
}

test "unknown cell refused with the cell name" {
    try kit.expectError(
        \\coerced(attrs.dep(), "nope//a:b")
    , "Error coercing \"nope//a:b\": Error parsing target pattern `nope//a:b`: unknown cell alias: `nope`. In cell `root`, known aliases are: `nested, o, other, root`");
}

test "source missing refused" {
    try kit.expectError(
        \\coerced(attrs.source(), "missing.c")
    , "Error coercing \"missing.c\": Coercing `missing.c` as a source: Source file `missing.c` does not exist as a member of package `root//foo`.");
}

test "in a package whose missing sources are kept, a source the tree holds nothing at is the value it is where the tree holds it" {
    try kit.expectRuns(
        \\s = attrs.source()
        \\assert_eq(partial(s, "a.c"), canonical(s, "a.c"))
        \\assert_eq(partial(s, "gone/x.c"), 'source("root", "foo", "gone/x.c")')
        \\assert_eq(partial(attrs.list(s), ["a.c", "gone.c"]), '[source("root", "foo", "a.c"), source("root", "foo", "gone.c")]')
    );
    // What is there and is no source of the package is refused all the same.
    try kit.expectError(
        \\partial(attrs.source(), "sub/s.c")
    , "Error coercing \"sub/s.c\": Coercing `sub/s.c` as a source: Source file `sub/s.c` does not exist as a member of package `root//foo`.");
    try kit.expectError(
        \\partial(attrs.source(), "dir")
    , "Error coercing \"dir\": Coercing `dir` as a source: Expected file, but got a directory for path `dir` in package `root//foo`.");
}

test "in a package whose missing sources are kept, one_of takes an alternative that needs none first" {
    try kit.expectRuns(
        \\either = attrs.one_of(attrs.source(), attrs.string())
        \\assert_eq(partial(either, "a word"), canonical(either, "a word"))
        \\assert_eq(partial(either, "a.c"), canonical(either, "a.c"))
        \\only = attrs.one_of(attrs.source(), attrs.int())
        \\assert_eq(partial(only, "gone.c"), 'one_of(0, source("root", "foo", "gone.c"))')
        \\assert_eq(partial(attrs.one_of(attrs.int(), only), "gone.c"), 'one_of(1, one_of(0, source("root", "foo", "gone.c")))')
    );
    try kit.expectError(
        \\partial(attrs.one_of(attrs.int(), attrs.bool()), "x")
    , "Error coercing \"x\": one_of fails, the errors against each alternative in turn were:\nExpected `int`, but got `string (repr: \"x\")`\nExpected `bool`, but got `string (repr: \"x\")`");
}

test "exec_dep and dep differ in the node (flag kept)" {
    try kit.expectRuns(
        \\assert_eq(repr(attrs.exec_dep()), repr(attrs.dep()))
        \\assert_eq(coerced(attrs.exec_dep(), ":t"), coerced(attrs.dep(), ":t"))
        \\assert_eq(same(attrs.exec_dep(), ":t", attrs.dep(), ":t"), False)
        \\assert_eq(same(attrs.exec_dep(), ":t", attrs.exec_dep(), "//foo:t"), True)
        \\assert_eq(canonical(attrs.exec_dep(), ":t"), 'exec_dep("root//foo:t")')
        \\assert_eq(canonical(attrs.dep(), ":t"), 'dep("root//foo:t")')
    );
}

test "configuration_label is a dependency with no providers and no default, as Buck2 makes it" {
    try kit.expectRuns(
        \\assert_eq(repr(attrs.configuration_label(doc = "the platform")), repr(attrs.dep()))
        \\assert_eq(canonical(attrs.configuration_label(), ":t"), 'dep("root//foo:t")')
    );
    try kit.expectError("attrs.configuration_label(default = \":t\")", "attrs.configuration_label: unexpected keyword argument \"default\"");
}

test "configured_dep is a type of its own: a dependency, a sub-target too, and the target of the platform it is built for, shown as Buck2 shows them" {
    try kit.expectRuns(
        \\cd = attrs.configured_dep(providers = [RunInfo], default = ("//foo:t", "//p:p"))
        \\assert_eq(repr(cd), 'attrs.configured_dep(default=(root//foo:t, root//p:p))')
        \\assert_eq(repr(attrs.configured_dep()), 'attrs.configured_dep()')
        \\assert_eq(repr(attrs.list(attrs.configured_dep(), default = [])), 'attrs.list(attrs.configured_dep(), default=[])')
        \\assert_eq(repr(attrs.option(attrs.configured_dep(), default = None)), 'attrs.option(attrs.configured_dep(), default=None)')
        \\assert_eq(coerced(attrs.configured_dep(), (":t[s]", "@o//p:p")), '(root//foo:t[s], other//p:p)')
        \\assert_eq(canonical(attrs.configured_dep(), (":t", ":p")), 'configured_dep("root//foo:t", "root//foo:p")')
        \\assert_eq(canonical(cd, (":t", ":p")), 'configured_dep("root//foo:t", "root//foo:p", providers = [("", "RunInfo")])')
    );
}

test "configured_dep takes a tuple of two strings alone, the dependency a label and the platform a target with no sub-target, refused with Buck2's texts" {
    try kit.expectError("coerced(attrs.configured_dep(), \":t\")", "Error coercing \":t\": Expected `(str, str)`, but got `string (repr: \":t\")`");
    try kit.expectError("coerced(attrs.configured_dep(), [\":t\", \":p\"])", "Error coercing [\":t\", \":p\"]: Expected `(str, str)`, but got `list (repr: [\":t\", \":p\"])`");
    try kit.expectError("coerced(attrs.configured_dep(), (\":t\",))", "Error coercing (\":t\",): Expected `(str, str)`, but got `tuple (repr: (\":t\",))`");
    try kit.expectError("coerced(attrs.configured_dep(), (\":t\", \":p\", \":q\"))", "Error coercing (\":t\", \":p\", \":q\"): Expected `(str, str)`, but got `tuple (repr: (\":t\", \":p\", \":q\"))`");
    try kit.expectError("coerced(attrs.configured_dep(), (\":t\", 1))", "Error coercing (\":t\", 1): Expected `(str, str)`, but got `tuple (repr: (\":t\", 1))`");
    try kit.expectError("coerced(attrs.configured_dep(), (1, \":p\"))", "Error coercing (1, \":p\"): Expected `(str, str)`, but got `tuple (repr: (1, \":p\"))`");
    try kit.expectError("coerced(attrs.configured_dep(), (\"//foo:\", \":p\"))", "Error coercing (\"//foo:\", \":p\"): Expected a label, got the pattern `//foo:`.");
    try kit.expectError("coerced(attrs.configured_dep(), (\":t\", \"//foo/...\"))", "Error coercing (\":t\", \"//foo/...\"): Expected a label, got the pattern `//foo/...`.");
    try kit.expectError("coerced(attrs.configured_dep(), (\":t\", \":p[s]\"))", "Error coercing (\":t\", \":p[s]\"): Expected target label without name. Got `:p[s]`");
    try kit.expectError("attrs.configured_dep(default = \":t\")", "Error coercing attribute default: Error coercing \":t\": Expected `(str, str)`, but got `string (repr: \":t\")`");
}

test "toolchain_dep records the toolchain marker" {
    try kit.expectRuns(
        \\tc = attrs.toolchain_dep(providers = [RunInfo])
        \\assert_eq(canonical(tc, "//tc:cc"), 'toolchain_dep("root//tc:cc", providers = [("", "RunInfo")])')
        \\assert_eq(same(tc, "//tc:cc", attrs.exec_dep(providers = [RunInfo]), "//tc:cc"), False)
        \\assert_eq(same(tc, "//tc:cc", attrs.toolchain_dep(providers = [RunInfo]), "//tc:cc"), True)
    );
}

test "the validity set holds each source file once" {
    try kit.expectRuns(
        \\srcs = attrs.list(attrs.source())
        \\coerced(srcs, ["a.c", "a.c", "./a.c", "dir/x.c"])
        \\target(srcs, ["a.c", "b.c", "dir/x.c"])
        \\assert_eq(records(), [
        \\    "stat foo/a.c",
        \\    "stat foo/dir/RULES failed not_found",
        \\    "stat foo/dir/x.c",
        \\    "stat foo/b.c",
        \\])
    );
}

test "an allowed directory lists each directory below it once, and a source in it is then read once more by stat only" {
    try kit.expectRuns(
        \\d = attrs.source(allow_directory = True)
        \\assert_eq(canonical(d, "dir"), 'source_dir("root", "foo", "dir", ["dir/x.c", "dir/y/z.c"])')
        \\coerced(d, "dir/")
        \\coerced(attrs.source(), "dir/y/z.c")
        \\assert_eq(records(), [
        \\    "stat foo/dir",
        \\    "stat foo/dir/RULES failed not_found",
        \\    "list foo/dir",
        \\    "stat foo/dir/y/RULES failed not_found",
        \\    "list foo/dir/y",
        \\    "stat foo/dir/y/z.c",
        \\])
    );
}

test "attrs.dep records the plugin kinds of pulls_plugins and of pulls_and_pushes_plugins, each in the order given" {
    try kit.expectRuns(
        \\lint = ("root//lint/defs.bzl", "LintPlugin")
        \\macro = ("root//foo/defs.bzl", "RustProcMacro")
        \\assert_eq(plugins(attrs.dep(pulls_plugins = [RustProcMacro], pulls_and_pushes_plugins = (LintPlugin, RustProcMacro))), ([macro], [lint, macro]))
        \\assert_eq(plugins(attrs.dep(pulls_plugins = (LintPlugin, RustProcMacro), pulls_and_pushes_plugins = [RustProcMacro, LintPlugin])), ([lint, macro], [macro, lint]))
        \\assert_eq(plugins(attrs.dep(pulls_and_pushes_plugins = [LintPlugin], default = "//d:d")), ([], [lint]))
        \\assert_eq(plugins(attrs.dep(pulls_plugins = [LintPlugin])), ([lint], []))
        \\assert_eq(plugins(attrs.dep()), ([], []))
    );
    try kit.expectError(
        \\plugins(attrs.label())
    , "kit: not an attrs.dep attribute");
}

test "attrs.dep pulls a kind of pulls_plugins only, pushes one of pulls_and_pushes_plugins (both: pushed), and every kind under plugins.All" {
    try kit.expectRuns(
        \\d = attrs.dep(pulls_plugins = [RustProcMacro, LintPlugin], pulls_and_pushes_plugins = [LintPlugin])
        \\assert_eq([pulled(d, RustProcMacro), pulled(d, LintPlugin)], [False, True])
        \\assert_eq([pulled(attrs.dep(), LintPlugin), pulled(attrs.dep(pulls_plugins = [RustProcMacro]), LintPlugin)], [None, None])
        \\all = attrs.dep(pulls_plugins = [RustProcMacro], pulls_and_pushes_plugins = ALL)
        \\assert_eq([pulled(all, RustProcMacro), pulled(all, LintPlugin)], [True, True])
        \\assert_eq(plugins(all), ([], []))
        \\assert_eq(repr(all), "attrs.dep()")
    );
    // `plugins.All` is no list: `pulls_plugins` refuses it, and a kind not yet named is refused wherever a kind is read.
    try kit.expectError("attrs.dep(pulls_plugins = ALL)", "Type of parameter `pulls_plugins` doesn't match, expected `list[PluginKind] | tuple[PluginKind, ...]`, actual `AllPlugins (repr: <all_plugins>)`");
    try kit.expectError("attrs.dep(pulls_plugins = [LintPlugin], pulls_and_pushes_plugins = 1)", "Type of parameter `pulls_and_pushes_plugins` doesn't match, expected `list[PluginKind] | tuple[PluginKind, ...] | AllPlugins`, actual `int (repr: 1)`");
    try kit.expectError("attrs.dep(pulls_plugins = [Unbound])", "Plugin kind has not yet been assigned to a global");
    try kit.expectError("attrs.dep(pulls_and_pushes_plugins = (LintPlugin, Unbound))", "Plugin kind has not yet been assigned to a global");
    try kit.expectError("attrs.plugin_dep(kind = Unbound)", "Plugin kind has not yet been assigned to a global");
}

test "a source that is a label reads no file of the tree" {
    try kit.expectRuns(
        \\coerced(attrs.source(), ":gen")
        \\coerced(attrs.source(), "//foo:gen")
        \\assert_eq(records(), [])
    );
}

/// A tree that answers as the memory tree does, except that the stat of `foo/b.c` and the listing of `foo/dir` fail as unreadable.
const Unreadable = struct {
    inner: tree.Tree,

    fn wrap(a: Allocator, inner: tree.Tree) Allocator.Error!tree.Tree {
        const self = try a.create(Unreadable);
        self.* = .{ .inner = inner };
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: tree.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    fn of(ptr: *anyopaque) *Unreadable {
        return @ptrCast(@alignCast(ptr));
    }

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        return of(ptr).inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        if (std.mem.eql(u8, path, "foo/dir")) return tree.fail(a, failure, .unreadable, path, &.{ "`", path, "` cannot be listed: permission denied" });
        return of(ptr).inner.list(a, path, failure);
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        if (std.mem.eql(u8, path, "foo/b.c")) return tree.fail(a, failure, .unreadable, path, &.{ "`", path, "` cannot be stat-ed: permission denied" });
        return of(ptr).inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        return of(ptr).inner.digest(a, path, failure);
    }
};

test "a source the tree cannot read is refused with the tree's message, and the failed call is in the validity set" {
    try kit.expectRunsIn(
        \\assert_eq(each_refused(attrs.source(), "b.c"), "Error coercing attribute `x` of type `attrs.source()`: Error coercing \"b.c\": Coercing `b.c` as a source: Source file `b.c` of package `root//foo` cannot be read: `foo/b.c` cannot be stat-ed: permission denied")
        \\assert_eq(each_refused(attrs.source(allow_directory = True), "dir"), "Error coercing attribute `x` of type `attrs.source()`: Error coercing \"dir\": Coercing `dir` as a source: Source file `dir` of package `root//foo` cannot be read: `foo/dir` cannot be listed: permission denied")
        \\assert_eq(records()[-1], "list foo/dir failed unreadable")
        \\assert_eq(coerced(attrs.source(), "a.c"), '"root//foo/a.c"')
    , Unreadable.wrap);
}

test "each allocation of a dependency coercion refused stops it with out of memory: labels, sources, directories and refusals" {
    try kit.expectRuns(
        \\assert_eq(each_refused(attrs.dep(providers = [RunInfo]), "@o//x:y[s]"), '"other//x:y[s]"')
        \\assert_eq(each_refused(attrs.transition_dep(), (":a", ":t")), "root//foo:a")
        \\assert_eq(each_refused(attrs.configured_dep(providers = [RunInfo]), (":a[s]", "@o//p:p")), "(root//foo:a[s], other//p:p)")
        \\assert_eq(each_refused(attrs.configured_dep(), (":a", ":p[s]")), "Error coercing attribute `x` of type `attrs.configured_dep()`: Error coercing (\":a\", \":p[s]\"): Expected target label without name. Got `:p[s]`")
        \\assert_eq(each_refused(attrs.source(allow_directory = True), "dir"), '"root//foo/dir"')
        \\assert_eq(each_refused(attrs.source(), "./dir/y/z.c"), '"root//foo/dir/y/z.c"')
        \\assert_eq(each_refused(attrs.source(), ":gen"), '"root//foo:gen"')
        \\assert_eq(each_refused(attrs.list(attrs.label()), [":x"]), '["root//foo:x"]')
        \\assert_eq(each_refused(attrs.plugin_dep(kind = RustProcMacro), ":m"), '"root//foo:m"')
        \\assert_eq(each_refused(attrs.arg(), "$(exe :t)"), '"$(exe root//foo:t)"')
        \\assert_eq(each_refused(attrs.query(), "deps(:x)"), '"deps(root//foo:x)"')
        \\assert_eq(each_refused(attrs.source(), "missing.c"), "Error coercing attribute `x` of type `attrs.source()`: Error coercing \"missing.c\": Coercing `missing.c` as a source: Source file `missing.c` does not exist as a member of package `root//foo`.")
        \\assert_eq(each_refused(attrs.source(allow_directory = True), "wide"), "Error coercing attribute `x` of type `attrs.source()`: Error coercing \"wide\": Coercing `wide` as a source: Directory `wide` of package `root//foo` may not cover any subpackages, but includes subpackage `wide/inner`.")
        \\assert_eq(each_refused(attrs.source(), "nope//x:y.c"), "Error coercing attribute `x` of type `attrs.source()`: Error coercing \"nope//x:y.c\": Couldn't coerce `nope//x:y.c` as a source.\n  Error when treated as a target: Error parsing target pattern `nope//x:y.c`: unknown cell alias: `nope`. In cell `root`, known aliases are: `nested, o, other, root`\n  Error when treated as a path: Relative path contains an empty path component: `nope//x:y.c`")
        \\assert_eq(each_refused(attrs.dep(), "//foo/..."), "Error coercing attribute `x` of type `attrs.dep()`: Error coercing \"//foo/...\": Expected a label, got the pattern `//foo/...`.")
        \\assert_eq(each_refused(attrs.plugin_dep(kind = RustProcMacro), ":m[s]"), "Error coercing attribute `x` of type `attrs.plugin_dep()`: Error coercing \":m[s]\": Expected target label without name. Got `:m[s]`")
    );
}

test "a dependency value coerced with no labels is refused, and so is a source" {
    try kit.expectError(
        \\bare(attrs.dep(), ":a")
    , "Error coercing \":a\": A label is read only where its cell is known, and this coercion has none");
    try kit.expectError(
        \\bare(attrs.source(), "a.c")
    , "Error coercing \"a.c\": Coercing `a.c` as a source: A label is read only where its cell is known, and this coercion has none");
}

test "equal dependency values hash alike, and values of different kinds or parts are not equal" {
    try kit.expectRuns(
        \\s = attrs.source()
        \\d = attrs.source(allow_directory = True)
        \\assert_eq(same(s, "a.c", s, "./a.c"), True)
        \\assert_eq(same(s, "a.c", s, "b.c"), False)
        \\assert_eq(same(d, "dir", d, "dir/"), True)
        \\assert_eq(same(d, "dir", d, "dir/y"), False)
        \\assert_eq(same(d, "dir/y", s, "dir/y/z.c"), False)
        \\assert_eq(same(s, "dir/y/z.c", d, "dir/y"), False)
        \\assert_eq(same(d, "empty", d, "dir"), False)
        \\assert_eq(same(s, ":gen", attrs.label(), ":gen"), False)
        \\assert_eq(same(s, ":gen", s, "//foo:gen"), True)
        \\assert_eq(same(attrs.label(), ":x", attrs.label(), ":y"), False)
        \\assert_eq(same(attrs.plugin_dep(kind = RustProcMacro), ":m", attrs.plugin_dep(kind = RustProcMacro), "//foo:m"), True)
        \\assert_eq(same(attrs.arg(), "a", attrs.arg(), "a"), True)
        \\assert_eq(same(attrs.arg(), ":a", attrs.query(), ":a"), False)
        \\assert_eq(same(attrs.query(), ":a", attrs.query(), ":b"), False)
        \\t = attrs.transition_dep()
        \\assert_eq(same(t, (":a", ":t"), t, ("//foo:a", "//foo:t")), True)
        \\assert_eq(same(t, (":a", ":t"), t, (":a", ":u")), False)
        \\assert_eq(same(t, (":a", ":t"), t, (":b", ":t")), False)
        \\assert_eq(same(t, (":a", ":t"), attrs.transition_dep(cfg = "//c:t"), ":a"), False)
        \\assert_eq(same(attrs.transition_dep(cfg = "//c:t"), ":a", t, (":a", ":t")), False)
        \\assert_eq(same(attrs.transition_dep(cfg = "//c:t"), ":a", attrs.transition_dep(cfg = "//c:u"), ":a"), True)
        \\assert_eq(same(t, (":a", ":t"), attrs.transition_dep(providers = [RunInfo]), (":a", ":t")), False)
        \\c = attrs.configured_dep()
        \\assert_eq(same(c, (":a", ":p"), c, ("//foo:a", "//foo:p")), True)
        \\assert_eq(same(c, (":a", ":p"), c, (":a", ":q")), False)
        \\assert_eq(same(c, (":a", ":p"), c, (":b", ":p")), False)
        \\assert_eq(same(c, (":a", ":p"), attrs.configured_dep(providers = [RunInfo]), (":a", ":p")), False)
        \\assert_eq(same(c, (":a", ":p"), t, (":a", ":p")), False)
        \\assert_eq(same(c, (":a", ":p"), attrs.tuple(attrs.dep(), attrs.label()), (":a", ":p")), False)
        \\assert_eq(same(attrs.dep(providers = [RunInfo]), ":a", attrs.dep(providers = [FooInfo]), ":a"), False)
        \\assert_eq(same(attrs.dep(providers = [RunInfo]), ":a", attrs.dep(providers = [RunInfo]), ":a"), True)
    );
}

test "a dependency inside the default of a container is read in the cell of the file that makes the attribute" {
    try kit.expectRuns(
        \\assert_eq(repr(attrs.list(attrs.dep(), default = ["//a:a", "@o//b:c"])), 'attrs.list(attrs.dep(), default=["root//a:a", "other//b:c"])')
        \\assert_eq(repr(attrs.option(attrs.label(), default = None)), "attrs.option(attrs.label(), default=None)")
        \\assert_eq(repr(attrs.one_of(attrs.int(), attrs.dep(), default = "//d:d")), 'attrs.one_of(attrs.int(), attrs.dep(), default="root//d:d")')
        \\assert_eq(repr(attrs.tuple(attrs.label(), attrs.arg(), default = ("//x:y", "a"))), 'attrs.tuple(attrs.label(), attrs.arg(), default=("root//x:y", "a"))')
        \\assert_eq(repr(attrs.dict(attrs.string(), attrs.exec_dep(), default = {"k": "o//t:t"})), 'attrs.dict(attrs.string(), attrs.dep(), sorted=False, default={"k": "other//t:t"})')
    );
    try kit.expectError(
        \\attrs.list(attrs.source(), default = ["a.c"])
    , "Error coercing attribute default: Error coercing [\"a.c\"]: Error coercing \"a.c\": Coercing `a.c` as a source: Expected a package: `a.c` can only be specified in a build file.");
}

test "the environment the constructors are bound to shows as attrs" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const f = try kit.Fixture.init(arena.allocator(), null);
    const p = try attrs.namespace.predeclared(arena.allocator(), &f.env);
    const ns = p.values[0].structure;
    var at: usize = 0;
    while (!std.mem.eql(u8, ns.names[at], "dep")) at += 1;
    const dep = ns.values[at];
    var w: std.Io.Writer.Allocating = .init(arena.allocator());
    try eval.value.writeRepr(&w.writer, dep.bound.receiver, 0);
    try std.testing.expectEqualStrings("attrs", w.written());
    w.clearRetainingCapacity();
    try eval.value.writeRepr(&w.writer, dep, 0);
    try std.testing.expectEqualStrings("<built-in method dep of attrs value>", w.written());
}

test "the namespace made with each of its allocations refused stops with out of memory" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const f = try kit.Fixture.init(arena.allocator(), null);
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = k });
        const got = attrs.namespace.predeclared(failing.allocator(), &f.env);
        if (!failing.has_induced_failure) {
            _ = try got;
            break;
        }
        try std.testing.expectError(error.OutOfMemory, got);
    }
    try std.testing.expectEqual(@as(usize, attrs.namespace.names.len + 3), k);
}

test "configuration_label and configured_dep refuse a doc that is no string, a providers that is no sequence and an argument they do not take" {
    try kit.expectError("attrs.configuration_label(doc = 1)", "Type of parameter `doc` doesn't match, expected `str`, actual `int (repr: 1)`");
    try kit.expectError("attrs.configured_dep(nope = 1)", "attrs.configured_dep: unexpected keyword argument \"nope\"");
    try kit.expectError("attrs.configured_dep(providers = 1)", "Type of parameter `providers` doesn't match, expected `list | tuple`, actual `int (repr: 1)`");
    try kit.expectError("attrs.configured_dep(doc = 1)", "Type of parameter `doc` doesn't match, expected `str`, actual `int (repr: 1)`");
}

test "an environment that gives no plugins.All reads no value as it" {
    const env: attrs.Env = .{ .resolver = undefined, .provider = undefined, .plugin_kind = undefined };
    try std.testing.expect(!env.all_plugins(.none));
    try std.testing.expect(!env.all_plugins(.{ .string = "All" }));
}
