//! Modules and the session that evaluates them.
//!
//! A `Session` evaluates a file (`run`): it parses it, resolves its names (resolve.zig), runs its top level and then freezes it: every
//! value its globals hold can no longer change, so a module another one loads is the same to every loader. A module's values live in an
//! arena of its own; all of them, and the session's limits, are the session's.
//!
//! `load` here is the minimal loader of the evaluator's layer: the host's `Loader` turns a module string into a source, the session
//! evaluates each module once and keeps it, and `load` binds the names the module exports (its globals not starting with `_`; not those it
//! loaded itself, unless the dialect re-exports loads). A name the module does not export is `load: name X not found in module M`, with
//! the closest name it exports (misc.star's expected texts). The full loader (cells, cycles printed, injected globals) is a later layer's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const syntax = @import("starlark_syntax");
const ast = syntax.ast;
const Dialect = syntax.dialect.Dialect;
const value = @import("value.zig");
const Value = value.Value;
const resolve = @import("resolve.zig");
const interp = @import("interp.zig");
const heap = @import("heap.zig");
const Eval = interp.Eval;
const Error = interp.Error;

pub const Module = struct {
    path: []const u8,
    src: []const u8,
    dialect: Dialect,
    predeclared: resolve.Predeclared,
    resolution: resolve.Resolution = undefined,
    /// The globals, by slot (`resolution.globals`); null until assigned.
    slots: []?Value = &.{},
    /// Whether each global was bound by `load`.
    loaded: []bool = &.{},
    /// Everything the module's evaluation makes (its tree, its names, its values), freed when the session ends.
    arena: std.heap.ArenaAllocator,
    /// The arena, counted against the session's budget: what the evaluation allocates from.
    counting: heap.Counting = undefined,
    frozen: bool = false,

    /// The value the module exports as `name`, if it does.
    pub fn exported(m: *const Module, name: []const u8) ?Value {
        if (name.len != 0 and name[0] == '_') return null;
        for (m.resolution.globals, m.slots, m.loaded) |n, v, loaded| {
            if (!std.mem.eql(u8, n, name)) continue;
            if (loaded and !m.dialect.enable_load_reexport) return null;
            return v;
        }
        return null;
    }

    /// The names the module exports, in the order of their slots.
    fn exportedNames(m: *const Module, arena: Allocator) Allocator.Error![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (m.resolution.globals) |n| if (m.exported(n) != null) try out.append(arena, n);
        return out.items;
    }
};

/// A file to evaluate: its path (for errors), its text and what it predeclares.
pub const Source = struct {
    path: []const u8,
    text: []const u8,
    predeclared: resolve.Predeclared,
};

/// The host's modules: the source of the module string `name` of a `load`, or null when there is none. The text lives as long as the
/// session.
pub const Loader = struct {
    ctx: *anyopaque,
    find: *const fn (ctx: *anyopaque, arena: Allocator, name: []const u8) Allocator.Error!?Source,
};

pub const Options = struct {
    dialect: Dialect,
    limits: interp.Limits = .{},
    loader: ?Loader = null,
    /// Where `print` writes.
    out: ?*Writer = null,
};

pub const Session = struct {
    backing: Allocator,
    budget: heap.Budget,
    /// The backing allocator, counted against the budget: frames of calls.
    counting: heap.Counting,
    /// The session's own allocations (modules, the table of loaded modules), on the backing allocator.
    arena: std.heap.ArenaAllocator,
    /// The arena, counted against the budget as a module's is: each allocation, not each block the arena takes.
    own: heap.Counting,
    options: Options,
    /// Every module the session made, evaluated or not: their arenas hold what a failure points at until the session ends.
    all: std.ArrayList(*Module) = .empty,
    modules: std.StringHashMapUnmanaged(?*Module) = .empty,
    ev: Eval = undefined,

    /// A session over `backing`; `deinit` frees everything it allocated.
    pub fn init(s: *Session, backing: Allocator, options: Options) void {
        s.* = .{ .backing = backing, .budget = .{ .cap = options.limits.max_bytes }, .counting = undefined, .arena = .init(backing), .own = undefined, .options = options };
        s.counting = .{ .backing = backing, .budget = &s.budget };
        s.own = .{ .backing = s.arena.allocator(), .budget = &s.budget };
        s.ev = .{
            .arena = undefined,
            .gpa = s.counting.allocator(),
            .budget = &s.budget,
            .session = s,
            .module = undefined,
            .frame = undefined,
            .limits = options.limits,
        };
    }

    pub fn deinit(s: *Session) void {
        for (s.all.items) |m| m.arena.deinit();
        s.arena.deinit();
    }

    /// The failure of the last `run` or `call` that returned `error.Starlark`.
    pub fn failure(s: *const Session) interp.Failure {
        return s.ev.failure;
    }

    /// Evaluates `source` as a module of its own and freezes it. An allocation the budget refused anywhere is `error.MemoryLimit`.
    pub fn run(s: *Session, source: Source) Error!*Module {
        return s.evaluate(source) catch |e| return if (e == error.OutOfMemory) s.ev.oom() else e;
    }

    /// Writes what `print` printed.
    pub fn print(s: *Session, text: []const u8) Error!void {
        if (s.options.out) |w| w.writeAll(text) catch return s.ev.fail("print: cannot write the output", &.{});
    }

    fn evaluate(s: *Session, source: Source) Error!*Module {
        try s.all.ensureUnusedCapacity(s.own.allocator(), 1);
        const m = try s.own.allocator().create(Module);
        m.* = .{ .path = source.path, .src = source.text, .dialect = s.options.dialect, .predeclared = source.predeclared, .arena = .init(s.backing) };
        s.all.appendAssumeCapacity(m);
        m.counting = .{ .backing = m.arena.allocator(), .budget = &s.budget };
        const arena = m.counting.allocator();
        const ev = &s.ev;
        const saved = .{ ev.arena, ev.module, ev.frame };
        defer ev.arena, ev.module, ev.frame = saved;
        ev.arena = arena;
        ev.module = m;
        // The lexer reads UTF-8 only; a module a `load` reads is checked here, as the host checks the file it runs.
        if (!std.unicode.utf8ValidateSlice(source.text)) return ev.fail("{} is not UTF-8", &.{.{ .s = source.path }});
        const tree = switch (try syntax.parser.parse(arena, source.text, m.dialect)) {
            .module => |t| t,
            .failure => |f| return s.syntaxFailure(m, f),
        };
        m.resolution = switch (try resolve.resolve(arena, &tree, source.predeclared)) {
            .resolved => |r| r,
            .failure => |f| return s.syntaxFailure(m, f),
        };
        m.slots = try arena.alloc(?Value, m.resolution.globals.len);
        @memset(m.slots, null);
        m.loaded = try arena.alloc(bool, m.resolution.globals.len);
        @memset(m.loaded, false);
        const top = try arena.create(interp.Frame);
        top.* = .{ .slots = try arena.alloc(?Value, m.resolution.top.slots), .parent = null, .persistent = true };
        @memset(top.slots, null);
        ev.frame = top;
        _ = try ev.exec(&tree);
        // The module is frozen: its globals and everything they hold.
        for (m.slots) |v| if (v) |x| value.freeze(x);
        top.freeze();
        m.frozen = true;
        return m;
    }

    fn syntaxFailure(s: *Session, m: *Module, f: ast.Failure) Error {
        s.ev.failure = .{ .message = f.message, .span = .{ .begin = f.begin, .end = f.end }, .module = m };
        return error.Starlark;
    }

    /// The module `name` of a `load`, evaluated once.
    fn load(s: *Session, name: []const u8) Error!*Module {
        const ev = &s.ev;
        const gop = try s.modules.getOrPut(s.own.allocator(), name);
        if (gop.found_existing) return gop.value_ptr.* orelse ev.fail("cycle in the loads of module {}", &.{.{ .s = name }});
        gop.value_ptr.* = null;
        const loader = s.options.loader orelse return ev.fail("cannot load {}: this evaluation loads no modules", &.{.{ .s = name }});
        const source = try loader.find(loader.ctx, s.own.allocator(), name) orelse return ev.fail("cannot load {}: no such module", &.{.{ .s = name }});
        const m = try s.evaluate(source);
        // getOrPut above made the entry: this updates it, without allocating.
        s.modules.putAssumeCapacity(name, m);
        return m;
    }

    /// Renders the failure of the last call that returned `err` as starlark-rust renders an error: `error: <message>`, then the file,
    /// line and column, the source line and carets under the span, when the failure has a location.
    pub fn render(s: *Session, w: *Writer, err: Error) (Writer.Error || Allocator.Error)!void {
        // Not counted against the budget: the error of an evaluation the budget stopped is still shown.
        var scratch = std.heap.ArenaAllocator.init(s.backing);
        defer scratch.deinit();
        const a = scratch.allocator();
        switch (err) {
            error.Starlark => {
                const f = s.ev.failure;
                if (f.span) |span| if (f.module) |m| {
                    try syntax.diagnostic.render(a, w, m.path, m.src, span.begin, span.end, f.message);
                    return w.writeByte('\n');
                };
                try w.print("error: {s}\n", .{f.message});
            },
            error.StepLimit => try w.print("error: evaluation stopped: the step limit ({d}) was exceeded\n", .{s.options.limits.max_steps.?}),
            error.MemoryLimit => try w.print("error: evaluation stopped: the memory limit ({d} bytes) was exceeded\n", .{s.options.limits.max_bytes.?}),
            error.OutOfMemory => try w.writeAll("error: out of memory\n"),
        }
    }
};

/// Runs a `load` statement: the module, then each of its names bound here.
pub fn execLoad(ev: *Eval, l: ast.Stmt.Load) Error!void {
    const m = try ev.session.load(l.module.text);
    for (l.args) |arg| {
        const v = m.exported(arg.their.text) orelse {
            const names = try m.exportedNames(ev.arena);
            if (try resolve.didYouMean(ev.arena, arg.their.text, names)) |better| {
                return ev.fail("load: name {} not found in module {} (did you mean {}?)", &.{ .{ .s = arg.their.text }, .{ .s = l.module.text }, .{ .s = better } });
            }
            return ev.fail("load: name {} not found in module {}", &.{ .{ .s = arg.their.text }, .{ .s = l.module.text } });
        };
        ev.setName(arg.local.span.begin, v);
        switch (ev.module.resolution.binding(arg.local.span.begin)) {
            .global => |g| ev.module.loaded[g] = true,
            else => {},
        }
    }
}
