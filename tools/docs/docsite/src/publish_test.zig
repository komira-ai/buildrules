//! publish.zig and publish_script.zig: the bundle of a site (its files under site/, manifest.tsv in the order of the paths, the script,
//! executable), the same bytes from two runs at two paths, each refusal with nothing written, a file that cannot be read and each part
//! of the bundle that cannot be written, and every allocation failing; and the scans of the script's text, never_uses_force_flag and
//! no_secret_or_endpoint_in_script, each with the text it must refuse. What the script does when it runs is publish_bash_test.zig's.

const std = @import("std");
const publish = @import("publish.zig");
const script = @import("publish_script.zig");
const t = std.testing;

/// A small site: a page, its raw twin, a style sheet under its hash, and an empty file whose name has a byte of every kind allowed.
const site = [_][2][]const u8{
    .{ "index.html", "<h1>A</h1>\n" },
    .{ "docs/a.md", "# A\n" },
    .{ "assets/0123abcd/site.css", "body{}\n" },
    .{ "A_b~c-1.txt", "" },
};

/// Its manifest, written by hand: the sizes counted and the digests from `sha256sum` of each file's bytes.
const site_manifest =
    "A_b~c-1.txt\t0\te3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855\n" ++
    "assets/0123abcd/site.css\t7\t2708d73bf31c36cdfa1aa466551ed101017280fa546caba4473cfef6e92a93b5\n" ++
    "docs/a.md\t4\taa1237b773c38dbddef583c4868aaea7a44c5237ea7923aecca5513764b42d80\n" ++
    "index.html\t11\t8383e8b86eca6525672857be2e6d22dd1d070e1df89e469b9460a18ca32cbaad\n";

fn writeSite(dir: std.fs.Dir, root: []const u8, entries: []const [2][]const u8) !void {
    try dir.makePath(root);
    var r = try dir.openDir(root, .{});
    defer r.close();
    for (entries) |f| {
        if (std.fs.path.dirname(f[0])) |d| try r.makePath(d);
        try r.writeFile(.{ .sub_path = f[0], .data = f[1] });
    }
}

/// publish.write of the site in `dist` into `out` (made when not there), both under `dir`, for the site `demo`.
fn bundle(alloc: std.mem.Allocator, dir: std.fs.Dir, dist: []const u8, out: []const u8) !publish.Outcome {
    var d = try dir.openDir(dist, .{ .iterate = true });
    defer d.close();
    var o = try dir.makeOpenPath(out, .{});
    defer o.close();
    return publish.write(alloc, d, dist, o, out, "demo");
}

/// Every file under `root` of `dir`, path and bytes, in the order of the paths.
fn files(a: std.mem.Allocator, dir: std.fs.Dir, root: []const u8) ![]const [2][]const u8 {
    var d = try dir.openDir(root, .{ .iterate = true });
    defer d.close();
    var walker = try d.walk(a);
    defer walker.deinit();
    var out: std.ArrayList([2][]const u8) = .empty;
    while (try walker.next()) |e| {
        if (e.kind != .file) continue;
        try out.append(a, .{ try a.dupe(u8, e.path), try d.readFileAlloc(a, e.path, 1 << 20) });
    }
    std.mem.sort([2][]const u8, out.items, {}, struct {
        fn lt(_: void, x: [2][]const u8, y: [2][]const u8) bool {
            return std.mem.lessThan(u8, x[0], y[0]);
        }
    }.lt);
    return out.items;
}

fn expectEmpty(dir: std.fs.Dir, root: []const u8) !void {
    var d = try dir.openDir(root, .{ .iterate = true });
    defer d.close();
    var it = d.iterate();
    try t.expectEqual(@as(?std.fs.Dir.Entry, null), try it.next());
}

test "manifest_lists_path_size_sha256_in_path_order: the bundle holds the site byte for byte, its manifest and the script" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writeSite(tmp.dir, "dist", &site);
    try t.expectEqual(publish.Outcome.written, try bundle(a, tmp.dir, "dist", "out"));
    const got = try files(a, tmp.dir, "out");
    const sh = try script.text(a, "demo");
    const want = [_][2][]const u8{
        .{ "manifest.tsv", site_manifest },
        .{ "publish_demo.sh", sh },
        .{ "site/A_b~c-1.txt", "" },
        .{ "site/assets/0123abcd/site.css", "body{}\n" },
        .{ "site/docs/a.md", "# A\n" },
        .{ "site/index.html", "<h1>A</h1>\n" },
    };
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try t.expectEqualStrings(w[0], g[0]);
        try t.expectEqualStrings(w[1], g[1]);
    }
    // The script is executable (by its owner at least, whatever the umask); the manifest is not.
    try t.expect((try tmp.dir.statFile("out/publish_demo.sh")).mode & 0o100 != 0);
    try t.expectEqual(@as(std.fs.File.Mode, 0), (try tmp.dir.statFile("out/manifest.tsv")).mode & 0o111);
}

test "the script of a site is the template with the site's name in place of each %NAME%" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const sh = try script.text(arena.allocator(), "docs-site_2");
    try t.expectEqual(@as(usize, 0), std.mem.count(u8, sh, "%NAME%"));
    try t.expect(std.mem.count(u8, script.template, "%NAME%") > 0);
    try t.expectEqual(std.mem.count(u8, script.template, "%NAME%"), std.mem.count(u8, sh, "docs-site_2"));
    try t.expectEqual(script.template.len + std.mem.count(u8, script.template, "%NAME%") * ("docs-site_2".len - "%NAME%".len), sh.len);
}

test "deterministic_two_runs_at_two_paths: the same site written in two orders at two paths gives the same bundle" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writeSite(tmp.dir, "one/deep/dist", &site);
    var reversed = site;
    std.mem.reverse([2][]const u8, &reversed);
    try writeSite(tmp.dir, "two", &reversed);
    try t.expectEqual(publish.Outcome.written, try bundle(a, tmp.dir, "one/deep/dist", "x"));
    try t.expectEqual(publish.Outcome.written, try bundle(a, tmp.dir, "two", "y/z"));
    const x = try files(a, tmp.dir, "x");
    const y = try files(a, tmp.dir, "y/z");
    try t.expectEqual(x.len, y.len);
    for (x, y) |p, q| {
        try t.expectEqualStrings(p[0], q[0]);
        try t.expectEqualStrings(p[1], q[1]);
    }
}

test "a path S3 and the script would read otherwise, and a path under _publish/, are refused by name in path order; nothing written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writeSite(tmp.dir, "dist", &.{
        .{ "ok.html", "x" },
        .{ "x+y.txt", "x" },
        .{ "a b.html", "x" },
        .{ "docs/\xc3\xbc.md", "x" },
        .{ "_publish/manifest.tsv", "x" },
        // Beside _publish/, not under it.
        .{ "_publishing.txt", "x" },
    });
    const got = try bundle(a, tmp.dir, "dist", "out");
    const lines = got.refused;
    try t.expectEqual(@as(usize, 4), lines.len);
    try t.expectEqualStrings("publish-reserved: _publish/manifest.tsv: is under _publish/, where the script keeps the live manifest", lines[0]);
    const why = ": holds a byte other than a letter, a digit or ._~-/, which a URL, an S3 key and the script would not read alike";
    try t.expectEqualStrings("publish-path: a b.html" ++ why, lines[1]);
    try t.expectEqualStrings("publish-path: docs/\xc3\xbc.md" ++ why, lines[2]);
    try t.expectEqualStrings("publish-path: x+y.txt" ++ why, lines[3]);
    try expectEmpty(tmp.dir, "out");
}

test "publish-empty: a site of no file, or of directories alone, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.makePath("none");
    try tmp.dir.makePath("dirs/a/b");
    for ([_][]const u8{ "none", "dirs" }) |d| {
        const got = try bundle(a, tmp.dir, d, "out");
        try t.expectEqual(@as(usize, 1), got.refused.len);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "publish-empty: {s} holds no file", .{d}), got.refused[0]);
    }
    try expectEmpty(tmp.dir, "out");
}

test "a file of the site that cannot be read fails, named, before anything is written; a link is read as the file it names" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writeSite(tmp.dir, "dist", &site);
    try tmp.dir.symLink("index.html", "dist/home.html", .{});
    try t.expectEqual(publish.Outcome.written, try bundle(a, tmp.dir, "dist", "linked"));
    try t.expectEqualStrings("<h1>A</h1>\n", try tmp.dir.readFileAlloc(a, "linked/site/home.html", 64));
    try tmp.dir.symLink("nowhere", "dist/docs/gone.md", .{});
    try t.expectEqualStrings("cannot read dist/docs/gone.md: FileNotFound", (try bundle(a, tmp.dir, "dist", "out")).failed);
    try expectEmpty(tmp.dir, "out");
}

/// A way the bundle cannot be written, made in `out` before the run, and the message it fails with.
const Blocked = struct { make: []const u8, file: bool, want: []const u8 };

const blocked = [_]Blocked{
    .{ .make = "site", .file = true, .want = "cannot write out/site/A_b~c-1.txt: NotDir" },
    .{ .make = "site/index.html", .file = false, .want = "cannot write out/site/index.html: IsDir" },
    .{ .make = "manifest.tsv", .file = false, .want = "cannot write out/manifest.tsv: IsDir" },
    .{ .make = "publish_demo.sh", .file = false, .want = "cannot write out/publish_demo.sh: IsDir" },
};

test "each part of the bundle that cannot be written fails, named" {
    for (blocked) |b| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var tmp = t.tmpDir(.{});
        defer tmp.cleanup();
        try writeSite(tmp.dir, "dist", &site);
        var buf: [64]u8 = undefined;
        if (b.file) {
            try tmp.dir.makePath("out");
            try tmp.dir.writeFile(.{ .sub_path = try std.fmt.bufPrint(&buf, "out/{s}", .{b.make}), .data = "" });
        } else try tmp.dir.makePath(try std.fmt.bufPrint(&buf, "out/{s}", .{b.make}));
        try t.expectEqualStrings(b.want, (try bundle(arena.allocator(), tmp.dir, "dist", "out")).failed);
    }
}

/// Every allocation of publish.write of `dist` into `out` that fails is returned as OutOfMemory, whether or not a buffer can grow in
/// place, and the run that fails none gives `want`'s tag.
fn everyAllocationFails(dir: std.fs.Dir, dist: []const u8, out: []const u8, want: std.meta.Tag(publish.Outcome)) !void {
    for ([_]usize{ std.math.maxInt(usize), 0 }) |resize_fail| {
        var n: usize = 0;
        while (true) : (n += 1) {
            var arena = std.heap.ArenaAllocator.init(t.allocator);
            defer arena.deinit();
            var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n, .resize_fail_index = resize_fail });
            if (bundle(failing.allocator(), dir, dist, out)) |got| {
                try t.expect(!failing.has_induced_failure);
                try t.expectEqual(want, std.meta.activeTag(got));
                break;
            } else |err| try t.expectEqual(error.OutOfMemory, err);
        }
    }
}

test "every allocation that fails is returned as OutOfMemory: a bundle written, refused, unreadable and unwritable" {
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    try writeSite(tmp.dir, "dist", &site);
    try everyAllocationFails(tmp.dir, "dist", "out", .written);
    try writeSite(tmp.dir, "bad", &.{ .{ "a b.html", "x" }, .{ "_publish/x", "x" }, .{ "ok.html", "x" } });
    try everyAllocationFails(tmp.dir, "bad", "out-bad", .refused);
    try tmp.dir.makePath("empty/a");
    try everyAllocationFails(tmp.dir, "empty", "out-empty", .refused);
    try writeSite(tmp.dir, "gone", &site);
    try tmp.dir.symLink("nowhere", "gone/docs/gone.md", .{});
    try everyAllocationFails(tmp.dir, "gone", "out-gone", .failed);
    for (blocked, 0..) |b, i| {
        var name: [32]u8 = undefined;
        const out = try std.fmt.bufPrint(&name, "blocked-{d}", .{i});
        var path: [64]u8 = undefined;
        if (b.file) {
            try tmp.dir.makePath(out);
            try tmp.dir.writeFile(.{ .sub_path = try std.fmt.bufPrint(&path, "{s}/{s}", .{ out, b.make }), .data = "" });
        } else try tmp.dir.makePath(try std.fmt.bufPrint(&path, "{s}/{s}", .{ out, b.make }));
        try everyAllocationFails(tmp.dir, "dist", out, .failed);
    }
}

// ---- the scans of the script's text --------------------------------------------------------------------------------------------

/// What never_uses_force_flag refuses in a script: a flag that forces, deletes more than one object, or skips a check, anywhere; and
/// the word `-f` on a line that runs the AWS command line.
const forcing_flags = [_][]const u8{ "--force", "--recursive", "--delete", "--exclude", "--no-verify", "--overwrite", " sync ", "rm -" };

/// Each forcing flag `text` holds, in the order of `forcing_flags`, then `-f` once for each line of the AWS command line that has it.
fn forcing(a: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    for (forcing_flags) |f| {
        if (std.mem.indexOf(u8, text, f) != null) try found.append(a, f);
    }
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        if (std.mem.indexOf(u8, line, "\"$aws\"") == null) continue;
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        while (words.next()) |w| {
            if (std.mem.eql(u8, w, "-f")) try found.append(a, "-f");
        }
    }
    return found.items;
}

/// What no_secret_or_endpoint_in_script refuses, the case of letters ignored: an endpoint, a profile or a region, a URL of a host, a
/// key or anything that names one, and the variables of credentials.
const secret_words = [_][]const u8{ "amazonaws", "--endpoint", "--profile", "--region", "http://", "https://", "akia", "asia", "aws_", "secret", "token", "password", "-----begin" };

/// Each secret word `text` holds; then each `s3://` not followed by `$bucket` (or `BUCKET`, in the comment), and each
/// `--distribution-id` not followed by `"$distribution"`: a bucket or a distribution written into the script.
fn secrets(a: std.mem.Allocator, text: []const u8) ![]const []const u8 {
    var found: std.ArrayList([]const u8) = .empty;
    const lower = try std.ascii.allocLowerString(a, text);
    for (secret_words) |w| {
        if (std.mem.indexOf(u8, lower, w) != null) try found.append(a, w);
    }
    var at: usize = 0;
    while (std.mem.indexOfPos(u8, text, at, "s3://")) |i| {
        const rest = text[i + "s3://".len ..];
        if (!std.mem.startsWith(u8, rest, "$bucket") and !std.mem.startsWith(u8, rest, "BUCKET")) try found.append(a, "s3://");
        at = i + 1;
    }
    at = 0;
    while (std.mem.indexOfPos(u8, text, at, "--distribution-id")) |i| {
        if (!std.mem.startsWith(u8, text[i + "--distribution-id".len ..], " \"$distribution\"")) try found.append(a, "--distribution-id");
        at = i + 1;
    }
    return found.items;
}

fn expectFound(want: []const []const u8, got: []const []const u8) !void {
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| try t.expectEqualStrings(w, g);
}

test "never_uses_force_flag: the script passes no flag that forces, deletes in bulk or skips a check" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sh = try script.text(a, "demo");
    try expectFound(&.{}, try forcing(a, sh));
    // The scan finds each of them added to the script, and `-f` only where it is given to the AWS command line (the script's own
    // `[[ -f $target ]]` is a test of a file, not a flag).
    try t.expect(std.mem.indexOf(u8, sh, "[[ ! -f $target") != null);
    for (forcing_flags) |f| {
        try expectFound(&.{f}, try forcing(a, try std.mem.concat(a, u8, &.{ sh, "x", f, "x\n" })));
    }
    try expectFound(&.{"-f"}, try forcing(a, try std.mem.concat(a, u8, &.{ sh, "  \"$aws\" s3 cp -f a b\n" })));
    try expectFound(&.{}, try forcing(a, try std.mem.concat(a, u8, &.{ sh, "  \"$aws\" s3 cp a-f b\n" })));
}

test "no_secret_or_endpoint_in_script: the script names no endpoint, key, credential, bucket or distribution" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sh = try script.text(a, "demo");
    try expectFound(&.{}, try secrets(a, sh));
    for (secret_words) |w| {
        const upper = try std.ascii.allocUpperString(a, w);
        try expectFound(&.{w}, try secrets(a, try std.mem.concat(a, u8, &.{ sh, "# ", upper, "\n" })));
    }
    try expectFound(&.{"s3://"}, try secrets(a, try std.mem.concat(a, u8, &.{ sh, "\"$aws\" s3 cp x s3://site-bucket/x\n" })));
    try expectFound(&.{"--distribution-id"}, try secrets(a, try std.mem.concat(a, u8, &.{ sh, "--distribution-id E2ABC\n" })));
}
