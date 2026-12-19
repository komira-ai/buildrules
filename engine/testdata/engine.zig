//! The engine as the harness runs it: Buck2's command line translated to the engine's command (`translate`), and that command run over a
//! tree (`Engine`; `real` is the engine's own, the tests give others).
//!
//! The translation: `targets ARGS` is the engine's `targets --json ARGS`, the only form of the command that evaluates the build files of
//! a tree; `--json` and `--json-lines` in ARGS are dropped (the engine's `--json` prints the objects `--json-lines` prints one on a line,
//! and the `labels` match reads either form); every other argument is passed as written, and the engine refuses a flag it does not have.
//! Buck2's `targets` without `--json` prints labels: a case reads that list with the `labels` match, which reads the JSON objects.
//! `cquery ARGS` is the engine's `cquery ARGS`, the arguments as written: engine/cquery's command when its `wants` says the arguments are a
//! query expression (or have `--target-universe` or `--json`), else engine/config's, which takes target patterns. `ctargets ARGS` is the
//! engine's `ctargets ARGS` (engine/config's text form of Buck2's `ctargets`), the arguments as written. `uquery ARGS` and `query ARGS` (Buck2's
//! name for the same command) are engine/cquery's `uquery ARGS`, the arguments as written, run over the graph a `Command` says (`over`):
//! the runner runs such a case twice, over the graph in memory and over the stored graph. Any other command of Buck2 (`build`, `audit`,
//! ...) has no command of the engine over a tree yet: it is refused, and the case fails with that reason.
//!
//! Both commands give the build files the globals of engine/config (the configuration rules and providers, `providers.natives`).

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const tree = @import("tree");
const rule = @import("rule");
const config = @import("config");
const cquery = @import("cquery");

/// The commands of the engine the harness runs.
pub const Verb = enum { targets, cquery, ctargets, uquery };

/// How a `uquery` reads its graph (engine/cquery's uquery.zig).
pub const Over = cquery.uquery.Over;

pub const Command = struct {
    verb: Verb,
    /// The arguments after the verb.
    args: []const []const u8,
    /// For `uquery`: the graph it reads.
    over: Over = .memory,
};

/// A command of Buck2 as the engine's command, or why the engine cannot run it.
pub const Translated = union(enum) {
    command: Command,
    refused: []const u8,
};

/// `argv` (Buck2's command line without `buck2`, at least one word) as the engine's command.
pub fn translate(a: Allocator, argv: []const []const u8) Allocator.Error!Translated {
    const word = if (std.mem.eql(u8, argv[0], "query")) "uquery" else argv[0];
    const verb = std.meta.stringToEnum(Verb, word) orelse {
        return .{ .refused = try std.fmt.allocPrint(a, "the engine has no `{s}` over a tree", .{argv[0]}) };
    };
    if (verb != .targets) return .{ .command = .{ .verb = verb, .args = argv[1..] } };
    var args: std.ArrayList([]const u8) = .empty;
    try args.ensureTotalCapacityPrecise(a, argv.len);
    args.appendAssumeCapacity("--json");
    for (argv[1..]) |arg| {
        if (!std.mem.eql(u8, arg, "--json") and !std.mem.eql(u8, arg, "--json-lines")) args.appendAssumeCapacity(arg);
    }
    return .{ .command = .{ .verb = .targets, .args = args.items } };
}

/// An engine: runs a command over the tree of a repository (RULES.toml at its root), writes to `out` and `err`, and answers the exit status.
pub const Engine = struct {
    ctx: *anyopaque,
    runFn: *const fn (ctx: *anyopaque, gpa: Allocator, repo: tree.Tree, command: Command, out: *Writer, err: *Writer) u8,

    pub fn run(e: Engine, gpa: Allocator, repo: tree.Tree, command: Command, out: *Writer, err: *Writer) u8 {
        return e.runFn(e.ctx, gpa, repo, command, out, err);
    }
};

var no_state: u8 = 0;

/// The engine itself: `targets` is engine/rule's `buildrules targets --json`, and `cquery` is engine/cquery's for an expression and engine/config's for
/// target patterns, `ctargets` is engine/config's, and `uquery` engine/cquery's over the graph the command says, over the tree.
pub fn real() Engine {
    return .{ .ctx = &no_state, .runFn = runReal };
}

fn runReal(_: *anyopaque, gpa: Allocator, repo: tree.Tree, command: Command, out: *Writer, err: *Writer) u8 {
    switch (command.verb) {
        .cquery => {
            const io: cquery.command.Io = .{ .gpa = gpa, .out = out, .err = err, .tree = repo };
            if (cquery.command.wants(command.args)) return cquery.command.run(io, command.args);
            return config.cquery.run(io, command.args);
        },
        .ctargets => return config.cquery.runCtargets(.{ .gpa = gpa, .out = out, .err = err, .tree = repo }, command.args),
        .uquery => return cquery.uquery.run(.{ .gpa = gpa, .out = out, .err = err, .tree = repo }, command.args, command.over),
        .targets => {
            // The globals live as long as the run.
            var arena = std.heap.ArenaAllocator.init(gpa);
            defer arena.deinit();
            const natives = config.providers.natives(arena.allocator()) catch {
                err.writeAll("out of memory\n") catch {};
                return 1;
            };
            return rule.targets.run(.{ .gpa = gpa, .out = out, .err = err, .tree = repo, .natives = natives }, command.args);
        },
    }
}
