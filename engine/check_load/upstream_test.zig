//! Buck2's prelude at the commit RULES.toml pins (the archive of the commit, unpacked: engine/rules_toml's `:buck2`), loaded in the
//! project testdata/RULES.toml describes. Every `.bzl` file of it loads but those testdata/excluded.txt lists, which fail as they fail in
//! Buck2; the rules a build file gets from it are those the pinned Buck2 release prints for the same build file
//! (testdata/rules_probe.star) in this build (`:buck2_rules`, tools/buck2_cases/prelude_rules.zig); the order the files are loaded in
//! changes neither. The tests print what they found (`loaded N/M`, the stubs, the rules) to the test's log.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const corpus = @import("corpus.zig");
const t = std.testing;

/// The machine the tests run on (their target is linux x86_64 only), which `host_info()` describes to the prelude as Buck2's would.
const farm_machine: rule.load_natives.Machine = .{ .system = .linux, .arch = .x86_64 };

/// How many `.bzl` files the prelude has at the pinned commit (`find prelude -name '*.bzl' | wc -l` in the archive).
const files_at_pin = 586;

fn work(a: Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.path.join(a, &.{ w, sub });
}

fn readWork(a: Allocator, sub: []const u8) ![]u8 {
    return std.fs.cwd().readFileAlloc(a, try work(a, sub), 1 << 20);
}

/// The prelude mounted in the project: RULES.toml, the repository (the empty cells and the build file of the probe), the prelude's
/// directory behind its pin.
const Upstream = struct {
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,
    repository: tree.MemTree,
    dir: std.fs.Dir,
    dir_tree: tree.DirTree,
    external: tree.ExternalTree,
    mounts: [1]tree.loader.Mount,

    fn init(u: *Upstream, a: Allocator) !void {
        var refusal: rules_toml.Refusal = .{};
        u.rules = try a.create(rules_toml.Rules);
        u.rules.* = try rules_toml.load(a, "RULES.toml", try readWork(a, "project/RULES.toml"), &refusal);
        var lf: labels.Failure = .{};
        u.resolver = try a.create(labels.Resolver);
        u.resolver.* = try labels.Resolver.init(a, u.rules, &lf);
        u.repository = try tree.MemTree.init(a);
        try u.repository.addDir("none");
        try u.repository.addDir("toolchains");
        try u.repository.addFile("BUCK", try readWork(a, "project/rules_probe.star"));
        const cell = try prelude(u.rules);
        const at = try std.fs.path.join(a, &.{ try work(a, "buck2"), try std.mem.concat(a, u8, &.{ "buck2-", cell.commit }), cell.subdir });
        u.dir = try std.fs.cwd().openDir(at, .{ .iterate = true });
        u.dir_tree = tree.DirTree.init(u.dir);
        u.external = tree.ExternalTree.init(a, u.dir_tree.tree(), u.rules, cell);
        u.mounts = .{.{ .cell = "prelude", .tree = u.external.tree() }};
    }

    fn deinit(u: *Upstream) void {
        u.dir.close();
    }

    fn check(u: *Upstream, a: Allocator, order: ?[]const usize) !corpus.Report {
        var r: corpus.Refusal = .{};
        return corpus.check(a, .{
            .gpa = t.allocator,
            .rules = u.rules,
            .resolver = u.resolver,
            .repository = u.repository.tree(),
            .external = &u.mounts,
            .cell = "prelude",
            .natives = try corpus.natives(a),
            .machine = farm_machine,
        }, order, &r) catch |e| {
            std.debug.print("{s}\n", .{r.message});
            return e;
        };
    }
};

fn prelude(rules: *const rules_toml.Rules) !*const rules_toml.ExternalCell {
    for (rules.external_cells) |*c| if (std.mem.eql(u8, c.name, "prelude")) return c;
    return error.NoPreludeCell;
}

/// The lines of a testdata file that are not comments: of a `prelude//path: reason` line, the path, when `before_colon`.
fn entries(a: Allocator, text: []const u8, before_colon: bool) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (line.len == 0 or line[0] == '#') continue;
        try out.append(a, if (before_colon) line[0 .. std.mem.indexOf(u8, line, ": ") orelse line.len] else line);
    }
    return out.items;
}

fn has(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

test "check_load: every .bzl file of the pinned prelude loads, but the files Buck2 refuses too, each listed with its reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    var report = try u.check(a, null);
    defer report.deinit();
    const excluded = try entries(a, try readWork(a, "excluded.txt"), true);
    var log: std.Io.Writer.Allocating = .init(a);
    var wrong: usize = 0;
    for (report.files) |f| {
        const listed = has(excluded, f.file);
        if (f.failure) |x| {
            try log.writer.print("{s} {s}: {s} [{s}]\n", .{ if (listed) "excluded" else "FAILED", f.file, x.message, x.place });
        } else if (listed) try log.writer.print("LOADED, but excluded: {s}\n", .{f.file});
        wrong += @intFromBool(listed == (f.failure == null));
    }
    for (excluded) |e| {
        for (report.files) |f| {
            if (std.mem.eql(u8, f.file, e)) break;
        } else {
            try log.writer.print("NOT A FILE of the prelude, but excluded: {s}\n", .{e});
            wrong += 1;
        }
    }
    try log.writer.print("loaded {d}/{d}, excluded {d}\nstubs {d}:", .{ report.loaded(), report.files.len, excluded.len, rule.stubs.all.len });
    for (rule.stubs.all) |n| try log.writer.print(" {s}", .{n});
    try log.writer.print("\nrules defined {d}\n", .{report.rules.len});
    std.debug.print("\n{s}", .{log.written()});
    try t.expectEqual(@as(usize, 0), wrong);
    try t.expectEqual(@as(usize, files_at_pin), report.files.len);
    try t.expectEqual(report.files.len - excluded.len, report.loaded());
}

/// The rules the engine gives the build file of the probe, in the order it prints them.
fn engineRules(a: Allocator, u: *Upstream) ![]const []const u8 {
    var printed: std.Io.Writer.Allocating = .init(a);
    var failure: rule.package.Failure = .{};
    var p = rule.evalPackage(a, .{
        .gpa = t.allocator,
        .resolver = u.resolver,
        .rules = u.rules,
        .repository = u.repository.tree(),
        .external = &u.mounts,
        .package = .{ .cell = "root", .path = "" },
        .print = &printed.writer,
        .natives = try corpus.natives(a),
        .machine = farm_machine,
    }, &failure) catch |e| {
        std.debug.print("{s}\n", .{failure.rendered});
        return e;
    };
    defer p.deinit();
    var got: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, printed.written(), '\n');
    while (lines.next()) |line| if (std.mem.startsWith(u8, line, "RULE ")) try got.append(a, line["RULE ".len..]);
    return got.items;
}

test "check_load: the rules a build file gets from the prelude are the rules Buck2 gives it at the pin" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const got = try engineRules(a, &u);
    const want = try entries(a, try readWork(a, "buck2_rules.txt"), false);
    var log: std.Io.Writer.Allocating = .init(a);
    for (want) |n| if (!has(got, n)) try log.writer.print("missing (Buck2 has it): {s}\n", .{n});
    for (got) |n| if (!has(want, n)) try log.writer.print("extra (Buck2 has not): {s}\n", .{n});
    try log.writer.print("rules {d} (Buck2: {d}):", .{ got.len, want.len });
    for (got) |n| try log.writer.print(" {s}", .{n});
    std.debug.print("\n{s}\n", .{log.written()});
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "check_load: neither Buck2 nor the engine gives a build file a rule named prebuilt_rust_library or rust_toolchain at the pin" {
    // At the pin the prelude has no `prebuilt_rust_library` rule, and its Rust toolchain rule is prelude//toolchains:rust.bzl's
    // `system_rust_toolchain`, which a build file loads; `rust_binary`, `rust_library` and `rust_test` are macros of its `native`, which
    // call the rules, so they are not in either list.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    const want = try entries(a, try readWork(a, "buck2_rules.txt"), false);
    const got = try engineRules(a, &u);
    for ([_][]const []const u8{ want, got }) |rules| {
        try t.expect(has(rules, "cxx_library"));
        for ([_][]const u8{ "prebuilt_rust_library", "rust_toolchain", "rust_library" }) |n| try t.expect(!has(rules, n));
    }
}

test "check_load: loading the prelude's files in reverse order gives each file the same outcome and the same rules" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.init(a);
    defer u.deinit();
    var sorted = try u.check(a, null);
    defer sorted.deinit();
    const reverse = try a.alloc(usize, sorted.files.len);
    for (reverse, 0..) |*x, i| x.* = reverse.len - 1 - i;
    var reversed = try u.check(a, reverse);
    defer reversed.deinit();
    for (sorted.files, reversed.files) |x, y| {
        try t.expectEqualStrings(x.file, y.file);
        try t.expectEqual(x.failure == null, y.failure == null);
    }
    try t.expectEqual(sorted.rules.len, reversed.rules.len);
    for (sorted.rules, reversed.rules) |x, y| try t.expectEqualStrings(x, y);
}

test "check_load: the project of these tests pins the prelude this repository's RULES.toml pins" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var refusal: rules_toml.Refusal = .{};
    const ours = try rules_toml.load(a, "RULES.toml", try readWork(a, "RULES.toml"), &refusal);
    const project = try rules_toml.load(a, "RULES.toml", try readWork(a, "project/RULES.toml"), &refusal);
    const x = try prelude(&ours);
    const y = try prelude(&project);
    try t.expectEqualStrings(x.git, y.git);
    try t.expectEqualStrings(x.commit, y.commit);
    try t.expectEqualStrings(x.sha256, y.sha256);
    try t.expectEqualStrings(x.subdir, y.subdir);
}
