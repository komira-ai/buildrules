//! The paths of artifacts (docs/output-paths.md): the check Buck2 makes of a path a rule's implementation gives (a declared name, its
//! prefix, a projection), the place in a `.bzl` file a call was made from, and the path below the project's root of an output, which
//! is made from the owner's configured label and the declared name only, never from where the repository is checked out.
//!
//! A path is a forward relative path, as Buck2's `ForwardRelativePath::new` (app/buck2_fs/src/paths/relative_path.rs,
//! `verify_relative_path`, at the commit analysis.zig names) takes one: empty, or parts joined by `/`, none of them empty, `.` or `..`,
//! no `\` and no leading `/`. The refusals, in Buck2's words, each followed by `` : `<path>` ``:
//!
//! | case | message |
//! |---|---|
//! | a leading `/` | `expected a relative path but got an absolute path instead` |
//! | a `\` anywhere | `Relative path contains a backslash` |
//! | an empty part (`a//b`, `a/`) | `Relative path contains an empty path component` |
//! | a part `.` or `..` | `expected a normalized path but got an un-normalized path instead` |
//!
//! The first of them in that order wins, and of the parts the first from the left.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const eval = @import("starlark_eval");
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// Refuses `p` with Buck2's message when it is not a forward relative path (see the file comment).
pub fn check(ev: *Eval, p: []const u8) Error!void {
    const kind = refusal(p) orelse return;
    return ev.fail("{}: `{}`", &.{ .{ .s = kind }, .{ .s = p } });
}

/// Why `p` is not a forward relative path, in Buck2's words, or null when it is one.
pub fn refusal(p: []const u8) ?[]const u8 {
    if (p.len == 0) return null;
    if (p[0] == '/') return "expected a relative path but got an absolute path instead";
    if (std.mem.indexOfScalar(u8, p, '\\') != null) return "Relative path contains a backslash";
    var it = std.mem.splitScalar(u8, p, '/');
    while (it.next()) |part| {
        if (part.len == 0) return "Relative path contains an empty path component";
        if (std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return "expected a normalized path but got an un-normalized path instead";
    }
    return null;
}

/// The number of parts of the forward relative path `p` (0 for the empty path).
pub fn parts(p: []const u8) usize {
    if (p.len == 0) return 0;
    return std.mem.count(u8, p, "/") + 1;
}

/// `x/y`, or the one of them that is not empty.
pub fn join(a: Allocator, x: []const u8, y: []const u8) Allocator.Error![]const u8 {
    if (x.len == 0) return y;
    if (y.len == 0) return x;
    return std.mem.concat(a, u8, &.{ x, "/", y });
}

/// `p` without its first `n` parts; empty when it has no more than `n`.
pub fn dropParts(p: []const u8, n: usize) []const u8 {
    var rest = p;
    for (0..n) |_| {
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse return "";
        rest = rest[slash + 1 ..];
    }
    return rest;
}

/// The last part of `p`, or null for the empty path.
pub fn fileName(p: []const u8) ?[]const u8 {
    if (p.len == 0) return null;
    const slash = std.mem.lastIndexOfScalar(u8, p, '/') orelse return p;
    return p[slash + 1 ..];
}

/// The extension of the file name `name` (Buck2's `ForwardRelativePath::extension`): what follows its last `.`, when that `.` is not
/// its first byte; null when there is none.
pub fn extension(name: []const u8) ?[]const u8 {
    const dot = std.mem.lastIndexOfScalar(u8, name, '.') orelse return null;
    if (dot == 0) return null;
    return name[dot + 1 ..];
}

/// Orders the paths `x` and `y` part by part (`a/b` before `a/b-c`, which a byte order puts after it), as Buck2 walks a directory.
pub fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    var xs = std.mem.splitScalar(u8, x, '/');
    var ys = std.mem.splitScalar(u8, y, '/');
    while (true) {
        const p = xs.next() orelse return ys.next() != null;
        const q = ys.next() orelse return false;
        switch (std.mem.order(u8, p, q)) {
            .lt => return true,
            .gt => return false,
            .eq => {},
        }
    }
}

/// Whether `prefix` is a directory above `p`, part by part (`a` is above `a/b`, not above `ab` or `a`).
pub fn above(prefix: []const u8, p: []const u8) bool {
    return p.len > prefix.len and std.mem.startsWith(u8, p, prefix) and p[prefix.len] == '/';
}

/// Where the call being made was written, as Buck2 writes a `FileSpan` (starlark-rust's `ResolvedSpan` display): `file:L:C-C2` on one
/// line, `file:L:C-L2:C2` across lines, `file:L:C` for an empty span; lines and columns from 1, columns counted in characters, the end
/// column that of the first character after the span.
pub fn callSite(ev: *Eval) Allocator.Error![]const u8 {
    return site(ev.arena, ev.module.path, ev.module.src, ev.call_span.begin, ev.call_span.end);
}

/// The bytes `begin` to `end` of `src`, the text of the file `file`, written as `callSite` writes a call.
pub fn site(a: Allocator, file: []const u8, src: []const u8, begin: usize, end: usize) Allocator.Error![]const u8 {
    const b = position(src, begin);
    const e = position(src, end);
    if (b.line == e.line and b.column == e.column) return std.fmt.allocPrint(a, "{s}:{d}:{d}", .{ file, b.line, b.column });
    if (b.line == e.line) return std.fmt.allocPrint(a, "{s}:{d}:{d}-{d}", .{ file, b.line, b.column, e.column });
    return std.fmt.allocPrint(a, "{s}:{d}:{d}-{d}:{d}", .{ file, b.line, b.column, e.line, e.column });
}

const Position = struct { line: usize, column: usize };

/// The line and column (from 1, in characters) of the byte `at` of `src`.
fn position(src: []const u8, at: usize) Position {
    const start = if (std.mem.lastIndexOfScalar(u8, src[0..at], '\n')) |i| i + 1 else 0;
    // A character is a byte that does not continue one (0b10xxxxxx).
    var column: usize = 1;
    for (src[start..at]) |c| column += @intFromBool(c & 0xc0 != 0x80);
    return .{ .line = std.mem.count(u8, src[0..start], "\n") + 1, .column = column };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// The output path.

/// The directory every output is below, relative to the project's root.
pub const root = "out";

/// The text a target name is written with in its output directory (see `escapeName`), for each byte that changes.
const escapes = [_]struct { u8, []const u8 }{
    // Buck2's `EQ_SIGN_SUBST`: `=` is hard to quote for some shells.
    .{ '=', "_eqsb_" },
    // A target name may hold `/` and `\`: written as they are, they would make directories of the name.
    .{ '/', "_sl_" },
    .{ '\\', "_bs_" },
};

/// The path of the output `declared` of the target `owner`, relative to the project's root:
/// `out/<cell>/<package>/<name>__<hash>/<declared>`, the package left out when it is the cell's root. `<name>` is the target's name
/// with `escapes` applied; `<hash>` the configuration's (`configHash`), then `-` and the execution configuration's for a target
/// analysed for a toolchain dependency, as Buck2 does. The sub-target of `owner` is not part of it.
pub fn output(a: Allocator, owner: labels.ConfiguredLabel, declared: []const u8) Allocator.Error![]const u8 {
    var cfg: [16]u8 = undefined;
    var exec: [16]u8 = undefined;
    const l = owner.label;
    return std.mem.concat(a, u8, &.{
        root,                                                     "/",
        l.cell,                                                   "/",
        l.package,                                                if (l.package.len == 0) "" else "/",
        try escapeName(a, l.name),                                "__",
        configHash(&cfg, owner.cfg),                              if (owner.exec == null) "" else "-",
        if (owner.exec) |x| configHash(&exec, x) else "",         if (declared.len == 0) "" else "/",
        declared,
    });
}

/// The 16 hexadecimal digits of a configuration in an output path: its hash, or, for one of Buck2's built-in configurations, which has
/// none, the first 8 bytes of the SHA-256 of its name, in hexadecimal. Written into `buf`.
pub fn configHash(buf: *[16]u8, c: labels.Configuration) []const u8 {
    if (c.hash) |h| return h;
    var d: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(c.name, &d, .{});
    buf.* = std.fmt.bytesToHex(d[0..8].*, .lower);
    return buf;
}

/// `name` with each byte of `escapes` replaced by its text; `name` itself when it has none.
fn escapeName(a: Allocator, name: []const u8) Allocator.Error![]const u8 {
    var len: usize = 0;
    for (name) |c| len += for (escapes) |e| {
        if (e[0] == c) break e[1].len;
    } else 1;
    if (len == name.len) return name;
    const out = try a.alloc(u8, len);
    var i: usize = 0;
    for (name) |c| {
        const text: ?[]const u8 = for (escapes) |e| {
            if (e[0] == c) break e[1];
        } else null;
        if (text) |s| {
            @memcpy(out[i..][0..s.len], s);
            i += s.len;
        } else {
            out[i] = c;
            i += 1;
        }
    }
    return out;
}
