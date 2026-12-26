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
//! the runner runs such a case twice, over the graph in memory and over the stored graph. `build ARGS` is the harness's build of
//! ARGS with the patterns' targets and their dependencies each built by the engine's target job (build.zig), its actions run by the
//! engine's executor in the sandbox a `Command` says (`sandbox`): the fake one (sandboxes.zig) or the Linux one the program gives (`linux`);
//! the runner runs such a case in both. A build that could not run (`build.exit_error`: an error of the sandbox or the store) the
//! runner judges a failure of the case whatever it expects. `audit providers ARGS` is engine/analyze's
//! `analyze ARGS`, which prints the providers in the engine's own form. Any other command of Buck2 (`run`, another `audit`, ...) has no
//! command of the engine over a tree yet: it is refused, and the case fails with that reason.
//!
//! `targets`, `cquery`, `ctargets` and `uquery` give the build files the globals of engine/config (the configuration rules and providers,
//! `providers.natives`); `build` and `analyze` those of engine/analyze, which can run a rule's implementation.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const tree = @import("tree");
const rule = @import("rule");
const config = @import("config");
const cquery = @import("cquery");
const analyze = @import("analyze");
const graph = @import("buck2_graph").graph;
const job = @import("job");
const build = @import("build.zig");
const sandboxes = @import("sandboxes.zig");

/// The commands of the engine the harness runs.
/// `build` is the harness's build (build.zig), `analyze` engine/analyze's `analyze`.
pub const Verb = enum { targets, cquery, ctargets, uquery, build, analyze };

/// The exit status of `build` when it could not run (an error of the sandbox or the store): never what a case expects.
pub const exit_error = build.exit_error;

/// The sandbox a `build` runs its actions in: the fake one (sandboxes.zig, in memory) or the Linux one (engine/sandbox, which the program
/// gives: `Command.linux`).
pub const Sandbox = enum { fake, linux };

/// How a `uquery` reads its graph (engine/cquery's uquery.zig).
pub const Over = cquery.uquery.Over;

pub const Command = struct {
    verb: Verb,
    /// The arguments after the verb.
    args: []const []const u8,
    /// For `uquery`: the graph it reads.
    over: Over = .memory,
    /// For `build`: the sandbox its actions run in.
    sandbox: Sandbox = .fake,
    /// For `build`: where the default outputs of the targets of its patterns are kept.
    built: ?*build.Built = null,
    /// For `build` in the Linux sandbox: what opens it (the program's, tools/buck2_cases); with none such a build cannot run.
    linux: ?build.Opener = null,
};

/// A command of Buck2 as the engine's command, or why the engine cannot run it.
pub const Translated = union(enum) {
    command: Command,
    refused: []const u8,
};

/// `argv` (Buck2's command line without `buck2`, at least one word) as the engine's command.
pub fn translate(a: Allocator, argv: []const []const u8) Allocator.Error!Translated {
    if (std.mem.eql(u8, argv[0], "audit")) {
        if (argv.len > 1 and std.mem.eql(u8, argv[1], "providers")) return .{ .command = .{ .verb = .analyze, .args = argv[2..] } };
        return .{ .refused = try std.fmt.allocPrint(a, "the engine has no `{s}` over a tree", .{try std.mem.join(a, " ", argv[0..@min(argv.len, 2)])}) };
    }
    const word = if (std.mem.eql(u8, argv[0], "query")) "uquery" else argv[0];
    const verb = std.meta.stringToEnum(Verb, word) orelse {
        return .{ .refused = try std.fmt.allocPrint(a, "the engine has no `{s}` over a tree", .{argv[0]}) };
    };
    // `analyze` is the engine's name, not Buck2's: Buck2's command line reaches it only as `audit providers`.
    if (verb == .analyze) return .{ .refused = "the engine has no `analyze` over a tree: Buck2 has no such command" };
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

/// The engine itself: `targets` is engine/rule's `buildrules targets --json`, and `cquery` is engine/cquery's for an expression and
/// engine/config's for target patterns, `ctargets` is engine/config's, `uquery` engine/cquery's over the graph the command says, `build`
/// the harness's build in the sandbox the command says, and `analyze` engine/analyze's `analyze`, over the tree.
pub fn real() Engine {
    return .{ .ctx = &no_state, .runFn = runReal };
}

/// Opens the fake sandbox over a build's store.
pub const fake_opener: build.Opener = .{ .ctx = &no_state, .open = openFake };

fn openFake(_: *anyopaque, a: Allocator, s: graph.ObjectStore) anyerror!job.executor.Sandbox {
    const f = try a.create(sandboxes.Fake);
    f.* = .{ .store = s };
    return f.sandbox();
}

/// The opener of a build in the Linux sandbox when the command has none: refuses to open one.
const no_opener: build.Opener = .{ .ctx = &no_state, .open = openNone };

fn openNone(_: *anyopaque, _: Allocator, _: graph.ObjectStore) anyerror!job.executor.Sandbox {
    return error.NoLinuxSandbox;
}

fn runReal(_: *anyopaque, gpa: Allocator, repo: tree.Tree, command: Command, out: *Writer, err: *Writer) u8 {
    switch (command.verb) {
        .cquery => {
            const io: cquery.command.Io = .{ .gpa = gpa, .out = out, .err = err, .tree = repo };
            if (cquery.command.wants(command.args)) return cquery.command.run(io, command.args);
            return config.cquery.run(io, command.args);
        },
        .ctargets => return config.cquery.runCtargets(.{ .gpa = gpa, .out = out, .err = err, .tree = repo }, command.args),
        .build => return build.run(.{
            .gpa = gpa,
            .out = out,
            .err = err,
            .tree = repo,
            .sandbox = switch (command.sandbox) {
                .fake => fake_opener,
                .linux => command.linux orelse no_opener,
            },
            .built = command.built,
        }, command.args),
        .analyze => return analyze.command.run(.{ .gpa = gpa, .out = out, .err = err, .tree = repo }, command.args),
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
