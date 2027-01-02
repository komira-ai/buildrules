//! engine/ names no service of the farm and no word of the remote build protocol buck2 speaks, except in engine/store/farm and
//! engine/client/farm (engine/README.md): the farm is one configuration of the engine's client, reached through its store and runner
//! interfaces. A pure function of a file's path and text, so each rule is tested against an inline text as well as against the real tree (the
//! zig_test's `data`: //engine:tree, the files of every engine package, under BUILDRULES_TEST_WORK/engine).
//!
//! What is a hit, on any line of any file (BUCK files, `.bzl`, Markdown and Zig alike), in any case:
//!  - a service name anywhere, inside an identifier too (`JobSchedulerClient`, `tierstore_put`): `service_words`;
//!  - a protocol word as a whole word: a letter or digit on either side ends the match (`reapi` is a hit, `preapi` is not): `protocol_words`;
//!    except, in a file below engine/actions/, inside one of `buck2_names`, Buck2's own Starlark names that hold a protocol word, met
//!    as a whole name: the engine takes them as Buck2 does (`ctx.actions.run` records them) and speaks no protocol with them.
//!
//! Exempt: a path below engine/store/ or engine/client/ whose next part is `farm` or starts with `farm.` or `farm_` (the directory
//! engine/client/farm/, or the files engine/client/farm.zig and engine/client/farm_test.zig beside it). `farmer` is not exempt. Exempt
//! too: the files below engine/testdata/buck2/, Buck2's own files copied byte for byte (engine/testdata/README.md), which speak Buck2's
//! words and are never edited (`vendored`).
//!
//! It holds a second rule, of the same shape: the engine reads files only through engine/tree (engine/README.md). A Zig file of engine/
//! that is not a test (its name does not end in `_test.zig`) and is not one of `disk_files` (engine/tree/dir_tree.zig, the tree that is a
//! directory; engine/sandbox/os.zig, the sandbox's one kernel seam; engine/sandbox/fixture/escape.zig, the program the sandbox tests run
//! inside the sandbox; engine/audit_actions/program.zig and main/audit_actions_main.zig, the program `audit-actions`, which opens the
//! directories and files its arguments name and hands them to its module as trees) may not name the parts of the standard library that reach the operating system's files: a member `fs`, `posix`
//! or `os` after a `.`, of `std` or of any name for it (`std.fs`, `s.posix` with `const s = @import("std")`, `@import("std").os`), or
//! `std.c`, each ending at a character that cannot continue a name: `disk_members`, `disk_words`. A test reads its data from disk, so
//! tests are exempt. The rule reads text, a line at a time: `std.c` is found only as that text (not `s.c` for an alias `s`), and a name
//! split over two lines is not found.
//!
//! And a third: a case of a module's tests is in a file whose cases `:unit` runs (engine/defs.bzl). A Zig file of engine/ that is not a test, or
//! that is a kit (its name ends in `kit_test.zig`: what the test files of a module share), may hold no `test` block, since no action runs one
//! there: a line that starts, after its spaces, with the word `test` and then a space, a `{` or a `"`.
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

/// The names of Buck2's Starlark API that hold a protocol word: the parameters of `ctx.actions.run` the engine takes and records
/// (engine/actions/run.zig, engine/actions/docs/run-arguments.md). Each is exempt only below engine/actions/, as a whole name, spelled
/// as Buck2 spells it.
pub const buck2_names = [_][]const u8{ "remote_execution_dependencies", "remote_execution_dynamic_image" };

/// The members of the standard library that reach the operating system's files, named after a `.`.
pub const disk_members = [_][]const u8{ "fs", "posix", "os" };

/// The names of the standard library that reach the operating system's files, as whole names.
pub const disk_words = [_][]const u8{"std.c"};

/// The exact files that may name the standard library's parts that reach the operating system: engine/tree/dir_tree.zig (the tree that is
/// a directory); engine/sandbox/os.zig, the sandbox's one kernel seam (raw system calls via std.os.linux; every other sandbox file goes
/// through its `Os`, reads no file with std.fs, and is still ruled); engine/sandbox/fixture/escape.zig, the program the sandbox tests run
/// inside the sandbox to probe the kernel (std.os.linux, environ, argv). Exact paths, not a directory: a new file there is a hit.
pub const disk_files = [_][]const u8{
    "engine/audit_actions/main/audit_actions_main.zig",
    "engine/audit_actions/program.zig",
    "engine/sandbox/fixture/escape.zig",
    "engine/sandbox/os.zig",
    "engine/tree/dir_tree.zig",
};

/// What a hit is: a service of the farm, a word of the protocol, a call that reaches the disk around engine/tree, or a case no action runs.
pub const Kind = enum { service, protocol, disk, case };

/// One word found: the file (its path from the repository root), the 1-based line and the word as the list spells it.
pub const Hit = struct { path: []const u8, line: usize, word: []const u8, kind: Kind };

/// Whether `path` may name the farm: see the module comment.
pub fn exempt(path: []const u8) bool {
    var parts = std.mem.splitScalar(u8, path, '/');
    if (!std.mem.eql(u8, parts.next() orelse "", "engine")) return false;
    const owner = parts.next() orelse "";
    if (!std.mem.eql(u8, owner, "store") and !std.mem.eql(u8, owner, "client")) return false;
    const part = parts.next() orelse "";
    return std.mem.eql(u8, part, "farm") or std.mem.startsWith(u8, part, "farm.") or std.mem.startsWith(u8, part, "farm_");
}

/// Whether `path` is one of Buck2's own files, copied byte for byte below engine/testdata/buck2/: see the module comment.
pub fn vendored(path: []const u8) bool {
    return std.mem.startsWith(u8, path, "engine/testdata/buck2/");
}

fn isWordChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c);
}

/// Whether `line` holds `word` (any case) with no letter or digit just before or just after it, other than, when `buck2` (the file is
/// below engine/actions/), at the start of one of `buck2_names` met as a whole name.
fn holdsWord(line: []const u8, word: []const u8, buck2: bool) bool {
    var from: usize = 0;
    while (std.ascii.indexOfIgnoreCasePos(line, from, word)) |at| : (from = at + 1) {
        const end = at + word.len;
        if ((at == 0 or !isWordChar(line[at - 1])) and (end == line.len or !isWordChar(line[end])) and !(buck2 and buck2NameAt(line, at))) return true;
    }
    return false;
}

/// Whether one of `buck2_names` starts at `at` in `line` as a whole name: no character of a name just before or just after it.
fn buck2NameAt(line: []const u8, at: usize) bool {
    if (at != 0 and isNameChar(line[at - 1])) return false;
    for (buck2_names) |n| {
        const end = at + n.len;
        if (std.mem.startsWith(u8, line[at..], n) and (end == line.len or !isNameChar(line[end]))) return true;
    }
    return false;
}

/// Whether the disk rule reads `path`: a Zig file of engine/ that is neither a test nor one of `disk_files` (the exact path).
pub fn diskRuled(path: []const u8) bool {
    const zig = std.mem.startsWith(u8, path, "engine/") and std.mem.endsWith(u8, path, ".zig") and !std.mem.endsWith(u8, path, "_test.zig");
    if (!zig) return false;
    for (disk_files) |f| if (std.mem.eql(u8, path, f)) return false;
    return true;
}

/// Whether the case rule reads `path`: a Zig file of engine/ whose cases `:unit` does not run, so one that is not a test, or is a kit.
pub fn caseRuled(path: []const u8) bool {
    if (!std.mem.startsWith(u8, path, "engine/") or !std.mem.endsWith(u8, path, ".zig")) return false;
    return !std.mem.endsWith(u8, path, "_test.zig") or std.mem.endsWith(u8, path, "kit_test.zig");
}

/// Whether `line` starts a `test` block.
fn startsCase(line: []const u8) bool {
    const text = std.mem.trimLeft(u8, line, " \t");
    return std.mem.startsWith(u8, text, "test") and text.len > 4 and (text[4] == ' ' or text[4] == '{' or text[4] == '"');
}

/// A character that may continue a Zig name.
fn isNameChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_';
}

/// Whether `line` holds `.member` with no character of a name just after it.
fn holdsMember(line: []const u8, member: []const u8) bool {
    var from: usize = 0;
    while (std.mem.indexOfScalarPos(u8, line, from, '.')) |dot| : (from = dot + 1) {
        const end = dot + 1 + member.len;
        if (end <= line.len and std.mem.eql(u8, line[dot + 1 .. end], member) and (end == line.len or !isNameChar(line[end]))) return true;
    }
    return false;
}

/// Whether `line` holds `name` with no character of a name just before or just after it.
fn holdsName(line: []const u8, name: []const u8) bool {
    var from: usize = 0;
    while (std.mem.indexOfPos(u8, line, from, name)) |at| : (from = at + 1) {
        const end = at + name.len;
        if ((at == 0 or !isNameChar(line[at - 1])) and (end == line.len or !isNameChar(line[end]))) return true;
    }
    return false;
}

/// Appends to `hits` every word of the lists on every line of `text`, unless `path` is exempt from a list. A word is named once per line.
pub fn scan(hits: *std.ArrayList(Hit), path: []const u8, text: []const u8) !void {
    const farm = !exempt(path) and !vendored(path);
    const disk = diskRuled(path);
    const cases = caseRuled(path);
    const buck2 = std.mem.startsWith(u8, path, "engine/actions/");
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        n += 1;
        if (farm) {
            for (service_words) |w| if (std.ascii.indexOfIgnoreCase(line, w) != null) try hits.append(.{ .path = path, .line = n, .word = w, .kind = .service });
            for (protocol_words) |w| if (holdsWord(line, w, buck2)) try hits.append(.{ .path = path, .line = n, .word = w, .kind = .protocol });
        }
        if (cases and startsCase(line)) try hits.append(.{ .path = path, .line = n, .word = "test", .kind = .case });
        if (disk) {
            for (disk_members) |w| if (holdsMember(line, w)) try hits.append(.{ .path = path, .line = n, .word = w, .kind = .disk });
            for (disk_words) |w| if (holdsName(line, w)) try hits.append(.{ .path = path, .line = n, .word = w, .kind = .disk });
        }
    }
}

/// One line per hit: `<path>:<line>: names `<word>` (...)`, joined by newlines; empty when there is none.
pub fn report(a: std.mem.Allocator, hits: []const Hit) ![]const u8 {
    var out = std.ArrayList(u8).init(a);
    for (hits, 0..) |h, i| {
        if (i != 0) try out.append('\n');
        switch (h.kind) {
            .disk => try out.writer().print("{s}:{d}: names `{s}`, which reaches the operating system's files; the engine reads files through engine/tree, and only the files of `disk_files` (ci/engine_names_check.zig) may (engine/README.md)", .{ h.path, h.line, h.word }),
            .case => try out.writer().print("{s}:{d}: a test block, which no action runs: engine_module's :unit runs the cases of the files named *_test.zig that are not *kit_test.zig (engine/defs.bzl)", .{ h.path, h.line }),
            .service, .protocol => {
                const what = if (h.kind == .service) "a service of the farm" else "a word of the remote build protocol";
                try out.writer().print("{s}:{d}: names `{s}` ({s}); only engine/store/farm and engine/client/farm may (engine/README.md)", .{ h.path, h.line, h.word, what });
            },
        }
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

test "Buck2's files copied below engine/testdata/buck2 may name the protocol; a path beside that directory may not" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings("", try reportOf(a, "engine/testdata/buck2/bundled/cell/cfg_rules.bzl", "remote_execution = True\n"));
    try t.expectEqualStrings(
        "engine/testdata/buck2x/cfg_rules.bzl:1: names `remote_execution` (a word of the remote build protocol); only engine/store/farm and engine/client/farm may (engine/README.md)",
        try reportOf(a, "engine/testdata/buck2x/cfg_rules.bzl", "remote_execution = True\n"),
    );
    try t.expect(!vendored("engine/testdata/runner.zig"));
}

test "Buck2's run parameters that hold a protocol word are no hit as whole names below engine/actions; the word is, alone, in another name or spelling, or elsewhere" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try t.expectEqualStrings("", try reportOf(a, "engine/actions/run.zig", "    remote_execution_dependencies,\n.remote_execution_dynamic_image = null,\n| `remote_execution_dependencies` | x |\nremote_execution_dynamic_image"));
    const hit = "engine/actions/run.zig:{d}: names `remote_execution` (a word of the remote build protocol); only engine/store/farm and engine/client/farm may (engine/README.md)";
    var want = std.ArrayList(u8).init(a);
    for (1..7) |n| {
        if (n != 1) try want.append('\n');
        try want.writer().print(hit, .{n});
    }
    // Another name, a longer or a shorter one, one in another case, one with a name character before it, and the word beside an exempt name.
    try t.expectEqualStrings(want.items, try reportOf(a, "engine/actions/run.zig", "remote_execution_policy = 1\nremote_execution_dependencies_x\nremote_execution_dependencie\nREMOTE_EXECUTION_DEPENDENCIES\nx_remote_execution_dependencies\nremote_execution_dynamic_image remote_execution\n"));
    // Outside engine/actions, the names are hits.
    try t.expectEqualStrings(
        "engine/job/job.zig:1: names `remote_execution` (a word of the remote build protocol); only engine/store/farm and engine/client/farm may (engine/README.md)",
        try reportOf(a, "engine/job/job.zig", "remote_execution_dependencies remote_execution_dynamic_image\n"),
    );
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

test "a Zig file of engine/ that names a part of the standard library reaching files is named with its line" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const text =
        \\const std = @import("std");
        \\const posix = std.posix;
        \\fn f(d: std.fs.Dir) void {}
        \\const s = @import("std");
        \\const x = s.os.linux.getpid; const y = @import("std").fs; const z = std.c.read;
    ;
    try t.expectEqualStrings(
        "engine/rule/rule.zig:2: names `posix`, which reaches the operating system's files; the engine reads files through engine/tree, and only the files of `disk_files` (ci/engine_names_check.zig) may (engine/README.md)\n" ++
            "engine/rule/rule.zig:3: names `fs`, which reaches the operating system's files; the engine reads files through engine/tree, and only the files of `disk_files` (ci/engine_names_check.zig) may (engine/README.md)\n" ++
            "engine/rule/rule.zig:5: names `fs`, which reaches the operating system's files; the engine reads files through engine/tree, and only the files of `disk_files` (ci/engine_names_check.zig) may (engine/README.md)\n" ++
            "engine/rule/rule.zig:5: names `os`, which reaches the operating system's files; the engine reads files through engine/tree, and only the files of `disk_files` (ci/engine_names_check.zig) may (engine/README.md)\n" ++
            "engine/rule/rule.zig:5: names `std.c`, which reaches the operating system's files; the engine reads files through engine/tree, and only the files of `disk_files` (ci/engine_names_check.zig) may (engine/README.md)",
        try reportOf(a, "engine/rule/rule.zig", text),
    );
    // The same text in the tree's own file of engine/tree is a hit too: only the files of `disk_files` are exempt.
    try t.expect((try reportOf(a, "engine/tree/glob.zig", text)).len != 0);
}

test "the disk rule leaves tests, the files of disk_files and files that are not Zig alone, and a longer name is not a hit" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const text = "const f = std.fs.cwd(); const p = std.posix; const c = std.c;\n";
    for ([_][]const u8{
        "engine/README.md",
        "engine/audit_actions/main/audit_actions_main.zig",
        "engine/audit_actions/program.zig",
        "engine/sandbox/fixture/escape.zig",
        "engine/sandbox/os.zig",
        "engine/sandbox/os.zig.bak",
        "engine/toml/corpus_test.zig",
        "engine/tree/BUCK",
        "engine/tree/dir_tree.zig",
        "engine/tree/dir_tree_test.zig",
        "tools/x/x.zig",
    }) |path| {
        try t.expectEqualStrings("", try reportOf(a, path, text));
    }
    try t.expect(diskRuled("engine/labels/glob.zig"));
    try t.expect(!diskRuled("engine/tree/dir_tree.zig"));
    try t.expect(!diskRuled("engine/sandbox/os.zig"));
    try t.expect(!diskRuled("engine/sandbox/fixture/escape.zig"));
    try t.expect(!diskRuled("engine/audit_actions/program.zig"));
    try t.expect(!diskRuled("engine/audit_actions/main/audit_actions_main.zig"));
    // The exemption is of exact paths: the other files of the sandbox and of audit_actions, a new file beside the seam, the fixture or the
    // program, a name that only contains the seam's, a path below it, and the fixture's or the program's name in another directory are all
    // still ruled.
    for ([_][]const u8{
        "engine/audit_actions/command.zig",
        "engine/audit_actions/main/other.zig",
        "engine/audit_actions/program.zig/x.zig",
        "engine/check_corpus/program.zig",
        "engine/sandbox/fixture/other.zig",
        "engine/sandbox/linux.zig",
        "engine/sandbox/os.zig/x.zig",
        "engine/sandbox/outputs.zig",
        "engine/sandbox/xos.zig",
        "engine/tree/escape.zig",
    }) |path| {
        try t.expect(diskRuled(path));
        try t.expect((try reportOf(a, path, text)).len != 0);
    }
    try t.expectEqualStrings("", try reportOf(a, "engine/key/key.zig", "x.fsync(); t.os_version; std.crypto; std.cx; my_std.c2; .fs_x; posix; fs.x\n"));
    // A name found once inside a longer name and once whole is a hit.
    try t.expectEqualStrings(
        "engine/key/key.zig:1: names `std.c`, which reaches the operating system's files; the engine reads files through engine/tree, and only the files of `disk_files` (ci/engine_names_check.zig) may (engine/README.md)",
        try reportOf(a, "engine/key/key.zig", "std.cx std.c"),
    );
    try t.expectEqualStrings(
        "engine/key/key.zig:1: names `fs`, which reaches the operating system's files; the engine reads files through engine/tree, and only the files of `disk_files` (ci/engine_names_check.zig) may (engine/README.md)",
        try reportOf(a, "engine/key/key.zig", "a.fsx b.fs"),
    );
}

test "a test block in a file whose cases no action runs, a source or a kit, is named with its line; one in a test file is not" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const text = "const std = @import(\"std\");\ntest \"a case\" {}\ntest {}\n    test\"nested\" {}\ntest{}\ntest named {}\n";
    for ([_][]const u8{ "engine/rule/rule.zig", "engine/rule/kit_test.zig", "engine/store/provider_kit_test.zig" }) |path| {
        var want = std.ArrayList(u8).init(a);
        for (2..7) |n| {
            if (n != 2) try want.append('\n');
            try want.writer().print("{s}:{d}: a test block, which no action runs: engine_module's :unit runs the cases of the files named *_test.zig that are not *kit_test.zig (engine/defs.bzl)", .{ path, n });
        }
        try t.expectEqualStrings(want.items, try reportOf(a, path, text));
    }
    for ([_][]const u8{ "engine/rule/rule_test.zig", "engine/rule/BUCK", "engine/rule/docs/a.md", "tools/x/x.zig" }) |path| {
        try t.expectEqualStrings("", try reportOf(a, path, text));
    }
    // The word inside a longer one, alone on its line, or not at the start of the line starts no block.
    try t.expectEqualStrings("", try reportOf(a, "engine/rule/rule.zig", "testing.allocator;\ntest\ntest_name = 1;\n// test \"x\" {}\n\\\\test \"x\" {}\nconst test_ = 1;\n"));
}

test "the real tree names the farm nowhere outside the two farm directories, and holds no case where no action runs it" {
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
    // Each file of `disk_files` names the files of the operating system, and passes only because of its exact path: its text under another
    // path of engine/ is a hit.
    for ([_][2][]const u8{
        .{ "tree/dir_tree.zig", "engine/tree/tree.zig" },
        .{ "sandbox/os.zig", "engine/sandbox/linux.zig" },
        .{ "sandbox/fixture/escape.zig", "engine/sandbox/fixture/other.zig" },
    }) |m| {
        var moved = std.ArrayList(Hit).init(a);
        try scan(&moved, m[1], try dir.readFileAlloc(a, m[0], 16 << 20));
        try t.expect(moved.items.len != 0);
    }
    for ([_][]const u8{
        "engine/BUCK",
        "engine/README.md",
        "engine/client/BUCK",
        "engine/sandbox/fixture/escape.zig",
        "engine/sandbox/os.zig",
        "engine/toml/toml.zig",
        "engine/tree/dir_tree.zig",
    }) |want| {
        const found = for (read.items) |p| {
            if (std.mem.eql(u8, p, want)) break true;
        } else false;
        try t.expect(found);
    }
}

test "engine names: engine/client/local.zig is read, and a service word in it is a finding (defect: the local runner names a service of the farm)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const path = "engine/client/local.zig";
    // The runner is a file of engine/client that is no farm file, and a Zig file that is no test: both rules read it.
    try t.expect(!exempt(path));
    try t.expect(diskRuled(path));
    try t.expectEqualStrings(
        "engine/client/local.zig:2: names `jobscheduler` (a service of the farm); only engine/store/farm and engine/client/farm may (engine/README.md)",
        try reportOf(a, path, "const std = @import(\"std\");\n// each target goes to the jobscheduler\n"),
    );
    try t.expectEqualStrings(
        "engine/client/local.zig:1: names `fs`, which reaches the operating system's files; the engine reads files through engine/tree, and only the files of `disk_files` (ci/engine_names_check.zig) may (engine/README.md)",
        try reportOf(a, path, "const d: std.fs.Dir = undefined;\n"),
    );
    // The file as it is in the tree names none; the same text with a service word added is a finding on the added line.
    const root = try std.fs.path.join(a, &.{ try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK"), "engine" });
    var dir = try std.fs.cwd().openDir(root, .{});
    defer dir.close();
    const text = try dir.readFileAlloc(a, "client/local.zig", 16 << 20);
    try t.expect(text.len != 0);
    try t.expectEqualStrings("", try reportOf(a, path, text));
    const poisoned = try std.mem.concat(a, u8, &.{ text, "\n// tierstore\n" });
    const line = std.mem.count(u8, text, "\n") + 2;
    try t.expectEqualStrings(
        try std.fmt.allocPrint(a, "engine/client/local.zig:{d}: names `tierstore` (a service of the farm); only engine/store/farm and engine/client/farm may (engine/README.md)", .{line}),
        try reportOf(a, path, poisoned),
    );
}
