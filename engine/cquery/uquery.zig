//! `uquery QUERY [ARG...] [--json] [--dot] [--dot-compact] [--output-format FORMAT] [-a REGEX]... [-A] [-B]` over a tree: a query of
//! Buck2's uquery language evaluated over the unconfigured graph of the tree's build files, as `buck2 uquery` evaluates one
//! (app/buck2_cmd_query_server/src/uquery.rs and query/printer.rs at the commit engine/query/query.zig names). No daemon and no network:
//! RULES.toml and the build files are read from the tree.
//!
//! The graph is read one of two ways (`Over`), and both answer the same:
//!
//! - `memory`: `TreeGraph` (tree_graph.zig), each package evaluated when the query first reads it;
//! - `stored`: the packages the query read in memory, written as the build graph tables of an object store held in memory (engine/query's
//!   write_graph.zig, through graphstore's producer), and the query evaluated again over engine/query's `Stored` view of that store, as
//!   `buildrules uquery` evaluates one over a graph store. A package that failed to evaluate has no rows a producer could write: a run
//!   where one did answers what the memory run answered. A query that failed over the tree keeps the memory run's answer too: the stored
//!   graph has no tree to find a directory missing in. Every query that answered over the tree is answered again over the stored graph.
//!
//! The flags, as Buck2's: `--json`; `--dot`, `--dot-compact`, `--output-format` (`json`, `dot`, `dot_compact`; any other value, Buck2's
//! `starlark` and `html` among them, is refused as a usage error); `-a`/`--output-attribute REGEX` (repeatable; with any, the output is JSON), `-A`/`--output-all-attributes`,
//! `-B`/`--output-basic-attributes`. A flag that takes a value takes it as the next argument or after `=`.
//!
//! The arguments after the query (Buck2's multi-query):
//!
//! - `%Ss` in the query is replaced by `set(ARG ...)`, one query;
//! - else `%s` makes one query of each ARG, the query with each `%s` replaced by it. Their results are merged, each target or file once
//!   in the order met, unless one is targets and another files (``can only merge results of one kind``); with `--json` and no attribute,
//!   the output is a JSON object from each ARG to its result, or to `{"$error": MESSAGE}` for one that failed (the run then exits 1 after
//!   printing it); with attributes, the merged targets' attributes;
//! - arguments with no `%s` and no `%Ss` in the query are refused; with no argument the query is one, as written.
//!
//! A failed query is its error chain, one message to a line, on the error stream. Exit codes: 0 printed; 1 refused (the reason on the
//! error stream); 2 usage.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const config = @import("config");
const query = @import("query");
const command = @import("command.zig");
const tree_graph = @import("tree_graph.zig");
const graph = query.graph;
const output = query.output;

pub const Io = config.cquery.Io;
pub const exit_ok = config.cquery.exit_ok;
pub const exit_fail = config.cquery.exit_fail;
pub const exit_usage = config.cquery.exit_usage;

/// How the graph is read (the file comment).
pub const Over = enum { memory, stored };

pub const usage_text =
    \\usage: uquery QUERY [ARG...] [--json] [--dot] [--dot-compact] [--output-format FORMAT] [-a REGEX]... [-A] [-B]
    \\
;

/// The space of the object store the stored graph is written to.
const space = "main";

pub const RunError = error{ OutOfMemory, WriteFailed };

/// Runs `uquery` with `argv`, the arguments after `uquery`, over the graph read as `over` says.
pub fn run(io: Io, argv: []const []const u8, over: Over) u8 {
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    return runIn(arena.allocator(), io, argv, over) catch |e| {
        say(io, &.{ "cannot evaluate the query: ", @errorName(e) });
        return exit_fail;
    };
}

fn say(io: Io, parts: []const []const u8) void {
    for (parts) |p| io.err.writeAll(p) catch return;
    io.err.writeAll("\n") catch return;
}

fn usage(io: Io, parts: []const []const u8) u8 {
    say(io, parts);
    io.err.writeAll(usage_text) catch {};
    return exit_usage;
}

const Args = struct {
    positional: []const []const u8,
    format: output.Format = .lines,
    attributes: []const []const u8 = &.{},
};

const value_flags = [_][]const u8{ "--output-format", "-a", "--output-attribute" };

/// The flag of `value_flags` that `arg` is, alone or as `flag=value`; null for another argument.
fn valueFlag(arg: []const u8) ?[]const u8 {
    for (value_flags) |f| {
        if (std.mem.eql(u8, arg, f) or (std.mem.startsWith(u8, arg, f) and arg.len > f.len and arg[f.len] == '=')) return f;
    }
    return null;
}

/// The arguments, or the usage error's text.
fn parseArgs(a: Allocator, argv: []const []const u8) Allocator.Error!union(enum) { args: Args, usage: []const u8 } {
    var positional: std.ArrayList([]const u8) = .empty;
    var attributes: std.ArrayList([]const u8) = .empty;
    var args: Args = .{ .positional = &.{} };
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.eql(u8, arg, "--json")) {
            args.format = .json;
        } else if (std.mem.eql(u8, arg, "--dot")) {
            args.format = .dot;
        } else if (std.mem.eql(u8, arg, "--dot-compact")) {
            args.format = .dot_compact;
        } else if (std.mem.eql(u8, arg, "-A") or std.mem.eql(u8, arg, "--output-all-attributes")) {
            try attributes.append(a, output.all_attributes);
        } else if (std.mem.eql(u8, arg, "-B") or std.mem.eql(u8, arg, "--output-basic-attributes")) {
            try attributes.append(a, output.basic_attributes);
        } else if (valueFlag(arg)) |f| {
            const value = if (arg.len > f.len) arg[f.len + 1 ..] else blk: {
                i += 1;
                if (i == argv.len) return .{ .usage = try std.fmt.allocPrint(a, "no value for {s}", .{arg}) };
                break :blk argv[i];
            };
            if (!std.mem.eql(u8, f, "--output-format")) {
                try attributes.append(a, value);
                continue;
            }
            const format = std.meta.stringToEnum(output.Format, value) orelse .lines;
            if (format == .lines) return .{ .usage = try std.fmt.allocPrint(a, "--output-format {s} is not supported: json, dot or dot_compact", .{value}) };
            args.format = format;
        } else if (std.mem.startsWith(u8, arg, "-")) {
            return .{ .usage = try std.fmt.allocPrint(a, "unknown flag {s}", .{arg}) };
        } else try positional.append(a, arg);
    }
    if (positional.items.len == 0) return .{ .usage = "give a query" };
    args.positional = positional.items;
    args.attributes = attributes.items;
    return .{ .args = args };
}

/// One query of the run: its text, and for a multi-query the argument it was made from.
const Query = struct { text: []const u8, arg: ?[]const u8 = null };

/// The queries `positional` (the query, then its arguments) makes, or why it makes none.
fn queriesOf(a: Allocator, positional: []const []const u8) Allocator.Error!union(enum) { queries: []const Query, refused: []const u8 } {
    const q = positional[0];
    const rest = positional[1..];
    // With no argument the query is taken as written, `%s` and all, as Buck2 takes it.
    if (rest.len > 0 and std.mem.indexOf(u8, q, "%Ss") != null) {
        const set = try std.mem.concat(a, u8, &.{ "set(", try std.mem.join(a, " ", rest), ")" });
        const out = try a.alloc(Query, 1);
        out[0] = .{ .text = try std.mem.replaceOwned(u8, a, q, "%Ss", set) };
        return .{ .queries = out };
    }
    if (rest.len > 0 and std.mem.indexOf(u8, q, "%s") != null) {
        const out = try a.alloc(Query, rest.len);
        for (rest, out) |arg, *o| o.* = .{ .text = try std.mem.replaceOwned(u8, a, q, "%s", arg), .arg = arg };
        return .{ .queries = out };
    }
    if (rest.len > 0) return .{ .refused = "query arguments were given, but the query has no `%s` or `%Ss`" };
    const out = try a.alloc(Query, 1);
    out[0] = .{ .text = q };
    return .{ .queries = out };
}

/// What one query answered: its result, or the chain of its failure.
const Outcome = union(enum) { result: query.Result, failed: []const []const u8 };

/// `run`, everything allocated from `a` (an arena the caller frees), the sessions of the packages from `io.gpa`.
pub fn runIn(a: Allocator, io: Io, argv: []const []const u8, over: Over) RunError!u8 {
    const args = switch (try parseArgs(a, argv)) {
        .args => |x| x,
        .usage => |why| return usage(io, &.{why}),
    };
    const queries = switch (try queriesOf(a, args.positional)) {
        .queries => |q| q,
        .refused => |why| return usage(io, &.{why}),
    };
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
    var g = config.Graph.init(a, .{ .gpa = io.gpa, .rules = rules, .resolver = resolver, .repository = io.tree, .natives = try command.buildFileNatives(a) });
    defer g.deinit();
    var tg = tree_graph.TreeGraph.init(a, &g, io.tree);
    var outcomes = try evaluateAll(a, tg.view(), resolver, queries);
    if (over == .stored and !tg.failed) {
        var ms: query.write_graph.MemoryStore = .{ .a = a };
        _ = query.write_graph.write(io.gpa, ms.store(), space, tg.packages.items, resolver, 1, null, null) catch |e| return stored(io, "write", e, "");
        var why: []const u8 = "";
        var view = query.Stored.open(io.gpa, a, ms.store(), space, .head, resolver, &why) catch |e| return stored(io, "open", e, why);
        defer view.deinit();
        const again = try evaluateAll(a, view.view(), resolver, queries);
        // A query that failed over the tree failed for what the tree holds (a directory that is none, a target its package lacks):
        // the stored graph has no tree, so that query's answer is the memory run's.
        for (outcomes, again) |m, *s_| {
            if (m == .failed) s_.* = m;
        }
        outcomes = again;
    }
    return print(a, io, resolver, args, queries, outcomes);
}

/// The stored graph could not be written or opened (memory ran out, or a fault of the store in memory or of the producer): named by its
/// error, and the reason the reader gave.
fn stored(io: Io, what: []const u8, e: anyerror, why: []const u8) u8 {
    say(io, &.{ "cannot ", what, " the stored graph: ", @errorName(e), if (why.len > 0) ": " else "", why });
    return exit_fail;
}

fn evaluateAll(a: Allocator, view: graph.GraphView, resolver: *const labels.Resolver, queries: []const Query) Allocator.Error![]Outcome {
    const out = try a.alloc(Outcome, queries.len);
    for (queries, out) |q, *o| {
        var failure: query.Failure = .{};
        o.* = if (query.evaluate(a, q.text, .{ .view = view, .resolver = resolver }, &failure)) |r| .{ .result = r } else |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.QueryFailed => .{ .failed = failure.chain },
        };
    }
    return out;
}

/// Writes the outcomes as the file comment says, and answers the exit code.
fn print(a: Allocator, io: Io, resolver: *const labels.Resolver, args: Args, queries: []const Query, outcomes: []const Outcome) RunError!u8 {
    const multi = queries[0].arg != null;
    if (multi and args.format == .json and args.attributes.len == 0) return printByArg(a, io, resolver, queries, outcomes);
    // There is at least one query (queriesOf): the first result, and each after it merged in.
    var result: query.Result = switch (outcomes[0]) {
        .failed => |chain| return failed(io, chain),
        .result => |r| r,
    };
    for (outcomes[1..]) |o| switch (o) {
        .failed => |chain| return failed(io, chain),
        .result => |r| result = merge(a, result, r) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.MixedKinds => return failed(io, &.{"can only merge results of one kind"}),
        },
    };
    var failure: query.Failure = .{};
    output.write(a, io.out, result, .{ .format = args.format, .attributes = args.attributes }, resolver, &failure) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.WriteFailed => return error.WriteFailed,
        error.QueryFailed => return failed(io, failure.chain),
    };
    try io.out.flush();
    return exit_ok;
}

/// `x` and then what of `y` is not in it, each once; both must be targets or both files.
fn merge(a: Allocator, x: query.Result, y: query.Result) error{ OutOfMemory, MixedKinds }!query.Result {
    switch (x) {
        .targets => |xs| {
            if (y != .targets) return error.MixedKinds;
            var out: std.ArrayList(*const graph.Node) = try .initCapacity(a, xs.len + y.targets.len);
            out.appendSliceAssumeCapacity(xs);
            for (y.targets) |n| {
                for (out.items) |m| {
                    if (m.id().eql(n.id())) break;
                } else out.appendAssumeCapacity(n);
            }
            return .{ .targets = out.items };
        },
        .files => |xs| {
            if (y != .files) return error.MixedKinds;
            var out: std.ArrayList(labels.CellPath) = try .initCapacity(a, xs.len + y.files.len);
            out.appendSliceAssumeCapacity(xs);
            for (y.files) |f| {
                for (out.items) |m| {
                    if (m.eql(f)) break;
                } else out.appendAssumeCapacity(f);
            }
            return .{ .files = out.items };
        },
    }
}

/// A multi-query's `--json`: an object from each argument to its result (an array, as `--json` prints one) or `{"$error": MESSAGE}`.
fn printByArg(a: Allocator, io: Io, resolver: *const labels.Resolver, queries: []const Query, outcomes: []const Outcome) RunError!u8 {
    var j: output.Json = .{ .w = io.out };
    var code = exit_ok;
    try j.open('{');
    for (queries, outcomes) |q, o| {
        try j.key(q.arg.?);
        switch (o) {
            .failed => |chain| {
                code = exit_fail;
                try j.open('{');
                try j.key("$error");
                try j.string(try std.mem.join(a, "\n", chain));
                try j.close('}');
            },
            .result => |r| {
                // The result as `--json` prints it, each line after the first indented to this depth.
                var one: Writer.Allocating = .init(a);
                var failure: query.Failure = .{};
                // `--json` with no attribute prints labels or paths: of the writer's refusals, only a path's can be met, and a file's cell is
                // one of the resolver's.
                output.write(a, &one.writer, r, .{ .format = .json }, resolver, &failure) catch return error.OutOfMemory;
                const body = std.mem.trimEnd(u8, one.written(), "\n");
                try io.out.writeAll(try std.mem.replaceOwned(u8, a, body, "\n", "\n  "));
            },
        }
    }
    try j.close('}');
    try io.out.writeAll("\n");
    try io.out.flush();
    for (outcomes) |o| switch (o) {
        .failed => |chain| for (chain) |m| say(io, &.{m}),
        .result => {},
    };
    return code;
}

/// The failure of a query: its chain, one message to a line.
fn failed(io: Io, chain: []const []const u8) u8 {
    for (chain) |m| say(io, &.{m});
    return exit_fail;
}
