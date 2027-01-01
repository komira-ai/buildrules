//! The event record (`EVT`, version 1): one thing that happened in a request, stored as the object `requests/<request>/<job>/<seq>`
//! (writer.zig; docs/events.md). A target job writes the events of its job, the client the events of the request.
//!
//! The bytes:
//!
//!     "EVT"  version u8 (1)  time_us uvarint  kind u8  body str
//!
//! `time_us` is the writer's clock, in microseconds since the Unix epoch. The body is the kind's fields, in this order:
//!
//!     1 job_start:      target str  platform str  key (32 bytes)  principal str  trusted bool
//!     2 target_hit:     result (32 bytes)  namespace str
//!     3 action_hit:     action  key (32 bytes)
//!     4 action_start:   action
//!     5 action_end:     action  key (32 bytes)  duration_us uvarint  status
//!     6 failure:        action  status  stdout blob  stderr blob
//!     7 dynamic_round:  round uvarint  steps uvarint  deferred uvarint
//!     8 finish:         outcome u8  label str  result optional digest  ran uvarint  output_count uvarint  output*  message str
//!     9 request_start:  targets uvarint
//!     10 skip:          target str  key optional digest  reason str
//!     11 request_end:   (nothing)
//!
//!     action:   category str  identifier str (empty when the action has none)
//!     status:   1 and the exit code u8, 2 and the signal u8, or 3 (the command ran out of time)
//!     outcome:  1 hit, 2 built, 3 failed, 4 refused, 5 pending
//!     bool:     0 or 1.   optional digest: 0, or 1 and 32 bytes
//!     blob, str, uvarint, output: as in engine/store/ac_record.zig.
//!
//! **Additive.** The body is a string, so a reader steps over a body it does not know: a kind it does not know is `Body.unknown` (its
//! number and its bytes), and bytes after the fields it knows, which a later writer adds at the end of a body, are left unread. So a new
//! kind, or a new field at the end of a kind, needs no new version, and an older reader reads newer records.
//!
//! `encode` writes the one form above; `decode` refuses bytes that are not a record (`DecodeError`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const store = @import("store");
const ac = store.ac_record;

pub const magic = "EVT";
pub const version: u8 = 1;

pub const Digest = ac.Digest;
pub const Blob = ac.Blob;
pub const Output = ac.Output;

/// How a command ended.
pub const Status = union(enum) {
    exited: u8,
    signaled: u8,
    timed_out,
};

/// An action of a target, by its category and its identifier (empty when it has none).
pub const Action = struct {
    category: []const u8,
    identifier: []const u8 = "",
};

/// How a target job ended.
pub const Outcome = enum(u8) {
    /// The result record was under the expected key: nothing ran.
    hit = 1,
    /// The target was built and its record stored.
    built = 2,
    /// A command failed.
    failed = 3,
    /// The job refused the target (`message` says why).
    refused = 4,
    /// The target's dynamic steps have not run: no record was stored.
    pending = 5,
};

/// The job started: the target as the caller named it, the platform (empty when the caller gave none), the key the caller expects, and
/// who runs it.
pub const JobStart = struct {
    target: []const u8,
    platform: []const u8,
    key: Digest,
    principal: []const u8,
    trusted: bool,
};

/// The target's result record was found under the expected key: `result` is its digest, `namespace` where it was found (`shared` or
/// `private/<principal>`).
pub const TargetHit = struct { result: Digest, namespace: []const u8 };

/// An action's cache record was found under its key: the action did not run.
pub const ActionHit = struct { action: Action, key: Digest };

/// An action ended: run (a process in the sandbox, or in-process), under its key, for `duration_us`, with `status`.
pub const ActionEnd = struct {
    action: Action,
    key: Digest,
    duration_us: u64,
    status: Status,
};

/// A command failed: its status, and the blobs of what it wrote to stdout and stderr (its log).
pub const Failure = struct {
    action: Action,
    status: Status,
    stdout: Blob,
    stderr: Blob,
};

/// A round of dynamic steps: `steps` of them waited to run, and `deferred` actions waited for them.
pub const DynamicRound = struct { round: u64, steps: u64, deferred: u64 };

/// The job ended.
pub const Finish = struct {
    outcome: Outcome,
    /// The configured label of the target, once the job loaded it; the target as the caller named it on a hit.
    label: []const u8,
    /// The digest of the result record: of a hit, or of a build.
    result: ?Digest = null,
    /// The actions that ran (the others were cache hits).
    ran: u64 = 0,
    /// The record's outputs, sorted by path.
    outputs: []const Output = &.{},
    /// Why the job refused the target, or what a pending one waits for; empty otherwise.
    message: []const u8 = "",
};

/// The client started a request of `targets` targets.
pub const RequestStart = struct { targets: u64 };

/// The client did not run the job of `target` (its key, when it had one): `reason` says why.
pub const Skip = struct {
    target: []const u8,
    key: ?Digest = null,
    reason: []const u8,
};

/// A kind this reader does not know: its number and the bytes of its body.
pub const Unknown = struct { kind: u8, bytes: []const u8 };

pub const Kind = enum(u8) {
    job_start = 1,
    target_hit = 2,
    action_hit = 3,
    action_start = 4,
    action_end = 5,
    failure = 6,
    dynamic_round = 7,
    finish = 8,
    request_start = 9,
    skip = 10,
    request_end = 11,
    unknown = 0,
};

pub const Body = union(Kind) {
    job_start: JobStart,
    target_hit: TargetHit,
    action_hit: ActionHit,
    action_start: Action,
    action_end: ActionEnd,
    failure: Failure,
    dynamic_round: DynamicRound,
    finish: Finish,
    request_start: RequestStart,
    skip: Skip,
    request_end: void,
    unknown: Unknown,
};

pub const Event = struct {
    /// Microseconds since the Unix epoch, by the writer's clock.
    time_us: u64,
    body: Body,
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Writing.

/// The bytes of `e`, made in `a`. An `unknown` body is written as it was read, under its own number.
pub fn encode(a: Allocator, e: Event) Allocator.Error![]u8 {
    var measure: ac.Out = .{};
    body(&measure, e.body);
    const body_len = measure.len;
    var head: ac.Out = .{};
    header(&head, e, body_len);
    var w: ac.Out = .{ .buf = try a.alloc(u8, head.len + body_len) };
    header(&w, e, body_len);
    body(&w, e.body);
    return w.buf;
}

fn header(w: *ac.Out, e: Event, body_len: usize) void {
    w.bytes(magic);
    w.byte(version);
    w.uvarint(e.time_us);
    w.byte(switch (e.body) {
        .unknown => |u| u.kind,
        else => @intFromEnum(e.body),
    });
    w.uvarint(body_len);
}

fn body(w: *ac.Out, b: Body) void {
    switch (b) {
        .job_start => |x| {
            w.str(x.target);
            w.str(x.platform);
            w.bytes(&x.key);
            w.str(x.principal);
            w.byte(@intFromBool(x.trusted));
        },
        .target_hit => |x| {
            w.bytes(&x.result);
            w.str(x.namespace);
        },
        .action_hit => |x| {
            action(w, x.action);
            w.bytes(&x.key);
        },
        .action_start => |x| action(w, x),
        .action_end => |x| {
            action(w, x.action);
            w.bytes(&x.key);
            w.uvarint(x.duration_us);
            status(w, x.status);
        },
        .failure => |x| {
            action(w, x.action);
            status(w, x.status);
            w.blob(x.stdout);
            w.blob(x.stderr);
        },
        .dynamic_round => |x| {
            w.uvarint(x.round);
            w.uvarint(x.steps);
            w.uvarint(x.deferred);
        },
        .finish => |x| {
            w.byte(@intFromEnum(x.outcome));
            w.str(x.label);
            optional(w, x.result);
            w.uvarint(x.ran);
            w.uvarint(x.outputs.len);
            for (x.outputs) |o| w.output(o);
            w.str(x.message);
        },
        .request_start => |x| w.uvarint(x.targets),
        .skip => |x| {
            w.str(x.target);
            optional(w, x.key);
            w.str(x.reason);
        },
        .request_end => {},
        .unknown => |u| w.bytes(u.bytes),
    }
}

fn action(w: *ac.Out, x: Action) void {
    w.str(x.category);
    w.str(x.identifier);
}

fn status(w: *ac.Out, s: Status) void {
    switch (s) {
        .exited => |c| {
            w.byte(1);
            w.byte(c);
        },
        .signaled => |c| {
            w.byte(2);
            w.byte(c);
        },
        .timed_out => w.byte(3),
    }
}

fn optional(w: *ac.Out, d: ?Digest) void {
    if (d) |x| {
        w.byte(1);
        w.bytes(&x);
    } else w.byte(0);
}

// ---------------------------------------------------------------------------------------------------------------------------------
// Reading.

/// Why bytes are not an event: ac_record.zig's reasons (`BadMagic` when they do not begin with `EVT`, `UnsupportedVersion` for a version
/// other than 1, `Truncated`, `TrailingBytes` after the body, `NonMinimalVarint`, `VarintOverflow`, `UnknownValue` for a status, an
/// outcome or a bool out of its range, and an output's), and the form of a finish's outputs.
pub const DecodeError = ac.DecodeError;

/// The event `bytes` hold, its strings borrowed from `bytes` and its outputs made in `a`.
pub fn decode(a: Allocator, bytes: []const u8) DecodeError!Event {
    var r: ac.In = .{ .bytes = bytes };
    if (!std.mem.eql(u8, try r.take(magic.len), magic)) return error.BadMagic;
    if (try r.byte() != version) return error.UnsupportedVersion;
    const time_us = try r.uvarint();
    const kind = try r.byte();
    const rest = try r.str();
    if (r.at != bytes.len) return error.TrailingBytes;
    var b: ac.In = .{ .bytes = rest };
    const k = std.meta.intToEnum(Kind, kind) catch Kind.unknown;
    const got: Body = switch (k) {
        .unknown => .{ .unknown = .{ .kind = kind, .bytes = rest } },
        .job_start => .{ .job_start = .{
            .target = try b.str(),
            .platform = try b.str(),
            .key = try b.digest(),
            .principal = try b.str(),
            .trusted = try boolean(&b),
        } },
        .target_hit => .{ .target_hit = .{ .result = try b.digest(), .namespace = try b.str() } },
        .action_hit => .{ .action_hit = .{ .action = try readAction(&b), .key = try b.digest() } },
        .action_start => .{ .action_start = try readAction(&b) },
        .action_end => .{ .action_end = .{
            .action = try readAction(&b),
            .key = try b.digest(),
            .duration_us = try b.uvarint(),
            .status = try readStatus(&b),
        } },
        .failure => .{ .failure = .{
            .action = try readAction(&b),
            .status = try readStatus(&b),
            .stdout = try b.blob(),
            .stderr = try b.blob(),
        } },
        .dynamic_round => .{ .dynamic_round = .{ .round = try b.uvarint(), .steps = try b.uvarint(), .deferred = try b.uvarint() } },
        .finish => .{ .finish = try readFinish(a, &b) },
        .request_start => .{ .request_start = .{ .targets = try b.uvarint() } },
        .skip => .{ .skip = .{ .target = try b.str(), .key = try readOptional(&b), .reason = try b.str() } },
        .request_end => .request_end,
    };
    return .{ .time_us = time_us, .body = got };
}

fn readFinish(a: Allocator, b: *ac.In) DecodeError!Finish {
    const outcome = std.meta.intToEnum(Outcome, try b.byte()) catch return error.UnknownValue;
    const label = try b.str();
    const result = try readOptional(b);
    const ran = try b.uvarint();
    const outputs = try a.alloc(Output, try b.count());
    for (outputs) |*o| o.* = try b.output();
    try ac.checkOutputs(outputs);
    return .{ .outcome = outcome, .label = label, .result = result, .ran = ran, .outputs = outputs, .message = try b.str() };
}

fn readAction(b: *ac.In) DecodeError!Action {
    return .{ .category = try b.str(), .identifier = try b.str() };
}

fn readStatus(b: *ac.In) DecodeError!Status {
    return switch (try b.byte()) {
        1 => .{ .exited = try b.byte() },
        2 => .{ .signaled = try b.byte() },
        3 => .timed_out,
        else => error.UnknownValue,
    };
}

fn readOptional(b: *ac.In) DecodeError!?Digest {
    return switch (try b.byte()) {
        0 => null,
        1 => try b.digest(),
        else => error.UnknownValue,
    };
}

fn boolean(b: *ac.In) DecodeError!bool {
    return switch (try b.byte()) {
        0 => false,
        1 => true,
        else => error.UnknownValue,
    };
}

/// The name of `x`: its category, and its identifier after a space when it has one; made in `a`.
pub fn actionName(a: Allocator, x: Action) Allocator.Error![]const u8 {
    if (x.identifier.len == 0) return x.category;
    return std.fmt.allocPrint(a, "{s} {s}", .{ x.category, x.identifier });
}
