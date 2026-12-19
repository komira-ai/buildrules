//! The evaluator: the values of the query language, the sets of targets and files, the target and file literals, the operators, the
//! check of the function names and argument counts that runs before evaluation, and the error chain a failure builds, each as Buck2's
//! (app/buck2_query/src/query/syntax/simple/eval at the commit query.zig names). functions.zig holds the functions.
//!
//! Values. An expression evaluates to None, a string, an integer, a set of targets or a set of files. A string stays a string until a
//! function, an operator or the result needs a set: then it is a target literal (a target pattern, read as `buck2 uquery` reads one
//! relative to the working directory: `foo:bar`, `foo/...`, `//foo:bar`, `cell//foo:`) or, where a file is wanted, a file literal (a
//! path relative to the working directory, an absolute path in the project, or `cell//path`). `set(a b)` is the targets of its words,
//! `fileset(a b)` the files of its words.
//!
//! Sets keep the order their members were added in; `a + b` is `a` then the members of `b` it lacks, `a ^ b` and `a - b` keep `a`'s
//! order. The operators of a sequence apply from the left, one precedence for all (`a + b - c` is `(a + b) - c`).
//!
//! Errors. A failure's chain is Buck2's: an error the query language raises (a wrong argument, an unknown function, operands of no set
//! operation) reads `<message>:` and the two lines that point at the expression; an error of a literal, a regular expression or the
//! graph reads `Error evaluating expression:`, the two lines, then its own messages; and each expression around the failing one adds an
//! `Error evaluating expression:` with its two lines in front. Inside the expression a traversal function evaluates for each target
//! (the third argument of `deps`), the spans are dropped and the chain gains `Error traversing children of <target>`.

const std = @import("std");
const labels = @import("labels");
const graph = @import("graph.zig");
const syntax = @import("query_syntax").syntax;
const functions = @import("functions.zig");
const Allocator = std.mem.Allocator;
const Id = graph.Id;
const CellPath = labels.CellPath;
const Node = graph.Node;
const Expr = syntax.Expr;
const Failure = graph.Failure;
const Error = graph.Error;

/// Targets in the order they were added, each once.
pub const TargetSet = struct {
    map: std.StringArrayHashMapUnmanaged(*const Node) = .empty,

    pub fn add(self: *TargetSet, a: Allocator, n: *const Node) Allocator.Error!void {
        const key = try n.id().text(a);
        const slot = try self.map.getOrPut(a, key);
        if (!slot.found_existing) slot.value_ptr.* = n;
    }

    pub fn addAll(self: *TargetSet, a: Allocator, other: TargetSet) Allocator.Error!void {
        for (other.nodes()) |n| try self.add(a, n);
    }

    pub fn nodes(self: TargetSet) []const *const Node {
        return self.map.values();
    }
};

/// Files in the order they were added, each once.
pub const FileSet = struct {
    map: std.StringArrayHashMapUnmanaged(CellPath) = .empty,

    pub fn add(self: *FileSet, a: Allocator, p: CellPath) Allocator.Error!void {
        const slot = try self.map.getOrPut(a, try p.text(a));
        if (!slot.found_existing) slot.value_ptr.* = p;
    }

    pub fn paths(self: FileSet) []const CellPath {
        return self.map.values();
    }
};

pub const Value = union(enum) {
    none,
    string: []const u8,
    integer: u64,
    targets: TargetSet,
    files: FileSet,

    /// The name Buck2 gives the variant in its messages.
    pub fn variant(self: Value) []const u8 {
        return switch (self) {
            .none => "None",
            .string => "String",
            .integer => "Integer",
            .targets => "TargetSet",
            .files => "FileSet",
        };
    }
};

/// The query environment a query is evaluated in, which decides what a few functions answer: `uquery` over a graph of targets, `cquery`
/// over a configured graph (Buck2's `CqueryEnvironment`), `analysis` over the graph of the dependencies a target's query attribute
/// reads (Buck2's `ConfiguredGraphQueryEnvironment`, app/buck2_query_impls/src/analysis/environment.rs).
pub const Environment = enum { uquery, cquery, analysis };

/// Where the failure being raised stands in its chain: just raised by the query language (`query`) or by a literal, a regular
/// expression or the graph (`env`), or already placed at an expression (`spanned`).
const State = enum { query, env, spanned };

pub const Evaluator = struct {
    a: Allocator,
    query: []const u8,
    view: graph.GraphView,
    resolver: *const labels.Resolver,
    /// The cell and package of the working directory, what a relative target literal is read in.
    ctx: labels.cells.Context,
    /// The working directory, relative to the root of the project; a relative file literal is a path below it.
    working_dir: []const u8,
    /// The absolute path of the root of the project, which an absolute file literal is relative to.
    project_root: []const u8,
    failure: *Failure,
    environment: Environment = .uquery,
    state: State = .query,
    /// The target the expression of a traversal is evaluated for; null outside one, where the functions that read it refuse.
    filter_node: ?*const Node = null,
    /// The nodes read from the view, by the text of their `Id`.
    nodes: std.StringHashMapUnmanaged(*const Node) = .empty,

    /// Fails with a message of the query language (`QueryError`).
    pub fn fail(e: *Evaluator, class: graph.Class, parts: []const []const u8) Error {
        e.state = .query;
        return graph.fail(e.a, e.failure, class, parts);
    }

    /// Fails with the chain `chain` of a literal, a regular expression or the graph.
    pub fn failEnv(e: *Evaluator, class: graph.Class, chain: []const []const u8) Error {
        const copy = e.a.dupe([]const u8, chain) catch return error.OutOfMemory;
        e.failure.* = .{ .class = class, .chain = copy };
        e.state = .env;
        return error.QueryFailed;
    }

    /// Notes that a `GraphView` call failed with `err`: its failure is an error of the graph.
    pub fn viewFailed(e: *Evaluator, err: Error) Error {
        if (err == error.QueryFailed) e.state = .env;
        return err;
    }

    /// Puts `message` in front of the chain: the context of an error of the graph, a literal or a traversal.
    pub fn prepend(e: *Evaluator, err: Error, message: []const u8) Error {
        if (err != error.QueryFailed) return err;
        e.failure.chain = std.mem.concat(e.a, []const u8, &.{ &.{message}, e.failure.chain }) catch return error.OutOfMemory;
        e.state = .env;
        return err;
    }

    /// Places the failure being raised at the expression of `span` (see the file comment); inside the expression of a traversal, where
    /// Buck2 drops the spans, it does nothing.
    pub fn wrap(e: *Evaluator, span: graph.Span) Allocator.Error!void {
        if (e.filter_node != null) return;
        const ctx = try syntax.context(e.a, e.query, span);
        const chain = e.failure.chain;
        switch (e.state) {
            .query => {
                const out = try e.a.dupe([]const u8, chain);
                out[0] = try std.mem.concat(e.a, u8, &.{ chain[0], ":", ctx });
                e.failure.chain = out;
            },
            .env, .spanned => {
                const out = try e.a.alloc([]const u8, chain.len + 1);
                out[0] = try std.mem.concat(e.a, u8, &.{ "Error evaluating expression:", ctx });
                @memcpy(out[1..], chain);
                e.failure.chain = out;
            },
        }
        if (e.failure.span == null) e.failure.span = span;
        e.state = .spanned;
    }

    /// Fails with a query error placed at `span`.
    pub fn failAt(e: *Evaluator, span: graph.Span, class: graph.Class, parts: []const []const u8) Error {
        const err = e.fail(class, parts);
        try e.wrap(span);
        return err;
    }

    /// The node of `id`, read from the view once.
    pub fn node(e: *Evaluator, id: Id) Error!*const Node {
        const key = try id.text(e.a);
        if (e.nodes.get(key)) |n| return n;
        const n = e.view.node(e.a, id, e.failure) catch |err| return e.viewFailed(err);
        try e.nodes.put(e.a, key, n);
        return n;
    }

    pub fn eval(e: *Evaluator, x: *const Expr) Error!Value {
        return e.evalKind(x) catch |err| {
            if (err == error.QueryFailed) try e.wrap(x.span);
            return err;
        };
    }

    fn evalKind(e: *Evaluator, x: *const Expr) Error!Value {
        return switch (x.kind) {
            .none => .none,
            .string => |s| .{ .string = s },
            .integer => |n| .{ .integer = n },
            .set => |words| .{ .targets = try e.targetWords(words) },
            .fileset => |words| .{ .files = try e.fileWords(words) },
            .function => |f| functions.call(e, x, f),
            .ops => |o| e.ops(o),
        };
    }

    fn targetWords(e: *Evaluator, words: []const syntax.Word) Error!TargetSet {
        var set: TargetSet = .{};
        for (words) |w| try e.targetLiteral(&set, w.text);
        return set;
    }

    fn fileWords(e: *Evaluator, words: []const syntax.Word) Error!FileSet {
        var set: FileSet = .{};
        for (words) |w| try set.add(e.a, try e.fileLiteral(w.text));
        return set;
    }

    /// Adds the targets of the target literal `text` to `set`.
    pub fn targetLiteral(e: *Evaluator, set: *TargetSet, text: []const u8) Error!void {
        var lf: labels.Failure = .{};
        const p = e.resolver.pattern(e.a, text, .relative_strict, e.ctx, &lf) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => {
                const head = try std.mem.concat(e.a, u8, &.{ "Error parsing target pattern `", text, "`" });
                return e.failEnv(.literal, &.{ head, lf.message });
            },
        };
        if (p == .target and p.target.sub.len > 0)
            return e.failEnv(.literal, &.{try std.mem.concat(e.a, u8, &.{ "Expected a target pattern without providers, got: `", text, "`" })});
        const found = e.view.byPattern(e.a, p, e.failure) catch |err| return e.viewFailed(err);
        for (found) |l| try set.add(e.a, try e.node(l));
    }

    /// The file of the file literal `text`: `alias//path`, an absolute path in the project, or a path relative to the working directory.
    ///
    /// An analysis query has no files: Buck2's `eval_file_literal` of its environment refuses every literal.
    pub fn fileLiteral(e: *Evaluator, text: []const u8) Error!CellPath {
        if (e.environment == .analysis)
            return e.failEnv(.literal, &.{try std.mem.concat(e.a, u8, &.{ "file literals aren't supported in query attributes (got `", text, "`)" })});
        var lf: labels.Failure = .{};
        if (std.mem.indexOf(u8, text, "//")) |i| {
            const cell = e.resolver.cellOf(e.a, text[0..i], e.ctx, text, &lf) catch |err| return e.literalFailed(err, lf);
            return .{ .cell = cell, .path = text[i + 2 ..] };
        }
        const path = if (std.mem.startsWith(u8, text, "/"))
            labels.cells.relativize(e.a, e.project_root, text, &lf) catch |err| return e.literalFailed(err, lf)
        else
            try normalize(e.a, e.working_dir, text) orelse
                return e.failEnv(.literal, &.{try std.mem.concat(e.a, u8, &.{ "The path `", text, "` is outside the project root" })});
        return e.resolver.locate(path);
    }

    fn literalFailed(e: *Evaluator, err: labels.Error, lf: labels.Failure) Error {
        return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.InvalidLabel => e.failEnv(.literal, &.{lf.message}),
        };
    }

    /// The value `v` of the expression `x` as targets: a set of targets, or a string read as a target literal. `expected` is the
    /// type Buck2's message names.
    pub fn toTargets(e: *Evaluator, x: *const Expr, v: Value, expected: []const u8) Error!TargetSet {
        switch (v) {
            .targets => |t| return t,
            .string => |s| {
                var set: TargetSet = .{};
                e.targetLiteral(&set, s) catch |err| {
                    if (err == error.QueryFailed) try e.wrap(x.span);
                    return err;
                };
                return set;
            },
            else => return e.invalidType(x, expected, v),
        }
    }

    /// The value `v` of the expression `x` as files: a set of files, or a string read as a file literal.
    pub fn toFiles(e: *Evaluator, x: *const Expr, v: Value) Error!FileSet {
        switch (v) {
            .files => |f| return f,
            .string => |s| {
                var set: FileSet = .{};
                const p = e.fileLiteral(s) catch |err| {
                    if (err == error.QueryFailed) try e.wrap(x.span);
                    return err;
                };
                try set.add(e.a, p);
                return set;
            },
            // Buck2 names a set of targets here too.
            else => return e.invalidType(x, "target_set", v),
        }
    }

    pub fn invalidType(e: *Evaluator, x: *const Expr, expected: []const u8, v: Value) Error {
        return e.failAt(x.span, .type, &.{ "expected value of type `", expected, "`, got `", v.variant(), "`" });
    }

    fn ops(e: *Evaluator, o: Expr.Ops) Error!Value {
        var left = try e.eval(o.first);
        for (o.rest) |*operand| {
            const right = try e.eval(&operand.expr);
            left = e.apply(operand.op, left, right) catch |err| {
                if (err == error.QueryFailed) try e.wrap(operand.expr.span);
                return err;
            };
        }
        return left;
    }

    /// `left op right`: two sets of one kind, or a set and a string read as a literal of its kind; two strings are target literals.
    fn apply(e: *Evaluator, op: syntax.BinaryOp, left: Value, right: Value) Error!Value {
        const sets = (left == .targets or left == .files or left == .string) and (right == .targets or right == .files or right == .string);
        if (!sets or (left == .targets and right == .files) or (left == .files and right == .targets))
            return e.fail(.type, &.{ "Set operation requires either two set types, or one set and one string, got `", left.variant(), "` and `", right.variant(), "`" });
        if (left == .files or right == .files)
            return .{ .files = try combineFiles(e.a, op, try e.literalFiles(left), try e.literalFiles(right)) };
        return .{ .targets = try combineTargets(e.a, op, try e.literalTargets(left), try e.literalTargets(right)) };
    }

    fn literalTargets(e: *Evaluator, v: Value) Error!TargetSet {
        if (v == .targets) return v.targets;
        var set: TargetSet = .{};
        try e.targetLiteral(&set, v.string);
        return set;
    }

    fn literalFiles(e: *Evaluator, v: Value) Error!FileSet {
        if (v == .files) return v.files;
        var set: FileSet = .{};
        try set.add(e.a, try e.fileLiteral(v.string));
        return set;
    }

    /// Buck2's check before evaluation, in the order of the text: every function is known, and none has more arguments than it takes.
    pub fn check(e: *Evaluator, x: *const Expr) Error!void {
        switch (x.kind) {
            .function => |f| {
                const def = functions.find(f.name) orelse return e.failAt(x.span, .unknown_function, &.{ "unknown function `", f.name, "`" });
                if (f.args.len > def.args.len) {
                    const max = try std.fmt.allocPrint(e.a, "{d}", .{def.args.len});
                    const got = try std.fmt.allocPrint(e.a, "{d}", .{f.args.len});
                    return e.failAt(x.span, .arguments, &.{ "too many args. function `", f.name, "` accepts maximum ", max, " args, got ", got });
                }
                for (f.args) |*arg| try e.check(arg);
            },
            .ops => |o| {
                try e.check(o.first);
                for (o.rest) |*operand| try e.check(&operand.expr);
            },
            else => {},
        }
    }
};

fn combineTargets(a: Allocator, op: syntax.BinaryOp, l: TargetSet, r: TargetSet) Allocator.Error!TargetSet {
    var out: TargetSet = .{};
    switch (op) {
        .@"union" => {
            try out.addAll(a, l);
            try out.addAll(a, r);
        },
        .intersect, .except => for (l.map.keys(), l.nodes()) |k, n| {
            if (r.map.contains(k) == (op == .intersect)) try out.add(a, n);
        },
    }
    return out;
}

fn combineFiles(a: Allocator, op: syntax.BinaryOp, l: FileSet, r: FileSet) Allocator.Error!FileSet {
    var out: FileSet = .{};
    switch (op) {
        .@"union" => {
            for (l.paths()) |p| try out.add(a, p);
            for (r.paths()) |p| try out.add(a, p);
        },
        .intersect, .except => for (l.map.keys(), l.paths()) |k, p| {
            if (r.map.contains(k) == (op == .intersect)) try out.add(a, p);
        },
    }
    return out;
}

/// `path` below `dir` (both relative to the root of the project), its `.` parts dropped and each `..` part taking the part before it
/// away; null when a `..` would leave the root.
pub fn normalize(a: Allocator, dir: []const u8, path: []const u8) Allocator.Error!?[]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    for ([_][]const u8{ dir, path }) |s| {
        var it = std.mem.splitScalar(u8, s, '/');
        while (it.next()) |p| {
            if (p.len == 0 or std.mem.eql(u8, p, ".")) continue;
            if (std.mem.eql(u8, p, "..")) {
                if (parts.pop() == null) return null;
                continue;
            }
            try parts.append(a, p);
        }
    }
    return try std.mem.join(a, "/", parts.items);
}
