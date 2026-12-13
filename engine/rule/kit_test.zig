//! What the tests of the module share: a repository in memory (RULES.toml and the files a test gives), one package of it evaluated
//! (`evaluate`), and the JSON of its targets (`targetsJson`).
//!
//! The default RULES.toml declares the cells `root` (`.`) and `other` (`other`), the alias `o` of `other`, ignores `ignored`, and
//! declares the config keys `flags` (a list, `["-O2", "-g"]`), `jobs` (an int, 4), `mode` (a string, `"opt"`) and `strict` (a bool, true). The build
//! file is `RULES`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule.zig");
const t = std.testing;

pub const rules_src =
    \\ignore = ["ignored"]
    \\
    \\[cells]
    \\root = "."
    \\other = "other"
    \\
    \\[cell_aliases]
    \\o = "other"
    \\
    \\[config]
    \\flags = { type = "list", default = ["-O2", "-g"], doc = "flags" }
    \\jobs = { type = "int", default = 4, doc = "jobs" }
    \\mode = { type = "string", default = "opt", doc = "mode" }
    \\strict = { type = "bool", default = true, doc = "strict" }
    \\
;

/// A `.bzl` file of rules most tests load: `simple` (a string `srcs`-less rule with `out` and `deps`), `lib` (with sources and
/// dependencies of every kind), and `macro`, which declares a `simple` target from a `.bzl` file.
pub const defs_bzl =
    \\def _impl(ctx):
    \\    return []
    \\
    \\simple = rule(impl = _impl, attrs = {"out": attrs.string(default = ""), "deps": attrs.list(attrs.dep(), default = [])})
    \\
    \\lib = rule(impl = _impl, attrs = {
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "exec": attrs.option(attrs.exec_dep(), default = None),
    \\    "tool": attrs.toolchain_dep(default = "//tools:cc"),
    \\    "tr": attrs.list(attrs.transition_dep(cfg = "//tr:t"), default = []),
    \\    "src_label": attrs.option(attrs.source(), default = None),
    \\    "label": attrs.option(attrs.label(), default = None),
    \\    "labels": attrs.list(attrs.string(), default = []),
    \\    "flags": attrs.dict(attrs.string(), attrs.string(), default = {}),
    \\})
    \\
    \\def macro(name):
    \\    simple(name = name, out = native.package_name())
    \\
;

pub const Options = struct {
    rules: []const u8 = rules_src,
    /// The package: its cell and path.
    cell: []const u8 = "root",
    path: []const u8 = "pkg",
    /// What the host gives every file (package.zig, `Natives`).
    natives: rule.package.Natives = .{},
};

/// A repository in memory: the files `files` (path and bytes), and RULES.toml.
pub const Repo = struct {
    a: Allocator,
    mem: tree.MemTree,
    rules: *rules_toml.Rules,
    resolver: *labels.Resolver,

    pub fn init(a: Allocator, files: []const [2][]const u8, rules_text: []const u8) !Repo {
        var r: Repo = .{ .a = a, .mem = try tree.MemTree.init(a), .rules = try a.create(rules_toml.Rules), .resolver = try a.create(labels.Resolver) };
        try r.mem.addFile("RULES.toml", rules_text);
        for (files) |f| try r.mem.addFile(f[0], f[1]);
        var refusal: rules_toml.Refusal = .{};
        r.rules.* = try rules_toml.load(a, "RULES.toml", rules_text, &refusal);
        var lf: labels.Failure = .{};
        r.resolver.* = try labels.Resolver.init(a, r.rules, &lf);
        return r;
    }

    pub fn eval(r: *Repo, gpa: Allocator, cell: []const u8, path: []const u8, failure: *rule.package.Failure) rule.package.EvalError!rule.Package {
        return r.evalFailing(gpa, cell, path, null, .{}, failure);
    }

    /// `eval`, the interpreter refusing each allocation after `fail_after` of them, the host giving `natives`.
    pub fn evalFailing(r: *Repo, gpa: Allocator, cell: []const u8, path: []const u8, fail_after: ?usize, natives: rule.package.Natives, failure: *rule.package.Failure) rule.package.EvalError!rule.Package {
        return rule.evalPackage(r.a, .{ .gpa = gpa, .resolver = r.resolver, .rules = r.rules, .repository = r.mem.tree(), .package = .{ .cell = cell, .path = path }, .fail_after = fail_after, .natives = natives }, failure);
    }
};

/// The JSON of every target of `p`, sorted by name, as `buck2 targets --json --output-all-attributes` prints one package.
pub fn targetsJson(a: Allocator, p: *const rule.Package) ![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    try rule.json.writeTargets(a, &out.writer, try rule.json.sortedByName(a, p.nodes));
    return out.written();
}

/// The JSON of the package `o` of a repository of `files`, or the refusal's message (`error: ` before it) when it fails.
pub fn evaluate(a: Allocator, files: []const [2][]const u8, o: Options) ![]const u8 {
    return evaluateWith(a, t.allocator, files, o, null);
}

/// `evaluate`, the session's memory from `gpa`.
fn evaluateWith(a: Allocator, gpa: Allocator, files: []const [2][]const u8, o: Options, fail_after: ?usize) ![]const u8 {
    var repo = try Repo.init(a, files, o.rules);
    var failure: rule.package.Failure = .{};
    var p = repo.evalFailing(gpa, o.cell, o.path, fail_after, o.natives, &failure) catch |e| switch (e) {
        error.PackageFailed => return std.fmt.allocPrint(a, "error: {s}", .{failure.message}),
        else => return e,
    };
    defer p.deinit();
    return targetsJson(a, &p) catch |e| switch (e) {
        error.WriteFailed => error.OutOfMemory,
        else => e,
    };
}

/// What `evaluate` gives when an allocation of the evaluation is refused: the interpreter's error, as a refusal.
const out_of_memory = "error: error: out of memory\n";

/// Runs `evaluate` once for each allocation it makes, with that allocation refused: first each allocation of all its memory (one
/// allocator), then each allocation of the interpreter (its budget's `fail_after`, which reaches the allocations inside its arenas). Each
/// run gives `error.OutOfMemory` or the interpreter's out-of-memory error, or, once no allocation is refused, `want`. So every
/// allocation of the evaluation, its refusals' included, stops it cleanly.
pub fn sweep(files: []const [2][]const u8, o: Options, want: []const u8) !void {
    var k: usize = 0;
    while (true) : (k += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const got = try evaluateWith(arena.allocator(), t.allocator, files, o, k);
        if (std.mem.eql(u8, got, want)) break;
        try t.expectEqualStrings(out_of_memory, got);
    }
    var i: usize = 0;
    while (true) : (i += 1) {
        var backing = std.heap.ArenaAllocator.init(t.allocator);
        defer backing.deinit();
        var failing = std.testing.FailingAllocator.init(backing.allocator(), .{ .fail_index = i });
        const a = failing.allocator();
        const got = evaluateWith(a, a, files, o, null) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        if (!failing.has_induced_failure) return t.expectEqualStrings(want, got);
        if (!std.mem.eql(u8, got, want)) try t.expectEqualStrings(out_of_memory, got);
    }
}

/// Expects the package of a repository of `files` to fail with `message`, and to stop cleanly with each allocation refused (`sweep`).
pub fn expectRefused(files: []const [2][]const u8, o: Options, message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const want = try std.fmt.allocPrint(arena.allocator(), "error: {s}", .{message});
    try t.expectEqualStrings(want, try evaluate(arena.allocator(), files, o));
    try sweep(files, o, want);
}

/// Expects the package of a repository of `files` to print `json`, and to stop cleanly with each allocation refused (`sweep`).
pub fn expectJson(files: []const [2][]const u8, o: Options, json: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(json, try evaluate(arena.allocator(), files, o));
    try sweep(files, o, json);
}
