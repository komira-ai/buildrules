//! `farm connect`: waits, for a bounded time, until the farm answers on its port, then writes the buckconfig that sends a build there.
//!
//!     farm connect --address <url> --instance <name> --properties <set> --out <file> --summary <file> [--tls true|false] [--wait-minutes N]
//!
//! The farm-connect action (.github/actions/farm-connect) runs it right after the job joined the farm's network. Every value is checked
//! first: an empty one (a fork's job gets no repository variables) or one with a line break is refused, because a buckconfig without the farm
//! makes buck2 build on the runner. Its address is masked in the job log (`::add-mask::`) before anything else is printed. Then the farm is
//! probed (wait.zig) every 5 seconds for `--wait-minutes` (20 by default): a connection to the farm can be gone for minutes at a time, and a
//! job that gave up after one minute had to be re-run by hand. When the farm answered after a wait, the job summary says how long. When it
//! does not answer within the limit, nothing is written and the step fails saying so.
//!
//! The buckconfig goes to `--out`, which must not exist yet (it is the checkout's `.buckconfig.local`, which overrides the repository's
//! `.buckconfig`): the remote-execution addresses, instance name and `tls`, the worker property set under `[buildrules_re]`, and three keys for
//! a slow connection to the farm (`execution_concurrency_limit`, and `grpc_keepalive_timeout_secs = 60` with
//! `max_concurrent_uploads_per_action = 4`, so a PING queued behind upload data is not taken for a dead connection).
const std = @import("std");
const wait = @import("wait.zig");
const args_mod = @import("args.zig");
const say = @import("say.zig").say;

pub const usage = "usage: farm connect --address <url> --instance <name> --properties <set> --out <file> --summary <file> [--tls true|false] [--wait-minutes N]\n";

/// What `farm connect` reads from its command line.
pub const Options = struct {
    address: []const u8,
    instance: []const u8,
    properties: []const u8,
    tls: []const u8,
    out: []const u8,
    summary: []const u8,
    wait_ms: u64,
};

/// The wait for the farm, given its host and port: the real one probes it (farm.zig), the tests' return what the case needs.
pub const Waiter = struct {
    ctx: *anyopaque,
    wait_fn: *const fn (ctx: *anyopaque, target: wait.HostPort, limit_ms: u64, log: *std.Io.Writer) anyerror!wait.Waited,

    pub fn untilAnswers(self: Waiter, target: wait.HostPort, limit_ms: u64, log: *std.Io.Writer) !wait.Waited {
        return self.wait_fn(self.ctx, target, limit_ms, log);
    }
};

pub const flags = [_][]const u8{ "address", "instance", "properties", "tls", "out", "summary", "wait-minutes" };

/// The options of `args`, or null after the reason and the usage are on `w`.
pub fn parse(args: []const []const u8, w: *std.Io.Writer) ?Options {
    const o = options(args, w);
    if (o == null) say(w, &.{usage});
    return o;
}

fn options(args: []const []const u8, w: *std.Io.Writer) ?Options {
    var got = args_mod.Flags(flags.len).init(&flags);
    if (!got.parse(args, w)) return null;
    const required = [_][]const u8{ "address", "instance", "properties", "out", "summary" };
    var missing = false;
    for (required) |name| {
        if (got.get(name) == null) {
            say(w, &.{ "farm connect: --", name, " is required\n" });
            missing = true;
        }
    }
    if (missing) return null;
    return .{
        .address = got.get("address").?,
        .instance = got.get("instance").?,
        .properties = got.get("properties").?,
        .tls = got.get("tls") orelse "false",
        .out = got.get("out").?,
        .summary = got.get("summary").?,
        .wait_ms = args_mod.waitMs(got.get("wait-minutes"), "farm connect", w) orelse return null,
    };
}

/// Why the values cannot make a buckconfig, or null when they can.
pub fn refusal(o: Options) ?[]const u8 {
    const values = [_][]const u8{ o.address, o.instance, o.properties };
    for (values) |v| {
        if (v.len == 0) return "the farm's address, instance name or worker property set is empty (a job of a fork's pull request gets no repository variables); refusing, because buck2 would build on the runner instead of the farm";
    }
    const lines = [_][]const u8{ o.address, o.instance, o.properties, o.tls };
    for (lines) |v| {
        if (std.mem.indexOfAny(u8, v, "\r\n") != null) return "a value holds a line break; each value must be one line of the buckconfig";
    }
    if (!std.mem.eql(u8, o.tls, "true") and !std.mem.eql(u8, o.tls, "false")) return "--tls is neither true nor false";
    if (wait.hostPort(o.address) == null) return "the farm's address has no host and port (host:port, after an optional scheme)";
    return null;
}

/// The buckconfig that sends a build to the farm.
pub fn config(a: std.mem.Allocator, o: Options) ![]u8 {
    return std.fmt.allocPrint(a,
        \\# Written by `farm connect` (buildrules, tools/farm): the farm this job builds on.
        \\[buck2_re_client]
        \\  engine_address = {s}
        \\  action_cache_address = {s}
        \\  cas_address = {s}
        \\  instance_name = {s}
        \\  tls = {s}
        \\  execution_concurrency_limit = 256
        \\  grpc_keepalive_timeout_secs = 60
        \\  max_concurrent_uploads_per_action = 4
        \\[buildrules_re]
        \\  linux_x86_64_properties = {s}
        \\
    , .{ o.address, o.address, o.address, o.instance, o.tls, o.properties });
}

/// Appends `line` (one line, with its newline) to the file at `path` in one write, creating the file if needed.
pub fn appendLine(path: []const u8, line: []const u8) !void {
    const fd = try std.posix.openat(std.fs.cwd().fd, path, .{ .ACCMODE = .WRONLY, .CREAT = true, .APPEND = true, .CLOEXEC = true }, 0o644);
    const f = std.fs.File{ .handle = fd };
    defer f.close();
    return f.writeAll(line);
}

/// `farm connect <args>`: the header says what it does. `out` is the job log (stdout), `w` gets the errors (stderr). 0 when the buckconfig
/// is written, 1 when the farm did not answer or a value is refused, 2 for a wrong command line or a file that cannot be written.
pub fn main(a: std.mem.Allocator, args: []const []const u8, waiter: Waiter, out: *std.Io.Writer, w: *std.Io.Writer) !u8 {
    const o = parse(args, w) orelse return 2;
    // The logs of a public repository are public: the farm's address is masked before anything could print it.
    if (o.address.len > 0 and std.mem.indexOfAny(u8, o.address, "\r\n") == null) {
        say(out, &.{ "::add-mask::", o.address, "\n" });
        if (wait.hostPort(o.address)) |hp| say(out, &.{ "::add-mask::", hp.host, "\n" });
    }
    if (refusal(o)) |why| {
        say(w, &.{ "::error title=farm connect::", why, "\n" });
        return 1;
    }
    if (std.fs.cwd().access(o.out, .{})) |_| {
        say(w, &.{ "farm connect: ", o.out, " exists already; it is written here and nowhere else, so nothing of the farm's is mixed with another configuration\n" });
        return 2;
    } else |_| {}

    var took: [32]u8 = undefined;
    switch (try waiter.untilAnswers(wait.hostPort(o.address).?, o.wait_ms, out)) {
        .gave_up => |spent| {
            say(w, &.{ "::error title=farm connect::the farm did not answer on its port within ", wait.duration(&took, spent), " of joining its network. Not building: with no farm buck2 would build on this runner. Look at whether the farm is up, the network policy between this job and the farm, and the trust of this job's token.\n" });
            return 1;
        },
        .answered => |spent| {
            const text = try config(a, o);
            defer a.free(text);
            std.fs.cwd().writeFile(.{ .sub_path = o.out, .data = text, .flags = .{ .exclusive = true } }) catch |e| {
                say(w, &.{ "farm connect: cannot write ", o.out, ": ", @errorName(e), "\n" });
                return 2;
            };
            if (spent >= std.time.ms_per_s) {
                const line = try std.mem.concat(a, u8, &.{ "farm connect: the farm answered after a wait of ", wait.duration(&took, spent), " (the connection to it was down when the job joined its network)\n" });
                defer a.free(line);
                appendLine(o.summary, line) catch |e| {
                    say(w, &.{ "farm connect: cannot write the job summary ", o.summary, ": ", @errorName(e), "\n" });
                    return 2;
                };
                say(out, &.{line});
            }
            say(out, &.{ "farm connect: the farm answers; wrote ", o.out, "\n" });
            return 0;
        },
    }
}
