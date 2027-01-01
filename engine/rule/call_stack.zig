//! `call_stack(*, strip_frames=0)`: the calls being run, as text, as Buck2 gives them (starlark-rust's stdlib/call_stack.rs, its
//! `CallStack` and `Frame` in starlark_syntax's call_stack.rs and frame.rs, at the commit attrs.zig names). It is bound to the package's
//! host (package.zig), whose resolver names each file by its path from the root of the repository, as Buck2's code map names it.
//!
//! The frames are the interpreter's calls (`Eval.calls`), outermost first, the call of `call_stack` itself the last. The outermost is
//! left out when the host made it (a rule's `impl` the analysis runs): Buck2 leaves out the bottom of its stack, which is the module
//! while a file is evaluated and the function its host calls otherwise, and the interpreter has no frame for a module. `strip_frames`
//! takes that many frames off the innermost end. No frame left gives the empty text; else the text is
//!
//!     Traceback (most recent call last):
//!       * <file>:<line>, in <caller>
//!           <the line of the call>
//!       File <builtin>, in <caller>
//!
//! one entry for each frame: the first form for a call Starlark code made (the file and line where its call expression starts, then that
//! line, blanks taken off both ends and cut to 77 characters and `...` when longer than 80), the second for a call a builtin made
//! (`sorted`'s `key`, `map`'s function). A `partial` calls its function at a place in starlark-rust's own source (partial.rs, its
//! `rust_loc!()`): that frame is the first form at the file and line the pinned release prints, with the line `<native>`. `<caller>` is
//! the name of the frame before it, `<module>` for the first: the function whose code the line is in, as Python prints it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const labels = @import("labels");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Call = eval.interp.Call;
const Module = eval.module.Module;

/// `call_stack`, bound to the package's host (package.zig).
pub const b_call_stack: eval.value.Builtin = .{ .name = "call_stack", .call = callStackFn };

fn callStackFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const resolver = @import("package.zig").Host.of(self).resolver;
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "call_stack", args, &.{.{ .name = "strip_frames", .named_only = true }}, &out);
    // Buck2's parameter is a `u32`.
    const strip: u64 = if (out[0]) |n| blk: {
        const want = if (n == .int) eval.int.toI64(n.int) else null;
        if (want == null or want.? < 0 or want.? > std.math.maxInt(u32))
            return ev.fail("Type of parameter `strip_frames` doesn't match, expected `int` from 0 to 4294967295, actual `{}`", &.{.{ .v = n }});
        break :blk @intCast(want.?);
    } else 0;
    var text: Writer.Allocating = .init(ev.arena);
    write(ev.arena, &text.writer, ev.calls, strip, resolver) catch return ev.oom();
    return .{ .string = text.written() };
}

/// Writes the text of the calls `innermost` (`Eval.calls`) with `strip` frames taken off, each file named by `resolver` (the file
/// comment).
pub fn write(a: Allocator, w: *Writer, innermost: ?*const Call, strip: u64, resolver: *const labels.Resolver) (Allocator.Error || Writer.Error)!void {
    var frames: std.ArrayList(*const Call) = .empty;
    var c = innermost;
    while (c) |call| : (c = call.parent) try frames.append(a, call);
    std.mem.reverse(*const Call, frames.items);
    var kept = frames.items;
    if (kept.len > 0 and kept[0].span == null) kept = kept[1..];
    kept = kept[0 .. kept.len - @min(kept.len, strip)];
    if (kept.len == 0) return;
    try w.writeAll("Traceback (most recent call last):\n");
    var caller: []const u8 = "<module>";
    for (kept) |call| {
        if (call.span) |span| {
            const src = call.site.src;
            const begin = std.mem.lastIndexOfScalar(u8, src[0..span.begin], '\n');
            const start = if (begin) |b| b + 1 else 0;
            const end = std.mem.indexOfScalarPos(u8, src, span.begin, '\n') orelse src.len;
            const line = std.mem.count(u8, src[0..span.begin], "\n") + 1;
            try w.print("  * {s}:{d}, in {s}\n      ", .{ try fileOf(a, call.site, resolver), line, caller });
            try writeSnippet(w, trim(src[start..end]));
            try w.writeAll("\n");
        } else if (call.parent.?.callee == .partial) {
            // A frame without a place has a parent: the outermost one without a place is left out above.
            try w.print("  * {s}, in {s}\n      <native>\n", .{ partial_site, caller });
        } else {
            try w.print("  File <builtin>, in {s}\n", .{caller});
        }
        caller = call.name();
    }
}

/// The file of `m` as Buck2's code map names it: its path from the root of the repository (an external cell's below its mount point,
/// as the engine reads it); the interpreter's name for a module of a cell `resolver` does not know.
pub fn fileOf(a: Allocator, m: *const Module, resolver: *const labels.Resolver) Allocator.Error![]const u8 {
    var f: labels.Failure = .{};
    return resolver.projectPath(a, .{ .cell = m.at.cell, .path = m.at.path }, &f) catch |e| switch (e) {
        error.OutOfMemory => error.OutOfMemory,
        else => m.path,
    };
}

/// Where a `partial` calls its function, as the pinned release prints it: the file and line of starlark-rust's partial.rs that its
/// `rust_loc!()` records.
const partial_site = "starlark-rust/starlark/src/stdlib/partial.rs:231";

/// The most characters of a line written whole; a longer one is cut to `max_line - ellipsis.len` characters and `ellipsis`.
const max_line = 80;
const ellipsis = "...";

/// Writes `line`, cut as the file comment says; characters are Unicode code points (a byte that starts none counts as one).
fn writeSnippet(w: *Writer, line: []const u8) Writer.Error!void {
    var chars: usize = 0;
    var i: usize = 0;
    var cut: usize = line.len;
    while (i < line.len) : (chars += 1) {
        if (chars == max_line - ellipsis.len) cut = i;
        i += charLen(line, i);
    }
    if (chars <= max_line) return w.writeAll(line);
    try w.writeAll(line[0..cut]);
    try w.writeAll(ellipsis);
}

/// The bytes of the code point at `i` of `s`: one for a byte that starts none, or one whose sequence runs past the end.
fn charLen(s: []const u8, i: usize) usize {
    const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return 1;
    return if (i + n <= s.len) n else 1;
}

/// `s` without the white space at its ends, as Rust's `str::trim` takes it off: the characters of Unicode's `White_Space`.
pub fn trim(s: []const u8) []const u8 {
    var begin: usize = 0;
    var end: usize = s.len;
    while (begin < end) {
        const n = whiteAt(s[begin..end]) orelse break;
        begin += n;
    }
    while (end > begin) {
        const n = whiteBefore(s[begin..end]) orelse break;
        end -= n;
    }
    return s[begin..end];
}

/// The bytes of the white space character `s` starts with; null when it starts with none.
fn whiteAt(s: []const u8) ?usize {
    for (white) |x| if (std.mem.startsWith(u8, s, x)) return x.len;
    return null;
}

/// The bytes of the white space character `s` ends with; null when it ends with none.
fn whiteBefore(s: []const u8) ?usize {
    for (white) |x| if (std.mem.endsWith(u8, s, x)) return x.len;
    return null;
}

/// Unicode's `White_Space` characters, in UTF-8 (Rust's `char::is_whitespace`).
const white = [_][]const u8{
    "\t",
    "\n",
    "\x0b",
    "\x0c",
    "\r",
    " ",
    "\u{85}",
    "\u{a0}",
    "\u{1680}",
    "\u{2000}",
    "\u{2001}",
    "\u{2002}",
    "\u{2003}",
    "\u{2004}",
    "\u{2005}",
    "\u{2006}",
    "\u{2007}",
    "\u{2008}",
    "\u{2009}",
    "\u{200a}",
    "\u{2028}",
    "\u{2029}",
    "\u{202f}",
    "\u{205f}",
    "\u{3000}",
};
