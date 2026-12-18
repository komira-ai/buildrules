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
    // The body is walked twice: once counting the uses of variables from around `f`, which bounds its captures, then once filling room
    // for that many. The walk itself allocates nothing.
    var count: Walker = .{ .f = f };
    count.body();
    var w: Walker = .{ .f = f, .found = try a.alloc(Capture, count.n), .slots = try a.alloc(*const ?Value, count.n) };
    w.body();
    return w.found.?[0..w.n];
}

const Walker = struct {
    f: *const Function,
    /// Room for the captures, or null while the walk counts.
    found: ?[]Capture = null,
    /// The slot each capture is, so that a variable used twice is one capture.
    slots: []*const ?Value = &.{},
    /// The captures found, or the uses counted.
    n: usize = 0,

    fn body(w: *Walker) void {
        switch (w.f.code.body) {
            .stmt => |s| w.stmt(s, 0),
            .expr => |e| w.expr(e, 0),
        }
    }

    /// The use of `name` at `at`, `depth` functions inside `f`'s body.
    fn use(w: *Walker, at: usize, name: []const u8, depth: u32) void {
        const b = w.f.module.resolution.binding(at);
        if (b != .free or b.free.depth <= depth) return;
        const found = w.found orelse {
            w.n += 1;
            return;
        };
        // Depth 1 from `f`'s body is the frame `f` was defined in.
        var frame: *const Frame = w.f.env.?;
        for (0..b.free.depth - depth - 1) |_| frame = frame.parent.?;
        const slot = &frame.slots[b.free.slot];
        for (w.slots[0..w.n]) |s| if (s == slot) return;
        const v = slot.* orelse return;
        w.slots[w.n] = slot;
        found[w.n] = .{ .name = name, .value = v };
        w.n += 1;
    }

    fn exprs(w: *Walker, xs: []const *ast.Expr, depth: u32) void {
        for (xs) |x| w.expr(x, depth);
    }

    fn opt(w: *Walker, x: ?*const ast.Expr, depth: u32) void {
        if (x) |e| w.expr(e, depth);
    }

    fn expr(w: *Walker, e: *const ast.Expr, depth: u32) void {
        switch (e.node) {
            .tuple, .list => |xs| w.exprs(xs, depth),
            .dot => |d| w.expr(d.object, depth),
            .call => |c| {
                w.expr(c.callee, depth);
                for (c.args) |arg| switch (arg.node) {
                    .positional, .args, .kwargs => |x| w.expr(x, depth),
                    .named => |n| w.expr(n.value, depth),
                };
            },
            .index => |x| {
                w.expr(x.object, depth);
                w.expr(x.index, depth);
            },
            .index2 => |x| {
                w.expr(x.object, depth);
                w.expr(x.first, depth);
                w.expr(x.second, depth);
            },
            .slice => |x| {
                w.expr(x.object, depth);
                w.opt(x.start, depth);
                w.opt(x.stop, depth);
                w.opt(x.step, depth);
            },
            .identifier => |name| w.use(e.span.begin, name, depth),
            .lambda => |l| {
                w.params(l.params, depth);
                w.expr(l.body, depth + 1);
            },
            .literal => {},
            .not, .minus, .plus, .bit_not => |x| w.expr(x, depth),
            .op => |o| {
                w.expr(o.lhs, depth);
                w.expr(o.rhs, depth);
            },
            .@"if" => |x| {
                w.expr(x.cond, depth);
                w.expr(x.then, depth);
                w.expr(x.otherwise, depth);
            },
            .dict => |entries| for (entries) |entry| {
                w.expr(entry.key, depth);
                w.expr(entry.value, depth);
            },
            // A comprehension's variables are in the frame of the function it is in.
            .list_comprehension => |c| {
                w.clauses(c.first, c.clauses, depth);
                w.expr(c.item, depth);
            },
            .dict_comprehension => |c| {
                w.clauses(c.first, c.clauses, depth);
                w.expr(c.key, depth);
                w.expr(c.value, depth);
            },
            .fstring => |f| w.exprs(f.expressions, depth),
        }
    }

    fn clauses(w: *Walker, first: ast.ForClause, rest: []const ast.Clause, depth: u32) void {
        w.expr(first.over, depth);
        w.target(first.variable, depth);
        for (rest) |c| switch (c) {
            .@"for" => |f| {
                w.expr(f.over, depth);
                w.target(f.variable, depth);
            },
            .@"if" => |x| w.expr(x, depth),
        };
    }

    /// The defaults and annotations of a nested function's parameters, evaluated where it is defined.
    fn params(w: *Walker, ps: []const ast.Parameter, depth: u32) void {
        for (ps) |p| if (p.named()) |n| {
            w.opt(n.ty, depth);
            w.opt(n.default, depth);
        };
    }

    fn target(w: *Walker, t: ast.AssignTarget, depth: u32) void {
        switch (t.node) {
            .tuple => |xs| for (xs) |x| w.target(x, depth),
            .dot => |d| w.expr(d.object, depth),
            .index => |x| {
                w.expr(x.object, depth);
                w.expr(x.index, depth);
            },
            // An assigned name is a local of the function that assigns it.
            .identifier => {},
        }
    }

    fn stmt(w: *Walker, s: *const ast.Stmt, depth: u32) void {
        switch (s.node) {
            .@"break", .@"continue", .pass, .load => {},
            .@"return" => |x| w.opt(x, depth),
            .expression => |x| w.expr(x, depth),
            .assign => |x| {
                w.target(x.lhs, depth);
                w.opt(x.ty, depth);
                w.expr(x.rhs, depth);
            },
            .assign_modify => |x| {
                w.target(x.lhs, depth);
                w.expr(x.rhs, depth);
            },
            .statements => |xs| for (xs) |*x| w.stmt(x, depth),
            .@"if" => |x| {
                w.expr(x.cond, depth);
                w.stmt(x.body, depth);
            },
            .if_else => |x| {
                w.expr(x.cond, depth);
                w.stmt(x.then, depth);
                w.stmt(x.otherwise, depth);
            },
            .@"for" => |x| {
                w.expr(x.over, depth);
                w.target(x.variable, depth);
                w.stmt(x.body, depth);
            },
            .def => |d| {
                w.params(d.params, depth);
                w.opt(d.return_type, depth);
                w.stmt(d.body, depth + 1);
            },
        }
    }
};
