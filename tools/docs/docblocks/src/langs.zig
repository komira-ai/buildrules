// SPDX-License-Identifier: Apache-2.0
//! The language runners of `docblocks run` (run.zig's runner table): python, rust, sh, typescript and zig. Each binds the programs it
//! needs with flags of its own (`--sh PROGRAM`, `--rustc PROGRAM`, `--node PROGRAM` and `--tsc FILE`, ...); a language is in the table
//! when every flag of it is given, and is not when none is (its fences are then refused as `fence-unknown-lang`, page.zig). Giving some
//! of a language's flags and not the others is bad usage (cli.zig).
//!
//! Each program is linked as `lang/<link>` in the work directory, outside PATH, and run through that link: a busybox picks its applet by
//! the name it is run as, so `--sh` may be a busybox, and a block cannot call a program of a runner by name unless it is also bound as
//! a tool. In the rows below a word `lang/<link>` is that link's absolute path. Each block runs in its directory (run.zig) with the
//! path of its text as the last argument:
//!
//! | language     | flags             | runs                                                | `no_run` (and a `file=` block) is checked by   |
//! |--------------|-------------------|-----------------------------------------------------|------------------------------------------------|
//! | `python`     | `--python`        | `python3 -I FILE`                                   | `python3 -I -c <compile_only> FILE`: compiled  |
//! | `rust`       | `--rustc`         | `rustc <rust_flags> -o docblocks-run.out FILE`, then | `rustc <rust_flags> --crate-type lib`          |
//! |              |                   | `docblocks-run.out` (`rust_build`)                  | `--emit=metadata=... FILE` (`rust_check`)      |
//! | `sh`         | `--sh`            | `sh -eu FILE`                                       | `sh -n FILE`: read, not run                    |
//! | `typescript` | `--node`, `--tsc` | `node tsc --noEmit --strict ... FILE` (`tsc_check`), | the same tsc: type-checked, not run            |
//! |              |                   | then `node --disable-warning=ExperimentalWarning FILE` |                                             |
//! | `zig`        | `--zig`           | `zig run FILE`; `zig test FILE` with no main        | `zig ast-check FILE`: parsed and lowered       |
//!
//! `-I` is Python's isolated mode: no PYTHON* variable is read, the user's site directory (under HOME, the block's directory) is not
//! added, and neither the working directory nor the script's directory (`text/`, outside the block's directory) is on `sys.path`.
//!
//! Rust, Zig and TypeScript blocks are compiled, so their text is the file `text/b<line>.<ext>` in which line n is page line n
//! (program.zig): a Rust block with no `fn main(` (and not `module`) is wrapped in `fn main() {` ... `}`, a Zig block with no
//! `pub fn main(` runs as `zig test`. A Rust block is built first (`build`), and the program it writes in the block's directory runs
//! (`built`); a TypeScript block is type-checked by tsc first, and node runs it: Node strips the types (`--erasableSyntaxOnly` makes
//! tsc refuse the TypeScript that Node cannot strip). When the first step fails the row is its, and the second does not run.
//!
//! `--rustc` is a rustc that links: it is given rustc's arguments and must find its own linker (rustc runs `cc`, and PATH holds only the
//! tools bound), such as rules/rust/rustc_launch.zig, the launcher of this repository's pinned rustc. `--tsc` is the `lib/tsc.js` (or
//! `bin/tsc`) of the typescript package, run by `--node`. A block that needs a crate or an npm package, or a browser, is not these
//! runners' to run: a page binds a runner of its own for its language (`--runner LANG=PROGRAM`, cli.zig).
//!
//! The tools a page may call are bound by name (`--tool NAME=PROGRAM`, cli.zig): each is linked as `bin/NAME`, and `bin` is the PATH of
//! every run, so a name that is not bound is not found.

const std = @import("std");
const run = @import("run.zig");
const Allocator = std.mem.Allocator;

/// A program a language runner binds: the flag of `docblocks run` that names it, and the name it is linked as in the work directory's
/// `lang/`.
pub const Bind = struct { flag: []const u8, link: []const u8 };

/// A language runner. In `run`, `no_main`, `build` and `check`, a word `lang/<link>` is the path of that link in the work directory.
pub const Lang = struct {
    /// The language of its fences.
    name: []const u8,
    /// The programs it binds, each by its flag.
    binds: []const Bind,
    /// The words that run a block; the path of the block's text is added (but for a language with `built`).
    run: []const []const u8,
    /// The same when the block is checked without running it.
    check: []const []const u8,
    /// How the text of a block is written (run.Wrap), and the extension of its file `text/b<line>.<ext>`; null: `text/<line>.<lang>`.
    wrap: run.Wrap = .none,
    ext: ?[]const u8 = null,
    /// The starts of a line (after its spaces) that declare the program's main.
    mains: []const []const u8 = &.{},
    /// The words that run a block that declares no main; null: `run`.
    no_main: ?[]const []const u8 = null,
    /// The words that run on the text first, as a check: the block runs only when they pass. Null: none.
    build: ?[]const []const u8 = null,
    /// What `build` writes in the block's directory: the program that runs, given no argument. Null: `run` runs the text.
    built: ?[]const u8 = null,
};

/// The program `python3 -I -c` runs to check a block: it compiles the file named by its first argument, and runs and writes nothing.
pub const compile_only = "import sys; compile(open(sys.argv[1], 'rb').read(), sys.argv[1], 'exec')";

/// The name of the program a Rust block is built into, in its directory.
pub const rust_out = "docblocks-run.out";

/// The flags of every rustc a Rust block is given: the edition of the blocks, and one crate name, so that a `file=` path that is no
/// crate name (`my-helper.rs`) is checked as well.
const rust_flags = [_][]const u8{ "--edition", "2024", "--crate-name", "docblocks_block" };

/// The rustc of a Rust block that runs: built into `rust_out`.
const rust_build = [_][]const u8{"lang/rustc"} ++ rust_flags ++ [_][]const u8{ "-o", rust_out };

/// The rustc of a Rust block that is checked: compiled as a library to its metadata, so nothing is linked and a `file=` module with no
/// `main` passes.
const rust_check = [_][]const u8{"lang/rustc"} ++ rust_flags ++ [_][]const u8{ "--crate-type", "lib", "--emit=metadata=docblocks-check.rmeta" };

/// The tsc of a TypeScript block, run by node, before the block runs and when it is checked: strict, the language of ES2022 (whose default libraries hold the DOM's `console`), and
/// only the TypeScript that Node can strip; nothing is written.
const tsc_check = [_][]const u8{ "lang/node", "lang/tsc", "--noEmit", "--strict", "--target", "es2022", "--erasableSyntaxOnly" };

/// Every language runner, sorted by name.
pub const table = [_]Lang{
    .{
        .name = "python",
        .binds = &.{.{ .flag = "--python", .link = "python3" }},
        .run = &.{ "lang/python3", "-I" },
        .check = &.{ "lang/python3", "-I", "-c", compile_only },
    },
    .{
        .name = "rust",
        .binds = &.{.{ .flag = "--rustc", .link = "rustc" }},
        .wrap = .rust,
        .ext = "rs",
        .mains = &.{ "fn main(", "pub fn main(" },
        .build = &rust_build,
        .built = rust_out,
        .run = &.{},
        .check = &rust_check,
    },
    .{
        .name = "sh",
        .binds = &.{.{ .flag = "--sh", .link = "sh" }},
        .run = &.{ "lang/sh", "-eu" },
        .check = &.{ "lang/sh", "-n" },
    },
    .{
        .name = "typescript",
        .binds = &.{ .{ .flag = "--node", .link = "node" }, .{ .flag = "--tsc", .link = "tsc" } },
        .wrap = .lines,
        .ext = "ts",
        .build = &tsc_check,
        .run = &.{ "lang/node", "--disable-warning=ExperimentalWarning" },
        .check = &tsc_check,
    },
    .{
        .name = "zig",
        .binds = &.{.{ .flag = "--zig", .link = "zig" }},
        .wrap = .lines,
        .ext = "zig",
        .mains = &.{"pub fn main("},
        .run = &.{ "lang/zig", "run" },
        .no_main = &.{ "lang/zig", "test" },
        .check = &.{ "lang/zig", "ast-check" },
    },
};

/// The most programs one language runner binds.
pub const max_binds = blk: {
    var most: usize = 0;
    for (table) |l| most = @max(most, l.binds.len);
    break :blk most;
};

/// A program of a language runner, as `docblocks run` takes it: its language (an index in `table`) and how it is bound.
pub const Flag = struct { lang: usize, bind: Bind };

/// Every program of every language runner, in the order of `table`, then of `binds`.
pub const flags = blk: {
    var n: usize = 0;
    for (table) |l| n += l.binds.len;
    var out: [n]Flag = undefined;
    var k: usize = 0;
    for (table, 0..) |l, i| {
        for (l.binds) |b| {
            out[k] = .{ .lang = i, .bind = b };
            k += 1;
        }
    }
    break :blk out;
};

/// The index in `table` of the language `name`, or null.
pub fn byName(name: []const u8) ?usize {
    for (table, 0..) |l, k| {
        if (std.mem.eql(u8, l.name, name)) return k;
    }
    return null;
}

/// The path of `b`'s link, relative to the work directory: `lang/<link>`.
pub fn linkPath(alloc: Allocator, b: Bind) Allocator.Error![]const u8 {
    return std.fs.path.join(alloc, &.{ "lang", b.link });
}

/// `words` with each `lang/<link>` made the absolute path of that link under `work_path`.
fn resolve(alloc: Allocator, words: []const []const u8, work_path: []const u8) Allocator.Error![]const []const u8 {
    const out = try alloc.alloc([]const u8, words.len);
    for (words, out) |w, *o| o.* = if (std.mem.startsWith(u8, w, "lang/")) try std.fs.path.join(alloc, &.{ work_path, w }) else w;
    return out;
}

fn resolveOpt(alloc: Allocator, words: ?[]const []const u8, work_path: []const u8) Allocator.Error!?[]const []const u8 {
    return if (words) |w| try resolve(alloc, w, work_path) else null;
}

/// The row of the runner table for `l`, its programs linked in the work directory whose absolute path is `work_path`.
pub fn runner(alloc: Allocator, l: Lang, work_path: []const u8) Allocator.Error!run.Runner {
    return .{
        .lang = l.name,
        .run = try resolve(alloc, l.run, work_path),
        .check = try resolve(alloc, l.check, work_path),
        .wrap = l.wrap,
        .ext = l.ext,
        .mains = l.mains,
        .no_main = try resolveOpt(alloc, l.no_main, work_path),
        .build = try resolveOpt(alloc, l.build, work_path),
        .built = l.built,
    };
}

/// The longest name a tool may be bound as.
pub const max_tool_name = 64;

/// A name a tool may be bound as (`--tool NAME=PROGRAM`), a file of `bin/`: 1 to 64 letters, digits, `_`, `-`, `.` and `+`, not
/// starting with `.` or `-`.
pub fn toolNameOk(name: []const u8) bool {
    if (name.len == 0 or name.len > max_tool_name or name[0] == '.' or name[0] == '-') return false;
    for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "_-.+", c) == null) return false;
    }
    return true;
}
