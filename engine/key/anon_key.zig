//! The key of an anon target (docs/target-key.md, "The key of an anon target"): the SHA-256 of one canonical encoding of what the result of
//! an anon target is made from, so that a job that asks for an anon target of the same key finds the result another job stored, and does
//! not analyse it (engine/job's anon_results.zig). It is the key of docs/design/cargo-units.md, section 3.7, for an anonymous `cargo_unit`:
//! the parts of a target key every target has (its rule, the `.bzl` modules, the declared config keys, the engine, the execution
//! platform) and its attributes, each value that names something of the job written by its content.
//!
//! **No name.** The anon target's name (`anon//:<name>`) is not in it: the name is for people, the key carries identity
//! (docs/design/cargo-units.md, question 6). Nor is the digest of its key in the job (engine/anon's cache.zig), which holds the name.
//!
//! **References.** engine/anon's attr.zig writes four kinds of value by what names them in the job (`Coerced.references`). Here each is
//! written in place of those bytes, as a string of attr.zig's form (`<length>:<bytes>`) whose bytes are a letter and what it says:
//!
//! | reference | written | when it cannot be |
//! |---|---|---|
//! | a request of another anon target | `r` and the digest of its stored result record (`Entry.result`), in hexadecimal | `k` and the digest of its key in the job |
//! | a dependency on a configured target | `r` and the digest of the stored record its providers were read from (`DepResults`) | `k` and its configured label |
//! | a source artifact | `s` and its path below the repository's root; what each read of it saw is among the key's sources | - |
//! | a bound output artifact | - | `o` and its identity |
//! | a promise artifact | `r`, the digest of the stored result record of the anon target that promised it, `#` and the index of its mapping | `k` and the promise's id |
//!
//! A key with a reference of the last column is predicted (engine/key's target_key.zig): no result is stored under it, and none looked
//! up. A request whose anon target was analysed in this job has no stored result until the job stored it, so the key of the anon target
//! that names it is predicted until then; one whose result was found has it at once.
//!
//! **Modules.** The `.bzl` modules of the session that made the anon target's rule (its package's), each read through the tree: the same
//! widening as a target key's (docs/target-key.md), which only ever builds more.
//!
//! The one failure, naming the anon target: a path of a cell RULES.toml does not declare (``<anon target>: `` then engine/labels's
//! message).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const labels = @import("labels");
const analysis = @import("analysis");
const anon = @import("anon");
const target_key = @import("target_key.zig");
const gather = @import("gather.zig");
const validity = @import("validity.zig");
const Digest = target_key.Digest;
const Read = validity.Read;

/// The first bytes of every encoding: its format and version, a change of which changes every key.
pub const format = "buildrules-anon-key-1";

/// Where the key reads the digest of the stored record a dependency's providers were read from.
pub const DepResults = struct {
    ctx: *anyopaque,
    /// The digest for the configured target `l`, or null when there is none.
    get: *const fn (ctx: *anyopaque, l: labels.ConfiguredLabel) Allocator.Error!?Digest,
};

/// A key with what it was made from and what it read.
pub const AnonKey = struct {
    key: target_key.Key,
    /// The anon target's attributes, as the key writes them (the file comment).
    attributes: []const u8,
    /// No call of a package; the reads of its sources, then of its modules.
    validity: validity.Validity,
};

/// The key of `e`, an anon target of `cache` (the file comment); `deps` gives the digests of dependencies. Everything is made in `a`. On
/// `error.KeyFailed`, `failure` says why.
pub fn of(a: Allocator, ctx: gather.Context, cache: *const anon.Cache, e: *const anon.Entry, deps: DepResults, failure: *gather.Failure) gather.Error!AnonKey {
    var w: Refs = .{ .a = a, .ctx = ctx, .cache = cache, .deps = deps, .target = e.text, .failure = failure };
    const enc = e.coerced.encoding;
    var pieces: std.ArrayList([]const u8) = .empty;
    var at: usize = 0;
    for (e.coerced.references) |r| {
        try pieces.append(a, enc[at..r.start]);
        try pieces.append(a, try w.reference(r.what));
        at = r.end;
    }
    try pieces.append(a, enc[at..]);
    const attributes = try std.mem.concat(a, u8, pieces.items);
    const sources = gather.dedupe(w.sources.items);

    const loaded = e.rule.host.loaded.items;
    const modules = try a.alloc(Read, loaded.len);
    for (loaded, modules) |m, *out| {
        var parts = std.mem.splitSequence(u8, m, "//");
        const path = try gather.projectPath(a, ctx.resolver, e.text, .{ .cell = parts.first(), .path = parts.rest() }, failure);
        out.* = .{ .path = path, .seen = try validity.see(a, ctx.tree, path) };
    }
    const sorted_modules = gather.dedupe(modules);

    const in: Inputs = .{
        .rule = try std.fmt.allocPrint(a, "{s}:{s}", .{ e.rule.path, e.rule.name.? }),
        .attributes = attributes,
        .sources = sources,
        .modules = sorted_modules,
        .config_keys = ctx.config_keys,
        .engine = ctx.engine,
        .execution = gather.configurationOf(e.exec),
    };
    var d: Digest = undefined;
    Sha256.hash(try encode(a, in), &d, .{});
    return .{
        .key = .{ .digest = d, .final = !w.predicted },
        .attributes = attributes,
        .validity = .{ .package = &.{}, .reads = try std.mem.concat(a, Read, &.{ sources, sorted_modules }) },
    };
}

/// The parts of an anon target's key, in the order of the encoding (docs/target-key.md, "The key of an anon target").
pub const Inputs = struct {
    /// Its rule's file and name, `cell//path.bzl:name`.
    rule: []const u8,
    /// Its attributes, each reference written by its content.
    attributes: []const u8,
    /// Each read of a source artifact, sorted by path, each once.
    sources: []const Read,
    /// Each `.bzl` module, sorted by path.
    modules: []const Read,
    config_keys: Digest,
    engine: []const u8,
    /// The execution configuration of the analysis that asked for it.
    execution: target_key.Configuration,
};

/// The canonical encoding of `in`, made in `a`: measured, then written, into one allocation.
pub fn encode(a: Allocator, in: Inputs) Allocator.Error![]const u8 {
    var measure: target_key.Out = .{};
    emit(&measure, in);
    var o: target_key.Out = .{ .buf = try a.alloc(u8, measure.at) };
    emit(&o, in);
    return o.buf.?;
}

fn emit(o: *target_key.Out, in: Inputs) void {
    o.string(format);
    o.string(in.rule);
    o.string(in.attributes);
    o.reads(in.sources);
    o.reads(in.modules);
    o.bytes(&in.config_keys);
    o.string(in.engine);
    o.configuration(in.execution);
}

/// What writes the references of one anon target's attributes.
const Refs = struct {
    a: Allocator,
    ctx: gather.Context,
    cache: *const anon.Cache,
    deps: DepResults,
    target: []const u8,
    failure: *gather.Failure,
    sources: std.ArrayList(Read) = .empty,
    /// Whether a reference was written by what names it in the job (the last column of the file comment's table).
    predicted: bool = false,

    /// What is written in place of the reference `what`: a string of attr.zig's form (the file comment).
    fn reference(w: *Refs, what: anon.attr.Reference.What) gather.Error![]const u8 {
        const a = w.a;
        const said = switch (what) {
            .request => |e| if (e.result) |r| try resultText(a, r, "") else try w.named(&e.digest),
            .dependency => |d| if (try w.deps.get(w.deps.ctx, d.label.of)) |r| try resultText(a, r, "") else try w.named(d.label.text),
            // attr.zig gives a promise artifact its own reference: an artifact here is a source or a bound output.
            .artifact => |x| switch (x.base) {
                .source => |s| src: {
                    const path = try gather.projectPath(a, w.ctx.resolver, w.target, .{ .cell = s.package.cell, .path = x.full }, w.failure);
                    try gather.readTree(a, w.ctx.tree, path, &w.sources);
                    break :src try std.mem.concat(a, u8, &.{ "s", path });
                },
                .output, .promise => try w.named(x.key),
            },
            .promise => |p| for (w.cache.entries.items) |e| {
                const i = std.mem.indexOfScalar(*analysis.artifact.Promise, e.promises, p.promise) orelse continue;
                const r = e.result orelse break try w.named(p.promise.id);
                break try resultText(a, r, try std.fmt.allocPrint(a, "#{d}", .{i}));
            } else try w.named(p.promise.id),
        };
        return std.fmt.allocPrint(a, "{d}:{s}", .{ said.len, said });
    }

    /// `k` and `name`: a reference written by what names it in the job, which makes the key predicted.
    fn named(w: *Refs, name: []const u8) Allocator.Error![]const u8 {
        w.predicted = true;
        return std.mem.concat(w.a, u8, &.{ "k", name });
    }
};

/// `r`, the digest `d` in hexadecimal, and `after`.
fn resultText(a: Allocator, d: Digest, after: []const u8) Allocator.Error![]const u8 {
    return std.mem.concat(a, u8, &.{ "r", &std.fmt.bytesToHex(d, .lower), after });
}
