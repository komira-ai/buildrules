//! Modules and the session that evaluates them.
//!
//! A `Session` evaluates a file (`run`): it parses it, resolves its names (resolve.zig), runs its top level and then freezes it: every
//! value its globals hold can no longer change, so a module another one loads is the same to every loader. A module's values live in an
//! arena of its own; all of them, and the session's limits, are the session's.
//!
//! `load` (../README.md, "Modules and load"), as starlark-rust and Buck2 have it:
//!
//! - the module string is resolved against the loading file (loader.zig, `resolveSpec`), and the host's `Loader` reads the file: the
//!   session reads nothing else;
//! - each file is evaluated once per session, as a `.bzl` file (its dialect and injected globals are the `bzl` row of the host's
//!   `Kinds`, unless the loader gives the file names of its own), and frozen; every later load of it, and a `run` of its place, gets
//!   the same module; a module whose evaluation failed is not kept, so a later load evaluates it again;
//! - a load nested deeper than the limit on nested calls (`Limits.max_depth`) is refused, so a long chain of loads cannot exhaust the
//!   machine's stack;
//! - a load of a file whose evaluation has not ended (a cycle) is refused, with the cycle written in the order of the loads;
//! - a name starting with `_` is refused (`Cannot import private symbol`); a name the module binds only by `load` is not exported unless
//!   the dialect re-exports loads (`Module symbol ... is not exported`); a name the module does not define is not found, with the
//!   closest name it exports;
//! - a name may be loaded twice, or loaded and assigned: the later binding wins, as upstream lets it;
//! - each `load` that names a module the session has or reads is written down as an edge (`Session.loads`): the module that holds the
//!   statement and the module it names, in the order the statements ran, a module that was loaded before included. A load that fails
//!   before it has a module (the spec is refused, the file is not found, the load is too deep, or it is a cycle) or whose module's
//!   evaluation fails leaves no edge, and no edge of the nested loads that module made.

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
const loader_ = @import("loader.zig");
const call_ = @import("call.zig");
const Eval = interp.Eval;
const Error = interp.Error;

pub const Module = struct {
    /// The file's name in errors: the host's for the file `run` evaluates, its path (`cell//path`) for a module `load` read.
    path: []const u8,
    /// Where the file is in the host's tree: the place its loads are resolved from.
    at: loader_.Path,
    src: []const u8,
    dialect: Dialect,
    predeclared: resolve.Predeclared,
    resolution: resolve.Resolution = undefined,
    /// The globals, by slot (`resolution.globals`); null until assigned.
    slots: []?Value = &.{},
    /// Everything the module's evaluation makes (its tree, its names, its values), freed when the session ends.
    arena: std.heap.ArenaAllocator,
    /// The arena, counted against the session's budget: what the evaluation allocates from.
    counting: heap.Counting = undefined,
    frozen: bool = false,
    /// The names a builtin of the host set during the evaluation (`setSymbol`: Buck2's `load_symbols`), in the order they were set: each
    /// exported, unless a global of the module has the name (a load refuses a name starting with `_` before it looks).
    extra: std.ArrayList(value.Named) = .empty,

    /// What `load` finds under a name.
    pub const Symbol = union(enum) {
        /// The value the module exports under the name.
        exported: Value,
        /// The module has the name, but does not export it: it starts with `_`, or the module only loaded it.
        private,
        /// The module does not define the name, or never assigned it.
        missing,
    };

    /// What the module has under `name`.
    pub fn symbol(m: *const Module, name: []const u8) Symbol {
        for (m.resolution.globals, m.slots, m.resolution.load_only) |n, slot, load_only| {
            if (!std.mem.eql(u8, n, name)) continue;
            const v = slot orelse return .missing;
            if (name[0] == '_' or (load_only and !m.dialect.enable_load_reexport)) return .private;
            return .{ .exported = v };
        }
        var i = m.extra.items.len;
        while (i > 0) {
            i -= 1;
            const x = m.extra.items[i];
            if (std.mem.eql(u8, x.name, name)) return .{ .exported = x.value };
        }
        return .missing;
    }

    /// Sets the symbol `name` of the module to `v` while it is evaluated, as Buck2's `load_symbols` sets a module variable: a later set of
    /// the name wins, and a module that loads this one finds it as it finds a global. The module must not be frozen.
    pub fn setSymbol(m: *Module, name: []const u8, v: Value) Allocator.Error!void {
        const arena = m.counting.allocator();
        try m.extra.append(arena, .{ .name = try arena.dupe(u8, name), .value = v });
    }

    /// The names the module exports, in the order of their slots, then those set by `setSymbol`.
    fn exportedNames(m: *const Module, arena: Allocator) Allocator.Error![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        for (m.resolution.globals) |n| if (m.symbol(n) == .exported) try out.append(arena, n);
        for (m.extra.items) |x| if (m.symbol(x.name) == .exported) try out.append(arena, x.name);
        return out.items;
    }
};

/// A file to evaluate: its name (for errors), its text, its type and where it is in the host's tree (null: at the top of the tree, under
/// its name), and the names it predeclares when they are not those of its type (null: its type's).
pub const Source = struct {
    path: []const u8,
    text: []const u8,
    file_type: loader_.FileType = .bzl,
    at: ?loader_.Path = null,
    predeclared: ?resolve.Predeclared = null,
};

pub const Options = struct {
    /// The dialect and the injected globals of each type of file.
    kinds: loader_.Kinds,
    limits: interp.Limits = .{},
    /// The host's files; null: a `load` fails.
    loader: ?loader_.Loader = null,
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
    /// The modules of the session by where they are (`cell//path`, as `loader.Path` writes it); null while the module's evaluation runs.
    modules: std.StringHashMapUnmanaged(?*Module) = .empty,
    /// The places of the modules whose evaluation runs: the file `run` evaluates first, then each module the one before it loads.
    stack: std.ArrayList([]const u8) = .empty,
    /// The `load` statements that ran, in the order they ran (the module comment), allocated from the session's own arena.
    loads: std.ArrayList(Load) = .empty,
    ev: Eval = undefined,

    /// One `load` statement: the place (`cell//path`, as `modules` has it) of the module that holds it, and of the module it names.
    pub const Load = struct { from: []const u8, to: []const u8 };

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

    /// Evaluates `source` as a module of its own and freezes it; a later `load` of its place gets it. An allocation the budget refused
    /// anywhere is `error.MemoryLimit`.
    pub fn run(s: *Session, source: Source) Error!*Module {
        return s.enter(source) catch |e| return if (e == error.OutOfMemory) s.ev.oom() else e;
    }

    /// The session's evaluation, readied for a host that makes values and calls functions once the session's evaluations have ended
    /// (Buck2 calling a transition's `impl` with the values it makes): `m` is the module the host acts from (its dialect, and the place
    /// of an error that has no other). The values made through it live in the session's own arena until `deinit`, counted against its
    /// budget; an allocation the budget refused is `Eval.oom()`'s error.
    pub fn host(s: *Session, m: *Module) Error!*interp.Eval {
        const ev = &s.ev;
        const own = s.own.allocator();
        const top = own.create(interp.Frame) catch return ev.oom();
        top.* = .{ .slots = &.{}, .parent = null, .persistent = true };
        ev.arena = own;
        ev.module = m;
        ev.frame = top;
        return ev;
    }

    /// Calls `callee` (a value of the module `m`, evaluated and frozen, or of a module it loaded) with `args`, as the host calls a function
    /// a file defined after the file ran (Buck2 calls a rule's implementation so): the values the call makes are allocated from `arena`,
    /// counted against the session's budget. An allocation the budget refused is `error.MemoryLimit`.
    pub fn call(s: *Session, m: *Module, arena: Allocator, callee: Value, args: value.Args) Error!Value {
        var counting: heap.Counting = .{ .backing = arena, .budget = &s.budget };
        const ev = &s.ev;
        const saved = .{ ev.arena, ev.module, ev.frame };
        defer ev.arena, ev.module, ev.frame = saved;
        // The frame of the call's own code: the callee's call makes its own, so nothing reads or keeps this one.
        var no_slots: [0]?Value = .{};
        var top: interp.Frame = .{ .slots = &no_slots, .parent = null, .persistent = false };
        ev.arena = counting.allocator();
        ev.module = m;
        ev.frame = &top;
        return call_.callValue(ev, callee, args) catch |e| return if (e == error.OutOfMemory) ev.oom() else e;
    }

    /// Writes what `print` printed.
    pub fn print(s: *Session, text: []const u8) Error!void {
        if (s.options.out) |w| w.writeAll(text) catch return s.ev.fail("print: cannot write the output", &.{});
    }

    /// Evaluates `source`, registered under its place while it runs (so that a load of it is a cycle) and after (so that a load of it
    /// gets it). A module whose evaluation fails is not kept.
    fn enter(s: *Session, source: Source) Error!*Module {
        const own = s.own.allocator();
        const at = source.at orelse loader_.Path{ .path = source.path };
        const key = try std.fmt.allocPrint(own, "{f}", .{at});
        if (s.modules.get(key)) |held| if (held) |m| return m;
        try s.stack.ensureUnusedCapacity(own, 1);
        try s.modules.put(own, key, null);
        errdefer _ = s.modules.remove(key);
        s.stack.appendAssumeCapacity(key);
        defer _ = s.stack.pop();
        const m = try s.evaluate(source, at);
        s.modules.getPtr(key).?.* = m;
        return m;
    }

    fn evaluate(s: *Session, source: Source, at: loader_.Path) Error!*Module {
        try s.all.ensureUnusedCapacity(s.own.allocator(), 1);
        const m = try s.own.allocator().create(Module);
        const kind = s.options.kinds.of(source.file_type);
        m.* = .{
            .path = source.path,
            .at = at,
            .src = source.text,
            .dialect = kind.dialect,
            .predeclared = source.predeclared orelse kind.predeclared,
            .arena = .init(s.backing),
        };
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
        m.resolution = switch (try resolve.resolve(arena, &tree, m.predeclared)) {
            .resolved => |r| r,
            .failure => |f| return s.syntaxFailure(m, f),
        };
        m.slots = try arena.alloc(?Value, m.resolution.globals.len);
        @memset(m.slots, null);
        const top = try arena.create(interp.Frame);
        top.* = .{ .slots = try arena.alloc(?Value, m.resolution.top.slots), .parent = null, .persistent = true };
        @memset(top.slots, null);
        ev.frame = top;
        _ = try ev.exec(&tree);
        // The module is frozen: its globals and everything they hold.
        for (m.slots) |v| if (v) |x| value.freeze(x);
        for (m.extra.items) |x| value.freeze(x.value);
        top.freeze();
        m.frozen = true;
        return m;
    }

    fn syntaxFailure(s: *Session, m: *Module, f: ast.Failure) Error {
        s.ev.failure = .{ .message = f.message, .span = .{ .begin = f.begin, .end = f.end }, .module = m };
        return error.Starlark;
    }

    /// The module the module string `spec` of a `load` names, evaluated once.
    fn load(s: *Session, spec: []const u8) Error!*Module {
        const ev = &s.ev;
        const own = s.own.allocator();
        const loader = s.options.loader orelse return ev.fail("cannot load {}: this evaluation loads no modules", &.{.{ .s = spec }});
        const at = switch (try loader_.resolveSpec(own, spec, ev.module.at)) {
            .path => |p| p,
            .refused => |message| return ev.fail("{}", &.{.{ .s = message }}),
        };
        const key = try std.fmt.allocPrint(own, "{f}", .{at});
        if (s.modules.get(key)) |found| {
            const m = found orelse return s.cycle(key);
            try s.record(key);
            return m;
        }
        if (s.stack.items.len > s.options.limits.max_depth) return ev.fail("load: more than {} nested loads", &.{.{ .u = s.options.limits.max_depth }});
        const file = try loader.read(loader.ctx, own, at) orelse return ev.fail("cannot load {}: file {} not found", &.{ .{ .s = spec }, .{ .s = key } });
        // The host's place of the file, when it names it otherwise: the module of that place, if the session has it.
        const place = file.at orelse at;
        const place_key = if (file.at == null) key else try std.fmt.allocPrint(own, "{f}", .{place});
        if (file.at != null) if (s.modules.get(place_key)) |found| {
            const m = found orelse return s.cycle(place_key);
            try s.record(place_key);
            return m;
        };
        // The edge is written before the module runs, so that it comes before the edges of the loads the module makes; a module that
        // fails to evaluate takes it, and those, back.
        const kept = s.loads.items.len;
        try s.record(place_key);
        errdefer s.loads.shrinkRetainingCapacity(kept);
        return s.enter(.{ .path = place_key, .text = file.text, .file_type = .bzl, .at = place, .predeclared = file.predeclared });
    }

    /// Writes down a load of the module at `to` by the module whose evaluation runs.
    fn record(s: *Session, to: []const u8) Allocator.Error!void {
        try s.loads.append(s.own.allocator(), .{ .from = s.stack.items[s.stack.items.len - 1], .to = to });
    }

    /// The error of a load of `key` while its evaluation runs: the modules from `key` to the one that loads it, in the order each loads
    /// the next, and `key` again.
    fn cycle(s: *Session, key: []const u8) Error {
        const ev = &s.ev;
        var i: usize = 0;
        while (!std.mem.eql(u8, s.stack.items[i], key)) i += 1;
        var out: Writer.Allocating = .init(ev.arena);
        writeCycle(&out.writer, s.stack.items[i..], key) catch return ev.oom();
        return ev.fail("{}", &.{.{ .s = out.written() }});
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

fn writeCycle(w: *Writer, modules: []const []const u8, again: []const u8) Writer.Error!void {
    try w.writeAll("load cycle: ");
    for (modules) |k| try w.print("{s} -> ", .{k});
    try w.writeAll(again);
}

/// Runs a `load` statement: the module, then each of its names bound here, in order. The error of a name is located at the name.
pub fn execLoad(ev: *Eval, l: ast.Stmt.Load) Error!void {
    const m = try ev.session.load(l.module.text);
    for (l.args) |arg| {
        const v = symbolOf(ev, m, l.module.text, arg.their.text) catch |e| {
            if (e == error.Starlark) {
                ev.failure.span = .{ .begin = arg.local.span.begin, .end = arg.their.span.end };
                ev.failure.module = ev.module;
            }
            return e;
        };
        ev.setName(arg.local.span.begin, v);
    }
}

/// The value `m` exports as `name`, as upstream's `load_symbol` finds it: a private name refused before it is looked for.
fn symbolOf(ev: *Eval, m: *const Module, spec: []const u8, name: []const u8) Error!Value {
    if (name.len != 0 and name[0] == '_') return ev.fail("Cannot import private symbol `{}`", &.{.{ .s = name }});
    return switch (m.symbol(name)) {
        .exported => |v| v,
        .private => ev.fail("Module symbol `{}` is not exported", &.{.{ .s = name }}),
        .missing => {
            const names = try m.exportedNames(ev.arena);
            if (try resolve.didYouMean(ev.arena, name, names)) |better| {
                return ev.fail("load: name {} not found in module {} (did you mean {}?)", &.{ .{ .s = name }, .{ .s = spec }, .{ .s = better } });
            }
            return ev.fail("load: name {} not found in module {}", &.{ .{ .s = name }, .{ .s = spec } });
        },
    };
}
