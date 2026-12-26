//! `npm_modules` (rules/npm/defs.bzl) built end to end, as the engine builds it: the BUCK file evaluated (its lockfile read by
//! `npm_lock`), the target configured and analysed, and each action it registered run in order by the executor over a store in memory,
//! a download fetched from the fixture's tarballs (testdata/npm/tarballs) by a fetcher that checks its pin. The fixture lockfile
//! (testdata/npm/package-lock.json) has nested paths, an alias, a bundled package, a scoped package, one version at two paths, bins of
//! one name in one directory, a bin naming a file its package lacks, and files of modes 0644, 0600, 0700 and 0755; testdata/npm/tree.txt
//! is the tree `npm ci --ignore-scripts` made for it (docs/design/npm-from-package-lock.md, section 10, step 6). The workspace fixture
//! (testdata/npm/workspace) has two members, one scoped, each linked at `node_modules/<name>`, and a member's own nested package; its
//! tree.txt is the tree `npm ci --ignore-scripts` made for it, below node_modules directories (step 9).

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
        r.* = .{ .a = a, .mem = try tree.MemTree.init(a), .rules = try a.create(rules_toml.Rules), .resolver = try a.create(labels.Resolver), .graph = undefined, .targets = undefined, .cfg = try a.create(config.Configuration) };
        try r.mem.addFile("RULES.toml", rules_src);
        try r.mem.addFile("prelude/prelude.bzl", anon_kit.prelude_bzl);
        try r.mem.addFile("cfg/RULES", anon_kit.cfg_build);
        try r.mem.addFile("buildrules/rules/npm/defs.bzl", try data(a, "defs.bzl"));
        try r.mem.addFile("web/RULES", web_build);
        try r.mem.addFile("web/package-lock.json", lock);
        var refusal: rules_toml.Refusal = .{};
        r.rules.* = try rules_toml.load(a, "RULES.toml", rules_src, &refusal);
        var lf: labels.Failure = .{};
        r.resolver.* = try labels.Resolver.init(a, r.rules, &lf);
        r.graph = config.Graph.init(a, .{ .gpa = a, .rules = r.rules, .resolver = r.resolver, .repository = r.mem.tree(), .natives = try anon.natives(a) });
        r.targets = config.configured.Targets.init(&r.graph);
        const l = try r.resolver.label(a, "//cfg:linux", .absolute, .{ .cell = "root" }, &lf);
        r.cfg.* = config.platform.configurationOf(&r.graph, l) catch |e| return r.said(e);
    }

    /// `e`, the graph's message printed first when it refused.
    fn said(r: *Repo, e: anyerror) anyerror {
        if (e == error.Refused) std.debug.print("{s}\n", .{r.graph.message});
        return e;
    }

    /// The target `//web:modules`, configured for `//cfg:linux`.
    fn node(r: *Repo) !*const config.configured.Node {
        var lf: labels.Failure = .{};
        const n = r.graph.node(try r.resolver.label(r.a, "//web:modules", .absolute, .{ .cell = "root" }, &lf)) catch |e| return e;
        return (r.targets.requested(n, r.cfg, .named) catch |e| return r.said(e)).?;
    }
};

var no_ctx: u8 = 0;

fn noDeps(_: *anyopaque, _: labels.ConfiguredLabel) Allocator.Error!?*const analysis.Collection {
    return null;
}

/// The records of the actions the analysis of `//web:modules` registered, in their order.
fn analyse(a: Allocator, r: *Repo) ![]const record.Record {
    const n = try r.node();
    const o = try a.create(analysis.Outputs);
    o.* = try analysis.Outputs.init(a, n.label);
    const x = try actions.Actions.make(a, o, anon_kit.options);
    var failure: analysis.Failure = .{};
    _ = analysis.run(a, .{ .node = n, .deps = .{ .ctx = &no_ctx, .get = noDeps }, .actions = x.value(), .outputs = o, .finish = x.finishHook() }, &failure) catch |e| {
        std.debug.print("analysis: {s}\n", .{failure.rendered});
        return e;
    };
    return x.records;
}

/// The registry of the tests: each tarball of the fixture, by the last name of its URL. A download's bytes must have its SHA-512 pin, as
/// engine/fetch checks them; each request is counted.
const Registry = struct {
    a: Allocator,
    requests: std.ArrayList([]const u8) = .empty,

    fn fetcher(r: *Registry) executor.Fetcher {
        return .{ .ctx = r, .vtable = &.{ .download = download } };
    }

    fn download(ctx: *anyopaque, a: Allocator, s: graph.ObjectStore, d: record.Download) anyerror!executor.Blob {
        const r: *Registry = @ptrCast(@alignCast(ctx));
        try r.requests.append(r.a, d.url);
        const base = d.url[(std.mem.lastIndexOfScalar(u8, d.url, '/') orelse return error.NotFound) + 1 ..];
        const bytes = try data(a, try std.fs.path.join(a, &.{ "tarballs", base }));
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

    /// The digest of the tree's directory: the one output of the `npm_tree` action.
    fn treeDigest(b: Built) !executor.Digest {
        for (b.records, b.outcomes) |r, o| {
            if (r.payload != .npm_tree) continue;
            return outputsOf(o)[0].what.directory;
        }
        return error.NoTree;
    }

    /// The key of the `npm_tree` action.
    fn treeKey(b: Built) !executor.Digest {
        for (b.records, b.outcomes) |r, o| if (r.payload == .npm_tree) return keyOf(o);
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
    // Its graph is not deinitialised: the records name strings of its sessions, and their memory is `a`'s.
    var r: Repo = undefined;
    try r.init(a, lock);
    const recs = try analyse(a, &r);
    var registry: Registry = .{ .a = a };
    var sandbox: kit.Fake = .{ .behave = kit.echo };
    const outcomes = try a.alloc(executor.Outcome, recs.len);
    for (recs, outcomes) |rec, *outcome| {
        const inputs = try a.alloc(executor.Input, rec.inputs.len);
        for (rec.inputs, inputs) |in, *x| {
            const made = in.base.output;
            const out = for (outputsOf(outcomes[made.action])) |o| {
                if (std.mem.eql(u8, o.path, made.path)) break o;
            } else return error.InputNotMade;
            x.* = kit.inputOf(out);
        }
        var failure: executor.Failure = .{};
        outcome.* = executor.execute(a, .{ .record = rec, .inputs = inputs }, s, .shared, sandbox.sandbox(), .{ .fetcher = registry.fetcher() }, &failure) catch |e| {
            std.debug.print("{s} at {s}: {s}\n", .{ failure.action, failure.path, failure.message });
            return e;
        };
        if (outcome.* == .failed) return error.ActionFailed;
    }
    return .{ .records = recs, .outcomes = outcomes, .requests = registry.requests.items };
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
    var r: Repo = undefined;
    try r.init(a, lock);
    if (r.node()) |_| return error.Loaded else |e| if (e != error.Refused) return e;
    return r.graph.message;
}

test "npm_modules: an entry with os, cpu or libc is refused by name when the BUCK file loads (defect: a tree that is not the one npm ci makes, built without a word)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fsevents =
        \\{"name": "w", "lockfileVersion": 3, "packages": {"": {"name": "w"}, "node_modules/f": {"version": "1.0.0", "resolved": "https://registry.npmjs.org/f/-/f-1.0.0.tgz", "integrity": "sha512-EkfEqOAAguSauCUo8xVrmMpeYgt/kF0QduWsXsUocWGGiPM2fpksqw8Vx0TpH03blVzl0a/QYxv6O2HPwXRsDQ==", "optional": true, "os": ["darwin"]}}}
    ;
    try t.expect(std.mem.indexOf(u8, try loadRefusal(a, fsevents), "npm_modules: package-lock.json: packages[\"node_modules/f\"] has os, cpu or libc; choosing a target platform's packages is not built yet") != null);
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
