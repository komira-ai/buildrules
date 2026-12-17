//! The transitive sets a value holds as a graph a store keeps once: each node one entry, after every node it refers to, with its
//! digest and the entries of its children. A node many sets hold (a diamond's bottom, a dependency's set that many targets take as a
//! child) is one entry, so the graph is stored with its sharing, never as the trees it unfolds to.
//!
//! A node's digest is SHA-256 of a version, its definition's file and name, its maker (the analysis's owner and its number in that
//! analysis: two calls are two nodes, set.zig), its value, its projected and reduced values, and its children's digests in order.
//! Equal digests are one node; any difference in what a traversal, a projection or a reduction of it could give is a different digest.
//!
//! A value is digested by its shape: its kind, then its contents (a string's bytes, an int's digits, a list's elements, a dict's
//! entries in order, a struct's or record's names and values); a set by its digest, a projection by its set's digest, index and
//! ordering; a `cmd_args` by its arguments and hidden arguments, then its text; any other value of the host by its type and its text.
//! A node refers to its children and to the sets its values hold, each of which is an entry too.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const Set = @import("set.zig").Set;
const projection = @import("projection.zig");
const Value = eval.value.Value;

pub const Digest = [Sha256.digest_length]u8;

/// One node of the graph: its digest, and the entries of its children, in order.
pub const Entry = struct {
    set: *const Set,
    digest: Digest,
    children: []const u32,
};

/// The nodes below `roots` and below the sets their values hold, each once, each after every node it refers to.
pub fn of(a: Allocator, roots: []const *const Set) Allocator.Error![]const Entry {
    var index: std.AutoHashMapUnmanaged(*const Set, u32) = .empty;
    var out: std.ArrayList(Entry) = .empty;
    // A node is pushed unready; ready once every node it refers to was pushed after it, and an entry once those are entries.
    const Mark = struct { set: *const Set, ready: bool };
    var stack: std.ArrayList(Mark) = .empty;
    for (roots) |r| try stack.append(a, .{ .set = r, .ready = false });
    std.mem.reverse(Mark, stack.items);
    while (stack.pop()) |m| {
        if (index.contains(m.set)) continue;
        const refs = try refsOf(a, m.set);
        if (!m.ready) {
            // In the place `m` was popped from.
            stack.appendAssumeCapacity(.{ .set = m.set, .ready = true });
            var i = refs.len;
            while (i > 0) {
                i -= 1;
                if (!index.contains(refs[i])) try stack.append(a, .{ .set = refs[i], .ready = false });
            }
            continue;
        }
        const children = try a.alloc(u32, m.set.children.len);
        for (m.set.children, children) |c, *k| k.* = index.get(c).?;
        try index.put(a, m.set, @intCast(out.items.len));
        try out.append(a, .{ .set = m.set, .digest = try digest(a, m.set, out.items, &index), .children = children });
    }
    return out.items;
}

/// The sets `s` refers to: its children, then the sets its value, projected and reduced values hold, in that order.
fn refsOf(a: Allocator, s: *const Set) Allocator.Error![]const *const Set {
    var out: std.ArrayList(*const Set) = .empty;
    try out.appendSlice(a, s.children);
    if (s.value) |v| try held(a, v, &out, 0);
    for (s.projections) |v| try held(a, v, &out, 0);
    for (s.reductions) |v| try held(a, v, &out, 0);
    return out.items;
}

/// Appends the sets `v` holds at any depth (a projection's set too) to `out`.
fn held(a: Allocator, v: Value, out: *std.ArrayList(*const Set), depth: usize) Allocator.Error!void {
    if (depth == eval.value.max_nesting) return;
    for (try parts(a, v)) |x| try held(a, x, out, depth + 1);
    if (Set.fromValue(v)) |s| try out.append(a, s);
    if (projection.Projected.fromValue(v)) |p| try out.append(a, p.set);
}

/// The values `v` holds, as the digest reads them.
fn parts(a: Allocator, v: Value) Allocator.Error![]const Value {
    return switch (v) {
        .list => |l| l.items.items,
        .tuple => |t| t,
        .structure => |s| s.values,
        .record => |r| r.values,
        .dict => |d| {
            const out = try a.alloc(Value, 2 * d.map.count());
            for (d.map.keys(), d.map.values(), 0..) |k, x, i| {
                out[2 * i] = k.value;
                out[2 * i + 1] = x;
            }
            return out;
        },
        .set => |s| {
            const out = try a.alloc(Value, s.map.count());
            for (s.map.keys(), out) |k, *o| o.* = k.value;
            return out;
        },
        .host => if (analysis.cmd_args.CmdArgs.fromValue(v)) |c| try std.mem.concat(a, Value, &.{ c.items.items, c.hidden.items }) else &.{},
        else => &.{},
    };
}

/// The digest of `s`, every node it refers to an entry of `done` already (`index`).
fn digest(a: Allocator, s: *const Set, done: []const Entry, index: *const std.AutoHashMapUnmanaged(*const Set, u32)) Allocator.Error!Digest {
    var d: Digester = .{ .a = a, .done = done, .index = index };
    d.text("buildrules tset node 1");
    d.text(s.definition.file);
    d.text(s.definition.name.?);
    d.text(s.owner);
    d.int(s.ordinal);
    if (s.value) |v| {
        d.int(1);
        try d.value(v, 0);
    } else d.int(0);
    d.int(s.projections.len);
    for (s.projections) |v| try d.value(v, 0);
    d.int(s.reductions.len);
    for (s.reductions) |v| try d.value(v, 0);
    d.int(s.children.len);
    for (s.children) |c| d.h.update(&d.of(c));
    var out: Digest = undefined;
    d.h.final(&out);
    return out;
}

const Digester = struct {
    a: Allocator,
    done: []const Entry,
    index: *const std.AutoHashMapUnmanaged(*const Set, u32),
    h: Sha256 = .init(.{}),

    fn int(d: *Digester, n: u64) void {
        d.h.update(std.mem.asBytes(&std.mem.nativeToLittle(u64, n)));
    }

    /// `bytes` with its length before it, so that no two sequences of texts are one stream.
    fn text(d: *Digester, bytes: []const u8) void {
        d.int(bytes.len);
        d.h.update(bytes);
    }

    fn of(d: *const Digester, s: *const Set) Digest {
        return d.done[d.index.get(s).?].digest;
    }

    fn value(d: *Digester, v: Value, depth: usize) Allocator.Error!void {
        if (depth == eval.value.max_nesting) return d.text("...");
        d.text(v.typeName());
        if (Set.fromValue(v)) |s| return d.h.update(&d.of(s));
        if (projection.Projected.fromValue(v)) |p| {
            d.h.update(&d.of(p.set));
            d.int(p.index);
            return d.text(@tagName(p.ordering));
        }
        switch (v) {
            .string => |s| return d.text(s),
            .list, .tuple, .structure, .record, .dict, .set, .host => {},
            else => return d.text(try repr(d.a, v)),
        }
        if (v == .structure) for (v.structure.names) |n| d.text(n);
        if (v == .record) for (v.record.ty.names) |n| d.text(n);
        const xs = try parts(d.a, v);
        d.int(xs.len);
        for (xs) |x| try d.value(x, depth + 1);
        if (v == .host) d.text(try repr(d.a, v));
    }
};

/// `repr(v)`, which the digest reads of a value it has no shape for.
fn repr(a: Allocator, v: Value) Allocator.Error![]const u8 {
    var out: std.Io.Writer.Allocating = .init(a);
    eval.value.writeRepr(&out.writer, v, 0) catch return error.OutOfMemory;
    return out.written();
}
