//! The actions Buck2 gives a target, as Buck2 itself prints them: the program prelude_actions_main.zig runs this in a build action
//! (engine/aquery's `:buck2_actions`), and the tests of the engine's action listing compare it with this output.
//!
//! It stages the project of buck2_run.zig in `--work` (the pinned Buck2 release `--buck2`, the prelude `--prelude`, the trust store
//! `--roots`) with the files of the directory `--project` copied into it (build files, `.bzl` files and sources; a `RULES.toml` there is
//! the engine's and Buck2 does not read it; a file `X.fixture` is copied as `X`, so that the build files `BUCK.fixture` of the directory do not make
//! packages of the repository), a `.buckconfig` that names the execution platforms `root//platforms:execs` and the digest
//! algorithm SHA256 after the cells of buck2_run.zig (or after the text of the file `--buckconfig`, when it is given: a project whose
//! cells or settings are not those), and the file `aquery.bxl` (`bxl`) at its root. For each `--platform`
//! (a target platform label) it runs `buck2 --no-buckd bxl root//aquery.bxl:main --target-platforms <platform> -- --platform <platform>
//! --target <label> ...` for the `--target` labels, and puts what the script prints in `--out`, after two comment lines naming where it
//! comes from (the second holds `buck2 --version`): for each target
//!
//!     target <the configured label>
//!     platform <the platform label>
//!
//! and, for each action of the target in the order Buck2 lists them (`aquery.all_actions`), `action <index>`, one `attr <name> <value>`
//! line for each attribute of its query node (`kind`, `category`, `identifier`, then those of the action: `cmd` and the like for a run,
//! `contents` and `absolute` for a write) in the order of the fields of the struct Buck2 gives the script (by name), one
//! `output <short path>` line for each artifact it declares, and `end`. Every name, value and label is a JSON string.
//!
//! Each `--fails` (a package label pattern, such as `root//missing:`) names a package whose loading must fail: the program runs
//! `buck2 --no-buckd uquery <pattern>`, requires it to exit with an error, and writes `fails <the pattern> <the first line Buck2 printed
//! that holds "Missing", without the time before it>`; no such line fails the program.
//! Buck2 exiting with an error where it must not, or a `--fails` pattern that loads, fails the program with everything Buck2 printed.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const run_buck2 = @import("buck2_run.zig");

/// The arguments: the paths each relative to the working directory or absolute, `--target`, `--platform` and `--fails` repeated.
/// Every argument but `--fails` and `--buckconfig` is required.
pub const Args = struct {
    buck2: []const u8 = "",
    buckconfig: []const u8 = "",
    prelude: []const u8 = "",
    project: []const u8 = "",
    roots: []const u8 = "",
    work: []const u8 = "",
    out: []const u8 = "",
    target: std.ArrayList([]const u8) = .empty,
    platform: std.ArrayList([]const u8) = .empty,
    fails: std.ArrayList([]const u8) = .empty,
};

/// What the `.buckconfig` of the staged project holds after its cells: the execution platforms of the project and the digest algorithm.
pub const build_config =
    \\[build]
    \\  execution_platforms = root//platforms:execs
    \\[buck2]
    \\  digest_algorithms = SHA256
    \\
;

/// The `.buckconfig` of the staged project without `--buckconfig`: the cells of buck2_run.zig, then `build_config`.
pub const buckconfig = run_buck2.buckconfig ++ build_config;

/// The script `aquery.bxl` at the root of the project.
pub const bxl =
    \\def _impl(ctx):
    \\    for label in ctx.cli_args.target:
    \\        node = ctx.configured_targets(label)
    \\        ctx.output.print("target " + json.encode(str(node.label)))
    \\        ctx.output.print("platform " + json.encode(ctx.cli_args.platform))
    \\        for index, action in enumerate(ctx.aquery().all_actions(node)):
    \\            ctx.output.print("action " + str(index))
    \\            for name in dir(action.attrs):
    \\                ctx.output.print("attr " + json.encode(name) + " " + json.encode(getattr(action.attrs, name).value()))
    \\            for output in action.action().outputs():
    \\                ctx.output.print("output " + json.encode(output.short_path))
    \\            ctx.output.print("end")
    \\
    \\main = bxl_main(
    \\    impl = _impl,
    \\    cli_args = {
    \\        "platform": cli_args.string(),
    \\        "target": cli_args.list(cli_args.string()),
    \\    },
    \\)
    \\
;

const Failure = run_buck2.Failure;

/// Runs the program on `argv` (the arguments after the program's name). Returns the exit status: 0 when `--out` holds the actions, 1 when
/// the program failed, after one line on `err` saying why.
/// `a` is an arena: nothing is freed before the program ends.
pub fn entry(a: Allocator, argv: []const []const u8, err: *Writer) u8 {
    var f: Failure = .{};
    run(a, argv, &f) catch |e| {
        const message = switch (e) {
            error.Refused => f.message,
            error.OutOfMemory => "out of memory",
        };
        err.print("prelude_actions: {s}\n", .{message}) catch {};
        return 1;
    };
    return 0;
}

fn parse(a: Allocator, argv: []const []const u8, f: *Failure) error{ Refused, OutOfMemory }!Args {
    var args: Args = .{};
    var i: usize = 0;
    next: while (i < argv.len) : (i += 2) {
        inline for (std.meta.fields(Args)) |field| {
            if (std.mem.eql(u8, argv[i], "--" ++ field.name)) {
                if (i + 1 == argv.len) return f.refuse(a, "`{s}` needs a value", .{argv[i]});
                if (field.type == []const u8) {
                    @field(args, field.name) = argv[i + 1];
                } else {
                    try @field(args, field.name).append(a, argv[i + 1]);
                }
                continue :next;
            }
        }
        return f.refuse(a, "unknown argument `{s}`", .{argv[i]});
    }
    inline for (std.meta.fields(Args)) |field| {
        if (comptime !std.mem.eql(u8, field.name, "fails") and !std.mem.eql(u8, field.name, "buckconfig")) {
            const missing = if (field.type == []const u8) @field(args, field.name).len == 0 else @field(args, field.name).items.len == 0;
            if (missing) return f.refuse(a, "`--" ++ field.name ++ "` is required", .{});
        }
    }
    return args;
}

/// The suffix of the files of the project directory that Buck2's package rules would take for packages of the repository (`BUCK.fixture`): the copy
/// in the work directory names them without it.
const fixture_suffix = ".fixture";

fn withoutSuffix(path: []const u8) []const u8 {
    return if (std.mem.endsWith(u8, path, fixture_suffix)) path[0 .. path.len - fixture_suffix.len] else path;
}

/// Copies the files and directories below `source` into `<work>/project`, a file `X.fixture` as `X`.
fn copyProject(a: Allocator, f: *Failure, source: []const u8, work: []const u8) error{ Refused, OutOfMemory }!void {
    const cwd = std.fs.cwd();
    const to = try std.fs.path.join(a, &.{ work, "project" });
    var dest = cwd.makeOpenPath(to, .{}) catch |e| return f.refuse(a, "cannot make the directory {s}: {s}", .{ to, @errorName(e) });
    defer dest.close();
    var src = cwd.openDir(source, .{ .iterate = true }) catch |e| return f.refuse(a, "cannot read the project {s}: {s}", .{ source, @errorName(e) });
    defer src.close();
    var walker = try src.walk(a);
    defer walker.deinit();
    while (walker.next() catch |e| return f.refuse(a, "cannot read the project {s}: {s}", .{ source, @errorName(e) })) |entry_| {
        const copied = switch (entry_.kind) {
            .directory => dest.makePath(entry_.path),
            .file => src.copyFile(entry_.path, dest, withoutSuffix(entry_.path), .{}),
            else => return f.refuse(a, "cannot copy {s} of the project {s}: a {s} is neither a file nor a directory", .{ entry_.path, source, @tagName(entry_.kind) }),
        };
        copied catch |e| return f.refuse(a, "cannot copy {s} into {s}: {s}", .{ entry_.path, to, @errorName(e) });
    }
}

/// The first line of `stream` that holds `Missing`, without the time before it and the blanks around it.
fn missingLine(stream: []const u8) ?[]const u8 {
    var lines = std.mem.splitScalar(u8, stream, '\n');
    while (lines.next()) |line| {
        const said = std.mem.trim(u8, run_buck2.withoutTime(line), " \t\r");
        if (std.mem.indexOf(u8, said, "Missing") != null) return said;
    }
    return null;
}

fn json(a: Allocator, text: []const u8) error{OutOfMemory}![]u8 {
    return std.json.Stringify.valueAlloc(a, text, .{});
}

fn run(a: Allocator, argv: []const []const u8, f: *Failure) error{ Refused, OutOfMemory }!void {
    const args = try parse(a, argv, f);
    const config = if (args.buckconfig.len == 0) buckconfig else config: {
        const text = std.fs.cwd().readFileAlloc(a, args.buckconfig, 1 << 20) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return f.refuse(a, "cannot read the buckconfig {s}: {s}", .{ args.buckconfig, @errorName(e) }),
        };
        // A last line without its newline still ends before `[build]`.
        const end: []const u8 = if (text.len == 0 or text[text.len - 1] == '\n') "" else "\n";
        break :config try std.mem.concat(a, u8, &.{ text, end, build_config });
    };
    try copyProject(a, f, args.project, args.work);
    var s = try run_buck2.stage(a, f, .{ .buck2 = args.buck2, .prelude = args.prelude, .roots = args.roots, .work = args.work }, config, &.{.{ .sub_path = "aquery.bxl", .data = bxl }});

    var parts: std.ArrayList([]const u8) = .empty;
    try parts.append(a, try std.fmt.allocPrint(a,
        \\# The actions Buck2 gives the targets of a project at the pinned commit, as it printed them for each target platform
        \\# (written by tools/buck2_cases/prelude_actions.zig, not kept in the repository). {s}
        \\
    , .{s.version}));
    for (args.platform.items) |platform| {
        var cmd: std.ArrayList([]const u8) = .empty;
        try cmd.appendSlice(a, &.{ "--no-buckd", "bxl", "root//aquery.bxl:main", "--target-platforms", platform, "--", "--platform", platform });
        for (args.target.items) |target| try cmd.appendSlice(a, &.{ "--target", target });
        const r = try s.runOk(a, f, cmd.items);
        try parts.append(a, r.stdout);
    }
    for (args.fails.items) |pattern| {
        const r = try s.run(a, f, &.{ "--no-buckd", "uquery", pattern });
        if (std.meta.eql(r.term, std.process.Child.Term{ .Exited = 0 })) return f.refuse(a, "`uquery {s}` succeeded; the package must fail to load", .{pattern});
        const line = missingLine(r.stderr) orelse missingLine(r.stdout) orelse
            return f.refuse(a, "`uquery {s}` printed no line with `Missing`; it printed:\n{s}{s}", .{ pattern, r.stdout, r.stderr });
        try parts.append(a, try std.fmt.allocPrint(a, "fails {s} {s}\n", .{ try json(a, pattern), try json(a, line) }));
    }
    const text = try std.mem.concat(a, u8, parts.items);
    std.fs.cwd().writeFile(.{ .sub_path = args.out, .data = text }) catch |e| return f.refuse(a, "cannot write {s}: {s}", .{ args.out, @errorName(e) });
}
