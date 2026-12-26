//! A script of package.json read without a shell (docs/design/npm-from-package-lock.md, section 4, Running a script in the tree): what
//! `npm run <name>` would run, as the commands an action starts one after another, or the one refusal of the first script that cannot be
//! read that way.
//!
//! `plan` takes the scripts `pre<name>`, `<name>` and `post<name>` that package.json has, in that order, as `npm run` runs them. Each is
//! read on its own: commands joined by `&&`, words split at blanks (a space or a tab), single and double quotes, a backslash, and leading
//! `NAME=value` words, which set a variable for their command alone. Everything else a shell would act on is refused, so a script never
//! means something here that it does not mean under `npm run`; and so are `npm` and `npx`, which an action does not have. A refusal names
//! the script's text, why, and the byte (counted from 0) where the script stops being one this reading understands:
//! `the script "<text>" cannot be run without a shell: <why> at byte <n>`. `read` reads one script's text the same way.
//!
//! `lifecycle` gives the scripts of a package.json that npm runs at an install (section 5), of the names asked for, in their order:
//! `install_events` for a package it installs, `root_events` for the root and each workspace member.
//!
//! It reads no file: the caller hands it package.json's bytes. Allocate in an arena: nothing is freed.

const std = @import("std");
const npm = @import("npm_lock.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const Pair = npm.Pair;

/// The scripts npm runs for a package it installs, in their order.
pub const install_events = [_][]const u8{ "preinstall", "install", "postinstall" };

/// The scripts `npm ci` runs for the root and for each workspace member, in their order.
pub const root_events = install_events ++ [_][]const u8{"prepare"};

/// One command of a script: started when the one before it exited 0.
pub const Command = struct {
    /// The script of package.json it is part of: `pre<name>`, `<name>` or `post<name>`.
    script: []const u8,
    /// Its leading `NAME=value` words, in their order.
    env: []const Pair,
    /// The program and its arguments, quotes and backslashes taken away. `argv[0]` is never empty.
    argv: []const []const u8,
};

/// The commands of `npm run <name>` in the order they run, or why they cannot run without a shell.
pub const Plan = union(enum) {
    commands: []const Command,
    refused: []const u8,
};

/// The commands of the script `name` of the package.json `package_json`, with its `pre` and `post` scripts around them.
pub fn plan(a: Allocator, package_json: []const u8, name: []const u8) Allocator.Error!Plan {
    const top = std.json.parseFromSliceLeaky(Value, a, package_json, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return .{ .refused = try std.mem.concat(a, u8, &.{ "package.json is not JSON (", @errorName(e), ")" }) },
    };
    const object = switch (top) {
        .object => |o| o,
        else => return .{ .refused = "package.json is not a JSON object" },
    };
    const scripts = switch (object.get("scripts") orelse return noScript(a, name)) {
        .object => |o| o,
        else => return .{ .refused = not_strings },
    };
    for (scripts.values()) |v| if (v != .string) return .{ .refused = not_strings };
    if (scripts.get(name) == null) return noScript(a, name);
    var commands: std.ArrayList(Command) = .empty;
    for ([_][]const u8{ "pre", "", "post" }) |prefix| {
        const script = try std.mem.concat(a, u8, &.{ prefix, name });
        switch (try read(a, script, (scripts.get(script) orelse continue).string)) {
            .commands => |c| try commands.appendSlice(a, c),
            .refused => |why| return .{ .refused = why },
        }
    }
    return .{ .commands = commands.items };
}

/// The commands of the script `script` of package.json, whose text is `text`, or the refusal of it, in the words `plan` gives.
pub fn read(a: Allocator, script: []const u8, text: []const u8) Allocator.Error!Plan {
    var commands: std.ArrayList(Command) = .empty;
    var r: Reader = .{ .a = a, .script = script, .text = text, .out = &commands };
    if (try r.read()) |bad| return .{ .refused = try std.fmt.allocPrint(
        a,
        "the script \"{s}\" cannot be run without a shell: {s} at byte {d}",
        .{ text, bad.why, bad.at },
    ) };
    return .{ .commands = commands.items };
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

const not_strings = "package.json: \"scripts\" is not an object of strings";

fn noScript(a: Allocator, name: []const u8) Allocator.Error!Plan {
    return .{ .refused = try std.mem.concat(a, u8, &.{ "package.json has no script \"", name, "\"" }) };
}

/// Where a script stops being one this reading understands, and why.
const Refusal = struct { at: usize, why: []const u8 };

/// The reading of one script's text into the commands it adds to `out`.
const Reader = struct {
    a: Allocator,
    script: []const u8,
    text: []const u8,
    out: *std.ArrayList(Command),
    i: usize = 0,
    env: std.ArrayList(Pair) = .empty,
    argv: std.ArrayList([]const u8) = .empty,
    /// Where the first word of the command being read starts.
    argv0_at: usize = 0,
    /// Where the `&&` that began the command being read is, if one did.
    after_and: ?usize = null,

    /// Reads the whole text: null when every command was read, else the first refusal.
    fn read(r: *Reader) Allocator.Error!?Refusal {
        while (true) {
            while (r.i < r.text.len and isBlank(r.text[r.i])) r.i += 1;
            if (r.i == r.text.len) return r.finish(null);
            if (r.isAnd(r.i)) {
                const and_at = r.i;
                if (try r.finish(and_at)) |bad| return bad;
                r.after_and = and_at;
                r.i += 2;
                continue;
            }
            const at = r.i;
            const w = switch (try r.word()) {
                .word => |w| w,
                // Line continuations alone: no word at all, as under a shell.
                .none => continue,
                .refused => |bad| return bad,
            };
            if (r.argv.items.len == 0) {
                if (w.eq) |eq| {
                    try r.env.append(r.a, .{ .key = w.bytes[0..eq], .value = w.bytes[eq + 1 ..] });
                    continue;
                }
                if (w.bytes.len == 0) return .{ .at = at, .why = "an empty command name ('' or \"\" where the program goes)" };
                r.argv0_at = at;
            }
            try r.argv.append(r.a, w.bytes);
        }
    }

    /// Ends the command being read at `and_at` (an `&&`), or at the end of the text when null.
    fn finish(r: *Reader, and_at: ?usize) Allocator.Error!?Refusal {
        if (r.argv.items.len == 0) {
            const at = and_at orelse r.after_and orelse 0;
            return .{ .at = at, .why = if (r.env.items.len == 0) "an empty command" else "assignments with no command" };
        }
        const argv = r.argv.items;
        if (std.mem.eql(u8, argv[0], "npx")) {
            return .{ .at = r.argv0_at, .why = "`npx` (an action has no npx: name the package's bin, which node_modules/.bin holds)" };
        }
        if (std.mem.eql(u8, argv[0], "npm")) {
            if (argv.len > 1 and (std.mem.eql(u8, argv[1], "run") or std.mem.eql(u8, argv[1], "run-script"))) {
                for (argv[2..]) |x| if (x.len > 0 and x[0] != '-') return .{
                    .at = r.argv0_at,
                    .why = try std.fmt.allocPrint(r.a, "`npm {s} {s}` (give the script \"{s}\" a target of its own)", .{ argv[1], x, x }),
                };
            }
            return .{ .at = r.argv0_at, .why = "`npm` (an action has no npm)" };
        }
        try r.out.append(r.a, .{ .script = r.script, .env = r.env.items, .argv = argv });
        r.env = .empty;
        r.argv = .empty;
        return null;
    }

    fn isAnd(r: *const Reader, i: usize) bool {
        return i + 1 < r.text.len and r.text[i] == '&' and r.text[i + 1] == '&';
    }

    const Word = struct {
        bytes: []const u8,
        /// The index in `bytes` of the `=` of a `NAME=value` word: a name of unquoted letters, digits and `_`, not starting with a digit.
        eq: ?usize,
    };

    /// Reads one word from `r.i`, which is not a blank, up to a blank, an `&&` or the end: `none` when it is only line continuations.
    fn word(r: *Reader) Allocator.Error!union(enum) { word: Word, none, refused: Refusal } {
        const text = r.text;
        var w: std.ArrayList(u8) = .empty;
        var eq: ?usize = null;
        // Whether every byte so far was unquoted and of a name.
        var name = true;
        // Whether a quote was read: `''` is a word, empty.
        var quoted = false;
        while (r.i < text.len and !isBlank(text[r.i]) and !r.isAnd(r.i)) {
            const at = r.i;
            const c = text[at];
            switch (c) {
                '\'' => {
                    const end = std.mem.indexOfScalarPos(u8, text, at + 1, '\'') orelse
                        return .{ .refused = .{ .at = at, .why = "an unterminated single quote" } };
                    try w.appendSlice(r.a, text[at + 1 .. end]);
                    r.i = end + 1;
                    name = false;
                    quoted = true;
                },
                '"' => {
                    r.i += 1;
                    name = false;
                    quoted = true;
                    while (true) {
                        if (r.i == text.len) return .{ .refused = .{ .at = at, .why = "an unterminated double quote" } };
                        const d = text[r.i];
                        switch (d) {
                            '"' => {
                                r.i += 1;
                                break;
                            },
                            '$' => return .{ .refused = .{ .at = r.i, .why = dollar } },
                            '`' => return .{ .refused = .{ .at = r.i, .why = backtick } },
                            '\\' => if (r.i + 1 < text.len and std.mem.indexOfScalar(u8, "\"\\$`\n", text[r.i + 1]) != null) {
                                // A shell takes the backslash away before these, and a backslash and a newline both.
                                if (text[r.i + 1] != '\n') try w.append(r.a, text[r.i + 1]);
                                r.i += 2;
                            } else {
                                try w.append(r.a, d);
                                r.i += 1;
                            },
                            else => {
                                try w.append(r.a, d);
                                r.i += 1;
                            },
                        }
                    }
                },
                '\\' => {
                    if (at + 1 == text.len) return .{ .refused = .{ .at = at, .why = "a backslash at the end" } };
                    // A backslash and a newline are a line continuation: both go.
                    if (text[at + 1] != '\n') try w.append(r.a, text[at + 1]);
                    r.i += 2;
                    name = false;
                },
                '=' => {
                    if (eq == null and name and w.items.len > 0) eq = w.items.len;
                    try w.append(r.a, c);
                    r.i += 1;
                },
                else => {
                    if (refusalOf(text, at)) |why| return .{ .refused = .{ .at = at, .why = why } };
                    if (eq == null) name = name and (std.ascii.isAlphabetic(c) or c == '_' or (w.items.len > 0 and std.ascii.isDigit(c)));
                    try w.append(r.a, c);
                    r.i += 1;
                },
            }
        }
        if (w.items.len == 0 and !quoted) return .none;
        return .{ .word = .{ .bytes = w.items, .eq = eq } };
    }
};

const dollar = "`$` (a variable or a substitution)";
const backtick = "a backtick (a command substitution)";

/// Why the unquoted byte at `i` of `text` needs a shell, or null when it is a byte of a word.
fn refusalOf(text: []const u8, i: usize) ?[]const u8 {
    return switch (text[i]) {
        '|' => if (i + 1 < text.len and text[i + 1] == '|') "`||`" else "a pipe",
        '&' => "`&` (a command in the background)",
        ';' => "`;`",
        '<', '>' => "a redirection",
        '$' => dollar,
        '`' => backtick,
        '*', '?', '[', ']', '{', '}' => "a glob or a brace (quote it to pass it to the program)",
        '(', ')' => "a subshell",
        '~' => "`~` (a home directory)",
        '#' => "`#` (a comment)",
        '!' => "`!`",
        '\n', '\r' => "a newline",
        else => null,
    };
}

fn isBlank(c: u8) bool {
    return c == ' ' or c == '\t';
}
