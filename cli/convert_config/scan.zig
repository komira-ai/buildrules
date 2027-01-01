//! The `read_config` and `read_root_config` calls of a repository, found in the files its builds evaluate: each build file below the root
//! of the tree (a file named for `[buildfile] name`, and each PACKAGE file), the globals file, and every `.bzl` file one of those reaches
//! through its `load()`s. A `.bzl` file no build file loads is not read: Buck2 never evaluates it (Buck2's own test data, say, whose
//! build files have other names).
//!
//! The walk does not enter `.git`, `.hg`, `.jj` or `buck-out`, nor a path `[project] ignore` ignores, and follows no symbolic link. Each
//! file is parsed with the engine's Starlark parser (the `bzl` dialect for a `.bzl` file, `buck` for a build file), and each call whose
//! callee is `read_config` or `read_root_config` (or `native.` either) is a read, wherever it stands: at the top of a file, in a `def`, in
//! a default of a parameter, in a comprehension. A file that cannot be listed, read or parsed, and a `load()` whose file cannot be found,
//! is kept as `Skipped` with the reason: its reads are not known, and the command lists it.

const std = @import("std");
const syntax = @import("starlark_syntax");
const tree = @import("tree");
const labels = @import("labels");
const Chain = @import("chain.zig").Chain;
const Allocator = std.mem.Allocator;
const ast = syntax.ast;
const Expr = ast.Expr;
const Stmt = ast.Stmt;

/// The default a read passes, as its literal reads: none given, `None`, a string, an int, `True` or `False`, a list of strings, or
/// anything else (a name, a call, an expression), which is not a literal.
pub const Default = union(enum) {
    absent,
    none,
    string: []const u8,
    int: i64,
    bool: bool,
    list: []const []const u8,
    other,
};

pub const Read = struct {
    /// The path of the file, from the root of the tree.
    file: []const u8,
    line: u32,
    /// `read_config` or `read_root_config`.
    func: []const u8,
    /// The section and the key, when each is a string literal; null when it is not (a name, an expression, `*args`).
    section: ?[]const u8,
    key: ?[]const u8,
    default: Default,
    /// The read is the one argument of `int(...)`.
    int_use: bool = false,
    /// The cell of the file (the deepest whose path holds it); null when no cell holds it. Buck2 answers a `read_config` from the
    /// configuration of this cell.
    cell: ?[]const u8 = null,
};

/// A file whose reads are not known: it could not be listed, read or parsed, a `load()` names no file of the tree, or an external
/// cell's files are loaded (path `NAME//`).
pub const Skipped = struct { path: []const u8, why: []const u8 };

pub const Scanned = struct {
    /// Sorted by file, then line.
    reads: []const Read,
    skipped: []const Skipped,
    /// The files parsed.
    files: usize,
};

/// A name and a path, or a name and the name it stands for.
pub const Named = struct { name: []const u8, value: []const u8 };

/// What the scan needs of the mapped configuration.
pub const Options = struct {
    /// The names of a build file (`[buildfile] name`); PACKAGE is a build file besides.
    build_files: []const []const u8,
    /// Each cell and its path (`.` for the root of the tree).
    cells: []const Named = &.{},
    /// Each cell alias and the cell it names.
    aliases: []const Named = &.{},
    /// The external cells: their files are not in the tree.
    external: []const []const u8 = &.{},
    ignore: labels.glob.Ignore = .{},
    /// The globals file, as `[buildfile] includes` or the prelude import names it: `cell//path` or a path.
    globals: ?[]const u8 = null,
};

/// The directories the walk does not enter, wherever they are.
pub const pruned = [_][]const u8{ ".git", ".hg", ".jj", "buck-out" };

const Scanner = struct {
    a: Allocator,
    t: tree.Tree,
    o: Options,
    reads: Chain(Read) = .{},
    skipped: Chain(Skipped) = .{},
    queue: std.ArrayList([]const u8) = .empty,
    seen: std.StringHashMapUnmanaged(void) = .empty,
    /// The external cell `cellPath` last found.
    external: []const u8 = "",
    externals_seen: std.StringHashMapUnmanaged(void) = .empty,

    /// One `Skipped` for each external cell a file is loaded from: its files are not in the tree. `first` says where.
    fn skipExternal(s: *Scanner, first: []const u8) Allocator.Error!void {
        const slot = try s.externals_seen.getOrPut(s.a, s.external);
        if (slot.found_existing) return;
        try s.skip(try std.fmt.allocPrint(s.a, "{s}//", .{s.external}), "an external cell, whose files are not in the tree: the read_config calls of the files loaded from it (first {s}) are not known", .{first});
    }

    fn skip(s: *Scanner, path: []const u8, comptime fmt: []const u8, values: anytype) Allocator.Error!void {
        try s.skipped.add(s.a, .{ .path = path, .why = try std.fmt.allocPrint(s.a, fmt, values) });
    }

    fn enqueue(s: *Scanner, path: []const u8) Allocator.Error!void {
        const slot = try s.seen.getOrPut(s.a, path);
        if (slot.found_existing) return;
        try s.queue.append(s.a, path);
    }

    fn walk(s: *Scanner, dir: []const u8) Allocator.Error!void {
        var failure: tree.Failure = .{};
        const entries = s.t.list(s.a, dir, &failure) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TreeFailed => return s.skip(if (dir.len == 0) "." else dir, "cannot be listed: {s}", .{failure.message}),
        };
        for (entries) |entry| {
            if (isPruned(entry.name)) continue;
            const path = try tree.join(s.a, dir, entry.name);
            if (s.o.ignore.match(path) != null) continue;
            switch (entry.kind) {
                .directory => try s.walk(path),
                .file => if (s.isBuildFile(entry.name)) try s.enqueue(path),
                .symlink, .other => {},
            }
        }
    }

    fn isBuildFile(s: *Scanner, name: []const u8) bool {
        if (std.mem.eql(u8, name, "PACKAGE")) return true;
        for (s.o.build_files) |b| if (std.mem.eql(u8, b, name)) return true;
        return false;
    }

    fn scanFile(s: *Scanner, path: []const u8) Allocator.Error!bool {
        var failure: tree.Failure = .{};
        const src = s.t.read(s.a, path, &failure) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TreeFailed => {
                try s.skip(path, "cannot be read: {s}", .{failure.message});
                return false;
            },
        };
        const dialect: syntax.dialect.Dialect = if (std.mem.endsWith(u8, path, ".bzl")) .bzl else .buck;
        const module = switch (try syntax.parser.parse(s.a, src, dialect)) {
            .module => |m| m,
            .failure => |f| {
                try s.skip(path, "is not Starlark: line {d}: {s}", .{ lineOf(src, f.begin), f.message });
                return false;
            },
        };
        var f: File = .{ .s = s, .path = path, .src = src };
        try f.stmt(module);
        return true;
    }

    /// The path of the file a `load()` of `from` names, or null with a `Skipped` when it names none of the tree.
    fn resolveLoad(s: *Scanner, from: []const u8, module: []const u8, line: u32) Allocator.Error!?[]const u8 {
        return s.resolve(from, module) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.External => {
                try s.skipExternal(try std.fmt.allocPrint(s.a, "{s} line {d}", .{ from, line }));
                return null;
            },
            error.Unresolved => {
                try s.skip(from, "line {d}: `load(\"{s}\")` names no file of the repository; the reads of that file are not known", .{ line, module });
                return null;
            },
        };
    }

    const ResolveError = error{ OutOfMemory, External, Unresolved };

    /// The path of `label` (`cell//pkg:file.bzl`, `//pkg:file.bzl`, `:file.bzl`, `//pkg/file.bzl`, a path with no `//`), read from the
    /// file `from` (empty for the root cell); `External` when it is a file of an external cell.
    fn resolve(s: *Scanner, from: []const u8, label: []const u8) ResolveError![]const u8 {
        const text = if (std.mem.startsWith(u8, label, "@")) label[1..] else label;
        if (std.mem.startsWith(u8, text, ":")) {
            const dir = std.fs.path.dirnamePosix(from) orelse "";
            return s.checked(try tree.join(s.a, dir, text[1..]));
        }
        const slashes = std.mem.indexOf(u8, text, "//") orelse return s.checked(text);
        const cell_name = text[0..slashes];
        const root = if (cell_name.len == 0) (s.cellOf(from) orelse return error.Unresolved).value else try s.cellPath(cell_name);
        const rest = text[slashes + 2 ..];
        const rel = if (std.mem.indexOfScalar(u8, rest, ':')) |colon|
            try joinParts(s.a, rest[0..colon], rest[colon + 1 ..])
        else
            rest;
        return s.checked(if (std.mem.eql(u8, root, ".")) rel else try joinParts(s.a, root, rel));
    }

    /// `path` when it is a path of the tree (tree.checkPath), else `Unresolved`.
    fn checked(s: *Scanner, path: []const u8) ResolveError![]const u8 {
        var failure: tree.Failure = .{};
        tree.checkPath(s.a, path, &failure) catch |e| return switch (e) {
            error.OutOfMemory => error.OutOfMemory,
            error.TreeFailed => error.Unresolved,
        };
        if (path.len == 0) return error.Unresolved;
        return path;
    }

    /// The path of the cell (or the cell an alias names, through aliases of aliases) `name`; `External` for an external cell.
    fn cellPath(s: *Scanner, name: []const u8) ResolveError![]const u8 {
        const target = resolveAlias(s.o.aliases, name);
        for (s.o.external) |e| if (std.mem.eql(u8, e, target)) {
            s.external = e;
            return error.External;
        };
        for (s.o.cells) |c| if (std.mem.eql(u8, c.name, target)) return c.value;
        return error.Unresolved;
    }

    /// The cell the file `path` is in: the cell whose path is the longest that holds it; null when none does.
    fn cellOf(s: *Scanner, path: []const u8) ?Named {
        var best: ?Named = null;
        for (s.o.cells) |c| {
            const holds = std.mem.eql(u8, c.value, ".") or labels.pathStartsWith(path, c.value);
            if (!holds) continue;
            if (best == null or depth(c.value) > depth(best.?.value)) best = c;
        }
        return best;
    }
};

/// The name `name` stands for: an alias followed to the name it leads to, through aliases of aliases (at most one step for each alias,
/// so a cycle ends); any other name itself.
pub fn resolveAlias(aliases: []const Named, name: []const u8) []const u8 {
    var target = name;
    var steps: usize = 0;
    while (steps < aliases.len) : (steps += 1) {
        const next = for (aliases) |al| {
            if (std.mem.eql(u8, al.name, target)) break al.value;
        } else break;
        target = next;
    }
    return target;
}

/// The number of parts of a path; 0 for `.`.
pub fn depth(path: []const u8) usize {
    if (std.mem.eql(u8, path, ".")) return 0;
    return std.mem.count(u8, path, "/") + 1;
}

fn joinParts(a: Allocator, dir: []const u8, name: []const u8) Allocator.Error![]const u8 {
    if (dir.len == 0) return name;
    return std.mem.concat(a, u8, &.{ dir, "/", name });
}

fn isPruned(name: []const u8) bool {
    for (pruned) |p| if (std.mem.eql(u8, p, name)) return true;
    return false;
}

/// The line, from 1, of the byte `at` of `src`.
pub fn lineOf(src: []const u8, at: usize) u32 {
    return @intCast(std.mem.count(u8, src[0..at], "\n") + 1);
}

/// One file's walk of its tree of statements and expressions.
const File = struct {
    s: *Scanner,
    path: []const u8,
    src: []const u8,

    fn stmt(f: *File, st: Stmt) Allocator.Error!void {
        switch (st.node) {
            .@"break", .@"continue", .pass => {},
            .@"return" => |e| if (e) |x| try f.expr(x, false),
            .expression => |e| try f.expr(e, false),
            .assign => |x| {
                try f.target(x.lhs);
                try f.expr(x.rhs, false);
            },
            .assign_modify => |x| {
                try f.target(x.lhs);
                try f.expr(x.rhs, false);
            },
            .statements => |xs| for (xs) |x| try f.stmt(x),
            .@"if" => |x| {
                try f.expr(x.cond, false);
                try f.stmt(x.body.*);
            },
            .if_else => |x| {
                try f.expr(x.cond, false);
                try f.stmt(x.then.*);
                try f.stmt(x.otherwise.*);
            },
            .@"for" => |x| {
                try f.target(x.variable);
                try f.expr(x.over, false);
                try f.stmt(x.body.*);
            },
            .def => |d| {
                try f.params(d.params);
                try f.stmt(d.body.*);
            },
            .load => |l| {
                const line = lineOf(f.src, l.module.span.begin);
                if (try f.s.resolveLoad(f.path, l.module.text, line)) |p| try f.s.enqueue(p);
            },
        }
    }

    fn target(f: *File, t: ast.AssignTarget) Allocator.Error!void {
        switch (t.node) {
            .tuple => |xs| for (xs) |x| try f.target(x),
            .dot => |d| try f.expr(d.object, false),
            .index => |x| {
                try f.expr(x.object, false);
                try f.expr(x.index, false);
            },
            .identifier => {},
        }
    }

    fn params(f: *File, ps: []const ast.Parameter) Allocator.Error!void {
        for (ps) |p| switch (p.node) {
            .normal => |n| if (n.default) |d| try f.expr(d, false),
            .slash, .no_args, .args, .kwargs => {},
        };
    }

    fn exprs(f: *File, xs: []const *Expr) Allocator.Error!void {
        for (xs) |x| try f.expr(x, false);
    }

    fn clauses(f: *File, first: ast.ForClause, rest: []const ast.Clause) Allocator.Error!void {
        try f.expr(first.over, false);
        for (rest) |c| switch (c) {
            .@"for" => |x| try f.expr(x.over, false),
            .@"if" => |x| try f.expr(x, false),
        };
    }

    /// Walks `e`; `int_use`: `e` is the one argument of `int(...)`.
    fn expr(f: *File, e: *const Expr, int_use: bool) Allocator.Error!void {
        switch (e.node) {
            .identifier, .literal => {},
            .tuple, .list => |xs| try f.exprs(xs),
            .dot => |d| try f.expr(d.object, false),
            .call => |c| {
                if (readName(c.callee)) |func| try f.read(e, func, c.args, int_use);
                try f.expr(c.callee, false);
                const to_int = c.callee.node == .identifier and std.mem.eql(u8, c.callee.node.identifier, "int") and c.args.len == 1;
                for (c.args) |arg| switch (arg.node) {
                    .positional => |x| try f.expr(x, to_int),
                    .named => |n| try f.expr(n.value, false),
                    .args, .kwargs => |x| try f.expr(x, false),
                };
            },
            .index => |x| {
                try f.expr(x.object, false);
                try f.expr(x.index, false);
            },
            .index2 => |x| {
                try f.expr(x.object, false);
                try f.expr(x.first, false);
                try f.expr(x.second, false);
            },
            .slice => |x| {
                try f.expr(x.object, false);
                for ([_]?*Expr{ x.start, x.stop, x.step }) |part| if (part) |p| try f.expr(p, false);
            },
            .lambda => |l| {
                try f.params(l.params);
                try f.expr(l.body, false);
            },
            .not, .minus, .plus, .bit_not => |x| try f.expr(x, false),
            .op => |x| {
                try f.expr(x.lhs, false);
                try f.expr(x.rhs, false);
            },
            .@"if" => |x| {
                try f.expr(x.cond, false);
                try f.expr(x.then, false);
                try f.expr(x.otherwise, false);
            },
            .dict => |xs| for (xs) |x| {
                try f.expr(x.key, false);
                try f.expr(x.value, false);
            },
            .list_comprehension => |x| {
                try f.expr(x.item, false);
                try f.clauses(x.first, x.clauses);
            },
            .dict_comprehension => |x| {
                try f.expr(x.key, false);
                try f.expr(x.value, false);
                try f.clauses(x.first, x.clauses);
            },
            .fstring => |x| try f.exprs(x.expressions),
        }
    }

    /// Keeps the read the call `e` makes: its section, key and default bound as `read_config(section, key, default)` binds them.
    fn read(f: *File, e: *const Expr, func: []const u8, args: []const ast.Argument, int_use: bool) Allocator.Error!void {
        var bound = [3]?*Expr{ null, null, null };
        var opaque_args = false;
        var position: usize = 0;
        for (args) |arg| switch (arg.node) {
            .positional => |x| {
                if (position < bound.len) bound[position] = x else opaque_args = true;
                position += 1;
            },
            .named => |n| {
                const names = [_][]const u8{ "section", "key", "default" };
                for (names, 0..) |name, i| {
                    if (std.mem.eql(u8, name, n.name.text)) bound[i] = n.value;
                }
            },
            .args, .kwargs => opaque_args = true,
        };
        try f.s.reads.add(f.s.a, .{
            .file = f.path,
            .line = lineOf(f.src, e.span.begin),
            .func = func,
            .section = if (opaque_args) null else stringOf(bound[0]),
            .key = if (opaque_args) null else stringOf(bound[1]),
            .default = if (opaque_args) .other else try defaultOf(f.s.a, bound[2]),
            .int_use = int_use,
            .cell = if (f.s.cellOf(f.path)) |c| c.name else null,
        });
    }
};

/// `read_config` or `read_root_config` when `callee` is one (as a name or a field, `native.read_config`), else null.
fn readName(callee: *const Expr) ?[]const u8 {
    const name = switch (callee.node) {
        .identifier => |n| n,
        .dot => |d| d.field.text,
        else => return null,
    };
    for ([_][]const u8{ "read_config", "read_root_config" }) |r| if (std.mem.eql(u8, r, name)) return r;
    return null;
}

fn stringOf(e: ?*Expr) ?[]const u8 {
    const x = e orelse return null;
    return switch (x.node) {
        .literal => |l| switch (l) {
            .string => |s| s,
            else => null,
        },
        else => null,
    };
}

/// The default `e` passes, as `Default` reads it; `.absent` when it passes none.
pub fn defaultOf(a: Allocator, e: ?*Expr) Allocator.Error!Default {
    const x = e orelse return .absent;
    switch (x.node) {
        .literal => |l| return switch (l) {
            .string => |s| .{ .string = s },
            .int => |i| switch (i) {
                .small => |n| .{ .int = n },
                .big => .other,
            },
            else => .other,
        },
        .minus => |m| if (m.node == .literal and m.node.literal == .int and m.node.literal.int == .small) return .{ .int = -@as(i64, m.node.literal.int.small) },
        .identifier => |n| {
            if (std.mem.eql(u8, n, "None")) return .none;
            if (std.mem.eql(u8, n, "True")) return .{ .bool = true };
            if (std.mem.eql(u8, n, "False")) return .{ .bool = false };
        },
        .list => |items| {
            const out = try a.alloc([]const u8, items.len);
            for (items, out) |item, *o| o.* = stringOf(item) orelse return .other;
            return .{ .list = out };
        },
        else => {},
    }
    return .other;
}

/// Finds every read of the files the builds of the tree `t` evaluate (see the file comment).
pub fn scan(a: Allocator, t: tree.Tree, o: Options) Allocator.Error!Scanned {
    var s: Scanner = .{ .a = a, .t = t, .o = o };
    try s.walk("");
    if (o.globals) |g| {
        if (s.resolve("", g)) |p| try s.enqueue(p) else |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.External => try s.skipExternal("as the globals file"),
            error.Unresolved => try s.skip(g, "the globals file names no file of the repository; its reads are not known", .{}),
        }
    }
    var files: usize = 0;
    var i: usize = 0;
    while (i < s.queue.items.len) : (i += 1) {
        if (try s.scanFile(s.queue.items[i])) files += 1;
    }
    const reads = try s.reads.slice(a);
    std.mem.sort(Read, reads, {}, readLess);
    return .{ .reads = reads, .skipped = try s.skipped.slice(a), .files = files };
}

fn readLess(_: void, x: Read, y: Read) bool {
    return switch (std.mem.order(u8, x.file, y.file)) {
        .lt => true,
        .gt => false,
        .eq => x.line < y.line,
    };
}
