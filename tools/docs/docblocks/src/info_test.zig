//! info.zig: the info-string grammar, each refusal and its message, the near misses, and the bounds of each value.
//!
//! An expectation is one line: `code <lang>` and the attributes set (`no_run`, `module`, `ignore=(<reason>)`, `exit=<n>`,
//! `group=<name>`, `file=<path>`), or `output stdout` / `output stderr`, or `<refusal code>: <message>`.

const std = @import("std");
const info = @import("info.zig");
const t = std.testing;

/// The runner table of these tests: shell runs and cannot be checked without running, mojo runs and can, text and toml are only shown.
const langs = [_]info.Lang{
    .{ .name = "shell", .runs = true, .no_run = false },
    .{ .name = "mojo", .runs = true, .no_run = true },
    .{ .name = "text", .runs = false, .no_run = false },
    .{ .name = "toml", .runs = false, .no_run = false },
};

fn render(a: std.mem.Allocator, p: info.Parsed) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    switch (p) {
        .refused => |r| try out.print(a, "{s}: {s}", .{ @tagName(r.code), r.message }),
        .output => |s| try out.print(a, "output {s}", .{@tagName(s)}),
        .code => |c| {
            try out.print(a, "code {s}", .{c.lang});
            if (c.attrs.no_run) try out.appendSlice(a, " no_run");
            if (c.attrs.module) try out.appendSlice(a, " module");
            if (c.attrs.ignore) |r| try out.print(a, " ignore=({s})", .{r});
            if (c.attrs.exit) |n| try out.print(a, " exit={d}", .{n});
            if (c.attrs.group) |g| try out.print(a, " group={s}", .{g});
            if (c.attrs.file) |f| try out.print(a, " file={s}", .{f});
        },
    }
    return out.items;
}

fn expectParse(text: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try render(a, try info.parse(a, text, &langs));
    t.expectEqualStrings(want, got) catch |e| {
        std.debug.print("info string: \"{s}\"\n", .{text});
        return e;
    };
}

const Case = struct { info: []const u8, want: []const u8 };

const ATTR_HELP = "is not an attribute: they are no_run, module, ignore (reason), exit=N, group=NAME and file=PATH";
const EXIT_HELP = "write exit=N, N from 0 to 255 in decimal without a leading zero";
const GROUP_HELP = "write group=NAME, NAME of letters, digits, `_`, `.` and `-`";
const FILE_HELP = "write file=PATH, a relative path that does not leave the block's directory (no `..`)";
const NOT_LANG = "is not a language; a fence names its language first, then its attributes";
const OUTPUT_HELP = "fence-attr-bad: an output fence is ```output (what the block before it prints) or ```output stderr";

const cases = [_]Case{
    // What parses.
    .{ .info = "shell", .want = "code shell" },
    .{ .info = "  shell\t", .want = "code shell" },
    .{ .info = "mojo no_run module", .want = "code mojo no_run module" },
    .{ .info = "mojo\tno_run", .want = "code mojo no_run" },
    .{ .info = "shell ignore (needs a network) exit=3", .want = "code shell ignore=(needs a network) exit=3" },
    .{ .info = "shell ignore\t(  12345678  )", .want = "code shell ignore=(12345678)" }, // 8 characters, the fewest
    .{ .info = "shell ignore (" ++ "x" ** 160 ++ ")", .want = "code shell ignore=(" ++ "x" ** 160 ++ ")" }, // 160, the most
    .{ .info = "shell ignore (" ++ "é" ** 8 ++ ")", .want = "code shell ignore=(" ++ "é" ** 8 ++ ")" }, // characters, not bytes
    .{ .info = "shell ignore (" ++ "é" ** 160 ++ ")", .want = "code shell ignore=(" ++ "é" ** 160 ++ ")" },
    .{ .info = "shell exit=0", .want = "code shell exit=0" },
    .{ .info = "shell exit=9", .want = "code shell exit=9" },
    .{ .info = "shell exit=255", .want = "code shell exit=255" },
    .{ .info = "shell group=a.b-c_D9", .want = "code shell group=a.b-c_D9" },
    .{ .info = "shell file=conf/app.toml", .want = "code shell file=conf/app.toml" },
    .{ .info = "shell file=./a..b/c", .want = "code shell file=./a..b/c" }, // `..` inside a name leaves nothing
    .{ .info = "text", .want = "code text" },
    .{ .info = "output", .want = "output stdout" },
    .{ .info = "output stderr", .want = "output stderr" },
    // fence-no-lang.
    .{ .info = "", .want = "fence-no-lang: a fence names its language: ```sh for a block that runs, ```text for one that is only shown" },
    .{ .info = "no_run", .want = "fence-no-lang: `no_run` " ++ NOT_LANG ++ " (```sh no_run)" },
    .{ .info = "exit=1 x", .want = "fence-no-lang: `exit=1` " ++ NOT_LANG ++ " (```sh exit=1 x)" },
    .{ .info = "(why)", .want = "fence-no-lang: `(why)` " ++ NOT_LANG ++ " (```sh (why))" },
    .{ .info = "Module", .want = "fence-no-lang: `Module` " ++ NOT_LANG ++ " (```sh Module)" },
    .{ .info = "no-run", .want = "fence-no-lang: `no-run` " ++ NOT_LANG ++ " (```sh no-run)" },
    // fence-unknown-lang, and the near misses.
    .{ .info = "python", .want = "fence-unknown-lang: `python` is not a language of the runner table" },
    .{ .info = "xshell", .want = "fence-unknown-lang: `xshell` is not a language of the runner table" }, // ending in a language is no near miss
    .{ .info = ".", .want = "fence-unknown-lang: `.` is not a language of the runner table" },
    .{ .info = "Shell", .want = "fence-unknown-lang: `Shell` is not a language of the runner table; write ```shell" },
    .{ .info = ".shell", .want = "fence-unknown-lang: `.shell` is not a language of the runner table; write ```shell" },
    .{ .info = "shell:", .want = "fence-unknown-lang: `shell:` is not a language of the runner table; write ```shell" },
    .{ .info = "shell-", .want = "fence-unknown-lang: `shell-` is not a language of the runner table; write ```shell" },
    .{ .info = "shell,no_run", .want = "fence-unknown-lang: `shell,no_run` is not a language of the runner table; write ```shell no_run" },
    .{ .info = "mojo-module", .want = "fence-unknown-lang: `mojo-module` is not a language of the runner table; write ```mojo module" },
    .{ .info = "MOJO-module,no_run", .want = "fence-unknown-lang: `MOJO-module,no_run` is not a language of the runner table; write ```mojo module no_run" },
    .{ .info = "python-x", .want = "fence-unknown-lang: `python-x` is not a language of the runner table" }, // the part before the `-` is no language either
    .{ .info = "Output", .want = "fence-unknown-lang: `Output` is not a language of the runner table; write ```output" },
    .{ .info = "output-stderr", .want = "fence-unknown-lang: `output-stderr` is not a language of the runner table; write ```output stderr" },
    // fence-attr-bad.
    .{ .info = "shell verbose", .want = "fence-attr-bad: `verbose` " ++ ATTR_HELP },
    .{ .info = "shell =3", .want = "fence-attr-bad: `=3` " ++ ATTR_HELP },
    .{ .info = "shell no-run", .want = "fence-attr-bad: `no-run` is not an attribute; write `no_run`" },
    .{ .info = "shell noRun", .want = "fence-attr-bad: `noRun` is not an attribute; write `no_run`" },
    .{ .info = "shell NO_RUN,", .want = "fence-attr-bad: `NO_RUN,` is not an attribute; write `no_run`" },
    .{ .info = "shell no", .want = "fence-attr-bad: `no` " ++ ATTR_HELP }, // a word cut short is no near miss
    .{ .info = "shell modules", .want = "fence-attr-bad: `modules` " ++ ATTR_HELP }, // nor a word too long
    .{ .info = "shell Exit=1", .want = "fence-attr-bad: `Exit=1` is not an attribute; write `exit`" },
    .{ .info = "mojo module module", .want = "fence-attr-bad: `module` is given twice" },
    .{ .info = "shell exit=1 exit=2", .want = "fence-attr-bad: `exit` is given twice" },
    .{ .info = "mojo no_run=1", .want = "fence-attr-bad: `no_run=1` takes no value" },
    .{ .info = "shell module=x", .want = "fence-attr-bad: `module=x` takes no value" },
    .{ .info = "shell ignore=x", .want = "fence-attr-bad: `ignore=x` takes no value" },
    .{ .info = "shell group=a/b", .want = "fence-attr-bad: `group=a/b`: " ++ GROUP_HELP },
    .{ .info = "shell group", .want = "fence-attr-bad: `group`: " ++ GROUP_HELP },
    .{ .info = "shell group=", .want = "fence-attr-bad: `group=`: " ++ GROUP_HELP },
    .{ .info = "output stdout", .want = OUTPUT_HELP },
    .{ .info = "output stderr x", .want = OUTPUT_HELP },
    // fence-ignore-reason.
    .{ .info = "shell ignore", .want = "fence-ignore-reason: `ignore` needs a reason: ignore (why the block cannot run)" },
    .{ .info = "shell ignore because", .want = "fence-ignore-reason: `ignore` needs a reason: ignore (why the block cannot run)" },
    .{ .info = "shell ignore (1234567)", .want = "fence-ignore-reason: `ignore (1234567)`: a reason is 8 to 160 characters; this one has 7" },
    .{ .info = "shell ignore (" ++ "é" ** 161 ++ ")", .want = "fence-ignore-reason: `ignore (" ++ "é" ** 161 ++ ")`: a reason is 8 to 160 characters; this one has 161" },
    .{ .info = "shell ignore ()", .want = "fence-ignore-reason: `ignore ()`: a reason is 8 to 160 characters; this one has 0" },
    .{ .info = "shell ignore (\xff\xfe is not text)", .want = "fence-attr-bad: the info string is not UTF-8" }, // refusals quote it; the report is UTF-8
    .{ .info = "\xc3", .want = "fence-attr-bad: the info string is not UTF-8" },
    .{ .info = "shell ignore(needs a network)", .want = "fence-ignore-reason: `ignore(needs`: write `ignore (reason)`, with a space before the parenthesis" },
    .{ .info = "shell ignore (never closed", .want = "fence-ignore-reason: the reason of ignore is never closed with `)`" },
    .{ .info = "shell ignore (a (b) reason)", .want = "fence-ignore-reason: the reason of ignore holds no parenthesis" },
    .{ .info = "shell ignore (needs a network)x", .want = "fence-ignore-reason: write a space after the reason of ignore" },
    // fence-exit-bad.
    .{ .info = "shell exit", .want = "fence-exit-bad: `exit`: " ++ EXIT_HELP },
    .{ .info = "shell exit=", .want = "fence-exit-bad: `exit=`: " ++ EXIT_HELP },
    .{ .info = "shell exit=256", .want = "fence-exit-bad: `exit=256`: " ++ EXIT_HELP },
    .{ .info = "shell exit=01", .want = "fence-exit-bad: `exit=01`: " ++ EXIT_HELP },
    .{ .info = "shell exit=-1", .want = "fence-exit-bad: `exit=-1`: " ++ EXIT_HELP },
    .{ .info = "shell exit=1x", .want = "fence-exit-bad: `exit=1x`: " ++ EXIT_HELP },
    .{ .info = "shell exit=1000", .want = "fence-exit-bad: `exit=1000`: " ++ EXIT_HELP },
    // fence-file-path.
    .{ .info = "shell file", .want = "fence-file-path: `file`: " ++ FILE_HELP },
    .{ .info = "shell file=", .want = "fence-file-path: `file=`: " ++ FILE_HELP },
    .{ .info = "shell file=/etc/app.toml", .want = "fence-file-path: `file=/etc/app.toml`: " ++ FILE_HELP },
    .{ .info = "shell file=../app.toml", .want = "fence-file-path: `file=../app.toml`: " ++ FILE_HELP },
    .{ .info = "shell file=a/../../b", .want = "fence-file-path: `file=a/../../b`: " ++ FILE_HELP },
    // fence-no-run-unsupported.
    .{ .info = "shell no_run", .want = "fence-no-run-unsupported: ```shell blocks cannot be checked without running; no_run is not theirs" },
};

test "each info string parses as the grammar says, or is refused with its code and message" {
    for (cases) |c| try expectParse(c.info, c.want);
}

test "every allocation that fails is returned as OutOfMemory" {
    // Allocation n fails, for each n until the string parses with no failure; the failing allocator sits over a fresh arena, so every
    // allocation reaches it (under an arena most would be served from a block the arena already holds).
    for (cases) |c| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
            if (info.parse(failing.allocator(), c.info, &langs)) |_| {
                try t.expect(!failing.has_induced_failure);
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}
