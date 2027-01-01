//! What the tests that compare the engine's actions with Buck2's share (upstream_test.zig for the prelude's generic rules,
//! android_test.zig for its Android rules, apple_test.zig for its Apple rules, cxx_test.zig for its C/C++ rules, go_test.zig for its Go
//! rules, jvm_test.zig for its JVM rules, langs_test.zig for its other rules, python_test.zig for its Python rules, rust_test.zig for
//! its Rust rules): a fixture project (testdata/project, or testdata/apple_project) with the prelude mounted and Buck2's listing of it
//! (`Upstream`), the comparison of a list of rules for both target platforms with the rules an exclusions file lists (`compareRules`),
//! and the helpers of the tests of a missing attribute, of a platform's flags and of a changed flag order.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const listing = @import("listing.zig");
const project = @import("project.zig");
const t = std.testing;

/// The machine the tests run on (their target is linux x86_64 only), which `host_info()` describes to the prelude as Buck2's would.
const farm_machine: rule.load_natives.Machine = .{ .system = .linux, .arch = .x86_64 };

pub const linux = "root//platforms:linux-x86_64";
pub const macos = "root//platforms:macos-arm64";
pub const platforms = [_][]const u8{ linux, macos };

/// One rule under test: its name, and the target of the fixture project that calls it.
pub const Rule = [2][]const u8;

fn work(a: Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.path.join(a, &.{ w, sub });
}

fn readWork(a: Allocator, sub: []const u8) ![]u8 {
    return std.fs.cwd().readFileAlloc(a, try work(a, sub), 16 << 20);
}

/// The engine's actions of one target, and the directory of its outputs.
pub const Engine = struct { actions: []const listing.Action, dir: []const u8 };

/// The fixture project with the prelude mounted, and Buck2's listing.
pub const Upstream = struct {
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    repository: tree.MemTree,
    dir: std.fs.Dir,
    dir_tree: tree.DirTree,
    external: tree.ExternalTree,
    mounts: [1]tree.loader.Mount,
    p: project.Project,
    buck2: listing.Listing,

    /// The project testdata/project and Buck2's listing of it.
    pub fn init(u: *Upstream, a: Allocator) !void {
        return u.initProject(a, "project", "buck2_actions.txt");
    }

    /// The project `dir` and Buck2's listing of it `actions`, each a file of the tests' directory.
    pub fn initProject(u: *Upstream, a: Allocator, dir: []const u8, actions: []const u8) !void {
        u.repository = try tree.MemTree.init(a);
        try copyProject(a, &u.repository, try work(a, dir), "");
        // The cell `none` (where RULES.toml's aliases of Buck2's own cells point) is an empty directory, which git does not keep.
        try u.repository.addDir("none");
        var refusal: rules_toml.Refusal = .{};
        u.rules = try a.create(rules_toml.Rules);
        u.rules.* = try rules_toml.load(a, "RULES.toml", try readWork(a, try std.fs.path.join(a, &.{ dir, "RULES.toml" })), &refusal);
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
            .natives = try project.natives(a),
        });
        var lr: listing.Refusal = .{};
        u.buck2 = listing.parse(a, try readWork(a, actions), &lr) catch |e| {
            std.debug.print("{s}:{d}: {s}\n", .{ actions, lr.line, lr.message });
            return e;
        };
    }

    pub fn deinit(u: *Upstream) void {
        u.p.deinit();
        u.dir.close();
    }

    /// The engine's actions of `target` for `platform`, and the directory of its outputs; or null and the failure's message in `failed`.
    pub fn engine(u: *Upstream, a: Allocator, target: []const u8, platform: []const u8, failed: *[]const u8) !?Engine {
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
    pub fn differences(u: *Upstream, a: Allocator, target: []const u8, platform: []const u8) ![]const []const u8 {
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

/// The rules the exclusions file `file` (a file of the tests' directory) lists: the target of each `<target>: <reason>` line.
fn excluded(a: Allocator, file: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, try readWork(a, file), '\n');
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

/// Compares the engine's actions of each of `rules` with Buck2's, for each target platform, and prints the comparison (`matching N/M`
/// and each difference) to the test's log. Returns how many rules are wrong: a rule of `rules` that does not match and that the exclusions
/// file `file` does not list, a rule of `rules` it lists that matches, and a target it lists that is none of `known` (the rules the file
/// is for, of which `rules` are some or all).
pub fn compareRules(a: Allocator, u: *Upstream, rules: []const Rule, known: []const Rule, file: []const u8) !usize {
    const skip = try excluded(a, file);
    var log: std.Io.Writer.Allocating = .init(a);
    var matching: usize = 0;
    var wrong: usize = 0;
    for (rules) |r| {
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
        for (known) |r| {
            if (std.mem.eql(u8, r[1], s)) break;
        } else {
            try log.writer.print("NOT A RULE of the fixture project, but excluded: {s}\n", .{s});
            wrong += 1;
        }
    }
    try log.writer.print("matching {d}/{d}, excluded {d}\n", .{ matching, rules.len, skip.len });
    std.debug.print("\n{s}", .{log.written()});
    return wrong;
}

/// The line of `message` that holds `Missing`, without a leading `error: `, or null.
pub fn missingLine(message: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, message, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "Missing") == null) continue;
        const trimmed = std.mem.trim(u8, line, " ");
        return if (std.mem.startsWith(u8, trimmed, "error: ")) trimmed["error: ".len..] else trimmed;
    }
    return null;
}

/// Every compared value of `actions`, joined, for a search.
pub fn allValues(a: Allocator, actions: []const listing.Action) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (actions) |x| for (x.attrs) |at| {
        try out.appendSlice(a, at.value);
        try out.append(a, '\n');
    };
    return out.items;
}

/// `text` with the first `x` and the first `y` after it swapped.
pub fn swapped(a: Allocator, text: []const u8, x: []const u8, y: []const u8) ![]const u8 {
    const i = std.mem.indexOf(u8, text, x) orelse return text;
    const j = std.mem.indexOfPos(u8, text, i + x.len, y) orelse return text;
    return std.mem.concat(a, u8, &.{ text[0..i], y, text[i + x.len .. j], x, text[j + y.len ..] });
}
