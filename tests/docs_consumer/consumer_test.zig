// SPDX-License-Identifier: Apache-2.0
//! docs_consumer//:consumer_fixture_pins_docblocks_and_builds_docs_check: the fixture repository pins the docs tools of a release in its own pins
//! file and builds its docs check with the docblocks pinned there (README.md).
//!
//! pins.toml must be exactly what the release tool writes as `buildrules-docs-<V>.pins.toml` (tools/release/docs.zig, `pinsText`) for the docs tools
//! this commit builds for every release target and the browser modules it builds, at the version `<V>` pins.toml states: the sha256 and size of
//! each are those of the release's asset, since a docs tool carries no version stamp. When they differ, the test prints the text pins.toml must hold. The test gets its inputs
//! in its writable directory BUILDRULES_TEST_WORK (`data` in the BUCK file).
const std = @import("std");
const docs = @import("docs");
const binhdr = @import("binhdr");
const t = std.testing;
const Allocator = std.mem.Allocator;

const File = struct { name: []const u8, bytes: []const u8 };

fn read(a: Allocator, parts: []const []const u8) ![]u8 {
    const root = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    const path = try std.fs.path.join(a, try std.mem.concat(a, []const u8, &.{ &.{root}, parts }));
    return std.fs.cwd().readFileAlloc(a, path, 1 << 28);
}

/// The value of the first `version = "<V>"` line of `pins`; null when it has none.
pub fn pinnedVersion(pins: []const u8) ?[]const u8 {
    const key = "\nversion = \"";
    const at = std.mem.indexOf(u8, pins, key) orelse return null;
    const rest = pins[at + key.len ..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return null;
    return rest[0..end];
}

test "consumer_fixture_pins_docblocks_and_builds_docs_check" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pins = try read(a, &.{"pins.toml"});
    const v = pinnedVersion(pins) orelse {
        std.debug.print("tests/docs_consumer/pins.toml has no `version = \"...\"` line\n", .{});
        return error.NoVersion;
    };

    var files = std.ArrayList(File).empty;
    for (docs.tools) |tool| {
        for (binhdr.targets) |target| {
            const bytes = try read(a, &.{ "release_binaries", target, tool });
            try files.append(a, .{ .name = try docs.exeName(a, tool, v, target), .bytes = bytes });
        }
    }
    for (docs.browser) |file| {
        try files.append(a, .{ .name = try docs.browserName(a, v, file), .bytes = try read(a, &.{ "release_binaries", "browser", file }) });
    }
    const want = try docs.pinsText(a, v, files.items);
    if (!std.mem.eql(u8, pins, want)) {
        std.debug.print("tests/docs_consumer/pins.toml does not pin the docs tools this commit builds; at version {s} it is:\n{s}", .{ v, want });
        return error.StalePins;
    }

    // The docblocks :docs_check ran is the linux-x86_64 file whose sha256 and size pins.toml states.
    const ran = try read(a, &.{"docblocks"});
    try t.expectEqualSlices(u8, try read(a, &.{ "release_binaries", "linux-x86_64", "docblocks" }), ran);
    // And it ran: the docs check's output is the report of no refusal.
    try t.expectEqualStrings("{\"refusals\":[]}\n", try read(a, &.{"docs_check.json"}));
}

test "pinnedVersion: the first version line, or none" {
    try t.expectEqualStrings("0.0.0", pinnedVersion("# x\n\n[docblocks]\nversion = \"0.0.0\"\nurl = \"u\"\n").?);
    try t.expectEqual(@as(?[]const u8, null), pinnedVersion("[docblocks]\nurl = \"u\"\n"));
    try t.expectEqual(@as(?[]const u8, null), pinnedVersion("[docblocks]\nversion = \"0.0.0\n"));
}
