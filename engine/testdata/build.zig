//! Buck2's `build` over a tree, as the harness runs it (`run`): each target of the patterns configured as engine/config's `cquery`
//! configures one, and each configured target of their dependency closure built by the engine's target job (engine/job's `target_job`),
//! once each and after each of its dependencies, into an object store in memory that lives as long as the run. The job runs the actions
//! through the engine's executor, each `run` in the sandbox the caller gives (sandboxes.zig's fake one, or the Linux sandbox of
//! tools/buck2_cases).
//!
//! - A pattern is a target (`//pkg:name`, `pkg:name`, `cell//pkg:name`) or every target of a package (`//pkg:`). A recursive pattern is
//!   refused, as is any flag but `--target-platforms PLATFORM` (or `=PLATFORM`): a platform's name in RULES.toml's `[platforms]`, or
//!   its label, every target of the patterns configured for it.
//! - A target a pattern names by its label that is incompatible with its configuration is refused; one of a package's targets is left
//!   out, and the error stream says so as engine/config's `cquery` says it (`Skipped 1 incompatible targets:` and a line
//!   `  <configured label>` each).
//! - The job of a target is given the label of its configuration's platform, or none for `<unspecified>` (the job then configures it as
//!   `cquery` does), the key `target_job.finalKey` makes, and the key of each dependency built before it. The job builds a target for
//!   a platform: a dependency it configures to another configured label than the graph's (a configuration that is no platform's: a
//!   transition, an execution configuration) is kept under the job's label, and the job of its dependent refuses it, naming it.
//! - A dependency's providers are read back from the build's own table, by the digest of their blob: the engine has no reader of the
//!   provider format yet, and the build keeps the collection each job gave.
//!
//! What it writes, in Buck2's words where a test of Buck2 reads them:
//!
//! - nothing, when every target was built (Buck2 prints nothing on stdout without `--show-output`);
//! - for a command that failed, on the error stream: `Action failed: <configured label> (<category> <identifier>)`, `Local command
//!   returned non-zero exit code <N>` (or `was killed by signal <N>`, `timed out`), the command's stdout and stderr each after a line
//!   `stdout:` and `stderr:`, then `BUILD FAILED` and `Failed to build '<configured label>'`;
//! - for a target the job refused or whose dynamic steps cannot all run, the job's message (for a failed analysis, then its diagnostic as
//!   Buck2 prints one, `error: ...`), `BUILD FAILED` and `Failed to build '<label>'`;
//! - for a package or a pattern that cannot be read, the refusal of the configuration.
//!
//! The default outputs of each target a pattern gave are kept in `Built` when the caller hands one: what a test of Buck2 reads from the
//! build report (`output_for_target`) and the harness reads from there.
//!
//! Exit codes: 0 built; 1 a target failed or was refused (Buck2's build failure); 2 usage; `exit_error` (4) an error that is neither, an
//! error of the sandbox or the store: never what a case of Buck2 expects.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const tree = @import("tree");
const labels = @import("labels");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const config = @import("config");
const analysis = @import("analysis");
const analyze = @import("analyze");
const job = @import("job");
const store = @import("store");
const query = @import("query");
const graph = @import("buck2_graph").graph;
const target_job = job.target_job;
const executor = job.executor;
const ac = store.ac_record;
const Node = config.configured.Node;
const Graph = config.Graph;

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;
/// An error of the sandbox, the store or the machine: the build neither passed nor failed.
pub const exit_error: u8 = 4;

pub const usage_text =
    \\usage: build PATTERN... [--target-platforms PLATFORM]
    \\
;

/// The version of the engine the harness's jobs give (in each key and record).
pub const engine_version = "buck2_cases";

/// The project's root the jobs give, for the actions that write it: the sandboxes' working directory.
pub const project_root = "/project";

/// Who runs the jobs: a trusted job, so its records are in the shared namespace.
pub const who: target_job.Who = .{ .principal = .{ .name = "buck2-cases" }, .class = .trusted };

/// One output of a target: its path below the project's root and what the build made there.
pub const Output = struct {
    path: []const u8,
    what: What,

    pub const What = union(enum) {
        file: struct { mode: u12, bytes: []const u8 },
        directory,
        symlink: []const u8,
        /// A path inside a directory output the build made (a projection of it), which the harness does not read.
        inside,
    };
};

/// What the build made of a target a pattern gave: its label (`cell//pkg:name`) and its default outputs.
pub const Made = struct { label: []const u8, outputs: []const Output };

/// The default outputs of the targets a build made, kept in `a` (the caller's arena), and the root cell's name, by which a label with no
/// cell (`//pkg:name`) is read.
pub const Built = struct {
    a: Allocator,
    root: []const u8 = "",
    made: std.ArrayList(Made) = .empty,

    /// The target `label` made: `cell//pkg:name`, or `//pkg:name` in the root cell. Null when the build made no such target.
    pub fn find(b: *const Built, a: Allocator, label: []const u8) Allocator.Error!?Made {
        const full = if (std.mem.startsWith(u8, label, "//")) try std.mem.concat(a, u8, &.{ b.root, label }) else label;
        for (b.made.items) |m| {
            if (std.mem.eql(u8, m.label, full)) return m;
        }
        return null;
    }
};

/// Where a build gets the sandbox its `run` actions run in, once its store is made: the sandbox reads the inputs from that store.
pub const Opener = struct {
    ctx: *anyopaque,
    /// The sandbox over `s`, made in `a` (the build's arena); an error ends the build with `exit_error`, its name written.
    open: *const fn (ctx: *anyopaque, a: Allocator, s: graph.ObjectStore) anyerror!executor.Sandbox,
};

pub const Io = struct {
    gpa: Allocator,
    out: *Writer,
    err: *Writer,
    /// The repository: RULES.toml at its root.
    tree: tree.Tree,
    sandbox: Opener,
    /// Where the default outputs of the targets of the patterns are kept; null keeps none.
    built: ?*Built = null,
};

/// Runs `build` with `argv`, the arguments after `build` (the file comment).
pub fn run(io: Io, argv: []const []const u8) u8 {
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    const code = runIn(arena.allocator(), io, argv) catch |e| blk: {
        io.err.print("cannot build the targets: {s}\n", .{@errorName(e)}) catch {};
        break :blk exit_error;
    };
    io.out.flush() catch {};
    io.err.flush() catch {};
    return code;
}

const Args = struct { patterns: []const []const u8, platform: ?[]const u8 = null };

/// The arguments, or the usage error's text.
fn parseArgs(a: Allocator, argv: []const []const u8) Allocator.Error!union(enum) { args: Args, usage: []const u8 } {
    var patterns: std.ArrayList([]const u8) = .empty;
    var args: Args = .{ .patterns = &.{} };
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        const platform = std.mem.eql(u8, arg, "--target-platforms") or std.mem.startsWith(u8, arg, "--target-platforms=");
        if (!platform) {
            if (std.mem.startsWith(u8, arg, "-")) return .{ .usage = try std.fmt.allocPrint(a, "unknown flag {s}", .{arg}) };
            try patterns.append(a, arg);
            continue;
        }
        const value = if (std.mem.indexOfScalar(u8, arg, '=')) |eq| arg[eq + 1 ..] else blk: {
            i += 1;
            if (i == argv.len) return .{ .usage = "no value for --target-platforms" };
            break :blk argv[i];
        };
        if (args.platform != null) return .{ .usage = "--target-platforms given twice" };
        args.platform = value;
    }
    if (patterns.items.len == 0) return .{ .usage = "give at least one PATTERN" };
    args.patterns = patterns.items;
    return .{ .args = args };
}

const Error = anyerror;

/// `run`, everything made in `a`, which the caller frees (an arena): an error of the machine (out of memory, a failed write) is
/// returned, not written.
pub fn runIn(a: Allocator, io: Io, argv: []const []const u8) Error!u8 {
    const args = switch (try parseArgs(a, argv)) {
        .args => |x| x,
        .usage => |why| {
            try io.err.print("{s}\n{s}", .{ why, usage_text });
            return exit_usage;
        },
    };
    var tf: tree.Failure = .{};
    const text = io.tree.read(a, "RULES.toml", &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => {
            try io.err.print("cannot read RULES.toml: {s}\n", .{tf.message});
            return exit_fail;
        },
    };
    const rules = try a.create(rules_toml.Rules);
    var refusal: rules_toml.Refusal = .{};
    rules.* = rules_toml.load(a, "RULES.toml", text, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => {
            try io.err.print("{s}\n", .{refusal.message});
            return exit_fail;
        },
    };
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = labels.Resolver.init(a, rules, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => {
            try io.err.print("{s}\n", .{lf.message});
            return exit_fail;
        },
    };
    var g = Graph.init(a, .{ .gpa = a, .rules = rules, .resolver = resolver, .repository = io.tree, .natives = try analyze.natives(a) });
    if (io.built) |b| b.root = try b.a.dupe(u8, resolver.root);
    var ms: query.write_graph.MemoryStore = .{ .a = a };
    const sandbox = io.sandbox.open(io.sandbox.ctx, a, ms.store()) catch |e| {
        if (e == error.OutOfMemory) return e;
        try io.err.print("cannot open the sandbox: {s}\n", .{@errorName(e)});
        return exit_error;
    };
    var r: Run = .{ .a = a, .io = io, .g = &g, .targets = config.configured.Targets.init(&g), .store = ms.store(), .sandbox = sandbox };
    return r.all(args) catch |e| switch (e) {
        error.Refused => {
            try io.err.print("{s}\n", .{g.message});
            return exit_fail;
        },
        else => return e,
    };
}

/// A target a pattern gave, and how: by its own label (`named`) or as one of a package's targets (`pattern`).
const Requested = struct { node: *const rule.Node, asked: config.configured.Asked };

/// The providers of each target built, by the SHA-256 of their blob: what a dependent's job reads back.
const Table = struct {
    entries: std.ArrayList(Entry) = .empty,

    const Entry = struct { sha256: [32]u8, collection: *const analysis.Collection };

    fn providers(tb: *Table) target_job.Providers {
        return .{ .ctx = tb, .read = read };
    }

    fn read(ctx: *anyopaque, a: Allocator, _: labels.ConfiguredLabel, bytes: []const u8) Allocator.Error!?*const analysis.Collection {
        const tb: *Table = @ptrCast(@alignCast(ctx));
        var d: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
        for (tb.entries.items) |e| if (std.mem.eql(u8, &e.sha256, &d)) {
            const c = try a.create(analysis.Collection);
            c.* = e.collection.*;
            return c;
        };
        // The build keeps the providers of every target it built, and a job reads only those of the targets built before it: a
        // collection not kept is refused by the job, naming the dependency.
        return null;
    }
};

/// Writes the error `e` the job answered for `label` that is neither a built target nor its failure (an error of the sandbox or the
/// store): `cannot build LABEL: E (SANDBOX'S ERROR) in the step STEP (action ACTION)`, the sandbox's error and the action when `f` has
/// them.
pub fn jobError(w: *Writer, label: []const u8, e: anyerror, f: target_job.Failure) Writer.Error!void {
    try w.print("cannot build {s}: {s}", .{ label, @errorName(e) });
    if (f.sandbox) |cause| try w.print(" ({s})", .{@errorName(cause)});
    try w.print(" in the step {s}", .{f.step});
    if (f.action.len != 0) try w.print(" (action {s})", .{f.action});
    try w.writeByte('\n');
}

/// What the build made at the output path `path`, among the outputs of `records` (each a target job's record, which lists every output
/// its actions made), a file's bytes read from `s`; everything made in `a`. A path inside a directory output (a projection of it) is
/// `inside`; a path no record holds is `error.OutputNotMade`.
pub fn outputAt(a: Allocator, s: graph.ObjectStore, records: []const []const ac.Output, path: []const u8) Error!Output.What {
    var inside = false;
    for (records) |outputs| {
        for (outputs) |o| {
            if (std.mem.eql(u8, o.path, path)) return switch (o.what) {
                .file => |f| .{ .file = .{ .mode = f.mode, .bytes = (try store.records.get_blob(a, s, f.blob)) orelse return error.OutputNotMade } },
                .directory => .directory,
                .symlink => |l| .{ .symlink = try a.dupe(u8, l) },
            };
            inside = inside or (o.what == .directory and path.len > o.path.len and std.mem.startsWith(u8, path, o.path) and path[o.path.len] == '/');
        }
    }
    return if (inside) .inside else error.OutputNotMade;
}

/// One run: the graph, the store, the keys of the targets built so far and their providers.
const Run = struct {
    a: Allocator,
    io: Io,
    g: *Graph,
    targets: config.configured.Targets,
    store: graph.ObjectStore,
    sandbox: executor.Sandbox,
    keys: std.ArrayList(target_job.DepKey) = .empty,
    table: Table = .{},
    /// The configured label of each target built, and its result.
    done: std.StringHashMapUnmanaged(target_job.Built) = .empty,

    fn all(r: *Run, args: Args) Error!u8 {
        const flag = if (args.platform) |p| try r.platform(p) else null;
        var nodes: std.ArrayList(*const Node) = .empty;
        var skipped: std.ArrayList([]const u8) = .empty;
        for (try r.patterns(args.patterns)) |q| {
            const cfg = try r.a.create(config.Configuration);
            cfg.* = try config.platform.targetConfiguration(r.g, q.node, flag);
            const constructed = try config.modifier.targetConfiguration(r.g, q.node, cfg);
            const n = try r.targets.requested(q.node, constructed, q.asked) orelse {
                try skipped.append(r.a, try config.data.configured(q.node.label, constructed).text(r.a));
                continue;
            };
            for (nodes.items) |m| {
                if (m == n) break;
            } else try nodes.append(r.a, n);
        }
        if (skipped.items.len != 0) {
            try r.io.err.print("Skipped {d} incompatible targets:\n", .{skipped.items.len});
            for (skipped.items) |s| try r.io.err.print("  {s}\n", .{s});
        }
        for (nodes.items) |n| {
            if (try r.build(n)) |code| return code;
        }
        if (r.io.built) |b| {
            for (nodes.items) |n| try b.made.append(b.a, try r.made(b.a, n));
        }
        return exit_ok;
    }

    /// The platform `--target-platforms` names: a platform's name in RULES.toml's `[platforms]`, or its label.
    fn platform(r: *Run, p: []const u8) Error!labels.Label {
        if (try config.platform.named(r.g, p)) |l| return l;
        var lf: labels.Failure = .{};
        return r.g.o.resolver.label(r.a, p, .relative, .{ .cell = r.g.o.resolver.root }, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return r.g.refuse("--target-platforms `{s}`: {s}", &.{ p, lf.message }),
        };
    }

    /// The targets of `texts`, in the order they give them: a target by its label, or every target of a package.
    fn patterns(r: *Run, texts: []const []const u8) Error![]const Requested {
        var out: std.ArrayList(Requested) = .empty;
        for (texts) |p| {
            var lf: labels.Failure = .{};
            const pattern = r.g.o.resolver.pattern(r.a, p, .relative, .{ .cell = r.g.o.resolver.root }, &lf) catch |e| switch (e) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidLabel => return r.g.refuse("Error parsing target pattern `{s}`: {s}", &.{ p, lf.message }),
            };
            switch (pattern) {
                .target => |l| try out.append(r.a, .{ .node = try r.g.node(l), .asked = .named }),
                .package => |cp| for ((try r.g.package(cp)).nodes) |*n| try out.append(r.a, .{ .node = n, .asked = .pattern }),
                .recursive => return r.g.refuse("build: the recursive pattern `{s}` is not taken: give a target or a package", &.{p}),
            }
        }
        return out.items;
    }

    /// Builds `n` after each of its dependencies, each once: null when it was built, else the exit code of the build, its failure
    /// written.
    fn build(r: *Run, n: *const Node) Error!?u8 {
        const label = try n.label.text(r.a);
        if (r.done.contains(label)) return null;
        for (n.deps) |d| {
            if (try r.build(d)) |code| return code;
        }
        // A configuration named `<...>` (`<unspecified>`) is no platform's: the job then configures the target as cquery does.
        const for_platform: ?[]const u8 = if (std.mem.startsWith(u8, n.label.cfg.name, "<")) null else n.label.cfg.name;
        var in: target_job.Inputs = .{
            .tree = r.io.tree,
            .store = r.store,
            .target = try n.node.label.text(r.a),
            .platform = for_platform,
            .who = who,
            .expected = undefined,
            .deps = r.keys.items,
            .engine = engine_version,
            .project_root = project_root,
            .sandbox = r.sandbox,
            .providers = r.table.providers(),
        };
        var failure: target_job.Failure = .{};
        const keyed = target_job.finalKey(r.a, in, &failure) catch |e| return try r.failed(label, e, failure);
        switch (keyed) {
            .refused => |x| return try r.refused(label, x.message, x.rendered),
            // A job that configures the target otherwise than the build (a configuration no platform's, as a transition gives)
            // stores its result under its own label: the job of a dependent, which names this one by the build's label, refuses it.
            .key => |k| in.expected = k.digest,
        }
        const o = target_job.run(r.a, in, &failure) catch |e| return try r.failed(label, e, failure);
        switch (o) {
            .built => |b| {
                try r.keys.append(r.a, .{ .label = b.label, .key = b.record.key });
                try r.table.entries.append(r.a, .{ .sha256 = b.record.providers.sha256, .collection = b.providers });
                try r.done.put(r.a, label, b);
                return null;
            },
            .failed => |f| return try r.actionFailed(label, f),
            .refused => |x| return try r.refused(label, x.message, x.rendered),
            .pending => |p| return try r.refused(label, try std.fmt.allocPrint(r.a, "{d} dynamic steps cannot run: the first waits for {s}", .{ p.steps.len, p.steps[0].waits }), ""),
            // The store is the run's own, and each target is built once: no record is there before its job.
            .hit => unreachable,
        }
    }

    /// Writes the failure of the action of `f` as Buck2 writes it, and answers `exit_fail`.
    fn actionFailed(r: *Run, label: []const u8, f: target_job.Failed) Error!u8 {
        const w = r.io.err;
        try w.print("Action failed: {s} ({s})\n", .{ label, f.action });
        switch (f.status) {
            .exited => |c| try w.print("Local command returned non-zero exit code {d}\n", .{c}),
            .signaled => |s| try w.print("Local command was killed by signal {d}\n", .{s}),
            .timed_out => try w.writeAll("Local command timed out\n"),
        }
        for ([_]struct { []const u8, ac.Blob }{ .{ "stdout", f.stdout }, .{ "stderr", f.stderr } }) |s| {
            // The job stored both logs before it answered.
            const bytes = (try store.records.get_blob(r.a, r.store, s[1])).?;
            if (bytes.len == 0) continue;
            try w.print("{s}:\n{s}", .{ s[0], bytes });
            if (bytes[bytes.len - 1] != '\n') try w.writeByte('\n');
        }
        return r.buildFailed(label);
    }

    /// Writes the job's refusal of `label` (the diagnostic of a failed analysis after its message, as engine/analyze's command writes
    /// one), and answers `exit_fail`.
    fn refused(r: *Run, label: []const u8, message: []const u8, rendered: []const u8) Error!u8 {
        try r.io.err.print("{s}\n", .{message});
        if (rendered.len != 0) {
            try r.io.err.writeAll(rendered);
            if (rendered[rendered.len - 1] != '\n') try r.io.err.writeByte('\n');
        }
        return r.buildFailed(label);
    }

    fn buildFailed(r: *Run, label: []const u8) Error!u8 {
        try r.io.err.print("BUILD FAILED\nFailed to build '{s}'\n", .{label});
        return exit_fail;
    }

    /// Writes an error of the job that is not the build's (`jobError`), and answers `exit_error`.
    fn failed(r: *Run, label: []const u8, e: anyerror, f: target_job.Failure) Error!u8 {
        if (e == error.OutOfMemory) return e;
        try jobError(r.io.err, label, e, f);
        return exit_error;
    }

    /// The default outputs of `n`, built, made in `a`.
    fn made(r: *Run, a: Allocator, n: *const Node) Error!Made {
        const b = r.done.get(try n.label.text(r.a)).?;
        // Every analysis gives a `DefaultInfo` (engine/analysis's collection.zig refuses one that does not).
        const info = b.providers.get(analysis.builtin.named("DefaultInfo")).?;
        var outs: std.ArrayList(Output) = .empty;
        // A default output may be an output of any target the build made: one a dependency made, given on.
        var records: std.ArrayList([]const ac.Output) = .empty;
        var each = r.done.valueIterator();
        while (each.next()) |d| try records.append(r.a, d.record.outputs);
        for (info.get("default_outputs").?.list.items.items) |v| {
            const x = analysis.Artifact.fromValue(v).?;
            const path = switch (try analysis.artifact.location(r.a, x)) {
                .output => |p| p,
                // A source file is not an output of the build: Buck2's report gives its path in the tree, which no case reads.
                .source => continue,
            };
            try outs.append(a, .{ .path = try a.dupe(u8, path), .what = try outputAt(a, r.store, records.items, path) });
        }
        return .{ .label = try a.dupe(u8, try n.node.label.text(r.a)), .outputs = outs.items };
    }
};
