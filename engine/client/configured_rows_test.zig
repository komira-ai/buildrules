//! The tests of configured_rows.zig and of local_graph.zig's `write`: the rows of table `configured` a repository in memory gives, read
//! back with graphstore's decoder: which targets have a target row and which do not, the node rows a dependency and an execution
//! dependency reach, the parts each holds and each kind of read, a target whose own platform is no platform, a platform that is no
//! platform, a package that does not evaluate; the graph `write` stores with and without them; and an allocation refused at each call
//! site.
const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const bg = @import("buck2_graph");
const query = @import("query");
const configured_rows = @import("configured_rows.zig");
const local_graph = @import("local_graph.zig");
const ct = bg.configured;
const gs = bg.graph;
const t = std.testing;

const rules_text =
    \\execution_platforms = ["exec"]
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\
    \\[platforms]
    \\exec = "root//cfg:exec"
    \\
;

const prelude_bzl =
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\constraint_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {})
    \\constraint_value = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_setting": attrs.dep(providers = [ConstraintSettingInfo]),
    \\})
    \\platform = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),
    \\})
    \\
;

const cfg_build =
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\constraint_value(name = "mac_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
;

const defs_bzl =
    \\def _none(ctx):
    \\    return [DefaultInfo()]
    \\lib = rule(impl = _none, attrs = {
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\})
    \\gen = rule(impl = _none, attrs = {"runner": attrs.exec_dep(default = "//p:base")})
    \\
;

/// `p`: `base` (a source), `lib` (on `base`), `gen` (an execution dependency on `base`, which configures it for the execution platform),
/// `never` (compatible with `mac_os` only), `own` (its own `default_target_platform`) and `bad` (on `never`, so its configuration is
/// refused).
const p_build =
    \\load("//:defs.bzl", "gen", "lib")
    \\lib(name = "base", srcs = ["base.c"])
    \\lib(name = "lib", deps = [":base"])
    \\gen(name = "gen")
    \\lib(name = "never", target_compatible_with = ["//cfg:mac_os"])
    \\lib(name = "own", default_target_platform = "//cfg:linux")
    \\lib(name = "bad", deps = [":never"])
    \\
;

const repo = [_][2][]const u8{
    .{ "RULES.toml", rules_text },
    .{ "prelude/prelude.bzl", prelude_bzl },
    .{ "cfg/RULES", cfg_build },
    .{ "defs.bzl", defs_bzl },
    .{ "p/RULES", p_build },
    .{ "p/base.c", "int base;\n" },
};

const linux: labels.Label = .{ .cell = "root", .package = "cfg", .name = "linux" };

fn memTree(a: Allocator, files: []const [2][]const u8) !*tree.MemTree {
    const m = try a.create(tree.MemTree);
    m.* = try tree.MemTree.init(a);
    for (files) |f| try m.addFile(f[0], f[1]);
    return m;
}

/// The rows of `files`' packages `dirs`, configured as `options` says.
fn rowsOf(a: Allocator, gpa: Allocator, files: []const [2][]const u8, dirs: []const []const u8, options: configured_rows.Options, why: *[]const u8) ![]const gs.table.Entry {
    const m = try memTree(a, files);
    return rowsOfTree(a, gpa, m.tree(), dirs, options, why);
}

/// `rowsOf` over the tree `files`.
fn rowsOfTree(a: Allocator, gpa: Allocator, files: tree.Tree, dirs: []const []const u8, options: configured_rows.Options, why: *[]const u8) ![]const gs.table.Entry {
    var tf: tree.Failure = .{};
    var refusal: rules_toml.Refusal = .{};
    const rules = try a.create(rules_toml.Rules);
    rules.* = try rules_toml.load(a, "RULES.toml", try files.read(a, "RULES.toml", &tf), &refusal);
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = try labels.Resolver.init(a, rules, &lf);
    const packages = try a.alloc(labels.CellPath, dirs.len);
    for (dirs, packages) |d, *p| p.* = .{ .cell = "root", .path = d };
    return configured_rows.rows(a, gpa, .{ .files = files, .rules = rules, .resolver = resolver, .packages = packages }, options, why);
}

/// What the rows say, one line each, sorted: `target <label> -> <configured>`, and `node <configured> <rule> deps=<deps> exec=<platform>`.
fn describe(a: Allocator, rows: []const gs.table.Entry) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    for (rows, 0..) |e, i| {
        if (i > 0) try t.expect(std.mem.lessThan(u8, rows[i - 1].key, e.key));
        switch (e.key[0]) {
            ct.target_row => {
                const x = try ct.decodeTarget(e.value);
                try t.expectEqualSlices(u8, &ct.key(ct.target_row, gs.table.keys.h64(x.label)), e.key);
                try lines.append(a, try std.fmt.allocPrint(a, "target {s} -> {s}", .{ x.label, x.configured }));
            },
            ct.node_row => {
                const n = try ct.decodeNode(a, e.value);
                try t.expectEqualSlices(u8, &ct.key(ct.node_row, gs.table.keys.h64(n.configured)), e.key);
                const exec = if (n.execution) |x| x.name else "-";
                try lines.append(a, try std.fmt.allocPrint(a, "node {s} {s} deps={s} exec={s}", .{ n.configured, n.rule, try std.mem.join(a, ",", n.deps), exec }));
            },
            else => return error.TestUnexpectedResult,
        }
    }
    std.mem.sort([]const u8, lines.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    return std.mem.join(a, "\n", lines.items);
}

/// `text` with each configuration hash (`#` and the hex digits after it) cut, so that a test does not pin them.
fn unhashed(a: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) : (i += 1) {
        try out.append(a, text[i]);
        if (text[i] != '#') continue;
        while (i + 1 < text.len and std.ascii.isHex(text[i + 1])) i += 1;
    }
    return out.items;
}

test "configured_rows_for_a_platform: a target row for each target configured for it, a node row for each configured node reached" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const rows = try rowsOf(a, t.allocator, &repo, &.{ "p", "cfg" }, .{ .platform = linux, .engine = "engine 1" }, &why);
    // Not `never` (incompatible) nor `bad` (a dependency incompatible), nor the configuration rules of `cfg`. `base` twice: the target's
    // and the execution dependency's, for the execution platform. `own` for the platform given, not its own. Only `gen`, which has an
    // execution dependency, resolves an execution platform.
    try t.expectEqualStrings(
        \\node root//p:base (root//cfg:exec#) root//defs.bzl:lib deps= exec=-
        \\node root//p:base (root//cfg:linux#) root//defs.bzl:lib deps= exec=-
        \\node root//p:gen (root//cfg:linux#) root//defs.bzl:gen deps=root//p:base (root//cfg:exec#) exec=exec
        \\node root//p:lib (root//cfg:linux#) root//defs.bzl:lib deps=root//p:base (root//cfg:linux#) exec=-
        \\node root//p:own (root//cfg:linux#) root//defs.bzl:lib deps= exec=-
        \\target root//p:base -> root//p:base (root//cfg:linux#)
        \\target root//p:gen -> root//p:gen (root//cfg:linux#)
        \\target root//p:lib -> root//p:lib (root//cfg:linux#)
        \\target root//p:own -> root//p:own (root//cfg:linux#)
    , try unhashed(a, try describe(a, rows)));

    // The node row of base holds its parts: its source and the modules its package loaded, each with what it saw, and the engine.
    for (rows) |e| {
        if (e.key[0] != ct.node_row) continue;
        const n = try ct.decodeNode(a, e.value);
        if (!std.mem.startsWith(u8, n.configured, "root//p:base (root//cfg:linux#")) continue;
        try t.expectEqualStrings("root//p:base", n.label);
        try t.expectEqual(@as(usize, 1), n.sources.len);
        try t.expectEqualStrings("p/base.c", n.sources[0].path);
        var sha: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash("int base;\n", &sha, .{});
        try t.expectEqualSlices(u8, &sha, &n.sources[0].seen.file);
        // RULES.toml's `globals` and the rule file the build file loads.
        try t.expectEqual(@as(usize, 2), n.modules.len);
        try t.expectEqualStrings("defs.bzl", n.modules[0].path);
        try t.expectEqualStrings("prelude/prelude.bzl", n.modules[1].path);
        try t.expectEqualStrings("engine 1", n.engine);
        try t.expectEqualStrings("root//cfg:linux", n.configuration.name);
        var names: std.ArrayList([]const u8) = .empty;
        for (n.attributes) |x| try names.append(a, x.name);
        try t.expect(std.mem.indexOf(u8, try std.mem.join(a, " ", names.items), "deps") != null);
    }
}

test "configured_rows_for_each_target_platform: with no platform given, a target with its own is configured, the others are not" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const rows = try rowsOf(a, t.allocator, &repo, &.{"p"}, .{ .engine = "engine 1" }, &why);
    try t.expectEqualStrings(
        \\node root//p:own (root//cfg:linux#) root//defs.bzl:lib deps= exec=-
        \\target root//p:own -> root//p:own (root//cfg:linux#)
    , try unhashed(a, try describe(a, rows)));
}

test "configured_rows_without_own_platform: a target whose own platform is no platform, and one whose detector's is no label, have no row" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    // In `q`, `lost` names a platform target that does not exist, and `x` gets the platform RULES.toml's detector gives `q`, whose target
    // is no label: neither is configured. `p:own` still is.
    const files = [_][2][]const u8{
        .{ "RULES.toml", rules_text ++ "bad = \"not a label\"\n\n[[platform_detectors]]\npath = \"q\"\nplatform = \"bad\"\n" },
        .{ "q/RULES", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"lost\", default_target_platform = \"//cfg:nowhere\")\nlib(name = \"x\")\n" },
    } ++ repo[1..].*;
    const rows = try rowsOf(a, t.allocator, &files, &.{ "q", "p" }, .{ .engine = "engine 1" }, &why);
    try t.expectEqualStrings(
        \\node root//p:own (root//cfg:linux#) root//defs.bzl:lib deps= exec=-
        \\target root//p:own -> root//p:own (root//cfg:linux#)
    , try unhashed(a, try describe(a, rows)));
}

test "configured_rows_record_each_kind_of_read: a node row holds a read of a file, of a symlink, and one that failed, by its class" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const files = repo ++ [_][2][]const u8{
        .{ "r/RULES", "load(\"//:defs.bzl\", \"lib\")\nlib(name = \"t\", srcs = [\"bad.c\", \"good.c\", \"link\"])\n" },
        .{ "r/bad.c", "bad\n" },
        .{ "r/good.c", "good\n" },
    };
    const m = try memTree(a, &files);
    // A symlink is a file of the package (engine/attrs); its read is of another kind than a file's.
    try m.addSymlink("r/link", "good.c");
    // The digest of `r/bad.c` fails: its read is the failure's class.
    var faulty: DigestFault = .{ .inner = m.tree(), .path = "r/bad.c" };
    const rows = try rowsOfTree(a, t.allocator, faulty.view(), &.{"r"}, .{ .platform = linux, .engine = "engine 1" }, &why);
    var seen: std.ArrayList([]const u8) = .empty;
    for (rows) |e| {
        if (e.key[0] != ct.node_row) continue;
        const n = try ct.decodeNode(a, e.value);
        for (n.sources) |r| try seen.append(a, try std.fmt.allocPrint(a, "{s} {s}{s}", .{ r.path, @tagName(r.seen), if (r.seen == .failed) try std.mem.concat(a, u8, &.{ " ", r.seen.failed }) else "" }));
    }
    try t.expectEqualStrings("r/bad.c failed unreadable\nr/good.c file\nr/link other", try std.mem.join(a, "\n", seen.items));
}

/// A tree over `inner` whose `digest` of `path` fails as unreadable.
const DigestFault = struct {
    inner: tree.Tree,
    path: []const u8,

    fn view(self: *DigestFault) tree.Tree {
        return .{ .ptr = self, .vtable = &vtable };
    }

    const vtable: tree.Tree.VTable = .{ .read = read, .list = list, .stat = stat, .digest = digest };

    fn read(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const u8 {
        const self: *DigestFault = @ptrCast(@alignCast(ptr));
        return self.inner.read(a, path, failure);
    }

    fn list(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error![]const tree.Entry {
        const self: *DigestFault = @ptrCast(@alignCast(ptr));
        return self.inner.list(a, path, failure);
    }

    fn stat(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!tree.Stat {
        const self: *DigestFault = @ptrCast(@alignCast(ptr));
        return self.inner.stat(a, path, failure);
    }

    fn digest(ptr: *anyopaque, a: Allocator, path: []const u8, failure: *tree.Failure) tree.Error!?tree.Digest {
        const self: *DigestFault = @ptrCast(@alignCast(ptr));
        if (std.mem.eql(u8, path, self.path)) return tree.fail(a, failure, .unreadable, path, &.{"refused by the test"});
        return self.inner.digest(a, path, failure);
    }
};

test "configured_rows_skip_a_package_that_fails: a package that does not evaluate gives no row, and the others theirs" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    // `q` fails to evaluate: its targets have no row, and `p`'s still do.
    const files = repo ++ [_][2][]const u8{.{ "q/RULES", "fail(\"boom\")\n" }};
    const rows = try rowsOf(a, t.allocator, &files, &.{ "q", "p" }, .{ .platform = linux, .engine = "engine 1" }, &why);
    const all = try rowsOf(a, t.allocator, &repo, &.{"p"}, .{ .platform = linux, .engine = "engine 1" }, &why);
    try t.expectEqualStrings(try describe(a, all), try describe(a, rows));
}

test "configured_rows_platform_refused: a platform that is no platform target refuses every row, with the configuration's message" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    const nowhere: labels.Label = .{ .cell = "root", .package = "cfg", .name = "nowhere" };
    try t.expectError(error.Refused, rowsOf(a, t.allocator, &repo, &.{"p"}, .{ .platform = nowhere, .engine = "engine 1" }, &why));
    try t.expect(std.mem.indexOf(u8, why, "nowhere") != null);
}

test "local_graph_write_configured: the graph written with a platform lists table configured, the one without does not, and each reads" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try memTree(a, &repo);
    var why: []const u8 = "";
    for ([_]bool{ true, false }) |configure| {
        var memory: query.write_graph.MemoryStore = .{ .a = a };
        const options: ?configured_rows.Options = if (configure) .{ .platform = linux, .engine = "engine 1" } else null;
        const w = try local_graph.write(a, t.allocator, m.tree(), memory.store(), .{ .configure = options }, &why);
        try t.expectEqualStrings("root", w.cell);
        var r = try gs.GraphReader.open(t.allocator, memory.store(), local_graph.space, .head);
        defer r.deinit();
        const listed = gs.manifest.schemaVersion(r.manifest(), ct.name);
        if (configure) {
            try t.expectEqual(@as(?u32, ct.version), listed);
            const v = (try r.get(ct.name, &ct.key(ct.target_row, gs.table.keys.h64("root//p:lib")))).?;
            try t.expectEqualStrings("root//p:lib", (try ct.decodeTarget(v)).label);
        } else {
            try t.expectEqual(@as(?u32, null), listed);
        }
        try t.expect((try r.get("targets", &gs.table.keys.h64("root//p:lib"))) != null);
    }
}

test "local_graph_write_refused: a platform that is no platform, and a base that is no manifest, refuse the write with the reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const m = try memTree(a, &repo);
    var memory: query.write_graph.MemoryStore = .{ .a = a };
    var why: []const u8 = "";
    const nowhere: labels.Label = .{ .cell = "root", .package = "cfg", .name = "nowhere" };
    try t.expectError(error.Refused, local_graph.write(a, t.allocator, m.tree(), memory.store(), .{ .configure = .{ .platform = nowhere, .engine = "engine 1" } }, &why));
    try t.expect(std.mem.indexOf(u8, why, "nowhere") != null);
    try t.expectError(error.Refused, local_graph.write(a, t.allocator, m.tree(), memory.store(), .{ .trunk = 2, .base = @splat(9) }, &why));
    try t.expect(std.mem.startsWith(u8, why, "cannot write the graph: "));
    // Nothing was written: the space has no head.
    try t.expectError(error.NotFound, gs.GraphReader.open(t.allocator, memory.store(), local_graph.space, .head));
}

test "configured_rows_out_of_memory: an allocation refused at each of its call sites ends the rows, and a write with them, out of memory" {
    const Run = struct {
        fn run(a: Allocator) !void {
            var why: []const u8 = "";
            // `write` answers a failure of graphstore's writer as a refusal that names it, out of memory included (local_graph.zig).
            const m = try memTree(a, &repo);
            var memory: query.write_graph.MemoryStore = .{ .a = a };
            _ = local_graph.write(a, a, m.tree(), memory.store(), .{ .configure = .{ .platform = linux, .engine = "engine 1" } }, &why) catch |e| switch (e) {
                error.OutOfMemory => return e,
                error.Refused => return if (std.mem.eql(u8, why, "cannot write the graph: OutOfMemory")) error.OutOfMemory else e,
            };
            _ = try rowsOf(a, a, &repo, &.{ "p", "cfg" }, .{ .platform = linux, .engine = "engine 1" }, &why);
            const nowhere: labels.Label = .{ .cell = "root", .package = "cfg", .name = "nowhere" };
            if (rowsOf(a, a, &repo, &.{"p"}, .{ .platform = nowhere, .engine = "engine 1" }, &why)) |_| return error.TestUnexpectedResult else |e| if (e != error.Refused) return e;
            _ = try rowsOf(a, a, &repo, &.{"p"}, .{ .engine = "engine 1" }, &why);
        }
    };
    try sweep(Run.run);
}

/// Runs `f` with an allocator over an arena: once refusing nothing, then once for each allocation of that run from a call stack no earlier
/// one had, refusing it and every one after; each such run must end in `error.OutOfMemory`.
fn sweep(comptime f: fn (Allocator) anyerror!void) !void {
    var plan = std.heap.ArenaAllocator.init(t.allocator);
    defer plan.deinit();
    var stacks: std.ArrayList(u64) = .empty;
    {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .stacks = &stacks, .stacks_a = plan.allocator() };
        try f(r.allocator());
        try t.expect(!r.failed);
    }
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    for (stacks.items, 0..) |stack, i| {
        if ((try seen.getOrPut(plan.allocator(), stack)).found_existing) continue;
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .refuse_from = i };
        try t.expectError(error.OutOfMemory, f(r.allocator()));
        try t.expect(r.refused);
    }
}

/// An allocator over `under` that counts its allocations and refuses each from the `refuse_from`th on, and every resize and remap. With
/// `stacks`, it appends there (in `stacks_a`) a hash of the call stack of each allocation it makes.
const Refuser = struct {
    under: Allocator,
    refuse_from: ?usize = null,
    stacks: ?*std.ArrayList(u64) = null,
    stacks_a: Allocator = undefined,
    count: usize = 0,
    refused: bool = false,
    failed: bool = false,

    fn allocator(r: *Refuser) Allocator {
        return .{ .ptr = r, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        if (r.refuse_from) |from| if (r.count >= from) {
            r.refused = true;
            return null;
        };
        if (r.stacks) |s| s.append(r.stacks_a, stackHash()) catch {
            r.failed = true;
        };
        r.count += 1;
        return r.under.rawAlloc(len, alignment, ret);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        r.under.rawFree(memory, alignment, ret);
    }
};

/// A hash of the return addresses of the calls on the stack, by its frame pointers (the tests are built in Debug, which keeps them).
fn stackHash() u64 {
    var h = std.hash.Wyhash.init(0);
    var it = std.debug.StackIterator.init(null, null);
    defer it.deinit();
    while (it.next()) |address| h.update(std.mem.asBytes(&address));
    return h.final();
}

/// The coverage runner's step between the runs of a sweep (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`); nothing under
/// zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
