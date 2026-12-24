//! The prelude's generic rules (genrule, export_file, filegroup, alias, command_alias, sh_binary, sh_test, test_suite, http_file,
//! http_archive, remote_file, zip_file) analysed by the engine over the fixture project testdata/project, with Buck2's prelude at the commit
//! its RULES.toml pins (engine/rules_toml's `:buck2`, unpacked), and their actions compared with those the pinned Buck2 release lists for
//! the same project in this build (`:buck2_actions`, tools/buck2_cases/prelude_actions.zig). The project's build files are named
//! `BUCK.fixture` in the repository (so that they are no packages of it); the tests read each as `BUCK`, as Buck2's project does.
//!
//! A rule matches when, for each target platform of the project, its target's actions match Buck2's (listing.zig's `compare`). The rules
//! that do not match yet are listed in testdata/excluded.txt, each with its reason: a rule listed there that matches fails the test, as
//! does a rule not listed that does not. The tests print the comparison (`matching N/M` and each difference) to the test's log.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const check_load = @import("check_load");
const listing = @import("listing.zig");
const project = @import("project.zig");
const t = std.testing;

/// The machine the tests run on (their target is linux x86_64 only), which `host_info()` describes to the prelude as Buck2's would.
const farm_machine: rule.load_natives.Machine = .{ .system = .linux, .arch = .x86_64 };

/// The target of each rule in the fixture project.
const rules_under_test = [_][2][]const u8{
    .{ "alias", "root//alias:a" },
    .{ "command_alias", "root//command_alias:c" },
    .{ "export_file", "root//export_file:e" },
    .{ "filegroup", "root//filegroup:f" },
    .{ "genrule", "root//genrule:g" },
    .{ "http_archive", "root//http_archive:ha" },
    .{ "http_file", "root//http_file:h" },
    .{ "remote_file", "root//remote_file:r" },
    .{ "sh_binary", "root//sh_binary:s" },
    .{ "sh_test", "root//sh_test:t" },
    .{ "test_suite", "root//test_suite:ts" },
    .{ "zip_file", "root//zip_file:z" },
};

const linux = "root//platforms:linux-x86_64";
const macos = "root//platforms:macos-arm64";
const platforms = [_][]const u8{ linux, macos };

fn work(a: Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.path.join(a, &.{ w, sub });
}

fn readWork(a: Allocator, sub: []const u8) ![]u8 {
    return std.fs.cwd().readFileAlloc(a, try work(a, sub), 16 << 20);
}

/// The fixture project with the prelude mounted, and Buck2's listing.
const Upstream = struct {
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    repository: tree.MemTree,
    dir: std.fs.Dir,
    dir_tree: tree.DirTree,
    external: tree.ExternalTree,
    mounts: [1]tree.loader.Mount,
    p: project.Project,
    buck2: listing.Listing,

    fn init(u: *Upstream, a: Allocator) !void {
        u.repository = try tree.MemTree.init(a);
        try copyProject(a, &u.repository, try work(a, "project"), "");
        // The cell `none` (where RULES.toml's aliases of Buck2's own cells point) is an empty directory, which git does not keep.
        try u.repository.addDir("none");
        var refusal: rules_toml.Refusal = .{};
        u.rules = try a.create(rules_toml.Rules);
        u.rules.* = try rules_toml.load(a, "RULES.toml", try readWork(a, "project/RULES.toml"), &refusal);
        var lf: labels.Failure = .{};
        u.resolver = try a.create(labels.Resolver);
        u.resolver.* = try labels.Resolver.init(a, u.rules, &lf);
        const cell = for (u.rules.external_cells) |*c| {
            if (std.mem.eql(u8, c.name, "prelude")) break c;
        } else return error.NoPreludeCell;
        const at = try std.fs.path.join(a, &.{ try work(a, "buck2"), try std.mem.concat(a, u8, &.{ "buck2-", cell.commit }), cell.subdir });
        u.dir = try std.fs.cwd().openDir(at, .{ .iterate = true });
        u.dir_tree = tree.DirTree.init(u.dir);
        u.external = tree.ExternalTree.init(a, u.dir_tree.tree(), u.rules, cell);
        u.mounts = .{.{ .cell = "prelude", .tree = u.external.tree() }};
        u.p.init(a, .{
            .gpa = t.allocator,
            .rules = u.rules,
            .resolver = u.resolver,
            .repository = u.repository.tree(),
            .external = &u.mounts,
            .machine = farm_machine,
            .natives = try check_load.corpus.natives(a),
        });
        var lr: listing.Refusal = .{};
        u.buck2 = listing.parse(a, try readWork(a, "buck2_actions.txt"), &lr) catch |e| {
            std.debug.print("buck2_actions.txt:{d}: {s}\n", .{ lr.line, lr.message });
            return e;
        };
    }

    fn deinit(u: *Upstream) void {
        u.p.deinit();
        u.dir.close();
    }

    /// The engine's actions of `target` for `platform`, and the directory of its outputs; or null and the failure's message in `failed`.
    fn engine(u: *Upstream, a: Allocator, target: []const u8, platform: []const u8, failed: *[]const u8) !?struct { actions: []const listing.Action, dir: []const u8 } {
        var failure: project.Failure = .{};
        const r = u.p.analyse(target, platform, &failure) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Failed => {
                failed.* = failure.message;
                return null;
            },
        };
        return .{ .actions = try listing.fromRecords(a, r.actions), .dir = (try listing.targetDir(a, r.label, .engine)) orelse "" };
    }

    /// The differences of `target` for `platform` between Buck2's listing and the engine's (listing.zig's `compare`), or the failure of
    /// either side as one line.
    fn differences(u: *Upstream, a: Allocator, target: []const u8, platform: []const u8) ![]const []const u8 {
        const want = u.buck2.find(target, platform) orelse return try one(a, "Buck2's listing has no such target", target, platform);
        var failed: []const u8 = "";
        const got = try u.engine(a, target, platform, &failed) orelse return try one(a, failed, target, platform);
        return listing.compare(a, want.actions, (try listing.targetDir(a, want.label, .buck2)) orelse "", got.actions, got.dir);
    }
};

fn one(a: Allocator, why: []const u8, target: []const u8, platform: []const u8) ![]const []const u8 {
    const lines = try a.alloc([]const u8, 1);
    lines[0] = try std.fmt.allocPrint(a, "{s} for {s}: {s}", .{ target, platform, why });
    return lines;
}

/// Copies the files of the directory `path` into `mem` below `prefix`, a file `X.fixture` as `X`.
fn copyProject(a: Allocator, mem: *tree.MemTree, path: []const u8, prefix: []const u8) !void {
    var dir = try std.fs.cwd().openDir(path, .{ .iterate = true });
    defer dir.close();
    var it = dir.iterate();
    while (try it.next()) |e| {
        const name = if (std.mem.endsWith(u8, e.name, ".fixture")) e.name[0 .. e.name.len - ".fixture".len] else e.name;
        const sub = if (prefix.len == 0) try a.dupe(u8, name) else try std.fs.path.join(a, &.{ prefix, name });
        const from = try std.fs.path.join(a, &.{ path, e.name });
        switch (e.kind) {
            .directory => {
                try mem.addDir(sub);
                try copyProject(a, mem, from, sub);
            },
            else => try mem.addFile(sub, try std.fs.cwd().readFileAlloc(a, from, 1 << 20)),
        }
    }
}

/// The rules testdata/excluded.txt lists: the target of each `<target>: <reason>` line.
fn excluded(a: Allocator) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, try readWork(a, "excluded.txt"), '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        try out.append(a, line[0 .. std.mem.indexOf(u8, line, ": ") orelse line.len]);
    }
    return out.items;
}

fn has(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

test "aquery: each generic rule of the prelude gives the actions Buck2 gives it, for linux x86_64 and macos arm64, but the rules excluded with their reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const skip = try excluded(a);
    var log: std.Io.Writer.Allocating = .init(a);
    var matching: usize = 0;
    var wrong: usize = 0;
    for (rules_under_test) |r| {
        var lines: std.ArrayList([]const u8) = .empty;
        for (platforms) |p| try lines.appendSlice(a, try u.differences(a, r[1], p));
        const matches = lines.items.len == 0;
        const listed = has(skip, r[1]);
        matching += @intFromBool(matches);
        wrong += @intFromBool(matches == listed);
        try log.writer.print("{s} {s} ({s})\n", .{ if (matches) "MATCH" else if (listed) "excluded" else "DIFFERS", r[0], r[1] });
        if (matches and listed) try log.writer.print("  matches, but excluded\n", .{});
        for (lines.items) |l| try log.writer.print("  {s}\n", .{l});
    }
    for (skip) |s| {
        for (rules_under_test) |r| {
            if (std.mem.eql(u8, r[1], s)) break;
        } else {
            try log.writer.print("NOT A RULE of the fixture project, but excluded: {s}\n", .{s});
            wrong += 1;
        }
    }
    try log.writer.print("matching {d}/{d}, excluded {d}\n", .{ matching, rules_under_test.len, skip.len });
    std.debug.print("\n{s}", .{log.written()});
    try t.expectEqual(@as(usize, 0), wrong);
}

/// The line of `message` that holds `Missing`, without a leading `error: `, or null.
fn missingLine(message: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, message, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "Missing") == null) continue;
        const trimmed = std.mem.trim(u8, line, " ");
        return if (std.mem.startsWith(u8, trimmed, "error: ")) trimmed["error: ".len..] else trimmed;
    }
    return null;
}

test "aquery: a rule called without a required attribute fails its package with Buck2's text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const want = missingLine(u.buck2.failure("root//missing:") orelse return error.NoBuck2Failure) orelse return error.NoMissingLine;
    const message = (try u.p.packageFailure("missing")) orelse return error.PackageLoaded;
    std.debug.print("\nBuck2: {s}\nengine: {s}\n", .{ want, message });
    try t.expectEqualStrings("Missing named-only parameter `main` for call to `sh_binary`", want);
    try t.expectEqualStrings(want, missingLine(message) orelse return error.NoMissingLine);
}

/// Every compared value of `actions`, joined, for a search.
fn allValues(a: Allocator, actions: []const listing.Action) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (actions) |x| for (x.attrs) |at| {
        try out.appendSlice(a, at.value);
        try out.append(a, '\n');
    };
    return out.items;
}

test "aquery: one target analysed for linux x86_64 and for macos arm64 takes the flag each platform selects, as Buck2's does" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const target = "root//genrule:g";
    for ([_][3][]const u8{ .{ linux, "--linux-only", "--macos-only" }, .{ macos, "--macos-only", "--linux-only" } }) |c| {
        var failed: []const u8 = "";
        const got = (try u.engine(a, target, c[0], &failed)) orelse {
            std.debug.print("{s}\n", .{failed});
            return error.AnalysisFailed;
        };
        const engine_text = try allValues(a, got.actions);
        const buck2_text = try allValues(a, (u.buck2.find(target, c[0]) orelse return error.NoBuck2Target).actions);
        for ([_][]const u8{ engine_text, buck2_text }) |text| {
            try t.expect(std.mem.indexOf(u8, text, c[1]) != null);
            try t.expect(std.mem.indexOf(u8, text, c[2]) == null);
        }
        try t.expectEqual(@as(usize, 0), (try u.differences(a, target, c[0])).len);
    }
}

/// `text` with the first `x` and the first `y` after it swapped.
fn swapped(a: Allocator, text: []const u8, x: []const u8, y: []const u8) ![]const u8 {
    const i = std.mem.indexOf(u8, text, x) orelse return text;
    const j = std.mem.indexOfPos(u8, text, i + x.len, y) orelse return text;
    return std.mem.concat(a, u8, &.{ text[0..i], y, text[i + x.len .. j], x, text[j + y.len ..] });
}

test "aquery: the engine's genrule with two of its flags in the other order no longer matches Buck2's, and the difference names the action" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const target = "root//genrule:g";
    const want = u.buck2.find(target, linux) orelse return error.NoBuck2Target;
    const want_dir = (try listing.targetDir(a, want.label, .buck2)).?;
    var failed: []const u8 = "";
    const got = (try u.engine(a, target, linux, &failed)) orelse {
        std.debug.print("{s}\n", .{failed});
        return error.AnalysisFailed;
    };
    try t.expectEqual(@as(usize, 0), (try listing.compare(a, want.actions, want_dir, got.actions, got.dir)).len);
    // The defect: `--second-flag` before `--first-flag`, in every value that holds them.
    const changed = try a.alloc(listing.Action, got.actions.len);
    var touched: usize = 0;
    for (got.actions, changed) |x, *y| {
        const attrs = try a.alloc(listing.Attr, x.attrs.len);
        for (x.attrs, attrs) |at, *b| {
            b.* = .{ .name = at.name, .value = try swapped(a, at.value, "--first-flag", "--second-flag") };
            touched += @intFromBool(b.value.ptr != at.value.ptr);
        }
        y.* = .{ .attrs = attrs, .outputs = x.outputs };
    }
    try t.expect(touched != 0);
    const lines = try listing.compare(a, want.actions, want_dir, changed, got.dir);
    std.debug.print("\n", .{});
    for (lines) |l| std.debug.print("{s}\n", .{l});
    try t.expectEqual(touched, lines.len);
    for (lines) |l| try t.expect(std.mem.startsWith(u8, l, "action ") and std.mem.indexOf(u8, l, "--second-flag --first-flag") != null);
}
