//! `check`: every `.bzl` file of one cell loaded through the engine's loader (engine/rule's `evalModules`), with the globals a package
//! whose targets are analysed sees (`natives`), and what each gave: loaded, or the error and where it was raised.
//!
//! The files are those of the cell's tree whose name ends in `.bzl`, found by listing the tree from the cell's root, every directory, and
//! sorted byte for byte by their path. The tree of an external cell is the one mounted for it (`Options.external`), checked against its
//! pin before the first read; the tree of any other cell is the repository's, below the cell's path. `order` loads them in another order:
//! a file a later one loads is evaluated when that load runs, so the order changes which files are evaluated first and never what a file
//! defines.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const analyze = @import("analyze");
const anon = @import("anon");

pub const Options = struct {
    /// The session's allocator: `Report.deinit` frees what the evaluation made on it.
    gpa: Allocator,
    rules: *const rules_toml.Rules,
    resolver: *const labels.Resolver,
    /// The repository: its root is the root of the repository.
    repository: tree.Tree,
    /// The tree of each external cell a load may read.
    external: []const tree.loader.Mount = &.{},
    /// The cell whose files are loaded.
    cell: []const u8,
    /// The globals every file sees besides engine/rule's; `natives` makes the engine's.
    natives: rule.package.Natives,
    /// The machine `host_info()` describes (engine/rule's `Options.machine`).
    machine: rule.load_natives.Machine = .{},
    limits: eval.interp.Limits = .{},
    /// The allocations of the interpreter to make before each later one is refused (engine/rule's `Options.fail_after`).
    fail_after: ?usize = null,
};

/// One file and what loading it gave.
pub const File = struct {
    /// `cell//path`.
    file: []const u8,
    /// Null when the file loaded.
    failure: ?Failure = null,
};

pub const Failure = struct {
    /// The error's message, on one line.
    message: []const u8,
    /// Where the error was raised, `cell//path:line:column`; empty when it has no place (a load the tree could not answer).
    place: []const u8,
};

/// What `check` gave. `deinit` frees the session the files were evaluated in.
pub const Report = struct {
    files: []const File,
    /// The rules the files defined, named, sorted, each once.
    rules: []const []const u8,
    modules: rule.modules.Modules,

    pub fn deinit(r: *Report) void {
        r.modules.deinit();
    }

    /// How many files loaded.
    pub fn loaded(r: *const Report) usize {
        var n: usize = 0;
        for (r.files) |f| n += @intFromBool(f.failure == null);
        return n;
    }
};

/// Why the cell's files could not be listed or the evaluation not started.
pub const Refusal = struct { message: []const u8 = "" };

/// `Refused`: the cell is not one RULES.toml has, or its files cannot be listed (`Refusal` says which). `PackageFailed`: engine/rule
/// refused to begin the evaluation in the cell, which it does only for a cell `files` refuses first.
pub const Error = error{ OutOfMemory, Refused, PackageFailed };

/// The globals of a package whose targets are analysed (engine/analyze's `natives`) with the types of engine/anon, sorted by name, each
/// once. (engine/rule gives every file its own natives and the stubs of those no module implements yet.)
pub fn natives(a: Allocator) Allocator.Error!rule.package.Natives {
    var n = try analyze.natives(a);
    n.globals = try joined(a, n.globals, (try anon.natives(a)).globals);
    return n;
}

/// The globals of `first`, then each of `more` whose name `first` does not have, sorted by name.
pub fn joined(a: Allocator, first: []const eval.value.Named, more: []const eval.value.Named) Allocator.Error![]const eval.value.Named {
    var globals: std.ArrayList(eval.value.Named) = try .initCapacity(a, first.len + more.len);
    globals.appendSliceAssumeCapacity(first);
    for (more) |g| add(&globals, g);
    std.mem.sort(eval.value.Named, globals.items, {}, byName);
    return globals.items;
}

/// Appends `g` unless a global of its name is there; `globals` has room for it.
fn add(globals: *std.ArrayList(eval.value.Named), g: eval.value.Named) void {
    for (globals.items) |h| if (std.mem.eql(u8, g.name, h.name)) return;
    globals.appendAssumeCapacity(g);
}

fn byName(_: void, x: eval.value.Named, y: eval.value.Named) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// The `.bzl` files of the cell `o.cell`, as paths in the cell, sorted.
pub fn files(a: Allocator, o: Options, refusal: *Refusal) Error![]const []const u8 {
    const root = try cellTree(a, o, refusal);
    var out: std.ArrayList([]const u8) = .empty;
    try walk(a, root.tree, root.dir, "", &out, refusal);
    std.mem.sort([]const u8, out.items, {}, lessThan);
    return out.items;
}

const Root = struct { tree: tree.Tree, dir: []const u8 };

/// The tree that holds the cell's files and the cell's directory in it.
fn cellTree(a: Allocator, o: Options, refusal: *Refusal) Error!Root {
    for (o.resolver.cells) |c| {
        if (!std.mem.eql(u8, c.name, o.cell)) continue;
        if (!c.external) return .{ .tree = o.repository, .dir = c.path };
        for (o.external) |m| if (std.mem.eql(u8, m.cell, c.name)) return .{ .tree = m.tree, .dir = "" };
        return refuse(a, refusal, &.{ "the external cell `", c.name, "` has no tree mounted" });
    }
    return refuse(a, refusal, &.{ "no cell `", o.cell, "` in RULES.toml" });
}

/// Appends the `.bzl` files below `dir` of `t`, as paths below `prefix` (the path of `dir` in the cell).
fn walk(a: Allocator, t: tree.Tree, dir: []const u8, prefix: []const u8, out: *std.ArrayList([]const u8), refusal: *Refusal) Error!void {
    var tf: tree.Failure = .{};
    const entries = t.list(a, dir, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return refuse(a, refusal, &.{ "cannot list `", dir, "`: ", tf.message }),
    };
    for (entries) |e| {
        const path = try rule.package.join(a, prefix, e.name);
        switch (e.kind) {
            .directory => try walk(a, t, try rule.package.join(a, dir, e.name), path, out, refusal),
            .file => if (std.mem.endsWith(u8, e.name, ".bzl")) try out.append(a, path),
            .symlink, .other => {},
        }
    }
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// Loads every `.bzl` file of the cell (`files`), in the order of `order` (indexes into the sorted files, each once; null: sorted), and
/// reports each in the sorted order. Results are allocated from `a`.
pub fn check(a: Allocator, o: Options, order: ?[]const usize, refusal: *Refusal) Error!Report {
    const paths = try files(a, o, refusal);
    const at = try a.alloc(eval.loader.Path, paths.len);
    for (at, 0..) |*p, i| p.* = .{ .cell = o.cell, .path = paths[if (order) |ord| ord[i] else i] };
    var pf: rule.package.Failure = .{};
    var modules = try rule.modules.evalModules(a, .{
        .gpa = o.gpa,
        .resolver = o.resolver,
        .rules = o.rules,
        .repository = o.repository,
        .external = o.external,
        .package = .{ .cell = o.cell, .path = "" },
        .limits = o.limits,
        .fail_after = o.fail_after,
        .natives = o.natives,
        .machine = o.machine,
    }, at, &pf);
    errdefer modules.deinit();
    const out = try a.alloc(File, paths.len);
    for (modules.loaded, 0..) |l, i| {
        const j = if (order) |ord| ord[i] else i;
        out[j] = .{ .file = l.file, .failure = if (l.failure) |f| .{ .message = try oneLine(a, f.message), .place = l.place } else null };
    }
    return .{ .files = out, .rules = try modules.ruleNames(a), .modules = modules };
}

/// `s` with each line break written as a space.
fn oneLine(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    const out = try a.dupe(u8, s);
    for (out) |*c| if (c.* == '\n') {
        c.* = ' ';
    };
    return out;
}

/// Refuses with the message `parts`, one after the other.
fn refuse(a: Allocator, refusal: *Refusal, parts: []const []const u8) Error {
    refusal.message = try std.mem.concat(a, u8, parts);
    return error.Refused;
}
