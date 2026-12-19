//! The anon targets of one analysing job and their analyses (Buck2's `AnonTargetKey` and `eval_for_bzl`, app/buck2_anon_target/src/
//! anon_targets.rs and anon_target_node.rs, at the commit engine/analysis/analysis.zig names).
//!
//! **The key.** An anon target is its rule (the file that defines it and its name), its name (attr.zig), its attributes coerced, and the
//! execution configuration of the analysis that asked for it. Its digest is the SHA-256 of those (attr.zig writes the attributes, an
//! attribute that is another anon target's request by that one's digest);
//! its first 16 hexadecimal digits name it, `<name> (anon: <digits>) (<execution configuration>)`, as Buck2 writes its key (Buck2 takes
//! a Blake3 hash of the same parts, so the digits differ). Two requests of one key, in one job, are one `Entry`: its analysis runs once
//! (`analyse`), and each request gets its providers.
//!
//! **The analysis** runs in the session of the analysis that asked for it, when that analysis's implementation has returned
//! (registry.zig, `run`), as Buck2's does once the promises are run:
//!
//! 1. each anon target whose request is among its attributes (attr.zig: a dependency), asked for before this one (its `AnonTarget`
//!    exists only then), is analysed here if it was not yet, and that dependency given its providers: so within the one run of the
//!    promises of the analysis that asked for them (registry.zig, `run`), a request is analysed before the anon target that names it;
//! 2. each promise artifact among its attributes, fulfilled already (the anon target that promised it was asked for earlier, so
//!    analysed earlier), is checked against what the value asserted (engine/analysis's artifact.zig, `check`);
//! 3. its rule's implementation is called with a `ctx`: `label` its name in the configuration `<unspecified>`; `attrs` the attributes
//!    that are not implicit, by name, in the rule's order (no `name`); `actions` engine/actions's, with `tset` (engine/tset) and this
//!    module's methods (registry.zig), its outputs below `out/<cell>/<package>/<name>__<digits>/` (engine/analysis's
//!    docs/output-paths.md); `plugins` none;
//! 4. the anon targets it asked for are analysed and its promises run (registry.zig, `run`), and what it returned (a promise's value)
//!    must be a list of providers with a `DefaultInfo`, frozen (engine/analysis's collection.zig, `fromImpl`);
//! 5. each of its rule's `artifact_promise_mappings`, in order, is called with its providers: what it returns fulfils the promise of that
//!    mapping (`fulfil`), refused when it is no artifact (``Resolved promise of the artifact promise was not an artifact (was
//!    `<repr>`)``), and when it is an output not bound;
//! 6. each output it declared must be bound, and its actions become their records (engine/actions); its providers' storable flag is set.
//!
//! **A stored result.** A job whose cache has `results` (engine/job's anon_results.zig binds it to a store, a test to a table) asks it,
//! after steps 1 and 2, for the stored result of the anon target: found, the anon target's analysis does not run. Its providers are
//! those stored, each of its rule's mappings is called with them (step 5), and it has no actions in this job: its outputs were built and
//! stored by the job that analysed it. `Entry.result` is then the digest of the stored record, which an anon target whose attribute is
//! its request reads for its own key. Not found, the anon target is analysed as above. A failure to read the result fails the analysis
//! that asked for it, with the message `results` gives.
//!
//! An anon target whose analysis asks, at any depth, for its own is refused: ``anon target `<key>` asks for its own analysis``. Buck2's
//! graph refuses the cycle too, in its own words. A failure fails the analysis that asked for it.
//!
//! `Cache.analysed` holds each entry analysed, in the order its analysis ended: the job's action list holds their records after its
//! target's own (registry.zig, `finishHook`). `Cache.found` holds each entry whose stored result was found, in the order it was.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const labels = @import("labels");
const analysis = @import("analysis");
const actions = @import("actions");
const tset = @import("tset");
const rule_mod = @import("rule");
const attr = @import("attr.zig");
const registry = @import("registry.zig");
const Value = eval.value.Value;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Rule = rule_mod.spec.Rule;
const Promise = analysis.artifact.Promise;

/// Where a job finds the stored result of an anon target (the file comment).
pub const Results = struct {
    ctx: *anyopaque,
    /// The stored result of `e`, whose requests are each analysed or found by now; null when there is none. A failure is `ev.fail`'s,
    /// with the message it names.
    find: *const fn (ctx: *anyopaque, ev: *Eval, e: *const Entry) Error!?Found,
};

/// A stored result: its providers, and the digest of its record.
pub const Found = struct {
    collection: *const analysis.Collection,
    digest: [32]u8,
};

/// The anon targets of one job.
pub const Cache = struct {
    /// The options of the actions of each anon target's analysis.
    options: actions.Options,
    /// The kinds of host values a store keeps besides engine/analysis's (`Inputs.storable_kinds`).
    storable_kinds: []const analysis.storable.Kind = &.{},
    entries: std.ArrayList(*Entry) = .empty,
    /// Each entry analysed, in the order its analysis ended.
    analysed: std.ArrayList(*Entry) = .empty,
    /// Where the job finds a stored result; null: every anon target is analysed.
    results: ?Results = null,
    /// Each entry whose stored result was found, in order.
    found: std.ArrayList(*Entry) = .empty,

    /// The entry of the anon target of `rule` with the attributes `coerced`, asked for by an analysis whose execution configuration
    /// is `exec`: the one there is, or a new one, not analysed.
    pub fn entry(c: *Cache, ev: *Eval, rule: *const Rule, coerced: attr.Coerced, exec: labels.Configuration) Error!*Entry {
        const a = ev.arena;
        const exec_text = try exec.text(a);
        var id: std.ArrayList(u8) = .empty;
        const name_text = try coerced.name.text(a);
        for ([_][]const u8{ rule.path, rule.name.?, name_text, exec_text, coerced.encoding }) |part| {
            try id.print(a, "{d}:", .{part.len});
            try id.appendSlice(a, part);
        }
        for (c.entries.items) |e| if (std.mem.eql(u8, e.id, id.items)) return e;
        var d: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(id.items, &d, .{});
        const digest = std.fmt.bytesToHex(d, .lower);
        const e = try a.create(Entry);
        e.* = .{
            .rule = rule,
            .coerced = coerced,
            .id = id.items,
            .digest = digest,
            .digits = digest[0..16].*,
            .text = undefined,
            .exec = exec,
        };
        e.text = try std.fmt.allocPrint(a, "{s} (anon: {s}) ({s})", .{ name_text, &e.digits, exec_text });
        const mappings = rule.mappings orelse &.{};
        const promises = try a.alloc(*Promise, mappings.len);
        for (promises, 0..) |*p, i| {
            p.* = try a.create(Promise);
            p.*.* = .{ .id = try std.fmt.allocPrint(a, "{s}#{d}", .{ e.text, i }) };
        }
        e.promises = promises;
        try c.entries.append(a, e);
        return e;
    }

    /// Analyses `e` once (the file comment).
    pub fn analyse(c: *Cache, ev: *Eval, e: *Entry) Error!void {
        switch (e.state) {
            .done => return,
            .running => return ev.fail("anon target `{}` asks for its own analysis", &.{.{ .s = e.text }}),
            .waiting => {},
        }
        e.state = .running;
        // Each request among its attributes was asked for before this one; it is analysed first, here if not yet, and gives its
        // dependency its providers (attr.zig, `Request`).
        for (e.coerced.requests) |q| {
            try c.analyse(ev, q.entry);
            q.dependency.collection = q.entry.collection.?;
        }
        // Each promise artifact among its attributes is fulfilled by now: the anon target that promised it was asked for before this
        // one, so it was analysed first (registry.zig, `run`), or it is the promise of a dependency's analysis, done.
        for (e.coerced.promised) |p| try analysis.artifact.check(ev, p.promise, p.short_path, p.content_based, false);
        const a = ev.arena;
        if (c.results) |res| if (try res.find(res.ctx, ev, e)) |f| {
            try fulfilAll(ev, e, f.collection);
            e.collection = f.collection;
            e.result = f.digest;
            e.state = .done;
            try c.found.append(a, e);
            return;
        };
        const label: labels.ConfiguredLabel = .{ .label = e.coerced.name, .cfg = .{ .name = "<unspecified>" } };
        const outs = try a.create(analysis.Outputs);
        outs.* = try analysis.Outputs.init(a, label);
        outs.owner.text = e.text;
        outs.owner.anon = &e.digits;
        const x = try actions.Actions.make(a, outs, c.options);
        const r = try registry.Registry.make(a, c, try tset.actions(a, e.text, x.value()), e.exec);
        const s = try a.create(eval.value.Struct);
        s.* = .{ .names = e.coerced.names, .values = e.coerced.values };
        const ctx = try analysis.context.makeContext(a, .{
            .label = try analysis.label.make(a, .providers, label),
            .attrs = .{ .structure = s },
            .actions = r.value(),
            .plugins = analysis.context.plugins,
        });
        const called = try eval.call.callValue(ev, e.rule.impl, .{ .positional = &.{ctx} });
        const returned = try r.run(ev, called);
        eval.value.freeze(returned);
        const col = try analysis.collection.fromImpl(ev, returned);
        try analysis.builtin.checkFrozen(ev, col.toValue());
        try fulfilAll(ev, e, col);
        try outs.finish(ev);
        const hook = x.finishHook();
        try hook.call(hook.ctx, ev);
        analysis.storable.mark(@constCast(col), c.storable_kinds);
        e.collection = col;
        e.actions = x;
        e.state = .done;
        try c.analysed.append(a, e);
    }
};

/// Calls each of the mappings of `e`'s rule, in order, with the providers `col`, and fulfils its promise with what it returned (step 5).
fn fulfilAll(ev: *Eval, e: *Entry, col: *const analysis.Collection) Error!void {
    for (e.rule.mappings orelse &.{}, e.promises) |m, p| try fulfil(ev, p, try eval.call.callValue(ev, m.func, .{ .positional = &.{col.toValue()} }));
}

/// Fulfils `p` with the artifact a mapping returned, `v` (the file comment).
fn fulfil(ev: *Eval, p: *Promise, v: Value) Error!void {
    if (analysis.Artifact.fromValue(v) == null) return ev.fail("Resolved promise of the artifact promise was not an artifact (was `{}`)", &.{.{ .v = v }});
    // A promise artifact the implementation was given or asked for is fulfilled by now; an output must be bound.
    const x = (try analysis.artifact.input(ev, v)).?;
    try analysis.artifact.fulfil(ev.arena, p, analysis.artifact.resolvedOf(x).?);
}

/// One anon target of the job.
pub const Entry = struct {
    rule: *const Rule,
    coerced: attr.Coerced,
    /// The bytes that tell it from every other: its rule, name, execution configuration and attributes, each length-prefixed.
    id: []const u8,
    /// The digest of `id`, in hexadecimal: what an anon target whose attribute is this one's request holds of it (attr.zig).
    digest: [64]u8,
    /// The first 16 hexadecimal digits of `digest`.
    digits: [16]u8,
    /// `<name> (anon: <digits>) (<execution configuration>)`: the owner of its outputs and actions.
    text: []const u8,
    exec: labels.Configuration,
    /// The promise of each of its rule's mappings, in order.
    promises: []const *Promise = &.{},
    state: enum { waiting, running, done } = .waiting,
    /// Once analysed or found: its providers; once analysed, its actions (their records).
    collection: ?*const analysis.Collection = null,
    actions: ?*actions.Actions = null,
    /// The digest of its stored result record: once found, or once the job stored the result of its analysis (engine/job's
    /// anon_results.zig). What an anon target whose attribute is its request takes of it into the key its result is stored under.
    result: ?[32]u8 = null,
};
