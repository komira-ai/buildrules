//! The buck2 this package runs is the buck2 the repository pins: the linux-x86_64 entry of tools/buck2 (the dotslash file every other command uses) and the
//! `pinned_file` named `buck2_zst` in this package's BUCK name the same url, the same SHA-256 and the same size, so a bump of one without the other is red.
//! The check is a function of the two texts, so each way of differing is tested with faulty text as well as with the real files (the test's `data`, under
//! BUILDRULES_TEST_WORK).

const std = @import("std");
const t = std.testing;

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

/// The `pinned_file` of buck2 in this package's BUCK: its text runs to the end of the call.
fn buildPin(text: []const u8) error{NoPinnedFile}!Pin {
    const section = after(text, "name = \"buck2_zst\"") orelse return error.NoPinnedFile;
    const call = section[0 .. std.mem.indexOf(u8, section, "\n)") orelse section.len];
    return .{
        .url = between(call, "url = \"", "\"") orelse return error.NoPinnedFile,
        .sha256 = between(call, "sha256 = \"", "\"") orelse return error.NoPinnedFile,
        .size = digitsAfter(call, "size_bytes = ") orelse return error.NoPinnedFile,
    };
}

const Mismatch = error{ NoLinuxEntry, NoPinnedFile, UrlDiffers, Sha256Differs, SizeDiffers };

/// BUCK pins what the dotslash file pins, or says which of the three differs.
fn check(dotslash: []const u8, build: []const u8) Mismatch!void {
    const want = try dotslashPin(dotslash);
    const have = try buildPin(build);
    if (!std.mem.eql(u8, want.url, have.url)) return error.UrlDiffers;
    if (!std.mem.eql(u8, want.sha256, have.sha256)) return error.Sha256Differs;
    if (!std.mem.eql(u8, want.size, have.size)) return error.SizeDiffers;
}

fn work(a: std.mem.Allocator, sub: []const u8) ![]u8 {
    const w = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const p = try std.fs.path.join(a, &.{ w, sub });
    return std.fs.cwd().readFileAlloc(a, p, 1 << 20);
}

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

fn buildText(a: std.mem.Allocator, url: []const u8, sha256: []const u8, size: []const u8) ![]u8 {
    return std.fmt.allocPrint(a,
        \\pinned_file(
        \\    name = "buck2_zst",
        \\    url = "{s}",
        \\    sha256 = "{s}",
        \\    size_bytes = {s},
        \\    executable = True,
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

test "the pin of the pinned_file is read from BUCK" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const pin = try buildPin(try buildText(arena.allocator(), "https://x/y.zst", "dd44", "55"));
    try t.expectEqualStrings("https://x/y.zst", pin.url);
    try t.expectEqualStrings("dd44", pin.sha256);
    try t.expectEqualStrings("55", pin.size);
}

test "BUCK matching the dotslash file passes, and each of the three that differs is named" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try check(dotslash_text, try buildText(a, "https://example.test/linux-x86_64.zst", "aa11", "100"));
    try t.expectError(error.UrlDiffers, check(dotslash_text, try buildText(a, "https://example.test/other.zst", "aa11", "100")));
    try t.expectError(error.Sha256Differs, check(dotslash_text, try buildText(a, "https://example.test/linux-x86_64.zst", "aa12", "100")));
    try t.expectError(error.SizeDiffers, check(dotslash_text, try buildText(a, "https://example.test/linux-x86_64.zst", "aa11", "101")));
    // The other platform's pin is not the one that counts.
    try t.expectError(error.UrlDiffers, check(dotslash_text, try buildText(a, "https://example.test/linux-aarch64.zst", "bb22", "200")));
}

test "a dotslash file with no linux-x86_64 entry, or a BUCK with no pinned buck2, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const good = try buildText(a, "u", "s", "1");
    try t.expectError(error.NoLinuxEntry, check("{\"platforms\": {}}", good));
    // An entry that lacks a field is not read from the next platform's.
    try t.expectError(error.NoLinuxEntry, dotslashPin("{\"linux-x86_64\": {\"size\": 7, \"digest\": \"cc\"}, \"linux-aarch64\": {\"providers\": [{\"url\": \"u\"}]}}"));
    try t.expectError(error.NoLinuxEntry, dotslashPin("{\"linux-x86_64\": {\"url\": \"u\", \"size\": 7}}"));
    try t.expectError(error.NoLinuxEntry, dotslashPin("{\"linux-x86_64\": {\"url\": \"u\", \"digest\": \"cc\", \"size\": x}}"));
    try t.expectError(error.NoPinnedFile, check(dotslash_text, "load(\"x\", \"y\")\n"));
    try t.expectError(error.NoPinnedFile, buildPin("pinned_file(\n    name = \"buck2_zst\",\n    url = \"u\",\n)\n"));
    try t.expectError(error.NoPinnedFile, buildPin("pinned_file(\n    name = \"buck2_zst\",\n    url = \"u\",\n    sha256 = \"s\",\n    size_bytes = x,\n)\n"));
}

test "this package pins the buck2 the repository pins" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try check(try work(a, "tools/buck2"), try work(a, "tools/buck2_contract/BUCK"));
}
