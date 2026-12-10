// SPDX-License-Identifier: Apache-2.0
//! The fixture runner of the tests of `docblocks run` (os_test.zig, main_test.zig): a stand-in for a language runner, not code of the
//! package. It is run as `fixture_runner FILE` (run the block), `fixture_runner --check FILE` (check it without running it) or
//! `fixture_runner FILE DIR` (run the block, as a runner docs.toml binds is run: bound_os_test.zig), and FILE holds one command per
//! line; a blank line and a line starting with `#` are skipped.
//!
//!     out [TEXT]          TEXT and a newline on stdout
//!     err [TEXT]          TEXT and a newline on stderr
//!     exit N              exit with status N
//!     hang                sleep and never end
//!     flood N             N bytes of `x` on stdout
//!     signal N            send itself signal N
//!     env                 each variable of its environment, sorted, a line each
//!     pwd                 its working directory
//!     ls                  the names in its working directory, sorted, a line each
//!     write PATH [TEXT]   PATH made with TEXT and a newline; one that cannot be made is `write PATH: <error>` on stderr and exit 1
//!     cat PATH            the bytes of PATH
//!     argv PATH           PATH made with each of its own arguments after its name, a line each
//!
//! Past the last line it exits 0. A command it does not know is `line N: unknown command <word>` on stderr and exit 2 when run, and the
//! same with exit 1 when checked; a check runs nothing and prints nothing else.

const std = @import("std");

const commands = [_][]const u8{ "out", "err", "exit", "hang", "flood", "signal", "env", "pwd", "ls", "write", "cat", "argv" };

fn say(file: std.fs.File, parts: []const []const u8) void {
    for (parts) |p| file.writeAll(p) catch std.process.exit(3);
}

fn lessThan(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const args = std.process.argsAlloc(a) catch return 3;
    const check = args.len == 3 and std.mem.eql(u8, args[1], "--check");
    if (args.len != 2 and args.len != 3) return 3;
    const path = if (check) args[2] else args[1];
    const text = std.fs.cwd().readFileAlloc(a, path, 1 << 20) catch return 3;
    const stdout = std.fs.File.stdout();
    const stderr = std.fs.File.stderr();
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        n += 1;
        if (line.len == 0 or line[0] == '#') continue;
        const sp = std.mem.indexOfScalar(u8, line, ' ') orelse line.len;
        const word = line[0..sp];
        const rest = if (sp < line.len) line[sp + 1 ..] else "";
        const known = for (commands) |c| {
            if (std.mem.eql(u8, c, word)) break true;
        } else false;
        if (!known) {
            say(stderr, &.{ std.fmt.allocPrint(a, "line {d}: unknown command ", .{n}) catch return 3, word, "\n" });
            return if (check) 1 else 2;
        }
        if (check) continue;
        if (std.mem.eql(u8, word, "out")) {
            say(stdout, &.{ rest, "\n" });
        } else if (std.mem.eql(u8, word, "err")) {
            say(stderr, &.{ rest, "\n" });
        } else if (std.mem.eql(u8, word, "exit")) {
            return std.fmt.parseInt(u8, rest, 10) catch 3;
        } else if (std.mem.eql(u8, word, "hang")) {
            while (true) std.Thread.sleep(std.time.ns_per_s);
        } else if (std.mem.eql(u8, word, "flood")) {
            const count = std.fmt.parseInt(usize, rest, 10) catch return 3;
            const block = [_]u8{'x'} ** 4096;
            var left = count;
            while (left > 0) {
                const k = @min(left, block.len);
                say(stdout, &.{block[0..k]});
                left -= k;
            }
        } else if (std.mem.eql(u8, word, "signal")) {
            const sig = std.fmt.parseInt(u8, rest, 10) catch return 3;
            std.posix.kill(std.os.linux.getpid(), sig) catch return 3;
            while (true) std.Thread.sleep(std.time.ns_per_s);
        } else if (std.mem.eql(u8, word, "env")) {
            var env: std.ArrayList([]const u8) = .empty;
            for (std.os.environ) |e| env.append(a, std.mem.span(e)) catch return 3;
            std.mem.sort([]const u8, env.items, {}, lessThan);
            for (env.items) |e| say(stdout, &.{ e, "\n" });
        } else if (std.mem.eql(u8, word, "pwd")) {
            say(stdout, &.{ std.process.getCwdAlloc(a) catch return 3, "\n" });
        } else if (std.mem.eql(u8, word, "ls")) {
            var dir = std.fs.cwd().openDir(".", .{ .iterate = true }) catch return 3;
            defer dir.close();
            var names: std.ArrayList([]const u8) = .empty;
            var it = dir.iterate();
            while (it.next() catch return 3) |e| names.append(a, a.dupe(u8, e.name) catch return 3) catch return 3;
            std.mem.sort([]const u8, names.items, {}, lessThan);
            for (names.items) |name| say(stdout, &.{ name, "\n" });
        } else if (std.mem.eql(u8, word, "write")) {
            const s2 = std.mem.indexOfScalar(u8, rest, ' ') orelse rest.len;
            const target = rest[0..s2];
            const body = if (s2 < rest.len) rest[s2 + 1 ..] else "";
            const data = std.mem.concat(a, u8, &.{ body, "\n" }) catch return 3;
            std.fs.cwd().writeFile(.{ .sub_path = target, .data = data }) catch |e| {
                say(stderr, &.{ "write ", target, ": ", @errorName(e), "\n" });
                return 1;
            };
        } else if (std.mem.eql(u8, word, "argv")) {
            var lines_of: std.ArrayList(u8) = .empty;
            for (args[1..]) |arg| lines_of.print(a, "{s}\n", .{arg}) catch return 3;
            std.fs.cwd().writeFile(.{ .sub_path = rest, .data = lines_of.items }) catch return 3;
        } else {
            const bytes = std.fs.cwd().readFileAlloc(a, rest, 1 << 20) catch return 3;
            say(stdout, &.{bytes});
        }
    }
    return 0;
}
