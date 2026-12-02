//! engine/ names no service of the farm and no word of the remote build protocol buck2 speaks, except in engine/store/farm and
//! engine/client/farm (engine/README.md): the farm is one configuration of the engine's client, reached through its store and runner
//! interfaces. A pure function of a file's path and text, so each rule is tested against an inline text as well as against the real tree (the
//! zig_test's `data`: //engine:tree, the files of every engine package, under BUILDRULES_TEST_WORK/engine).
//!
//! What is a hit, on any line of any file (BUCK files, `.bzl`, Markdown and Zig alike), in any case:
//!  - a service name anywhere, inside an identifier too (`JobSchedulerClient`, `tierstore_put`): `service_words`;
//!  - a protocol word as a whole word: a letter or digit on either side ends the match (`reapi` is a hit, `preapi` is not): `protocol_words`.
//!
//! Exempt: a path below engine/store/ or engine/client/ whose next part is `farm` or starts with `farm.` or `farm_` (the directory
//! engine/client/farm/, or the files engine/client/farm.zig and engine/client/farm_test.zig beside it). `farmer` is not exempt.
const std = @import("std");
const t = std.testing;

/// The services of the farm.
pub const service_words = [_][]const u8{ "tierstore", "jobscheduler", "factorum", "hostkeeper" };

/// The protocol's name and the names of its services, messages and calls that a client of it would spell.
pub const protocol_words = [_][]const u8{
    "reapi",
    "remote execution",
    "remote_execution",
    "remote-execution",
    "build.bazel.remote",
    "ExecuteRequest",
    "ExecuteResponse",
    "ActionResult",
    "GetActionResult",
    "UpdateActionResult",
    "ActionCache",
    "ContentAddressableStorage",
    "FindMissingBlobs",
    "BatchUpdateBlobs",
    "BatchReadBlobs",
};

/// One word found: the file (its path from the repository root), the 1-based line and the word as the list spells it.
pub const Hit = struct { path: []const u8, line: usize, word: []const u8, service: bool };

/// Whether `path` may name the farm: see the module comment.
pub fn exempt(path: []const u8) bool {
    var parts = std.mem.splitScalar(u8, path, '/');
    if (!std.mem.eql(u8, parts.next() orelse "", "engine")) return false;
    const owner = parts.next() orelse "";
    if (!std.mem.eql(u8, owner, "store") and !std.mem.eql(u8, owner, "client")) return false;
    const part = parts.next() orelse "";
    return std.mem.eql(u8, part, "farm") or std.mem.startsWith(u8, part, "farm.") or std.mem.startsWith(u8, part, "farm_");
}

fn isWordChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c);
}

/// Whether `line` holds `word` (any case) with no letter or digit just before or just after it.
fn holdsWord(line: []const u8, word: []const u8) bool {
    var from: usize = 0;
    while (std.ascii.indexOfIgnoreCasePos(line, from, word)) |at| : (from = at + 1) {
        const end = at + word.len;
        if ((at == 0 or !isWordChar(line[at - 1])) and (end == line.len or !isWordChar(line[end]))) return true;
    }
    return false;
}

/// Appends to `hits` every word of the two lists on every line of `text`, unless `path` is exempt. A word is named once per line.
pub fn scan(hits: *std.ArrayList(Hit), path: []const u8, text: []const u8) !void {
    if (exempt(path)) return;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        n += 1;
        for (service_words) |w| if (std.ascii.indexOfIgnoreCase(line, w) != null) try hits.append(.{ .path = path, .line = n, .word = w, .service = true });
        for (protocol_words) |w| if (holdsWord(line, w)) try hits.append(.{ .path = path, .line = n, .word = w, .service = false });
    }
}

/// One line per hit: `<path>:<line>: names `<word>` (...)`, joined by newlines; empty when there is none.
pub fn report(a: std.mem.Allocator, hits: []const Hit) ![]const u8 {
    var out = std.ArrayList(u8).init(a);
    for (hits, 0..) |h, i| {
        if (i != 0) try out.append('\n');
        const what = if (h.service) "a service of the farm" else "a word of the remote build protocol";
        try out.writer().print("{s}:{d}: names `{s}` ({s}); only engine/store/farm and engine/client/farm may (engine/README.md)", .{ h.path, h.line, h.word, what });
    }
    return out.items;
}

// ---- tests ------------------------------------------------------------------------------------------------------------------------------

fn reportOf(a: std.mem.Allocator, path: []const u8, text: []const u8) ![]const u8 {
    var hits = std.ArrayList(Hit).init(a);
    try scan(&hits, path, text);
    return report(a, hits.items);
}

test "a service name in a file of engine/tree is named with its file and line" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings(
        "engine/tree/tree.zig:2: names `jobscheduler` (a service of the farm); only engine/store/farm and engine/client/farm may (engine/README.md)",
        try reportOf(a, "engine/tree/tree.zig", "const std = @import(\"std\");\n// the jobscheduler runs this\n"),
    );
}

test "a service name inside an identifier and in any case is a hit, in a BUCK file and a README too" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings(
        "engine/key/BUCK:1: names `tierstore` (a service of the farm); only engine/store/farm and engine/client/farm may (engine/README.md)",
        try reportOf(a, "engine/key/BUCK", "deps = [\"//x:TierStoreClient\"]"),
    );
    try t.expectEqualStrings(
        "engine/README.md:3: names `factorum` (a service of the farm); only engine/store/farm and engine/client/farm may (engine/README.md)\n" ++
            "engine/README.md:3: names `hostkeeper` (a service of the farm); only engine/store/farm and engine/client/farm may (engine/README.md)",
        try reportOf(a, "engine/README.md", "# engine\n\nuse_factorum and HOSTKEEPER_URL\n"),
    );
}

test "a protocol word is a hit as a whole word, in any case, and not inside a longer word" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings(
        "engine/job/job.zig:1: names `reapi` (a word of the remote build protocol); only engine/store/farm and engine/client/farm may (engine/README.md)\n" ++
            "engine/job/job.zig:2: names `ActionResult` (a word of the remote build protocol); only engine/store/farm and engine/client/farm may (engine/README.md)\n" ++
            "engine/job/job.zig:3: names `remote execution` (a word of the remote build protocol); only engine/store/farm and engine/client/farm may (engine/README.md)",
        try reportOf(a, "engine/job/job.zig", "const x = REAPI;\nfn f(r: actionresult) void {}\n// the Remote Execution API\n"),
    );
    try t.expectEqualStrings("", try reportOf(a, "engine/job/job.zig", "preapi reapis ActionResults MyActionCache2 remote executions\n"));
    // The word ends the line, and it starts it.
    try t.expectEqualStrings(
        "engine/job/job.zig:1: names `ActionCache` (a word of the remote build protocol); only engine/store/farm and engine/client/farm may (engine/README.md)",
        try reportOf(a, "engine/job/job.zig", "ActionCache"),
    );
}

test "a word is named once per line, and on every line it is on" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings(
        "engine/fetch/fetch.zig:1: names `tierstore` (a service of the farm); only engine/store/farm and engine/client/farm may (engine/README.md)\n" ++
            "engine/fetch/fetch.zig:2: names `tierstore` (a service of the farm); only engine/store/farm and engine/client/farm may (engine/README.md)",
        try reportOf(a, "engine/fetch/fetch.zig", "tierstore tierstore\ntierstore\n"),
    );
}

test "the two farm directories, and the farm files beside them, may name the farm" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const text = "jobscheduler tierstore reapi ActionResult\n";
    for ([_][]const u8{ "engine/store/farm/farm.zig", "engine/client/farm/runner.zig", "engine/client/farm.zig", "engine/client/farm_test.zig", "engine/store/farm" }) |path| {
        try t.expectEqualStrings("", try reportOf(a, path, text));
    }
}

test "a path that only resembles a farm directory is not exempt" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    for ([_][]const u8{ "engine/store/farmer/x.zig", "engine/tree/farm/x.zig", "engine/client/farmyard.zig", "engine/farm/x.zig", "engine/store", "engine", "src/store/farm/x.zig", "" }) |path| {
        try t.expect(!exempt(path));
    }
    try t.expectEqualStrings(
        "engine/store/farmer/x.zig:1: names `hostkeeper` (a service of the farm); only engine/store/farm and engine/client/farm may (engine/README.md)",
        try reportOf(a, "engine/store/farmer/x.zig", "hostkeeper"),
    );
}

test "the real tree names the farm nowhere outside the two farm directories" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const root = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"), "engine" });
    var dir = try std.fs.cwd().openDir(root, .{ .iterate = true });
    defer dir.close();
    var walker = try dir.walk(a);
    defer walker.deinit();
    var hits = std.ArrayList(Hit).init(a);
    var read = std.ArrayList([]const u8).init(a);
    while (try walker.next()) |e| {
        if (e.kind == .directory) continue;
        const path = try std.fs.path.join(a, &.{ "engine", e.path });
        try scan(&hits, path, try dir.readFileAlloc(a, e.path, 16 << 20));
        try read.append(path);
    }
    try t.expectEqualStrings("", try report(a, hits.items));
    // The tree is the whole of engine/: its own files and every module's.
    for ([_][]const u8{ "engine/README.md", "engine/BUCK", "engine/toml/toml.zig", "engine/client/BUCK" }) |want| {
        const found = for (read.items) |p| {
            if (std.mem.eql(u8, p, want)) break true;
        } else false;
        try t.expect(found);
    }
}
