//! The predicted key of a target of a stored build graph (engine/key/docs/target-key.md, "What a dependency contributes"), made again from
//! the graph's table `configured` (graphstore/docs/build-graph-tables.md, "configured"), as the C ABI's `fr_graph_predicted_key` answers it.
//!
//! The target's row names its configured node; that node's row holds every part of its key but what its dependencies contribute, and the
//! configured labels of its dependencies. Each dependency's key is made first, from its own row, and contributes its key (no dependency has
//! a result in a stored graph); then the node's key is engine/key's `target_key.key` of the parts, predicted. The keys are made after their
//! dependencies with a stack of the nodes under way, not by recursion, so a long chain of dependencies needs no deeper stack; a node met
//! again while it is on that stack is a cycle. `Keys` keeps every key it made, by configured label: a graph's manifest does not change, so
//! a key made once is that node's key at that manifest.
//!
//! Failures, each with its reason: `UnknownTarget`, a label the graph has no target of (the reason is engine/query's); `NoConfiguredNode`,
//! a graph with no table `configured` (one written before configured targets were recorded, or by a producer that records none), a
//! target with no configured node (one its producer could not configure or key: configured_rows.zig in engine/client says which), and a
//! configured node with no row of its own; `GraphRefused`, table `configured` at a version this reader does not read, a read of it that
//! failed, a row that does not decode or that holds another label than the one its key hashes, a failed read of a class this reader does
//! not know, and a dependency cycle among configured nodes. No key is given for any of them.

const std = @import("std");
const Allocator = std.mem.Allocator;
const bg = @import("buck2_graph");
const labels = @import("labels");
const tree = @import("tree");
const query = @import("query");
const key = @import("key");
const gs = bg.graph;
const ct = bg.configured;
const target_key = key.target_key;
const h64 = gs.table.keys.h64;

pub const Digest = key.Digest;

pub const Error = error{ OutOfMemory, UnknownTarget, NoConfiguredNode, GraphRefused };

/// The keys of one graph made so far.
pub const Keys = struct {
    /// The key of each configured node made so far, by the text of its configured label, in `arena`.
    done: std.StringHashMapUnmanaged(Digest) = .empty,
    arena: std.heap.ArenaAllocator,

    pub fn init(gpa: Allocator) Keys {
        return .{ .arena = .init(gpa) };
    }

    pub fn deinit(k: *Keys) void {
        k.arena.deinit();
    }

    /// The predicted key of the target `label` (no configuration, no sub-target) of `stored`. What the call reads is made in `a`; on a
    /// failure, `why` (in `a`) says why.
    pub fn of(k: *Keys, a: Allocator, stored: *query.Stored, label: labels.Label, why: *[]const u8) Error!Digest {
        var r: Read = .{ .a = a, .stored = stored, .why = why, .text = try label.text(a) };
        r.trunk = r.trunk_buf[0..std.fmt.printInt(&r.trunk_buf, stored.trunk(), 10, .lower, .{})];
        var failure: query.Failure = .{};
        _ = stored.view().node(a, .{ .label = label }, &failure) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.QueryFailed => return r.fail(if (failure.class == .missing) error.UnknownTarget else error.GraphRefused, failure.chain, "\n"),
        };
        const version = gs.manifest.schemaVersion(stored.reader.manifest(), ct.name) orelse
            return r.fail(error.NoConfiguredNode, &.{ "`", r.text, "` has no configured node in the graph at trunk ", r.trunk, ": the graph records no configured target (its manifest lists no table `configured`)" }, "");
        if (version != ct.version) {
            var buf: [10]u8 = undefined;
            const v = buf[0..std.fmt.printInt(&buf, version, 10, .lower, .{})];
            return r.fail(error.GraphRefused, &.{ "the graph at trunk ", r.trunk, " has table `configured` at version ", v, ", which this reader does not read" }, "");
        }
        const row = try r.get(ct.target_row, r.text) orelse
            return r.fail(error.NoConfiguredNode, &.{ "`", r.text, "` has no configured node in the graph at trunk ", r.trunk }, "");
        const target = ct.decodeTarget(row) catch |e| return r.badRow(r.text, e);
        if (!std.mem.eql(u8, target.label, r.text)) return r.fail(error.GraphRefused, &.{ "the target row of `", r.text, "` in table `configured` holds `", target.label, "`" }, "");
        return k.made(&r, target.configured);
    }

    /// The key of the configured node `root`, made after each of its dependencies that has none yet.
    fn made(k: *Keys, r: *Read, root: []const u8) Error!Digest {
        if (k.done.get(root)) |d| return d;
        var stack: std.ArrayList(Frame) = .empty;
        try stack.append(r.a, .{ .node = try r.node(root) });
        while (stack.items.len > 0) {
            const top = &stack.items[stack.items.len - 1];
            if (top.next < top.node.deps.len) {
                const d = top.node.deps[top.next];
                top.next += 1;
                if (k.done.contains(d)) continue;
                // A node under way is on the stack: one met again is a cycle.
                for (stack.items) |f| {
                    if (std.mem.eql(u8, f.node.configured, d)) return r.fail(error.GraphRefused, &.{ "`", r.text, "`: the configured node `", d, "` depends on itself through `", top.node.configured, "`" }, "");
                }
                try stack.append(r.a, .{ .node = try r.node(d) });
                continue;
            }
            const digest = try k.keyOf(r, top.node);
            const arena = k.arena.allocator();
            try k.done.put(arena, try arena.dupe(u8, top.node.configured), digest);
            _ = stack.pop();
        }
        return k.done.get(root).?;
    }

    /// The key of `n`, each of whose dependencies has one in `done`.
    fn keyOf(k: *Keys, r: *Read, n: ct.Node) Error!Digest {
        const a = r.a;
        const attributes = try a.alloc(target_key.Attribute, n.attributes.len);
        for (n.attributes, attributes) |x, *y| y.* = .{ .name = x.name, .canonical = x.canonical };
        const deps = try a.alloc(target_key.Dep, n.deps.len);
        for (n.deps, deps) |d, *y| y.* = .{ .label = d, .key = k.done.get(d).? };
        std.mem.sort(target_key.Dep, deps, {}, depLess);
        const inputs: target_key.Inputs = .{
            .label = n.label,
            .rule = n.rule,
            .attributes = attributes,
            .sources = try r.reads(n, n.sources),
            .modules = try r.reads(n, n.modules),
            .toolchains = &.{},
            .config_keys = n.config_keys,
            .configuration = .{ .name = n.configuration.name, .hash = n.configuration.hash },
            .engine = n.engine,
            .execution = if (n.execution) |x| .{ .name = x.name, .configuration = .{ .name = x.configuration.name, .hash = x.configuration.hash } } else null,
            .deps = deps,
        };
        return (try target_key.key(a, inputs, false)).digest;
    }
};

/// A configured node whose key is under way, and the next of its dependencies to look at.
const Frame = struct { node: ct.Node, next: usize = 0 };

/// One call's reads of table `configured`: the target asked for, and where its failure is said.
const Read = struct {
    a: Allocator,
    stored: *query.Stored,
    why: *[]const u8,
    /// The label of the target asked for.
    text: []const u8,
    /// The graph's trunk, as text, in `trunk_buf`.
    trunk: []const u8 = "",
    trunk_buf: [20]u8 = undefined,

    /// Fails with `e`, `why` the `parts` joined by `sep`.
    fn fail(r: *Read, e: Error, parts: []const []const u8, sep: []const u8) Error {
        r.why.* = try std.mem.join(r.a, sep, parts);
        return e;
    }

    /// The value of the row of `kind` whose key hashes `text`, copied into `a` (a read of the table may reuse the reader's memory), or null.
    fn get(r: *Read, kind: u8, text: []const u8) Error!?[]const u8 {
        const v = r.stored.reader.get(ct.name, &ct.key(kind, h64(text))) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return r.fail(error.GraphRefused, &.{ "cannot read table `configured` of the graph at trunk ", r.trunk, ": ", @errorName(e) }, ""),
        };
        return if (v) |x| try r.a.dupe(u8, x) else null;
    }

    fn badRow(r: *Read, text: []const u8, e: ct.Error) Error {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        return r.fail(error.GraphRefused, &.{ "the row of `", text, "` in table `configured` does not decode: ", @errorName(e) }, "");
    }

    /// The node row of the configured node `configured`.
    fn node(r: *Read, configured: []const u8) Error!ct.Node {
        const row = try r.get(ct.node_row, configured) orelse
            return r.fail(error.NoConfiguredNode, &.{ "`", r.text, "`: the graph at trunk ", r.trunk, " holds no configured node `", configured, "`" }, "");
        const n = ct.decodeNode(r.a, row) catch |e| return r.badRow(configured, e);
        if (!std.mem.eql(u8, n.configured, configured)) return r.fail(error.GraphRefused, &.{ "the node row of `", configured, "` in table `configured` holds `", n.configured, "`" }, "");
        return n;
    }

    /// The reads `rs` of the node `n` as the key encodes them: a failure by its class.
    fn reads(r: *Read, n: ct.Node, rs: []const ct.Read) Error![]const key.validity.Read {
        const out = try r.a.alloc(key.validity.Read, rs.len);
        for (rs, out) |x, *y| y.* = .{ .path = x.path, .seen = switch (x.seen) {
            .file => |d| .{ .file = d },
            .directory => |d| .{ .directory = d },
            .other => |d| .{ .other = d },
            .failed => |c| .{ .failed = std.meta.stringToEnum(tree.Class, c) orelse
                return r.fail(error.GraphRefused, &.{ "the configured node `", n.configured, "` read `", x.path, "`, which failed as `", c, "`, a class this reader does not know" }, "") },
        } };
        return out;
    }
};

fn depLess(_: void, x: target_key.Dep, y: target_key.Dep) bool {
    return std.mem.lessThan(u8, x.label, y.label);
}
