//! `buildrules check-load --cell CELL`: every `.bzl` file of the cell loaded through the engine's loader (corpus.zig), one line per file,
//! then a summary:
//!
//! ```
//! prelude//abc.bzl: ok
//! prelude//platforms/x.bzl:20:1: Parse error: unexpected identifier 'Y', expected symbol ')'
//! prelude//y.bzl: <the error of a file that failed where no line is known>
//! loaded 585/586
//! stubs 2: TransitionInfo call_stack
//! rules 3: a_rule b_rule c_rule
//! ```
//!
//! The files are in the order corpus.zig sorts them; an error is on one line, after the place it was raised. `stubs` lists the natives
//! the engine gives every file but does not implement yet (engine/rule's stubs.zig, docs/prelude-stubs.md); `rules` the rules the files
//! define, sorted. RULES.toml is read from the repository's root; the tree of an external cell is the one the caller mounts (the command
//! line opens `--cell-dir DIR`), checked against RULES.toml's pin.
//!
//! Exit codes: 0 every file loaded; 1 a file failed, or RULES.toml or the cell was refused (the reason on the error stream); 2 usage.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const corpus = @import("corpus.zig");

pub const exit_ok: u8 = 0;
pub const exit_fail: u8 = 1;
pub const exit_usage: u8 = 2;

pub const usage_text =
    \\usage: buildrules check-load --cell CELL [--cell-dir DIR]
    \\
    \\Loads every .bzl file of the cell CELL of RULES.toml through the build engine and prints one line per
    \\file (ok, or the error and where it was raised), then how many loaded, the natives the engine does not
    \\implement yet (each fails when called) and the rules the files define. For an external cell, DIR holds its
    \\tree, which must match the cell's pin in RULES.toml. Exit 0 when every file loads, 1 otherwise.
    \\
;

pub const Io = struct {
    gpa: Allocator,
    out: *Writer,
    err: *Writer,
    /// The repository: RULES.toml at its root.
    tree: tree.Tree,
    /// The tree of the external cell `--cell` names, when the caller mounts one (`--cell-dir`); null: none.
    cell_tree: ?tree.Tree = null,
    /// The machine `host_info()` describes: the command line's own.
    machine: rule.load_natives.Machine = .{},
};

/// Runs `check-load` with the arguments that are not the caller's (`--cell CELL`).
pub fn run(io: Io, argv: []const []const u8) u8 {
    var arena = std.heap.ArenaAllocator.init(io.gpa);
    defer arena.deinit();
    return runIn(arena.allocator(), io, argv) catch {
        say(io, &.{"out of memory"});
        return exit_fail;
    };
}

fn runIn(a: Allocator, io: Io, argv: []const []const u8) Allocator.Error!u8 {
    var cell: ?[]const u8 = null;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        if (!std.mem.eql(u8, argv[i], "--cell")) return usage(io, &.{ "unknown argument ", argv[i] });
        if (i + 1 == argv.len) return usage(io, &.{"--cell needs a value"});
        if (cell != null) return usage(io, &.{"--cell given twice"});
        i += 1;
        cell = argv[i];
    }
    const name = cell orelse return usage(io, &.{"give the cell: --cell CELL"});

    var tf: tree.Failure = .{};
    const text = io.tree.read(a, "RULES.toml", &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return fail(io, &.{ "cannot read RULES.toml: ", tf.message }),
    };
    var refusal: rules_toml.Refusal = .{};
    // RULES.toml, the external tree and its mount live as long as the check, which ends in this function.
    const rules_value = rules_toml.load(a, "RULES.toml", text, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => return fail(io, &.{refusal.message}),
    };
    const rules = &rules_value;
    var lf: labels.Failure = .{};
    const resolver = labels.Resolver.init(a, rules, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return fail(io, &.{lf.message}),
    };
    var external: tree.ExternalTree = undefined;
    var mounts: [1]tree.loader.Mount = undefined;
    var mounted: usize = 0;
    if (io.cell_tree) |t| {
        const pin = for (rules.external_cells) |*c| {
            if (std.mem.eql(u8, c.name, name)) break c;
        } else return fail(io, &.{ "--cell-dir is given, but `", name, "` is not an external cell of RULES.toml" });
        external = tree.ExternalTree.init(a, t, rules, pin);
        mounts[0] = .{ .cell = name, .tree = external.tree() };
        mounted = 1;
    }
    var r: corpus.Refusal = .{};
    var report = corpus.check(a, .{
        .gpa = io.gpa,
        .rules = rules,
        .resolver = &resolver,
        .repository = io.tree,
        .external = mounts[0..mounted],
        .cell = name,
        .natives = try corpus.natives(a),
        .machine = io.machine,
    }, null, &r) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused, error.PackageFailed => return fail(io, &.{r.message}),
    };
    defer report.deinit();
    write(io.out, &report) catch return exit_fail;
    return if (report.loaded() == report.files.len) exit_ok else exit_fail;
}

/// The report as the module comment shows it.
pub fn write(w: *Writer, report: *const corpus.Report) Writer.Error!void {
    for (report.files) |f| {
        const x = f.failure orelse {
            try w.print("{s}: ok\n", .{f.file});
            continue;
        };
        try w.print("{s}: {s}\n", .{ if (x.place.len > 0) x.place else f.file, x.message });
    }
    try w.print("loaded {d}/{d}\nstubs {d}:", .{ report.loaded(), report.files.len, rule.stubs.all.len });
    for (rule.stubs.all) |n| try w.print(" {s}", .{n});
    try w.print("\nrules {d}:", .{report.rules.len});
    for (report.rules) |n| try w.print(" {s}", .{n});
    try w.writeAll("\n");
}

/// Writes `parts` to `w` one after the other, and stops at the first that cannot be written: the exit code still says what happened.
fn writeParts(w: *Writer, parts: []const []const u8) void {
    for (parts) |part| w.writeAll(part) catch return;
}

fn say(io: Io, parts: []const []const u8) void {
    writeParts(io.err, &.{"buildrules: check-load: "});
    writeParts(io.err, parts);
    writeParts(io.err, &.{"\n"});
}

fn fail(io: Io, parts: []const []const u8) u8 {
    say(io, parts);
    return exit_fail;
}

fn usage(io: Io, parts: []const []const u8) u8 {
    say(io, parts);
    writeParts(io.err, &.{usage_text});
    return exit_usage;
}
