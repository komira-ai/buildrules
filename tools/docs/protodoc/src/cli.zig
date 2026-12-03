// SPDX-License-Identifier: Apache-2.0
//! The commands of protodoc (main.zig): their flags, the files they read and write, what they print and their exit status.
//!
//!     protodoc check --descriptors FILE [--out DIR] [--service PKG.SERVICE]... [--require-comments] [--allow-undocumented FILE]
//!                    [--max-page-lines N] [--cli-style hk|call|none]
//!         Reads the FileDescriptorSet FILE and renders the reference pages (render_md.zig) of the services named, or of every service
//!         of the set when none is; writes nothing (`--out` is accepted and not used, so one flag list serves both verbs).
//!     protodoc pages --descriptors FILE --out DIR [the flags of check]
//!         The same, then writes each page under DIR (made when it does not exist), at its path; prints how many it wrote.
//!     protodoc catalog
//!         Not implemented yet: prints so and exits 2.
//!
//! `--max-page-lines` is the most lines a page may have (default 1200, a whole number above 0); a page over it is refused.
//! `--cli-style` is how a method page writes the CLI path (default hk). `--require-comments` refuses each element a page shows with no
//! comment, unless its full name is a line of the `--allow-undocumented` file (blank lines and lines starting with `#` are skipped);
//! that file may only shrink: a name in it that a page does not show without a comment (it has one now, or is on no page) is refused.
//!
//! A flag is `--name value` or `--name=value`; `--require-comments` takes no value. Every flag but `--service` is given at most once,
//! and no value is empty. Nothing is read from the environment: every setting is a flag.
//!
//! Everything goes to stdout. Exit status: 0 when nothing is refused; 1 when the set, a page or a comment is refused (each refusal a
//! line, sorted); 2 on bad usage, a file that cannot be read or written, or a verb not implemented yet. Nothing is written when anything
//! is refused. A page that cannot be written ends the run with the pages before it written; `pages` deletes nothing, so `--out` is to be a
//! directory of its own, fresh for each run (a build action's output is).

const std = @import("std");
const pool = @import("pool.zig");
const descriptor = @import("descriptor.zig");
const render_md = @import("render_md.zig");
const Allocator = std.mem.Allocator;

/// What the process does: its exit status and the bytes it prints (main.zig writes them to stdout and exits, nothing more).
pub const Outcome = struct { code: u8, stdout: []const u8 };

/// The largest descriptor set or allow file read.
pub const max_input_bytes: usize = 256 << 20;

const USAGE = "usage: protodoc check --descriptors FILE [--out DIR] [--service PKG.SERVICE]... [--require-comments]\n" ++
    "                      [--allow-undocumented FILE] [--max-page-lines N] [--cli-style hk|call|none]\n" ++
    "       protodoc pages --descriptors FILE --out DIR [the flags of check]\n" ++
    "       protodoc catalog\n";

fn usage(alloc: Allocator, why: []const u8) Allocator.Error!Outcome {
    return .{ .code = 2, .stdout = try std.mem.concat(alloc, u8, &.{ "protodoc: ", why, "\n", USAGE }) };
}

fn say(alloc: Allocator, code: u8, comptime fmt: []const u8, args: anytype) Allocator.Error!Outcome {
    return .{ .code = code, .stdout = try std.fmt.allocPrint(alloc, "protodoc: " ++ fmt ++ "\n", args) };
}

/// The flags of check and pages.
pub const Args = struct {
    descriptors: []const u8 = "",
    out: []const u8 = "",
    services: []const []const u8 = &.{},
    require_comments: bool = false,
    allow_undocumented: []const u8 = "",
    max_page_lines: usize = render_md.default_max_page_lines,
    cli_style: render_md.CliStyle = .hk,
};

pub const Parsed = union(enum) { args: Args, refused: Outcome };

const Name = enum { descriptors, out, service, @"require-comments", @"allow-undocumented", @"max-page-lines", @"cli-style" };

/// The flags of `argv` (from argv[2]), or the usage outcome that refuses them.
pub fn parse(alloc: Allocator, argv: []const []const u8) Allocator.Error!Parsed {
    var args: Args = .{};
    var services: std.ArrayList([]const u8) = .empty;
    try services.ensureTotalCapacity(alloc, argv.len);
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
        if (seen.contains(name) and name != .service) {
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
        }
    }
    args.services = services.items;
    return .{ .args = args };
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

fn notImplemented(alloc: Allocator, verb: []const u8) Allocator.Error!Outcome {
    return say(alloc, 2, "{s} is not implemented", .{verb});
}

/// What the tool does with `argv`, paths read and written relative to `dir`.
pub fn run(alloc: Allocator, dir: std.fs.Dir, argv: []const []const u8) Allocator.Error!Outcome {
    if (argv.len < 2) return usage(alloc, "no verb");
    const verb = argv[1];
    if (std.mem.eql(u8, verb, "catalog")) return notImplemented(alloc, verb);
    const write = std.mem.eql(u8, verb, "pages");
    if (!write and !std.mem.eql(u8, verb, "check")) return usage(alloc, try std.fmt.allocPrint(alloc, "unknown verb {s}", .{verb}));
    const args = switch (try parse(alloc, argv)) {
        .args => |args| args,
        .refused => |o| return o,
    };
    if (args.descriptors.len == 0) return usage(alloc, "--descriptors is required");
    if (write and args.out.len == 0) return usage(alloc, "--out is required");
    if (args.allow_undocumented.len != 0 and !args.require_comments) return usage(alloc, "--allow-undocumented needs --require-comments");
    return render(alloc, dir, args, write);
}

/// The contents of `path`, or the outcome that says it cannot be read.
fn read(alloc: Allocator, dir: std.fs.Dir, path: []const u8) Allocator.Error!union(enum) { bytes: []u8, failed: Outcome } {
    const bytes = dir.readFileAlloc(alloc, path, max_input_bytes) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return .{ .failed = try say(alloc, 2, "cannot read {s}: {s}", .{ path, @errorName(e) }) },
    };
    return .{ .bytes = bytes };
}

fn render(alloc: Allocator, dir: std.fs.Dir, args: Args, write: bool) Allocator.Error!Outcome {
    const bytes = switch (try read(alloc, dir, args.descriptors)) {
        .bytes => |b| b,
        .failed => |o| return o,
    };
    const set = descriptor.decodeSet(alloc, bytes) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return say(alloc, 1, "{s}: not a FileDescriptorSet: {s}", .{ args.descriptors, @errorName(e) }),
    };
    var diag: pool.Diagnostic = .{};
    const p = pool.build(alloc, set, &diag) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return say(alloc, 1, "{s}: {s}", .{ args.descriptors, diag.message }),
    };
    const selected = try alloc.alloc(bool, p.services.len);
    @memset(selected, args.services.len == 0);
    for (args.services) |name| {
        const sym = p.lookup(name) orelse return usage(alloc, try std.fmt.allocPrint(alloc, "--service {s} names nothing in {s}", .{ name, args.descriptors }));
        if (sym.kind != .service) return usage(alloc, try std.fmt.allocPrint(alloc, "--service {s} is {s}, not a service", .{ name, sym.kind.word() }));
        selected[sym.index] = true;
    }
    const opts: render_md.Options = .{ .cli_style = args.cli_style, .max_page_lines = args.max_page_lines };
    const r = render_md.render(alloc, &p, selected, opts, &diag) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        else => return say(alloc, 1, "{s}", .{diag.message}),
    };
    if (args.require_comments) {
        const allowed = switch (try allowList(alloc, dir, args.allow_undocumented)) {
            .names => |n| n,
            .failed => |o| return o,
        };
        const refusals = try commentRefusals(alloc, &p, r.undocumented, allowed, args.allow_undocumented);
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

/// The refusals of `--require-comments`, one line each, sorted: each element shown with no comment that `allowed` does not list, and
/// each name `allowed` lists that is not such an element.
fn commentRefusals(alloc: Allocator, p: *const pool.Pool, undocumented: []const []const u8, allowed: []const []const u8, file: []const u8) Allocator.Error![]const u8 {
    var lines_out: std.ArrayList([]const u8) = .empty;
    try lines_out.ensureTotalCapacity(alloc, undocumented.len + allowed.len);
    for (undocumented) |name| {
        if (contains(allowed, name)) continue;
        lines_out.appendAssumeCapacity(try std.fmt.allocPrint(alloc, "protodoc: {s}: no comment in the proto (--require-comments)\n", .{name}));
    }
    for (allowed) |name| {
        if (contains(undocumented, name)) continue;
        const why = if (p.lookup(name) == null) "names nothing in the descriptor set" else "is not shown without a comment: take it off the list";
        lines_out.appendAssumeCapacity(try std.fmt.allocPrint(alloc, "protodoc: {s}: listed in {s} but {s}\n", .{ name, file, why }));
    }
    std.mem.sort([]const u8, lines_out.items, {}, lessString);
    return std.mem.concat(alloc, u8, lines_out.items);
}
