//! `npm_modules` (rules/npm/defs.bzl) built end to end, as the engine builds it: the BUCK file evaluated (its lockfile read by
//! `npm_lock`), the target configured and analysed, and each action it registered run in order by the executor over a store in memory,
//! a download fetched from the fixture's tarballs (testdata/npm/tarballs) by a fetcher that checks its pin. The fixture lockfile
//! (testdata/npm/package-lock.json) has nested paths, an alias, a bundled package, a scoped package, one version at two paths, bins of
//! one name in one directory, a bin naming a file its package lacks, and files of modes 0644, 0600, 0700 and 0755; testdata/npm/tree.txt
//! is the tree `npm ci --ignore-scripts` made for it (docs/design/npm-from-package-lock.md, section 10, step 6). The workspace fixture
//! (testdata/npm/workspace) has two members, one scoped, each linked at `node_modules/<name>`, and a member's own nested package; its
//! tree.txt is the tree `npm ci --ignore-scripts` made for it, below node_modules directories (step 9). The platform choice (section 4,
//! Platforms) is built for the platforms of a fixture buildrules//platforms, from a lockfile of packages for darwin, for linux with each
//! C library, and for every platform.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const anon = @import("anon");
const analysis = @import("analysis");
const actions = @import("actions");
const record = actions.record;
const store = @import("store");
const ac = store.ac_record;
const tstr = store.tstr;
const executor = @import("executor.zig");
const kit = @import("kit_test.zig");
const anon_kit = @import("anon_kit_test.zig");
const scripts_kit = @import("npm_scripts_test.zig");
const t = std.testing;

const rules_src =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\buildrules = "buildrules"
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\linux = "root//cfg:linux"
    \\
;

const web_build =
    \\load("@buildrules//rules/npm:defs.bzl", "npm_modules")
    \\
    \\npm_modules(name = "modules", lockfile = "package-lock.json")
    \\
;

/// The fixture's tarballs, by the name each has below the registry's `<name>/-/`.
const tarballs = [_][]const u8{
    "alpha-1.0.0.tgz",
    "beta-1.0.0.tgz",
    "beta-2.0.0.tgz",
    "beta-2.0.1.tgz",
    "delta-1.0.0.tgz",
    "epsilon-1.0.0.tgz",
    "eta-1.0.0.tgz",
};

/// A file of the tests' data directory (BUILDRULES_TEST_WORK; engine/job/BUCK stages the fixture below `npm/`).
fn data(a: Allocator, path: []const u8) ![]const u8 {
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, "npm", path }), 1 << 20);
}

/// The globals of the tests: anon_kit's configuration rules, and `config_setting`, which the platform choice of rules/npm selects by.
const prelude_bzl = anon_kit.prelude_bzl ++
    \\config_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConstraintValueInfo]), default = []),
    \\    "values": attrs.dict(attrs.string(), attrs.string(), default = {}),
    \\})
    \\
;

/// buildrules//platforms as the platform choice of rules/npm reads it (platforms/BUCK): the OS and CPU in this package's values and in a
/// second vocabulary that stands for the prelude's, the three config settings of each (OS, CPU) pair, and a platform of each pair, and
/// `prelude_linux_x86_64`, linux x86_64 stated in the second vocabulary only.
const platforms_build =
    \\constraint_setting(name = "os")
    \\constraint_setting(name = "cpu")
    \\constraint_setting(name = "prelude_os")
    \\constraint_setting(name = "prelude_cpu")
    \\[constraint_value(name = v, constraint_setting = ":os", visibility = ["PUBLIC"]) for v in ["linux", "macos"]]
    \\[constraint_value(name = v, constraint_setting = ":cpu", visibility = ["PUBLIC"]) for v in ["x86_64", "aarch64"]]
    \\[constraint_value(name = "prelude_" + v, constraint_setting = ":prelude_os", visibility = ["PUBLIC"]) for v in ["linux", "macos"]]
    \\[constraint_value(name = "prelude_" + v, constraint_setting = ":prelude_cpu", visibility = ["PUBLIC"]) for v in ["x86_64", "aarch64"]]
    \\[
    \\    [
    \\        config_setting(name = "is_" + os + "_" + cpu, constraint_values = [":" + os, ":" + cpu], visibility = ["PUBLIC"]),
    \\        config_setting(name = "is_prelude_" + os + "_" + cpu, constraint_values = [":prelude_" + os, ":prelude_" + cpu], visibility = ["PUBLIC"]),
    \\        config_setting(name = "is_both_" + os + "_" + cpu, constraint_values = [":" + os, ":" + cpu, ":prelude_" + os, ":prelude_" + cpu], visibility = ["PUBLIC"]),
    \\        platform(name = os + "_" + cpu, constraint_values = [":" + os, ":" + cpu], visibility = ["PUBLIC"]),
    \\    ]
    \\    for os, cpu in [("linux", "x86_64"), ("linux", "aarch64"), ("macos", "aarch64")]
    \\]
    \\platform(name = "prelude_linux_x86_64", constraint_values = [":prelude_linux", ":prelude_x86_64"], visibility = ["PUBLIC"])
    \\
;

/// The platform the tests configure their targets for unless they name one: it states no OS and CPU of buildrules//platforms.
const linux = "//cfg:linux";

/// A repository in memory holding `rules/npm/defs.bzl` in the cell `buildrules`, and the package `web` with `lock` as its
/// package-lock.json; its targets configured for `//cfg:linux`.
const Repo = struct {
    a: Allocator,
    mem: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    graph: config.Graph,
    targets: config.configured.Targets,
    cfg: *config.Configuration,

    fn init(r: *Repo, a: Allocator, lock: []const u8) !void {
        return r.initWith(a, lock, web_build, &.{}, linux);
    }

    /// `init`, `build` as web/RULES and the files `more` (path, bytes) added, its targets configured for the platform `platform`.
    fn initWith(r: *Repo, a: Allocator, lock: []const u8, build_text: []const u8, more: []const [2][]const u8, platform: []const u8) !void {
        r.* = .{ .a = a, .mem = try tree.MemTree.init(a), .rules = try a.create(rules_toml.Rules), .resolver = try a.create(labels.Resolver), .graph = undefined, .targets = undefined, .cfg = try a.create(config.Configuration) };
        try r.mem.addFile("RULES.toml", rules_src);
        try r.mem.addFile("prelude/prelude.bzl", prelude_bzl);
        try r.mem.addFile("buildrules/platforms/RULES", platforms_build);
        try r.mem.addFile("cfg/RULES", anon_kit.cfg_build);
        try r.mem.addFile("buildrules/rules/npm/defs.bzl", try data(a, "defs.bzl"));
        try r.mem.addFile("web/RULES", build_text);
        try r.mem.addFile("web/package-lock.json", lock);
        try r.mem.addFile("buildrules/rules/npm/RULES", node_build);
        try r.mem.addFile("buildrules/rules/npm/fixture.bzl", node_bzl);
        for (more) |f| try r.mem.addFile(f[0], f[1]);
        var refusal: rules_toml.Refusal = .{};
        r.rules.* = try rules_toml.load(a, "RULES.toml", rules_src, &refusal);
        var lf: labels.Failure = .{};
        r.resolver.* = try labels.Resolver.init(a, r.rules, &lf);
        r.graph = config.Graph.init(a, .{ .gpa = a, .rules = r.rules, .resolver = r.resolver, .repository = r.mem.tree(), .natives = try anon.natives(a) });
        r.targets = config.configured.Targets.init(&r.graph);
        const l = try r.resolver.label(a, platform, .absolute, .{ .cell = "root" }, &lf);
        r.cfg.* = config.platform.configurationOf(&r.graph, l) catch |e| return r.said(e);
    }

    /// `e`, the graph's message printed first when it refused.
    fn said(r: *Repo, e: anyerror) anyerror {
        if (e == error.Refused) std.debug.print("{s}\n", .{r.graph.message});
        return e;
    }

    /// The target `//web:modules`, configured for the repository's platform.
    fn node(r: *Repo) !*const config.configured.Node {
        var lf: labels.Failure = .{};
        const n = r.graph.node(try r.resolver.label(r.a, "//web:modules", .absolute, .{ .cell = "root" }, &lf)) catch |e| return e;
        return (r.targets.requested(n, r.cfg, .named) catch |e| return r.said(e)).?;
    }
};

/// The node of the tests, `buildrules//rules/npm:node`: a directory holding `bin/node` and `lib/` with a library, as rules/npm/node.bzl's
/// `npm_node` gives.
const node_bzl =
    \\def _impl(ctx):
    \\    files = {p: ctx.actions.write(p.replace("/", "_"), "ELF", is_executable = True) for p in ctx.attrs.files}
    \\    return [DefaultInfo(default_output = ctx.actions.copied_dir("out", files))]
    \\
    \\node_fixture = rule(impl = _impl, attrs = {"files": attrs.list(attrs.string())})
    \\
;

const node_build =
    \\load(":fixture.bzl", "node_fixture")
    \\
    \\node_fixture(name = "node", files = ["bin/node", "lib/libstdc++.so.6"], visibility = ["PUBLIC"])
    \\
;

/// The analyses of a target's dependencies, by label.
const Analysed = struct {
    deps: []const Dep = &.{},

    const Dep = struct { node: *const config.configured.Node, collection: *const analysis.Collection, records: []const record.Record };

    fn get(ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
        const h: *Analysed = @ptrCast(@alignCast(ctx));
        for (h.deps) |d| if (d.node.label.label.eql(l.label)) return d.collection;
        return null;
    }
};

/// The analysis of `n`, each of its dependencies analysed first.
fn analyseNode(a: Allocator, n: *const config.configured.Node) !Analysed.Dep {
    const deps = try a.alloc(Analysed.Dep, n.deps.len);
    for (n.deps, deps) |d, *x| x.* = try analyseNode(a, d);
    const held = try a.create(Analysed);
    held.* = .{ .deps = deps };
    const o = try a.create(analysis.Outputs);
    o.* = try analysis.Outputs.init(a, n.label);
    const x = try actions.Actions.make(a, o, anon_kit.options);
    var failure: analysis.Failure = .{};
    const c = analysis.run(a, .{ .node = n, .deps = .{ .ctx = held, .get = Analysed.get }, .actions = x.value(), .outputs = o, .finish = x.finishHook() }, &failure) catch |e| {
        std.debug.print("analysis: {s}\n", .{failure.rendered});
        return e;
    };
    return .{ .node = n, .collection = c, .records = x.records };
}

/// The records of the actions the analysis of `//web:modules` registered, in their order.
fn analyse(a: Allocator, r: *Repo) ![]const record.Record {
    return (try analyseNode(a, try r.node())).records;
}

/// The registry of the tests: each tarball of the fixture, and each of `more`, by the last name of its URL. A download's bytes must have
/// its SHA-512 pin, as engine/fetch checks them; each request is counted.
const Registry = struct {
    a: Allocator,
    more: []const [2][]const u8 = &.{},
    requests: std.ArrayList([]const u8) = .empty,

    fn fetcher(r: *Registry) executor.Fetcher {
        return .{ .ctx = r, .vtable = &.{ .download = download } };
    }

    fn download(ctx: *anyopaque, a: Allocator, s: graph.ObjectStore, d: record.Download) anyerror!executor.Blob {
        const r: *Registry = @ptrCast(@alignCast(ctx));
        try r.requests.append(r.a, d.url);
        const base = d.url[(std.mem.lastIndexOfScalar(u8, d.url, '/') orelse return error.NotFound) + 1 ..];
        const bytes = for (r.more) |m| {
            if (std.mem.eql(u8, m[0], base)) break m[1];
        } else try data(a, try std.fs.path.join(a, &.{ "tarballs", base }));
        if (d.pins.len != 1 or d.pins[0].kind != .sha512) return error.UnexpectedPin;
        var digest: [64]u8 = undefined;
        std.crypto.hash.sha2.Sha512.hash(bytes, &digest, .{});
        if (!std.mem.eql(u8, &digest, d.pins[0].digest)) return error.PinMismatch;
        return store.records.put_blob(s, bytes);
    }
};

/// What one build of `//web:modules` gave: each action's outcome, in the order of the records, and the requests it made.
const Built = struct {
    records: []const record.Record,
    outcomes: []const executor.Outcome,
    requests: []const []const u8,

    /// The digest of the target's tree: the one output of the `npm_tree` action `treeAt` finds.
    fn treeDigest(b: Built) !executor.Digest {
        return outputsOf(b.outcomes[try b.treeAt()])[0].what.directory;
    }

    /// The key of the `npm_tree` action `treeAt` finds.
    fn treeKey(b: Built) !executor.Digest {
        return keyOf(b.outcomes[try b.treeAt()]);
    }

    /// The index of the `npm_tree` action whose output is the target's: the one named `tree`, not `base`, the tree without scripts
    /// that a package's scripts run over.
    fn treeAt(b: Built) !usize {
        for (b.records, 0..) |r, i| {
            if (r.payload == .npm_tree and std.mem.eql(u8, r.identifier orelse "", "tree")) return i;
        }
        return error.NoTree;
    }

    /// `<category> <identifier>` of each action that ran (not found by its record), in their order.
    fn ran(b: Built, a: Allocator) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (b.records, b.outcomes) |r, o| if (o == .ran) try out.append(a, try std.fmt.allocPrint(a, "{s} {s}", .{ r.category, r.identifier.? }));
        return out.items;
    }

    /// The identifiers of the actions of `category`, in their order.
    fn identifiers(b: Built, a: Allocator, category: []const u8) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (b.records) |r| if (std.mem.eql(u8, r.category, category)) try out.append(a, r.identifier.?);
        return out.items;
    }
};

fn outputsOf(o: executor.Outcome) []const ac.Output {
    return switch (o) {
        .hit => |h| h.outputs,
        .ran => |x| x.outputs,
        .failed => &.{},
    };
}

fn keyOf(o: executor.Outcome) executor.Digest {
    return switch (o) {
        .hit => |h| h.key.digest,
        .ran => |x| x.key.digest,
        .failed => |f| f.key.digest,
    };
}

/// Builds `//web:modules` of a repository whose lockfile is `lock` into `s`: its analysis, then each of its actions in their order,
/// each input the output of the earlier action that made it.
fn build(a: Allocator, lock: []const u8, s: graph.ObjectStore) !Built {
    var sandbox: kit.Fake = .{ .behave = kit.echo };
    return buildWith(a, lock, s, .{ .sandbox = sandbox.sandbox() });
}

/// What `buildWith` builds with beyond the lockfile.
const With = struct {
    sandbox: executor.Sandbox,
    build: []const u8 = web_build,
    files: []const [2][]const u8 = &.{},
    tarballs: []const [2][]const u8 = &.{},
    /// Set to the refusal's words when an action is refused.
    failure: ?*executor.Failure = null,
    /// The target platform.
    platform: []const u8 = linux,
};

/// `build`, by `w`: the actions of node (its one dependency, when it has one) are run first, and give the inputs of the target's
/// actions they made.
fn buildWith(a: Allocator, lock: []const u8, s: graph.ObjectStore, w: With) !Built {
    // Its graph is not deinitialised: the records name strings of its sessions, and their memory is `a`'s.
    var r: Repo = undefined;
    try r.initWith(a, lock, w.build, w.files, w.platform);
    const top = try analyseNode(a, try r.node());
    var registry: Registry = .{ .a = a, .more = w.tarballs };
    const ran = try a.alloc(Ran, top.node.deps.len);
    for (top.node.deps, ran) |d, *x| {
        const dep = try analyseNode(a, d);
        x.* = .{ .owner = try std.fmt.allocPrint(a, "//{s}:{s} ", .{ d.label.label.package, d.label.label.name }), .outcomes = try runAll(a, dep.records, &.{}, s, w.sandbox, &registry, w.failure) };
    }
    const outcomes = try runAll(a, top.records, ran, s, w.sandbox, &registry, w.failure);
    return .{ .records = top.records, .outcomes = outcomes, .requests = registry.requests.items };
}

/// The outcomes of a dependency's actions, and the text its records' owner holds (`//<package>:<name> `).
const Ran = struct { owner: []const u8, outcomes: []const executor.Outcome };

/// Runs `recs` in order into `s`: an input made by one of `deps` is an output of its actions, any other an output of an earlier one
/// of `recs`; an input below a directory output (`Input.tree`, a projection) is the directory at its path below it, as the job reads
/// it (action_inputs.zig).
fn runAll(a: Allocator, recs: []const record.Record, deps: []const Ran, s: graph.ObjectStore, sandbox: executor.Sandbox, registry: *Registry, refused: ?*executor.Failure) ![]const executor.Outcome {
    const outcomes = try a.alloc(executor.Outcome, recs.len);
    for (recs, outcomes) |rec, *outcome| {
        const inputs = try a.alloc(executor.Input, rec.inputs.len);
        for (rec.inputs, inputs) |in, *x| {
            const made = in.base.output;
            const from = for (deps) |d| {
                if (std.mem.indexOf(u8, made.owner, d.owner) != null) break d.outcomes;
            } else outcomes;
            const at = in.tree orelse made.path;
            const out = for (outputsOf(from[made.action])) |o| {
                if (std.mem.eql(u8, o.path, at)) break o;
            } else return error.InputNotMade;
            x.* = kit.inputOf(out);
            if (!std.mem.eql(u8, at, made.path)) {
                const below = made.path[at.len + 1 ..];
                x.* = .{ .path = made.path, .mode = 0o755, .what = .{ .directory = try kit.digestAt(a, s, out.what.directory, below) } };
            }
        }
        var failure: executor.Failure = .{};
        outcome.* = executor.execute(a, .{ .record = rec, .inputs = inputs }, s, .shared, sandbox, .{ .fetcher = registry.fetcher() }, &failure) catch |e| {
            if (refused) |f| f.* = failure else std.debug.print("{s} at {s}: {s}\n", .{ failure.action, failure.path, failure.message });
            return e;
        };
        if (outcome.* == .failed) return error.ActionFailed;
    }
    return outcomes;
}

/// The listing of the directory `root` of `s`, as tree.txt writes it: one line for each path below it, sorted by path in byte order.
fn listing(a: Allocator, s: graph.ObjectStore, root: executor.Digest) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    try walk(a, s, root, "", &lines);
    std.mem.sort([]const u8, lines.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    return std.mem.join(a, "\n", lines.items);
}

fn walk(a: Allocator, s: graph.ObjectStore, d: executor.Digest, prefix: []const u8, lines: *std.ArrayList([]const u8)) !void {
    const key = tstr.keyOf(d);
    const folder = try tstr.parse(a, try s.get(a, &key));
    for (folder.children) |c| {
        const path = try std.fmt.allocPrint(a, "{s}{s}", .{ prefix, c.name() });
        switch (c) {
            .file => |f| try lines.append(a, try std.fmt.allocPrint(a, "{s} file {o} {s}", .{ path, f.mode, &std.fmt.bytesToHex(f.sha256, .lower) })),
            .symlink => |l| try lines.append(a, try std.fmt.allocPrint(a, "{s} link {s}", .{ path, l.target })),
            .dir => |x| {
                const sub = try a.create(tstr.Record);
                sub.* = try tstr.parse(a, try s.get(a, &tstr.keyOf(x.digest)));
                try lines.append(a, try std.fmt.allocPrint(a, "{s} dir {o}", .{ path, sub.mode }));
                try walk(a, s, x.digest, try std.fmt.allocPrint(a, "{s}/", .{path}), lines);
            },
        }
    }
}

/// The lines of the listing `name` (a tree.txt), its comments left out.
fn golden(a: Allocator, name: []const u8) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, try data(a, name), '\n');
    while (it.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        try lines.append(a, line);
    }
    return std.mem.join(a, "\n", lines.items);
}

/// The line of `path` in `list`, or null.
fn lineOf(list: []const u8, path: []const u8) ?[]const u8 {
    var it = std.mem.splitScalar(u8, list, '\n');
    while (it.next()) |line| {
        if (std.mem.startsWith(u8, line, path) and line.len > path.len and line[path.len] == ' ') return line[path.len + 1 ..];
    }
    return null;
}

test "npm_modules: the tree of the fixture lockfile is, path for path and file for file, the tree npm ci --ignore-scripts made for it (defect: a path, a mode, a link or a file's bytes of npm's layout not reproduced)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const b = try build(a, try data(a, "package-lock.json"), m.store());
    try t.expectEqualStrings(try golden(a, "tree.txt"), try listing(a, m.store(), try b.treeDigest()));
}

test "npm_modules: nested paths, an alias, a bundled package, .bin links (the first package of a name wins) and their files 0755 are each in the tree (defect: one of npm's layout rules lost)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const b = try build(a, try data(a, "package-lock.json"), m.store());
    const list = try listing(a, m.store(), try b.treeDigest());
    // A package nested below another, at its own version, with its own .bin beside it.
    try t.expectEqualStrings("dir 755", lineOf(list, "node_modules/alpha/node_modules/beta").?);
    try t.expectEqualStrings("link ../beta/cli.js", lineOf(list, "node_modules/alpha/node_modules/.bin/beta").?);
    // An alias: delta's files at node_modules/gamma, and no node_modules/delta; its bin keeps delta's name.
    try t.expect(lineOf(list, "node_modules/gamma/package.json") != null);
    try t.expect(lineOf(list, "node_modules/delta") == null);
    try t.expectEqualStrings("link ../gamma/index.js", lineOf(list, "node_modules/.bin/delta").?);
    // A bundled package: its files from epsilon's tarball, its bin linked and made executable.
    try t.expect(std.mem.startsWith(u8, lineOf(list, "node_modules/epsilon/node_modules/zeta/z.js").?, "file 755 "));
    try t.expectEqualStrings("link ../zeta/z.js", lineOf(list, "node_modules/epsilon/node_modules/.bin/zeta").?);
    // Two packages of node_modules with a bin `beta`: @scope/eta comes first in the lockfile and takes the name; beta's file is 0755
    // all the same.
    try t.expectEqualStrings("link ../@scope/eta/bin/eta.js", lineOf(list, "node_modules/.bin/beta").?);
    try t.expect(std.mem.startsWith(u8, lineOf(list, "node_modules/beta/cli.js").?, "file 755 "));
    // A bin naming a file its package lacks: no link.
    try t.expect(lineOf(list, "node_modules/.bin/gone") == null);
    // Modes: the tarball's execute bits kept on 0644, symlinks dropped.
    try t.expect(std.mem.startsWith(u8, lineOf(list, "node_modules/alpha/lib/owner.sh").?, "file 744 "));
    try t.expect(std.mem.startsWith(u8, lineOf(list, "node_modules/alpha/lib/private.txt").?, "file 644 "));
    try t.expect(lineOf(list, "node_modules/alpha/lib/link.js") == null);
    // One version at two paths is one download and one unpack.
    try t.expectEqualDeep(@as([]const []const u8, &.{ "tarballs/@scope/eta-1.0.0.tgz", "tarballs/beta-1.0.0.tgz", "tarballs/alpha-1.0.0.tgz", "tarballs/beta-2.0.0.tgz", "tarballs/epsilon-1.0.0.tgz", "tarballs/delta-1.0.0.tgz" }), try b.identifiers(a, "download_file"));
    try t.expectEqual(@as(usize, 6), (try b.identifiers(a, "npm_unpack")).len);
    try t.expectEqual(@as(usize, 6), b.requests.len);
}

test "npm_modules: an edit of a field the tree does not use (funding, license) leaves the tree's key the same, and its second build runs and fetches nothing (defect: the whole lockfile in the key)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const lock = try data(a, "package-lock.json");
    const first = try build(a, lock, m.store());
    const anchor = "\"node_modules/alpha\": {";
    const edited = try std.mem.replaceOwned(u8, a, lock, anchor, anchor ++ "\n      \"license\": \"MIT\",\n      \"funding\": {\"url\": \"https://example.com/fund\"},");
    try t.expect(!std.mem.eql(u8, lock, edited));
    const second = try build(a, edited, m.store());
    try t.expectEqualSlices(u8, &try first.treeKey(), &try second.treeKey());
    try t.expectEqualSlices(u8, &try first.treeDigest(), &try second.treeDigest());
    try t.expectEqual(@as(usize, 0), (try second.ran(a)).len);
    try t.expectEqual(@as(usize, 0), second.requests.len);
}

test "npm_modules: a version bump of one package changes the tree's key and runs again one download, one unpack and the tree, and nothing else (defect: a stale tree, or everything rebuilt)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const lock = try data(a, "package-lock.json");
    const first = try build(a, lock, m.store());
    var bumped = try std.mem.replaceOwned(u8, a, lock, "beta/-/beta-2.0.0.tgz", "beta/-/beta-2.0.1.tgz");
    bumped = try std.mem.replaceOwned(u8, a, bumped, "\"version\": \"2.0.0\"", "\"version\": \"2.0.1\"");
    bumped = try std.mem.replaceOwned(u8, a, bumped, "sha512-EkfEqOAAguSauCUo8xVrmMpeYgt/kF0QduWsXsUocWGGiPM2fpksqw8Vx0TpH03blVzl0a/QYxv6O2HPwXRsDQ==", "sha512-jj1vWCYJSV/v5U9Waa14wTDm67ZYjg83GlmtQW4Q+fPqb6W0Mitgw3h/UGC30bHrZycsLbGnpuV3bBGOI9+r3A==");
    const second = try build(a, bumped, m.store());
    try t.expect(!std.mem.eql(u8, &try first.treeKey(), &try second.treeKey()));
    try t.expectEqualDeep(@as([]const []const u8, &.{
        "download_file tarballs/beta-2.0.1.tgz",
        "npm_unpack packages/beta@2.0.1",
        "npm_tree tree",
    }), try second.ran(a));
    try t.expectEqualDeep(@as([]const []const u8, &.{"https://registry.npmjs.org/beta/-/beta-2.0.1.tgz"}), second.requests);
    const list = try listing(a, m.store(), try second.treeDigest());
    try t.expect(std.mem.indexOf(u8, (try listing(a, m.store(), try first.treeDigest())), lineOf(list, "node_modules/alpha/node_modules/beta/cli.js").?) == null);
}

/// The message the load of `//web:modules` fails with when its lockfile is `lock`.
fn loadRefusal(a: Allocator, lock: []const u8) ![]const u8 {
    return loadRefusalWith(a, lock, web_build, &.{});
}

/// `loadRefusal`, `build_text` as web/RULES and the files `more` added.
fn loadRefusalWith(a: Allocator, lock: []const u8, build_text: []const u8, more: []const [2][]const u8) ![]const u8 {
    var r: Repo = undefined;
    try r.initWith(a, lock, build_text, more, linux);
    if (r.node()) |_| return error.Loaded else |e| if (e != error.Refused) return e;
    return r.graph.message;
}

/// The lines of the listing `list` whose path has a `node_modules` name (`in` true), or has none (`in` false).
fn linesIn(a: Allocator, list: []const u8, in: bool) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, list, '\n');
    while (it.next()) |line| {
        const path = line[0..std.mem.indexOfScalar(u8, line, ' ').?];
        var names = std.mem.splitScalar(u8, path, '/');
        const has = while (names.next()) |n| {
            if (std.mem.eql(u8, n, "node_modules")) break true;
        } else false;
        if (has == in) try lines.append(a, line);
    }
    return std.mem.join(a, "\n", lines.items);
}

test "npm_modules: the tree of a two-member workspace is, path for path, the tree npm ci --ignore-scripts made for it: a link to each member, a member's own nested package below the member, the members' dependencies hoisted (defect: a link missing or to the wrong depth, or a member's package at the root)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const b = try build(a, try data(a, "workspace/package-lock.json"), m.store());
    const list = try listing(a, m.store(), try b.treeDigest());
    try t.expectEqualStrings(try golden(a, "workspace/tree.txt"), try linesIn(a, list, true));
    // The rest of the tree is the directories the member's node_modules is in; the members' own files are not in it.
    try t.expectEqualStrings("packages dir 755\npackages/one dir 755", try linesIn(a, list, false));
    // The members install nothing: one download for each version of the registry.
    try t.expectEqualDeep(@as([]const []const u8, &.{ "tarballs/alpha-1.0.0.tgz", "tarballs/beta-2.0.0.tgz", "tarballs/beta-1.0.0.tgz" }), try b.identifiers(a, "download_file"));
}

test "npm_modules: a link to a directory outside the lockfile's, by a climbing or an absolute path, is refused by name when the BUCK file loads (defect: a symlink out of the tree)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    inline for (.{ "../other", "/abs/m", "packages/../../m" }) |to| {
        const lock = "{\"name\": \"w\", \"lockfileVersion\": 3, \"packages\": {\"\": {\"name\": \"w\"}, \"node_modules/m\": {\"resolved\": \"" ++ to ++ "\", \"link\": true}}}";
        const words = "package-lock.json: packages[\"node_modules/m\"]: links to " ++ to ++ ", outside the directory of package-lock.json; make it a workspace member or publish it";
        try t.expect(std.mem.indexOf(u8, try loadRefusal(a, lock), words) != null);
    }
}

test "npm_modules: a workspace member with a bin is refused by name when the BUCK file loads (defect: a tree without the member's .bin link npm ci makes, built without a word)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const lock =
        \\{"name": "w", "lockfileVersion": 3, "packages": {"": {"name": "w"}, "node_modules/one": {"resolved": "packages/one", "link": true}, "packages/one": {"version": "1.0.0", "bin": {"one": "cli.js"}}}}
    ;
    try t.expect(std.mem.indexOf(u8, try loadRefusal(a, lock), "npm_modules: package-lock.json: packages[\"packages/one\"] is a workspace member with a bin; linking a member's bins is not built yet") != null);
}

// ---- Install scripts (section 5) -------------------------------------------------------------------------------------------------

/// web/RULES with `install_scripts` set to the dict `choices` (Starlark text).
fn withChoices(a: Allocator, choices: []const u8) ![]const u8 {
    return std.fmt.allocPrint(a,
        \\load("@buildrules//rules/npm:defs.bzl", "npm_modules")
        \\
        \\npm_modules(name = "modules", lockfile = "package-lock.json", install_scripts = {s})
        \\
    , .{choices});
}

/// The tarball of `s@1.0.0` whose package.json's scripts are `scripts` (a JSON object's text), with a bin `s` and the files `extra`;
/// and a lockfile of it, at node_modules/s, marked hasInstallScript, pinned by its SHA-512, and of `plain@1.0.0` beside it, which has
/// none (its tarball is the second).
const Scripted = struct { lock: []const u8, tarballs: []const [2][]const u8 };

fn scripted(a: Allocator, scripts: []const u8, extra: []const kit.TarEntry) !Scripted {
    const pj = try std.fmt.allocPrint(a, "{{\"name\":\"s\",\"version\":\"1.0.0\",\"bin\":{{\"s\":\"cli.js\"}},\"scripts\":{s}}}", .{scripts});
    const entries = try std.mem.concat(a, kit.TarEntry, &.{ &.{ .{ .path = "package/package.json", .data = pj }, .{ .path = "package/cli.js", .data = "run()" } }, extra });
    const tgz = try kit.packageTar(a, "s", "1.0.0", entries);
    const plain = try kit.packageTar(a, "plain", "1.0.0", &.{});
    const lock = try std.fmt.allocPrint(a,
        \\{{"name": "w", "lockfileVersion": 3, "packages": {{
        \\  "": {{"name": "w", "dependencies": {{"s": "1.0.0", "plain": "1.0.0"}}}},
        \\  "node_modules/plain": {{"version": "1.0.0", "resolved": "https://registry.npmjs.org/plain/-/plain-1.0.0.tgz", "integrity": "{s}"}},
        \\  "node_modules/s": {{"version": "1.0.0", "resolved": "https://registry.npmjs.org/s/-/s-1.0.0.tgz", "integrity": "{s}", "hasInstallScript": true, "bin": {{"s": "cli.js"}}}}
        \\}}}}
    , .{ try sri(a, plain), try sri(a, tgz) });
    return .{ .lock = lock, .tarballs = try a.dupe([2][]const u8, &.{ .{ "s-1.0.0.tgz", tgz }, .{ "plain-1.0.0.tgz", plain } }) };
}

/// The `sha512-<base64>` integrity of `bytes`.
fn sri(a: Allocator, bytes: []const u8) ![]const u8 {
    var digest: [64]u8 = undefined;
    std.crypto.hash.sha2.Sha512.hash(bytes, &digest, .{});
    const enc = std.base64.standard.Encoder;
    const out = try a.alloc(u8, enc.calcSize(digest.len));
    return std.mem.concat(a, u8, &.{ "sha512-", enc.encode(out, &digest) });
}

/// A sandbox's answer to the run of a script: a script `net.js` opens a socket, which the sandbox refuses as engine/sandbox does (it has
/// no network: its isolation tests prove a connect fails), and so exits 1; any other writes `built.txt`.
fn scriptRun(req: executor.Request) scripts_kit.Act {
    if (std.mem.eql(u8, req.argv[req.argv.len - 1], "net.js")) return .{ .fail = "Error: connect ENETUNREACH 192.0.2.1:443\n" };
    return .{ .write = .{ "built.txt", req.argv[req.argv.len - 1] } };
}

test "npm_modules: a package marked hasInstallScript, and the root's or a member's lifecycle script, with no choice in install_scripts fail the load, each package named once, and with skip the workspace loads (defect: a tree that is not npm ci's, built without a word)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try scripted(a, "{\"postinstall\": \"node p.js\"}", &.{});
    // The root's package.json has a prepare: the root is "."; s is named once though two paths hold it.
    const extra = try std.fmt.allocPrint(a, "\"node_modules/plain/node_modules/s\": {{\"version\": \"1.0.0\", \"resolved\": \"https://registry.npmjs.org/s/-/s-1.0.0.tgz\", \"integrity\": \"{s}\", \"hasInstallScript\": true}},\n  \"node_modules/plain\": {{", .{try sri(a, x.tarballs[0][1])});
    const twice_lock = try std.mem.replaceOwned(u8, a, x.lock, "\"node_modules/plain\": {", extra);
    try t.expectEqualStrings(
        "npm_modules: 2 packages have install scripts and no choice in install_scripts: ., s; add \"skip\" (install without the script, as npm ci --ignore-scripts) or \"run\" for each",
        try loadMessage(a, twice_lock, web_build, &.{.{ "web/package.json", "{\"scripts\": {\"prepare\": \"tsc\", \"test\": \"jest\"}}" }}),
    );
    // A workspace member with a prepare: named by its path.
    const member =
        \\{"name": "w", "lockfileVersion": 3, "packages": {"": {"name": "w"}, "node_modules/m": {"resolved": "m", "link": true}, "m": {"name": "m", "version": "1.0.0"}}}
    ;
    try t.expectEqualStrings(
        "npm_modules: 1 package has install scripts and no choice in install_scripts: m; add \"skip\" (install without the script, as npm ci --ignore-scripts) or \"run\" for each",
        try loadMessage(a, member, web_build, &.{.{ "web/m/package.json", "{\"scripts\": {\"prepare\": \"tsc\"}}" }}),
    );
    // Skipped, the workspace loads.
    try t.expectError(error.Loaded, loadRefusalWith(a, member, try withChoices(a, "{\"m\": \"skip\"}"), &.{.{ "web/m/package.json", "{\"scripts\": {\"prepare\": \"tsc\"}}" }}));
}

/// The message the load of `//web:modules` fails with, its Starlark frames left out: the text from the first `npm_modules: `.
fn loadMessage(a: Allocator, lock: []const u8, build_text: []const u8, more: []const [2][]const u8) ![]const u8 {
    const m = try loadRefusalWith(a, lock, build_text, more);
    const from = std.mem.indexOf(u8, m, "npm_modules: ") orelse return m;
    const rest = m[from..];
    // The fail's message ends the line it is on, or the lines it spans; what follows it is the trace.
    var end: usize = rest.len;
    var lines = std.mem.splitScalar(u8, rest, '\n');
    var at: usize = 0;
    while (lines.next()) |line| : (at += line.len + 1) {
        if (!std.mem.startsWith(u8, line, "npm_modules: ")) {
            end = at -| 1;
            break;
        }
    }
    return rest[0..@min(end, rest.len)];
}

test "npm_modules: a stale choice, a choice that is neither skip nor run, and run for the root, fail the load together, one line each (defect: stale choices that pile up, or a typo taken as skip)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try scripted(a, "{\"postinstall\": \"node p.js\"}", &.{});
    const root_json: []const [2][]const u8 = &.{.{ "web/package.json", "{\"scripts\": {\"postinstall\": \"node r.js\"}}" }};
    // One message, a line for each refusal, in this order.
    const got = try loadRefusalWith(a, x.lock, try withChoices(a, "{\"s\": \"maybe\", \"plain\": \"skip\", \"gone\": \"run\", \".\": \"run\"}"), root_json);
    var from: usize = 0;
    for ([_][]const u8{
        "npm_modules: install_scripts[\"s\"] is \"maybe\"; a choice is \"skip\" or \"run\"\n",
        "npm_modules: install_scripts names plain, which has no install script in package-lock.json\n",
        "npm_modules: install_scripts names gone, which has no install script in package-lock.json\n",
        "npm_modules: install_scripts[\".\"] is \"run\"; the scripts of the root or a workspace member are only skipped here (a script it needs runs as a target of its own)",
    }) |line| {
        errdefer std.debug.print("message: {s}\nwanted from {d}: {s}\n", .{ got, from, line });
        from = (std.mem.indexOfPos(u8, got, from, line) orelse return error.TestExpectedEqual) + line.len;
    }
    // "." with no script in package.json, or none there at all, is stale, named by the file it is not in.
    try t.expectEqualStrings(
        "npm_modules: install_scripts names ., which has no install script in package.json",
        try loadMessage(a, x.lock, try withChoices(a, "{\"s\": \"skip\", \".\": \"skip\"}"), &.{}),
    );
}

test "npm_modules: skip installs the package as npm ci --ignore-scripts does: the same actions and the same tree as a package with no script, and nothing runs (defect: a skipped script run, or the package left out)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const x = try scripted(a, "{\"postinstall\": \"node p.js\"}", &.{});
    var box: scripts_kit.Box = .{ .a = a, .s = m.store(), .decide = scriptRun };
    const b = try buildWith(a, x.lock, m.store(), .{ .sandbox = box.sandbox(), .build = try withChoices(a, "{\"s\": \"skip\"}"), .tarballs = x.tarballs });
    try t.expectEqual(@as(usize, 0), box.seen.items.len);
    try t.expectEqual(@as(usize, 0), (try b.identifiers(a, "npm_scripts")).len);
    try t.expectEqualDeep(@as([]const []const u8, &.{"tree"}), try b.identifiers(a, "npm_tree"));
    const list = try listing(a, m.store(), try b.treeDigest());
    try t.expect(lineOf(list, "node_modules/s/package.json") != null);
    try t.expect(lineOf(list, "node_modules/s/built.txt") == null);
    try t.expectEqualStrings("link ../s/cli.js", lineOf(list, "node_modules/.bin/s").?);
}

test "npm_modules: run runs the package's scripts as one npm_scripts action over the tree without scripts, with the pinned node, and the file its postinstall writes is in the tree beside the package's own, its bins linked (defect: a script's work lost, or run outside an action)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const x = try scripted(a, "{\"postinstall\": \"node post.js\"}", &.{});
    var box: scripts_kit.Box = .{ .a = a, .s = m.store(), .decide = scriptRun };
    const b = try buildWith(a, x.lock, m.store(), .{ .sandbox = box.sandbox(), .build = try withChoices(a, "{\"s\": \"run\"}"), .tarballs = x.tarballs });
    try t.expectEqualDeep(@as([]const []const u8, &.{ "base", "tree" }), try b.identifiers(a, "npm_tree"));
    try t.expectEqualDeep(@as([]const []const u8, &.{"scripts/node_modules/s"}), try b.identifiers(a, "npm_scripts"));
    try t.expectEqual(@as(usize, 1), box.seen.items.len);
    const req = box.seen.items[0];
    // node is the node target's bin/node; the script runs in the package's directory of the tree without scripts.
    try t.expect(std.mem.endsWith(u8, req.argv[0], "/bin/node"));
    // Its libraries are the lib/ of the same directory, buildrules//rules/npm:node: LD_LIBRARY_PATH, a path from the working directory,
    // names the directory beside node's bin.
    var libs: ?[]const u8 = null;
    for (req.env) |e| {
        if (std.mem.eql(u8, e.key, "LD_LIBRARY_PATH")) libs = e.value;
    }
    try t.expect(libs != null);
    try t.expectEqualStrings(
        try std.fs.path.resolve(a, &.{ "/", req.argv[0], "..", "..", "lib" }),
        try std.fs.path.resolve(a, &.{ "/", req.cwd, libs.? }),
    );
    try t.expectEqualStrings("post.js", req.argv[1]);
    try t.expect(std.mem.endsWith(u8, req.cwd, "/base/node_modules/s"));
    const list = try listing(a, m.store(), try b.treeDigest());
    try t.expect(std.mem.startsWith(u8, lineOf(list, "node_modules/s/built.txt").?, "file 644 "));
    try t.expect(lineOf(list, "node_modules/s/cli.js") != null);
    try t.expect(lineOf(list, "node_modules/plain/package.json") != null);
    try t.expectEqualStrings("link ../s/cli.js", lineOf(list, "node_modules/.bin/s").?);
    // A second build runs nothing.
    const again = try buildWith(a, x.lock, m.store(), .{ .sandbox = box.sandbox(), .build = try withChoices(a, "{\"s\": \"run\"}"), .tarballs = x.tarballs });
    try t.expectEqual(@as(usize, 0), (try again.ran(a)).len);
    try t.expectEqual(@as(usize, 1), box.seen.items.len);
}

test "npm_modules: run of a package with a binding.gyp is refused by its npm_scripts action with the node-gyp words, and nothing runs (defect: native code built with no pinned C toolchain)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const x = try scripted(a, "{}", &.{.{ .path = "package/binding.gyp", .data = "{}" }});
    var box: scripts_kit.Box = .{ .a = a, .s = m.store(), .decide = scriptRun };
    var failure: executor.Failure = .{};
    try t.expectError(error.NpmRefused, buildWith(a, x.lock, m.store(), .{ .sandbox = box.sandbox(), .build = try withChoices(a, "{\"s\": \"run\"}"), .tarballs = x.tarballs, .failure = &failure }));
    try t.expectEqualStrings("s builds native code with node-gyp; that needs a pinned C toolchain and node headers, which these rules do not have", failure.message);
    try t.expectEqual(@as(usize, 0), box.seen.items.len);
}

test "npm_modules: run of a script that opens a socket fails the build at its npm_scripts action, and no tree is made (defect: a script's download taken as its work)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const x = try scripted(a, "{\"install\": \"node net.js\", \"postinstall\": \"node post.js\"}", &.{});
    var box: scripts_kit.Box = .{ .a = a, .s = m.store(), .decide = scriptRun };
    try t.expectError(error.ActionFailed, buildWith(a, x.lock, m.store(), .{ .sandbox = box.sandbox(), .build = try withChoices(a, "{\"s\": \"run\"}"), .tarballs = x.tarballs }));
    try t.expectEqual(@as(usize, 1), box.seen.items.len);
}

test "npm_modules: run of a package with a package nested below it gives the tree with the scripts' file and the nested package, taken from the package's directory as the scripts left it (defect: the nested package placed twice and refused)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    const x = try scripted(a, "{\"postinstall\": \"node post.js\"}", &.{});
    const nested = try std.mem.replaceOwned(u8, a, x.lock, "\"node_modules/plain\": {", "\"node_modules/s/node_modules/plain\": {");
    var box: scripts_kit.Box = .{ .a = a, .s = m.store(), .decide = scriptRun };
    const b = try buildWith(a, nested, m.store(), .{ .sandbox = box.sandbox(), .build = try withChoices(a, "{\"s\": \"run\"}"), .tarballs = x.tarballs });
    const list = try listing(a, m.store(), try b.treeDigest());
    try t.expect(lineOf(list, "node_modules/s/built.txt") != null);
    try t.expect(lineOf(list, "node_modules/s/node_modules/plain/package.json") != null);
    try t.expect(lineOf(list, "node_modules/plain") == null);
}

test "npm_modules: run of two packages one below the other is refused when the BUCK file loads (defect: the inner package's scripts lost under the outer's directory)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try scripted(a, "{\"postinstall\": \"node post.js\"}", &.{});
    const nested = try std.mem.replaceOwned(u8, a, x.lock, "\"node_modules/plain\": {", "\"node_modules/s/node_modules/plain\": {\"hasInstallScript\": true, ");
    try t.expectEqualStrings(
        "npm_modules: install_scripts runs both s and plain, and packages[\"node_modules/s/node_modules/plain\"] is below packages[\"node_modules/s\"]; the scripts of a package below another whose scripts run are not run yet (skip one)",
        try loadMessage(a, nested, try withChoices(a, "{\"s\": \"run\", \"plain\": \"run\"}"), &.{}),
    );
}

// ---- The platform choice (section 4, Platforms) ----------------------------------------------------------------------------------

/// A lockfile whose packages are chosen by platform, and their tarballs: `fsevents`, darwin only and optional, with a bin and an install
/// script, and `fsdep`, which only it depends on; `gnu` and `musl`, optional, for linux with each C library; and `plain`, for every
/// platform. `required` adds `needs`, darwin only and not optional.
fn platformLock(a: Allocator, required: bool) !Scripted {
    const names = [_][]const u8{ "fsevents", "fsdep", "gnu", "musl", "plain", "needs" };
    const fields = [_][]const u8{
        "\"optional\": true, \"os\": [\"darwin\"], \"hasInstallScript\": true, \"bin\": {\"fsevents\": \"cli.js\"}, \"dependencies\": {\"fsdep\": \"1.0.0\"}",
        "\"optional\": true",
        "\"optional\": true, \"os\": [\"linux\"], \"libc\": [\"glibc\"]",
        "\"optional\": true, \"os\": [\"linux\"], \"libc\": [\"musl\"]",
        "\"bin\": {\"plain\": \"cli.js\"}",
        "\"os\": [\"darwin\"]",
    };
    var entries: std.ArrayList([]const u8) = .empty;
    var tars: std.ArrayList([2][]const u8) = .empty;
    for (names, fields, 0..) |name, extra, i| {
        if (i == names.len - 1 and !required) break;
        const tgz = try kit.packageTar(a, name, "1.0.0", &.{.{ .path = "package/cli.js", .data = "run()" }});
        try tars.append(a, .{ try std.fmt.allocPrint(a, "{s}-1.0.0.tgz", .{name}), tgz });
        try entries.append(a, try std.fmt.allocPrint(a, "\"node_modules/{s}\": {{\"version\": \"1.0.0\", \"resolved\": \"https://registry.npmjs.org/{s}/-/{s}-1.0.0.tgz\", \"integrity\": \"{s}\", {s}}}", .{ name, name, name, try sri(a, tgz), extra }));
    }
    const lock = try std.fmt.allocPrint(a,
        \\{{"name": "w", "lockfileVersion": 3, "packages": {{
        \\  "": {{"name": "w", "dependencies": {{"plain": "1.0.0"}}, "optionalDependencies": {{"fsevents": "1.0.0", "gnu": "1.0.0", "musl": "1.0.0"}}}},
        \\  {s}
        \\}}}}
    , .{try std.mem.join(a, ",\n  ", entries.items)});
    return .{ .lock = lock, .tarballs = tars.items };
}

/// web/RULES with fsevents' install script skipped.
const skip_fsevents = "{\"fsevents\": \"skip\"}";

/// The paths of the listing `list` that are the package.json of a package, in the listing's order.
fn installed(a: Allocator, list: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, list, '\n');
    while (it.next()) |line| {
        const path = line[0..std.mem.indexOfScalar(u8, line, ' ').?];
        if (std.mem.endsWith(u8, path, "/package.json")) try out.append(a, path[0 .. path.len - "/package.json".len]);
    }
    return out.items;
}

/// The tree of the platform lockfile built for `platform`, `choices` its install_scripts, into `s`.
fn platformBuild(a: Allocator, s: graph.ObjectStore, platform: []const u8, choices: []const u8, box: *scripts_kit.Box) !Built {
    const x = try platformLock(a, false);
    return buildWith(a, x.lock, s, .{ .sandbox = box.sandbox(), .build = try withChoices(a, choices), .tarballs = x.tarballs, .platform = platform });
}

test "npm_modules: a darwin-only optional package, and the package only it depends on, are left out of the tree on linux, with their downloads, bin and install script, and are in the tree on macOS (defect: the lockfile refused, or fsevents installed on linux)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var box: scripts_kit.Box = .{ .a = a, .s = m.store(), .decide = scriptRun };
    // fsevents' scripts run where it is installed: not on linux, where it is not.
    const run_fsevents = "{\"fsevents\": \"run\"}";
    const on_linux = try platformBuild(a, m.store(), "buildrules//platforms:linux_x86_64", run_fsevents, &box);
    const linux_list = try listing(a, m.store(), try on_linux.treeDigest());
    try t.expectEqualDeep(@as([]const []const u8, &.{ "node_modules/gnu", "node_modules/plain" }), try installed(a, linux_list));
    try t.expectEqualDeep(@as([]const []const u8, &.{ "tarballs/gnu-1.0.0.tgz", "tarballs/plain-1.0.0.tgz" }), try on_linux.identifiers(a, "download_file"));
    try t.expect(lineOf(linux_list, "node_modules/.bin/fsevents") == null);
    try t.expectEqualStrings("link ../plain/cli.js", lineOf(linux_list, "node_modules/.bin/plain").?);
    try t.expectEqual(@as(usize, 0), (try on_linux.identifiers(a, "npm_scripts")).len);
    try t.expectEqual(@as(usize, 0), box.seen.items.len);

    const on_mac = try platformBuild(a, m.store(), "buildrules//platforms:macos_aarch64", skip_fsevents, &box);
    const mac_list = try listing(a, m.store(), try on_mac.treeDigest());
    try t.expectEqualDeep(@as([]const []const u8, &.{ "node_modules/fsdep", "node_modules/fsevents", "node_modules/plain" }), try installed(a, mac_list));
    try t.expectEqualStrings("link ../fsevents/cli.js", lineOf(mac_list, "node_modules/.bin/fsevents").?);
    try t.expectEqualDeep(@as([]const []const u8, &.{ "tarballs/fsevents-1.0.0.tgz", "tarballs/fsdep-1.0.0.tgz", "tarballs/plain-1.0.0.tgz" }), try on_mac.identifiers(a, "download_file"));
}

test "npm_modules: a package for linux with one C library is chosen by libc: glibc's on linux x86_64 and arm64, neither on macOS, in either vocabulary of a target platform (defect: libc not checked, or checked on darwin)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var m: kit.MemStore = .{ .a = a };
    var box: scripts_kit.Box = .{ .a = a, .s = m.store(), .decide = scriptRun };
    for ([_][2][]const u8{
        .{ "buildrules//platforms:linux_x86_64", "node_modules/gnu node_modules/plain" },
        .{ "buildrules//platforms:linux_aarch64", "node_modules/gnu node_modules/plain" },
        .{ "buildrules//platforms:prelude_linux_x86_64", "node_modules/gnu node_modules/plain" },
        .{ "buildrules//platforms:macos_aarch64", "node_modules/fsdep node_modules/fsevents node_modules/plain" },
    }) |c| {
        errdefer std.debug.print("platform {s}\n", .{c[0]});
        const b = try platformBuild(a, m.store(), c[0], skip_fsevents, &box);
        const got = try installed(a, try listing(a, m.store(), try b.treeDigest()));
        try t.expectEqualStrings(c[1], try std.mem.join(a, " ", got));
    }
}

/// The message the analysis of `//web:modules` fails with when its lockfile is `lock`, configured for `platform`.
fn analysisRefusal(a: Allocator, lock: []const u8, build_text: []const u8, platform: []const u8) ![]const u8 {
    var r: Repo = undefined;
    try r.initWith(a, lock, build_text, &.{}, platform);
    const n = try r.node();
    const o = try a.create(analysis.Outputs);
    o.* = try analysis.Outputs.init(a, n.label);
    const x = try actions.Actions.make(a, o, anon_kit.options);
    var failure: analysis.Failure = .{};
    var none: Analysed = .{};
    _ = analysis.run(a, .{ .node = n, .deps = .{ .ctx = &none, .get = Analysed.get }, .actions = x.value(), .outputs = o, .finish = x.finishHook() }, &failure) catch |e| {
        if (e != error.AnalysisFailed) return e;
        return std.mem.concat(a, u8, &.{ failure.message, "\n", failure.rendered });
    };
    return error.Analysed;
}

test "npm_modules: a required package for another os is refused by the analysis on linux, naming its path, and the same lockfile builds on macOS (defect: a tree without a package the lockfile needs, built without a word, or the load refused on every platform)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try platformLock(a, true);
    const build_text = try withChoices(a, skip_fsevents);
    const words = "npm_modules: package-lock.json: packages[\"node_modules/needs\"]: needs os [\"darwin\"] and is not optional";
    for ([_][]const u8{ "buildrules//platforms:linux_x86_64", "buildrules//platforms:linux_aarch64" }) |p| {
        const got = try analysisRefusal(a, x.lock, build_text, p);
        errdefer std.debug.print("{s}: {s}\n", .{ p, got });
        try t.expect(std.mem.indexOf(u8, got, words) != null);
    }
    var m: kit.MemStore = .{ .a = a };
    var box: scripts_kit.Box = .{ .a = a, .s = m.store(), .decide = scriptRun };
    const b = try buildWith(a, x.lock, m.store(), .{ .sandbox = box.sandbox(), .build = build_text, .tarballs = x.tarballs, .platform = "buildrules//platforms:macos_aarch64" });
    try t.expect(lineOf(try listing(a, m.store(), try b.treeDigest()), "node_modules/needs/package.json") != null);
}

test "npm_modules: a target platform that states no OS and CPU of buildrules//platforms is refused by name when the lockfile has an entry with os, cpu or libc, and builds as before when it has none (defect: a platform guessed)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const x = try platformLock(a, false);
    const got = try analysisRefusal(a, x.lock, try withChoices(a, skip_fsevents), linux);
    errdefer std.debug.print("{s}\n", .{got});
    try t.expect(std.mem.indexOf(u8, got, "npm_modules: the target platform root//cfg:linux has no npm os, cpu and libc") != null);
    // Without platform entries, //cfg:linux builds the tree, as every test above does.
    var m: kit.MemStore = .{ .a = a };
    const b = try build(a, try data(a, "package-lock.json"), m.store());
    try t.expect(lineOf(try listing(a, m.store(), try b.treeDigest()), "node_modules/alpha/package.json") != null);
}
