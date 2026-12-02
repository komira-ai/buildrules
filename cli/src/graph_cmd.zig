//! `buildrules graph compact`: merge one level of a graph store's tables into the next (graphstore/docs/compaction.md). It is the command the
//! compaction job runs; the work is `graph.compact.compact`, and this file only reads the flags and prints the outcome. Flags only, never
//! environment variables.

const std = @import("std");
const graph = @import("graph");
const ctxm = @import("ctx.zig");
const Ctx = ctxm.Ctx;

pub const usage_text =
    \\usage: buildrules graph compact --store DIR --space NAME --level L [--at DIGEST] [--table NAME] [--retain DIGEST ...]
    \\                                [--l0-tables N] [--level-bytes N] [--level-ratio N] [--table-bytes N]
    \\
    \\  --store DIR   the graph store: a directory holding graph/<space>/... and cas/l/... (relative to the working directory)
    \\  --space NAME  the space to compact
    \\  --level L     the level whose tables are merged into level L + 1
    \\  --at DIGEST   the manifest to compact, 64 lowercase hex digits (default: the head's manifest)
    \\  --table NAME  the table name to compact (default: the first name of the schema whose level meets its trigger)
    \\  --retain DIGEST   a manifest that must still resolve before anything is written; repeatable
    \\  --l0-tables N     level 0 is compacted once it holds N tables or more (default 8)
    \\  --level-bytes N   level L from 1 up is compacted once its tables hold more than N * ratio^L bytes (default 67108864 = 64 MiB)
    \\  --level-ratio N   the ratio between one level's limit and the next (default 10)
    \\  --table-bytes N   an output table is closed once its keys and values reach N bytes (default 67108864)
    \\
    \\Prints one line of JSON: {"job":"<hex>","manifest":"<hex>","reused":false}, the job id and the digest of the replacement manifest
    \\(reused is true when an earlier run of the job had written it), or {"job":null} when no trigger is met. The head is not moved and
    \\input tables are never deleted.
    \\Exit codes: 0 ok, 1 refused or failed, 2 usage.
    \\
;

const known_flags = [_][]const u8{ "--store", "--space", "--level", "--at", "--table", "--retain", "--l0-tables", "--level-bytes", "--level-ratio", "--table-bytes" };

const Opts = struct {
    store: []const u8,
    space: []const u8,
    at: ?graph.Digest = null,
    retain_n: usize,
    cfg: graph.compact.Config,
};

const Usage = error{Usage};

fn flagError(ctx: *Ctx, comptime fmt: []const u8, args: anytype) Usage {
    _ = ctx.usage("graph compact: " ++ fmt ++ "\n{s}", args ++ .{usage_text});
    return error.Usage;
}

fn number(comptime T: type, ctx: *Ctx, flag: []const u8, v: []const u8) Usage!T {
    return std.fmt.parseInt(T, v, 10) catch return flagError(ctx, "{s}: {s} is not a number", .{ flag, v });
}

/// 64 lowercase hex digits.
fn digestOf(ctx: *Ctx, flag: []const u8, v: []const u8) Usage!graph.Digest {
    var d = [_]u8{0} ** 32;
    const ok = if (std.fmt.hexToBytes(&d, v)) |_| std.mem.eql(u8, &std.fmt.bytesToHex(d, .lower), v) else |_| false;
    if (!ok) return flagError(ctx, "{s}: {s} is not 64 lowercase hex digits", .{ flag, v });
    return d;
}

fn parse(ctx: *Ctx, args: []const []const u8, retain: []graph.Digest) Usage!Opts {
    var store: ?[]const u8 = null;
    var space: ?[]const u8 = null;
    var level: ?u32 = null;
    var at: ?graph.Digest = null;
    var retain_n: usize = 0;
    var cfg = graph.compact.Config{ .level = 0 };
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const flag = args[i];
        var known = false;
        for (known_flags) |k| known = known or std.mem.eql(u8, k, flag);
        if (!known) return flagError(ctx, "unknown flag {s}", .{flag});
        const v = ctxm.flagValue(args, &i) orelse return flagError(ctx, "{s} needs a value", .{flag});
        if (std.mem.eql(u8, flag, "--store")) {
            store = v;
        } else if (std.mem.eql(u8, flag, "--space")) {
            space = v;
        } else if (std.mem.eql(u8, flag, "--level")) {
            level = try number(u32, ctx, flag, v);
        } else if (std.mem.eql(u8, flag, "--at")) {
            at = try digestOf(ctx, flag, v);
        } else if (std.mem.eql(u8, flag, "--table")) {
            cfg.table = v;
        } else if (std.mem.eql(u8, flag, "--retain")) {
            retain[retain_n] = try digestOf(ctx, flag, v);
            retain_n += 1;
        } else if (std.mem.eql(u8, flag, "--l0-tables")) {
            cfg.l0_tables = try number(u32, ctx, flag, v);
        } else if (std.mem.eql(u8, flag, "--level-bytes")) {
            cfg.level_bytes = try number(u64, ctx, flag, v);
        } else if (std.mem.eql(u8, flag, "--level-ratio")) {
            cfg.level_ratio = try number(u64, ctx, flag, v);
        } else {
            cfg.table_bytes = try number(u64, ctx, flag, v);
        }
    }
    cfg.level = level orelse return flagError(ctx, "--level is needed", .{});
    return .{
        .store = store orelse return flagError(ctx, "--store is needed", .{}),
        .space = space orelse return flagError(ctx, "--space is needed", .{}),
        .at = at,
        .retain_n = retain_n,
        .cfg = cfg,
    };
}

fn compact(ctx: *Ctx, o: Opts, retain: []const graph.Digest) anyerror!?graph.compact.Outcome {
    var root = try ctx.dir.openDir(o.store, .{});
    defer root.close();
    var ds = graph.DirStore.init(ctx.a, root);
    const store = ds.store();
    const at = o.at orelse (try graph.head.read(ctx.a, store, o.space)).head.manifest;
    return graph.compact.compact(ctx.a, store, o.space, at, o.cfg, retain);
}

pub fn run(ctx: *Ctx, args: []const []const u8) u8 {
    if (args.len == 0 or !std.mem.eql(u8, args[0], "compact")) {
        return ctx.usage("graph: the subcommand is `compact`\n{s}", .{usage_text});
    }
    // Room for every `--retain`: no more than the words of the command line that are `--retain`.
    var words: usize = 0;
    for (args) |w| words += @intFromBool(std.mem.eql(u8, w, "--retain"));
    const retain = ctx.a.alloc(graph.Digest, words) catch |e| return ctx.fail("graph compact: {s}", .{@errorName(e)});
    const o = parse(ctx, args[1..], retain) catch return ctxm.exit_usage;
    const outcome = compact(ctx, o, retain[0..o.retain_n]) catch |e| return ctx.fail("graph compact: {s}", .{@errorName(e)});
    const r = outcome orelse {
        ctx.say("{{\"job\":null}}", .{});
        return ctxm.exit_ok;
    };
    ctx.say("{{\"job\":\"{x}\",\"manifest\":\"{x}\",\"reused\":{any}}}", .{ r.job[0..], r.manifest[0..], r.reused });
    return ctxm.exit_ok;
}
