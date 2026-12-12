//! The query commands `deps`, `rdeps`, `owners`, `targets`, `uquery` and `affected` (the engine's `query` module, engine/query/command.zig):
//! this file opens the object store the graph is read from, and hands it to the command with the context's directory as the tree `affected`
//! asks whether each path is in. The store is named by `--store DIR` (a directory store,
//! opened under the context's directory) or by `--endpoint URL --bucket NAME` (an S3 front, over HTTP); exactly one of the two is given.
//! Requests to the front are signed when `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` are both set (with `AWS_REGION` when it is set),
//! and go anonymous otherwise. Every other argument is the command's own.
//!
//! `targets --json` with no store is the engine's `rule` module instead (engine/rule/targets.zig): the build files of the context's
//! directory are evaluated, and each target of the patterns is printed as `buck2 targets --json --output-all-attributes` prints it.

const std = @import("std");
const bg = @import("buck2_graph");
const query = @import("query");
const rule = @import("rule");
const command = query.command;
const Allocator = std.mem.Allocator;

pub const exit_fail = command.exit_fail;
pub const exit_usage = command.exit_usage;

pub const Io = struct {
    gpa: Allocator,
    /// The directory a relative `--store` is under, and the root of the repository the command reads relative paths from.
    dir: std.fs.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
};

/// Looks up an environment variable: null when it is not set.
pub const Env = *const fn (name: []const u8) ?[]const u8;

/// The environment of this process.
pub fn processEnv(name: []const u8) ?[]const u8 {
    return std.posix.getenv(name);
}

/// Runs command `verb` (one of `command.verbs`) with its arguments, the store flags among them, in this process's environment.
pub fn run(io: Io, verb: []const u8, argv: []const []const u8) u8 {
    return runWith(io, processEnv, verb, argv);
}

/// Writes `parts` to `w` one after the other, and stops at the first that cannot be written: a message that cannot reach the error
/// stream is dropped, and the exit code still says what happened.
fn writeParts(w: *std.Io.Writer, parts: []const []const u8) void {
    for (parts) |part| w.writeAll(part) catch return;
}

/// Writes `buildrules: VERB: ` and the message `parts` on one line to the error stream (in parts, not a format, so that this is one
/// function and not one per message).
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
    writeParts(io.err, &.{command.usage_text});
    return exit_usage;
}

/// The store flags of an argument list, and the arguments that are the command's.
const Split = struct {
    rest: std.ArrayList([]const u8) = .empty,
    store: ?[]const u8 = null,
    endpoint: ?[]const u8 = null,
    bucket: ?[]const u8 = null,
};

/// `run` with the environment `env`.
pub fn runWith(io: Io, env: Env, verb: []const u8, argv: []const []const u8) u8 {
    if (std.mem.eql(u8, verb, "targets") and rule.targets.wants(argv)) {
        var dir = query.tree.DirTree.init(io.dir);
        return rule.targets.run(.{ .gpa = io.gpa, .out = io.out, .err = io.err, .tree = dir.tree() }, argv);
    }
    const root = io.dir.realpathAlloc(io.gpa, ".") catch |e| return fail(io, verb, &.{ "cannot resolve the root of the repository: ", @errorName(e) });
    defer io.gpa.free(root);
    var split: Split = .{};
    defer split.rest.deinit(io.gpa);
    const slots = [_]struct { []const u8, *?[]const u8 }{
        .{ "--store", &split.store },
        .{ "--endpoint", &split.endpoint },
        .{ "--bucket", &split.bucket },
    };
    var i: usize = 0;
    args: while (i < argv.len) : (i += 1) {
        for (slots) |s| {
            if (!std.mem.eql(u8, argv[i], s[0])) continue;
            if (i + 1 == argv.len) return usage(io, verb, &.{ s[0], " needs a value" });
            if (s[1].* != null) return usage(io, verb, &.{ s[0], " given twice" });
            i += 1;
            s[1].* = argv[i];
            continue :args;
        }
        split.rest.append(io.gpa, argv[i]) catch return fail(io, verb, &.{"out of memory"});
    }

    if (split.store != null and (split.endpoint != null or split.bucket != null))
        return usage(io, verb, &.{"--store and --endpoint name two stores: give one"});
    // The context's directory, read through the engine's tree: `affected` asks it whether each path is there.
    var files = query.tree.DirTree.init(io.dir);
    if (split.store) |path| {
        var dir = io.dir.openDir(path, .{}) catch |e| return fail(io, verb, &.{ "cannot open the store ", path, ": ", @errorName(e) });
        defer dir.close();
        var ds = bg.graph.DirStore.init(io.gpa, dir);
        return command.run(.{ .gpa = io.gpa, .out = io.out, .err = io.err, .store = ds.store(), .project_root = root, .tree = files.tree() }, verb, split.rest.items);
    }
    const endpoint = split.endpoint orelse return usage(io, verb, &.{"give the store: --store DIR, or --endpoint URL --bucket NAME"});
    const bucket = split.bucket orelse return usage(io, verb, &.{"--endpoint needs --bucket"});
    var http = bg.graph.HttpStore.init(io.gpa, .{ .endpoint = endpoint, .bucket = bucket, .credentials = credentials(env) }) catch |e|
        return fail(io, verb, &.{ "cannot use the store ", endpoint, ": ", @errorName(e) });
    defer http.deinit();
    return command.run(.{ .gpa = io.gpa, .out = io.out, .err = io.err, .store = http.store(), .project_root = root, .tree = files.tree() }, verb, split.rest.items);
}

/// The credentials of the environment: null unless both the key id and the secret are set.
fn credentials(env: Env) ?bg.graph.http_store.Credentials {
    const id = env("AWS_ACCESS_KEY_ID") orelse return null;
    const secret = env("AWS_SECRET_ACCESS_KEY") orelse return null;
    var c: bg.graph.http_store.Credentials = .{ .access_key_id = id, .secret_access_key = secret };
    if (env("AWS_REGION")) |region| c.region = region;
    return c;
}
