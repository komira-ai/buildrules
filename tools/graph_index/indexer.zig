//! The syntactic indexer (`syntactic`): the indexer the driver (driver.zig) runs when a rule names none.
//!
//!   syntactic --language L --package P --files-out DIR --syms-out FILE [--dep-syms FILE]... [--doc-json FILE] -- NAME=PATH...
//!
//! For each `NAME=PATH` it prints `read PATH` on stdout, reads the file, finds its definitions (scan.zig), and writes `DIR/NAME.kgfi`
//! (kgfi.zig), making the directories. Then it writes FILE: the public symbols of all the sources, in public.syms form (syms.zig). `--dep-syms`
//! and `--doc-json` are accepted and not read, so no `read` line is printed for them. The same arguments and files give the same bytes.
//!
//! The indexer's id is `buildrules-syntactic` and its version `1`; the language configuration is the text `language L\n`.
//!
//! The symbol of a definition is symbol_id.zig's: `buildrules . PACKAGE . ` and the descriptors, where the source's name without its
//! extension gives the namespaces and the definition's name and kind the last descriptor.

const std = @import("std");
const common = @import("common.zig");
const kgfi = @import("kgfi.zig");
const scan = @import("scan.zig");
const symbol_id = @import("symbol_id.zig");
const syms = @import("syms.zig");
const Alloc = common.Alloc;
const Diag = common.Diag;
const Error = common.Error;

pub const id = "buildrules-syntactic";
pub const version = "1";
pub const prefix = "syntactic";

const single = [_][]const u8{ "--language", "--package", "--files-out", "--syms-out", "--doc-json" };
const repeated = [_][]const u8{"--dep-syms"};

/// The command line of the indexer after its name; `io.out` gets the `read` lines.
pub fn run(io: common.Io, args: []const []const u8) u8 {
    var d = Diag{ .a = io.a, .prefix = prefix };
    index(io, &d, args) catch |e| return common.report(io, &d, e);
    io.out.flush() catch return common.report(io, &d, d.fail(&.{"cannot write to stdout"}));
    return 0;
}

fn index(io: common.Io, d: *Diag, args: []const []const u8) Error!void {
    const a = io.a;
    const parsed = try common.parseOptions(d, args, &single, &repeated, true);
    const language_text = try common.need(d, parsed.single[0], "--language");
    const package = try common.need(d, parsed.single[1], "--package");
    const files_out = try common.need(d, parsed.single[2], "--files-out");
    const syms_out = try common.need(d, parsed.single[3], "--syms-out");
    const language = scan.Language.parse(language_text) orelse return d.fail(&.{ "--language must be zig, rust, mojo or c, not ", language_text });
    const sources = try a.alloc(common.Named, parsed.rest.len);
    const names = try a.alloc([]const u8, parsed.rest.len);
    for (parsed.rest, 0..) |arg, k| {
        sources[k] = try common.splitNamed(d, "source", arg);
        names[k] = sources[k].name;
    }
    try common.checkUnique(d, names);

    const lang_config = try std.mem.concat(a, u8, &.{ "language ", language_text, "\n" });
    const set_digest = try kgfi.setDigest(a, id, version);

    var public: std.ArrayList([]const u8) = .empty;
    for (sources) |src| {
        try announce(io, d, src.path);
        const bytes = try common.readAll(d, io.cwd, src.path, "the source");
        const defs = try scan.scan(a, language, src.name, bytes);
        const found = try a.alloc(kgfi.Definition, defs.len);
        for (defs, 0..) |def, k| {
            const symbol = try symbol_id.build(a, package, src.name, def.kind, def.name);
            found[k] = .{ .symbol = symbol, .name = def.name, .line = def.line, .col = def.col, .end = def.col + @as(u32, @intCast(def.name.len)) };
            if (def.public) try public.append(a, symbol);
        }
        const header = kgfi.Header{
            .blob = common.sha256(bytes),
            .indexer_id = id,
            .indexer_version = version,
            .lang_config = common.sha256(lang_config),
            .set_digest = set_digest,
        };
        const object = try kgfi.encode(a, header, src.name, language_text, found);
        const out_path = try std.mem.concat(a, u8, &.{ files_out, "/", src.name, ".kgfi" });
        try common.writeFile(d, io.cwd, out_path, object);
    }
    try common.writeFile(d, io.cwd, syms_out, try syms.format(a, syms.sortedUnique(public.items)));
}

/// The indexer as `main` runs it: the process's arguments after its name, its working directory, and the two streams as files.
pub fn process(a: Alloc, args: []const []const u8, stdout: std.fs.File, stderr: std.fs.File) u8 {
    var out_buf: [4096]u8 = undefined;
    var out = stdout.writer(&out_buf);
    var err_buf: [0]u8 = undefined;
    var err = stderr.writer(&err_buf);
    return run(.{ .a = a, .cwd = std.fs.cwd(), .out = &out.interface, .err = &err.interface }, args);
}

/// The line `read PATH` on stdout.
fn announce(io: common.Io, d: *Diag, path: []const u8) Error!void {
    for ([_][]const u8{ "read ", path, "\n" }) |part| {
        io.out.writeAll(part) catch return d.fail(&.{"cannot write to stdout"});
    }
}
