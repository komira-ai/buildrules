//! `buildrules audit-actions`: the actions the engine gives targets of a checkout, in the canonical form (canonical.zig), and their comparison
//! with Buck2's for the same targets (compare.zig). The command line opens what the arguments name (`parse` reads them); `run` is handed what
//! it opened. Three forms:
//!
//! - `audit-actions [--repo DIR] [--cell-dir CELL=DIR]... [--config SECTION.KEY=VALUE]... [--platform LABEL] TARGET...`: each TARGET analysed,
//!   configured for `--platform`, else for the platform Buck2 gives it (its `default_target_platform`, else RULES.toml's platform
//!   detectors), and its actions printed, one canonical line each. A target whose analysis fails prints its error on the error stream and
//!   the others are still printed.
//! - `audit-actions --bxl [--sample FILE]`: the BXL script that prints Buck2's side (bxl.zig), over the targets of the sample FILE, else over
//!   `//...`.
//! - `audit-actions [--repo DIR] [--cell-dir CELL=DIR]... [--config SECTION.KEY=VALUE]... --against FILE [--listed FILE] [--sample FILE
//!   [--kinds FILE]] [--summary FILE [--name NAME]]`: each target of FILE, what the script printed, analysed by the engine for the platform
//!   Buck2 configured it for, and the two compared; each difference looked up in the page of listed differences (listed.zig).
//!
//! The flags:
//!
//! - `--repo DIR`: the checkout, RULES.toml at its root; the working directory when not given. Its build files are read as Buck2 names
//!   them, `BUCK`, whatever RULES.toml's `build_file_name` says. RULES.toml's `execution_platforms` are the platforms the engine runs the
//!   actions on: those Buck2's `[build] execution_platforms` registers, in its order.
//! - `--cell-dir CELL=DIR`: DIR holds the tree of the external cell CELL of RULES.toml, checked against its pin.
//! - `--config SECTION.KEY=VALUE`: a `-c` Buck2 was run with; `read_config` answers these, and the default of any other key.
//! - `--sample FILE`: the hand-written sample of targets, one label `cell//pkg:name` a line, then, for a target that is not for its default
//!   platform, the label of the target platform to configure it for (`#` begins a comment line; blank lines are skipped), each target once. With `--against`, Buck2's listing must hold exactly its targets: a sample target Buck2 left out (incompatible
//!   with its platform) or a target the sample does not hold fails the run.
//! - `--kinds FILE`: what `buck2 uquery //... --output-all-attributes --json` printed for the checkout. Every rule kind (`buck.type`) of its
//!   targets has a target in the sample, else the kind is a difference of the field `kind`, named in the place of the target.
//! - `--listed FILE`: the page of listed differences (docs/action-differences.md); without it, no difference is listed.
//! - `--summary FILE`: the report is also appended to FILE as Markdown, for the page of a CI check; `--name NAME` is the repository it names,
//!   else the `--repo` DIR as written.
//!
//! The report: one line per difference, `listed: CELLS` or `unlisted: CELLS` (CELLS are the row's first three cells, listed.zig's `cells`)
//! followed by the two texts, then `stale: ROW` for each row of the page that lists no difference (a row of a target the listing does not
//! hold, or of the field `kind` in a run without `--kinds`, lists none this run could find, and is passed over), then the counts:
//!
//! ```
//! unlisted: | argv | `root//pkg:t` | `$OUT(root//pkg:t)/t.o` | Buck2 "[cc, -c, x.c]" | the engine "[cc, x.c, -c]" |
//! targets 2 (failed in both 0), actions 3/4 equal, differences 1 (listed 0, unlisted 1, stale 0)
//! ```
//!
//! `targets` counts the targets Buck2 listed, `failed in both` those both sides failed to analyse, and `actions E/A equal` how many of
//! Buck2's A actions the engine gives equal (compare.zig). A listing that names no target fails: nothing was compared.
//!
//! Exit codes: 0 every difference is listed, no row is stale and a target was compared (or every target printed, in the first form); 1 a
//! difference is not listed, a row is stale, no target was compared, a target failed to analyse (the first form), or the checkout, a file
//! or the listing was refused (the reason on the error stream); 2 usage. A report or a summary that cannot be written does not change the
//! code: it is the outcome of the comparison.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const aquery = @import("aquery");
const listing = aquery.listing;
const bxl = @import("bxl.zig");
const canonical = @import("canonical.zig");
const compare = @import("compare.zig");
const listed = @import("listed.zig");

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

pub const usage_text =
    \\usage: buildrules audit-actions [--repo DIR] [--cell-dir CELL=DIR]... [--config SECTION.KEY=VALUE]... [--platform LABEL] TARGET...
    \\       buildrules audit-actions --bxl [--sample FILE]
    \\       buildrules audit-actions [--repo DIR] [--cell-dir CELL=DIR]... [--config SECTION.KEY=VALUE]... --against FILE [--listed FILE]
    \\                                [--sample FILE [--kinds FILE]] [--summary FILE [--name NAME]]
    \\
    \\Prints the actions the build engine gives each TARGET of the checkout DIR (RULES.toml at its root; the working
    \\directory by default), one line each: its category, identifier, command line, inputs and outputs, output paths
    \\written the same whichever build system laid them out. --bxl prints the BXL script that prints Buck2's actions
    \\for the targets of the sample FILE (else every target of the root cell); --against compares what it printed with
    \\the engine's, one line per difference, `listed` when the page of listed differences (--listed) has its row, then
    \\the counts. --sample holds the listing to the sample's targets, and --kinds (Buck2's uquery output) the sample to
    \\every rule kind of the checkout. --summary appends the report to FILE as Markdown. Exit 0 when every difference is
    \\listed and every row of the page lists one, 1 otherwise.
    \\
;

/// `--cell-dir CELL=DIR`.
pub const CellDir = struct { cell: []const u8, dir: []const u8 };

/// The arguments, as written.
pub const Args = struct {
    repo: []const u8 = ".",
    cell_dirs: []const CellDir = &.{},
    config: []const rule.buck2_config.Setting = &.{},
    platform: ?[]const u8 = null,
    targets: []const []const u8 = &.{},
    bxl: bool = false,
    against: ?[]const u8 = null,
    listed: ?[]const u8 = null,
    sample: ?[]const u8 = null,
    kinds: ?[]const u8 = null,
    summary: ?[]const u8 = null,
    name: ?[]const u8 = null,
};

pub const Parsed = union(enum) { args: Args, usage: []const u8 };

/// The arguments `argv` (those after `audit-actions`), or why they are not the command's.
pub fn parse(a: Allocator, argv: []const []const u8) Allocator.Error!Parsed {
    var x: Args = .{};
    var repo: ?[]const u8 = null;
    var settings: std.ArrayList(rule.buck2_config.Setting) = .empty;
    var cells: std.ArrayList(CellDir) = .empty;
    var targets: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const flag = argv[i];
        if (std.mem.eql(u8, flag, "--bxl")) {
            if (x.bxl) return .{ .usage = "--bxl given twice" };
            x.bxl = true;
            continue;
        }
        if (!std.mem.startsWith(u8, flag, "--")) {
            try targets.append(a, flag);
            continue;
        }
        // The flags given once each hold their value in a slot; `--config` and `--cell-dir` are given as often as needed.
        const slots = [_]struct { []const u8, *?[]const u8 }{
            .{ "--repo", &repo },       .{ "--platform", &x.platform }, .{ "--against", &x.against }, .{ "--listed", &x.listed },
            .{ "--sample", &x.sample }, .{ "--kinds", &x.kinds },       .{ "--summary", &x.summary }, .{ "--name", &x.name },
        };
        var slot: ?*?[]const u8 = null;
        for (slots) |s| {
            if (std.mem.eql(u8, flag, s[0])) slot = s[1];
        }
        if (slot == null and !std.mem.eql(u8, flag, "--config") and !std.mem.eql(u8, flag, "--cell-dir"))
            return .{ .usage = try std.mem.concat(a, u8, &.{ "unknown argument ", flag }) };
        if (i + 1 == argv.len) return .{ .usage = try std.mem.concat(a, u8, &.{ flag, " needs a value" }) };
        i += 1;
        const value = argv[i];
        if (slot) |held| {
            if (held.* != null) return .{ .usage = try std.mem.concat(a, u8, &.{ flag, " given twice" }) };
            held.* = value;
            continue;
        }
        if (std.mem.eql(u8, flag, "--config")) {
            const eq = std.mem.indexOfScalar(u8, value, '=');
            const dot = std.mem.indexOfScalar(u8, value[0 .. eq orelse 0], '.');
            if (eq == null or dot == null or dot.? == 0 or dot.? + 1 == eq.?)
                return .{ .usage = try std.mem.concat(a, u8, &.{ "--config takes SECTION.KEY=VALUE, not ", value }) };
            try settings.append(a, .{ .section = value[0..dot.?], .key = value[dot.? + 1 .. eq.?], .value = value[eq.? + 1 ..] });
            continue;
        }
        // `--cell-dir`, the one flag left.
        const eq = std.mem.indexOfScalar(u8, value, '=') orelse 0;
        if (eq == 0 or eq + 1 == value.len) return .{ .usage = try std.mem.concat(a, u8, &.{ "--cell-dir takes CELL=DIR, not ", value }) };
        for (cells.items) |c| {
            if (std.mem.eql(u8, c.cell, value[0..eq])) return .{ .usage = try std.mem.concat(a, u8, &.{ "--cell-dir names the cell ", c.cell, " twice" }) };
        }
        try cells.append(a, .{ .cell = value[0..eq], .dir = value[eq + 1 ..] });
    }
    x.repo = repo orelse ".";
    x.config = settings.items;
    x.cell_dirs = cells.items;
    x.targets = targets.items;
    return if (try refusal(a, x, repo != null)) |why| .{ .usage = why } else .{ .args = x };
}

/// Why the flags `x` do not make one of the three forms (the file comment), or null; `repo`: `--repo` was given.
fn refusal(a: Allocator, x: Args, repo: bool) Allocator.Error!?[]const u8 {
    const given = [_]struct { []const u8, bool }{
        .{ "--repo", repo },                   .{ "--cell-dir", x.cell_dirs.len != 0 }, .{ "--config", x.config.len != 0 },
        .{ "--platform", x.platform != null }, .{ "a TARGET", x.targets.len != 0 },     .{ "--against", x.against != null },
        .{ "--listed", x.listed != null },     .{ "--sample", x.sample != null },       .{ "--kinds", x.kinds != null },
        .{ "--summary", x.summary != null },   .{ "--name", x.name != null },
    };
    // What each form takes: the flags of `given` by their index.
    const takes: []const usize = if (x.bxl) &.{7} else if (x.against != null) &.{ 0, 1, 2, 5, 6, 7, 8, 9, 10 } else &.{ 0, 1, 2, 3, 4 };
    const form = if (x.bxl) "--bxl" else if (x.against != null) "--against" else "a TARGET";
    for (given, 0..) |g, k| {
        if (!g[1] or std.mem.indexOfScalar(usize, takes, k) != null) continue;
        return try std.mem.concat(a, u8, &.{ g[0], " is not given with ", form });
    }
    if (!x.bxl and x.against == null and x.targets.len == 0) return "give a TARGET, --bxl or --against FILE";
    if (x.kinds != null and x.sample == null) return "--kinds is given with --sample";
    if (x.name != null and x.summary == null) return "--name is given with --summary";
    return null;
}

/// Where the summary goes (`--summary`), and the repository it names (`--name`).
pub const Summary = struct { writer: *Writer, name: []const u8 };

/// The tree of an external cell, opened from `--cell-dir`.
pub const CellTree = struct { cell: []const u8, tree: tree.Tree };

/// A file the arguments name: its name, as a refusal of it gives it, and its text.
pub const File = struct { name: []const u8, text: []const u8 };

/// What `run` reads: the opened checkout and cells, and the texts of the files the arguments name.
pub const Io = struct {
    /// The sessions of the packages.
    gpa: Allocator,
    out: *Writer,
    err: *Writer,
    args: Args,
    /// The checkout (`--repo`); not read with `--bxl`.
    repo: tree.Tree,
    /// The tree of each `--cell-dir`.
    cells: []const CellTree = &.{},
    /// The texts of `--against`, `--listed`, `--sample` and `--kinds`, each null when not given.
    against: ?File = null,
    listed: ?File = null,
    sample: ?File = null,
    kinds: ?File = null,
    /// `--summary` and `--name`; null: no summary.
    summary: ?Summary = null,
    /// The machine `host_info()` describes: the command line's own.
    machine: rule.load_natives.Machine = .{},
};

/// Runs the command of `io.args`; answers the exit code.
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
    var why: []const u8 = "";
    const sample: ?[]const bxl.Target = if (io.sample) |f| parseSample(a, f, &why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return fail(io.err, &.{why}),
    } else null;
    if (io.args.bxl) {
        line(io.out, "{s}", .{try bxl.script(a, sample orelse &.{bxl.every_target})});
        return exit_ok;
    }
    var p: aquery.Project = undefined;
    if (try open(a, io, &p)) |message| return fail(io.err, &.{message});
    defer p.deinit();
    const against = io.against orelse return printTargets(a, io, &p);

    var refused: listing.Refusal = .{};
    const theirs = listing.parse(a, against.text, &refused) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidListing => return fail(io.err, &.{ against.name, ":", try std.fmt.allocPrint(a, "{d}", .{refused.line}), ": ", refused.message }),
    };
    var rows: []const listed.Row = &.{};
    if (io.listed) |page| rows = listed.parse(a, page.name, page.text, &why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return fail(io.err, &.{why}),
    };
    if (theirs.targets.len == 0) return fail(io.err, &.{ "the run compared no target: ", against.name, " names none" });
    var differences: std.ArrayList(compare.Difference) = .empty;
    if (sample) |s| {
        if (try sampleRefusal(a, s, theirs)) |message| return fail(io.err, &.{message});
        if (io.kinds) |k| kindsMissing(a, s, k, &differences, &why) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => return fail(io.err, &.{why}),
        };
    }
    var counts: compare.Counts = .{};
    var both: usize = 0;
    for (theirs.targets) |t| {
        const want = try canonical.fromBuck2(a, t);
        const got = try engineTarget(a, &p, want.label, platformOf(t.label));
        if (want.failed != null and got.failed != null) both += 1;
        const c = try compare.compare(a, want, got, &differences);
        counts.actions += c.actions;
        counts.equal += c.equal;
    }
    return report(a, io, theirs.targets, both, counts, differences.items, rows, sample != null and io.kinds != null);
}

/// The project of the checkout: RULES.toml read, its build files named `BUCK`, each `--cell-dir` mounted; or the message of its refusal.
fn open(a: Allocator, io: Io, p: *aquery.Project) Allocator.Error!?[]const u8 {
    var tf: tree.Failure = .{};
    const text = io.repo.read(a, "RULES.toml", &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return try std.mem.concat(a, u8, &.{ "cannot read RULES.toml: ", tf.message }),
    };
    var refused: rules_toml.Refusal = .{};
    const rules = try a.create(rules_toml.Rules);
    rules.* = rules_toml.load(a, "RULES.toml", text, &refused) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => return refused.message,
    };
    rules.build_file_name = .BUCK;
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = labels.Resolver.init(a, rules, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return lf.message,
    };
    const mounts = try a.alloc(tree.loader.Mount, io.cells.len);
    for (io.cells, mounts) |c, *m| {
        const pin = for (rules.external_cells) |*x| {
            if (std.mem.eql(u8, x.name, c.cell)) break x;
        } else return try std.mem.concat(a, u8, &.{ "--cell-dir names `", c.cell, "`, which is not an external cell of RULES.toml" });
        const external = try a.create(tree.ExternalTree);
        external.* = tree.ExternalTree.init(a, c.tree, rules, pin);
        m.* = .{ .cell = c.cell, .tree = external.tree() };
    }
    p.init(a, .{
        .gpa = io.gpa,
        .rules = rules,
        .resolver = resolver,
        .repository = io.repo,
        .external = mounts,
        .machine = io.machine,
        .natives = try aquery.project.natives(a),
        .buck2_config = io.args.config,
    });
    return null;
}

/// The engine's target `label` analysed for `platform` (null: the one Buck2 gives it) in the canonical form, or its failure's first line.
fn engineTarget(a: Allocator, p: *aquery.Project, label: []const u8, platform: ?[]const u8) Allocator.Error!canonical.Target {
    var failure: aquery.project.Failure = .{};
    const analysed = p.analyseFor(label, platform, &failure) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Failed => return .{ .label = label, .failed = firstLine(failure.message) },
    };
    const inputs = try a.alloc([]const []const u8, analysed.actions.len);
    for (analysed.actions, inputs) |r, *i| i.* = try p.inputOutputs(r);
    return canonical.fromEngine(a, analysed.label, analysed.actions, inputs);
}

/// The first form: each TARGET's canonical lines, a failure on the error stream.
fn printTargets(a: Allocator, io: Io, p: *aquery.Project) Allocator.Error!u8 {
    var code = exit_ok;
    for (io.args.targets) |label| {
        const t = try engineTarget(a, p, label, io.args.platform);
        if (t.failed) |why| {
            say(io.err, &.{ label, ": ", why });
            code = exit_fail;
            continue;
        }
        canonical.write(io.out, t) catch {};
    }
    io.out.flush() catch {};
    return code;
}

/// The target platform of the configured label `label`, `cell//pkg:name (<platform>#<hash>)`: `<platform>`; null when it has none, or
/// when its configuration is one of Buck2's own, spelled in angle brackets (`<unspecified>`, a target with no platform): the engine then
/// gives the target the platform it gives it by default, as Buck2 did.
pub fn platformOf(label: []const u8) ?[]const u8 {
    const open_at = std.mem.indexOf(u8, label, " (") orelse return null;
    const rest = label[open_at + 2 ..];
    const end = std.mem.indexOfAny(u8, rest, "#)") orelse return null;
    if (std.mem.startsWith(u8, rest, "<")) return null;
    return rest[0..end];
}

fn firstLine(s: []const u8) []const u8 {
    const t = std.mem.trim(u8, s, " \n");
    return t[0 .. std.mem.indexOfScalar(u8, t, '\n') orelse t.len];
}

pub const Error = error{ OutOfMemory, Refused };

/// The targets of the sample `f` (the file comment), in its order.
pub fn parseSample(a: Allocator, f: File, why: *[]const u8) Error![]const bxl.Target {
    var out: std.ArrayList(bxl.Target) = .empty;
    var lines = std.mem.splitScalar(u8, f.text, '\n');
    var n: usize = 0;
    while (lines.next()) |raw| {
        n += 1;
        const l = std.mem.trim(u8, raw, " \t\r");
        if (l.len == 0 or l[0] == '#') continue;
        // `l` is trimmed and not empty: its label is its text up to the first blank.
        const label = l[0 .. std.mem.indexOfAny(u8, l, " \t") orelse l.len];
        var words = std.mem.tokenizeAny(u8, l[label.len..], " \t");
        const platform = words.next();
        const platform_ok = if (platform) |p| isLabel(p) else true;
        if (!isLabel(label) or !platform_ok or words.next() != null) {
            why.* = try std.fmt.allocPrint(a, "{s}:{d}: a line of the sample is a label `cell//pkg:name`, then the label of a target platform or nothing, not `{s}`", .{ f.name, n, l });
            return error.Refused;
        }
        for (out.items) |x| if (std.mem.eql(u8, x.label, label)) {
            why.* = try std.fmt.allocPrint(a, "{s}:{d}: `{s}` is in the sample twice", .{ f.name, n, label });
            return error.Refused;
        };
        try out.append(a, .{ .label = label, .platform = platform });
    }
    if (out.items.len == 0) {
        why.* = try std.fmt.allocPrint(a, "{s}: the sample names no target", .{f.name});
        return error.Refused;
    }
    return out.items;
}

/// Whether `l` is a label `cell//pkg:name`: a cell, `//`, then a `:` and a name after it.
fn isLabel(l: []const u8) bool {
    const sep = std.mem.indexOf(u8, l, "//") orelse return false;
    const colon = std.mem.lastIndexOfScalar(u8, l, ':') orelse return false;
    return sep != 0 and colon > sep and colon + 1 != l.len;
}

/// Why Buck2's listing `theirs` is not of the targets of `sample`, or null when it lists each once and no other.
fn sampleRefusal(a: Allocator, sample: []const bxl.Target, theirs: listing.Listing) Allocator.Error!?[]const u8 {
    // Every target of the sample the listing lacks, named in one refusal: one run shows each.
    var missing: std.ArrayList([]const u8) = .empty;
    for (sample) |target| {
        const s = target.label;
        var found: usize = 0;
        for (theirs.targets) |t| found += @intFromBool(std.mem.eql(u8, listing.unconfigured(t.label), s));
        if (found == 0) try missing.append(a, s);
        if (found > 1) return try std.mem.concat(a, u8, &.{ "Buck2's listing has the target `", s, "` more than once" });
    }
    if (missing.items.len != 0) return try std.mem.concat(a, u8, &.{ "Buck2's listing has no target `", try std.mem.join(a, "`, `", missing.items), "` of the sample: Buck2 leaves out a target incompatible with its platform, and the sample holds only targets it lists" });
    for (theirs.targets) |t| {
        const l = listing.unconfigured(t.label);
        for (sample) |s| {
            if (std.mem.eql(u8, s.label, l)) break;
        } else return try std.mem.concat(a, u8, &.{ "Buck2's listing has the target `", l, "`, which is not in the sample" });
    }
    return null;
}

/// Adds to `out` a difference of the field `kind` for each rule kind of the uquery output `k` that no target of `sample` has, in the order
/// of their names; a sample target the output does not have is refused.
fn kindsMissing(a: Allocator, sample: []const bxl.Target, k: File, out: *std.ArrayList(compare.Difference), why: *[]const u8) Error!void {
    const v = std.json.parseFromSliceLeaky(std.json.Value, a, k.text, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            why.* = try std.mem.concat(a, u8, &.{ k.name, ": the uquery output is not JSON: ", @errorName(e) });
            return error.Refused;
        },
    };
    if (v != .object) {
        why.* = try std.mem.concat(a, u8, &.{ k.name, ": the uquery output is not an object of targets" });
        return error.Refused;
    }
    // The kind of each target of the checkout, and each kind once.
    const Of = struct { target: []const u8, kind: []const u8 };
    var of: std.ArrayList(Of) = .empty;
    var kinds: std.ArrayList([]const u8) = .empty;
    var it = v.object.iterator();
    while (it.next()) |e| {
        const kind = kindOf(e.value_ptr.*) orelse {
            why.* = try std.mem.concat(a, u8, &.{ k.name, ": the target `", e.key_ptr.*, "` has no `buck.type`" });
            return error.Refused;
        };
        try of.append(a, .{ .target = e.key_ptr.*, .kind = kind });
        for (kinds.items) |x| {
            if (std.mem.eql(u8, x, kind)) break;
        } else try kinds.append(a, kind);
    }
    var sampled: std.ArrayList([]const u8) = .empty;
    for (sample) |target| {
        const s = target.label;
        const kind = for (of.items) |x| {
            if (std.mem.eql(u8, x.target, s)) break x.kind;
        } else {
            why.* = try std.mem.concat(a, u8, &.{ k.name, ": the sample's target `", s, "` is not a target of the checkout" });
            return error.Refused;
        };
        try sampled.append(a, kind);
    }
    std.mem.sort([]const u8, kinds.items, {}, lessText);
    for (kinds.items) |kind| {
        for (sampled.items) |x| {
            if (std.mem.eql(u8, x, kind)) break;
        } else try out.append(a, .{ .target = kind, .field = .kind, .buck2 = "a kind of the checkout", .engine = "no target of the sample" });
    }
}

fn kindOf(node: std.json.Value) ?[]const u8 {
    if (node != .object) return null;
    const t = node.object.get("buck.type") orelse return null;
    return if (t == .string) t.string else null;
}

fn lessText(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.order(u8, x, y) == .lt;
}

/// Writes the report the file comment shows, and the summary when one is given; answers the exit code.
fn report(a: Allocator, io: Io, targets: []const listing.Target, both: usize, counts: compare.Counts, differences: []const compare.Difference, rows: []const listed.Row, kinds: bool) Allocator.Error!u8 {
    // A row of a target the run did not compare (or of a kind, in a run that held no sample to the kinds) lists nothing this run could find:
    // it is neither used nor stale, as if it were not on the page. The page is shared by the run over the sample and the run over every target.
    const used = try a.alloc(bool, rows.len);
    for (rows, used) |r, *u| u.* = if (r.field == .kind) !kinds else !comparedIn(targets, r.target);
    var listed_count: usize = 0;
    const status = try a.alloc(bool, differences.len);
    for (differences, status) |d, *s| {
        const at = listed.find(rows, d);
        s.* = at != null;
        if (at) |k| {
            used[k] = true;
            listed_count += 1;
        }
        line(io.out, "{s}: {s} Buck2 {s} | the engine {s} |\n", .{ if (s.*) "listed" else "unlisted", try listed.cells(a, d), try quoted(a, d.buck2), try quoted(a, d.engine) });
    }
    var stale: usize = 0;
    for (rows, used) |r, u| {
        if (u) continue;
        stale += 1;
        line(io.out, "stale: {s} {s} |\n", .{ try listed.cells(a, .{ .target = r.target, .action = r.action, .field = r.field, .buck2 = "", .engine = "" }), r.reason });
    }
    const unlisted = differences.len - listed_count;
    const counts_line = try std.fmt.allocPrint(a, "targets {d} (failed in both {d}), actions {d}/{d} equal, differences {d} (listed {d}, unlisted {d}, stale {d})", .{ targets.len, both, counts.equal, counts.actions, differences.len, listed_count, unlisted, stale });
    line(io.out, "{s}\n", .{counts_line});
    io.out.flush() catch {};
    if (io.summary) |s| try summary(a, s, counts_line, differences, status, rows, used);
    return if (unlisted == 0 and stale == 0) exit_ok else exit_fail;
}

/// Whether Buck2's listing `targets` holds the target `label`.
fn comparedIn(targets: []const listing.Target, label: []const u8) bool {
    for (targets) |t| {
        if (std.mem.eql(u8, listing.unconfigured(t.label), label)) return true;
    }
    return false;
}

/// The summary: a heading naming the repository, the counts, and a row per difference and per stale row.
fn summary(a: Allocator, s: Summary, counts_line: []const u8, differences: []const compare.Difference, status: []const bool, rows: []const listed.Row, used: []const bool) Allocator.Error!void {
    line(s.writer, "### The actions of {s}: the build engine's against Buck2's\n\n{s}\n", .{ s.name, counts_line });
    if (differences.len != 0 or std.mem.indexOfScalar(bool, used, false) != null) {
        line(s.writer, "\n| field | target | action | Buck2 | engine | status |\n|---|---|---|---|---|---|\n", .{});
        for (differences, status) |d, listed_one| {
            line(s.writer, "| {s} | {s} | {s} | {s} | {s} | {s} |\n", .{ @tagName(d.field), try span(a, d.target), if (d.action.len == 0) "" else try span(a, d.action), try span(a, cut(d.buck2)), try span(a, cut(d.engine)), if (listed_one) "listed" else "unlisted" });
        }
        for (rows, used) |r, u| {
            if (u) continue;
            line(s.writer, "| {s} | {s} | {s} | | | stale: {s} |\n", .{ @tagName(r.field), try span(a, r.target), if (r.action.len == 0) "" else try span(a, r.action), r.reason });
        }
    }
    line(s.writer, "\n", .{});
    s.writer.flush() catch {};
}

/// The longest text a cell of the summary shows: a command line can be thousands of bytes, and the log has it whole.
const summary_text_max = 300;

fn cut(s: []const u8) []const u8 {
    return if (s.len <= summary_text_max) s else s[0..summary_text_max];
}

/// `s` as a code span of a table cell: fenced by a run of backquotes longer than any inside it, `|` written `\|`.
fn span(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var longest: usize = 0;
    var run_length: usize = 0;
    for (s) |c| {
        run_length = if (c == '`') run_length + 1 else 0;
        longest = @max(longest, run_length);
    }
    const fence = try a.alloc(u8, longest + 1);
    @memset(fence, '`');
    const pad = if (s.len > 0 and (s[0] == '`' or s[s.len - 1] == '`')) " " else "";
    return std.mem.concat(a, u8, &.{ fence, pad, try std.mem.replaceOwned(u8, a, s, "|", "\\|"), pad, fence });
}

/// `s` as a JSON string.
fn quoted(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    return std.json.Stringify.valueAlloc(a, s, .{});
}

/// `w.print(fmt, args)`; a line that cannot be written is dropped: the exit code says the outcome of the comparison either way.
fn line(w: *Writer, comptime fmt: []const u8, args: anytype) void {
    w.print(fmt, args) catch return;
}

/// `buildrules: audit-actions: ` and `parts`, a line on `err`.
pub fn say(err: *Writer, parts: []const []const u8) void {
    line(err, "buildrules: audit-actions: ", .{});
    for (parts) |x| line(err, "{s}", .{x});
    line(err, "\n", .{});
    err.flush() catch {};
}

/// `say`, and exit 1.
pub fn fail(err: *Writer, parts: []const []const u8) u8 {
    say(err, parts);
    return exit_fail;
}

/// `say` the usage error `why`, then the usage, and exit 2.
pub fn usage(err: *Writer, why: []const u8) u8 {
    say(err, &.{why});
    line(err, "{s}", .{usage_text});
    err.flush() catch {};
    return exit_usage;
}
