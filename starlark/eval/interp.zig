//! The evaluator: it runs a resolved module (resolve.zig) statement by statement over its syntax tree.
//!
//! An evaluation (`Eval`) holds the frame of the code that runs (its local variables), the module whose globals that code reads, the
//! counters of its limits, and the failure of the last operation that failed. Every operation that fails sets `failure` (`fail`) and
//! returns `error.Starlark`; the first expression or statement the error leaves without a location is given its own, so the error points
//! at the innermost code that failed.
//!
//! Two limits stop a runaway evaluation (Limits): a number of steps (each statement run, each iteration of a loop or a comprehension, each
//! call) and a number of bytes held. Past either one, evaluation stops with `error.StepLimit` or `error.MemoryLimit`, which no Starlark
//! code can catch.

const std = @import("std");
const Allocator = std.mem.Allocator;
const syntax = @import("starlark_syntax");
const ast = syntax.ast;
const Expr = ast.Expr;
const Stmt = ast.Stmt;
const Dialect = syntax.dialect.Dialect;
const value = @import("value.zig");
const Value = value.Value;
const resolve = @import("resolve.zig");
const ops = @import("ops.zig");
const format = @import("format.zig");
const call = @import("call.zig");
const types = @import("types.zig");
const module_ = @import("module.zig");
const heap = @import("heap.zig");

pub const Module = module_.Module;

/// `Starlark`: an error of the program, described by `Eval.failure`. `StepLimit` and `MemoryLimit`: a limit of `Limits` stopped the
/// evaluation. `OutOfMemory`: the machine has no more memory.
pub const Error = error{ Starlark, StepLimit, MemoryLimit, OutOfMemory };

/// What an evaluation may spend: steps (statements, loop iterations and calls) and bytes held at once. Null is no limit.
pub const Limits = struct {
    max_steps: ?u64 = null,
    max_bytes: ?usize = null,
    /// How deep calls may nest; past it a call fails with `Starlark call stack overflow`.
    max_depth: u32 = 500,
};

/// Where an error happened: its message, and the span and module of the innermost code it happened in (null until an expression or a
/// statement gives it its own).
pub const Failure = struct {
    message: []const u8,
    span: ?ast.Span = null,
    module: ?*const Module = null,
};

/// An argument of a message (`Eval.fail`): each `{}` of the format takes the next one.
pub const Arg = union(enum) {
    s: []const u8,
    n: i64,
    u: usize,
    /// The value's `repr`.
    v: Value,
    /// The value's type name.
    t: Value,
};

/// The local variables of a call to a function, or of a module's top level (its comprehensions'): one slot each, null until assigned.
/// `parent` is the frame the function was defined in, which its free variables are read from.
pub const Frame = struct {
    slots: []?Value,
    parent: ?*Frame,
    /// Whether the frame outlives its call (a function defined in it reads it, scope.captured): only such a frame is ever a parent.
    persistent: bool,
    frozen: bool = false,

    pub fn freeze(f: *Frame) void {
        if (f.frozen) return;
        f.frozen = true;
        for (f.slots) |s| if (s) |v| value.freeze(v);
    }
};

/// The body of a function: a `def`'s statements or a `lambda`'s expression.
pub const Body = union(enum) { stmt: *const Stmt, expr: *const Expr };

/// The code of a function: a `def` statement or a `lambda` expression, and its resolved frame.
pub const Code = struct {
    name: []const u8,
    body: Body,
    scope: *const resolve.Scope,
    /// The parameters before a `/` take no names; those after `*` or `*args` must be named. Index into the named parameters.
    positional_only: usize,
    /// How many named parameters may be given by position.
    positional: usize,
    /// The index among the named parameters of `*args` and `**kwargs`.
    args: ?usize,
    kwargs: ?usize,
    /// The named parameters (without `/`, `*`).
    named: []const ast.Parameter.Named,
};

/// A call being run (one frame of the call stack): what was called, the module whose code made the call, where in it, and the call that
/// was being run when it was made. It lives in `callValue`'s frame for as long as the call runs.
pub const Call = struct {
    callee: Value,
    /// The module being evaluated when the call was made: the file of the call's site.
    site: *const Module,
    /// The call expression in `site` that made the call; null for a call a builtin or the host made (`sorted`'s `key`, a `partial`'s
    /// function, a function `Session.call` runs), which has no site in Starlark code (Buck2's frame without a location).
    span: ?ast.Span,
    parent: ?*const Call,

    /// What was called, by name: a function's or a builtin's name (a method's, for a bound method), else the type of the value.
    pub fn name(c: *const Call) []const u8 {
        return switch (c.callee) {
            .function => |f| f.name,
            .builtin => |b| b.name,
            .bound => |b| b.method.name,
            // Buck2's name of a partial in its call stack (starlark-rust's partial.rs, `name_for_call_stack`).
            .partial => "partial",
            else => c.callee.typeName(),
        };
    }
};

pub const Eval = struct {
    /// Values: the arena of the module being evaluated, counted against the budget (heap.zig).
    arena: Allocator,
    /// Frames of calls whose locals no nested function reads, given back when the call returns; also counted.
    gpa: Allocator,
    budget: *heap.Budget,
    session: *module_.Session,
    module: *Module,
    frame: *Frame,
    limits: Limits,
    steps: u64 = 0,
    depth: u32 = 0,
    /// The calls being run, innermost first (call.zig, `callValue`): the call stack a host reads (Buck2's `call_stack_frame`).
    calls: ?*const Call = null,
    failure: Failure = .{ .message = "" },
    /// The value of the `return` being run.
    returned: Value = .none,
    /// The span, in `module`, of the call expression whose callee is being called: where `record(...)` and `enum(...)` take the identity
    /// of the type they make from (record.zig, `siteId`).
    call_span: ast.Span = .{ .begin = 0, .end = 0 },
    /// The span of the call expression whose callee `callValue` calls next: `callExpr` sets it, and `callValue` takes it into the call's
    /// frame and clears it, so that a call a builtin or the host makes has none.
    next_site: ?ast.Span = null,

    /// Sets the failure to `fmt` with `args` in its `{}`s and returns `error.Starlark`.
    pub fn fail(ev: *Eval, fmt: []const u8, args: []const Arg) Error {
        var out: std.Io.Writer.Allocating = .init(ev.arena);
        writeMessage(&out.writer, fmt, args) catch return ev.oom();
        ev.failure = .{ .message = out.written() };
        return error.Starlark;
    }

    /// `error.MemoryLimit` when the memory limit refused the allocation that failed, else `error.OutOfMemory`.
    pub fn oom(ev: *Eval) Error {
        return if (ev.budget.refused != null) error.MemoryLimit else error.OutOfMemory;
    }

    /// Counts a step; past the limit, stops the evaluation.
    pub fn step(ev: *Eval) Error!void {
        ev.steps += 1;
        if (ev.limits.max_steps) |max| if (ev.steps > max) return error.StepLimit;
    }

    pub fn dialect(ev: *const Eval) Dialect {
        return ev.module.dialect;
    }

    // -----------------------------------------------------------------------------------------------------------------------------
    // Statements.

    pub const Flow = enum { next, @"break", @"continue", @"return" };

    pub fn exec(ev: *Eval, s: *const Stmt) Error!Flow {
        return ev.execStmt(s) catch |e| ev.locate(e, s.span);
    }

    fn execStmt(ev: *Eval, s: *const Stmt) Error!Flow {
        if (s.node != .statements) try ev.step();
        switch (s.node) {
            .@"break" => return .@"break",
            .@"continue" => return .@"continue",
            .pass => {},
            .@"return" => |e| {
                ev.returned = if (e) |x| try ev.eval(x) else .none;
                return .@"return";
            },
            .expression => |e| _ = try ev.eval(e),
            .assign => |a| {
                const v = try ev.eval(a.rhs);
                if (a.ty) |t| try ev.checkAnnotation(t, v);
                try ev.assign(&a.lhs, v);
            },
            .assign_modify => |a| try ev.assignModify(&a.lhs, a.op, a.rhs),
            .statements => |xs| for (xs) |*x| {
                const flow = try ev.exec(x);
                if (flow != .next) return flow;
            },
            .@"if" => |x| if ((try ev.eval(x.cond)).truth()) return ev.exec(x.body),
            .if_else => |x| return ev.exec(if ((try ev.eval(x.cond)).truth()) x.then else x.otherwise),
            .@"for" => |x| {
                var it = try ops.iterate(ev, try ev.eval(x.over), null);
                defer it.end();
                while (it.next()) |item| {
                    try ev.step();
                    try ev.assign(&x.variable, item);
                    switch (try ev.exec(x.body)) {
                        .next, .@"continue" => {},
                        .@"break" => break,
                        .@"return" => return .@"return",
                    }
                }
            },
            .def => |d| {
                const f = try ev.function(s.span.begin, d.name.text, d.params, d.return_type, .{ .stmt = d.body });
                ev.setName(d.name.span.begin, .{ .function = f });
            },
            .load => |l| try module_.execLoad(ev, l),
        }
        return .next;
    }

    /// Gives an error that has no location yet the span `span` of the module that runs.
    fn locate(ev: *Eval, e: Error, span: ast.Span) Error {
        if (e == error.Starlark and ev.failure.span == null) {
            ev.failure.span = span;
            ev.failure.module = ev.module;
        }
        return e;
    }

    /// Checks an annotated assignment's value against its type (only in a dialect that checks types).
    fn checkAnnotation(ev: *Eval, t: *const Expr, v: Value) Error!void {
        if (ev.dialect().enable_types != .enable) return;
        const ty = try types.compile(ev, t);
        // starlark-rust names no variable here: its message ends `for return type` (bc/instr_impl.rs, `check_type(expr, None)`).
        try types.check(ev, ty, v, null);
    }

    // -----------------------------------------------------------------------------------------------------------------------------
    // Names.

    fn binding(ev: *const Eval, at: usize) resolve.Binding {
        return ev.module.resolution.binding(at);
    }

    /// The value of the name `name` used at `at`.
    fn getName(ev: *Eval, name: []const u8, at: usize) Error!Value {
        switch (ev.binding(at)) {
            .local => |s| return ev.frame.slots[s] orelse ev.fail("local variable {} referenced before assignment", &.{.{ .s = name }}),
            .free => |f| return ev.outer(f.depth).slots[f.slot] orelse ev.fail("local variable {} referenced before assignment", &.{.{ .s = name }}),
            .global => |g| return ev.module.slots[g] orelse ev.fail("global variable {} referenced before assignment", &.{.{ .s = name }}),
            .predeclared => |p| return ev.module.predeclared.values[p],
        }
    }

    fn outer(ev: *Eval, depth: u32) *Frame {
        var f = ev.frame;
        for (0..depth) |_| f = f.parent.?;
        return f;
    }

    /// Assigns the name assigned at `at`. A global names a record type or an enum type it is assigned, if nothing has named it yet,
    /// and tells a value of the host's type its name when its kind takes one (record.zig, `exportAs`).
    pub fn setName(ev: *Eval, at: usize, v: Value) void {
        switch (ev.binding(at)) {
            .local => |s| ev.frame.slots[s] = v,
            .free => |f| ev.outer(f.depth).slots[f.slot] = v,
            .global => |g| {
                ev.module.slots[g] = v;
                @import("record.zig").exportAs(v, ev.module.resolution.globals[g]);
            },
            // A name assigned is never predeclared: resolve.zig binds it to a local or a global.
            .predeclared => {},
        }
    }

    // -----------------------------------------------------------------------------------------------------------------------------
    // Assignment.

    /// Assigns `v` to the target `t`: a name, an element (`x[i]`), a field (`x.f`), or a tuple or list of targets, which unpacks `v`.
    pub fn assign(ev: *Eval, t: *const ast.AssignTarget, v: Value) Error!void {
        switch (t.node) {
            .identifier => ev.setName(t.span.begin, v),
            .index => |x| {
                const object = try ev.eval(x.object);
                const index = try ev.eval(x.index);
                try ops.setIndex(ev, object, index, v);
            },
            .dot => |d| {
                const object = try ev.eval(d.object);
                return ev.fail("cannot set field {} of a value of type {}", &.{ .{ .s = d.field.text }, .{ .t = object } });
            },
            .tuple => |xs| {
                const items = try ops.unpack(ev, v, xs.len);
                for (xs, items) |*x, item| try ev.assign(x, item);
            },
        }
    }

    /// `t op= rhs`: the target's parts are evaluated once, before `rhs`. A list's `+=` extends the list itself.
    fn assignModify(ev: *Eval, t: *const ast.AssignTarget, op: ast.AssignOp, rhs: *const Expr) Error!void {
        switch (t.node) {
            .identifier => |n| {
                const old = try ev.getName(n, t.span.begin);
                const new = try ops.augmented(ev, old, op, try ev.eval(rhs));
                ev.setName(t.span.begin, new);
            },
            .index => |x| {
                const object = try ev.eval(x.object);
                const index = try ev.eval(x.index);
                const old = try ops.getIndex(ev, object, index);
                const new = try ops.augmented(ev, old, op, try ev.eval(rhs));
                try ops.setIndex(ev, object, index, new);
            },
            .dot => |d| {
                const object = try ev.eval(d.object);
                const old = try ops.getAttr(ev, object, d.field.text);
                const new = try ops.augmented(ev, old, op, try ev.eval(rhs));
                // A field's `+=` that changed a list in place leaves the field as it was; any other is refused as an assignment.
                if (old == .list and new == .list and old.list == new.list) return;
                return ev.fail("cannot set field {} of a value of type {}", &.{ .{ .s = d.field.text }, .{ .t = object } });
            },
            // The parser refuses `(a, b) += x`.
            .tuple => return ev.fail("cannot use a tuple as the target of an augmented assignment", &.{}),
        }
    }

    // -----------------------------------------------------------------------------------------------------------------------------
    // Expressions.

    pub fn eval(ev: *Eval, e: *const Expr) Error!Value {
        return ev.evalExpr(e) catch |err| ev.locate(err, e.span);
    }

    fn evalExpr(ev: *Eval, e: *const Expr) Error!Value {
        switch (e.node) {
            .identifier => |n| return ev.getName(n, e.span.begin),
            .literal => |l| return switch (l) {
                .int => |i| .{ .int = try @import("int.zig").fromLiteral(ev.arena, i) },
                .float => |f| .{ .float = f },
                .string => |s| .{ .string = s },
                .bytes => ev.fail("bytes literals are not supported", &.{}),
                .ellipsis => ev.fail("`...` is only a type", &.{}),
            },
            .tuple => |xs| {
                const items = try ev.arena.alloc(Value, xs.len);
                for (xs, items) |x, *item| item.* = try ev.eval(x);
                return .{ .tuple = items };
            },
            .list => |xs| {
                const l = try ops.newList(ev, xs.len);
                for (xs) |x| l.items.appendAssumeCapacity(try ev.eval(x));
                return .{ .list = l };
            },
            .dict => |entries| {
                const d = try ops.newDict(ev);
                for (entries) |en| {
                    const k = try ev.eval(en.key);
                    const v = try ev.eval(en.value);
                    if (try d.get(ev, k) != null) return ev.fail("duplicate key: {}", &.{.{ .v = k }});
                    try d.put(ev, k, v);
                }
                return .{ .dict = d };
            },
            .dot => |d| return ops.getAttr(ev, try ev.eval(d.object), d.field.text),
            .call => |c| return call.callExpr(ev, c, e.span),
            .index => |x| {
                const object = try ev.eval(x.object);
                return ops.getIndex(ev, object, try ev.eval(x.index));
            },
            .index2 => |x| {
                // `dict[K, V]` and `tuple[A, B]` are types as values (`field(dict[str, int])`); any other `a[b, c]` is refused.
                const object = try ev.eval(x.object);
                const base: ?*const types.Type = switch (object) {
                    .builtin => |b| b.as_type,
                    .type => |t| t,
                    else => null,
                };
                if (base) |t| {
                    const pair = try ev.arena.alloc(Value, 2);
                    pair[0] = try ev.eval(x.first);
                    pair[1] = try ev.eval(x.second);
                    if (try types.appliedValue(ev, t, .{ .tuple = pair })) |a| return .{ .type = a };
                }
                return ev.fail("an index of two expressions is only a type", &.{});
            },
            .slice => |x| {
                const object = try ev.eval(x.object);
                const start = if (x.start) |y| try ev.eval(y) else Value.none;
                const stop = if (x.stop) |y| try ev.eval(y) else Value.none;
                const stride = if (x.step) |y| try ev.eval(y) else Value.none;
                return ops.slice(ev, object, start, stop, stride);
            },
            .lambda => |l| return .{ .function = try ev.function(e.span.begin, "lambda", l.params, null, .{ .expr = l.body }) },
            .not => |x| return .{ .bool = !(try ev.eval(x)).truth() },
            .minus => |x| return ops.unary(ev, .minus, try ev.eval(x)),
            .plus => |x| return ops.unary(ev, .plus, try ev.eval(x)),
            .bit_not => |x| return ops.unary(ev, .bit_not, try ev.eval(x)),
            .op => |o| {
                const lhs = try ev.eval(o.lhs);
                switch (o.op) {
                    .@"and" => return if (lhs.truth()) ev.eval(o.rhs) else lhs,
                    .@"or" => return if (lhs.truth()) lhs else ev.eval(o.rhs),
                    else => return ops.binary(ev, o.op, lhs, try ev.eval(o.rhs)),
                }
            },
            .@"if" => |x| return ev.eval(if ((try ev.eval(x.cond)).truth()) x.then else x.otherwise),
            .list_comprehension => |c| {
                const l = try ops.newList(ev, 0);
                try ev.comprehension(e.span.begin, c.first, c.clauses, .{ .list = .{ .list = l, .item = c.item } });
                return .{ .list = l };
            },
            .dict_comprehension => |c| {
                const d = try ops.newDict(ev);
                try ev.comprehension(e.span.begin, c.first, c.clauses, .{ .dict = .{ .dict = d, .key = c.key, .value = c.value } });
                return .{ .dict = d };
            },
            .fstring => |f| {
                const args = try ev.arena.alloc(Value, f.expressions.len);
                for (f.expressions, args) |x, *a| a.* = try ev.eval(x);
                return .{ .string = try format.format(ev, f.format.text, args) };
            },
        }
    }

    const Sink = union(enum) {
        list: struct { list: *value.List, item: *const Expr },
        dict: struct { dict: *value.Dict, key: *const Expr, value: *const Expr },
    };

    fn comprehension(ev: *Eval, at: usize, first: ast.ForClause, clauses: []const ast.Clause, sink: Sink) Error!void {
        // The comprehension's variables start unassigned each time it runs.
        for (ev.module.resolution.comprehensions.get(at).?) |s| ev.frame.slots[s] = null;
        try ev.forClause(first, clauses, sink);
    }

    fn forClause(ev: *Eval, clause: ast.ForClause, rest: []const ast.Clause, sink: Sink) Error!void {
        var it = try ops.iterate(ev, try ev.eval(clause.over), null);
        defer it.end();
        while (it.next()) |item| {
            try ev.step();
            try ev.assign(&clause.variable, item);
            try ev.runClauses(rest, sink);
        }
    }

    fn runClauses(ev: *Eval, rest: []const ast.Clause, sink: Sink) Error!void {
        if (rest.len == 0) return switch (sink) {
            .list => |l| {
                const v = try ev.eval(l.item);
                try l.list.items.append(ev.arena, v);
            },
            .dict => |d| {
                const k = try ev.eval(d.key);
                const v = try ev.eval(d.value);
                try d.dict.put(ev, k, v);
            },
        };
        switch (rest[0]) {
            .@"for" => |f| try ev.forClause(f, rest[1..], sink),
            .@"if" => |cond| if ((try ev.eval(cond)).truth()) try ev.runClauses(rest[1..], sink),
        }
    }

    // -----------------------------------------------------------------------------------------------------------------------------
    // Functions.

    /// The function a `def` or a `lambda` at `at` makes when it runs: its defaults evaluated now, once, and (where the dialect checks types)
    /// its annotations.
    fn function(ev: *Eval, at: usize, name: []const u8, params: []const ast.Parameter, return_type: ?*const Expr, body: Body) Error!*value.Function {
        const code = try call.code(ev, at, name, params, body);
        const check = ev.dialect().enable_types == .enable;
        const defaults = try ev.arena.alloc(?Value, code.named.len);
        const param_types = try ev.arena.alloc(?*const types.Type, code.named.len);
        for (code.named, defaults, param_types) |p, *d, *t| {
            d.* = if (p.default) |x| try ev.eval(x) else null;
            t.* = if (check and p.ty != null) try types.compile(ev, p.ty.?) else null;
            // A default is checked against its parameter's type when the `def` runs (bc/instr_impl.rs).
            if (t.*) |ty| if (d.*) |v| try types.check(ev, ty, v, p.name.text);
        }
        const f = try ev.arena.create(value.Function);
        f.* = .{
            .name = name,
            .code = code,
            .defaults = defaults,
            .param_types = param_types,
            .return_type = if (check and return_type != null) try types.compile(ev, return_type.?) else null,
            .env = if (ev.frame.persistent) ev.frame else null,
            .module = ev.module,
        };
        return f;
    }

    /// Runs `f`'s body with its parameters bound to `slots` (which `call.zig` filled), in a frame of `f`'s module.
    pub fn runFunction(ev: *Eval, f: *value.Function, frame: *Frame) Error!Value {
        const saved_frame = ev.frame;
        const saved_module = ev.module;
        ev.frame = frame;
        ev.module = f.module;
        defer {
            ev.frame = saved_frame;
            ev.module = saved_module;
        }
        const result: Value = switch (f.code.body) {
            .stmt => |s| if (try ev.exec(s) == .@"return") ev.returned else .none,
            .expr => |x| try ev.eval(x),
        };
        if (f.return_type) |t| try types.check(ev, t, result, null);
        return result;
    }
};

/// Writes `fmt` with each `{}` replaced by the next of `args`.
pub fn writeMessage(w: *std.Io.Writer, fmt: []const u8, args: []const Arg) std.Io.Writer.Error!void {
    var rest = fmt;
    var next: usize = 0;
    while (std.mem.indexOf(u8, rest, "{}")) |at| {
        try w.writeAll(rest[0..at]);
        rest = rest[at + 2 ..];
        switch (args[next]) {
            .s => |s| try w.writeAll(s),
            .n => |n| try w.print("{d}", .{n}),
            .u => |u| try w.print("{d}", .{u}),
            .v => |v| try value.writeRepr(w, v, 0),
            .t => |v| try w.writeAll(v.typeName()),
        }
        next += 1;
    }
    try w.writeAll(rest);
}
