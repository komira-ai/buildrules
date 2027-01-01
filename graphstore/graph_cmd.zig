//! `buildrules graph` (docs/build-graph-tables.md, "The command"): the build graph tables of a repository from Buck2's graph.
//!
//!  - `from-buck2` writes the tables of one uquery output to a directory store: a base set for trunk N, or with `--base` a delta on that
//!    manifest for a later trunk; then the manifest and the head.
//!  - `check` runs the whole of it on a checkout: Buck2's version, the uquery, the base set, then Buck2's `deps`, `rdeps` and `owner` answers for
//!    a fixed sample, compared with reads of the tables (verify.zig). It writes Buck2's outputs beside the tables and exits 1 on any difference.
//!  - `diff` compares tables `targets`, `edges` and `files` of two spaces of a directory store (graph_diff.zig): the engine's graph (`graph build`)
//!    with Buck2's (`graph from-buck2`), each difference listed or not by a page (docs/graph-differences.md).
//!  - `compact` merges one level of a table name into the next in a directory store and writes the replacement manifest and the result
//!    object (compact.zig, docs/compaction.md). It is the command the compaction job runs; it deletes nothing and does not move the head.
//!
//! Buck2 runs through `Io.runner`: `spawn` in the program, a fake in the tests. Exit codes: 0 ok, 1 failed, 2 usage.
const std = @import("std");
const Allocator = std.mem.Allocator;
const cp = @import("compact.zig");
const hd = @import("head.zig");
const os = @import("object_store.zig");
const mf = @import("manifest.zig");
const R = @import("reader.zig");
const gt = @import("graph_tables.zig");
const fb = @import("from_buck2.zig");
const gd = @import("graph_diff.zig");
const vf = @import("verify.zig");
const Bulk = @import("bulk.zig").Bulk;

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

pub const usage_text =
    \\usage: buildrules graph from-buck2 --uquery FILE --cell CELL --trunk N --out DIR [--base DIGEST] [--repo DIR] [--space SPACE]
    \\       buildrules graph check --buck2 BUCK2 --cell CELL --out DIR [--repo DIR] [--space SPACE] [--trunk N] [--sample N] [--buck2-config KEY=VALUE]...
    \\       buildrules graph diff --store DIR --space SPACE --against SPACE [--listed FILE]
    \\       buildrules graph compact --store DIR --level L [--space SPACE] [--at DIGEST] [--table NAME] [--retain DIGEST]...
    \\                                [--l0-tables N] [--level-bytes N] [--level-ratio N] [--table-bytes N]
    \\
    \\from-buck2  the build graph tables (attrs, targets, edges, edges_rev, files) of FILE, the output of
    \\            `buck2 uquery '//...' --output-all-attributes --json`, for the targets of CELL (the repository's root
    \\            cell), written to the directory store DIR as one base set for trunk N with its manifest and the head
    \\            of SPACE (default main). With --base DIGEST (a manifest in DIR): only the rows that changed since it,
    \\            as a delta for trunk N, the one after the base's. File digests are read from the checkout --repo (default .).
    \\check       on the checkout --repo (default .): runs BUCK2's uquery, writes the base set for --trunk (default 1)
    \\            to DIR, and compares deps, rdeps and owner read from the tables with BUCK2's answers for the first
    \\            --sample (default 200) targets and paths; exit 1 on any difference. Each --buck2-config is passed
    \\            to every BUCK2 command as -c KEY=VALUE.
    \\diff        compares the graph tables targets, edges and files of two spaces of the directory store DIR, each at its
    \\            head: SPACE (the engine's graph, from `graph build`) and --against (Buck2's, from `graph from-buck2`).
    \\            One line per difference, `listed` when the page --listed (docs/graph-differences.md) has its row and
    \\            `unlisted` when it does not, then `stale` for each row of the page no difference matches, then the
    \\            counts. Exit 0 when every difference is listed and no row is stale, 1 otherwise.
    \\compact     for the compaction job: merges the tables of level L of one table name in the directory store DIR
    \\            into level L + 1, and writes the merged tables, a replacement manifest for the same trunk and the
    \\            result object of the job, each create-only. It deletes nothing and does not move the head.
    \\            --at: the manifest to compact (default: the head's of SPACE, default main). --table: the name
    \\            (default: the first of the schema whose level L meets its trigger). --retain: a manifest that
    \\            must resolve before anything is written; may be given many times. The triggers: level 0 at
    \\            --l0-tables tables or more (default 8); level L from 1 at more than --level-bytes (default
    \\            67108864) times --level-ratio (default 10) to the power L bytes. --table-bytes: an output table is
    \\            closed at that many bytes of keys and values (default 67108864). Prints one line of JSON,
    \\            {"job":"<hex>","manifest":"<hex>","reused":false}, or {"job":null} when no trigger is met.
    \\
    \\Exit codes: 0 ok, 1 failed, 2 usage.
    \\
;

/// What a child process gave back: its exit code (1 when a signal ended it), its standard output and its standard error, allocated with the
/// runner's `gpa`.
pub const Ran = struct { code: u8, stdout: []u8, stderr: []u8 };

/// Runs `argv` in `cwd`, its output captured.
pub const Runner = *const fn (gpa: Allocator, cwd: std.fs.Dir, argv: []const []const u8) anyerror!Ran;

/// The runner of the program: a child process.
pub fn spawn(gpa: Allocator, cwd: std.fs.Dir, argv: []const []const u8) anyerror!Ran {
    const r = try std.process.Child.run(.{ .allocator = gpa, .argv = argv, .cwd_dir = cwd, .max_output_bytes = std.math.maxInt(usize) });
    return .{ .code = switch (r.term) {
        .Exited => |c| c,
        else => 1,
    }, .stdout = r.stdout, .stderr = r.stderr };
}

pub const Io = struct {
    gpa: Allocator,
    /// The directory relative paths are under.
    dir: std.fs.Dir,
    out: *std.Io.Writer,
    err: *std.Io.Writer,
    runner: Runner = spawn,

    fn say(io: Io, comptime fmt: []const u8, args: anytype) void {
        io.out.print(fmt ++ "\n", args) catch {};
    }

    fn fail(io: Io, comptime fmt: []const u8, args: anytype) u8 {
        io.err.print("buildrules: graph: " ++ fmt ++ "\n", args) catch {};
        return exit_fail;
    }

    fn usage(io: Io, comptime fmt: []const u8, args: anytype) u8 {
        io.err.print("buildrules: graph: " ++ fmt ++ "\n", args) catch {};
        io.err.writeAll(usage_text) catch {};
        return exit_usage;
    }
};

pub fn run(io: Io, argv: []const []const u8) u8 {
    if (argv.len == 0) return io.usage("no subcommand", .{});
    const cmd = argv[0];
    if (std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h")) {
        io.say("{s}", .{usage_text});
        return exit_ok;
    }
    if (std.mem.eql(u8, cmd, "from-buck2")) return fromBuck2(io, argv[1..]);
    if (std.mem.eql(u8, cmd, "check")) return check(io, argv[1..]);
    if (std.mem.eql(u8, cmd, "diff")) return diff(io, argv[1..]);
    if (std.mem.eql(u8, cmd, "compact")) return compact(io, argv[1..]);
    return io.usage("unknown subcommand {s}", .{cmd});
}

/// The flags of a subcommand: `names[i]` takes one value, into `vals[i]`; `repeat` (when set) may be given many times, into `many`. Returns
/// the exit code of a usage error, or null.
fn parseFlags(io: Io, argv: []const []const u8, names: []const []const u8, vals: []?[]const u8, repeat: ?[]const u8, many: *std.ArrayList([]const u8)) ?u8 {
    var i: usize = 0;
    flags: while (i < argv.len) : (i += 2) {
        const f = argv[i];
        if (i + 1 == argv.len) return io.usage("{s} needs a value", .{f});
        const v = argv[i + 1];
        if (repeat != null and std.mem.eql(u8, f, repeat.?)) {
            many.append(io.gpa, v) catch |e| return io.fail("{s}", .{@errorName(e)});
            continue :flags;
        }
        for (names, vals) |n, *slot| {
            if (!std.mem.eql(u8, f, n)) continue;
            if (slot.* != null) return io.usage("{s} is given twice", .{f});
            slot.* = v;
            continue :flags;
        }
        return io.usage("unknown flag {s}", .{f});
    }
    return null;
}

/// The value of a required flag, or a usage error.
fn required(io: Io, v: ?[]const u8, name: []const u8) union(enum) { ok: []const u8, code: u8 } {
    return if (v) |x| .{ .ok = x } else .{ .code = io.usage("{s} is required", .{name}) };
}

fn number(io: Io, v: []const u8, name: []const u8) union(enum) { ok: u64, code: u8 } {
    const n = std.fmt.parseUnsigned(u64, v, 10) catch return .{ .code = io.usage("{s} {s} is not a number", .{ name, v }) };
    return .{ .ok = n };
}

/// The message of a failure of the producer: its name, and what it refused when the producer said.
fn producerFail(io: Io, e: anyerror, problem: *const fb.Problem) u8 {
    if (problem.len == 0) return io.fail("{s}", .{@errorName(e)});
    return io.fail("{s}: {s}", .{ @errorName(e), problem.text() });
}

/// The lines every write prints: the manifest, the trunk, the size of the graph and the rows of each table written.
fn report(io: Io, w: fb.Written, trunk: u64, g: *const fb.Graph) void {
    io.say("manifest {x}", .{w.digest[0..]});
    io.say("trunk {d}", .{trunk});
    io.say("graph: {d} targets, {d} edges, {d} files", .{ g.of(.targets).len, g.of(.edges).len, g.of(.files).len });
    for (gt.names, w.counts) |name, c| io.say("table {s}: {d} rows, {d} tombstones", .{ name, c.rows, c.tombstones });
}

fn fromBuck2(io: Io, argv: []const []const u8) u8 {
    const names = [_][]const u8{ "--uquery", "--cell", "--trunk", "--out", "--base", "--repo", "--space" };
    var vals: [names.len]?[]const u8 = @splat(null);
    var none: std.ArrayList([]const u8) = .empty;
    if (parseFlags(io, argv, &names, &vals, null, &none)) |code| return code;
    const uquery = switch (required(io, vals[0], names[0])) {
        .ok => |x| x,
        .code => |c| return c,
    };
    const cell = switch (required(io, vals[1], names[1])) {
        .ok => |x| x,
        .code => |c| return c,
    };
    const trunk = switch (required(io, vals[2], names[2])) {
        .ok => |x| switch (number(io, x, names[2])) {
            .ok => |n| n,
            .code => |c| return c,
        },
        .code => |c| return c,
    };
    const out = switch (required(io, vals[3], names[3])) {
        .ok => |x| x,
        .code => |c| return c,
    };
    var base: ?mf.Digest = null;
    if (vals[4]) |hex| {
        var d: mf.Digest = undefined;
        const ok = hex.len == 64 and if (std.fmt.hexToBytes(&d, hex)) |_| true else |_| false;
        if (!ok) return io.usage("--base {s} is not a manifest digest (64 hex digits)", .{hex});
        base = d;
    }
    const space = vals[6] orelse "main";
    if (!mf.validName(space)) return io.usage("--space {s} is not a name", .{space});

    const json = io.dir.readFileAlloc(io.gpa, uquery, std.math.maxInt(usize)) catch |e| return io.fail("cannot read {s}: {s}", .{ uquery, @errorName(e) });
    defer io.gpa.free(json);
    const repo_path = vals[5] orelse ".";
    var repo = io.dir.openDir(repo_path, .{}) catch |e| return io.fail("cannot open the checkout {s}: {s}", .{ repo_path, @errorName(e) });
    defer repo.close();
    var dir = io.dir.makeOpenPath(out, .{}) catch |e| return io.fail("cannot open {s}: {s}", .{ out, @errorName(e) });
    defer dir.close();

    var problem = fb.Problem{};
    var g = fb.build(io.gpa, json, repo, .{ .cell = cell }, &problem) catch |e| return producerFail(io, e, &problem);
    defer g.deinit();
    var ds = os.DirStore.init(io.gpa, dir);
    const w = (if (base) |b| fb.writeDelta(io.gpa, ds.store(), space, trunk, &g, b) else fb.writeBase(io.gpa, ds.store(), space, trunk, &g)) catch |e|
        return io.fail("{s}", .{@errorName(e)});
    report(io, w, trunk, &g);
    return exit_ok;
}

/// The Buck2 command line `buck2 <cmd...> [-c KEY=VALUE]... [args...]`, allocated with `a`.
fn buck2Argv(a: Allocator, buck2: []const u8, cmd: []const []const u8, configs: []const []const u8, args: []const []const u8) Allocator.Error![]const []const u8 {
    const argv = try a.alloc([]const u8, 1 + cmd.len + 2 * configs.len + args.len);
    argv[0] = buck2;
    @memcpy(argv[1..][0..cmd.len], cmd);
    for (configs, 0..) |c, i| argv[1 + cmd.len + 2 * i ..][0..2].* = .{ "-c", c };
    @memcpy(argv[argv.len - args.len ..], args);
    return argv;
}

/// Runs Buck2 and returns its standard output, or the exit code of the failure (said on `io.err`).
fn runBuck2(io: Io, a: Allocator, repo: std.fs.Dir, argv: []const []const u8, what: []const u8) union(enum) { ok: []const u8, code: u8 } {
    const ran = io.runner(a, repo, argv) catch |e| return .{ .code = io.fail("cannot run {s}: {s}", .{ argv[0], @errorName(e) }) };
    if (ran.code != 0) {
        io.err.writeAll(ran.stderr) catch {};
        return .{ .code = io.fail("{s} exited {d}", .{ what, ran.code }) };
    }
    return .{ .ok = ran.stdout };
}

/// A multi-query over `args`, its output written to `dir/<file>` and read as answers. No args: no query, and no answers.
fn ask(io: Io, a: Allocator, ctx: CheckCtx, query: []const u8, args: []const []const u8, file: []const u8) union(enum) { ok: vf.Answers, code: u8 } {
    var json: []const u8 = "{}";
    if (args.len > 0) {
        const argv = buck2Argv(a, ctx.buck2, &.{ "uquery", "--json", query }, ctx.configs, args) catch |e| return .{ .code = io.fail("{s}", .{@errorName(e)}) };
        json = switch (runBuck2(io, a, ctx.repo, argv, query)) {
            .ok => |x| x,
            .code => |c| return .{ .code = c },
        };
    }
    ctx.dir.writeFile(.{ .sub_path = file, .data = json }) catch |e| return .{ .code = io.fail("cannot write {s}: {s}", .{ file, @errorName(e) }) };
    const x = vf.parseAnswers(io.gpa, json) catch |e| return .{ .code = io.fail("the answers of {s}: {s}", .{ query, @errorName(e) }) };
    return .{ .ok = x };
}

const CheckCtx = struct { buck2: []const u8, configs: []const []const u8, repo: std.fs.Dir, dir: std.fs.Dir };

/// The query of Buck2's whole graph of the root cell: every target with every attribute. It loads build files and builds nothing.
pub const uquery_cmd = [_][]const u8{ "uquery", "--output-all-attributes", "--json", "//..." };

fn check(io: Io, argv: []const []const u8) u8 {
    const names = [_][]const u8{ "--buck2", "--cell", "--out", "--repo", "--space", "--trunk", "--sample" };
    var vals: [names.len]?[]const u8 = @splat(null);
    var configs: std.ArrayList([]const u8) = .empty;
    defer configs.deinit(io.gpa);
    if (parseFlags(io, argv, &names, &vals, "--buck2-config", &configs)) |code| return code;
    const buck2 = switch (required(io, vals[0], names[0])) {
        .ok => |x| x,
        .code => |c| return c,
    };
    const cell = switch (required(io, vals[1], names[1])) {
        .ok => |x| x,
        .code => |c| return c,
    };
    const out = switch (required(io, vals[2], names[2])) {
        .ok => |x| x,
        .code => |c| return c,
    };
    const space = vals[4] orelse "main";
    if (!mf.validName(space)) return io.usage("--space {s} is not a name", .{space});
    const trunk = switch (number(io, vals[5] orelse "1", names[5])) {
        .ok => |n| n,
        .code => |c| return c,
    };
    const n = switch (number(io, vals[6] orelse "200", names[6])) {
        .ok => |x| x,
        .code => |c| return c,
    };

    var arena = Bulk.init(io.gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const repo_path = vals[3] orelse ".";
    var repo = io.dir.openDir(repo_path, .{}) catch |e| return io.fail("cannot open the checkout {s}: {s}", .{ repo_path, @errorName(e) });
    defer repo.close();
    var dir = io.dir.makeOpenPath(out, .{}) catch |e| return io.fail("cannot open {s}: {s}", .{ out, @errorName(e) });
    defer dir.close();
    dir.makePath("buck2") catch |e| return io.fail("cannot make {s}/buck2: {s}", .{ out, @errorName(e) });
    const ctx = CheckCtx{ .buck2 = buck2, .configs = configs.items, .repo = repo, .dir = dir };

    const version = switch (runBuck2(io, a, repo, &.{ buck2, "--version" }, "buck2 --version")) {
        .ok => |x| x,
        .code => |c| return c,
    };
    io.say("buck2: {s}", .{std.mem.trim(u8, version, " \r\n")});
    const uq_argv = buck2Argv(a, buck2, &uquery_cmd, configs.items, &.{}) catch |e| return io.fail("{s}", .{@errorName(e)});
    const json = switch (runBuck2(io, a, repo, uq_argv, "buck2 uquery")) {
        .ok => |x| x,
        .code => |c| return c,
    };
    dir.writeFile(.{ .sub_path = "buck2/uquery.json", .data = json }) catch |e| return io.fail("cannot write buck2/uquery.json: {s}", .{@errorName(e)});

    var problem = fb.Problem{};
    var g = fb.build(io.gpa, json, repo, .{ .cell = cell }, &problem) catch |e| return producerFail(io, e, &problem);
    defer g.deinit();
    var ds = os.DirStore.init(io.gpa, dir);
    const w = fb.writeBase(io.gpa, ds.store(), space, trunk, &g) catch |e| return io.fail("{s}", .{@errorName(e)});
    report(io, w, trunk, &g);

    const s = vf.sample(a, &g, n) catch |e| return io.fail("{s}", .{@errorName(e)});
    var deps = switch (ask(io, a, ctx, "deps(%s, 1)", s.labels, "buck2/deps.json")) {
        .ok => |x| x,
        .code => |c| return c,
    };
    defer deps.deinit();
    var rdeps = switch (ask(io, a, ctx, "rdeps(//..., %s, 1)", s.labels, "buck2/rdeps.json")) {
        .ok => |x| x,
        .code => |c| return c,
    };
    defer rdeps.deinit();
    var owner = switch (ask(io, a, ctx, "owner(%s)", s.paths, "buck2/owner.json")) {
        .ok => |x| x,
        .code => |c| return c,
    };
    defer owner.deinit();

    var r = R.GraphReader.open(io.gpa, ds.store(), space, .{ .manifest = w.digest }) catch |e| return io.fail("{s}", .{@errorName(e)});
    defer r.deinit();
    const rep = vf.verify(io.gpa, &r, .{ .labels = s.labels, .paths = s.paths, .deps = &deps, .rdeps = &rdeps, .owner = &owner }, io.err) catch |e|
        return io.fail("{s}", .{@errorName(e)});
    io.say("verified: deps {d}/{d} and rdeps {d}/{d} targets, owner {d}/{d} paths", .{ rep.deps_equal, rep.targets, rep.rdeps_equal, rep.targets, rep.owners_equal, rep.paths });
    if (rep.mismatches() != 0) return io.fail("{d} answers of the tables differ from Buck2's", .{rep.mismatches()});
    return exit_ok;
}

fn diff(io: Io, argv: []const []const u8) u8 {
    const names = [_][]const u8{ "--store", "--space", "--against", "--listed" };
    var vals: [names.len]?[]const u8 = @splat(null);
    var none: std.ArrayList([]const u8) = .empty;
    if (parseFlags(io, argv, &names, &vals, null, &none)) |code| return code;
    const store_path = switch (required(io, vals[0], names[0])) {
        .ok => |x| x,
        .code => |c| return c,
    };
    const space = switch (required(io, vals[1], names[1])) {
        .ok => |x| x,
        .code => |c| return c,
    };
    const against = switch (required(io, vals[2], names[2])) {
        .ok => |x| x,
        .code => |c| return c,
    };
    if (!mf.validName(space)) return io.usage("--space {s} is not a name", .{space});
    if (!mf.validName(against)) return io.usage("--against {s} is not a name", .{against});
    if (std.mem.eql(u8, space, against)) return io.usage("--space and --against name one space, {s}", .{space});

    var page: ?gd.Page = null;
    defer if (page) |p| io.gpa.free(p.text);
    if (vals[3]) |path| {
        const text = io.dir.readFileAlloc(io.gpa, path, std.math.maxInt(usize)) catch |e| return io.fail("cannot read {s}: {s}", .{ path, @errorName(e) });
        page = .{ .name = path, .text = text };
    }
    var dir = io.dir.openDir(store_path, .{}) catch |e| return io.fail("cannot open {s}: {s}", .{ store_path, @errorName(e) });
    defer dir.close();
    var ds = os.DirStore.init(io.gpa, dir);
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    return gd.run(arena.allocator(), .{ .store = ds.store(), .space = space, .against = against, .page = page }, io.out, io.err) catch |e| io.fail("{s}", .{@errorName(e)});
}

/// A flag's number that must fit in 32 bits.
fn number32(io: Io, v: []const u8, name: []const u8) union(enum) { ok: u32, code: u8 } {
    const n = std.fmt.parseUnsigned(u32, v, 10) catch return .{ .code = io.usage("{s} {s} is not a number below 2^32", .{ name, v }) };
    return .{ .ok = n };
}

/// A flag's manifest digest: 64 lowercase hex digits.
fn digestArg(io: Io, v: []const u8, name: []const u8) union(enum) { ok: mf.Digest, code: u8 } {
    var d: mf.Digest = undefined;
    const ok = v.len == 64 and if (std.fmt.hexToBytes(&d, v)) |_| std.mem.eql(u8, &std.fmt.bytesToHex(d, .lower), v) else |_| false;
    if (!ok) return .{ .code = io.usage("{s} {s} is not a manifest digest (64 lowercase hex digits)", .{ name, v }) };
    return .{ .ok = d };
}

fn compact(io: Io, argv: []const []const u8) u8 {
    const names = [_][]const u8{ "--store", "--level", "--space", "--at", "--table", "--l0-tables", "--level-bytes", "--level-ratio", "--table-bytes" };
    var vals: [names.len]?[]const u8 = @splat(null);
    var retained: std.ArrayList([]const u8) = .empty;
    defer retained.deinit(io.gpa);
    if (parseFlags(io, argv, &names, &vals, "--retain", &retained)) |code| return code;
    const store_path = switch (required(io, vals[0], names[0])) {
        .ok => |x| x,
        .code => |c| return c,
    };
    var cfg = cp.Config{ .level = switch (required(io, vals[1], names[1])) {
        .ok => |x| switch (number32(io, x, names[1])) {
            .ok => |n| n,
            .code => |c| return c,
        },
        .code => |c| return c,
    } };
    const space = vals[2] orelse "main";
    if (!mf.validName(space)) return io.usage("--space {s} is not a name", .{space});
    var at: ?mf.Digest = null;
    if (vals[3]) |v| at = switch (digestArg(io, v, names[3])) {
        .ok => |d| d,
        .code => |c| return c,
    };
    cfg.table = vals[4];
    if (vals[5]) |v| cfg.l0_tables = switch (number32(io, v, names[5])) {
        .ok => |n| n,
        .code => |c| return c,
    };
    if (vals[6]) |v| cfg.level_bytes = switch (number(io, v, names[6])) {
        .ok => |n| n,
        .code => |c| return c,
    };
    if (vals[7]) |v| cfg.level_ratio = switch (number(io, v, names[7])) {
        .ok => |n| n,
        .code => |c| return c,
    };
    if (vals[8]) |v| cfg.table_bytes = switch (number(io, v, names[8])) {
        .ok => |n| n,
        .code => |c| return c,
    };
    const retain = io.gpa.alloc(mf.Digest, retained.items.len) catch |e| return io.fail("{s}", .{@errorName(e)});
    defer io.gpa.free(retain);
    for (retained.items, retain) |v, *d| d.* = switch (digestArg(io, v, "--retain")) {
        .ok => |x| x,
        .code => |c| return c,
    };

    var dir = io.dir.openDir(store_path, .{}) catch |e| return io.fail("cannot open {s}: {s}", .{ store_path, @errorName(e) });
    defer dir.close();
    var ds = os.DirStore.init(io.gpa, dir);
    const from = at orelse (hd.read(io.gpa, ds.store(), space) catch |e| return io.fail("the head of {s}: {s}", .{ space, @errorName(e) })).head.manifest;
    const outcome = cp.compact(io.gpa, ds.store(), space, from, cfg, retain) catch |e| return io.fail("{s}", .{@errorName(e)});
    const r = outcome orelse {
        io.say("{{\"job\":null}}", .{});
        return exit_ok;
    };
    io.say("{{\"job\":\"{x}\",\"manifest\":\"{x}\",\"reused\":{any}}}", .{ r.job[0..], r.manifest[0..], r.reused });
    return exit_ok;
}
