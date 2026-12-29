//! The test runner (`run`): the tests a request selects (selection.zig), each run once as an action of its own, or its result found.
//! docs/test-runner.md says what the runner keeps and why.
//!
//! For each test, in the order the selection gives:
//!
//! 1. **Read.** Its `ExternalRunnerTestInfo` is read (spec.zig): the command and the environment rendered into the record of a `run` of
//!    category `test`, its timeout, and what the runner refuses.
//! 2. **Inputs.** Each artifact the command names is laid out as the target job lays out an action's (engine/job's action_inputs.zig): a
//!    source stored from the tree, an output from the result records the caller gave for the test (`Node.outputs`).
//! 3. **Key.** The test key (`testKey`): the test target's key, the action key of the record (engine/key's action key: the command, the
//!    environment, each input's path, mode and digest, the platform), the timeout, and the value of the config key `rerun`.
//! 4. **Lookup.** The action cache record `ac/<test key>` is looked up in the namespaces who runs the request reads: when it is there and
//!    the store holds its blobs, its test result record (`TST1`, test_record.zig) is the result, and no process runs.
//! 5. **Run.** Else the command runs once in the sandbox the caller hands in, with the timeout; the sandbox kills every process of the run
//!    when the time passes (engine/sandbox) and says `timed_out`. Its stdout and stderr are stored as blobs, the result record made from
//!    how it ended (`pass`, `fail`, `timeout`, `skip`), its duration and those blobs, and stored as a blob; then an action cache record under
//!    the test key, whose one output, `test.tst`, is that blob, is written create-only to the namespace of who runs the request. A record
//!    another runner wrote first stays, and it is the result.
//!
//! Every status is written, so a second run at the same key finds it, a failure too: a new value of `rerun` makes a new key and runs the
//! tests again. A trusted runner writes the shared namespace; any other writes the private namespace of its principal, so an untrusted
//! request never writes a result, a pass or another, that a shared lookup finds.
//!
//! The request **fails** when a test failed, ran out of time or was refused (`Report.ok`). A test refused (its type, its labels, its
//! inputs, what spec.zig refuses) does not stop the others; a refused selection (selection.zig) runs no test.
//!
//! **Events.** Given a stream (`Inputs.events`), each test writes the events of an action of category `test`, its identifier the test's
//! label: found (`action_hit`), or started and ended (`action_end`, with how this run's command ended), then a `failure` carrying the
//! log's digests when the result failed or ran out of time. The result is the stored record, another runner's when it wrote first, so
//! the `failure` names that record's status and log.
//!
//! **Errors.** An error of the sandbox is `error.SandboxFailed` (its `error.OutOfMemory` is `error.OutOfMemory`), `Failure.test_label`
//! naming the test; a record under a test key that is not a test's is `error.NotATestRecord`; any other error but `error.OutOfMemory` is
//! the store's, unchanged.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const graph = @import("buck2_graph").graph;
const ObjectStore = graph.ObjectStore;
const tree = @import("tree");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const record = @import("actions").record;
const action_key = @import("key").action_key;
const store = @import("store");
const ac = store.ac_record;
const records = store.records;
const job = @import("job");
const executor = job.executor;
const action_inputs = job.action_inputs;
const events = @import("events");
const evt = events.record;
const spec = @import("spec.zig");
const select = @import("selection.zig");
const tst = @import("test_record.zig");

pub const Digest = ac.Digest;
pub const Who = job.target_job.Who;
pub const Namespace = records.Namespace;
pub const Node = select.Node;

/// The path of the one output of a test's action cache record: the blob of its test result record.
pub const result_path = "test.tst";

/// The name of the config key whose value is in every test key.
pub const rerun_key = "rerun";

pub const Inputs = struct {
    store: ObjectStore,
    who: Who,
    sandbox: executor.Sandbox,
    /// The repository, for the sources a command names.
    tree: tree.Tree,
    /// The cells of the repository.
    resolver: *const labels.Resolver,
    /// The built targets of the request.
    graph: select.Graph,
    filter: select.Filter = .{},
    /// The timeout of a test whose labels give none (`--timeout`); null: none.
    timeout_seconds: ?u32 = null,
    /// The value of the config key `rerun` (`rerunOf`).
    rerun: []const u8 = "",
    /// The properties of the execution platform, as its executor reports them: in each test key.
    platform_properties: []const record.Pair = &.{},
    events: ?*events.Writer = null,
};

/// A test run, or its record found.
pub const Done = struct {
    /// The test key.
    key: Digest,
    record: tst.Record,
    /// Whether its command ran in this request (false: its record was found).
    ran: bool,
    /// The namespace its record is in.
    namespace: Namespace,
};

pub const Result = struct {
    /// The test's configured label.
    label: []const u8,
    outcome: union(enum) {
        done: Done,
        /// Why the test did not run: the message names it.
        refused: []const u8,
    },

    /// Whether the test lets the request pass: it passed or skipped itself.
    pub fn ok(r: Result) bool {
        return switch (r.outcome) {
            .done => |d| d.record.status == .pass or d.record.status == .skip,
            .refused => false,
        };
    }
};

pub const Report = struct {
    /// One for each test selected, in the selection's order.
    results: []const Result,

    /// Whether the request passes: every test passed or skipped itself.
    pub fn ok(r: Report) bool {
        for (r.results) |x| if (!x.ok()) return false;
        return true;
    }

    /// How many tests ran a process.
    pub fn ran(r: Report) usize {
        var n: usize = 0;
        for (r.results) |x| {
            if (x.outcome == .done and x.outcome.done.ran) n += 1;
        }
        return n;
    }
};

pub const Outcome = union(enum) {
    report: Report,
    /// The selection was refused (selection.zig): no test ran.
    refused: []const u8,
};

/// The test an error happened in.
pub const Failure = struct { test_label: []const u8 = "" };

/// Runs the tests `requested` select (the file comment). Everything is made in `a`, an arena that outlives the outcome.
pub fn run(a: Allocator, in: Inputs, requested: []const []const u8, failure: *Failure) anyerror!Outcome {
    failure.* = .{};
    var sr: select.Refusal = .{};
    const tests = select.select(a, in.graph, requested, in.filter, &sr) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return .{ .refused = sr.message },
    };
    const ev = try spec.evaluator(a);
    const results = try a.alloc(Result, tests.len);
    for (tests, results) |n, *r| {
        failure.test_label = n.label;
        r.* = .{ .label = n.label, .outcome = try runOne(a, in, ev, n) };
    }
    failure.* = .{};
    return .{ .report = .{ .results = results } };
}

const Outcome1 = @FieldType(Result, "outcome");

fn refused(a: Allocator, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome1 {
    return .{ .refused = try std.fmt.allocPrint(a, fmt, args) };
}

/// Steps 1 to 5 of the file comment for the test `n`.
fn runOne(a: Allocator, in: Inputs, ev: *@import("starlark_eval").interp.Eval, n: Node) anyerror!Outcome1 {
    var sr: spec.Refusal = .{};
    const sp = spec.read(a, ev, n.label, n.testInfo().?, spec.resolverOf(in.resolver), in.timeout_seconds, &sr) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return .{ .refused = sr.message },
    };
    const src: action_inputs.Sources = .{ .tree = in.tree, .resolver = in.resolver, .store = in.store, .actions = &.{}, .done = &.{}, .deps = n.outputs };
    var ir: action_inputs.Refusal = .{};
    const inputs = action_inputs.resolve(a, src, sp.record, &ir) catch |e| switch (e) {
        error.InputRefused => return refused(a, "`{s}`: an input of its command: {s}", .{ n.label, ir.message }),
        else => return e,
    };
    var ef: executor.Failure = .{};
    const ak = executor.keyOf(a, .{ .record = sp.record, .inputs = inputs, .platform = in.platform_properties }, &ef) catch |e| {
        if (e == error.OutOfMemory) return error.OutOfMemory;
        return refused(a, "`{s}`: its command cannot be keyed: {s} `{s}`", .{ n.label, @errorName(e), ef.path });
    };
    const key = testKey(n.key, ak.digest, sp.timeout_seconds, in.rerun);
    const act: evt.Action = .{ .category = spec.category, .identifier = n.label };
    const ns = in.who.namespace();
    if (try found(a, in.store, ns, key)) |d| {
        try emit(a, in.events, .{ .action_hit = .{ .action = act, .key = key } });
        return .{ .done = d };
    }
    if (try firstMissing(a, in.store, inputs)) |path| return refused(a, "`{s}`: the store lacks the input `{s}` of its command", .{ n.label, path });

    try emit(a, in.events, .{ .action_start = act });
    const run_ = sp.record.payload.run;
    const done = in.sandbox.run(a, .{
        .argv = run_.arguments,
        .env = run_.env,
        .inputs = inputs,
        .tools = &.{},
        .outputs = &.{},
        .timeout_seconds = sp.timeout_seconds,
    }) catch |e| return if (e == error.OutOfMemory) e else error.SandboxFailed;
    const end = endOf(done.status);
    const rec: tst.Record = .{
        .key = key,
        .status = end.status(),
        .end = end,
        .duration_us = done.duration_us,
        .stdout = try records.put_blob(in.store, done.stdout),
        .stderr = try records.put_blob(in.store, done.stderr),
    };
    const result = try records.put_blob(in.store, try tst.encode(a, rec));
    const outputs = try a.dupe(ac.Output, &.{.{ .path = result_path, .what = .{ .file = .{ .mode = 0o644, .blob = result } } }});
    const put = try records.put_ac(a, in.store, ns, .{
        .key = key,
        .outputs = outputs,
        .exit_code = if (end == .exited) end.exited else -1,
        .stdout = rec.stdout,
        .stderr = rec.stderr,
        .duration_us = rec.duration_us,
    });
    var d: Done = .{ .key = key, .record = rec, .ran = true, .namespace = ns };
    // Another runner wrote a record under the key first: it is the result.
    if (put == .existed) {
        if (try found(a, in.store, ns, key)) |first| {
            d.record = first.record;
            d.namespace = first.namespace;
        }
    }
    try emit(a, in.events, .{ .action_end = .{ .action = act, .key = key, .duration_us = rec.duration_us, .status = statusOf(end) } });
    const r = d.record;
    if (r.status == .fail or r.status == .timeout)
        try emit(a, in.events, .{ .failure = .{ .action = act, .status = statusOf(r.end), .stdout = r.stdout, .stderr = r.stderr } });
    return .{ .done = d };
}

/// The test result found under `key` from `ns`, or null on a miss: no namespace the lookup reads holds a record of `key` whose blobs
/// the store holds. A record whose one output is not a test result record of `key` is `error.NotATestRecord`.
fn found(a: Allocator, s: ObjectStore, ns: Namespace, key: Digest) anyerror!?Done {
    const hit = try records.get_ac(a, s, ns, .{ .digest = key }) orelse return null;
    const outs = hit.record.outputs;
    if (outs.len != 1 or !std.mem.eql(u8, outs[0].path, result_path) or outs[0].what != .file) return error.NotATestRecord;
    // The lookup found the blob held; a store that lost it since gives no record.
    const bytes = try records.get_blob(a, s, outs[0].what.file.blob) orelse return error.NotATestRecord;
    const r = tst.decode(bytes) catch return error.NotATestRecord;
    if (!std.mem.eql(u8, &r.key, &key)) return error.NotATestRecord;
    return .{ .key = key, .record = r, .ran = false, .namespace = hit.namespace };
}

/// The path of the first input whose objects the store lacks, or null.
fn firstMissing(a: Allocator, s: ObjectStore, inputs: []const executor.Input) anyerror!?[]const u8 {
    const held = try a.alloc(ac.Output, inputs.len);
    for (inputs, held) |in, *o| o.* = .{ .path = in.path, .what = switch (in.what) {
        .file => |b| .{ .file = .{ .mode = in.mode, .blob = b } },
        .directory => |d| .{ .directory = d },
        .symlink => |t| .{ .symlink = t },
    } };
    const missing = try ac.outputs_missing(a, s, held);
    return if (missing.len == 0) null else missing[0].path;
}

fn endOf(s: executor.Status) tst.End {
    return switch (s) {
        .exited => |c| .{ .exited = c },
        .signaled => |c| .{ .signaled = c },
        .timed_out => .timed_out,
    };
}

fn statusOf(e: tst.End) evt.Status {
    return switch (e) {
        .exited => |c| .{ .exited = c },
        .signaled => |c| .{ .signaled = c },
        .timed_out => .timed_out,
    };
}

fn emit(a: Allocator, w: ?*events.Writer, b: evt.Body) anyerror!void {
    const x = w orelse return;
    try x.emit(a, b);
}

/// The test key of the test whose target has the key `target`, whose command has the action key `action`, with the timeout `timeout`
/// and the value `rerun` of the config key `rerun`: the SHA-256 of `buildrules-test-key-1`, a byte 0, the two keys, a byte 1 and the
/// timeout as 4 bytes little-endian (a byte 0 alone for none), and the length of `rerun` as 8 bytes little-endian followed by its bytes
/// (docs/test-runner.md, "The test key").
pub fn testKey(target: Digest, action: Digest, timeout: ?u32, rerun: []const u8) Digest {
    var h = Sha256.init(.{});
    h.update("buildrules-test-key-1\x00");
    h.update(&target);
    h.update(&action);
    if (timeout) |s| {
        var b: [5]u8 = .{ 1, 0, 0, 0, 0 };
        std.mem.writeInt(u32, b[1..5], s, .little);
        h.update(&b);
    } else h.update(&.{0});
    var n: [8]u8 = undefined;
    std.mem.writeInt(u64, &n, rerun.len, .little);
    h.update(&n);
    h.update(rerun);
    return h.finalResult();
}

/// Why the value of `rerun` cannot be read.
pub const RerunError = error{
    /// A value was given, and RULES.toml does not declare `rerun`.
    Undeclared,
    /// RULES.toml declares `rerun` of a type other than `string`.
    NotAString,
};

/// The value of the config key `rerun` a test key takes: `given` (what the request sets it to) when there is one, else the default
/// RULES.toml declares; empty when RULES.toml does not declare the key and nothing was given. A given value needs the key declared, and
/// the key is a string.
pub fn rerunOf(rules: *const rules_toml.Rules, given: ?[]const u8) RerunError![]const u8 {
    for (rules.config) |c| {
        if (!std.mem.eql(u8, c.name, rerun_key)) continue;
        if (c.type != .string) return error.NotAString;
        return given orelse c.default.string;
    }
    return if (given == null) "" else error.Undeclared;
}
