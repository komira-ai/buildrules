//! The stored results of the anon targets of one job (docs/design/cargo-units.md, section 3.7, question 7): engine/anon's `Results` bound to
//! a store, so that a job finds the result of an anon target another job built and does not analyse it; and the result of an anon target
//! the job analysed and built, written under its key. It is the per-crate cache of docs/why.md, section 5.3, as a key and not a target
//! name: the key holds no anon target's name (engine/key's anon_key.zig), so equal units that two members ask for under any name are one
//! result.
//!
//! **Finding** (`results`). Before the job analyses an anon target, `find` makes its key. A predicted key is not looked up: a request
//! among its attributes was analysed in this job and is not stored yet. A final key is looked up from the job's namespace (engine/store's
//! records.zig: a private namespace, then the shared one; or the shared one alone). On a hit the providers are read from the bytes of the
//! record's providers' blob by `Providers`, and the anon target is not analysed (engine/anon's cache.zig). A miss is analysed.
//!
//! **Storing** (`put`), once the anon target's actions ran (executor.zig gives each one's key and outputs): its providers and the records of
//! its actions in the provider format (engine/store's provider_values.zig), stored as a blob; then the target result record (`TRR`,
//! engine/store's tr_record.zig) under its key: that blob, its outputs, its action keys and the validity set of its key. The job calls it
//! for its anon targets in the order their analyses ended (`Cache.analysed`): a request ends before the anon target that names it, so that
//! one's key is final once the request is stored. It sets `Entry.result` to the digest of the record under the key: the one it wrote, or
//! the one it found already there, which stays (the first of two jobs that store one key gives the result). A record already there that a
//! lookup does not take (a blob it names is gone) stays too, since every write is create-only: then no usable record is under the key,
//! `Stored.digest` and `Entry.result` stay null, and the key of an anon target that names this one stays predicted, so nothing is stored
//! under a key no later job makes.
//!
//! **Providers.** The store keeps providers as the bytes of the provider format; `Providers` makes the values of an analysis from them in
//! the job's session. The job hands it in, as it hands engine/analyze the stored providers of a target's dependencies.
//!
//! Failures, each naming the anon target:
//!
//! | where | what |
//! |---|---|
//! | `find`, the key | the analysis fails with anon_key.zig's message |
//! | `find`, the store or `Providers` | the analysis fails: ``anon target `<anon target>`: its stored result `<key>` could not be read: <error>`` (a record not of its form, of another key, a blob not its bytes, an error of the store or of `Providers`) |
//! | `put` | `error.KeyFailed` with anon_key.zig's message; `error.PredictedKey`, ``anon target `<anon target>`: its key is predicted: a reference among its attributes has no stored result``; `error.Unstorable`, with provider_values.zig's refusal; `error.NotAnalysed` for an anon target whose result was found; and errors of the store and of the record's form (engine/store), unchanged |

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const anon = @import("anon");
const key = @import("key");
const store = @import("store");
const records = store.records;
const tr = store.tr_record;
const provider_values = store.provider_values;
const Eval = eval.interp.Eval;

pub const Digest = tr.Digest;
pub const Blob = tr.Blob;
pub const Output = tr.Output;
pub const Namespace = records.Namespace;

/// Where the job makes the providers of a stored analysis from their bytes (the file comment).
pub const Providers = struct {
    ctx: *anyopaque,
    /// The providers the bytes of the provider format `bytes` hold, made in `ev`'s session.
    read: *const fn (ctx: *anyopaque, ev: *Eval, bytes: []const u8) anyerror!*const analysis.Collection,
};

/// What `put` stored: whether it wrote the record or found one under the key, the digest of the record a lookup of the key takes (null when
/// the one found there is not taken: the file comment), and the blob of the providers it wrote.
pub const Stored = struct {
    put: records.Put,
    digest: ?Digest,
    providers: Blob,
};

/// Why `put` refused: the message, made in the allocator it was given.
pub const Failure = struct { message: []const u8 = "" };

/// The stored results of the anon targets of one job: its cache's (`cache`), in `store`, read from and written to `namespace`. It does not
/// move once the cache has its `results`.
pub const AnonResults = struct {
    store: ObjectStore,
    namespace: Namespace,
    /// What every key of the build shares.
    context: key.Context,
    cache: *const anon.Cache,
    /// The digests of the records the providers of the job's dependencies were read from.
    deps: key.anon_key.DepResults,
    providers: Providers,

    /// The `results` of the job's cache.
    pub fn results(r: *AnonResults) anon.Results {
        return .{ .ctx = r, .find = find };
    }

    fn find(ctx: *anyopaque, ev: *Eval, e: *const anon.Entry) eval.interp.Error!?anon.Found {
        const r: *AnonResults = @ptrCast(@alignCast(ctx));
        var kf: key.Failure = .{};
        const k = key.anon_key.of(ev.arena, r.context, r.cache, e, r.deps, &kf) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            error.KeyFailed => ev.fail("{}", &.{.{ .s = kf.message }}),
        };
        if (!k.key.final) return null;
        return r.lookup(ev, k.key) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            const hex = std.fmt.bytesToHex(k.key.digest, .lower);
            return ev.fail("anon target `{}`: its stored result `{}` could not be read: {}", &.{ .{ .s = e.text }, .{ .s = &hex }, .{ .s = @errorName(err) } });
        };
    }

    fn lookup(r: *AnonResults, ev: *Eval, k: key.Key) anyerror!?anon.Found {
        const a = ev.arena;
        const hit = try records.get_target_result(a, r.store, r.namespace, k) orelse return null;
        // The lookup found the providers' blob held, so a store that lost it since gives nothing: that is a miss too.
        const bytes = try records.get_blob(a, r.store, hit.record.providers) orelse return null;
        return .{ .collection = try r.providers.read(r.providers.ctx, ev, bytes), .digest = hit.digest };
    }

    /// Stores the result of `e`, an anon target the job analysed, once its actions ran: `outputs`, each of its actions' outputs, and
    /// `actions`, each one's key (the file comment). Made in `a`. On `error.KeyFailed`, `error.PredictedKey` and `error.Unstorable`,
    /// `failure` says why.
    pub fn put(r: *AnonResults, a: Allocator, e: *anon.Entry, outputs: []const Output, actions: []const Digest, failure: *Failure) anyerror!Stored {
        const x = e.actions orelse return error.NotAnalysed;
        var kf: key.Failure = .{};
        const k = key.anon_key.of(a, r.context, r.cache, e, r.deps, &kf) catch |err| {
            failure.message = kf.message;
            return err;
        };
        if (!k.key.final) {
            failure.message = try std.fmt.allocPrint(a, "anon target `{s}`: its key is predicted: a reference among its attributes has no stored result", .{e.text});
            return error.PredictedKey;
        }
        var refusal: provider_values.Refusal = .{};
        const bytes = provider_values.write(a, .{
            .providers = e.collection.?,
            .actions = x.records,
            .rule = .{ .module = e.rule.path, .name = e.rule.name.? },
        }, &refusal) catch |err| {
            failure.message = refusal.message;
            return err;
        };
        const blob = try records.put_blob(r.store, bytes);
        const rec: tr.Record = .{
            .key = k.key.digest,
            .providers = blob,
            .outputs = try sortedOutputs(a, outputs),
            .actions = try sortedKeys(a, actions),
            .tests = &.{},
            .validity = k.validity,
            .engine = r.context.engine,
        };
        const did = try records.put_target_result(a, r.store, r.namespace, k.key, rec);
        const digest: ?Digest = switch (did) {
            .written => tr.digestOf(try tr.encode(a, rec)),
            .existed => if (try records.get_target_result(a, r.store, r.namespace, k.key)) |hit| hit.digest else null,
        };
        e.result = digest;
        return .{ .put = did, .digest = digest, .providers = blob };
    }
};

/// `outputs`, sorted by path, made in `a`.
fn sortedOutputs(a: Allocator, outputs: []const Output) Allocator.Error![]const Output {
    const out = try a.dupe(Output, outputs);
    std.mem.sort(Output, out, {}, struct {
        fn less(_: void, x: Output, y: Output) bool {
            return std.mem.lessThan(u8, x.path, y.path);
        }
    }.less);
    return out;
}

/// `keys`, sorted, each once, made in `a`: two actions of one key are one action.
fn sortedKeys(a: Allocator, keys: []const Digest) Allocator.Error![]const Digest {
    const out = try a.dupe(Digest, keys);
    std.mem.sort(Digest, out, {}, struct {
        fn less(_: void, x: Digest, y: Digest) bool {
            return std.mem.lessThan(u8, &x, &y);
        }
    }.less);
    var n: usize = 0;
    for (out) |d| {
        if (n != 0 and std.mem.eql(u8, &out[n - 1], &d)) continue;
        out[n] = d;
        n += 1;
    }
    return out[0..n];
}
