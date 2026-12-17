//! What a function made by `def` or `lambda` captures: the variables of the functions around it that its body reads (its free
//! variables, starlark_eval's resolve.zig), each with the value it holds, and the defaults of its parameters. A dynamic step is kept as
//! its function's module and name and these values (registry.zig); a value a store cannot keep (engine/analysis/storable.zig) among
//! them is refused by its name.
//!
//! The body is walked, with the functions and lambdas nested in it: a name whose binding is a free variable reaching past the function
//! is a capture. Each variable is one capture, named as the body names it, in the order its first use appears; a variable not assigned
//! yet holds nothing and is no capture. A global of the module is no capture: it is the module's, which the function's module names.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const syntax = @import("starlark_syntax");
const ast = syntax.ast;
const Value = eval.value.Value;
const Function = eval.value.Function;
const Frame = eval.interp.Frame;

/// A variable a function reads from a function around it, and its value.
pub const Capture = struct {
    name: []const u8,
    value: Value,
};

/// The captures of `f`, made in `a`.
pub fn captures(a: Allocator, f: *const Function) Allocator.Error![]const Capture {
    var w: Walker = .{ .a = a, .f = f };
    switch (f.code.body) {
        .stmt => |s| try w.stmt(s, 0),
        .expr => |e| try w.expr(e, 0),
    }
    return w.found.items;
}

const Walker = struct {
    a: Allocator,
    f: *const Function,
    found: std.ArrayList(Capture) = .empty,
    /// The slot each capture is, so that a variable used twice is one capture.
    slots: std.ArrayList(*const ?Value) = .empty,

    /// The use of `name` at `at`, `depth` functions inside `f`'s body.
    fn use(w: *Walker, at: usize, name: []const u8, depth: u32) Allocator.Error!void {
        const b = w.f.module.resolution.bindings.get(at) orelse return;
        if (b != .free or b.free.depth <= depth) return;
        // Depth 1 from `f`'s body is the frame `f` was defined in.
        var frame: *const Frame = w.f.env.?;
        for (0..b.free.depth - depth - 1) |_| frame = frame.parent.?;
        const slot = &frame.slots[b.free.slot];
        for (w.slots.items) |s| if (s == slot) return;
        const v = slot.* orelse return;
        try w.slots.append(w.a, slot);
        try w.found.append(w.a, .{ .name = name, .value = v });
    }

    fn exprs(w: *Walker, xs: []const *ast.Expr, depth: u32) Allocator.Error!void {
        for (xs) |x| try w.expr(x, depth);
    }

    fn opt(w: *Walker, x: ?*const ast.Expr, depth: u32) Allocator.Error!void {
        if (x) |e| try w.expr(e, depth);
    }

    fn expr(w: *Walker, e: *const ast.Expr, depth: u32) Allocator.Error!void {
        switch (e.node) {
            .tuple, .list => |xs| try w.exprs(xs, depth),
            .dot => |d| try w.expr(d.object, depth),
            .call => |c| {
                try w.expr(c.callee, depth);
                for (c.args) |arg| switch (arg.node) {
                    .positional, .args, .kwargs => |x| try w.expr(x, depth),
                    .named => |n| try w.expr(n.value, depth),
                };
            },
            .index => |x| {
                try w.expr(x.object, depth);
                try w.expr(x.index, depth);
            },
            .index2 => |x| {
                try w.expr(x.object, depth);
                try w.expr(x.first, depth);
                try w.expr(x.second, depth);
            },
            .slice => |x| {
                try w.expr(x.object, depth);
                try w.opt(x.start, depth);
                try w.opt(x.stop, depth);
                try w.opt(x.step, depth);
            },
            .identifier => |name| try w.use(e.span.begin, name, depth),
            .lambda => |l| {
                try w.params(l.params, depth);
                try w.expr(l.body, depth + 1);
            },
            .literal => {},
            .not, .minus, .plus, .bit_not => |x| try w.expr(x, depth),
            .op => |o| {
                try w.expr(o.lhs, depth);
                try w.expr(o.rhs, depth);
            },
            .@"if" => |x| {
                try w.expr(x.cond, depth);
                try w.expr(x.then, depth);
                try w.expr(x.otherwise, depth);
            },
            .dict => |entries| for (entries) |entry| {
                try w.expr(entry.key, depth);
                try w.expr(entry.value, depth);
            },
            // A comprehension's variables are in the frame of the function it is in.
            .list_comprehension => |c| {
                try w.clauses(c.first, c.clauses, depth);
                try w.expr(c.item, depth);
            },
            .dict_comprehension => |c| {
                try w.clauses(c.first, c.clauses, depth);
                try w.expr(c.key, depth);
                try w.expr(c.value, depth);
            },
            .fstring => |f| try w.exprs(f.expressions, depth),
        }
    }

    fn clauses(w: *Walker, first: ast.ForClause, rest: []const ast.Clause, depth: u32) Allocator.Error!void {
        try w.expr(first.over, depth);
        try w.target(first.variable, depth);
        for (rest) |c| switch (c) {
            .@"for" => |f| {
                try w.expr(f.over, depth);
                try w.target(f.variable, depth);
            },
            .@"if" => |x| try w.expr(x, depth),
        };
    }

    /// The defaults and annotations of a nested function's parameters, evaluated where it is defined.
    fn params(w: *Walker, ps: []const ast.Parameter, depth: u32) Allocator.Error!void {
        for (ps) |p| if (p.named()) |n| {
            try w.opt(n.ty, depth);
            try w.opt(n.default, depth);
        };
    }

    fn target(w: *Walker, t: ast.AssignTarget, depth: u32) Allocator.Error!void {
        switch (t.node) {
            .tuple => |xs| for (xs) |x| try w.target(x, depth),
            .dot => |d| try w.expr(d.object, depth),
            .index => |x| {
                try w.expr(x.object, depth);
                try w.expr(x.index, depth);
            },
            // An assigned name is a local of the function that assigns it.
            .identifier => {},
        }
    }

    fn stmt(w: *Walker, s: *const ast.Stmt, depth: u32) Allocator.Error!void {
        switch (s.node) {
            .@"break", .@"continue", .pass, .load => {},
            .@"return" => |x| try w.opt(x, depth),
            .expression => |x| try w.expr(x, depth),
            .assign => |x| {
                try w.target(x.lhs, depth);
                try w.opt(x.ty, depth);
                try w.expr(x.rhs, depth);
            },
            .assign_modify => |x| {
                try w.target(x.lhs, depth);
                try w.expr(x.rhs, depth);
            },
            .statements => |xs| for (xs) |*x| try w.stmt(x, depth),
            .@"if" => |x| {
                try w.expr(x.cond, depth);
                try w.stmt(x.body, depth);
            },
            .if_else => |x| {
                try w.expr(x.cond, depth);
                try w.stmt(x.then, depth);
                try w.stmt(x.otherwise, depth);
            },
            .@"for" => |x| {
                try w.expr(x.over, depth);
                try w.target(x.variable, depth);
                try w.stmt(x.body, depth);
            },
            .def => |d| {
                try w.params(d.params, depth);
                try w.opt(d.return_type, depth);
                try w.stmt(d.body, depth + 1);
            },
        }
    }
};
