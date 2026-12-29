//! One run of the farm runner (engine/client's farm.zig) over a repository on this machine, as the C ABI (capi.zig) drives it: its options
//! set one at a time, begun once, each pattern built, its jobs counted.
//!
//! `begin` captures the repository's directory into the store (engine/client's `capture`: only what the store lacks is written), which
//! names the tree the jobs read, and opens a request over it. The graph a pattern is resolved against is the unconfigured graph of the
//! build files, and each target's key is made here from the same directory (engine/client's `JobKeyer`). A file changed between the
//! capture and a target's key makes a job that refuses the key, and a target that fails.
//!
//! No reader of a dependency's stored providers exists yet, here or in the `job-build` command a job runs: a target with a dependency
//! fails, naming the dependency.

const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const client = @import("client");
const config = @import("config");
const cquery = @import("cquery");
const job = @import("job");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const runner = @import("runner");
const store = @import("store");
const tree = @import("tree");
const farm = client.farm;
const target_job = job.target_job;

/// The options of a run: each a text. The numbers never change; a new option takes a new number.
pub const Option = enum(u32) {
    /// The directory of the repository, RULES.toml at its root.
    root = 1,
    /// The directory of the object store the captured tree, the results and the request's log are written to and read from.
    store = 2,
    /// The farm's gateway, `http://host[:port]` or `https://host[:port]`, and the bearer token of who runs the request.
    endpoint = 3,
    token = 4,
    /// Who runs the request: 1 to 128 lowercase letters, digits, `-`, `_` and `.`, not first `.`.
    principal = 5,
    /// `trusted`: the jobs write the shared namespace. `untrusted`, the default: the private namespace of the principal.
    class = 6,
    /// The label of the target platform.
    platform = 7,
    /// The image a job runs in, pinned by digest, and the absolute path of `buildrules` in it.
    image = 8,
    program = 9,
    /// The node-local provider that mounts a job's tree.
    provider = 10,
    /// The path of the store in a job, and the directory of the host mounted there; with none the image has the store.
    store_path = 11,
    store_host = 12,
    /// The version of the engine: a part of every key, so the version of `program`.
    engine = 13,
    /// The lowest ISA level of a job's host; any with none.
    isa_level = 14,
    /// `true`, the default, or `false`: no job is sent once a target failed.
    keep_going = 15,
    /// The milliseconds between two rounds of asking for results; 2000 with none.
    poll_ms = 16,
    /// The id of the request, to go on with one another client left; made from the tree and the clock with none.
    request = 17,
};

pub const Run = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    options: std.EnumArray(Option, ?[]const u8) = .initFill(null),
    /// Why the last call failed, or how each target of the last pattern that was not built ended, a line each; empty when all is well.
    message: []const u8 = "",
    /// The jobs of every pattern so far.
    total: runner.Summary = .{},
    begun: ?*Begun = null,

    pub fn create(gpa: Allocator) Allocator.Error!*Run {
        const r = try gpa.create(Run);
        r.* = .{ .gpa = gpa, .arena = .init(gpa) };
        return r;
    }

    /// Ends the request's log and frees the run; an error is the store's, the run freed all the same.
    pub fn close(r: *Run) anyerror!void {
        const ended: anyerror!void = if (r.begun) |b| b.farm.end(r.arena.allocator()) else {};
        r.free();
        return ended;
    }

    /// Frees the run, its log left as it is.
    pub fn free(r: *Run) void {
        if (r.begun) |b| b.deinit();
        r.arena.deinit();
        r.gpa.destroy(r);
    }

    pub fn set(r: *Run, option: Option, value: []const u8) error{ OutOfMemory, WrongState }!void {
        if (r.begun != null) return error.WrongState;
        r.options.set(option, try r.arena.allocator().dupe(u8, value));
    }

    /// Fails with `e`, `message` the text `say` made for it, or out of memory when it could not be made.
    fn refuse(r: *Run, e: anyerror, text: Allocator.Error![]const u8) anyerror {
        r.message = try text;
        return e;
    }

    fn say(r: *Run, comptime fmt: []const u8, args: anytype) Allocator.Error![]const u8 {
        return std.fmt.allocPrint(r.arena.allocator(), fmt, args);
    }

    fn need(r: *Run, option: Option) anyerror![]const u8 {
        return r.options.get(option) orelse return r.refuse(error.BadOption, r.say("the option {s} is not set", .{@tagName(option)}));
    }

    /// The value of `option` as one of the words of `T`; `default` when it is not set.
    fn word(r: *Run, comptime T: type, option: Option, default: T) anyerror!T {
        const text = r.options.get(option) orelse return default;
        return std.meta.stringToEnum(T, text) orelse return r.refuse(error.BadOption, r.say("the option {s} is `{s}`, not {s}", .{ @tagName(option), text, words(T) }));
    }

    fn openDir(r: *Run, option: Option, flags: std.fs.Dir.OpenOptions) anyerror!std.fs.Dir {
        const path = try r.need(option);
        return std.fs.cwd().openDir(path, flags) catch |e| r.refuse(error.BadOption, r.say("the option {s}: cannot open the directory {s}: {s}", .{ @tagName(option), path, @errorName(e) }));
    }

    /// Captures the repository and opens the request. A refused begin leaves the run as it was: an option may be set and the run begun again.
    pub fn begin(r: *Run) anyerror!void {
        if (r.begun != null) return error.WrongState;
        r.message = "";
        const a = r.arena.allocator();
        const who: farm.Who = .{
            .principal = target_job.Principal.init(try r.need(.principal)) catch
                return r.refuse(error.BadOption, r.say("the option principal is not 1 to 128 lowercase letters, digits, -, _ and ., not first .", .{})),
            .class = try r.word(target_job.Class, .class, .untrusted),
        };
        const keep_going = try r.word(enum { true, false }, .keep_going, .true) == .true;
        const poll_text = r.options.get(.poll_ms) orelse "2000";
        const poll_ms = std.fmt.parseInt(u32, poll_text, 10) catch
            return r.refuse(error.BadOption, r.say("the option poll_ms is `{s}`, not a number of milliseconds", .{poll_text}));
        const cfg: farm.Config = .{
            .who = who,
            .image = try r.need(.image),
            .program = try r.need(.program),
            .provider = try r.need(.provider),
            .store_path = try r.need(.store_path),
            .store_host = r.options.get(.store_host),
            .engine = try r.need(.engine),
            .isa_level = r.options.get(.isa_level),
            .poll_ms = poll_ms,
            .request = r.options.get(.request),
        };
        const platform_text = try r.need(.platform);
        const endpoint = try r.need(.endpoint);
        const token = try r.need(.token);

        const b = try a.create(Begun);
        b.root = try r.openDir(.root, .{ .iterate = true });
        errdefer b.root.close();
        b.store_dir = try r.openDir(.store, .{});
        errdefer b.store_dir.close();
        b.files = .init(b.root);
        b.objects = .init(r.gpa, b.store_dir);

        try r.loadRules(b.files.tree(), &b.rules);
        const rules = &b.rules;
        var lf: labels.Failure = .{};
        b.resolver = labels.Resolver.init(a, rules, &lf) catch |e| return r.labelled(e, error.BadTree, "RULES.toml", lf);
        const platform = b.resolver.label(a, platform_text, .absolute, .{ .cell = b.resolver.root }, &lf) catch |e| return r.labelled(e, error.BadOption, "the option platform", lf);

        b.http = farm.http.Client.init(r.gpa, .{ .endpoint = endpoint, .token = token }) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BadEndpoint => return r.refuse(error.BadOption, r.say("the option endpoint is not http://host[:port] or https://host[:port]", .{})),
            error.BadToken => return r.refuse(error.BadOption, r.say("the option token is empty or holds a byte a header cannot carry", .{})),
        };
        errdefer b.http.deinit();

        b.tree = try r.captured(b, rules);
        b.graph = .init(a, .{ .gpa = r.gpa, .rules = rules, .resolver = &b.resolver, .repository = b.files.tree(), .natives = try cquery.command.buildFileNatives(a) });
        errdefer b.graph.deinit();
        b.view = .init(a, &b.graph, b.files.tree());
        b.keyer = .{ .inputs = .{
            .tree = b.files.tree(),
            .store = b.objects.store(),
            .target = "",
            .platform = try platform.text(a),
            .who = who,
            // Neither is read to make a key (engine/job's `finalKey`), and a keyer does nothing else.
            .expected = undefined,
            .sandbox = undefined,
            .engine = cfg.engine,
            // What an action writes of the project's root is a part of the key: the root is where a job sees its tree.
            .project_root = cfg.tree_path,
            .providers = .{ .ctx = &no_ctx, .read = noProviders },
        } };
        b.farm = .init(cfg, .{
            .transport = b.http.transport(),
            .store = b.objects.store(),
            .view = b.view.view(),
            .keyer = b.keyer.keyer(),
            .clock = .{ .ctx = &no_ctx, .now_us = now },
            .pause = farm.sleeping(),
        });
        _ = b.farm.runner().begin(a, &.{ .verb = .build, .platform = platform, .tree = b.tree, .keep_going = keep_going }) catch |e| {
            r.message = b.farm.message;
            return e;
        };
        r.begun = b;
    }

    /// Fails with what a refusal of engine/labels says of `what`, as `as`.
    fn labelled(r: *Run, e: labels.Error, as: anyerror, what: []const u8, lf: labels.Failure) anyerror {
        if (e == error.OutOfMemory) return e;
        return r.refuse(as, r.say("{s}: {s}", .{ what, lf.message }));
    }

    fn loadRules(r: *Run, files: tree.Tree, rules: *rules_toml.Rules) anyerror!void {
        const a = r.arena.allocator();
        var tf: tree.Failure = .{};
        const text = files.read(a, "RULES.toml", &tf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TreeFailed => return r.refuse(error.BadTree, r.say("cannot read RULES.toml: {s}", .{tf.message})),
        };
        var refusal: rules_toml.Refusal = .{};
        rules.* = rules_toml.load(a, "RULES.toml", text, &refusal) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidRules => return r.refuse(error.BadTree, refusal.message),
        };
    }

    fn captured(r: *Run, b: *Begun, rules: *const rules_toml.Rules) anyerror![32]u8 {
        var refusal: client.capture.Refusal = .{};
        const got = client.capture.capture(r.arena.allocator(), r.gpa, b.objects.store(), &b.files, .{ .ignore = rules.ignore }, &refusal) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.StoreFailed => return r.refuse(refusal.cause, r.say("the store failed at {s}: {s}", .{ refusal.key, @errorName(refusal.cause) })),
            else => return r.refuse(error.BadTree, r.say("the repository cannot be captured: {s} {s}", .{ @errorName(e), refusal.path })),
        };
        return got.root;
    }

    /// Builds the targets of the pattern `text`, relative to the root of the root cell; whether each was found or built. An error is the
    /// farm's or the store's own, or a pattern that is not one.
    pub fn build(r: *Run, text: []const u8) anyerror!bool {
        const b = r.begun orelse return error.WrongState;
        r.message = "";
        b.farm.message = "";
        const a = r.arena.allocator();
        var lf: labels.Failure = .{};
        const pattern = b.resolver.pattern(a, try a.dupe(u8, text), .relative, .{ .cell = b.resolver.root }, &lf) catch |e| return r.labelled(e, error.BadPattern, text, lf);
        const batch = b.farm.runner().build(a, pattern) catch |e| {
            r.message = b.farm.message;
            return e;
        };
        r.total.jobs += batch.jobs.jobs;
        r.total.cached += batch.jobs.cached;
        r.total.ran += batch.jobs.ran;
        r.total.failed += batch.jobs.failed;
        var lines: std.Io.Writer.Allocating = .init(a);
        for (batch.targets) |x| switch (x.status) {
            .hit, .ran => {},
            else => lines.writer.print("{s}: {s}{s}{s}\n", .{ x.label, @tagName(x.status), if (x.message.len == 0) "" else ": ", x.message }) catch return error.OutOfMemory,
        };
        r.message = lines.written();
        return batch.ok();
    }
};

/// What a begun run holds; each part lives at its address until `deinit`.
const Begun = struct {
    root: std.fs.Dir,
    store_dir: std.fs.Dir,
    files: tree.DirTree,
    objects: graph.DirStore,
    rules: rules_toml.Rules,
    resolver: labels.Resolver,
    http: farm.http.Client,
    /// The digest of the root record of the captured tree.
    tree: [32]u8,
    graph: config.Graph,
    view: cquery.tree_graph.TreeGraph,
    keyer: farm.JobKeyer,
    farm: farm.Farm,

    fn deinit(b: *Begun) void {
        b.graph.deinit();
        b.http.deinit();
        b.store_dir.close();
        b.root.close();
    }
};

/// The words of the enum `T`, `a or b`.
fn words(comptime T: type) []const u8 {
    return comptime blk: {
        var text: []const u8 = "";
        for (@typeInfo(T).@"enum".fields, 0..) |f, i| text = text ++ (if (i == 0) "" else " or ") ++ f.name;
        break :blk text;
    };
}

var no_ctx: u8 = 0;

/// This machine's clock, in microseconds since the Unix epoch (0 before it).
fn now(_: *anyopaque) u64 {
    return @intCast(@max(0, std.time.microTimestamp()));
}

/// Reads no providers back: nothing here can yet (the file comment).
fn noProviders(_: *anyopaque, _: Allocator, _: target_job.ConfiguredLabel, _: []const u8) Allocator.Error!?*const target_job.Collection {
    return null;
}

/// The input tree of one job (engine/store's `inputTree`), its paths and files added one at a time.
pub const TreeList = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    dir: std.fs.Dir,
    objects: graph.DirStore,
    root: [32]u8,
    paths: std.ArrayList([]const u8) = .empty,
    extras: std.ArrayList(store.input_tree.Extra) = .empty,
    /// Why the last encoding failed.
    message: []const u8 = "",

    /// Of the tree whose root record is `root`, in the store directory `path`.
    pub fn open(gpa: Allocator, path: []const u8, root: [32]u8) anyerror!*TreeList {
        var dir = try std.fs.cwd().openDir(path, .{});
        errdefer dir.close();
        const l = try gpa.create(TreeList);
        l.* = .{ .gpa = gpa, .arena = .init(gpa), .dir = dir, .objects = .init(gpa, dir), .root = root };
        return l;
    }

    pub fn close(l: *TreeList) void {
        l.arena.deinit();
        l.dir.close();
        l.gpa.destroy(l);
    }

    pub fn addPath(l: *TreeList, path: []const u8) Allocator.Error!void {
        const a = l.arena.allocator();
        try l.paths.append(a, try a.dupe(u8, path));
    }

    pub fn addFile(l: *TreeList, path: []const u8, sha256: [32]u8, size: u64, mode: store.tstr.Mode) Allocator.Error!void {
        const a = l.arena.allocator();
        try l.extras.append(a, .{ .path = try a.dupe(u8, path), .sha256 = sha256, .size = size, .mode = mode });
    }

    pub fn encode(l: *TreeList) anyerror!store.input_tree.InputTree {
        const a = l.arena.allocator();
        l.message = "";
        var refusal: store.input_tree.Refusal = .{};
        return store.inputTree(a, l.objects.store(), l.root, l.paths.items, l.extras.items, &refusal) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.StoreFailed => return refusal.store,
            error.RecordMissing, error.RecordWrongDigest, error.RecordUnreadable => return l.refuse(e, &refusal.key),
            else => return l.refuse(e, refusal.path),
        };
    }

    /// Fails with `e`, `message` naming it and `what` it refused.
    fn refuse(l: *TreeList, e: anyerror, what: []const u8) anyerror {
        l.message = try std.fmt.allocPrint(l.arena.allocator(), "{s} {s}", .{ @errorName(e), what });
        return e;
    }
};
