//! Name resolution: before a module runs, every name it uses is bound to where its value lives, as starlark-rust's scope resolver
//! (starlark/src/eval/compiler/scope.rs) does it.
//!
//! - A name assigned anywhere at the top level of a module (by `=`, `+=`, `for`, `def` or `load`) is a global of the module, for the
//!   whole module: a use before the assignment runs is an error when it runs ("global variable x referenced before assignment"), and a
//!   global shadows a builtin of the same name everywhere in the module, before its assignment too.
//! - A name assigned anywhere in a function's body, or a parameter, is a local of the function, for the whole body ("local variable x
//!   referenced before assignment").
//! - A comprehension is one block of its own: the names its `for` clauses assign are its locals, held in the frame of the function (or of
//!   the module's top level) it is in. The iterable of its first `for` is read in the enclosing block, every other part in the
//!   comprehension's.
//! - A nested function reads the variables of the functions around it by reference: it is given their frame (a free variable), so it
//!   sees the value they have when it runs.
//! - Anything else is a predeclared name (a builtin), or an error at resolution, before the module runs: `Variable `x` not found`, with
//!   the closest visible name when one is near enough (did_you_mean.rs: Levenshtein distance at most 2, 1 for a name of 2 characters).
//!
//! Each use and assignment of a name is found by the byte offset where it starts in the source, which is unique to it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const syntax = @import("starlark_syntax");
const ast = syntax.ast;
const Expr = ast.Expr;
const Stmt = ast.Stmt;
const value = @import("value.zig");

pub const Binding = union(enum) {
    /// A slot of the frame of the code that runs.
    local: u32,
    /// A slot of the frame `depth` definitions out: the frame the function that runs was defined in is depth 1.
    free: Free,
    /// A global of the module.
    global: u32,
    /// The predeclared name at this index of `Predeclared.names`.
    predeclared: u32,
};

pub const Free = struct { depth: u32, slot: u32 };

/// The frame of a function, a lambda or a module's top level: how many slots it has, and whether a function defined in it reads them (then
/// the frame outlives the call).
pub const Scope = struct {
    slots: u32 = 0,
    captured: bool = false,
};

/// The names visible in every module of an evaluation that it does not define itself: the builtins and the host's own. Sorted by name.
pub const Predeclared = struct {
    names: []const []const u8,
    values: []const value.Value,

    pub fn find(p: Predeclared, name: []const u8) ?u32 {
        var lo: usize = 0;
        var hi: usize = p.names.len;
        while (lo < hi) {
            const mid = (lo + hi) / 2;
            switch (std.mem.order(u8, p.names[mid], name)) {
                .eq => return @intCast(mid),
                .lt => lo = mid + 1,
                .gt => hi = mid,
            }
        }
        return null;
    }
};

pub const Resolution = struct {
    /// The binding of each use or assignment of a name, by the offset of its first byte.
    bindings: std.AutoHashMapUnmanaged(usize, Binding) = .empty,
    /// The frame of each `def` and `lambda`, by the offset of the `def` or `lambda`.
    scopes: std.AutoHashMapUnmanaged(usize, *const Scope) = .empty,
    /// The slots of each comprehension's variables, by the offset of the comprehension: cleared each time it starts.
    comprehensions: std.AutoHashMapUnmanaged(usize, []const u32) = .empty,
    /// The globals of the module, by slot.
    globals: []const []const u8 = &.{},
    /// Whether each global is bound only by `load` statements: no other statement of the module assigns it. Upstream makes such a name
    /// private unless the dialect re-exports loads (scope.rs, `collect_defines`: a name both loaded and assigned is public).
    load_only: []const bool = &.{},
    /// The frame of the module's top level (its comprehensions' variables).
    top: *const Scope,

    pub fn binding(r: *const Resolution, at: usize) Binding {
        return r.bindings.get(at).?;
    }
};

pub const Result = union(enum) {
    resolved: Resolution,
    failure: ast.Failure,
};

/// Resolves the names of `module`. Everything allocated lives in `arena`.
pub fn resolve(arena: Allocator, module: *const Stmt, predeclared: Predeclared) Allocator.Error!Result {
    const top = try arena.create(Scope);
    top.* = .{};
    var r: Resolver = .{ .arena = arena, .predeclared = predeclared, .res = .{ .top = top } };
    var module_scope: Function = .{ .scope = top };
    try r.functions.append(arena, &module_scope);
    var names: std.ArrayList([]const u8) = .empty;
    try collectStmt(arena, module, &names, .with_loads);
    for (names.items) |n| {
        const gop = try r.globals.getOrPut(arena, n);
        if (!gop.found_existing) gop.value_ptr.* = @intCast(r.globals.count() - 1);
    }
    r.res.globals = r.globals.keys();
    var assigned: std.ArrayList([]const u8) = .empty;
    try collectStmt(arena, module, &assigned, .without_loads);
    const load_only = try arena.alloc(bool, r.res.globals.len);
    @memset(load_only, true);
    for (assigned.items) |n| load_only[r.globals.get(n).?] = false;
    r.res.load_only = load_only;
    r.stmt(module) catch |e| return switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        error.NotFound => .{ .failure = r.failure },
    };
    return .{ .resolved = r.res };
}

const ResolveError = error{ NotFound, OutOfMemory };

/// A function being resolved (or the module's top level): its locals, and the comprehension blocks open in it, innermost last.
const Function = struct {
    scope: *Scope,
    locals: std.StringHashMapUnmanaged(u32) = .empty,
    blocks: std.ArrayList(std.StringHashMapUnmanaged(u32)) = .empty,
};

const Resolver = struct {
    arena: Allocator,
    predeclared: Predeclared,
    res: Resolution,
    globals: std.StringArrayHashMapUnmanaged(u32) = .empty,
    functions: std.ArrayList(*Function) = .empty,
    failure: ast.Failure = undefined,

    fn current(r: *Resolver) *Function {
        return r.functions.items[r.functions.items.len - 1];
    }

    fn bind(r: *Resolver, at: usize, b: Binding) Allocator.Error!void {
        try r.res.bindings.put(r.arena, at, b);
    }

    /// The binding of the name `name`, used at `at`; `globals_only` for a type annotation, which sees only globals and builtins.
    fn lookup(r: *Resolver, name: []const u8, span: ast.Span, globals_only: bool) ResolveError!void {
        const fs = r.functions.items;
        if (!globals_only) {
            var i = fs.len;
            while (i > 0) {
                i -= 1;
                const f = fs[i];
                const depth: u32 = @intCast(fs.len - 1 - i);
                var b = f.blocks.items.len;
                const slot = while (b > 0) {
                    b -= 1;
                    if (f.blocks.items[b].get(name)) |s| break s;
                } else f.locals.get(name);
                if (slot) |s| {
                    if (depth == 0) return r.bind(span.begin, .{ .local = s });
                    // The frames from the variable's to the one the reading function was defined in outlive their calls: the reader
                    // reaches the variable through each of them.
                    for (fs[i .. fs.len - 1]) |g| g.scope.captured = true;
                    return r.bind(span.begin, .{ .free = .{ .depth = depth, .slot = s } });
                }
            }
        }
        if (r.globals.get(name)) |g| return r.bind(span.begin, .{ .global = g });
        if (r.predeclared.find(name)) |p| return r.bind(span.begin, .{ .predeclared = p });
        return r.notFound(name, span, globals_only);
    }

    fn notFound(r: *Resolver, name: []const u8, span: ast.Span, globals_only: bool) ResolveError {
        // The visible names, in upstream's order: the open blocks and functions, innermost first (none for a type annotation), then the
        // module's, then the builtins.
        var names: std.ArrayList([]const u8) = .empty;
        var i = if (globals_only) 0 else r.functions.items.len;
        while (i > 0) {
            i -= 1;
            const f = r.functions.items[i];
            var b = f.blocks.items.len;
            while (b > 0) {
                b -= 1;
                try appendKeys(r.arena, &names, f.blocks.items[b]);
            }
            try appendKeys(r.arena, &names, f.locals);
        }
        try names.appendSlice(r.arena, r.globals.keys());
        try names.appendSlice(r.arena, r.predeclared.names);
        const message = if (try didYouMean(r.arena, name, names.items)) |better|
            try std.fmt.allocPrint(r.arena, "Variable `{s}` not found, did you mean `{s}`?", .{ name, better })
        else
            try std.fmt.allocPrint(r.arena, "Variable `{s}` not found", .{name});
        r.failure = .{ .message = message, .begin = span.begin, .end = span.end };
        return error.NotFound;
    }

    fn stmt(r: *Resolver, s: *const Stmt) ResolveError!void {
        switch (s.node) {
            .@"break", .@"continue", .pass => {},
            .@"return" => |e| if (e) |x| try r.expr(x),
            .expression => |e| try r.expr(e),
            .assign => |a| {
                try r.expr(a.rhs);
                try r.target(&a.lhs);
                if (a.ty) |t| try r.typeExpr(t);
            },
            .assign_modify => |a| {
                try r.target(&a.lhs);
                try r.expr(a.rhs);
            },
            .statements => |xs| for (xs) |*x| try r.stmt(x),
            .@"if" => |x| {
                try r.expr(x.cond);
                try r.stmt(x.body);
            },
            .if_else => |x| {
                try r.expr(x.cond);
                try r.stmt(x.then);
                try r.stmt(x.otherwise);
            },
            .@"for" => |x| {
                try r.expr(x.over);
                try r.target(&x.variable);
                try r.stmt(x.body);
            },
            .def => |d| {
                try r.lookup(d.name.text, d.name.span, false);
                try r.function(s.span.begin, d.params, d.return_type, .{ .stmt = d.body });
            },
            .load => |l| for (l.args) |arg| try r.lookup(arg.local.text, arg.local.span, false),
        }
    }

    /// The target of an assignment: a name is bound where it is (it was collected), an index or a field reads its parts.
    fn target(r: *Resolver, t: *const ast.AssignTarget) ResolveError!void {
        switch (t.node) {
            .tuple => |xs| for (xs) |*x| try r.target(x),
            .dot => |d| try r.expr(d.object),
            .index => |x| {
                try r.expr(x.object);
                try r.expr(x.index);
            },
            .identifier => |n| try r.lookup(n, t.span, false),
        }
    }

    fn typeExpr(r: *Resolver, e: *const Expr) ResolveError!void {
        try r.exprIn(e, true);
    }

    fn expr(r: *Resolver, e: *const Expr) ResolveError!void {
        try r.exprIn(e, false);
    }

    fn exprIn(r: *Resolver, e: *const Expr, globals_only: bool) ResolveError!void {
        switch (e.node) {
            .identifier => |n| try r.lookup(n, e.span, globals_only),
            .tuple, .list => |xs| for (xs) |x| try r.exprIn(x, globals_only),
            .dot => |d| try r.exprIn(d.object, globals_only),
            .call => |c| {
                try r.exprIn(c.callee, globals_only);
                for (c.args) |a| try r.exprIn(switch (a.node) {
                    .positional, .args, .kwargs => |x| x,
                    .named => |n| n.value,
                }, globals_only);
            },
            .index => |x| {
                try r.exprIn(x.object, globals_only);
                try r.exprIn(x.index, globals_only);
            },
            .index2 => |x| {
                try r.exprIn(x.object, globals_only);
                try r.exprIn(x.first, globals_only);
                try r.exprIn(x.second, globals_only);
            },
            .slice => |x| {
                try r.exprIn(x.object, globals_only);
                for ([_]?*Expr{ x.start, x.stop, x.step }) |p| if (p) |y| try r.exprIn(y, globals_only);
            },
            .lambda => |l| try r.function(e.span.begin, l.params, null, .{ .expr = l.body }),
            .literal => {},
            .not, .minus, .plus, .bit_not => |x| try r.exprIn(x, globals_only),
            .op => |o| {
                try r.exprIn(o.lhs, globals_only);
                try r.exprIn(o.rhs, globals_only);
            },
            .@"if" => |x| {
                try r.exprIn(x.cond, globals_only);
                try r.exprIn(x.then, globals_only);
                try r.exprIn(x.otherwise, globals_only);
            },
            .dict => |es| for (es) |en| {
                try r.exprIn(en.key, globals_only);
                try r.exprIn(en.value, globals_only);
            },
            .list_comprehension => |c| try r.comprehension(e.span.begin, c.first, c.clauses, &.{c.item}),
            .dict_comprehension => |c| try r.comprehension(e.span.begin, c.first, c.clauses, &.{ c.key, c.value }),
            .fstring => |f| for (f.expressions) |x| try r.exprIn(x, globals_only),
        }
    }

    fn comprehension(r: *Resolver, at: usize, first: ast.ForClause, clauses: []const ast.Clause, items: []const *Expr) ResolveError!void {
        // The first iterable is read outside the block.
        try r.expr(first.over);
        const f = r.current();
        var block: std.StringHashMapUnmanaged(u32) = .empty;
        var slots: std.ArrayList(u32) = .empty;
        var names: std.ArrayList([]const u8) = .empty;
        try collectTarget(r.arena, &first.variable, &names);
        for (clauses) |c| switch (c) {
            .@"for" => |fc| try collectTarget(r.arena, &fc.variable, &names),
            .@"if" => {},
        };
        for (names.items) |n| {
            const gop = try block.getOrPut(r.arena, n);
            if (gop.found_existing) continue;
            gop.value_ptr.* = f.scope.slots;
            try slots.append(r.arena, f.scope.slots);
            f.scope.slots += 1;
        }
        try r.res.comprehensions.put(r.arena, at, slots.items);
        try f.blocks.append(r.arena, block);
        try r.target(&first.variable);
        for (clauses) |c| switch (c) {
            .@"for" => |fc| {
                try r.expr(fc.over);
                try r.target(&fc.variable);
            },
            .@"if" => |cond| try r.expr(cond),
        };
        for (items) |x| try r.expr(x);
        _ = f.blocks.pop();
    }

    /// A `def` or a `lambda` at `at`: its defaults and types are read where it is; its body in a frame of its own, whose first slots are
    /// its named parameters, in order.
    fn function(r: *Resolver, at: usize, params: []const ast.Parameter, return_type: ?*const Expr, body: Body) ResolveError!void {
        for (params) |p| if (p.named()) |n| {
            if (n.default) |d| try r.expr(d);
            if (n.ty) |t| try r.typeExpr(t);
        };
        if (return_type) |t| try r.typeExpr(t);
        const scope = try r.arena.create(Scope);
        scope.* = .{};
        var f: Function = .{ .scope = scope };
        var names: std.ArrayList([]const u8) = .empty;
        for (params) |p| if (p.named()) |n| try names.append(r.arena, n.name.text);
        switch (body) {
            .stmt => |s| try collectStmt(r.arena, s, &names, .with_loads),
            .expr => {},
        }
        for (names.items) |n| {
            const gop = try f.locals.getOrPut(r.arena, n);
            if (gop.found_existing) continue;
            gop.value_ptr.* = scope.slots;
            scope.slots += 1;
        }
        try r.functions.append(r.arena, &f);
        for (params) |p| if (p.named()) |n| try r.bind(n.name.span.begin, .{ .local = f.locals.get(n.name.text).? });
        switch (body) {
            .stmt => |s| try r.stmt(s),
            .expr => |x| try r.expr(x),
        }
        _ = r.functions.pop();
        try r.res.scopes.put(r.arena, at, scope);
    }
};

const Body = union(enum) { stmt: *const Stmt, expr: *const Expr };

/// Whether `collectStmt` collects the names `load` statements bind.
const Loads = enum { with_loads, without_loads };

/// The names `s` assigns, in order, without those of the functions and comprehensions in it.
fn collectStmt(arena: Allocator, s: *const Stmt, out: *std.ArrayList([]const u8), loads: Loads) Allocator.Error!void {
    switch (s.node) {
        .assign => |a| try collectTarget(arena, &a.lhs, out),
        .assign_modify => |a| try collectTarget(arena, &a.lhs, out),
        .statements => |xs| for (xs) |*x| try collectStmt(arena, x, out, loads),
        .@"if" => |x| try collectStmt(arena, x.body, out, loads),
        .if_else => |x| {
            try collectStmt(arena, x.then, out, loads);
            try collectStmt(arena, x.otherwise, out, loads);
        },
        .@"for" => |x| {
            try collectTarget(arena, &x.variable, out);
            try collectStmt(arena, x.body, out, loads);
        },
        .def => |d| try out.append(arena, d.name.text),
        .load => |l| if (loads == .with_loads) for (l.args) |arg| try out.append(arena, arg.local.text),
        .@"break", .@"continue", .pass, .@"return", .expression => {},
    }
}

fn collectTarget(arena: Allocator, t: *const ast.AssignTarget, out: *std.ArrayList([]const u8)) Allocator.Error!void {
    switch (t.node) {
        .tuple => |xs| for (xs) |*x| try collectTarget(arena, x, out),
        .identifier => |n| try out.append(arena, n),
        .dot, .index => {},
    }
}

fn appendKeys(arena: Allocator, out: *std.ArrayList([]const u8), m: std.StringHashMapUnmanaged(u32)) Allocator.Error!void {
    var it = m.keyIterator();
    while (it.next()) |k| try out.append(arena, k.*);
}

/// The first of `variants` nearest to `name`, when one is within the distance upstream allows (did_you_mean.rs).
pub fn didYouMean(arena: Allocator, name: []const u8, variants: []const []const u8) Allocator.Error!?[]const u8 {
    if (name.len == 0) return null;
    const max: usize = if (name.len <= 2) 1 else 2;
    var best: ?[]const u8 = null;
    var best_distance: usize = max + 1;
    for (variants) |v| {
        const d = try levenshtein(arena, name, v);
        if (d < best_distance) {
            best = v;
            best_distance = d;
        }
    }
    return best;
}

/// The Levenshtein distance of `a` and `b`, counted in characters (strsim's `levenshtein`).
pub fn levenshtein(arena: Allocator, a: []const u8, b: []const u8) Allocator.Error!usize {
    const xs = try codepoints(arena, a);
    const ys = try codepoints(arena, b);
    const row = try arena.alloc(usize, ys.len + 1);
    for (row, 0..) |*c, i| c.* = i;
    for (xs, 0..) |x, i| {
        var diagonal = row[0];
        row[0] = i + 1;
        for (ys, 0..) |y, j| {
            const above = row[j + 1];
            row[j + 1] = @min(@min(above + 1, row[j] + 1), diagonal + @intFromBool(x != y));
            diagonal = above;
        }
    }
    return row[ys.len];
}

fn codepoints(arena: Allocator, s: []const u8) Allocator.Error![]const u21 {
    var out = try arena.alloc(u21, s.len);
    var n: usize = 0;
    var it = std.unicode.Utf8View.initUnchecked(s).iterator();
    while (it.nextCodepoint()) |c| : (n += 1) out[n] = c;
    return out[0..n];
}
