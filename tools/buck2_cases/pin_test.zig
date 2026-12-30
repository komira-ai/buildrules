//! The prelude and the buck2 program move together (docs/prelude-pin.md): the commit `[external_cells.prelude]` of RULES.toml pins is the
//! commit of the buck2 release tools/buck2 pins, which that release's `buck2 --version` prints after its date. Two things are held here:
//! the `pinned_file` named `buck2_release.zst` in this package's BUCK (the release prelude_rules.zig and prelude_actions.zig run) names the
//! url, SHA-256 and size of the linux-x86_64 entry of tools/buck2; and the commit that release prints is RULES.toml's. A move of tools/buck2
//! without the prelude, or of the prelude without tools/buck2, is red here.
//! The check is a function of the four texts, so each way of differing is tested with faulty text as well as with the real files (the
//! test's `data`, under BUILDRULES_TEST_WORK, the release among them, which the last test unpacks and runs).

const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

const Pin = struct {
    url: []const u8,
    sha256: []const u8,
    size: []const u8,
};

fn after(text: []const u8, marker: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, text, marker) orelse return null;
    return text[at + marker.len ..];
}

/// What stands between `open` and the next `close` in `text`.
fn between(text: []const u8, open: []const u8, close: []const u8) ?[]const u8 {
    const rest = after(text, open) orelse return null;
    const end = std.mem.indexOf(u8, rest, close) orelse return null;
    return rest[0..end];
}

/// The digits that follow `marker`.
fn digitsAfter(text: []const u8, marker: []const u8) ?[]const u8 {
    const rest = after(text, marker) orelse return null;
    var n: usize = 0;
    while (n < rest.len and std.ascii.isDigit(rest[n])) n += 1;
    if (n == 0) return null;
    return rest[0..n];
}

/// The linux-x86_64 entry of the dotslash file: its text runs to the next platform's.
fn dotslashPin(text: []const u8) error{NoLinuxEntry}!Pin {
    const key = "\"linux-x86_64\"";
    const start = std.mem.indexOf(u8, text, key) orelse return error.NoLinuxEntry;
    var section = text[start + key.len ..];
    for ([_][]const u8{ "\"linux-", "\"macos-", "\"windows-" }) |next| {
        if (std.mem.indexOf(u8, section, next)) |at| section = section[0..at];
    }
    return .{
        .url = between(section, "\"url\": \"", "\"") orelse return error.NoLinuxEntry,
        .sha256 = between(section, "\"digest\": \"", "\"") orelse return error.NoLinuxEntry,
        .size = digitsAfter(section, "\"size\": ") orelse return error.NoLinuxEntry,
    };
}

/// The `pinned_file` of the release in this package's BUCK: its text runs to the end of the call.
fn buildPin(text: []const u8) error{NoPinnedFile}!Pin {
    const section = after(text, "name = \"buck2_release.zst\"") orelse return error.NoPinnedFile;
    const call = section[0 .. std.mem.indexOf(u8, section, "\n)") orelse section.len];
    return .{
        .url = between(call, "url = \"", "\"") orelse return error.NoPinnedFile,
        .sha256 = between(call, "sha256 = \"", "\"") orelse return error.NoPinnedFile,
        .size = digitsAfter(call, "size_bytes = ") orelse return error.NoPinnedFile,
    };
}

/// A commit of git: 40 lowercase hexadecimal digits.
fn isCommit(s: []const u8) bool {
    if (s.len != 40) return false;
    for (s) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    return true;
}

/// The `commit` of `[external_cells.prelude]` in RULES.toml: the table runs to the next table.
fn preludeCommit(text: []const u8) error{NoPreludeCommit}![]const u8 {
    // The table from the line end of its header, so that its first key starts after a line end as every other does.
    const marker = "\n[external_cells.prelude]\n";
    const at = std.mem.indexOf(u8, text, marker) orelse return error.NoPreludeCommit;
    const table = text[at + marker.len - 1 ..];
    const end = std.mem.indexOf(u8, table, "\n[") orelse table.len;
    const commit = between(table[0..end], "\ncommit = \"", "\"") orelse return error.NoPreludeCommit;
    if (!isCommit(commit)) return error.NoPreludeCommit;
    return commit;
}

/// The commit in what `buck2 --version` prints: `buck2 <date>-<commit>`, the commit after the last `-`.
fn versionCommit(text: []const u8) error{NoVersionCommit}![]const u8 {
    const line = std.mem.trim(u8, text, " \n");
    if (!std.mem.startsWith(u8, line, "buck2 ")) return error.NoVersionCommit;
    const dash = std.mem.lastIndexOfScalar(u8, line, '-') orelse return error.NoVersionCommit;
    const commit = line[dash + 1 ..];
    if (!isCommit(commit)) return error.NoVersionCommit;
    return commit;
}

const Mismatch = error{ NoLinuxEntry, NoPinnedFile, NoPreludeCommit, NoVersionCommit, UrlDiffers, Sha256Differs, SizeDiffers, CommitDiffers };

/// BUCK pins the release the dotslash file pins, and the commit that release prints (`version`) is the prelude's of RULES.toml; or says
/// which differs.
fn check(dotslash: []const u8, build: []const u8, rules: []const u8, version: []const u8) Mismatch!void {
    const want = try dotslashPin(dotslash);
    const have = try buildPin(build);
    if (!std.mem.eql(u8, want.url, have.url)) return error.UrlDiffers;
    if (!std.mem.eql(u8, want.sha256, have.sha256)) return error.Sha256Differs;
    if (!std.mem.eql(u8, want.size, have.size)) return error.SizeDiffers;
    if (!std.mem.eql(u8, try preludeCommit(rules), try versionCommit(version))) return error.CommitDiffers;
}

fn workPath(a: Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.path.join(a, &.{ w, sub });
}

fn work(a: Allocator, sub: []const u8) ![]u8 {
    return std.fs.cwd().readFileAlloc(a, try workPath(a, sub), 1 << 20);
}

/// What the release `zst` (a zstd file of the program) prints for `--version`, run from `dir` with `dir` as its only HOME.
fn releaseVersion(a: Allocator, zst: []const u8, dir: std.fs.Dir) ![]const u8 {
    var reader: std.Io.Reader = .fixed(zst);
    const window_len = 1 << 27;
    const window = try a.alloc(u8, window_len + std.compress.zstd.block_size_max);
    var zstd = std.compress.zstd.Decompress.init(&reader, window, .{ .window_len = window_len });
    var binary: std.Io.Writer.Allocating = .init(a);
    _ = try zstd.reader.streamRemaining(&binary.writer);
    try dir.writeFile(.{ .sub_path = "buck2", .data = binary.written(), .flags = .{ .mode = 0o755 } });
    const root = try dir.realpathAlloc(a, ".");
    var env = std.process.EnvMap.init(a);
    try env.put("HOME", root);
    const r = try std.process.Child.run(.{ .allocator = a, .argv = &.{try std.fs.path.join(a, &.{ root, "buck2" }), "--version"}, .cwd = root, .env_map = &env });
    try t.expectEqual(std.process.Child.Term{ .Exited = 0 }, r.term);
    return r.stdout;
}

const commit_a = "0123456789abcdef0123456789abcdef01234567";
const commit_b = "89abcdef0123456789abcdef0123456789abcdef";

const dotslash_text =
    \\{
    \\  "name": "buck2",
    \\  "platforms": {
    \\    "linux-x86_64": {
    \\      "size": 100,
    \\      "hash": "sha256",
    \\      "digest": "aa11",
    \\      "format": "zst",
    \\      "path": "buck2",
    \\      "providers": [
    \\        {"url": "https://example.test/linux-x86_64.zst"}
    \\      ]
    \\    },
    \\    "linux-aarch64": {
    \\      "size": 200,
    \\      "hash": "sha256",
    \\      "digest": "bb22",
    \\      "providers": [
    \\        {"url": "https://example.test/linux-aarch64.zst"}
    \\      ]
    \\    }
    \\  }
    \\}
    \\
;

const rules_text =
    \\[cells]
    \\root = "."
    \\
    \\[external_cells.other]
    \\git = "https://example.test/other.git"
    \\commit = "89abcdef0123456789abcdef0123456789abcdef"
    \\
    \\[external_cells.prelude]
    \\git = "https://github.com/facebook/buck2.git"
    \\commit = "0123456789abcdef0123456789abcdef01234567"
    \\subdir = "prelude"
    \\
    \\[config.x]
    \\commit = "89abcdef0123456789abcdef0123456789abcdef"
    \\
;

const version_text = "buck2 2026-11-14-" ++ commit_a ++ "\n";

fn buildText(a: Allocator, url: []const u8, sha256: []const u8, size: []const u8) ![]u8 {
    return std.fmt.allocPrint(a,
        \\pinned_file(
        \\    name = "buck2_release.zst",
        \\    url = "{s}",
        \\    sha256 = "{s}",
        \\    size_bytes = {s},
        \\    visibility = ["PUBLIC"],
        \\)
        \\
    , .{ url, sha256, size });
}

test "the pin of the linux entry is read from the dotslash file, whichever platform follows it" {
    const pin = try dotslashPin(dotslash_text);
    try t.expectEqualStrings("https://example.test/linux-x86_64.zst", pin.url);
    try t.expectEqualStrings("aa11", pin.sha256);
    try t.expectEqualStrings("100", pin.size);
    // The last entry of the file is read to its end.
    const only = try dotslashPin("{\"linux-x86_64\": {\"size\": 7, \"digest\": \"cc\", \"providers\": [{\"url\": \"u\"}]}}");
    try t.expectEqualStrings("u", only.url);
    try t.expectEqualStrings("7", only.size);
}

test "the pin of the release is read from BUCK" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const pin = try buildPin(try buildText(arena.allocator(), "https://x/y.zst", "dd44", "55"));
    try t.expectEqualStrings("https://x/y.zst", pin.url);
    try t.expectEqualStrings("dd44", pin.sha256);
    try t.expectEqualStrings("55", pin.size);
}

test "the prelude's commit is the `commit` of its own table of RULES.toml, not another table's" {
    try t.expectEqualStrings(commit_a, try preludeCommit(rules_text));
    // The last table of the file is read to its end.
    try t.expectEqualStrings(commit_b, try preludeCommit("\n[external_cells.prelude]\ncommit = \"" ++ commit_b ++ "\""));
}

test "the commit of a version is what follows the date" {
    try t.expectEqualStrings(commit_a, try versionCommit(version_text));
    try t.expectEqualStrings(commit_b, try versionCommit("buck2 2026-11-14-" ++ commit_b));
}

test "a RULES.toml whose prelude has no commit of 40 hexadecimal digits in its own table is refused" {
    try t.expectError(error.NoPreludeCommit, preludeCommit("[cells]\nroot = \".\"\n"));
    // A commit in the table after the prelude's is not the prelude's.
    try t.expectError(error.NoPreludeCommit, preludeCommit("\n[external_cells.prelude]\ngit = \"g\"\n\n[config.x]\ncommit = \"" ++ commit_a ++ "\"\n"));
    try t.expectError(error.NoPreludeCommit, preludeCommit("\n[external_cells.prelude]\ncommit = \"" ++ commit_a ++ "\n"));
    try t.expectError(error.NoPreludeCommit, preludeCommit("\n[external_cells.prelude]\ncommit = \"0123\"\n"));
    try t.expectError(error.NoPreludeCommit, preludeCommit("\n[external_cells.prelude]\ncommit = \"0123456789ABCDEF0123456789abcdef01234567\"\n"));
    try t.expectError(error.NoPreludeCommit, preludeCommit("\n[external_cells.prelude]\ncommit = \"0123456789abcdeg0123456789abcdef01234567\"\n"));
}

test "a version that is not `buck2 <date>-<commit>` is refused" {
    try t.expectError(error.NoVersionCommit, versionCommit("buck2 stand-in\n"));
    try t.expectError(error.NoVersionCommit, versionCommit("other 2026-11-14-" ++ commit_a ++ "\n"));
    try t.expectError(error.NoVersionCommit, versionCommit("buck2 " ++ commit_a ++ "\n"));
    try t.expectError(error.NoVersionCommit, versionCommit(""));
}

test "BUCK and RULES.toml matching the release pass, and each of the four that differs is named" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try buildText(a, "https://example.test/linux-x86_64.zst", "aa11", "100");
    try check(dotslash_text, good, rules_text, version_text);
    try t.expectError(error.UrlDiffers, check(dotslash_text, try buildText(a, "https://example.test/other.zst", "aa11", "100"), rules_text, version_text));
    try t.expectError(error.Sha256Differs, check(dotslash_text, try buildText(a, "https://example.test/linux-x86_64.zst", "aa12", "100"), rules_text, version_text));
    try t.expectError(error.SizeDiffers, check(dotslash_text, try buildText(a, "https://example.test/linux-x86_64.zst", "aa11", "101"), rules_text, version_text));
    // The other platform's pin is not the one that counts.
    try t.expectError(error.UrlDiffers, check(dotslash_text, try buildText(a, "https://example.test/linux-aarch64.zst", "bb22", "200"), rules_text, version_text));
    // The release moved and the prelude did not, or the other way round.
    try t.expectError(error.CommitDiffers, check(dotslash_text, good, rules_text, "buck2 2026-11-14-" ++ commit_b ++ "\n"));
    try t.expectError(error.CommitDiffers, check(dotslash_text, good, "\n[external_cells.prelude]\ncommit = \"" ++ commit_b ++ "\"\n", version_text));
    try t.expectError(error.NoPreludeCommit, check(dotslash_text, good, "[cells]\n", version_text));
    try t.expectError(error.NoVersionCommit, check(dotslash_text, good, rules_text, "buck2 stand-in\n"));
}

test "a dotslash file with no linux-x86_64 entry, or a BUCK with no pinned release, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try buildText(a, "u", "s", "1");
    try t.expectError(error.NoLinuxEntry, check("{\"platforms\": {}}", good, rules_text, version_text));
    // An entry that lacks a field is not read from the next platform's.
    try t.expectError(error.NoLinuxEntry, dotslashPin("{\"linux-x86_64\": {\"size\": 7, \"digest\": \"cc\"}, \"linux-aarch64\": {\"providers\": [{\"url\": \"u\"}]}}"));
    try t.expectError(error.NoLinuxEntry, dotslashPin("{\"linux-x86_64\": {\"url\": \"u\", \"size\": 7}}"));
    try t.expectError(error.NoLinuxEntry, dotslashPin("{\"linux-x86_64\": {\"url\": \"u\", \"digest\": \"cc\", \"size\": x}}"));
    try t.expectError(error.NoPinnedFile, check(dotslash_text, "load(\"x\", \"y\")\n", rules_text, version_text));
    try t.expectError(error.NoPinnedFile, buildPin("pinned_file(\n    name = \"buck2_release.zst\",\n    url = \"u\",\n)\n"));
    try t.expectError(error.NoPinnedFile, buildPin("pinned_file(\n    name = \"buck2_release.zst\",\n    url = \"u\",\n    sha256 = \"s\",\n    size_bytes = x,\n)\n"));
}

test "this package runs the buck2 tools/buck2 pins, and RULES.toml pins the prelude of the commit that release prints" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const zst = try std.fs.cwd().readFileAlloc(a, try workPath(a, "buck2_release.zst"), 1 << 30);
    const version = try releaseVersion(a, zst, tmp.dir);
    try check(try work(a, "tools/buck2"), try work(a, "tools/buck2_cases/BUCK"), try work(a, "RULES.toml"), version);
}
