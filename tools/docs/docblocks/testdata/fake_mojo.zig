// SPDX-License-Identifier: Apache-2.0
//! The fake Mojo compiler of the tests of `docblocks run --mojo` (os_test.zig, main_test.zig): a stand-in for the pinned Mojo of a
//! repository, not code of the package, and not the real compiler (the proof on the real one is the job of the repository that pins
//! it). It is run as docblocks runs Mojo (run.mojoRunner):
//!
//!     fake_mojo run -I DIR FILE              compile FILE, then run it
//!     fake_mojo build -I DIR -o OUT FILE     compile FILE and write OUT; nothing runs
//!
//! Compiling reads FILE line by line, and the first rule a line breaks is the error, printed as the compiler prints one,
//! `FILE:<line>:<column>: error: <what>` on stderr (FILE as it was given), with exit 1:
//!
//!     a line holding `undefined_name`                        use of unknown declaration 'undefined_name'
//!     `import M` or `from M import ...` (M's first part)     unable to locate module 'M', unless M is `std` or DIR/M.mojo is a file
//!     a line starting `struct ` or `trait ` that is indented  struct and trait declarations are only allowed at module scope
//!     a line of code at column 0 that does not start with    statements are not allowed at module scope
//!       `def `, `struct `, `trait `, `from `, `import `,
//!       `comptime `, `@` or `#`
//!     no line starting with `def main(`                      (at 1:1) module does not define a `main` function
//!
//! Running prints, in the order of the lines of FILE, the text of each line that is `print("TEXT")` (TEXT without a `"` or a `\`) and a
//! newline on stdout; a line `raise Error("TEXT")` prints `Unhandled exception caught during execution: TEXT` on stderr and exits 1.
//! Anything else is exit 3.

const std = @import("std");

fn say(file: std.fs.File, parts: []const []const u8) void {
    for (parts) |p| file.writeAll(p) catch std.process.exit(3);
}

const top_words = [_][]const u8{ "def ", "struct ", "trait ", "from ", "import ", "comptime ", "@", "#" };

/// The literal of `line` when it is `<head>("TEXT")` after its indentation.
fn literal(line: []const u8, head: []const u8) ?[]const u8 {
    const t = std.mem.trim(u8, line, " \t");
    if (!std.mem.startsWith(u8, t, head) or !std.mem.endsWith(u8, t, "\")")) return null;
    const inner = t[head.len..];
    if (inner.len < 4 or !std.mem.startsWith(u8, inner, "(\"")) return null;
    return inner[2 .. inner.len - 2];
}

/// The module a line imports, or null.
fn imported(t: []const u8) ?[]const u8 {
    const rest = if (std.mem.startsWith(u8, t, "from ")) t[5..] else if (std.mem.startsWith(u8, t, "import ")) t[7..] else return null;
    const end = std.mem.indexOfAny(u8, rest, " .,") orelse rest.len;
    return rest[0..end];
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const args = std.process.argsAlloc(a) catch return 3;
    const run = args.len == 5 and std.mem.eql(u8, args[1], "run") and std.mem.eql(u8, args[2], "-I");
    const build = args.len == 7 and std.mem.eql(u8, args[1], "build") and std.mem.eql(u8, args[2], "-I") and std.mem.eql(u8, args[4], "-o");
    if (!run and !build) return 3;
    const include = args[3];
    const path = args[args.len - 1];
    const text = std.fs.cwd().readFileAlloc(a, path, 1 << 20) catch return 3;
    const err = std.fs.File.stderr();
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    var has_main = false;
    while (lines.next()) |line| {
        n += 1;
        const t = std.mem.trimStart(u8, line, " \t");
        const col = line.len - t.len + 1;
        var why: ?[]const u8 = null;
        var at = col;
        if (std.mem.indexOf(u8, line, "undefined_name")) |k| {
            why = "use of unknown declaration 'undefined_name'";
            at = k + 1;
        } else if (imported(t)) |m| {
            const file = std.fmt.allocPrint(a, "{s}/{s}.mojo", .{ include, m }) catch return 3;
            if (!std.mem.eql(u8, m, "std")) {
                std.fs.cwd().access(file, .{}) catch {
                    why = std.fmt.allocPrint(a, "unable to locate module '{s}'", .{m}) catch return 3;
                };
            }
        } else if ((std.mem.startsWith(u8, t, "struct ") or std.mem.startsWith(u8, t, "trait ")) and col > 1) {
            why = "struct and trait declarations are only allowed at module scope";
        } else if (col == 1 and t.len > 0) {
            for (top_words) |w| {
                if (std.mem.startsWith(u8, t, w)) break;
            } else why = "statements are not allowed at module scope";
        }
        if (why) |w| {
            say(err, &.{ path, ":", std.fmt.allocPrint(a, "{d}:{d}", .{ n, at }) catch return 3, ": error: ", w, "\n" });
            return 1;
        }
        if (col == 1 and std.mem.startsWith(u8, t, "def main(")) has_main = true;
    }
    if (!has_main) {
        say(err, &.{ path, ":1:1: error: module does not define a `main` function\n" });
        return 1;
    }
    if (build) {
        std.fs.cwd().writeFile(.{ .sub_path = args[5], .data = "fake binary\n" }) catch return 3;
        return 0;
    }
    lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (literal(line, "print")) |s| say(std.fs.File.stdout(), &.{ s, "\n" });
        if (literal(line, "raise Error")) |s| {
            say(err, &.{ "Unhandled exception caught during execution: ", s, "\n" });
            return 1;
        }
    }
    return 0;
}
