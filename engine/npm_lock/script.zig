//! A package.json script read without a shell (docs/design/npm-from-package-lock.md, section 4, "Running a script in the tree"), and the
//! lifecycle scripts of a package.json (section 5). Bytes in, values out: nothing runs here.
//!
//! A script is `command args && command args`: words separated by blanks (a space or a tab), single and double quotes, a backslash,
//! leading `NAME=value` assignments, and `&&` between commands, each command run only when the one before it exited 0. What a shell would
//! act on otherwise is refused with the place it stands at (`Refusal.at`, the offset of its byte from 0), so a script never means here
//! something it does not mean under `npm run`:
//!
//! | what | why |
//! |---|---|
//! | `\|`, `\|\|` | a pipe or `\|\|` |
//! | `;` | `;` |
//! | `<`, `>` | a redirection |
//! | `&` alone | `&` (a background job) |
//! | `(`, `)` | a subshell |
//! | `$` (outside single quotes) | a variable or command substitution |
//! | a backquote | a command substitution |
//! | `*`, `?`, `[`, `]`, `{`, `}` | a glob or brace pattern (quote it to pass it to the program) |
//! | `~`, `!` | `~`, `!` |
//! | `#` | a comment |
//! | a newline or a carriage return | a newline |
//! | a quote with no end; a backslash at the end | an unterminated single or double quote; a backslash at the end |
//! | no command around `&&`, or only assignments | an empty command (or only assignments) around `&&` |
//! | `''` or `""` where the program goes | an empty command name |
//! | the program `npm` or `npx` | `npm` or `npx`, which no action runs (name the script in a target of its own) |
//!
//! In double quotes a backslash keeps `"`, `\`, `$` and a backquote, and is itself kept before any other byte, as a shell keeps it.
//! `message` gives the words a refusal is shown with.
//!
//! `lifecycle` gives the scripts of a package.json that npm runs at an install, of the names asked for, in their order.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Pair = @import("npm_lock.zig").Pair;

/// The scripts npm runs for a package it installs, in their order.
pub const install_events = [_][]const u8{ "preinstall", "install", "postinstall" };

/// The scripts `npm ci` runs for the root and for each workspace member, in their order.
pub const root_events = install_events ++ [_][]const u8{"prepare"};

/// One command of a script.
pub const Command = struct {
    /// The `NAME=value` words before the program, in their order: each name and its value.
    env: []const Pair,
    /// The program and its arguments; `argv[0]` is never empty.
    argv: []const []const u8,
};

/// Why a script cannot be read without a shell, and the offset of the byte where that stands.
pub const Refusal = struct { at: usize, why: []const u8 };

pub const Result = union(enum) {
    /// The commands, in their order, each run only when the one before it exited 0.
    commands: []const Command,
    refused: Refusal,
};

/// Reads `script` (see the file comment). Everything is allocated with `a`: pass an arena.
pub fn parse(a: Allocator, script: []const u8) Allocator.Error!Result {
    var commands: std.ArrayList(Command) = .empty;
    // The words of the command being read, and the offset each starts at.
    var words: std.ArrayList([]const u8) = .empty;
    var starts: std.ArrayList(usize) = .empty;
    var i: usize = 0;
    while (true) {
        while (i < script.len and isBlank(script[i])) i += 1;
        if (i == script.len or isAnd(script, i)) {
            if (try finish(a, &words, &starts, &commands, i)) |bad| return .{ .refused = bad };
            if (i == script.len) break;
            i += 2;
            continue;
        }
        const at = i;
        var w: std.ArrayList(u8) = .empty;
        while (i < script.len and !isBlank(script[i]) and !isAnd(script, i)) {
            const c = script[i];
            switch (c) {
                '\'' => {
                    const end = std.mem.indexOfScalarPos(u8, script, i + 1, '\'') orelse return refuse(i, "an unterminated single quote");
                    try w.appendSlice(a, script[i + 1 .. end]);
                    i = end + 1;
                },
                '"' => {
                    i += 1;
                    while (true) : (i += 1) {
                        if (i == script.len) return refuse(i, "an unterminated double quote");
                        const d = script[i];
                        switch (d) {
                            '"' => break,
                            '$', '`', '\n', '\r' => return refuse(i, why(d)),
                            '\\' => {
                                if (i + 1 == script.len) return refuse(i, "a backslash at the end");
                                const n = script[i + 1];
                                if (n == '"' or n == '\\' or n == '$' or n == '`') {
                                    try w.append(a, n);
                                    i += 1;
                                } else try w.append(a, d);
                            },
                            else => try w.append(a, d),
                        }
                    }
                    i += 1;
                },
                '\\' => {
                    if (i + 1 == script.len) return refuse(i, "a backslash at the end");
                    try w.append(a, script[i + 1]);
                    i += 2;
                },
                '|', ';', '<', '>', '&', '(', ')', '$', '`', '*', '?', '[', ']', '{', '}', '~', '!', '#', '\n', '\r' => return refuse(i, why(c)),
                else => {
                    try w.append(a, c);
                    i += 1;
                },
            }
        }
        try words.append(a, w.items);
        try starts.append(a, at);
    }
    return .{ .commands = commands.items };
}

/// The words a refusal of `script` is shown with.
pub fn message(a: Allocator, script: []const u8, r: Refusal) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "the script \"{s}\" cannot be run without a shell: {s} at byte {d}", .{ script, r.why, r.at });
}

/// What `lifecycle` gives.
pub const Lifecycle = union(enum) {
    /// The scripts of the names asked for that package.json has, in the order of the names: each name and its text.
    scripts: []const Pair,
    /// package.json is not a JSON object, its `scripts` is not an object, or a script asked for is not a string: what is wrong.
    refused: []const u8,
};

/// The scripts of `names` in the package.json `bytes`, as npm runs them at an install: a script that is the empty string is none, as npm
/// skips it.
pub fn lifecycle(a: Allocator, bytes: []const u8, names: []const []const u8) Allocator.Error!Lifecycle {
    const top = std.json.parseFromSliceLeaky(Value, a, bytes, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .refused = "is not JSON" },
    };
    if (top != .object) return .{ .refused = "is not a JSON object" };
    const scripts = switch (top.object.get("scripts") orelse return .{ .scripts = &.{} }) {
        .object => |o| o,
        else => return .{ .refused = "has a \"scripts\" that is not an object" },
    };
    var out: std.ArrayList(Pair) = .empty;
    for (names) |n| {
        const text = switch (scripts.get(n) orelse continue) {
            .string => |s| s,
            else => return .{ .refused = try std.fmt.allocPrint(a, "has a script \"{s}\" that is not a string", .{n}) },
        };
        if (text.len > 0) try out.append(a, .{ .key = n, .value = text });
    }
    return .{ .scripts = out.items };
}

fn refuse(at: usize, w: []const u8) Result {
    return .{ .refused = .{ .at = at, .why = w } };
}

fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t';
}

/// Whether `&&` starts at `i`.
fn isAnd(script: []const u8, i: usize) bool {
    return i + 1 < script.len and script[i] == '&' and script[i + 1] == '&';
}

/// Whether `s` is a name a shell assigns: a letter or `_`, then letters, digits and `_`.
fn isName(s: []const u8) bool {
    if (s.len == 0 or std.ascii.isDigit(s[0])) return false;
    for (s) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return false;
    return true;
}

/// Why the byte `c` is refused.
fn why(c: u8) []const u8 {
    return switch (c) {
        '|' => "a pipe or `||`",
        ';' => "`;`",
        '<', '>' => "a redirection",
        '&' => "`&` (a background job)",
        '(', ')' => "a subshell",
        '$' => "a variable or command substitution",
        '`' => "a command substitution",
        '*', '?', '[', ']', '{', '}' => "a glob or brace pattern (quote it to pass it to the program)",
        '~' => "`~`",
        '!' => "`!`",
        '#' => "a comment",
        else => "a newline",
    };
}

/// The words read so far as a command, its leading assignments split off, at the end of the script or at the `&&` at `at`; a refusal when
/// there is no command, or its program is empty, `npm` or `npx`.
fn finish(a: Allocator, words: *std.ArrayList([]const u8), starts: *std.ArrayList(usize), commands: *std.ArrayList(Command), at: usize) Allocator.Error!?Refusal {
    defer {
        words.clearRetainingCapacity();
        starts.clearRetainingCapacity();
    }
    var env: std.ArrayList(Pair) = .empty;
    var n: usize = 0;
    while (n < words.items.len) : (n += 1) {
        const w = words.items[n];
        const eq = std.mem.indexOfScalar(u8, w, '=') orelse break;
        if (!isName(w[0..eq])) break;
        try env.append(a, .{ .key = w[0..eq], .value = w[eq + 1 ..] });
    }
    if (n == words.items.len) return .{ .at = at, .why = "an empty command (or only assignments) around `&&`" };
    const program = words.items[n];
    if (program.len == 0) return .{ .at = starts.items[n], .why = "an empty command name (`''` or `\"\"` where the program goes)" };
    if (std.mem.eql(u8, program, "npm") or std.mem.eql(u8, program, "npx")) {
        return .{ .at = starts.items[n], .why = "`npm` or `npx`, which no action runs (name the script in a target of its own)" };
    }
    try commands.append(a, .{ .env = env.items, .argv = try a.dupe([]const u8, words.items[n..]) });
    return null;
}
