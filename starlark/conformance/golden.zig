//! The golden test driver: checks the lexer and the parser against starlark-rust's golden files, byte for byte. Four kinds, told apart by
//! the directory a golden is in (`kindOf`):
//!
//! - `syntax/`: the lexer goldens (starlark_syntax/src/lexer_tests), below; a golden in any directory not named here is one too.
//! - `grammar/`: the parser's error goldens (starlark_syntax/src/syntax/grammar_tests): `Program:` and `Error:` blocks, as the lexer's
//!   error blocks, each program parsed in the dialect of its upstream test (`grammarDialect`) and its error rendered for a file named
//!   as the golden.
//! - `def/`: the parameter goldens (def_tests): one `Program:` and `Error: <error>` on the same line, the file named `test.star`.
//! - `fstring/`: the f-string error goldens (starlark/src/tests/fstring/golden): the rendered error alone, the file named `assert.bzl`;
//!   the program and its dialect are in upstream's test source, and so in `fstring_cases` here. A program that parses is resolved
//!   against the evaluator's universe: `undeclared_variable` is the resolver's error, a name not found.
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
const eval = @import("starlark_eval");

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

pub const Kind = enum { lexer, grammar, def, fstring };

/// The kind of the golden at `path`, by the name of its directory.
pub fn kindOf(path: []const u8) Kind {
    const dir = std.fs.path.basename(std.fs.path.dirname(path) orelse "");
    inline for (.{ Kind.grammar, Kind.def, Kind.fstring }) |k| {
        if (std.mem.eql(u8, dir, @tagName(k))) return k;
    }
    return .lexer;
}

/// The name of a golden's upstream test: its file name without `.golden` or `.err.golden.md`.
pub fn nameOf(path: []const u8) []const u8 {
    const base = std.fs.path.basename(path);
    inline for (.{ ".err.golden.md", ".golden" }) |ext| {
        if (std.mem.endsWith(u8, base, ext)) return base[0 .. base.len - ext.len];
    }
    return base;
}

const Dialect = syntax.dialect.Dialect;

/// starlark-rust's `Dialect::AllOptionsInternal`, the dialect of its grammar, def and f-string tests.
pub const all_options = Dialect.all_options;

/// The dialect of a grammar golden's test (starlark_syntax/src/syntax/grammar_tests.rs): `all_options`, but for the four tests of a
/// dialect gate, which turn one option off.
pub fn grammarDialect(name: []const u8) Dialect {
    var d = all_options;
    if (std.mem.eql(u8, name, "ellipsis")) d.enable_types = .disable; // test_ellipsis
    if (std.mem.eql(u8, name, "lambda")) d.enable_lambda = false; // test_lambda
    if (std.mem.eql(u8, name, "top_level_def")) d.enable_def = false; // test_top_level_def
    if (std.mem.eql(u8, name, "top_level_statements")) d.enable_top_level_stmt = false; // test_top_level_statements
    return d;
}

/// The dialect of a def golden's test (starlark_syntax/src/syntax/def.rs `mod tests`): `all_options`, but `Dialect::Standard` for the
/// four `*_in_standard_dialect_*` tests.
pub fn defDialect(name: []const u8) Dialect {
    return if (std.mem.indexOf(u8, name, "_in_standard_dialect_") != null) Dialect.standard else all_options;
}

/// An f-string golden's program and dialect, from starlark/src/tests/fstring.rs `mod fail` (`fstring_golden_test` uses `all_options`,
/// `not_enabled` `Dialect::Standard`). `undeclared_variable` is the resolver's error, not the parser's
/// (`writeParsed`).
pub const FStringCase = struct { name: []const u8, program: []const u8, dialect: Dialect = all_options };

pub const fstring_cases = [_]FStringCase{
    .{ .name = "escape", .program = "f'foo \\n {bar baz}'" },
    .{ .name = "invalid_conversion_missing", .program = "f'{x!}'" },
    .{ .name = "invalid_conversion_non_identifier", .program = "f'{x!1}'" },
    .{ .name = "invalid_expression", .program = "f'foo {bar baz}'" },
    .{ .name = "invalid_expression_multiline", .program = "f''''foo \n {bar baz}'''" },
    .{ .name = "invalid_expression_raw", .program = "fr'foo {bar baz}'" },
    .{ .name = "invalid_expression_triple_quotes", .program = "f'''foo {bar baz}'''" },
    .{ .name = "invalid_format", .program = "f'foo {bar'" },
    .{ .name = "not_enabled", .program = "f'{foo}'", .dialect = Dialect.standard },
    .{ .name = "undeclared_variable", .program = "f'foo {bar}'" },
};

fn fstringCase(name: []const u8) ?FStringCase {
    for (fstring_cases) |c| {
        if (std.mem.eql(u8, c.name, name)) return c;
    }
    return null;
}

pub const Outcome = struct {
    pass: bool,
    /// Why it failed: the line diff and any failed check, one per line; empty when it passed.
    detail: []const u8,
};

/// Checks one lexer golden's text. Everything allocated lives in `arena`.
pub fn check(arena: Allocator, text: []const u8) Allocator.Error!Outcome {
    return checkKind(arena, .lexer, "", text);
}

/// Checks the text of a golden of `kind` whose upstream test is `name` (`nameOf`). Everything allocated lives in `arena`.
pub fn checkKind(arena: Allocator, kind: Kind, name: []const u8, text: []const u8) Allocator.Error!Outcome {
    var detail: Writer.Allocating = .init(arena);
    const d = &detail.writer;
    var got: Writer.Allocating = .init(arena);
    const g = &got.writer;
    checkInto(arena, kind, name, text, g, d) catch |e| switch (e) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
        error.Malformed => return .{ .pass = false, .detail = detail.written() },
    };
    const want = listing.trimEnd(got.written());
    const rebuilt = try std.mem.concat(arena, u8, &.{ want, "\n" });
    if (!std.mem.eql(u8, rebuilt, text)) writeDiff(arena, d, text, rebuilt) catch return error.OutOfMemory;
    return .{ .pass = detail.written().len == 0, .detail = detail.written() };
}

const CheckError = Allocator.Error || Writer.Error || error{Malformed};

/// Writes to `g` the file the lexer's or the parser's output makes of `text`'s programs; a check that fails is a line in `d`.
fn checkInto(arena: Allocator, kind: Kind, name: []const u8, text: []const u8, g: *Writer, d: *Writer) CheckError!void {
    if (!std.mem.startsWith(u8, text, header)) {
        try d.writeAll("  the file does not start with the generated-file header of upstream's golden tests\n");
        return error.Malformed;
    }
    try g.writeAll(header);
    const body = text[header.len..];
    switch (kind) {
        .lexer, .grammar => {},
        .def => {
            // def.rs `fails_dialect`: `Program:\n{program}\n\nError: {e}\n`.
            const program = defProgram(body) orelse {
                try d.writeAll("  expected `Program:`, the program, and `Error: ` on the line of the error\n");
                return error.Malformed;
            };
            try g.print("Program:\n{s}\n\nError: ", .{program});
            return writeParsed(arena, g, program, defDialect(name), "test.star");
        },
        .fstring => {
            const case = fstringCase(name) orelse {
                try d.print("  {s}: no program for this golden in fstring_cases\n", .{name});
                return error.Malformed;
            };
            return writeParsed(arena, g, case.program, case.dialect, "assert.bzl");
        },
    }
    var at: usize = 0;
    var index: usize = 0;
    while (at < body.len) : (index += 1) {
        const block = try nextBlock(body, at, index, d);
        if (index > 0) try g.writeByte('\n');
        try g.print("Program:\n{s}\n\n", .{block.program});
        at = block.next;
        if (kind == .grammar) {
            // grammar_tests.rs `parse_fails_with_dialect`: `Error:\n{err}\n` per program, the file named as the test.
            try g.writeAll("Error:\n");
            try writeParsed(arena, g, block.program, grammarDialect(name), name);
            try g.writeAll("\n\n");
            continue;
        }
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
    }
}

/// The parser's error for `program`, or the resolver's when it parses (its names resolved against the evaluator's universe, as upstream's
/// `Assert` resolves them against its globals), rendered as upstream renders it for a file named `filename`; a line saying so when it has
/// neither.
fn writeParsed(arena: Allocator, g: *Writer, program: []const u8, dialect: Dialect, filename: []const u8) CheckError!void {
    const f = switch (try syntax.parser.parse(arena, program, dialect)) {
        .failure => |f| f,
        .module => |tree| switch (try eval.resolve.resolve(arena, &tree, eval.builtins.universe)) {
            .failure => |f| f,
            .resolved => return g.writeAll("(the program parses, with no error)"),
        },
    };
    try diagnostic.render(arena, g, filename, program, f.begin, f.end, f.message);
}

/// The program of a def golden's body: after `Program:\n`, up to the blank line before `Error: `.
fn defProgram(body: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, body, "Program:\n")) return null;
    const end = std.mem.indexOfPos(u8, body, "Program:\n".len, "\n\nError: ") orelse return null;
    return body["Program:\n".len..end];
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
    \\Checks each golden file (starlark-rust's .golden format) against the lexer, or the parser for a golden in a directory
    \\grammar/, def/ or fstring/, and prints one line per file,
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
        const outcome = try checkKind(arena, kindOf(path), nameOf(path), text);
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
