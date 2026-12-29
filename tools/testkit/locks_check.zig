//! The check that no test takes the owner's read or search away from a path itself (`//ci:tests_lock_outside_checkout`): a test that
//! does it uses `lock` (outside_scratch.zig), which refuses a path in the checkout. In a local run a test's `std.testing.tmpDir` is in the
//! checkout (`.zig-cache/tmp`), which buck2's file watcher watches; a directory there that it may not list, or whose entries it may not
//! stat, while it adds its watches fails buck2's next command. The directory is gone again by the end of the test, so nothing left
//! after a run shows it: the check reads the tests instead.
//!
//! Read from the path and text of every package's file (the `scrub_files` of each, as the no-shell lint reads them), a test source is a
//! `.zig` file whose name ends in `_test.zig` or holds `kit`. Its text is read as Zig tokens, so a comment or a string is not code. A call
//! in it is red when it gives a mode, written as a number, whose owner bits give no read, or read alone (`0o000` to `0o4xx`): a directory
//! given it cannot be listed, or its entries cannot be stat-ed. Read and write with no search (`0o6xx`) is what a file is given, and is
//! not red. A call gives a mode when it calls
//!
//!   - one of `primitives`, the calls of the standard library that give one, by name, the mode the argument the table says;
//!   - a function of a test source whose parameter is the mode of a call that gives one (`fn lockPath(d: Dir, p: []const u8, m: mode_t)`
//!     calling `fchmodat(d.fd, p, m, 0)`), by name and with as many arguments (one fewer when it is called as a method, whose first
//!     parameter is the value before the `.`: only a function declared in a container, not at the top of a file, can be), so a helper of a test kit is followed into the tests that call it. A second function of
//!     a name already taken is not followed.
//!
//! Not read: a mode that is not a number at the call (one held in a constant, read from a variable, worked out, or given with `@as`),
//! and the mode a file is made with (`createFile`'s `.mode`), as a file is not what the watcher lists. A file given `0o4xx` (read
//! only) is red as a directory would be: the check cannot tell them apart, and `lock` gives either.
const std = @import("std");
const Token = std.zig.Token;

/// A file the check is given: its path from the repository root, and its text.
pub const Entry = struct { path: []const u8, text: []const u8 };

/// Whether the file at `path` (from the repository root) is a test source the check reads.
pub fn isTestSource(path: []const u8) bool {
    const base = if (std.mem.lastIndexOfScalar(u8, path, '/')) |i| path[i + 1 ..] else path;
    if (!std.mem.endsWith(u8, base, ".zig")) return false;
    return std.mem.endsWith(u8, base, "_test.zig") or std.mem.indexOf(u8, base, "kit") != null;
}

/// Whether a mode takes the owner's read away, or leaves the owner read alone (the red modes of the file comment).
pub fn isLocked(mode: u64) bool {
    return ((mode >> 6) & 0o7) <= 0o4;
}

/// A function that gives a path a mode: its name, which of its arguments is the mode (null: the last one), how many arguments it takes
/// (null: any number), and whether it may be called as a method (it is declared in a container).
pub const Changer = struct { name: []const u8, mode_arg: ?usize, arity: ?usize, method: bool = false };

/// The calls of the standard library that give a mode: `Dir.chmod` and `File.chmod` (one argument), `posix.fchmod`, `linux.chmod`,
/// `posix.mkdir`, and `fchmodat` and `mkdirat`, whose mode is the third.
pub const primitives = [_]Changer{
    .{ .name = "chmod", .mode_arg = null, .arity = null },
    .{ .name = "fchmod", .mode_arg = null, .arity = null },
    .{ .name = "fchmodat", .mode_arg = 2, .arity = null },
    .{ .name = "mkdir", .mode_arg = null, .arity = null },
    .{ .name = "mkdirat", .mode_arg = 2, .arity = null },
};

/// The tokens of a source, and the source they index.
const Source = struct {
    text: [:0]const u8,
    tokens: []const Token,

    fn of(a: std.mem.Allocator, text: []const u8) !Source {
        const z = try a.dupeZ(u8, text);
        var list: std.ArrayList(Token) = .empty;
        var it = std.zig.Tokenizer.init(z);
        while (true) {
            const tok = it.next();
            if (tok.tag == .eof) break;
            try list.append(a, tok);
        }
        return .{ .text = z, .tokens = list.items };
    }

    fn slice(s: Source, i: usize) []const u8 {
        return s.text[s.tokens[i].loc.start..s.tokens[i].loc.end];
    }

    fn tag(s: Source, i: usize) Token.Tag {
        return if (i < s.tokens.len) s.tokens[i].tag else .eof;
    }

    fn line(s: Source, i: usize) usize {
        return std.mem.count(u8, s.text[0..s.tokens[i].loc.start], "\n") + 1;
    }

    /// The index of the token that closes the bracket at `open`, or the end of the tokens when nothing does.
    fn close(s: Source, open: usize) usize {
        var depth: usize = 0;
        var i = open;
        while (i < s.tokens.len) : (i += 1) {
            switch (s.tokens[i].tag) {
                .l_paren, .l_bracket, .l_brace => depth += 1,
                .r_paren, .r_bracket, .r_brace => {
                    depth -= 1;
                    if (depth == 0) return i;
                },
                else => {},
            }
        }
        return s.tokens.len;
    }

    /// The arguments between the bracket at `open` and the one that closes it, each a range of tokens: split at the commas between
    /// them, a trailing comma making no empty argument.
    fn args(s: Source, a: std.mem.Allocator, open: usize) ![]const [2]usize {
        const end = s.close(open);
        var out: std.ArrayList([2]usize) = .empty;
        var depth: usize = 0;
        var from = open + 1;
        var i = open + 1;
        while (i < end) : (i += 1) {
            switch (s.tokens[i].tag) {
                .l_paren, .l_bracket, .l_brace => depth += 1,
                .r_paren, .r_bracket, .r_brace => depth -= 1,
                .comma => if (depth == 0) {
                    try out.append(a, .{ from, i });
                    from = i + 1;
                },
                else => {},
            }
        }
        if (from < end) try out.append(a, .{ from, end });
        return out.items;
    }

    /// Whether the token at `i` names a call: a name and then `(`, not the name of a function being declared.
    fn isCall(s: Source, i: usize) bool {
        return s.tag(i) == .identifier and s.tag(i + 1) == .l_paren and (i == 0 or s.tag(i - 1) != .keyword_fn);
    }
};

/// The argument of the call at `i` that is its mode by `c`, when `c` is what the call calls: its name, and its count of arguments when
/// `c` has one. Null when the call is not of `c` or has no such argument.
fn modeArg(s: Source, a: std.mem.Allocator, i: usize, c: Changer) !?[2]usize {
    if (!std.mem.eql(u8, s.slice(i), c.name)) return null;
    const list = try s.args(a, i + 1);
    var k = c.mode_arg orelse if (list.len == 0) return null else list.len - 1;
    if (c.arity) |n| {
        // Called as a method, `x.f(...)`, a function's first parameter is `x`, not an argument of the call.
        const method = c.method and list.len + 1 == n and k > 0 and i > 0 and s.tag(i - 1) == .period;
        if (list.len != n and !method) return null;
        if (method) k -= 1;
    }
    return if (k < list.len) list[k] else null;
}

/// The mode argument of the call at `i` by the first of `changers` it calls, or null when it calls none.
fn callMode(s: Source, a: std.mem.Allocator, i: usize, changers: []const Changer) !?[2]usize {
    for (changers) |c| {
        if (try modeArg(s, a, i, c)) |m| return m;
    }
    return null;
}

/// The token of an argument that is one token alone, or null.
fn single(range: [2]usize) ?usize {
    return if (range[1] == range[0] + 1) range[0] else null;
}

/// Whether a changer of the name is in `list`: a wrapper whose name is taken (a primitive's, or another's) is not added.
fn known(list: []const Changer, name: []const u8) bool {
    for (list) |k| {
        if (std.mem.eql(u8, k.name, name)) return true;
    }
    return false;
}

/// Whether the parameter `p` (a range of tokens) is named `name`: its name is the first name followed by `:`, after `comptime` or
/// `noalias` when it has one.
fn declares(s: Source, p: [2]usize, name: []const u8) bool {
    for (p[0]..p[1]) |q| {
        if (s.tag(q) == .identifier and s.tag(q + 1) == .colon) return std.mem.eql(u8, s.slice(q), name);
    }
    return false;
}

/// The token at or after `from` that opens a function's body (`{`) or ends a declaration with none (`;`), or the end of the tokens: the
/// braces of a type in the return type (`error{...}`, `struct {...}`, `union(enum) {...}`, `enum`, `opaque`) are skipped, not the body.
fn bodyOf(s: Source, from: usize) usize {
    var b = from;
    while (b < s.tokens.len) {
        switch (s.tokens[b].tag) {
            .l_brace, .semicolon => return b,
            .keyword_error, .keyword_struct, .keyword_union, .keyword_enum, .keyword_opaque => {
                var k = b + 1;
                if (s.tag(k) == .l_paren) k = s.close(k) + 1;
                b = if (s.tag(k) == .l_brace) s.close(k) + 1 else k;
            },
            else => b += 1,
        }
    }
    return b;
}

/// Adds to `changers` each function declared in `s` whose parameter is the mode of a call of one of them; returns how many it added.
fn addWrappers(a: std.mem.Allocator, s: Source, changers: *std.ArrayList(Changer)) !usize {
    var added: usize = 0;
    // The depth of braces at `j`: a function at depth 0 is at the top of the file.
    var depth: usize = 0;
    var j: usize = 0;
    while (j < s.tokens.len) : (j += 1) {
        switch (s.tag(j)) {
            .l_brace => depth += 1,
            .r_brace => depth -|= 1,
            else => {},
        }
        if (s.tag(j) != .keyword_fn or s.tag(j + 1) != .identifier or s.tag(j + 2) != .l_paren) continue;
        const params = try s.args(a, j + 2);
        // The body: the first `{` after the parameters, unless a `;` comes first (a declaration with no body).
        const b = bodyOf(s, s.close(j + 2) + 1);
        if (s.tag(b) != .l_brace) continue;
        const end = s.close(b);
        var i = b;
        while (i < end) : (i += 1) {
            if (!s.isCall(i)) continue;
            const mode = try callMode(s, a, i, changers.items) orelse continue;
            const name = s.slice(single(mode) orelse continue);
            const fn_name = s.slice(j + 1);
            if (known(changers.items, fn_name)) continue;
            for (params, 0..) |p, k| {
                if (!declares(s, p, name)) continue;
                try changers.append(a, .{ .name = fn_name, .mode_arg = k, .arity = params.len, .method = depth > 0 });
                added += 1;
                break;
            }
        }
    }
    return added;
}

pub const Report = struct {
    /// The test sources that were read.
    read: usize,
    errors: []const []const u8,
};

/// Reads every test source among `entries` and reports each red call as `path:line: <name> gives mode 0o<mode>`.
pub fn run(a: std.mem.Allocator, entries: []const Entry) !Report {
    var sources: std.ArrayList(struct { path: []const u8, src: Source }) = .empty;
    for (entries) |e| {
        if (isTestSource(e.path)) try sources.append(a, .{ .path = e.path, .src = try Source.of(a, e.text) });
    }
    var changers: std.ArrayList(Changer) = .empty;
    try changers.appendSlice(a, &primitives);
    // A wrapper of a wrapper is found on a later round; a round that adds none is the last.
    while (true) {
        var added: usize = 0;
        for (sources.items) |f| added += try addWrappers(a, f.src, &changers);
        if (added == 0) break;
    }
    var errors: std.ArrayList([]const u8) = .empty;
    for (sources.items) |f| {
        const s = f.src;
        for (0..s.tokens.len) |i| {
            if (!s.isCall(i)) continue;
            const mode = try callMode(s, a, i, changers.items) orelse continue;
            const k = single(mode) orelse continue;
            if (s.tag(k) != .number_literal) continue;
            const value = switch (std.zig.parseNumberLiteral(s.slice(k))) {
                .int => |v| v,
                else => continue,
            };
            if (!isLocked(value)) continue;
            try errors.append(a, try std.fmt.allocPrint(a, "{s}:{d}: {s} gives mode 0o{o:0>3}", .{ f.path, s.line(i), s.slice(i), value }));
        }
    }
    return .{ .read = sources.items.len, .errors = errors.items };
}

pub const usage = "usage: locks <out> [--require <path>]... (<path> <file>)...";

/// What the command line comes to: the report's text, the file it is written to (null when the command line was refused) and the exit code
/// (0 green, 1 red, 2 a refused command line).
pub const Outcome = struct { code: u8, out: ?[]const u8, text: []const u8 };

/// How the driver reads a file the command line names.
pub const ReadFn = *const fn (std.mem.Allocator, []const u8) anyerror![]const u8;

/// The fix a red call is told.
pub const fix = "make the path outside the checkout and give the mode with outside_scratch.lock (tools/testkit/README.md)";

/// The check run on a command line `locks <out> [--require <path>]... (<path> <file>)...`: each `<path>` (from the repository root) is read
/// from `<file>`. `--require` names a path that must be among them, so a rule whose packages came up empty is red, and no test source read
/// is red too.
pub fn cli(a: std.mem.Allocator, args: []const []const u8, read: ReadFn) !Outcome {
    if (args.len < 1) return .{ .code = 2, .out = null, .text = "locks: " ++ usage ++ "\n" };
    var required: std.ArrayList([]const u8) = .empty;
    var entries: std.ArrayList(Entry) = .empty;
    var k: usize = 1;
    while (k < args.len) : (k += 2) {
        if (k + 1 >= args.len) return .{ .code = 2, .out = null, .text = "locks: the arguments after <out> are pairs: " ++ usage ++ "\n" };
        if (std.mem.eql(u8, args[k], "--require")) {
            try required.append(a, args[k + 1]);
            continue;
        }
        const text = read(a, args[k + 1]) catch |e| return .{ .code = 2, .out = null, .text = try std.fmt.allocPrint(a, "locks: cannot read {s} ({s}): {s}\n", .{ args[k], args[k + 1], @errorName(e) }) };
        try entries.append(a, .{ .path = args[k], .text = text });
    }
    for (required.items) |r| {
        const found = for (entries.items) |e| {
            if (std.mem.eql(u8, e.path, r)) break true;
        } else false;
        if (!found) return .{ .code = 2, .out = null, .text = try std.fmt.allocPrint(a, "locks: the required file {s} is not among the inputs: a package is missing its scrub_files\n", .{r}) };
    }
    const rep = try run(a, entries.items);
    var text: std.ArrayList(u8) = .empty;
    // With no test source read there is no red call, so the line that says so is the last either way.
    const none = if (rep.read == 0) "RED: no test source was read\n" else "";
    try text.appendSlice(a, try std.fmt.allocPrint(a, "locks: {d} test sources read, {d} red\n{s}", .{ rep.read, rep.errors.len, none }));
    for (rep.errors) |e| try text.appendSlice(a, try std.fmt.allocPrint(a, "RED: {s}, which takes the owner's read or search away: " ++ fix ++ "\n", .{e}));
    return .{ .code = if (rep.errors.len == 0 and rep.read > 0) 0 else 1, .out = args[0], .text = text.items };
}
