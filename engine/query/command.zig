//! The query commands of `buildrules`: `deps`, `rdeps`, `owners`, `targets` and `uquery`, each a query of Buck2's uquery language
//! evaluated over the graph stored in an object store at one trunk (stored_graph.zig), and its answer written as `buck2 uquery` writes it
//! (output.zig). The object store is the only thing a command reads: the program (cli/) opens it and hands it over.
//!
//! Each command is one query:
//!
//! | command | query |
//! |---|---|
//! | `deps TARGET [--depth N]` | `deps("TARGET"[, N])` |
//! | `rdeps TARGET [--universe PATTERN] [--depth N]` | `rdeps("PATTERN", "TARGET"[, N])`, the universe `//...` unless given |
//! | `owners PATH...` | `owner(fileset("PATH" ...))` |
//! | `targets PATTERN...` | `set("PATTERN" ...)` |
//! | `uquery EXPR` | `EXPR` |
//!
//! A TARGET may name a sub-target (`//a:b[sub]`): the command reads the target, as the sub-targets of a target are not nodes of the graph.
//! A relative path or target pattern is read from the root of the repository. Exit codes: 0 ok, 1 failed, 2 usage.

const std = @import("std");
const labels = @import("labels");
const bg = @import("buck2_graph");
const graph = @import("graph.zig");
const output = @import("output.zig");
const stored = @import("stored_graph.zig");
const query = @import("query.zig");
const Allocator = std.mem.Allocator;

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

/// The commands, in the order the usage lists them.
pub const verbs = [_][]const u8{ "deps", "rdeps", "owners", "targets", "uquery" };

pub const usage_text =
    \\usage: buildrules deps TARGET [--depth N] STORE GRAPH [--json] [--output-attribute REGEX]...
    \\       buildrules rdeps TARGET [--universe PATTERN] [--depth N] STORE GRAPH [--json] [--output-attribute REGEX]...
    \\       buildrules owners PATH... STORE GRAPH [--json] [--output-attribute REGEX]...
    \\       buildrules targets PATTERN... STORE GRAPH [--json] [--output-attribute REGEX]...
    \\       buildrules uquery EXPR STORE GRAPH [--json] [--output-attribute REGEX]...
    \\
    \\STORE  --store DIR (a directory store) or --endpoint URL --bucket NAME (an S3 front; signed with
    \\       AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY and AWS_REGION when they are set)
    \\GRAPH  --cell CELL [--space SPACE] [--trunk N | --at DIGEST]
    \\
    \\Each reads the build graph tables of SPACE (default main) from the store, at the head's trunk, at trunk N
    \\(a parent of the head's manifest) or at the manifest DIGEST, and answers as `buck2 uquery` does:
    \\deps     deps("TARGET"[, N]): TARGET and every target it depends on (N edges at most)
    \\rdeps    rdeps("PATTERN", "TARGET"[, N]): TARGET and every target of PATTERN (default //...) that depends on it
    \\owners   owner(fileset("PATH" ...)): the targets whose sources hold each PATH (from the root of the repository)
    \\targets  set("PATTERN" ...): the targets of each pattern
    \\uquery   EXPR, any expression of the uquery language
    \\CELL is the repository's root cell; a TARGET may name a sub-target, and the command reads its target.
    \\--json prints a JSON array, or with --output-attribute (an attribute name regex; repeatable) an object
    \\from each target to its attributes.
    \\
    \\Exit codes: 0 ok, 1 failed, 2 usage.
    \\
;

pub const Io = struct {
    gpa: Allocator,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    /// The store the graph is read from: the only thing a command calls.
    store: bg.graph.ObjectStore,
    /// The absolute path of the root of the repository, which an absolute path is relative to.
    project_root: []const u8 = "/",
};

/// The flags of a command, after the store's (which the program reads).
const Flags = struct {
    positional: std.ArrayList([]const u8) = .empty,
    attributes: std.ArrayList([]const u8) = .empty,
    cell: ?[]const u8 = null,
    space: []const u8 = "main",
    trunk: ?[]const u8 = null,
    at: ?[]const u8 = null,
    depth: ?[]const u8 = null,
    universe: ?[]const u8 = null,
    json: bool = false,
};

/// Runs command `verb` (one of `verbs`) with the arguments after it.
pub fn run(io: Io, verb: []const u8, argv: []const []const u8) u8 {
    var arena: std.heap.ArenaAllocator = .init(io.gpa);
    defer arena.deinit();
    return runIn(io, arena.allocator(), verb, argv) catch |err| switch (err) {
        error.OutOfMemory => fail(io, verb, &.{"out of memory"}),
    };
}

/// Writes `parts` to `w` one after the other, and stops at the first that cannot be written: a message that cannot reach the error
/// stream is dropped, and the exit code still says what happened.
fn writeParts(w: *std.Io.Writer, parts: []const []const u8) void {
    for (parts) |part| w.writeAll(part) catch return;
}

/// Writes `buildrules: VERB: ` and the message `parts` on one line to the error stream. The message is given in parts, not as a format,
/// so that this is one function and not one per message.
fn say(io: Io, verb: []const u8, parts: []const []const u8) void {
    writeParts(io.err, &.{ "buildrules: ", verb, ": " });
    writeParts(io.err, parts);
    writeParts(io.err, &.{"\n"});
}

fn fail(io: Io, verb: []const u8, parts: []const []const u8) u8 {
    say(io, verb, parts);
    return exit_fail;
}

fn usage(io: Io, verb: []const u8, parts: []const []const u8) u8 {
    say(io, verb, parts);
    writeParts(io.err, &.{usage_text});
    return exit_usage;
}

/// Whether `s` is an integer as the query language writes one: `0`, or digits that do not start with `0`.
fn isInteger(s: []const u8) bool {
    if (s.len == 0 or (s.len > 1 and s[0] == '0')) return false;
    for (s) |c| {
        if (!std.ascii.isDigit(c)) return false;
    }
    return true;
}

/// What a flag reads into.
const Slot = union(enum) { one: *?[]const u8, many: *std.ArrayList([]const u8) };

fn parse(io: Io, a: Allocator, verb: []const u8, argv: []const []const u8, f: *Flags) Allocator.Error!?u8 {
    var space: ?[]const u8 = null;
    const slots = [_]struct { []const u8, Slot }{
        .{ "--cell", .{ .one = &f.cell } },
        .{ "--space", .{ .one = &space } },
        .{ "--trunk", .{ .one = &f.trunk } },
        .{ "--at", .{ .one = &f.at } },
        .{ "--depth", .{ .one = &f.depth } },
        .{ "--universe", .{ .one = &f.universe } },
        .{ "--output-attribute", .{ .many = &f.attributes } },
    };
    var i: usize = 0;
    args: while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.eql(u8, arg, "--json")) {
            f.json = true;
            continue;
        }
        if (!std.mem.startsWith(u8, arg, "--")) {
            try f.positional.append(a, arg);
            continue;
        }
        for (slots) |s| {
            if (!std.mem.eql(u8, arg, s[0])) continue;
            if (i + 1 == argv.len) return usage(io, verb, &.{ arg, " needs a value" });
            i += 1;
            switch (s[1]) {
                .one => |p| {
                    if (p.* != null) return usage(io, verb, &.{ arg, " given twice" });
                    p.* = argv[i];
                },
                .many => |l| try l.append(a, argv[i]),
            }
            continue :args;
        }
        return usage(io, verb, &.{ "unknown flag ", arg });
    }
    if (space) |s| f.space = s;
    if (f.cell == null) return usage(io, verb, &.{"--cell is required"});
    if (f.trunk != null and f.at != null) return usage(io, verb, &.{"--trunk and --at name two trunks: give one"});
    const takes_depth = std.mem.eql(u8, verb, "deps") or std.mem.eql(u8, verb, "rdeps");
    if (f.depth != null and !takes_depth) return usage(io, verb, &.{"--depth is a flag of deps and rdeps"});
    if (f.universe != null and !std.mem.eql(u8, verb, "rdeps")) return usage(io, verb, &.{"--universe is a flag of rdeps"});
    if (f.depth) |d| {
        if (!isInteger(d)) return usage(io, verb, &.{ "--depth ", d, " is not a number of edges" });
    }
    const many = std.mem.eql(u8, verb, "owners") or std.mem.eql(u8, verb, "targets");
    const n = f.positional.items.len;
    if (many and n == 0) return usage(io, verb, &.{ "no ", if (std.mem.eql(u8, verb, "owners")) "path" else "pattern", " given" });
    if (!many and n != 1) {
        var digits: [20]u8 = undefined;
        const given = digits[0..std.fmt.printInt(&digits, n, 10, .lower, .{})];
        return usage(io, verb, &.{ "takes one ", if (std.mem.eql(u8, verb, "uquery")) "expression" else "target", ", given ", given });
    }
    return null;
}

/// `s` as one word of the query language, in the quotes it holds none of; null when it holds both kinds.
fn quoted(a: Allocator, s: []const u8) Allocator.Error!?[]const u8 {
    const q: []const u8 = if (std.mem.indexOfScalar(u8, s, '"') == null) "\"" else if (std.mem.indexOfScalar(u8, s, '\'') == null) "'" else return null;
    return try std.mem.concat(a, u8, &.{ q, s, q });
}

/// A target with its sub-targets left out: `//a:b[x][y]` is `//a:b` (a package path or a target name holds no `[`).
pub fn withoutSub(s: []const u8) []const u8 {
    if (!std.mem.endsWith(u8, s, "]")) return s;
    const open = std.mem.indexOfScalar(u8, s, '[') orelse return s;
    return s[0..open];
}

/// The query of a command, or the exit code of the usage error that an argument cannot be written as a word.
const Query = union(enum) { text: []const u8, code: u8 };

fn queryOf(io: Io, a: Allocator, verb: []const u8, f: *const Flags) Allocator.Error!Query {
    const args = f.positional.items;
    if (std.mem.eql(u8, verb, "uquery")) return .{ .text = args[0] };
    var words: std.ArrayList([]const u8) = .empty;
    for (args) |x| {
        const w = try quoted(a, if (std.mem.eql(u8, verb, "deps") or std.mem.eql(u8, verb, "rdeps")) withoutSub(x) else x) orelse
            return .{ .code = usage(io, verb, &.{ x, " holds both kinds of quote" }) };
        try words.append(a, w);
    }
    const joined = try std.mem.join(a, " ", words.items);
    const depth: []const u8 = if (f.depth) |d| try std.mem.concat(a, u8, &.{ ", ", d }) else "";
    if (std.mem.eql(u8, verb, "deps")) return .{ .text = try std.mem.concat(a, u8, &.{ "deps(", joined, depth, ")" }) };
    if (std.mem.eql(u8, verb, "rdeps")) {
        const universe = try quoted(a, f.universe orelse "//...") orelse return .{ .code = usage(io, verb, &.{ f.universe.?, " holds both kinds of quote" }) };
        return .{ .text = try std.mem.concat(a, u8, &.{ "rdeps(", universe, ", ", joined, depth, ")" }) };
    }
    if (std.mem.eql(u8, verb, "owners")) return .{ .text = try std.mem.concat(a, u8, &.{ "owner(fileset(", joined, "))" }) };
    return .{ .text = try std.mem.concat(a, u8, &.{ "set(", joined, ")" }) };
}

/// `run` with every allocation of the command from `a`, which the caller frees (`run` gives it an arena): an allocation that fails is
/// `error.OutOfMemory`, and nothing is written for it.
pub fn runIn(io: Io, a: Allocator, verb: []const u8, argv: []const []const u8) Allocator.Error!u8 {
    var f: Flags = .{};
    if (try parse(io, a, verb, argv, &f)) |code| return code;
    const at: stored.At = if (f.trunk) |s|
        .{ .trunk = std.fmt.parseInt(u64, s, 10) catch return usage(io, verb, &.{ "--trunk ", s, " is not a trunk number" }) }
    else if (f.at) |s|
        .{ .manifest = digestOf(s) orelse return usage(io, verb, &.{ "--at ", s, " is not a digest (64 hexadecimal digits)" }) }
    else
        .head;
    const text = switch (try queryOf(io, a, verb, &f)) {
        .text => |t| t,
        .code => |c| return c,
    };

    const cell = f.cell.?;
    const cells = [_]labels.cells.Cell{.{ .name = cell, .path = "" }};
    const aliases = [_]labels.cells.Alias{.{ .name = cell, .cell = cell }};
    const resolver: labels.Resolver = .{ .root = cell, .cells = &cells, .aliases = &aliases, .ignore = .{} };
    var why: []const u8 = "";
    var view = stored.Stored.open(io.gpa, a, io.store, f.space, at, &resolver, &why) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NoHead, error.NoTrunk, error.MissingTable, error.TableVersion => return fail(io, verb, &.{why}),
        else => return fail(io, verb, &.{ "cannot read the graph of ", f.space, ": ", @errorName(err) }),
    };
    defer view.deinit();

    var failure: graph.Failure = .{};
    const options: query.Options = .{ .view = view.view(), .resolver = &resolver, .project_root = io.project_root };
    const result = query.evaluate(a, text, options, &failure) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => return failed(io, verb, failure),
    };
    const out: output.Options = .{ .format = if (f.json) .json else .lines, .attributes = f.attributes.items };
    output.write(a, io.out, result, out, &resolver, &failure) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => return failed(io, verb, failure),
        error.WriteFailed => return fail(io, verb, &.{"cannot write the answer"}),
    };
    io.out.flush() catch return fail(io, verb, &.{"cannot write the answer"});
    return exit_ok;
}

/// The failure of a query: its chain, the outermost context first, on lines of their own.
fn failed(io: Io, verb: []const u8, failure: graph.Failure) u8 {
    writeParts(io.err, &.{ "buildrules: ", verb, ": ", @tagName(failure.class), " error\n" });
    for (failure.chain) |m| writeParts(io.err, &.{ m, "\n" });
    return exit_fail;
}

/// The digest 64 hexadecimal digits spell, or null.
fn digestOf(s: []const u8) ?bg.graph.Digest {
    if (s.len != 64) return null;
    var d: bg.graph.Digest = undefined;
    _ = std.fmt.hexToBytes(&d, s) catch return null;
    return d;
}
