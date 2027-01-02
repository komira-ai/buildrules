//! `buildrules graph build --tree DIR --trunk N --out DIR [--space SPACE] [--base DIGEST --edited FILE] [--configure] [--target-platform LABEL]
//! [--config SECTION.KEY=VALUE]... [--cell-dir CELL=DIR]...`: the graph of a checkout, produced by the engine (produce.zig) and written to a
//! store as trunk N of a space. The command line opens what the arguments name (`parse` reads them); `run` is handed what it opened.
//!
//! - `--tree DIR`: the checkout, RULES.toml at its root. Its build files are read as Buck2 names them, `BUCK`, whatever RULES.toml's
//!   `build_file_name` says.
//! - `--trunk N`: the trunk the graph is written as.
//! - `--out DIR`: the store the graph is written to (graphstore's directory store).
//! - `--space SPACE`: the space of the store; `main` without it.
//! - `--base DIGEST --edited FILE`: the graph is made as a delta on the manifest DIGEST of the space, which holds the trunk before N: FILE
//!   lists the paths edited since its tree, one per line, from the root of the checkout. Only the packages those edits touch are evaluated
//!   again (delta.zig); the rest is the base graph's. Without them, every package is evaluated and the graph is a base.
//! - `--configure`: the graph has table `configured` (configured.zig).
//! - `--target-platform LABEL`: the platform the targets of table `configured` are configured for; without it, each target's own.
//! - `--config SECTION.KEY=VALUE`: a `-c` Buck2's query is run with; `read_config` answers these, and the default of any other key (engine/rule's
//!   buck2_config.zig). RULES.toml's `[config]` is not read.
//! - `--cell-dir CELL=DIR`: DIR holds the tree of the external cell CELL of RULES.toml, checked against its pin.
//!
//! A delta is made with the flags its base was: the graph records neither `--config` nor `--configure`'s platform.
//!
//! The report, on the output stream, as `graph from-buck2` prints its own and one line more:
//!
//! ```
//! manifest 0b8c...
//! trunk 2
//! packages 12 (evaluated 2, reused 10, failed 0)
//! graph: 40 targets, 55 edges, 90 files
//! table attrs: 42 rows, 0 tombstones
//! ...
//! ```
//!
//! then a `table` line for each table the graph lists, in the order of their names. Each package that failed to evaluate is named on the
//! error stream, with the first line of the message its row holds, and the run goes on (the `validity` table records the failure).
//!
//! Exit codes: 0 the graph was written; 1 the checkout, the base graph, the list of edited paths or the store was refused (the reason on the
//! error stream); 2 usage.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const check_corpus = @import("check_corpus");
const bg = @import("buck2_graph");
const base = @import("base.zig");
const delta = @import("delta.zig");
const produce = @import("produce.zig");
const fb = bg.from_buck2;
const gs = bg.graph;

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

pub const usage_text =
    \\usage: buildrules graph build --tree DIR --trunk N --out DIR [--space SPACE] [--base DIGEST --edited FILE] [--configure]
    \\                              [--target-platform LABEL] [--config SECTION.KEY=VALUE]... [--cell-dir CELL=DIR]...
    \\
    \\Evaluates the packages of the checkout DIR (RULES.toml at its root) through the build engine and writes their graph
    \\to the store in DIR --out as trunk N of the space SPACE (main without it).
    \\--base DIGEST --edited FILE make a delta on the manifest DIGEST, which holds the trunk before N: FILE lists the paths
    \\edited since, one per line, and only the packages they touch are evaluated again. --configure adds table `configured`
    \\(for the platform --target-platform names, else each target's own). --config gives each -c Buck2's query is run with;
    \\--cell-dir the tree of an external cell. Exit 0 when the graph is written, 1 when it was refused.
    \\
;

/// `--cell-dir CELL=DIR`.
pub const CellDir = struct { cell: []const u8, dir: []const u8 };

/// `--base DIGEST --edited FILE`, as written.
pub const BaseArgs = struct { digest: gs.Digest, edited: []const u8 };

/// The arguments, as written.
pub const Args = struct {
    tree: []const u8,
    trunk: u64,
    out: []const u8,
    space: []const u8 = "main",
    base: ?BaseArgs = null,
    configure: bool = false,
    target_platform: ?[]const u8 = null,
    config: []const rule.buck2_config.Setting = &.{},
    cell_dirs: []const CellDir = &.{},
};

pub const Parsed = union(enum) { args: Args, usage: []const u8 };

/// Every flag of the command.
const Flag = enum { @"--tree", @"--trunk", @"--out", @"--space", @"--base", @"--edited", @"--configure", @"--target-platform", @"--config", @"--cell-dir" };

/// The arguments `argv` (those after `graph build`), or why they are not the command's.
pub fn parse(a: Allocator, argv: []const []const u8) Allocator.Error!Parsed {
    var values: [@typeInfo(Flag).@"enum".fields.len]?[]const u8 = @splat(null);
    var settings: std.ArrayList(rule.buck2_config.Setting) = .empty;
    var cells: std.ArrayList(CellDir) = .empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const name = argv[i];
        const flag = std.meta.stringToEnum(Flag, name) orelse return problem(a, &.{ "unknown argument ", name });
        const held = &values[@intFromEnum(flag)];
        if (flag == .@"--configure") {
            if (held.* != null) return problem(a, &.{ name, " given twice" });
            held.* = "";
            continue;
        }
        if (i + 1 == argv.len) return problem(a, &.{ name, " needs a value" });
        i += 1;
        const value = argv[i];
        switch (flag) {
            .@"--config" => try settings.append(a, setting(value) orelse return problem(a, &.{ "--config takes SECTION.KEY=VALUE, not ", value })),
            .@"--cell-dir" => {
                const c = cellDir(value) orelse return problem(a, &.{ "--cell-dir takes CELL=DIR, not ", value });
                for (cells.items) |x| {
                    if (std.mem.eql(u8, x.cell, c.cell)) return problem(a, &.{ "--cell-dir names the cell ", c.cell, " twice" });
                }
                try cells.append(a, c);
            },
            else => {
                if (held.* != null) return problem(a, &.{ name, " given twice" });
                held.* = value;
            },
        }
    }
    const trunk_text = values[@intFromEnum(Flag.@"--trunk")] orelse return .{ .usage = "give the trunk: --trunk N" };
    const trunk = std.fmt.parseUnsigned(u64, trunk_text, 10) catch return problem(a, &.{ "--trunk takes a number, not ", trunk_text });
    const space = values[@intFromEnum(Flag.@"--space")] orelse "main";
    if (!gs.manifest.validName(space)) return problem(a, &.{ "--space takes a name, not ", space });
    const digest = values[@intFromEnum(Flag.@"--base")];
    const edited = values[@intFromEnum(Flag.@"--edited")];
    if ((digest == null) != (edited == null)) return .{ .usage = "give --base and --edited together, or neither" };
    const base_args: ?BaseArgs = if (digest) |hex| .{
        .digest = digestOf(hex) orelse return problem(a, &.{ "--base takes a manifest digest (64 hex digits), not ", hex }),
        .edited = edited.?,
    } else null;
    const configure = values[@intFromEnum(Flag.@"--configure")] != null;
    const platform = values[@intFromEnum(Flag.@"--target-platform")];
    if (platform != null and !configure) return .{ .usage = "--target-platform needs --configure" };
    return .{ .args = .{
        .tree = values[@intFromEnum(Flag.@"--tree")] orelse return .{ .usage = "give the checkout: --tree DIR" },
        .trunk = trunk,
        .out = values[@intFromEnum(Flag.@"--out")] orelse return .{ .usage = "give the store: --out DIR" },
        .space = space,
        .base = base_args,
        .configure = configure,
        .target_platform = platform,
        .config = settings.items,
        .cell_dirs = cells.items,
    } };
}

/// The usage error that is the concatenation of `parts`.
fn problem(a: Allocator, parts: []const []const u8) Allocator.Error!Parsed {
    return .{ .usage = try std.mem.concat(a, u8, parts) };
}

/// `SECTION.KEY=VALUE` as a setting; null when it is not of that form.
fn setting(text: []const u8) ?rule.buck2_config.Setting {
    const eq = std.mem.indexOfScalar(u8, text, '=') orelse return null;
    const dot = std.mem.indexOfScalar(u8, text[0..eq], '.') orelse return null;
    if (dot == 0 or dot + 1 == eq) return null;
    return .{ .section = text[0..dot], .key = text[dot + 1 .. eq], .value = text[eq + 1 ..] };
}

/// `CELL=DIR`; null when it is not of that form.
fn cellDir(text: []const u8) ?CellDir {
    const eq = std.mem.indexOfScalar(u8, text, '=') orelse return null;
    if (eq == 0 or eq + 1 == text.len) return null;
    return .{ .cell = text[0..eq], .dir = text[eq + 1 ..] };
}

/// The manifest digest `hex` writes; null when it is not 64 hex digits.
fn digestOf(hex: []const u8) ?gs.Digest {
    if (hex.len != 2 * @sizeOf(gs.Digest)) return null;
    var d: gs.Digest = undefined;
    _ = std.fmt.hexToBytes(&d, hex) catch return null;
    return d;
}

/// The tree of an external cell, opened from `--cell-dir`.
pub const CellTree = struct { cell: []const u8, tree: tree.Tree };

/// The delta's base: the manifest it is made on, and the text of the file of edited paths.
pub const Base = struct { digest: gs.Digest, edited: []const u8 };

/// What table `configured` is made with: the text of `--target-platform`, and the version of the engine.
pub const Configuring = struct { platform: ?[]const u8 = null, engine: []const u8 };

/// What `run` reads and writes: the opened checkout and cells, the store, and the text of the file the arguments name.
pub const Io = struct {
    /// The sessions of the packages.
    gpa: Allocator,
    out: *Writer,
    err: *Writer,
    /// The checkout (`--tree`).
    repo: tree.Tree,
    /// The tree of each `--cell-dir`.
    cells: []const CellTree = &.{},
    /// The store (`--out`), and the space and trunk the graph is written as.
    store: gs.ObjectStore,
    space: []const u8 = "main",
    trunk: u64,
    /// `--base` and the text of `--edited`; null: a base graph.
    base: ?Base = null,
    /// `--configure`; null: the graph has no table `configured`.
    configure: ?Configuring = null,
    /// `--config`.
    config: []const rule.buck2_config.Setting = &.{},
    /// The machine `host_info()` describes: the command line's own.
    machine: rule.load_natives.Machine = .{},
};

/// Produces the graph and writes it with its report; answers the exit code.
pub fn run(io: Io) u8 {
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    return runIn(arena.allocator(), io) catch {
        say(io.err, &.{"out of memory"});
        return exit_fail;
    };
}

/// `run` with every allocation of the command's own made from `a`: `run` gives it an arena, and a test gives it an allocator that refuses.
pub fn runIn(a: Allocator, io: Io) Allocator.Error!u8 {
    var tf: tree.Failure = .{};
    const text = io.repo.read(a, produce.rules_file, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return fail(io.err, &.{ "cannot read RULES.toml: ", tf.message }),
    };
    var refusal: rules_toml.Refusal = .{};
    const rules = try a.create(rules_toml.Rules);
    rules.* = rules_toml.load(a, produce.rules_file, text, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => return fail(io.err, &.{refusal.message}),
    };
    rules.build_file_name = check_corpus.evaluate.build_file;
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = labels.Resolver.init(a, rules, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return fail(io.err, &.{lf.message}),
    };
    const mounts = try a.alloc(tree.loader.Mount, io.cells.len);
    for (io.cells, mounts) |c, *m| {
        const pin = for (rules.external_cells) |*x| {
            if (std.mem.eql(u8, x.name, c.cell)) break x;
        } else return fail(io.err, &.{ "--cell-dir names `", c.cell, "`, which is not an external cell of RULES.toml" });
        const external = try a.create(tree.ExternalTree);
        external.* = tree.ExternalTree.init(a, c.tree, rules, pin);
        m.* = .{ .cell = c.cell, .tree = external.tree() };
    }
    var configure: ?produce.Configure = null;
    if (io.configure) |c| {
        var platform: ?labels.Label = null;
        if (c.platform) |p| platform = resolver.label(a, p, .absolute, .{ .cell = resolver.root }, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return fail(io.err, &.{ "--target-platform: ", lf.message }),
        };
        configure = .{ .platform = platform, .engine = c.engine };
    }
    const options: produce.Options = .{
        .gpa = io.gpa,
        .rules = rules,
        .resolver = resolver,
        .repository = io.repo,
        .external = mounts,
        .machine = io.machine,
        .buck2_config = io.config,
        .configure = configure,
    };

    var why: []const u8 = "";
    var made: produce.Produced = undefined;
    if (io.base) |b| {
        const edited = try editedPaths(a, b.edited, &why) orelse return fail(io.err, &.{ "the list of edited paths: ", why });
        var reader = gs.GraphReader.open(io.gpa, io.store, io.space, .{ .manifest = b.digest }) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return fail(io.err, &.{ "cannot read the base graph: ", @errorName(e) }),
        };
        defer reader.deinit();
        const held = base.read(a, &reader, &why) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => return fail(io.err, &.{why}),
        };
        if (io.trunk != held.trunk + 1) return fail(io.err, &.{ "the trunk is not the one after the base graph's: the base is trunk ", try std.fmt.allocPrint(a, "{d}", .{held.trunk}) });
        made = delta.delta(a, options, held, edited, &why) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => return fail(io.err, &.{why}),
        };
    } else {
        made = produce.full(a, options, &why) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => return fail(io.err, &.{why}),
        };
    }
    defer made.graph.deinit();

    const written = (if (io.base) |b|
        fb.writeDelta(io.gpa, io.store, io.space, io.trunk, &made.graph, b.digest)
    else
        fb.writeBase(io.gpa, io.store, io.space, io.trunk, &made.graph)) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return fail(io.err, &.{ "cannot write the graph: ", @errorName(e) }),
    };
    // Each package that failed, by the first line of its message: the rest of it is in its `validity` row.
    for (made.failed) |f| say(io.err, &.{ "package ", f.package, " failed: ", std.mem.sliceTo(f.message, '\n') });
    return report(a, io, made, written);
}

/// The paths `text` lists, one per line (a line's carriage return is not part of the path, an empty line is no path); null when one is not a
/// path of the tree, `why` saying which.
fn editedPaths(a: Allocator, text: []const u8, why: *[]const u8) Allocator.Error!?[]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const path = std.mem.trimEnd(u8, raw, "\r");
        if (path.len == 0) continue;
        var tf: tree.Failure = .{};
        tree.checkPath(a, path, &tf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.TreeFailed => {
                why.* = tf.message;
                return null;
            },
        };
        try out.append(a, path);
    }
    return out.items;
}

/// A table, and the rows `written` says it got.
const Counted = struct { name: []const u8, count: fb.Count };

fn byName(_: void, x: Counted, y: Counted) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// Writes the report the file comment shows, and answers the exit code.
fn report(a: Allocator, io: Io, made: produce.Produced, written: fb.Written) Allocator.Error!u8 {
    const w = io.out;
    var tables: std.ArrayList(Counted) = .empty;
    try tables.ensureTotalCapacity(a, bg.tables.names.len + 3);
    for (bg.tables.names, written.counts) |name, c| tables.appendAssumeCapacity(.{ .name = name, .count = c });
    if (io.configure != null) tables.appendAssumeCapacity(.{ .name = bg.configured.name, .count = written.configured });
    tables.appendAssumeCapacity(.{ .name = bg.validity.name, .count = written.validity });
    tables.appendAssumeCapacity(.{ .name = bg.tables.loads_name, .count = written.loads });
    std.mem.sort(Counted, tables.items, {}, byName);
    const g = &made.graph;
    line(w, "manifest {x}\n", .{written.digest[0..]});
    line(w, "trunk {d}\n", .{io.trunk});
    line(w, "packages {d} (evaluated {d}, reused {d}, failed {d})\n", .{ made.packages, made.evaluated, made.reused, made.failed.len });
    line(w, "graph: {d} targets, {d} edges, {d} files\n", .{ g.of(.targets).len, g.of(.edges).len, g.of(.files).len });
    for (tables.items) |t| line(w, "table {s}: {d} rows, {d} tombstones\n", .{ t.name, t.count.rows, t.count.tombstones });
    w.flush() catch {};
    return exit_ok;
}

/// `w.print(fmt, args)`; a line that cannot be written is dropped: the exit code says the outcome of the run either way.
fn line(w: *Writer, comptime fmt: []const u8, args: anytype) void {
    w.print(fmt, args) catch return;
}

/// Writes `parts` to `w` one after the other, and stops at the first that cannot be written: the exit code still says what happened.
fn writeParts(w: *Writer, parts: []const []const u8) void {
    for (parts) |part| w.writeAll(part) catch return;
}

/// Writes `buildrules: graph build: ` and `parts` on one line to `err`.
pub fn say(err: *Writer, parts: []const []const u8) void {
    writeParts(err, &.{"buildrules: graph build: "});
    writeParts(err, parts);
    writeParts(err, &.{"\n"});
}

/// `say`, and exit 1.
pub fn fail(err: *Writer, parts: []const []const u8) u8 {
    say(err, parts);
    return exit_fail;
}

/// `say` the usage error `why`, then the usage, and exit 2.
pub fn usage(err: *Writer, why: []const u8) u8 {
    say(err, &.{why});
    writeParts(err, &.{usage_text});
    return exit_usage;
}
