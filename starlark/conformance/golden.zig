//! The golden test driver: checks the lexer against starlark-rust's lexer goldens (starlark/conformance/data/syntax), byte for byte.
//!
//! A golden file is upstream's `make_golden` output (starlark_syntax/src/golden_test_template.rs): a six-line `# @generated` header,
//! then one or more blocks `Program:\n<program>\n\nTokens:\n<listing>` (lexer_tests.rs `lexer_golden_test`) or
//! `Program:\n<program>\n\nError:\n<error>\n` (`lexer_fail_golden_test`), blocks after the first preceded by a blank line, and the
//! whole text with its trailing whitespace trimmed and one newline added. `check` splits the file into its programs, lexes each,
//! writes the file again from what the lexer gave (a listing, or the rendered error when lexing fails) and compares the two texts
//! exactly; a difference is shown as a line diff. A program of a `Tokens:` block is also lexed with every newline written `\r\n`, which
//! must give the same tokens, as upstream's `lex_tokens` checks before it writes the listing. (Its other check, that token spans never go
//! backwards, is a unit test over every golden program: golden_test.zig.)
//!
//! `run` is the command (golden_main.zig): every file given, `PASS` or `FAIL` each, `goldens N/M`, and the ratchet of
//! expected_goldens.txt.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const syntax = @import("starlark_syntax");
const lexer = syntax.lexer;
const listing = syntax.listing;
const diagnostic = syntax.diagnostic;

/// The first lines of every golden file.
pub const header =
    "# @generated\n" ++
    "# To regenerate, run:\n" ++
    "# ```\n" ++
    "# STARLARK_RUST_REGENERATE_GOLDEN_TESTS=1 cargo test -p starlark --lib\n" ++
    "# ```\n" ++
    "\n";

/// The file name errors are rendered with (upstream's `lexer_fail_golden_test` gives its codemap the name `x`).
const error_filename = "x";

pub const Outcome = struct {
    pass: bool,
    /// Why it failed: the line diff and any failed check, one per line; empty when it passed.
    detail: []const u8,
};

/// Checks one golden file's text. Everything allocated lives in `arena`.
pub fn check(arena: Allocator, text: []const u8) Allocator.Error!Outcome {
    var detail: Writer.Allocating = .init(arena);
    const d = &detail.writer;
    var got: Writer.Allocating = .init(arena);
    const g = &got.writer;
    checkInto(arena, text, g, d) catch |e| switch (e) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
        error.Malformed => return .{ .pass = false, .detail = detail.written() },
    };
    const want = listing.trimEnd(got.written());
    const rebuilt = try std.mem.concat(arena, u8, &.{ want, "\n" });
    if (!std.mem.eql(u8, rebuilt, text)) writeDiff(arena, d, text, rebuilt) catch return error.OutOfMemory;
    return .{ .pass = detail.written().len == 0, .detail = detail.written() };
}

const CheckError = Allocator.Error || Writer.Error || error{Malformed};

/// Writes to `g` the file the lexer's output makes of `text`'s programs; a check that fails is a line in `d`.
fn checkInto(arena: Allocator, text: []const u8, g: *Writer, d: *Writer) CheckError!void {
    if (!std.mem.startsWith(u8, text, header)) {
        try d.writeAll("  the file does not start with the generated-file header of upstream's golden tests\n");
        return error.Malformed;
    }
    try g.writeAll(header);
    const body = text[header.len..];
    var at: usize = 0;
    var index: usize = 0;
    while (at < body.len) : (index += 1) {
        const block = try nextBlock(body, at, index, d);
        if (index > 0) try g.writeByte('\n');
        try g.print("Program:\n{s}\n\n", .{block.program});
        switch (try listing.lexAll(arena, block.program)) {
            .tokens => |tokens| {
                try g.writeAll("Tokens:\n");
                try listing.writeListing(arena, g, block.program, tokens);
                if (block.kind == .tokens) try upstreamChecks(arena, block.program, tokens, index, d);
            },
            .failure => |f| {
                try g.writeAll("Error:\n");
                try diagnostic.render(arena, g, error_filename, block.program, f.begin, f.end, try std.fmt.allocPrint(arena, "{f}", .{f}));
                try g.writeAll("\n\n");
            },
        }
        at = block.next;
    }
}

const Block = struct {
    program: []const u8,
    kind: enum { tokens, failure },
    /// Where the next block starts in the body (the body's length after the last).
    next: usize,
};

/// The block at `body[at..]`: its program, which section follows it, and where the next block starts (after the blank line that
/// ends a `Tokens:` section, or the two that end an `Error:` section).
fn nextBlock(body: []const u8, at: usize, index: usize, d: *Writer) (Writer.Error || error{Malformed})!Block {
    const rest = body[at..];
    if (!std.mem.startsWith(u8, rest, "Program:\n")) {
        try d.print("  block {d}: expected `Program:` where the text is `{s}`\n", .{ index + 1, firstLine(rest) });
        return error.Malformed;
    }
    const tokens_at = std.mem.indexOf(u8, rest, "\n\nTokens:\n");
    const error_at = std.mem.indexOf(u8, rest, "\n\nError:\n");
    const is_tokens = if (tokens_at) |t| (if (error_at) |e| t < e else true) else false;
    const end = (if (is_tokens) tokens_at else error_at) orelse {
        try d.print("  block {d}: a program with no `Tokens:` or `Error:` section after it\n", .{index + 1});
        return error.Malformed;
    };
    const marker = if (is_tokens) "\n\nTokens:\n".len else "\n\nError:\n".len;
    // A listing ends in one newline and has no blank line; a rendered error is followed by two blank lines.
    const gap = if (is_tokens) "\n\n" else "\n\n\n";
    const next = if (std.mem.indexOfPos(u8, rest, end + marker, if (is_tokens) "\n\nProgram:\n" else "\n\n\nProgram:\n")) |n| at + n + gap.len else body.len;
    return .{ .program = rest["Program:\n".len..end], .kind = if (is_tokens) .tokens else .failure, .next = next };
}

fn firstLine(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfScalar(u8, s, '\n') orelse s.len];
}

/// Upstream's `lex_tokens` check of a program that lexes: the program with every `\n` written `\r\n` lexes to the same tokens.
fn upstreamChecks(arena: Allocator, program: []const u8, tokens: []const lexer.Spanned, index: usize, d: *Writer) (Allocator.Error || Writer.Error)!void {
    const crlf = try std.mem.replaceOwned(u8, arena, program, "\n", "\r\n");
    switch (try listing.lexAll(arena, crlf)) {
        .failure => |f| try d.print("  block {d}: with \\r\\n newlines the program fails to lex: {f}\n", .{ index + 1, f }),
        .tokens => |other| try checkCrlf(tokens, other, index, d),
    }
}

/// `other` (the tokens of the program with `\r\n` newlines) are `tokens`, spans aside; a line in `d` for the first difference.
pub fn checkCrlf(tokens: []const lexer.Spanned, other: []const lexer.Spanned, index: usize, d: *Writer) Writer.Error!void {
    const n = @min(tokens.len, other.len);
    for (tokens[0..n], other[0..n], 0..) |a, b, i| {
        if (!sameToken(a.token, b.token)) {
            return d.print("  block {d}: with \\r\\n newlines token {d} is {f}, not {f}\n", .{ index + 1, i + 1, b.token, a.token });
        }
    }
    if (tokens.len != other.len) try d.print("  block {d}: with \\r\\n newlines the program lexes to {d} tokens, not {d}\n", .{ index + 1, other.len, tokens.len });
}

/// Whether two tokens are the same token with the same value (spans aside).
pub fn sameToken(a: syntax.token.Token, b: syntax.token.Token) bool {
    if (std.meta.activeTag(a) != std.meta.activeTag(b)) return false;
    return switch (a) {
        .comment => |s| std.mem.eql(u8, s, b.comment),
        .identifier => |s| std.mem.eql(u8, s, b.identifier),
        .string => |s| std.mem.eql(u8, s, b.string),
        .bytes => |s| std.mem.eql(u8, s, b.bytes),
        .fstring_text => |s| std.mem.eql(u8, s, b.fstring_text),
        .keyword => |k| k == b.keyword,
        .symbol => |s| s == b.symbol,
        .fstring_start => |q| q == b.fstring_start,
        .float => |f| f == b.float,
        .int => |i| switch (i) {
            .small => |v| b.int == .small and b.int.small == v,
            .big => |v| b.int == .big and std.mem.eql(u8, v, b.int.big),
        },
        .indent, .dedent, .newline, .fstring_expr_start, .fstring_expr_end, .fstring_bang, .fstring_end => true,
    };
}

/// A line diff of the golden file (`-`, its line numbers) against the file the lexer's output makes (`+`): the lines of each that are
/// not in their longest common subsequence.
fn writeDiff(arena: Allocator, d: *Writer, want: []const u8, got: []const u8) (Allocator.Error || Writer.Error)!void {
    const a = try lines(arena, want);
    const b = try lines(arena, got);
    // lcs[i][j]: the longest common subsequence of a[i..] and b[j..].
    const cols = b.len + 1;
    const lcs = try arena.alloc(u32, (a.len + 1) * cols);
    @memset(lcs, 0);
    var i = a.len;
    while (i > 0) {
        i -= 1;
        var j = b.len;
        while (j > 0) {
            j -= 1;
            lcs[i * cols + j] = if (std.mem.eql(u8, a[i], b[j])) lcs[(i + 1) * cols + j + 1] + 1 else @max(lcs[(i + 1) * cols + j], lcs[i * cols + j + 1]);
        }
    }
    try d.writeAll("  the lexer's output differs from the golden file (- golden, + lexer; golden line numbers):\n");
    i = 0;
    var j: usize = 0;
    while (i < a.len or j < b.len) {
        if (i < a.len and j < b.len and std.mem.eql(u8, a[i], b[j])) {
            i += 1;
            j += 1;
        } else if (j == b.len or (i < a.len and lcs[(i + 1) * cols + j] >= lcs[i * cols + j + 1])) {
            try d.print("  -{d: >4} | {s}\n", .{ i + 1, a[i] });
            i += 1;
        } else {
            try d.print("  +{d: >4} | {s}\n", .{ i + 1, b[j] });
            j += 1;
        }
    }
}

fn lines(arena: Allocator, s: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |l| try out.append(arena, l);
    return out.items;
}

pub const usage =
    \\usage: golden --expected FILE [--out FILE] GOLDEN...
    \\
    \\Checks each lexer golden file (starlark-rust's .golden format) against the lexer and prints one line per file,
    \\`<name> PASS` or `<name> FAIL` with a line diff, then `goldens N/M`. FILE lists, one name per line, the golden files
    \\that must pass; a listed file that fails, a passing file that is not listed, or a listed name that is not given is an
    \\error. --out also writes the report to a file. Exit codes: 0 ok, 1 the ratchet does not hold or a file is unreadable,
    \\2 usage.
    \\
;

/// The `golden` command: `argv` without the program name. The report goes to `out`, and its last line to `err` as well.
pub fn run(arena: Allocator, argv: []const []const u8, out: *Writer, err: *Writer) u8 {
    return runOrFail(arena, argv, out, err) catch |e| {
        err.writeAll(switch (e) {
            error.OutOfMemory => "golden: out of memory\n",
            error.WriteFailed => "golden: cannot write the report\n",
        }) catch {};
        return 1;
    };
}

fn runOrFail(arena: Allocator, argv: []const []const u8, out: *Writer, err: *Writer) (Allocator.Error || Writer.Error)!u8 {
    var expected_path: ?[]const u8 = null;
    var out_path: ?[]const u8 = null;
    var files: std.ArrayList([]const u8) = .empty;
    var i: usize = 0;
    while (i < argv.len) : (i += 1) {
        const arg = argv[i];
        if (std.mem.eql(u8, arg, "--expected") or std.mem.eql(u8, arg, "--out")) {
            if (i + 1 == argv.len) {
                try err.print("golden: {s} needs a value\n{s}", .{ arg, usage });
                return 2;
            }
            i += 1;
            if (std.mem.eql(u8, arg, "--expected")) expected_path = argv[i] else out_path = argv[i];
        } else if (std.mem.startsWith(u8, arg, "--")) {
            try err.print("golden: unknown flag {s}\n{s}", .{ arg, usage });
            return 2;
        } else try files.append(arena, arg);
    }
    const listed_path = expected_path orelse {
        try err.print("golden: --expected is required\n{s}", .{usage});
        return 2;
    };
    if (files.items.len == 0) {
        try err.print("golden: no golden file given\n{s}", .{usage});
        return 2;
    }
    const listed_text = try readFile(arena, listed_path, err) orelse return 1;
    var listed: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, listed_text, '\n');
    while (it.next()) |line| {
        const name = std.mem.trim(u8, line, " \t\r");
        if (name.len > 0 and name[0] != '#') try listed.append(arena, name);
    }

    var report: std.ArrayList(u8) = .empty;
    var problems: std.ArrayList(u8) = .empty;
    var passed: usize = 0;
    var names: std.ArrayList([]const u8) = .empty;
    for (files.items) |path| {
        const name = std.fs.path.basename(path);
        try names.append(arena, name);
        const text = try readFile(arena, path, err) orelse return 1;
        const outcome = try check(arena, text);
        const is_listed = contains(listed.items, name);
        if (outcome.pass) {
            passed += 1;
            try report.print(arena, "{s} PASS\n", .{name});
            if (!is_listed) try problems.print(arena, "golden: {s} passes and is not in {s}: add it\n", .{ name, listed_path });
        } else {
            try report.print(arena, "{s} FAIL\n{s}", .{ name, outcome.detail });
            if (is_listed) try problems.print(arena, "golden: {s} is in {s} and fails\n", .{ name, listed_path });
        }
    }
    for (listed.items) |name| {
        if (!contains(names.items, name)) try problems.print(arena, "golden: {s} names {s}, which is not among the golden files given\n", .{ listed_path, name });
    }
    const summary = try std.fmt.allocPrint(arena, "goldens {d}/{d}\n", .{ passed, files.items.len });
    try report.appendSlice(arena, summary);
    try out.writeAll(report.items);
    try err.writeAll(problems.items);
    try err.writeAll(summary);
    if (out_path) |o| {
        std.fs.cwd().writeFile(.{ .sub_path = o, .data = report.items }) catch |e| {
            try err.print("golden: cannot write {s}: {s}\n", .{ o, @errorName(e) });
            return 1;
        };
    }
    return if (problems.items.len == 0) 0 else 1;
}

/// The file's bytes, or null after saying on `err` why it cannot be read; running out of memory is returned.
fn readFile(arena: Allocator, path: []const u8, err: *Writer) Allocator.Error!?[]const u8 {
    return std.fs.cwd().readFileAlloc(arena, path, 1 << 24) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            err.print("golden: cannot read {s}: {s}\n", .{ path, @errorName(e) }) catch {};
            return null;
        },
    };
}

fn contains(list: []const []const u8, name: []const u8) bool {
    for (list) |n| {
        if (std.mem.eql(u8, n, name)) return true;
    }
    return false;
}
