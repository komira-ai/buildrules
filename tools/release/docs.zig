//! The docs tools of a release (RELEASING.md): which programs they are, what each release asset is called, and the pins file that lists them.
//!
//! A release ships each tool of `tools` as a bare static executable for every release target (`binhdr.targets`), named
//! `buildrules-docs-<tool>-<V>-<target>`; each browser module of `browser` (tools/docs/browser, compiled by tsc) once, for every target alike, named
//! `buildrules-docs-browser-<V>-<file>`; and one file `buildrules-docs-<V>.pins.toml`: the tables of a consumer's pins.toml (rules/kpin), one per
//! tool, with the sha256 and size of its executable for each target, and one per browser module, with its sha256 and size as the platform `any`.
//! Every name here is a pure function of the version; the pins text is a pure function of the files' bytes. `release package-docs`, `sums`, `sign`,
//! `verify` and `publish` (binaries.zig, cmds.zig) use these, and the module `docs` exposes `tools` and `browser` to the packages that check the set
//! against `tools/docs/`.
const std = @import("std");
const binhdr = @import("binhdr");

/// The programs under `tools/docs/<tool>/` that a release ships, in the order their tables are written and their files are listed.
pub const tools = [_][]const u8{
    "cli_reference",
    "docblocks",
    "protodoc",
};

/// The browser modules of tools/docs/browser that a release ships, each a JavaScript file the same for every target, in the order their tables are
/// written and their files are listed.
pub const browser = [_][]const u8{
    "copy.js",
    "docs-menu.js",
};

/// What every docs asset's name starts with.
pub const prefix = "buildrules-docs-";

/// What the pins file's name ends with.
pub const pins_suffix = ".pins.toml";

/// The files of a release's docs set: an executable for each tool and target, each browser module, and the pins file.
pub const file_count = tools.len * binhdr.targets.len + browser.len + 1;

/// `MAJOR.MINOR.PATCH` as the scheme writes it: three numbers of digits, no leading zero except `0` itself, no sign, no `v`.
pub fn goodVersion(v: []const u8) bool {
    var parts: usize = 0;
    var it = std.mem.splitScalar(u8, v, '.');
    while (it.next()) |p| : (parts += 1) {
        if (p.len == 0 or p.len > 9 or (p.len > 1 and p[0] == '0')) return false;
        for (p) |c| {
            if (c < '0' or c > '9') return false;
        }
    }
    return parts == 3;
}

/// `buildrules-docs-<tool>-<V>-<target>`
pub fn exeName(a: std.mem.Allocator, tool: []const u8, v: []const u8, target: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, prefix ++ "{s}-{s}-{s}", .{ tool, v, target });
}

/// `buildrules-docs-browser-<V>-<file>`
pub fn browserName(a: std.mem.Allocator, v: []const u8, file: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, prefix ++ "browser-{s}-{s}", .{ v, file });
}

/// The pin name of browser module `file` in the pins file: `browser_` and the file's name without `.js`, each `-` written `_` (`browser_docs_menu`).
/// The buffer holds the longest name of `browser`.
pub fn browserPin(buf: []u8, file: []const u8) []const u8 {
    const stem = file[0 .. file.len - ".js".len];
    const out = buf[0 .. "browser_".len + stem.len];
    @memcpy(out[0.."browser_".len], "browser_");
    for (stem, out["browser_".len..]) |c, *o| o.* = if (c == '-') '_' else c;
    return out;
}

/// `buildrules-docs-<V>.pins.toml`
pub fn pinsName(a: std.mem.Allocator, v: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, prefix ++ "{s}" ++ pins_suffix, .{v});
}

/// What a docs asset name spells. The slices point into the name.
pub const Parsed = union(enum) {
    exe: struct { tool: []const u8, version: []const u8, target: []const u8 },
    browser: struct { version: []const u8, file: []const u8 },
    pins: struct { version: []const u8 },
};

/// The tool, version and target (the version and file of a browser module, or the version of the pins file) a name spells; null for any other name: a
/// tool outside `tools`, a target outside `binhdr.targets`, a browser file outside `browser`, a version that is not MAJOR.MINOR.PATCH, a bundle, a
/// misspelling.
pub fn parse(name: []const u8) ?Parsed {
    if (!std.mem.startsWith(u8, name, prefix)) return null;
    const rest = name[prefix.len..];
    if (std.mem.endsWith(u8, rest, pins_suffix)) {
        const v = rest[0 .. rest.len - pins_suffix.len];
        if (!goodVersion(v)) return null;
        return .{ .pins = .{ .version = v } };
    }
    if (std.mem.startsWith(u8, rest, "browser-")) {
        const mid = rest["browser-".len..];
        for (browser) |file| {
            if (mid.len <= file.len or !std.mem.endsWith(u8, mid, file) or mid[mid.len - file.len - 1] != '-') continue;
            const v = mid[0 .. mid.len - file.len - 1];
            if (!goodVersion(v)) return null;
            return .{ .browser = .{ .version = v, .file = file } };
        }
        return null;
    }
    for (tools) |tool| {
        if (!std.mem.startsWith(u8, rest, tool) or rest.len <= tool.len or rest[tool.len] != '-') continue;
        const mid = rest[tool.len + 1 ..];
        for (binhdr.targets) |tg| {
            if (mid.len <= tg.len or !std.mem.endsWith(u8, mid, tg) or mid[mid.len - tg.len - 1] != '-') continue;
            const v = mid[0 .. mid.len - tg.len - 1];
            if (!goodVersion(v)) return null;
            return .{ .exe = .{ .tool = tool, .version = v, .target = tg } };
        }
    }
    return null;
}

/// The names of the docs set of version `v`, in the order a release lists them: the executables by tool, then target (`binhdr.targets` order), then the
/// browser modules, then the pins file.
pub fn expectedNames(a: std.mem.Allocator, v: []const u8) ![]const []const u8 {
    var out = try std.ArrayList([]const u8).initCapacity(a, file_count);
    for (tools) |tool| {
        for (binhdr.targets) |tg| out.appendAssumeCapacity(try exeName(a, tool, v, tg));
    }
    for (browser) |file| out.appendAssumeCapacity(try browserName(a, v, file));
    out.appendAssumeCapacity(try pinsName(a, v));
    return out.toOwnedSlice(a);
}

/// Why the file `name` with `bytes` is not what its name says; null when it is. An executable must have the file header of its target (binhdr.zig); a
/// browser module must be text: not empty, and UTF-8; the pins file is checked against the other files by `pinsText`, not here.
pub fn headerProblem(name: []const u8, bytes: []const u8) ?[]const u8 {
    const p = parse(name) orelse return "not the name of a docs asset";
    return switch (p) {
        .exe => |e| binhdr.problem(bytes, e.target),
        .browser => if (bytes.len == 0) "an empty browser module" else if (!std.unicode.utf8ValidateSlice(bytes)) "a browser module that is not UTF-8" else null,
        .pins => null,
    };
}

fn bytesOf(files: anytype, name: []const u8) ?[]const u8 {
    for (files) |f| {
        if (std.mem.eql(u8, f.name, name)) return f.bytes;
    }
    return null;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The text of `buildrules-docs-<V>.pins.toml`, from the executables and browser modules among `files` (anything with a `name` and `bytes`): a header
/// comment, then for each tool a table of its version and url and a table of its sha256 and size for each target, the targets sorted by name, then for
/// each browser module a table of its version and url and one of its sha256 and size as the platform `any` (kpin's single file). The `kpin` schema
/// (rules/kpin, pins.toml): `{version}` and `{platform}` in the url are expanded by the consumer, and the platform token is its id. A missing file is an
/// error.
pub fn pinsText(a: std.mem.Allocator, v: []const u8, files: anytype) ![]u8 {
    if (!goodVersion(v)) return error.BadVersion;
    var targets = binhdr.targets;
    std.mem.sort([]const u8, &targets, {}, lessThan);
    var out = std.ArrayList(u8).empty;
    try out.print(a, "# The docs tools of buildrules {s}, each pinned by its sha256 and size: a tool for every release target, a browser module once. Copy the tables into your pins.toml.\n", .{v});
    for (tools) |tool| {
        try out.print(a, "\n[{s}]\nversion = \"{s}\"\nurl = \"https://github.com/komira-ai/buildrules/releases/download/v{{version}}/" ++ prefix ++ "{s}-{{version}}-{{platform}}\"\n", .{ tool, v, tool });
        for (targets) |tg| {
            const name = try exeName(a, tool, v, tg);
            const bytes = bytesOf(files, name) orelse return error.MissingDocsFile;
            var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
            try out.print(a, "\n[{s}.platform.{s}]\nsha256 = \"{s}\"\nsize = {d}\n", .{ tool, tg, std.fmt.bytesToHex(digest, .lower), bytes.len });
        }
    }
    for (browser) |file| {
        var buf: [64]u8 = undefined;
        const pin = browserPin(&buf, file);
        try out.print(a, "\n[{s}]\nversion = \"{s}\"\nurl = \"https://github.com/komira-ai/buildrules/releases/download/v{{version}}/" ++ prefix ++ "browser-{{version}}-{s}\"\n", .{ pin, v, file });
        const bytes = bytesOf(files, try browserName(a, v, file)) orelse return error.MissingDocsFile;
        var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        try out.print(a, "\n[{s}.platform.any]\nsha256 = \"{s}\"\nsize = {d}\n", .{ pin, std.fmt.bytesToHex(digest, .lower), bytes.len });
    }
    return out.toOwnedSlice(a);
}

// ---- tests ------------------------------------------------------------------------------------------------------------------------------

const t = std.testing;

const File = struct { name: []const u8, bytes: []const u8 };

/// A 64-byte-plus ELF header of `machine`, with one program header of type `ptype`, then `tail`.
fn elfBytes(a: std.mem.Allocator, machine: u16, ptype: u32, tail: []const u8) ![]u8 {
    var b = [_]u8{0} ** (64 + 56);
    @memcpy(b[0..4], "\x7fELF");
    b[4] = 2;
    b[5] = 1;
    std.mem.writeInt(u16, b[16..18], 2, .little);
    std.mem.writeInt(u16, b[18..20], machine, .little);
    std.mem.writeInt(u64, b[32..40], 64, .little);
    std.mem.writeInt(u16, b[54..56], 56, .little);
    std.mem.writeInt(u16, b[56..58], 1, .little);
    std.mem.writeInt(u32, b[64..68], ptype, .little);
    return std.mem.concat(a, u8, &.{ &b, tail });
}

fn machoBytes(a: std.mem.Allocator, cputype: u32, tail: []const u8) ![]u8 {
    var b = [_]u8{0} ** 64;
    @memcpy(b[0..4], "\xcf\xfa\xed\xfe");
    std.mem.writeInt(u32, b[4..8], cputype, .little);
    std.mem.writeInt(u32, b[12..16], 2, .little);
    return std.mem.concat(a, u8, &.{ &b, tail });
}

/// A correct executable of `target` whose last bytes are `tail`.
fn exeOf(a: std.mem.Allocator, target: []const u8, tail: []const u8) ![]u8 {
    if (std.mem.eql(u8, target, "linux-x86_64")) return elfBytes(a, 62, 1, tail);
    if (std.mem.eql(u8, target, "linux-aarch64")) return elfBytes(a, 183, 1, tail);
    return machoBytes(a, 0x0100000c, tail);
}

/// Every executable and browser module of version `v`, each with distinct bytes.
fn executables(a: std.mem.Allocator, v: []const u8) ![]File {
    var out = std.ArrayList(File).empty;
    for (tools) |tool| {
        for (binhdr.targets) |tg| {
            const name = try exeName(a, tool, v, tg);
            try out.append(a, .{ .name = name, .bytes = try exeOf(a, tg, name) });
        }
    }
    for (browser) |file| {
        const name = try browserName(a, v, file);
        try out.append(a, .{ .name = name, .bytes = try std.fmt.allocPrint(a, "export {{}};\n// {s}\n", .{name}) });
    }
    return out.items;
}

test "names: buildrules-docs-<tool>-<V>-<target> and buildrules-docs-<V>.pins.toml" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("buildrules-docs-docblocks-0.0.94-linux-aarch64", try exeName(a, "docblocks", "0.0.94", "linux-aarch64"));
    try t.expectEqualStrings("buildrules-docs-0.0.94.pins.toml", try pinsName(a, "0.0.94"));
    // the set is in byte order, each tool once (a tool is added on its own line in its sorted place), and docblocks is in it
    for (tools[1..], 0..) |tool, i| try t.expect(std.mem.order(u8, tools[i], tool) == .lt);
    var has_docblocks = false;
    for (tools) |tool| has_docblocks = has_docblocks or std.mem.eql(u8, tool, "docblocks");
    try t.expect(has_docblocks);
    try t.expectEqualStrings("buildrules-docs-browser-0.0.94-docs-menu.js", try browserName(a, "0.0.94", "docs-menu.js"));
    // the browser modules too are in byte order, each once, and each a .js file
    for (browser[1..], 0..) |file, i| try t.expect(std.mem.order(u8, browser[i], file) == .lt);
    for (browser) |file| try t.expect(std.mem.endsWith(u8, file, ".js"));
}

test "browserPin: browser_ and the file's name without .js, each - written _" {
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("browser_copy", browserPin(&buf, "copy.js"));
    try t.expectEqualStrings("browser_docs_menu", browserPin(&buf, "docs-menu.js"));
}

test "expectedNames: each tool for each target in target order, then the pins file, and every one reads back" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const names = try expectedNames(a, "0.0.7");
    try t.expectEqual(file_count, names.len);
    try t.expectEqual(tools.len * binhdr.targets.len + browser.len + 1, names.len);
    var k: usize = 0;
    for (tools) |tool| {
        for (binhdr.targets) |tg| {
            try t.expectEqualStrings(try exeName(a, tool, "0.0.7", tg), names[k]);
            const p = parse(names[k]).?.exe;
            try t.expectEqualStrings(tool, p.tool);
            try t.expectEqualStrings("0.0.7", p.version);
            try t.expectEqualStrings(tg, p.target);
            k += 1;
        }
    }
    for (browser) |file| {
        try t.expectEqualStrings(try browserName(a, "0.0.7", file), names[k]);
        const p = parse(names[k]).?.browser;
        try t.expectEqualStrings(file, p.file);
        try t.expectEqualStrings("0.0.7", p.version);
        k += 1;
    }
    try t.expectEqualStrings("buildrules-docs-0.0.7.pins.toml", names[k]);
    try t.expectEqualStrings("0.0.7", parse(names[k]).?.pins.version);
    try t.expectEqual(names.len, k + 1);
}

test "parse reads exactly the names the set spells: another tool, target, version shape, suffix or a bundle is no docs asset" {
    // The defect: a stale, misspelled or foreign file under the docs prefix taken for a docs asset and signed with the release.
    const bad = [_][]const u8{
        "",
        "buildrules-docs-",
        "buildrules-docs-docblocks",
        "buildrules-docs-docblocks-",
        "buildrules-docs-docblocks-0.0.7",
        "buildrules-docs-docblocks-0.0.7-",
        "buildrules-docs-docblocks--linux-x86_64",
        "buildrules-docs-nosuchtool-0.0.7-linux-x86_64", // a tool outside the set
        "buildrules-docs-docblocksx-0.0.7-linux-x86_64",
        "buildrules-docs-docblocks-0.0.7-linux-riscv", // a target outside the release's
        "buildrules-docs-docblocks-0.0.7-macos-x86_64",
        "buildrules-docs-docblocks-0.0.7linux-x86_64", // no dash before the target
        "buildrules-docs-docblocks-v0.0.7-linux-x86_64", // the version with a v
        "buildrules-docs-docblocks-0.0-linux-x86_64",
        "buildrules-docs-docblocks-0.0.7.300-linux-x86_64",
        "buildrules-docs-docblocks-00.0.7-linux-x86_64",
        "buildrules-docs-docblocks-0.0.7-linux-x86_64.sigstore.json", // a bundle is no docs asset
        "buildrules-docs-docblocks-0.0.7-linux-x86_64.tar.gz",
        "buildrules-docs-0.0.7.pins.toml.sigstore.json",
        "buildrules-docs-0.0.pins.toml",
        "buildrules-docs-v0.0.7.pins.toml",
        "buildrules-docs-.pins.toml",
        "buildrules-docs-0.0.7.pins",
        "buildrules-docs-0.0.7.toml",
        "buildrules-cli-0.0.7-linux-x86_64.tar.gz",
        "docs-docblocks-0.0.7-linux-x86_64",
        "buildrules-docs-browser-0.0.7-other.js", // a browser file outside the set
        "buildrules-docs-browser-0.0.7-copy.js.sigstore.json",
        "buildrules-docs-browser-0.0.7copy.js", // no dash before the file
        "buildrules-docs-browser-v0.0.7-copy.js",
        "buildrules-docs-browser-0.0-docs-menu.js",
        "buildrules-docs-browser--copy.js",
        "buildrules-docs-browser-copy.js",
        "buildrules-docs-browser-0.0.7-copy.js-linux-x86_64",
    };
    for (bad) |name| try t.expect(parse(name) == null);
    const good = parse("buildrules-docs-docblocks-10.20.30-macos-arm64").?.exe;
    try t.expectEqualStrings("10.20.30", good.version);
    try t.expectEqualStrings("macos-arm64", good.target);
    // the target is the longest suffix the name has: linux-aarch64 is not read as a version of another target
    try t.expectEqualStrings("linux-aarch64", parse("buildrules-docs-docblocks-1.2.3-linux-aarch64").?.exe.target);
    const js = parse("buildrules-docs-browser-10.20.30-docs-menu.js").?.browser;
    try t.expectEqualStrings("10.20.30", js.version);
    try t.expectEqualStrings("docs-menu.js", js.file);
}

test "goodVersion: MAJOR.MINOR.PATCH of digits, no leading zero, nothing else" {
    try t.expect(goodVersion("0.0.1"));
    try t.expect(goodVersion("12.0.345"));
    for ([_][]const u8{ "", "1", "1.2", "1.2.3.400", "v1.2.3", "01.2.3", "1.02.3", "1.2.03", "1..3", "1.2.", ".1.2", "1.2.x", "-1.2.3", "1.2.3-rc1", "1.2.3 ", "1.2.1234567890" }) |bad| {
        try t.expect(!goodVersion(bad));
    }
}

test "headerProblem: each target's executable passes under its own name, and a header of another target, a dynamic ELF, a script or nothing is refused" {
    // The defect: the arm64 program shipped under the x86_64 name, a glibc build, or an empty file.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (binhdr.targets) |tg| {
        const name = try exeName(a, tools[0], "0.0.7", tg);
        try t.expect(headerProblem(name, try exeOf(a, tg, "x")) == null);
        for (binhdr.targets) |other| {
            if (std.mem.eql(u8, other, tg)) continue;
            try t.expect(headerProblem(name, try exeOf(a, other, "x")) != null);
        }
        try t.expect(headerProblem(name, "echo a line of text and not an executable of any target at all, however long the line is, a script in all but its first line\n") != null);
        try t.expect(headerProblem(name, "") != null);
    }
    const linux = try exeName(a, tools[0], "0.0.7", "linux-x86_64");
    const dynamic = try elfBytes(a, 62, 3, "x");
    try t.expect(std.mem.indexOf(u8, headerProblem(linux, dynamic).?, "dynamic loader") != null);
    // the pins file has no header to check, and a name that is no docs asset is refused
    try t.expect(headerProblem("buildrules-docs-0.0.7.pins.toml", "anything") == null);
    try t.expectEqualStrings("not the name of a docs asset", headerProblem("buildrules-docs-other-0.0.7-linux-x86_64", try exeOf(a, "linux-x86_64", "x")).?);
    // a browser module is any UTF-8 text; an empty file or bytes that are not UTF-8 (a Mach-O executable under its name) are refused
    const js = try browserName(a, "0.0.7", browser[0]);
    try t.expect(headerProblem(js, "export {};\n") == null);
    try t.expectEqualStrings("an empty browser module", headerProblem(js, "").?);
    try t.expectEqualStrings("a browser module that is not UTF-8", headerProblem(js, "export {};\n\xff\n").?);
    try t.expectEqualStrings("a browser module that is not UTF-8", headerProblem(js, try exeOf(a, "macos-arm64", "x")).?);
}

/// The pins text of `files`, written out by the test's own template (so the format is stated twice, here and in `pinsText`).
fn expectedPins(a: std.mem.Allocator, v: []const u8, files: []const File) ![]u8 {
    var out = std.ArrayList(u8).empty;
    try out.print(a, "# The docs tools of buildrules {s}, each pinned by its sha256 and size: a tool for every release target, a browser module once. Copy the tables into your pins.toml.\n", .{v});
    for (tools) |tool| {
        try out.print(a, "\n[{s}]\nversion = \"{s}\"\nurl = \"https://github.com/komira-ai/buildrules/releases/download/v{{version}}/buildrules-docs-{s}-{{version}}-{{platform}}\"\n", .{ tool, v, tool });
        for ([_][]const u8{ "linux-aarch64", "linux-x86_64", "macos-arm64" }) |tg| {
            const f = bytesOf(files, try exeName(a, tool, v, tg)).?;
            var digest: [32]u8 = undefined;
            std.crypto.hash.sha2.Sha256.hash(f, &digest, .{});
            try out.print(a, "\n[{s}.platform.{s}]\nsha256 = \"{s}\"\nsize = {d}\n", .{ tool, tg, std.fmt.bytesToHex(digest, .lower), f.len });
        }
    }
    for ([_][2][]const u8{ .{ "browser_copy", "copy.js" }, .{ "browser_docs_menu", "docs-menu.js" } }) |pf| {
        try out.print(a, "\n[{s}]\nversion = \"{s}\"\nurl = \"https://github.com/komira-ai/buildrules/releases/download/v{{version}}/buildrules-docs-browser-{{version}}-{s}\"\n", .{ pf[0], v, pf[1] });
        const f = bytesOf(files, try browserName(a, v, pf[1])).?;
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(f, &digest, .{});
        try out.print(a, "\n[{s}.platform.any]\nsha256 = \"{s}\"\nsize = {d}\n", .{ pf[0], std.fmt.bytesToHex(digest, .lower), f.len });
    }
    return out.items;
}

test "pinsText: the header comment, then a table per tool and one per target in name order, with each executable's sha256 and size" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try executables(a, "0.0.7");
    const text = try pinsText(a, "0.0.7", files);
    try t.expectEqualStrings(try expectedPins(a, "0.0.7", files), text);
    try t.expect(std.mem.startsWith(u8, text, "# The docs tools of buildrules 0.0.7, each pinned by its sha256 and size: a tool for every release target, a browser module once. Copy the tables into your pins.toml.\n\n[" ++ tools[0] ++ "]\nversion = \"0.0.7\"\nurl = \"https://github.com/komira-ai/buildrules/releases/download/v{version}/buildrules-docs-" ++ tools[0] ++ "-{version}-{platform}\"\n\n[" ++ tools[0] ++ ".platform.linux-aarch64]\nsha256 = \""));
    try t.expect(std.mem.endsWith(u8, text, "\n") and !std.mem.endsWith(u8, text, "\n\n"));
    try t.expect(std.mem.indexOf(u8, text, "linux-aarch64]").? < std.mem.indexOf(u8, text, "linux-x86_64]").?);
    try t.expect(std.mem.indexOf(u8, text, "linux-x86_64]").? < std.mem.indexOf(u8, text, "macos-arm64]").?);
    try t.expectEqual(tools.len + browser.len, std.mem.count(u8, text, "\nversion = "));
    try t.expectEqual(tools.len * binhdr.targets.len + browser.len, std.mem.count(u8, text, "\nsha256 = "));
    try t.expectEqual(browser.len, std.mem.count(u8, text, ".platform.any]\n"));
    try t.expect(std.mem.indexOf(u8, text, "\n[browser_docs_menu.platform.any]\nsha256 = \"").? > std.mem.indexOf(u8, text, "\n[browser_copy.platform.any]\n").?);
    // the order of the files given does not matter
    const reversed = try a.dupe(File, files);
    std.mem.reverse(File, reversed);
    try t.expectEqualStrings(text, try pinsText(a, "0.0.7", reversed));
}

test "pinsText changes with any one executable's bytes, and with the version" {
    // The defect: a pins file that does not follow the executables, so a consumer's pin refuses (or, worse, accepts) the wrong file.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try executables(a, "0.0.7");
    const text = try pinsText(a, "0.0.7", files);
    for (files, 0..) |_, i| {
        const changed = try a.dupe(File, files);
        changed[i].bytes = try std.mem.concat(a, u8, &.{ files[i].bytes, "!" });
        try t.expect(!std.mem.eql(u8, text, try pinsText(a, "0.0.7", changed)));
    }
    const other = try executables(a, "0.0.8");
    const other_text = try pinsText(a, "0.0.8", other);
    try t.expect(!std.mem.eql(u8, text, other_text));
    try t.expect(std.mem.indexOf(u8, other_text, "version = \"0.0.8\"") != null);
}

test "pinsText refuses a missing executable, one of another version, and a version that is not MAJOR.MINOR.PATCH" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try executables(a, "0.0.7");
    for (0..files.len) |i| {
        const fewer = try std.mem.concat(a, File, &.{ files[0..i], files[i + 1 ..] });
        try t.expectError(error.MissingDocsFile, pinsText(a, "0.0.7", fewer));
    }
    try t.expectError(error.MissingDocsFile, pinsText(a, "0.0.7", try executables(a, "0.0.6")));
    try t.expectError(error.MissingDocsFile, pinsText(a, "0.0.7", &[_]File{}));
    for ([_][]const u8{ "", "v0.0.7", "0.0", "0.0.7-rc1" }) |bad| try t.expectError(error.BadVersion, pinsText(a, bad, files));
}

const Step = enum { expected_names, pins_text, pins_name };

fn attempt(x: std.mem.Allocator, step: Step, files: []const File) !void {
    switch (step) {
        .expected_names => _ = try expectedNames(x, "0.0.7"),
        .pins_text => _ = try pinsText(x, "0.0.7", files),
        .pins_name => _ = try pinsName(x, "0.0.7"),
    }
}

test "out of memory: the names and the pins text fail at each allocation, and never succeed after one failed" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try executables(a, "0.0.7");
    for ([_]Step{ .expected_names, .pins_text, .pins_name }) |step| {
        var i: usize = 0;
        while (true) : (i += 1) {
            var fa = t.FailingAllocator.init(a, .{ .fail_index = i });
            // the step fails with OutOfMemory exactly when the allocator failed it, and when it did not fail, every allocation of the step had been tried
            const failed = if (attempt(fa.allocator(), step, files)) |_| false else |e| if (e == error.OutOfMemory) true else return e;
            try t.expectEqual(fa.has_induced_failure, failed);
            if (!failed) break;
        }
    }
}
