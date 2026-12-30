//! Unit tests of `--source-digest` of prebuilt_unpack.zig, run by //rules/mojo:prebuilt_unpack_unit (prebuilt_unpack_test.zig imports this file)
//! (rules/mojo/pack.bzl, `mojo_conda_holds(source_digest = ...)`), on a `.conda` built in memory (prebuilt_unpack_fixture.zig).
//!
//! What is held:
//!   - the `source_sha256` the package's `.mopm.json` records is mopm's digest of exactly the files given (a line `<sha256> <path>\n` per file, sorted by
//!     path), whatever the order they are given in; the expected digest is written out here from the line format, not computed by the code under test;
//!   - a recorded digest of other bytes, of one file fewer or one more, is refused naming the recorded and the expected digest, and nothing is written;
//!   - a `.mopm.json` that is missing, not JSON, not an object, or whose `source_sha256` is absent or not text is refused, and so is a file not there;
//!   - the command line: a path that is empty, absolute or not plain names, a missing file, or a path named twice, is refused;
//!   - every allocation failing in turn is an error, and every refusal stays one when its wording cannot be allocated.
const std = @import("std");
const U = @import("prebuilt_unpack.zig");
const F = @import("prebuilt_unpack_fixture.zig");
const t = std.testing;
const absent = F.absent;
const conda = F.conda;
const m1 = F.m1;
const read = F.read;
const runWith = F.runWith;
const sha = F.sha;
const sweepError = F.sweepError;

const manifest = "[package]\nname = \"p\"\n";
const input = "hello from an input\n";
const meta = "lib/mojo/p.mopm.json";

/// mopm's digest of the manifest at `mopm.toml` and the input at `greeting.txt`, spelled out: the two lines in the order of their paths.
fn digestOf(a: std.mem.Allocator, input_bytes: []const u8) ![64]u8 {
    return sha(try std.fmt.allocPrint(a, "{s} greeting.txt\n{s} mopm.toml\n", .{ sha(input_bytes), sha(manifest) }));
}

fn packageWith(a: std.mem.Allocator, mopm_json: []const u8) ![]u8 {
    return conda(a, &.{ .{ .name = "lib/mojo/p.mojoc", .body = m1 }, .{ .name = meta, .body = mopm_json } });
}

fn recording(a: std.mem.Allocator, digest: []const u8) ![]u8 {
    return std.fmt.allocPrint(a, "{{\"name\":\"p\",\"source_sha256\":\"{s}\"}}", .{digest});
}

fn files(dir: std.fs.Dir) !void {
    try dir.writeFile(.{ .sub_path = "mopm.toml", .data = manifest });
    try dir.writeFile(.{ .sub_path = "greeting.txt", .data = input });
    try dir.writeFile(.{ .sub_path = "edited.txt", .data = input ++ "#" });
}

test "run --source-digest: the recorded source_sha256 is mopm's digest of exactly the files given, in any order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try files(tmp.dir);
    const c = try packageWith(a, try recording(a, &try digestOf(a, input)));
    try t.expect((try runWith(a, tmp.dir, c, &.{ "--source-digest", "mopm.toml=mopm.toml", "--source-digest", "greeting.txt=greeting.txt" })).err == null);
    try t.expectEqualStrings(m1, try read(a, tmp.dir, "out.mojoc"));
    try tmp.dir.deleteFile("out.mojoc");
    try t.expect((try runWith(a, tmp.dir, c, &.{ "--source-digest", "greeting.txt=greeting.txt", "--source-digest", "mopm.toml=mopm.toml" })).err == null);
    // The digest is the function of the file's bytes, read from the caller's copy: the package of the edited input records another digest, and holds to it.
    const edited = try packageWith(a, try recording(a, &try digestOf(a, input ++ "#")));
    try t.expect(!std.mem.eql(u8, &try digestOf(a, input), &try digestOf(a, input ++ "#")));
    try t.expect((try runWith(a, tmp.dir, edited, &.{ "--source-digest", "mopm.toml=mopm.toml", "--source-digest", "greeting.txt=edited.txt" })).err == null);
}

test "run --source-digest: a digest of other bytes, of a file fewer or one more, is refused naming both digests, writing nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try files(tmp.dir);
    const recorded = try digestOf(a, input);
    const c = try packageWith(a, try recording(a, &recorded));
    const other = try runWith(a, tmp.dir, c, &.{ "--source-digest", "mopm.toml=mopm.toml", "--source-digest", "greeting.txt=edited.txt" });
    try t.expect(other.err.? == error.SourceDigestMismatch);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "p.conda: " ++ meta ++ " records source_sha256 {s}; the digest of mopm.toml, greeting.txt is {s}", .{ recorded, try digestOf(a, input ++ "#") }), other.why);
    const fewer = try runWith(a, tmp.dir, c, &.{ "--source-digest", "mopm.toml=mopm.toml" });
    try t.expect(fewer.err.? == error.SourceDigestMismatch);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "p.conda: " ++ meta ++ " records source_sha256 {s}; the digest of mopm.toml is {s}", .{ recorded, sha(try std.fmt.allocPrint(a, "{s} mopm.toml\n", .{sha(manifest)})) }), fewer.why);
    const more = try runWith(a, tmp.dir, c, &.{ "--source-digest", "mopm.toml=mopm.toml", "--source-digest", "greeting.txt=greeting.txt", "--source-digest", "src/p/x.mojo=edited.txt" });
    try t.expect(more.err.? == error.SourceDigestMismatch);
    const gone = try runWith(a, tmp.dir, c, &.{ "--source-digest", "mopm.toml=mopm.toml", "--source-digest", "greeting.txt=missing.txt" });
    try t.expect(gone.err.? == error.FileNotFound);
    try t.expectEqualStrings("cannot read missing.txt: FileNotFound", gone.why);
    try t.expect(absent(tmp.dir, "out.mojoc"));
}

test "run --source-digest: a .mopm.json that is missing, not JSON, not an object, or without source_sha256 as text is refused, writing nothing" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try files(tmp.dir);
    const args = [_][]const u8{ "--source-digest", "mopm.toml=mopm.toml" };
    for ([_][]const u8{ "not json", "[\"source_sha256\"]", "{\"name\":\"p\"}", "{\"source_sha256\":64}" }) |body| {
        const r = try runWith(a, tmp.dir, try packageWith(a, body), &args);
        try t.expect(r.err.? == error.NoSourceDigest);
        try t.expectEqualStrings("p.conda: " ++ meta ++ " records no source_sha256", r.why);
    }
    const none = try runWith(a, tmp.dir, try conda(a, &.{.{ .name = "lib/mojo/p.mojoc", .body = m1 }}), &args);
    try t.expect(none.err.? == error.NoMember);
    try t.expectEqualStrings("p.conda: " ++ meta ++ ": NoMember", none.why);
    try t.expect(absent(tmp.dir, "out.mojoc"));
}

test "the command line: --source-digest needs a path of plain relative names, a file, and each path once" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var why: []const u8 = "";
    for ([_][]const u8{ "mopm.toml", "=f", "mopm.toml=" }) |arg| {
        try t.expectError(error.BadSourceDigest, U.parseArgs(a, &.{ "p.conda", "p", "o", "--source-digest", arg }, &why));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "--source-digest {s}: expected <path>=<file>", .{arg}), why);
    }
    for ([_][]const u8{ "/x=f", "a//b=f", "./x=f", "../x=f", "a/=f" }) |arg| {
        try t.expectError(error.BadSourceDigest, U.parseArgs(a, &.{ "p.conda", "p", "o", "--source-digest", arg }, &why));
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "--source-digest {s}: the path must be relative, of plain names", .{arg}), why);
    }
    try t.expectError(error.BadSourceDigest, U.parseArgs(a, &.{ "p.conda", "p", "o", "--source-digest", "a/x=f", "--source-digest", "a/x=g" }, &why));
    try t.expectEqualStrings("--source-digest names a/x twice", why);
    try t.expectError(error.BadUsage, U.parseArgs(a, &.{ "p.conda", "p", "o", "--source-digest" }, &why));
    const ok = try U.parseArgs(a, &.{ "p.conda", "p", "o", "--source-digest", "protos/a.proto=dir/a=1.proto", "--source-digest", "mopm.toml=m" }, &why);
    try t.expectEqual(@as(usize, 2), ok.digested.len);
    try t.expectEqualStrings("protos/a.proto", ok.digested[0].path);
    try t.expectEqualStrings("dir/a=1.proto", ok.digested[0].file);
    try t.expectEqualStrings("mopm.toml", ok.digested[1].path);
}

test "run --source-digest: every allocation failing in turn is an error, and every refusal stays one when its wording cannot be allocated" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try files(tmp.dir);
    try tmp.dir.writeFile(.{ .sub_path = "p.conda", .data = try packageWith(a, try recording(a, &try digestOf(a, input))) });
    try tmp.dir.writeFile(.{ .sub_path = "bare.conda", .data = try packageWith(a, "{}") });
    const args = [_][]const u8{ "p.conda", "p", "out.mojoc", "--source-digest", "mopm.toml=mopm.toml", "--source-digest", "greeting.txt=greeting.txt" };
    var i: usize = 0;
    while (i < 1000) : (i += 1) {
        var inner = std.heap.ArenaAllocator.init(t.allocator);
        defer inner.deinit();
        var fa = t.FailingAllocator.init(inner.allocator(), .{ .fail_index = i });
        var why: []const u8 = "";
        if (U.run(fa.allocator(), tmp.dir, &args, &why)) |_| {
            try t.expect(!fa.has_induced_failure);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    } else return error.SweepDidNotEnd;
    try sweepError(tmp.dir, &.{ "p.conda", "p", "o.mojoc", "--source-digest", "x" }, error.BadSourceDigest);
    try sweepError(tmp.dir, &.{ "p.conda", "p", "o.mojoc", "--source-digest", "../x=f" }, error.BadSourceDigest);
    try sweepError(tmp.dir, &.{ "p.conda", "p", "o.mojoc", "--source-digest", "x=f", "--source-digest", "x=g" }, error.BadSourceDigest);
    try sweepError(tmp.dir, &.{ "p.conda", "p", "o.mojoc", "--source-digest", "mopm.toml=missing.txt" }, error.FileNotFound);
    try sweepError(tmp.dir, &.{ "p.conda", "p", "o.mojoc", "--source-digest", "mopm.toml=mopm.toml", "--source-digest", "greeting.txt=edited.txt" }, error.SourceDigestMismatch);
    try sweepError(tmp.dir, &.{ "bare.conda", "p", "o.mojoc", "--source-digest", "mopm.toml=mopm.toml" }, error.NoSourceDigest);
    try sweepError(tmp.dir, &.{ "p.conda", "q", "o.mojoc", "--source-digest", "mopm.toml=mopm.toml" }, error.NoMember);
}
