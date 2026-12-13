// SPDX-License-Identifier: Apache-2.0
//! The commands of protodoc (main.zig): their flags, the files they read and write, what they print and their exit status.
//!
//!     protodoc check --descriptors FILE [--out DIR] [--service PKG.SERVICE]... [--require-comments] [--allow-undocumented FILE]
//!                    [--max-page-lines N] [--cli-style hk|call|none]
//!         Reads the FileDescriptorSet FILE and renders the reference pages (render_md.zig) of the services named, or of every service
//!         of the set when none is; writes nothing (`--out` is accepted and not used, so one flag list serves both verbs).
//!     protodoc pages --descriptors FILE --out DIR [the flags of check]
//!         The same, then writes each page under DIR (made when it does not exist), at its path; prints how many it wrote.
//!     protodoc catalog --descriptors FILE --server NAME --out FILE [--service PKG.SERVICE]... [--exclude SERVICE/METHOD]...
//!                      [--secret-option N] [--cli-style hk|call] [--instructions FILE] [--flags-file FILE]
//!         Writes the MCP tool catalog (catalog.zig) of the services named, or of every service, to FILE (its directory made when it
//!         does not exist); prints the file and how many tools it holds. `--server` is the server's name (1 to 64 of a-z, 0-9 and `-`, no `-` at either
//!         end or twice), `--exclude` a method kept out (docs.toml's `[api.excluded]`), `--secret-option` the number of the FieldOptions
//!         extension that marks a secret field (hostkeeper's is 50000), `--cli-style` how a tool's `argv` names the call (default hk).
//!         `--instructions` is a file of the text an MCP server hands a client when a session opens (the catalog's `instructions` key):
//!         1 to 4096 bytes of UTF-8, else refused, exit 1. `--flags-file` is a file of more flags of `catalog`, one `--name=value` to a
//!         line (white space round a line trimmed, blank lines skipped); they are read as if written after the other arguments, so a flag
//!         given in both is given twice. A line that is no `--name=value`, or that is `--flags-file`, is refused, exit 2.
//!
//! `--max-page-lines` is the most lines a page may have (default 1200, a whole number above 0); a page over it is refused.
//! `--cli-style` is how a method page writes the CLI path (default hk). `--require-comments` refuses each element a page shows with no
//! comment, unless its full name is a line of the `--allow-undocumented` file (blank lines and lines starting with `#` are skipped):
//! `undocumented-new`. That file may only shrink: a name in it that a page does not show without a comment (it has one now, or is on no
//! page) is refused, `allowlist-stale`. Each such refusal is a line `protodoc: <code>: <full name>: <why>`.
//!
//! A flag is `--name value` or `--name=value`; `--require-comments` takes no value. Every flag but `--service` and `--exclude` is given
//! at most once, and no value is empty; a flag of one verb given to another is refused. Nothing is read from the environment: every
//! setting is a flag.
//!
//! Everything goes to stdout. Exit status: 0 when nothing is refused; 1 when the set, a page or a comment is refused (each refusal a
//! line, sorted); 2 on bad usage, or a file that cannot be read or written. Nothing is written when anything is refused. A page that cannot be written ends the run with the pages before it written; `pages` deletes nothing, so `--out` is to be a
//! directory of its own, fresh for each run (a build action's output is).

const std = @import("std");
const pool = @import("pool.zig");
const descriptor = @import("descriptor.zig");
const render_md = @import("render_md.zig");
const catalog = @import("catalog.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints (main.zig writes them to stdout and exits, nothing more).
pub const Outcome = struct { code: u8, stdout: []const u8 };

/// The largest descriptor set or allow file read.
pub const max_input_bytes: usize = 256 << 20;

const USAGE = "usage: protodoc check --descriptors FILE [--out DIR] [--service PKG.SERVICE]... [--require-comments]\n" ++
    "                      [--allow-undocumented FILE] [--max-page-lines N] [--cli-style hk|call|none]\n" ++
    "       protodoc pages --descriptors FILE --out DIR [the flags of check]\n" ++
    "       protodoc catalog --descriptors FILE --server NAME --out FILE [--service PKG.SERVICE]... [--exclude SERVICE/METHOD]...\n" ++
    "                        [--secret-option N] [--cli-style hk|call] [--instructions FILE] [--flags-file FILE]\n";

fn usage(alloc: Allocator, why: []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "protodoc: ", why, "\n", USAGE }) };
}

fn say(alloc: Allocator, code: u8, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome {
    return .{ .code = code, .stdout = try std.fmt.allocPrint(alloc, "protodoc: " ++ fmt ++ "\n", args) };
}

/// The flags of the verbs.
pub const Args = struct {
    descriptors: []const u8 = "",
    out: []const u8 = "",
    services: []const []const u8 = &.{},
    require_comments: bool = false,
    allow_undocumented: []const u8 = "",
    max_page_lines: usize = render_md.default_max_page_lines,
    cli_style: render_md.CliStyle = .hk,
    server: []const u8 = "",
    excluded: []const []const u8 = &.{},
    secret_option: ?u32 = null,
    instructions: []const u8 = "",
    flags_file: []const u8 = "",
};

pub const Parsed = union(enum) { args: Args, refused: Outcome };

const Name = enum { descriptors, out, service, @"require-comments", @"allow-undocumented", @"max-page-lines", @"cli-style", server, exclude, @"secret-option", instructions, @"flags-file" };

/// Whether flag `name` is one of `catalog`'s (when `for_catalog`) or of check's and pages'.
fn belongs(name: Name, for_catalog: bool) bool {
    return switch (name) {
        .descriptors, .out, .service, .@"cli-style" => true,
        .@"require-comments", .@"allow-undocumented", .@"max-page-lines" => !for_catalog,
        .server, .exclude, .@"secret-option", .instructions, .@"flags-file" => for_catalog,
    };
}

/// The flags of `argv` (from argv[2]; argv[1] is the verb), or the usage outcome that refuses them.
pub fn parse(alloc: Allocator, argv: []const []const u8) Allocator.Error!Parsed {
    var args: Args = .{};
    const verb = argv[1];
    const for_catalog = std.mem.eql(u8, verb, "catalog");
    var services: std.ArrayList([]const u8) = .empty;
    try services.ensureTotalCapacity(alloc, argv.len);
    var excluded: std.ArrayList([]const u8) = .empty;
    try excluded.ensureTotalCapacity(alloc, argv.len);
    var seen = std.EnumSet(Name).initEmpty();
    var i: usize = 2;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        var flag = arg;
        var inline_value: ?[]const u8 = null;
        if (std.mem.indexOfScalar(u8, arg, '=')) |eq| {
            flag = arg[0..eq];
            inline_value = arg[eq + 1 ..];
        }
        const name = (if (std.mem.startsWith(u8, flag, "--")) std.meta.stringToEnum(Name, flag[2..]) else null) orelse
            return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "unknown flag {s}", .{flag})) };
        if (!belongs(name, for_catalog)) {
            return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} is not a flag of {s}", .{ flag, verb })) };
        }
        if (seen.contains(name) and name != .service and name != .exclude) {
            return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} given twice", .{flag})) };
        }
        seen.insert(name);
        // Every flag but --require-comments takes a value, never empty.
        const flag_only = name == .@"require-comments";
        const value: []const u8 = if (flag_only) blk: {
            if (inline_value != null) return .{ .refused = try usage(alloc, "--require-comments takes no value") };
            break :blk "";
        } else inline_value orelse next: {
            if (i + 1 == argv.len) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} needs a value", .{flag})) };
            i += 1;
            break :next argv[i];
        };
        if (!flag_only and value.len == 0) return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s} needs a value", .{flag})) };
        switch (name) {
            .descriptors => args.descriptors = value,
            .out => args.out = value,
            .service => services.appendAssumeCapacity(value),
            .@"require-comments" => args.require_comments = true,
            .@"allow-undocumented" => args.allow_undocumented = value,
            .@"max-page-lines" => args.max_page_lines = lines(value) orelse
                return .{ .refused = try usage(alloc, "--max-page-lines takes a whole number above 0") },
            .@"cli-style" => args.cli_style = std.meta.stringToEnum(render_md.CliStyle, value) orelse
                return .{ .refused = try usage(alloc, "--cli-style takes hk, call or none") },
            .server => args.server = if (serverName(value)) value else
                return .{ .refused = try usage(alloc, "--server takes a name: 1 to 64 of a-z, 0-9 and -, no - at either end or twice") },
            .exclude => excluded.appendAssumeCapacity(if (methodKey(value)) value else
                return .{ .refused = try usage(alloc, "--exclude takes SERVICE/METHOD") }),
            .@"secret-option" => args.secret_option = fieldNumber(value) orelse
                return .{ .refused = try usage(alloc, "--secret-option takes a field number from 1 to 536870911") },
            .instructions => args.instructions = value,
            .@"flags-file" => args.flags_file = value,
        }
    }
    args.services = services.items;
    args.excluded = excluded.items;
    return .{ .args = args };
}

/// Whether `value` is a server name: 1 to 64 of a-z, 0-9 and `-`, no `-` at either end or twice in a row (docs.toml's names).
fn serverName(value: []const u8) bool {
    if (value.len > 64 or value[0] == '-' or value[value.len - 1] == '-' or std.mem.indexOf(u8, value, "--") != null) return false;
    for (value) |c| {
        if (!std.ascii.isLower(c) and !std.ascii.isDigit(c) and c != '-') return false;
    }
    return true;
}

/// Whether `value` is `SERVICE/METHOD`: two names, neither empty, one `/` between them.
fn methodKey(value: []const u8) bool {
    const slash = std.mem.indexOfScalar(u8, value, '/') orelse return false;
    return slash != 0 and slash + 1 != value.len and std.mem.indexOfScalarPos(u8, value, slash + 1, '/') == null;
}

/// `value` as a protobuf field number: decimal digits only, 1 to 2^29 - 1.
fn fieldNumber(value: []const u8) ?u32 {
    const n = lines(value) orelse return null;
    if (n > (1 << 29) - 1) return null;
    return @intCast(n);
}

/// `value` as a number of lines: decimal digits only, above 0.
fn lines(value: []const u8) ?usize {
    for (value) |c| {
        if (!std.ascii.isDigit(c)) return null;
    }
    const n = std.fmt.parseInt(usize, value, 10) catch return null;
    if (n == 0) return null;
    return n;
}

/// What the tool does with `argv`, paths read and written relative to `dir`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    if (argv.len < 2) return usage(alloc, "no verb");
    const verb = argv[1];
    const for_catalog = std.mem.eql(u8, verb, "catalog");
    const write = std.mem.eql(u8, verb, "pages");
    if (!for_catalog and !write and !std.mem.eql(u8, verb, "check")) return usage(alloc, try std.fmt.allocPrint(alloc, "unknown verb {s}", .{verb}));
    var args = switch (try parse(alloc, argv)) {
        .args => |first| first,
        .refused => |o| return o,
    };
    if (args.flags_file.len != 0) {
        // The flags of the file are parsed as if written after the others, so each rule of the grammar holds across both.
        const expanded = switch (try withFlagsFile(alloc, dir, argv, args.flags_file)) {
            .argv => |v| v,
            .refused => |o| return o,
        };
        args = switch (try parse(alloc, expanded)) {
            .args => |second| second,
            .refused => |o| return o,
        };
    }
    if (args.descriptors.len == 0) return usage(alloc, "--descriptors is required");
    if (for_catalog) {
        if (args.server.len == 0) return usage(alloc, "--server is required");
        if (args.out.len == 0) return usage(alloc, "--out is required");
        if (args.cli_style == .none) return usage(alloc, "catalog takes --cli-style hk or call: a tool needs a command line");
        return writeCatalog(alloc, dir, args);
    }
    if (write and args.out.len == 0) return usage(alloc, "--out is required");
    if (args.allow_undocumented.len != 0 and !args.require_comments) return usage(alloc, "--allow-undocumented needs --require-comments");
    return render(alloc, dir, args, write);
}

/// `argv` followed by the flags of the file `path`: one `--name=value` to a line, white space round a line trimmed, blank lines skipped. A
/// line that is not that, or that names `--flags-file`, is refused as usage, with the file and the line number.
fn withFlagsFile(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8, path: []const u8) Allocator.Error!union(enum) { argv: []const []const u8, refused: Outcome } {
    const bytes = switch (try read(alloc, dir, path)) {
        .bytes => |b| b,
        .failed => |o| return .{ .refused = o },
    };
    var out: std.ArrayList([]const u8) = .empty;
    try out.ensureTotalCapacity(alloc, argv.len + std.mem.count(u8, bytes, "\n") + 1);
    out.appendSliceAssumeCapacity(argv);
    var it = std.mem.splitScalar(u8, bytes, '\n');
    var number: usize = 0;
    while (it.next()) |raw| {
        number += 1;
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0) continue;
        const eq = std.mem.indexOfScalar(u8, line, '=');
        if (!std.mem.startsWith(u8, line, "--") or eq == null) {
            return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s}:{d}: a line of a flags file is --name=value", .{ path, number })) };
        }
        if (std.mem.eql(u8, line[0..eq.?], "--flags-file")) {
            return .{ .refused = try usage(alloc, try std.fmt.allocPrint(alloc, "{s}:{d}: a flags file does not name another flags file", .{ path, number })) };
        }
        out.appendAssumeCapacity(line);
    }
    return .{ .argv = out.items };
}

/// The contents of `path`, or the outcome that says it cannot be read.
fn read(alloc: Allocator, dir: std.fs.Dir, path: []const u8) Allocator.Error!union(enum) { bytes: []u8, failed: Outcome } {
    const bytes = dir.readFileAlloc(alloc, path, max_input_bytes) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return .{ .failed = try say(alloc, 2, "cannot read {s}: {s}", .{ path, @errorName(e) }) },
    };
    return .{ .bytes = bytes };
}

/// The pool of the descriptor set of `args` and the services it names (every service when it names none).
const Loaded = struct { p: *const pool.Pool, selected: []const bool };

/// The set of `args` read, decoded and resolved, or the outcome that says why it cannot be.
fn load(alloc: Allocator, dir: std.fs.Dir, args: Args) Allocator.Error!union(enum) { loaded: Loaded, failed: Outcome } {
    const bytes = switch (try read(alloc, dir, args.descriptors)) {
        .bytes => |b| b,
        .failed => |o| return .{ .failed = o },
    };
    const set = descriptor.decodeSet(alloc, bytes) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return .{ .failed = try say(alloc, 1, "{s}: not a FileDescriptorSet: {s}", .{ args.descriptors, @errorName(e) }) },
    };
    var diag: pool.Diagnostic = .{};
    const p = try alloc.create(pool.Pool);
    p.* = pool.build(alloc, set, &diag) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return .{ .failed = try say(alloc, 1, "{s}: {s}", .{ args.descriptors, diag.message }) },
    };
    const selected = try alloc.alloc(bool, p.services.len);
    @memset(selected, args.services.len == 0);
    for (args.services) |name| {
        const sym = p.lookup(name) orelse return .{ .failed = try usage(alloc, try std.fmt.allocPrint(alloc, "--service {s} names nothing in {s}", .{ name, args.descriptors })) };
        if (sym.kind != .service) return .{ .failed = try usage(alloc, try std.fmt.allocPrint(alloc, "--service {s} is {s}, not a service", .{ name, sym.kind.word() })) };
        selected[sym.index] = true;
    }
    return .{ .loaded = .{ .p = p, .selected = selected } };
}

/// The instructions file `path`: its text when it is 1 to `catalog.max_instructions` bytes of UTF-8, else the outcome that says why not
/// (exit 2 when it cannot be read, exit 1 when it is refused).
fn instructionsOf(alloc: Allocator, dir: std.fs.Dir, path: []const u8) Allocator.Error!union(enum) { text: []const u8, failed: Outcome } {
    const bytes = switch (try read(alloc, dir, path)) {
        .bytes => |b| b,
        .failed => |o| return .{ .failed = o },
    };
    if (bytes.len == 0) return .{ .failed = try say(alloc, 1, "{s}: the instructions are empty", .{path}) };
    if (bytes.len > catalog.max_instructions) {
        return .{ .failed = try say(alloc, 1, "{s}: the instructions are {d} bytes; an MCP server's are at most {d}", .{ path, bytes.len, catalog.max_instructions }) };
    }
    if (!std.unicode.utf8ValidateSlice(bytes)) return .{ .failed = try say(alloc, 1, "{s}: the instructions are not UTF-8", .{path}) };
    return .{ .text = bytes };
}

/// `catalog`: the catalog of the set written to `args.out`, or its refusals.
fn writeCatalog(alloc: Allocator, dir: std.fs.Dir, args: Args) Allocator.Error!Outcome {
    const instructions: ?[]const u8 = if (args.instructions.len == 0) null else switch (try instructionsOf(alloc, dir, args.instructions)) {
        .text => |text| text,
        .failed => |o| return o,
    };
    const loaded = switch (try load(alloc, dir, args)) {
        .loaded => |l| l,
        .failed => |o| return o,
    };
    const opts: catalog.Options = .{
        .server = args.server,
        .argv_style = if (args.cli_style == .call) .call else .hk,
        .secret_option = args.secret_option,
        .excluded = args.excluded,
        .instructions = instructions,
    };
    const result = catalog.build(alloc, loaded.p, loaded.selected, opts) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return say(alloc, 1, "{s}: {s}", .{ args.descriptors, @errorName(e) }),
    };
    const made = switch (result) {
        .catalog => |c| c,
        .refused => |lines_out| return .{ .code = 1, .stdout = lines_out },
    };
    if (std.fs.path.dirnamePosix(args.out)) |sub| {
        dir.makePath(sub) catch |e| return say(alloc, 2, "cannot make {s}: {s}", .{ sub, @errorName(e) });
    }
    dir.writeFile(.{ .sub_path = args.out, .data = made.json }) catch |e| return say(alloc, 2, "cannot write {s}: {s}", .{ args.out, @errorName(e) });
    return say(alloc, 0, "wrote {s}, tools: {d}", .{ args.out, made.tools });
}

fn render(alloc: Allocator, dir: std.fs.Dir, args: Args, write: bool) Allocator.Error!Outcome {
    const loaded = switch (try load(alloc, dir, args)) {
        .loaded => |l| l,
        .failed => |o| return o,
    };
    const p = loaded.p;
    const selected = loaded.selected;
    var diag: pool.Diagnostic = .{};
    const opts: render_md.Options = .{ .cli_style = args.cli_style, .max_page_lines = args.max_page_lines };
    const r = render_md.render(alloc, p, selected, opts, &diag) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return say(alloc, 1, "{s}", .{diag.message}),
    };
    if (args.require_comments) {
        const allowed = switch (try allowList(alloc, dir, args.allow_undocumented)) {
            .names => |n| n,
            .failed => |o| return o,
        };
        const refusals = try commentRefusals(alloc, p, r.undocumented, allowed, args.allow_undocumented);
        if (refusals.len != 0) return .{ .code = 1, .stdout = refusals };
    }
    if (!write) return say(alloc, 0, "{d} pages, nothing refused", .{r.pages.len});
    var out = dir.makeOpenPath(args.out, .{}) catch |e| return say(alloc, 2, "cannot make {s}: {s}", .{ args.out, @errorName(e) });
    defer out.close();
    for (r.pages) |page| {
        if (std.fs.path.dirnamePosix(page.path)) |sub| {
            out.makePath(sub) catch |e| return say(alloc, 2, "cannot make {s}/{s}: {s}", .{ args.out, sub, @errorName(e) });
        }
        out.writeFile(.{ .sub_path = page.path, .data = page.text }) catch |e| {
            return say(alloc, 2, "cannot write {s}/{s}: {s}", .{ args.out, page.path, @errorName(e) });
        };
    }
    return say(alloc, 0, "wrote {d} pages", .{r.pages.len});
}

/// The names of the allow file `path` (none when `path` is empty), or the outcome that says it cannot be read.
fn allowList(alloc: Allocator, dir: std.fs.Dir, path: []const u8) Allocator.Error!union(enum) { names: []const []const u8, failed: Outcome } {
    if (path.len == 0) return .{ .names = &.{} };
    const bytes = switch (try read(alloc, dir, path)) {
        .bytes => |b| b,
        .failed => |o| return .{ .failed = o },
    };
    var names: std.ArrayList([]const u8) = .empty;
    try names.ensureTotalCapacity(alloc, std.mem.count(u8, bytes, "\n") + 1);
    var it = std.mem.splitScalar(u8, bytes, '\n');
    while (it.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t\r");
        if (line.len == 0 or line[0] == '#') continue;
        names.appendAssumeCapacity(line);
    }
    return .{ .names = names.items };
}

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |x| {
        if (std.mem.eql(u8, x, name)) return true;
    }
    return false;
}

fn lessString(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

/// The refusals of `--require-comments`, one line each, sorted: each element shown with no comment that `allowed` does not list
/// (`undocumented-new`), and each name `allowed` lists that is not such an element (`allowlist-stale`).
fn commentRefusals(alloc: Allocator, p: *const pool.Pool, undocumented: []const []const u8, allowed: []const []const u8, file: []const u8) Allocator.Error![]const u8 {
    var lines_out: std.ArrayList([]const u8) = .empty;
    try lines_out.ensureTotalCapacity(alloc, undocumented.len + allowed.len);
    for (undocumented) |name| {
        if (contains(allowed, name)) continue;
        lines_out.appendAssumeCapacity(try std.fmt.allocPrint(alloc, "protodoc: undocumented-new: {s}: no comment in the proto, and not " ++
            "listed by --allow-undocumented (--require-comments)\n", .{name}));
    }
    for (allowed) |name| {
        if (contains(undocumented, name)) continue;
        const why = if (p.lookup(name) == null) "names nothing in the descriptor set" else "is not shown without a comment: take it off the list";
        lines_out.appendAssumeCapacity(try std.fmt.allocPrint(alloc, "protodoc: allowlist-stale: {s}: listed in {s} but {s}\n", .{ name, file, why }));
    }
    std.mem.sort([]const u8, lines_out.items, {}, lessString);
    return std.mem.concat(alloc, u8, lines_out.items);
}
