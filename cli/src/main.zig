//! buildrules: the command line of the buildrules build rules. Written in Zig
//! because the rules themselves build it; it grows from kpin
//! (kpin), whose Cargo.lock reader it carries. docs/contract.md (in the buildrules
//! repository) is the contract these commands write and read.

const std = @import("std");
const autopin = @import("autopin.zig");
const build_cmd = @import("build_cmd");
const cargo_cmd = @import("cargo_cmd.zig");
const check = @import("check.zig");
const check_corpus_cmd = @import("check_corpus_cmd.zig");
const check_load_cmd = @import("check_load_cmd.zig");
const convert = @import("convert");
const convert_config = @import("convert_config");
const graph_build_cmd = @import("graph_build_cmd.zig");
const graph_cmd = @import("buck2_graph").cmd;
const query_command = @import("query").command;
const ctxm = @import("ctx.zig");
const init = @import("init.zig");
const job_analyze_cmd = @import("job_analyze_cmd.zig");
const job_build = @import("job_build.zig");
const local_host = @import("local_host.zig");
const log_cmd = @import("log_cmd.zig");
const npm_cmd = @import("npm_cmd.zig");
const query_cmd = @import("query_cmd.zig");
const mojo_cmd = @import("mojo_cmd.zig");
const rust_project = @import("rust_project.zig");
const sync = @import("sync.zig");
const Ctx = ctxm.Ctx;

/// The version this program was built as: the release number in a release build, `<MAJOR.MINOR>-dev` of the VERSION file otherwise (cli/version.bzl).
pub const version = @import("buildrules_version").release;

pub const usage_text =
    \\usage: buildrules <command> [flags]
    \\
    \\commands
    \\  init    write the buildrules cell, toolchains/, platforms/, .gitignore lines, rust-toolchain.toml
    \\          and a virtual Cargo workspace into a repository
    \\  cargo   `cargo new PATH` / `cargo init [PATH]` / `cargo adopt [PATH...]`: a Cargo package the build
    \\          knows about (BUCK file, [package.metadata.buildrules], a workspace member);
    \\          `cargo graph`: a member's unit graph, made in a build action with no network, and `cargo units`:
    \\          units.json from those graphs (both for the build rules, not for people)
    \\  sync    cargo's files to the generated table (buildrules.lock.bzl), the macro wrapper
    \\          (buildrules.bzl) and third_party/buildrules; runs the pinned cargo and the generator
    \\  npm     `npm sync [PATH...]` / `npm check [PATH...]`: package.json and package-lock.json to the generated
    \\          table (buildrules.lock.bzl) and glue (buildrules.bzl) of an npm_package; check is offline
    \\  build   build targets with a runner, in the order given: a line for each, the summary line
    \\          `Jobs: N (cached: N, ran: N, failed: N)`; --out copies the outputs (no daemon)
    \\  test    build and run the tests the targets select, a line for each test
    \\  run     build one target and run its RunInfo with the arguments after --
    \\  check   offline: exit 1 unless the generated files still match cargo's files (and, for Mojo packages, mopm's files)
    \\  check-corpus  every BUCK file of a checkout evaluated through the build engine, its targets compared with
    \\          `buck2 uquery //... --output-all-attributes --json` for the same checkout: one line per difference, the counts
    \\  check-load  every .bzl file of a cell (Buck2's prelude, say) loaded through the build engine: one line per file,
    \\          the count loaded, the natives not implemented yet and the rules the files define
    \\  convert  beside each BUCK file a RULES file and beside each PACKAGE file a RULES.defaults file, byte for byte;
    \\          `convert --check`: each copy still equal to its BUCK or PACKAGE file
    \\  convert-config  the RULES.toml of the repository from its .buckconfig and the read_config calls of its build files,
    \\          on standard output, with what did not map listed for review
    \\  graph   `graph from-buck2` / `graph check`: Buck2's build graph as the graph tables (attrs, targets, edges, edges_rev, files)
    \\          in a directory store, and those tables checked against Buck2's own deps, rdeps and owner answers;
    \\          `graph build`: the same tables made by the build engine's own evaluation of a checkout, or of the packages
    \\          an edit touches over the stored graph of the trunk before; `graph diff`: the tables of two spaces of a store
    \\          (the engine's and Buck2's) compared, each difference listed by a page or not;
    \\          `graph compact`: merge one level of a graph store's tables into the next (for the compaction job, not for people)
    \\  deps     TARGET and every target it depends on, from a graph store (`graph from-buck2`'s tables), or with none
    \\          from the packages of the working directory, all evaluated first (slow in a big repository)
    \\  rdeps    TARGET and every target of a pattern that depends on it, from a graph store or the working directory
    \\  owners   the targets whose sources hold each path, from a graph store or the working directory
    \\  targets  the targets of each pattern, from a graph store or the working directory
    \\  uquery   any expression of the uquery language over a graph store or the working directory
    \\  affected  the targets an edit of paths affects, in dependency waves with their tests, from a graph store or
    \\          the working directory
    \\  mojo    `mojo sync` / `mojo check`: mopm's unit graph of each Mojo package to buildrules.mojo.lock.bzl, and the offline gate
    \\  job-analyze  evaluate one package at a tree and write its analysis, for the graph of the tree as a delta on a
    \\          stored trunk graph (for a runner, not for people)
    \\  job-build  build one target at a tree into a store, or find its result there (for a runner, not for people)
    \\  log      the events of a request from a store, its summary line `Jobs: N (cached: N, ran: N, failed: N)`,
    \\          and with --build-report its build report
    \\  autopin  `autopin compute`: regenerate the pin tables of a Dependabot pull request from its package-lock.json (for CI, not for people)
    \\  rust-project  `rust-project develop`: build what rust-analyzer needs on the farm and write rust-project.json;
    \\          `rust-project check TARGET`: a member's diagnostics as JSON lines, rust-analyzer's check on save
    \\
    \\`buildrules <command> --help` prints the flags. Exit codes: 0 ok, 1 failed or stale, 2 usage.
    \\The contract (files, schema, metadata, exit codes) is docs/contract.md in the buildrules repository.
    \\
;

/// Whether `cmd` is one of the query commands (engine/query/command.zig).
fn isQuery(cmd: []const u8) bool {
    for (query_command.verbs) |v| {
        if (std.mem.eql(u8, cmd, v)) return true;
    }
    return false;
}

/// Whether the command line is `graph build ...`, the build engine's own producer of the graph tables (`cmd` and its arguments `rest`).
fn isGraphBuild(cmd: []const u8, rest: []const []const u8) bool {
    return std.mem.eql(u8, cmd, "graph") and rest.len > 0 and std.mem.eql(u8, rest[0], "build");
}

pub fn run(ctx: *Ctx, argv: []const []const u8) u8 {
    if (argv.len == 0) return ctx.usage("{s}", .{usage_text});
    const cmd = argv[0];
    const rest = argv[1..];
    if (std.mem.eql(u8, cmd, "--help") or std.mem.eql(u8, cmd, "-h") or std.mem.eql(u8, cmd, "help")) {
        ctx.say("{s}", .{usage_text});
        return ctxm.exit_ok;
    }
    if (std.mem.eql(u8, cmd, "--version")) {
        ctx.say("buildrules {s}", .{version});
        return ctxm.exit_ok;
    }
    if (isGraphBuild(cmd, rest) and rest.len == 2 and (std.mem.eql(u8, rest[1], "--help") or std.mem.eql(u8, rest[1], "-h"))) {
        ctx.say("{s}", .{graph_build_cmd.usage_text});
        return ctxm.exit_ok;
    }
    if (rest.len == 1 and (std.mem.eql(u8, rest[0], "--help") or std.mem.eql(u8, rest[0], "-h"))) {
        const text: ?[]const u8 = if (std.mem.eql(u8, cmd, "init")) init.usage_text else if (std.mem.eql(u8, cmd, "cargo")) cargo_cmd.usage_text else if (std.mem.eql(u8, cmd, "sync")) sync.usage_text else if (std.mem.eql(u8, cmd, "check")) check.usage_text else if (std.mem.eql(u8, cmd, "check-corpus")) check_corpus_cmd.usage_text else if (std.mem.eql(u8, cmd, "check-load")) check_load_cmd.usage_text else if (std.mem.eql(u8, cmd, "convert")) convert.usage_text else if (std.mem.eql(u8, cmd, "convert-config")) convert_config.usage_text else if (std.mem.eql(u8, cmd, "graph")) graph_cmd.usage_text else if (std.mem.eql(u8, cmd, "npm")) npm_cmd.usage_text else if (std.mem.eql(u8, cmd, "mojo")) mojo_cmd.usage_text else if (std.mem.eql(u8, cmd, "autopin")) autopin.usage_text else if (std.mem.eql(u8, cmd, "rust-project")) rust_project.usage_text else if (std.mem.eql(u8, cmd, "job-analyze")) job_analyze_cmd.usage_text else if (std.mem.eql(u8, cmd, "job-build")) job_build.usage_text else if (std.mem.eql(u8, cmd, "log")) log_cmd.usage_text else if (isQuery(cmd)) query_command.usage_text else if (build_cmd.verbOf(cmd)) |v| build_cmd.usageText(v) else null;
        if (text) |t| {
            ctx.say("{s}", .{t});
            return ctxm.exit_ok;
        }
    }
    if (std.mem.eql(u8, cmd, "init")) return init.run(ctx, rest);
    if (std.mem.eql(u8, cmd, "cargo")) return cargo_cmd.run(ctx, rest);
    if (std.mem.eql(u8, cmd, "sync")) return sync.run(ctx, rest);
    if (std.mem.eql(u8, cmd, "check")) return check.run(ctx, rest);
    if (std.mem.eql(u8, cmd, "check-corpus")) return check_corpus_cmd.run(.{ .gpa = ctx.a, .dir = ctx.dir, .out = ctx.out, .err = ctx.err }, rest);
    if (std.mem.eql(u8, cmd, "check-load")) return check_load_cmd.run(.{ .gpa = ctx.a, .dir = ctx.dir, .out = ctx.out, .err = ctx.err }, rest);
    if (std.mem.eql(u8, cmd, "convert")) return convert.run(.{ .arena = ctx.a, .dir = ctx.dir, .out = ctx.out, .err = ctx.err }, rest);
    if (std.mem.eql(u8, cmd, "convert-config")) return convert_config.run(.{ .arena = ctx.a, .dir = ctx.dir, .out = ctx.out, .err = ctx.err }, rest);
    if (isGraphBuild(cmd, rest)) return graph_build_cmd.run(.{ .gpa = ctx.a, .dir = ctx.dir, .out = ctx.out, .err = ctx.err }, rest[1..]);
    if (std.mem.eql(u8, cmd, "graph")) return graph_cmd.run(.{ .gpa = ctx.a, .dir = ctx.dir, .out = ctx.out, .err = ctx.err }, rest);
    if (isQuery(cmd)) return query_cmd.run(.{ .gpa = ctx.a, .dir = ctx.dir, .out = ctx.out, .err = ctx.err }, cmd, rest);
    if (std.mem.eql(u8, cmd, "npm")) return npm_cmd.run(ctx, rest);
    if (std.mem.eql(u8, cmd, "mojo")) return mojo_cmd.run(ctx, rest);
    if (std.mem.eql(u8, cmd, "autopin")) return autopin.run(ctx, rest);
    if (std.mem.eql(u8, cmd, "rust-project")) return rust_project.run(ctx, rest);
    if (std.mem.eql(u8, cmd, "job-analyze")) return job_analyze_cmd.run(.{ .gpa = ctx.a, .dir = ctx.dir, .out = ctx.out, .err = ctx.err }, rest);
    if (std.mem.eql(u8, cmd, "job-build")) return job_build.run(ctx, rest, version);
    if (std.mem.eql(u8, cmd, "log")) return log_cmd.run(ctx, rest);
    if (build_cmd.verbOf(cmd)) |verb| return buildVerb(ctx, verb, rest);
    return ctx.usage("unknown command {s}\n{s}", .{ cmd, usage_text });
}

/// `build`, `test` and `run`: their targets go to the runner the context gives; with none, to the local runner (engine/client/local.zig)
/// over this machine (local_host.zig).
fn buildVerb(ctx: *Ctx, verb: build_cmd.Verb, rest: []const []const u8) u8 {
    var session: local_host.Session = undefined;
    const given = ctx.builder;
    if (given == null) session.open(ctx, version) catch |e| return ctx.fail("{s}: cannot start the local runner: {s}", .{ @tagName(verb), @errorName(e) });
    defer if (given == null) session.close();
    const io: build_cmd.Io = .{ .arena = ctx.a, .dir = ctx.dir, .out = ctx.out, .err = ctx.err, .runner = given orelse session.runner(), .spawn = .{ .ctx = ctx, .call = spawnFor } };
    return build_cmd.run(io, verb, rest);
}

/// `run`'s program, started through the context's seam (its `runner`), which tests give a fake.
fn spawnFor(p: *anyopaque, argv: []const []const u8) anyerror!u8 {
    const ctx: *Ctx = @ptrCast(@alignCast(p));
    return ctx.runner(ctx, argv);
}

pub fn main() !void {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const args = try std.process.argsAlloc(a);
    var out_buf: [4096]u8 = undefined;
    var err_buf: [4096]u8 = undefined;
    var out = std.fs.File.stdout().writer(&out_buf);
    var err = std.fs.File.stderr().writer(&err_buf);
    var ctx = Ctx{ .a = a, .dir = std.fs.cwd(), .out = &out.interface, .err = &err.interface };
    const code = run(&ctx, args[1..]);
    out.interface.flush() catch {};
    err.interface.flush() catch {};
    std.process.exit(code);
}
