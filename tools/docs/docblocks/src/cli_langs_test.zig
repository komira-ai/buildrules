// SPDX-License-Identifier: Apache-2.0
//! cli.zig: the flags of the language runners that bind more than an interpreter (--rustc, --zig, --node with --tsc), the rows they
//! give the runner table and the links they make, their refusals, language_without_runner_or_reason_fails over the whole language
//! table, and every allocation failing. cli_test.zig holds the rest of the verb `run`.

const std = @import("std");
const cli = @import("cli.zig");
const langs = @import("langs.zig");
const runner = @import("run.zig");
const sandbox = @import("sandbox.zig");
const t = std.testing;

/// What `run` is given of the machine: a working directory's path, and a spawn that starts nothing. It keeps the argv of every spawn,
/// and answers each with `result`.
const Host = struct {
    cwd: []const u8 = "/nowhere",
    result: sandbox.Result = .{ .class = .ran, .exit = 0 },
    spawned: std.ArrayList([]const []const u8) = .empty,
    alloc: std.mem.Allocator,

    fn spawnOf(ctx: ?*anyopaque, alloc: std.mem.Allocator, spec: sandbox.Spec) std.mem.Allocator.Error!sandbox.Result {
        const h: *Host = @ptrCast(@alignCast(ctx.?));
        try h.spawned.append(h.alloc, try alloc.dupe([]const u8, spec.argv));
        return h.result;
    }

    fn of(h: *Host) cli.Host {
        return .{ .cwd = h.cwd, .spawner = .{ .ctx = h, .spawn = spawnOf } };
    }
};

const docs =
    \\schema = 1
    \\name = "demo"
    \\summary = "A demo."
    \\license = "MIT"
    \\lang = "en"
    \\home = "docs/rust.md"
    \\
    \\[pages]
    \\roots = ["docs"]
    \\
    \\[code]
    \\timeout_secs = 5
    \\
;

/// The tree of these tests: docs.toml (no section, no [code.skip]) and one page for each language of the table, `docs/<lang>.md`, whose
/// block at line 3 holds `x`.
fn tree(tmp: *std.testing.TmpDir) !void {
    try tmp.dir.makePath("docs");
    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = docs });
    for (langs.table) |l| {
        var name: [64]u8 = undefined;
        var page: [64]u8 = undefined;
        try tmp.dir.writeFile(.{ .sub_path = try std.fmt.bufPrint(&name, "docs/{s}.md", .{l.name}), .data = try std.fmt.bufPrint(&page, "# P\n\n```{s}\nx\n```\n", .{l.name}) });
    }
}

/// `docblocks run --docs docs.toml --page docs/<lang>.md --work <work> --report r.json <flags>` in `tmp`.
fn runLang(a: std.mem.Allocator, tmp: *std.testing.TmpDir, host: *Host, lang: []const u8, work: []const u8, flags: []const []const u8) !cli.Outcome {
    host.cwd = try tmp.dir.realpathAlloc(a, ".");
    const page = try std.fmt.allocPrint(a, "docs/{s}.md", .{lang});
    const head: []const []const u8 = &.{ "docblocks", "run", "--docs", "docs.toml", "--page", page, "--work", work, "--report", "r.json" };
    return cli.run(a, tmp.dir, try std.mem.concat(a, []const u8, &.{ head, flags }), host.of());
}

fn expectArgv(a: std.mem.Allocator, cwd: []const u8, want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        // A word that starts with `/` here is under the working directory of the run.
        const full = if (w[0] == '/') try std.mem.concat(a, u8, &.{ cwd, w }) else w;
        try t.expectEqualStrings(full, g);
    }
}

test "run: --rustc, --zig, and --node with --tsc bind their languages: each program is linked in lang/ and runs as langs.zig says" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(&tmp);
    var host: Host = .{ .alloc = a };
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    // Rust: built, then the program it wrote runs.
    const rust = try runLang(a, &tmp, &host, "rust", "w1", &.{ "--rustc", "tools/rustc" });
    try t.expectEqual(@as(u8, 0), rust.code);
    try t.expectEqual(@as(usize, 2), host.spawned.items.len);
    try expectArgv(a, host.cwd, &.{ "/w1/lang/rustc", "--edition", "2024", "--crate-name", "docblocks_block", "-o", "docblocks-run.out", "/w1/text/b3.rs" }, host.spawned.items[0]);
    try expectArgv(a, host.cwd, &.{"/w1/dirs/b3/docblocks-run.out"}, host.spawned.items[1]);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "tools/rustc" }), try tmp.dir.readLink("w1/lang/rustc", &buf));
    // Zig: a block with no main runs as tests; the program is given as an absolute path.
    host.spawned = .empty;
    const zig = try runLang(a, &tmp, &host, "zig", "w2", &.{"--zig=/abs/zig"});
    try t.expectEqual(@as(u8, 0), zig.code);
    try t.expectEqual(@as(usize, 1), host.spawned.items.len);
    try expectArgv(a, host.cwd, &.{ "/w2/lang/zig", "test", "/w2/text/b3.zig" }, host.spawned.items[0]);
    try t.expectEqualStrings("/abs/zig", try tmp.dir.readLink("w2/lang/zig", &buf));
    // TypeScript: node and tsc both linked; tsc checks the block, and node runs it. Rust's flag beside it binds rust too.
    host.spawned = .empty;
    const ts = try runLang(a, &tmp, &host, "typescript", "w3", &.{ "--tsc", "ts/lib/tsc.js", "--rustc", "r", "--node", "/abs/node" });
    try t.expectEqual(@as(u8, 0), ts.code);
    try t.expectEqual(@as(usize, 2), host.spawned.items.len);
    const tsc = [_][]const u8{ "/w3/lang/node", "/w3/lang/tsc", "--noEmit", "--strict", "--target", "es2022", "--erasableSyntaxOnly", "/w3/text/b3.ts" };
    try expectArgv(a, host.cwd, &tsc, host.spawned.items[0]);
    try expectArgv(a, host.cwd, &.{ "/w3/lang/node", "--disable-warning=ExperimentalWarning", "/w3/text/b3.ts" }, host.spawned.items[1]);
    try t.expectEqualStrings("/abs/node", try tmp.dir.readLink("w3/lang/node", &buf));
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "ts/lib/tsc.js" }), try tmp.dir.readLink("w3/lang/tsc", &buf));
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "r" }), try tmp.dir.readLink("w3/lang/rustc", &buf));
    // A build that fails is the row: exit 1 and the line of the block, and the program never runs.
    host.spawned = .empty;
    host.result = .{ .class = .ran, .exit = 1, .stderr = "error: expected expression\n" };
    const bad = try runLang(a, &tmp, &host, "rust", "w4", &.{ "--rustc", "tools/rustc" });
    try t.expectEqual(@as(u8, 1), bad.code);
    try t.expectEqual(@as(usize, 1), host.spawned.items.len);
    try t.expect(std.mem.startsWith(u8, bad.stdout, "docs/rust.md:3: build: exit 1, expected 0\n"));
}

/// docs.toml of `docs`, with a runner it binds for zig and a skip for rust and typescript.
const docs_bound = docs ++
    \\runner = { zig = "demo-zig" }
    \\skip = { rust = "No Rust toolchain on the docs runner.", typescript = "No node on the docs runner." }
    \\
    \\[[binding]]
    \\name = "demo-zig"
    \\kind = "command"
    \\
;

test "the flags of rust, zig and typescript give rows under docs.toml's: a skip and a bound runner replace them, as bound.table orders" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(&tmp);
    try tmp.dir.writeFile(.{ .sub_path = "docs.toml", .data = docs_bound });
    var host: Host = .{ .alloc = a };
    // A skipped language does not run, though its flags are given: the row is skipped with the reason of docs.toml.
    const flags: []const []const u8 = &.{ "--rustc", "/abs/rustc", "--node", "/abs/node", "--tsc", "/abs/tsc", "--zig", "/abs/zig", "--bind", "demo-zig=/abs/demo-zig" };
    const rust = try runLang(a, &tmp, &host, "rust", "w1", flags);
    try t.expectEqual(@as(u8, 0), rust.code);
    try t.expect(std.mem.indexOf(u8, try tmp.dir.readFileAlloc(a, "r.json", 1 << 16), "\"skipped\"") != null);
    try t.expect(std.mem.indexOf(u8, try tmp.dir.readFileAlloc(a, "r.json", 1 << 16), "No Rust toolchain on the docs runner.") != null);
    const ts = try runLang(a, &tmp, &host, "typescript", "w2", flags);
    try t.expectEqual(@as(u8, 0), ts.code);
    try t.expect(std.mem.indexOf(u8, try tmp.dir.readFileAlloc(a, "r.json", 1 << 16), "\"reason\":\"No node on the docs runner.\"") != null);
    try t.expectEqual(@as(usize, 0), host.spawned.items.len);
    // A language docs.toml binds a runner to runs on that runner, as RUNNER FILE DIR, not on --zig.
    const zig = try runLang(a, &tmp, &host, "zig", "w3", flags);
    try t.expectEqual(@as(u8, 0), zig.code);
    try t.expectEqual(@as(usize, 1), host.spawned.items.len);
    const got = host.spawned.items[0];
    try t.expectEqual(@as(usize, 3), got.len);
    try t.expectEqualStrings("/abs/demo-zig", got[0]);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "w3/text/3.zig" }), got[1]);
    try t.expectEqualStrings(try std.fs.path.join(a, &.{ host.cwd, "w3/dirs/b3" }), got[2]);
}

/// `docblocks run` with the required flags and `more`, refused with exit 2 and `why` first, the usage after it (cli_test.zig holds
/// the usage's bytes), and no report written.
fn refused(more: []const []const u8, why: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const head: []const []const u8 = &.{ "docblocks", "run", "--docs", "d.toml", "--page", "p.md", "--work", "w", "--report", "r.json" };
    var host: Host = .{ .alloc = a };
    const got = try cli.run(a, tmp.dir, try std.mem.concat(a, []const u8, &.{ head, more }), host.of());
    try t.expectEqual(@as(u8, 2), got.code);
    try t.expect(std.mem.startsWith(u8, got.stdout, try std.mem.concat(a, u8, &.{ "docblocks: ", why, "\nusage: docblocks manifest " })));
    try t.expectError(error.FileNotFound, tmp.dir.access("r.json", .{}));
}

test "run: the flags of rust, zig and typescript, and their refusals" {
    const together = "`typescript` is bound by --node and --tsc together: give each of them or none";
    try refused(&.{ "--node", "/n" }, together);
    try refused(&.{ "--tsc", "t.js", "--zig", "z" }, together);
    try refused(&.{ "--rustc", "a", "--rustc", "b" }, "--rustc given twice");
    try refused(&.{"--zig="}, "--zig takes one value, not empty");
    try refused(&.{ "--tsc", "a", "b" }, "--tsc takes one value, not empty");
    try refused(&.{ "--node", "n", "--tsc", "t", "--runner", "typescript=x" }, "--runner typescript and --node both bind `typescript`");
    try refused(&.{ "--runner", "zig=x", "rust=y", "--zig", "z" }, "--runner zig and --zig both bind `zig`");
    try refused(&.{ "--runner", "rust=x", "--rustc", "r" }, "--runner rust and --rustc both bind `rust`");
}

test "language_without_runner_or_reason_fails: a block of each language of the table, with no runner and no skip reason, is fence-unknown-lang" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(&tmp);
    for (langs.table, 0..) |l, k| {
        // Every flag of every other language is given, so the table is not empty: only this language's runner is missing.
        var flags: std.ArrayList([]const u8) = .empty;
        for (langs.flags) |f| {
            if (f.lang != k) try flags.appendSlice(a, &.{ f.bind.flag, "/p" });
        }
        var host: Host = .{ .alloc = a };
        const got = try runLang(a, &tmp, &host, l.name, try std.fmt.allocPrint(a, "w-{s}", .{l.name}), flags.items);
        try t.expectEqual(@as(u8, 1), got.code);
        try t.expect(std.mem.startsWith(u8, got.stdout, try std.fmt.allocPrint(a, "docs/{s}.md:3:fence-unknown-lang: `{s}` is not a language of the runner table", .{ l.name, l.name })));
        // Nothing ran, and the report says so: one refusal, no row.
        try t.expectEqual(@as(usize, 0), host.spawned.items.len);
        const report = try tmp.dir.readFileAlloc(a, "r.json", 1 << 16);
        try t.expect(std.mem.indexOf(u8, report, "\"rows\":[]") != null);
        try t.expect(std.mem.indexOf(u8, report, "\"code\":\"fence-unknown-lang\"") != null);
    }
}

/// Runs `args` (WORK a fresh work directory each try) with the n-th allocation failing, n = 0, 1, 2, ...: each failure is OutOfMemory,
/// and the run that does not fail exits `code`.
fn sweep(args: []const []const u8, page: []const u8, code: u8) !void {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tree(&tmp);
    try tmp.dir.writeFile(.{ .sub_path = "docs/all.md", .data = page });
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        const a = arena.allocator();
        const head: []const []const u8 = &.{ "docblocks", "run", "--docs", "docs.toml", "--page", "docs/all.md", "--work", try std.fmt.allocPrint(a, "w{d}", .{n}), "--report", "r.json" };
        var host: Host = .{ .alloc = a, .cwd = try tmp.dir.realpathAlloc(a, ".") };
        var failing = t.FailingAllocator.init(a, .{ .fail_index = n });
        if (cli.run(failing.allocator(), tmp.dir, try std.mem.concat(a, []const u8, &.{ head, args }), host.of())) |got| {
            try t.expectEqual(code, got.code);
            return;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

test "run: every allocation that fails is OutOfMemory: rust, zig and typescript bound, a block of each" {
    try sweep(&.{ "--rustc", "r", "--zig", "z", "--node", "n", "--tsc", "t" }, "# P\n\n```rust\nx\n```\n\n```zig\nx\n```\n\n```typescript\nx\n```\n", 0);
}

test "run: every allocation that fails is OutOfMemory: typescript bound in part" {
    try sweep(&.{ "--node", "n" }, "# P\n", 2);
}
