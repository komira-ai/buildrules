//! `buildrules targets --json PATTERN...` over a tree (the working directory, for the command line): the packages the patterns name,
//! each evaluated (package.zig), their targets written as `buck2 targets --json --output-all-attributes` writes them (json.zig). No
//! daemon, no graph store and no network: RULES.toml and the build files are read from the tree.
//!
//! A pattern is read as Buck2's command line reads one, relative to the root cell's root: `//pkg:name`, `//pkg:`, `//pkg/...`,
//! `cell//...`, `pkg:name`. The packages of a recursive pattern are the directories at or below it, in its cell, that hold a build file
//! and are not ignored by RULES.toml. The targets are printed as Buck2 prints them: the packages sorted by cell then path, the targets
//! of a package by name, each once. A target pattern naming a target the package does not have fails with Buck2's first line,
//! ``Unknown target `x` from package `root//p`.``; a package that fails to evaluate fails with the interpreter's error. A recursive
//! pattern whose directory does not exist, or is not a directory, fails with Buck2's text (``Directory `root//p` does not exist``); one
//! RULES.toml ignores names no package. What `print()` prints while a package is evaluated goes to the error stream, as Buck2's does.
//!
//! Exit codes: 0 written; 1 a pattern, RULES.toml or a package was refused (the reason on the error stream); 2 usage.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const package = @import("package.zig");
const json = @import("json.zig");

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

pub const usage_text =
    \\usage: buildrules targets --json PATTERN...
    \\
    \\With --json and no graph store, the build files of the working directory are evaluated: each target of
    \\each PATTERN is printed as `buck2 targets --json --output-all-attributes` prints it.
    \\
;

pub const Io = struct {
    gpa: Allocator,
    out: *Writer,
    err: *Writer,
    /// The repository: RULES.toml at its root.
    tree: tree.Tree,
    /// What the modules after this one give every file (package.zig, `Natives`).
    natives: package.Natives = .{},
};

/// Whether `argv` (the arguments after `targets`) asks for this command: `--json` and no graph store (`--store`, `--endpoint`).
pub fn wants(argv: []const []const u8) bool {
    var json_flag = false;
    for (argv) |arg| {
        if (std.mem.eql(u8, arg, "--store") or std.mem.eql(u8, arg, "--endpoint")) return false;
        if (std.mem.eql(u8, arg, "--json")) json_flag = true;
    }
    return json_flag;
}

/// Runs the command with `argv`, the arguments after `targets`.
pub fn run(io: Io, argv: []const []const u8) u8 {
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    return runIn(arena.allocator(), io, argv) catch |e| {
        say(io, &.{ "cannot write the targets: ", @errorName(e) });
        return exit_fail;
    };
}

/// Writes `buildrules: targets: `, `parts` and a newline to the error stream; a message the stream refuses is dropped, and the exit code
/// still says what happened.
fn say(io: Io, parts: []const []const u8) void {
    io.err.writeAll("buildrules: targets: ") catch return;
    for (parts) |p| io.err.writeAll(p) catch return;
    io.err.writeAll("\n") catch return;
}

fn usage(io: Io, parts: []const []const u8) u8 {
    say(io, parts);
    io.err.writeAll(usage_text) catch {};
    return exit_usage;
}

pub const RunError = error{ OutOfMemory, WriteFailed };

/// `run`, everything allocated from `a` (an arena the caller frees), the sessions of the packages from `io.gpa`.
pub fn runIn(a: Allocator, io: Io, argv: []const []const u8) RunError!u8 {
    var patterns: std.ArrayList([]const u8) = .empty;
    for (argv) |arg| {
        if (std.mem.eql(u8, arg, "--json")) continue;
        if (std.mem.startsWith(u8, arg, "-")) return usage(io, &.{ "unknown flag ", arg });
        try patterns.append(a, arg);
    }
    if (patterns.items.len == 0) return usage(io, &.{"give at least one PATTERN"});

    var tf: tree.Failure = .{};
    const text = io.tree.read(a, "RULES.toml", &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => {
            say(io, &.{ "cannot read RULES.toml: ", tf.message });
            return exit_fail;
        },
    };
    const rules = try a.create(rules_toml.Rules);
    var refusal: rules_toml.Refusal = .{};
    rules.* = rules_toml.load(a, "RULES.toml", text, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => {
            say(io, &.{refusal.message});
            return exit_fail;
        },
    };
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = labels.Resolver.init(a, rules, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => {
            say(io, &.{lf.message});
            return exit_fail;
        },
    };

    // What each package is asked for: every target (null), or the names of the target patterns.
    var wanted: std.ArrayList(Want) = .empty;
    // The directories of the repository that hold a build file, walked once, for the recursive patterns.
    var dirs: ?[]const []const u8 = null;
    for (patterns.items) |p| {
        const pattern = resolver.pattern(a, p, .relative, .{ .cell = resolver.root }, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => {
                say(io, &.{ "Error parsing target pattern `", p, "`: ", lf.message });
                return exit_fail;
            },
        };
        switch (pattern) {
            .target => |l| try want(a, &wanted, l.packagePath(), l.name),
            .package => |cp| try want(a, &wanted, cp, null),
            .recursive => |cp| {
                if (try notADirectory(a, io.tree, resolver, cp)) |why| {
                    say(io, &.{ "Error parsing target pattern `", p, "`: ", why });
                    return exit_fail;
                }
                if (dirs == null) {
                    var walked: std.ArrayList([]const u8) = .empty;
                    var wf: tree.Failure = .{};
                    walk(a, io.tree, resolver, @tagName(rules.build_file_name), "", &walked, &wf) catch |e| switch (e) {
                        error.OutOfMemory => return error.OutOfMemory,
                        error.TreeFailed => {
                            say(io, &.{ "cannot list `", wf.input, "`: ", wf.message });
                            return exit_fail;
                        },
                    };
                    dirs = walked.items;
                }
                for (try resolver.packagesUnder(a, cp, dirs.?)) |under| try want(a, &wanted, under, null);
            },
        }
    }
    std.mem.sort(Want, wanted.items, {}, packageLess);

    var nodes: std.ArrayList(*const package.Node) = .empty;
    var evaluated: std.ArrayList(package.Package) = .empty;
    defer for (evaluated.items) |*p| p.deinit();
    for (wanted.items) |w| {
        var failure: package.Failure = .{};
        const p = package.evalPackage(a, .{ .gpa = io.gpa, .resolver = resolver, .rules = rules, .repository = io.tree, .package = w.package, .print = io.err, .natives = io.natives }, &failure) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.PackageFailed => {
                say(io, &.{ "Error parsing ", w.package.cell, "//", w.package.path, "\n", std.mem.trimEnd(u8, failure.rendered, "\n") });
                return exit_fail;
            },
        };
        evaluated.append(a, p) catch |e| {
            var held = p;
            held.deinit();
            return e;
        };
        for (try json.sortedByName(a, p.nodes)) |n| {
            if (w.names) |only| {
                if (!contains(only.items, n.label.name)) continue;
            }
            try nodes.append(a, n);
        }
        const names = w.names orelse continue;
        for (names.items) |name| {
            if (p.node(name) != null) continue;
            const count = try std.fmt.allocPrint(a, "{d}", .{p.nodes.len});
            say(io, &.{ "Unknown target `", name, "` from package `", w.package.cell, "//", w.package.path, "`.\nDid you mean one of the ", count, " targets in ", p.build_file, "?" });
            return exit_fail;
        }
    }
    // Written whole before any of it reaches the output: a target that cannot be written leaves the output empty.
    var whole: Writer.Allocating = .init(a);
    json.writeTargets(a, &whole.writer, nodes.items) catch |e| switch (e) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
        error.NonStringKey => {
            say(io, &.{json.non_string_key});
            return exit_fail;
        },
    };
    try io.out.writeAll(whole.written());
    try io.out.flush();
    return exit_ok;
}

/// A package to print: every target of it (`names` null), or the targets named.
const Want = struct {
    package: labels.CellPath,
    names: ?*std.ArrayList([]const u8),
};

/// Adds `name` (every target when null) to what `cp` is asked for.
fn want(a: Allocator, wanted: *std.ArrayList(Want), cp: labels.CellPath, name: ?[]const u8) Allocator.Error!void {
    for (wanted.items) |*w| {
        if (!w.package.eql(cp)) continue;
        const names = w.names orelse return;
        if (name) |n| {
            if (!contains(names.items, n)) try names.append(a, n);
        } else w.names = null;
        return;
    }
    var names: ?*std.ArrayList([]const u8) = null;
    if (name) |n| {
        names = try a.create(std.ArrayList([]const u8));
        names.?.* = .empty;
        try names.?.append(a, n);
    }
    try wanted.append(a, .{ .package = cp, .names = names });
}

fn contains(xs: []const []const u8, x: []const u8) bool {
    for (xs) |y| if (std.mem.eql(u8, x, y)) return true;
    return false;
}

fn packageLess(_: void, x: Want, y: Want) bool {
    return switch (std.mem.order(u8, x.package.cell, y.package.cell)) {
        .lt => true,
        .gt => false,
        .eq => std.mem.lessThan(u8, x.package.path, y.package.path),
    };
}

/// Why the directory of the recursive pattern `cp` cannot be walked, in Buck2's text (`ReadDirError`), or null when it is a directory.
/// A directory RULES.toml ignores is one: its pattern names no package, as Buck2's does.
fn notADirectory(a: Allocator, t: tree.Tree, resolver: *const labels.Resolver, cp: labels.CellPath) RunError!?[]const u8 {
    var lf: labels.Failure = .{};
    // The pattern was resolved by `resolver`, so its cell is one of the resolver's.
    const path = resolver.projectPath(a, cp, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => unreachable,
    };
    var tf: tree.Failure = .{};
    const st = t.stat(a, path, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return try std.fmt.allocPrint(a, "Directory `{s}//{s}` does not exist", .{ cp.cell, cp.path }),
    };
    if (st.kind == .directory) return null;
    return try std.fmt.allocPrint(a, "Path `{s}//{s}` is `{s}`, not a directory", .{ cp.cell, cp.path, @tagName(st.kind) });
}

/// Appends `dir` (relative to the root of the repository) to `dirs` when it holds a build file, then walks each directory below it that
/// RULES.toml does not ignore.
fn walk(a: Allocator, t: tree.Tree, resolver: *const labels.Resolver, build_file: []const u8, dir: []const u8, dirs: *std.ArrayList([]const u8), failure: *tree.Failure) tree.Error!void {
    const entries = try t.list(a, dir, failure);
    for (entries) |e| {
        if (e.kind == .file and std.mem.eql(u8, e.name, build_file)) try dirs.append(a, dir);
    }
    for (entries) |e| {
        if (e.kind != .directory) continue;
        const sub = try package.join(a, dir, e.name);
        if (resolver.ignored(sub) != null) continue;
        try walk(a, t, resolver, build_file, sub, dirs, failure);
    }
}
