//! A Mac job's run (`run --macos-job`, run.zig) and its package, a release's tar archive (tarball.zig), on the scripted platform (testkit.zig): the
//! account it must be (macOS, not root, a home with no earlier run), the fresh root it makes, what it puts there, and every message, exactly.

const std = @import("std");
const run = @import("run.zig");
const tarball = @import("tarball.zig");
const debkit = @import("debkit");
const kit = @import("testkit.zig");
const t = std.testing;

const P = "blackbox_run: run: ";

/// The line a Mac job's run says first, for case `c`.
fn jobLine(c: *kit.Case) []const u8 {
    return std.fmt.allocPrint(c.a, P ++ "a macOS job, as uid 501, its home {s} holding no earlier black-box run\n", .{c.path("home")}) catch @panic("oom");
}

fn exists(c: *kit.Case, rel: []const u8) bool {
    c.tmp.dir.access(rel, .{}) catch return false;
    return true;
}

test "a Mac job's run passes: the archive is unpacked onto a fresh root it makes, the home is marked, and the driver runs with the root" {
    var c = try kit.macCase();
    defer c.deinit();
    try t.expectEqual(@as(u8, 0), try run.run(c.a, c.io(), kit.macArgs(&c, &.{})));
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a, "/d/drv {s}", .{c.path("macroot")}), c.plat.ran.?);
    try t.expectEqualStrings("#!svc\n", c.plat.service.?);
    try t.expectEqualStrings("L", try c.tmp.dir.readFileAlloc(c.a, "macroot/rel-1.0/LICENSE", 10));
    try t.expectEqualStrings(c.path("home"), c.plat.home.?);
    try t.expect(exists(&c, "home/" ++ run.marker));
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a, "{s}" ++ P ++ "passed: 1 package(s) put onto {s}, and the driver exited 0\n", .{ jobLine(&c), c.path("macroot") }), c.stderr());
    try t.expectEqualStrings("", c.stdout());
}

test "a plain tar and a pinned archive pass too; the archive is told by its bytes, not its name" {
    var c = try kit.macCase();
    defer c.deinit();
    const plain = try debkit.tar(c.a, &.{.{ .name = "usr/bin/svc", .mode = 0o755, .data = "plain" }});
    c.put("rel.tar.gz", plain);
    const pin = [_][]const u8{ "--sha256", c.sha256(plain), "--size", try std.fmt.allocPrint(c.a, "{d}", .{plain.len}) };
    try t.expectEqual(@as(u8, 0), try run.run(c.a, c.io(), kit.macArgs(&c, &pin)));
    try t.expectEqualStrings("plain", c.plat.service.?);
}

test "a second run in the same account is not a fresh account's: it fails before anything is read or written, and the driver is not run" {
    var c = try kit.macCase();
    defer c.deinit();
    c.put("home/" ++ run.marker, "");
    try t.expectEqual(@as(u8, 1), try run.run(c.a, c.io(), kit.macArgs(&c, &.{})));
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a, P ++ "the job's account is not a fresh one: its home {s} holds `.blackbox_run`, left by an earlier black-box run\n", .{c.path("home")}), c.stderr());
    try t.expectEqual(@as(?[]const u8, null), c.plat.ran);
    try t.expect(!exists(&c, "macroot"));
}

test "a Mac job that is not on macOS, runs as root, or has no home of its own fails, each with its message, and runs nothing" {
    const Bad = struct { macos: bool = true, euid: u32 = 501, home: ?[]const u8 = null, want: []const u8 };
    const cases = [_]Bad{
        .{ .macos = false, .want = P ++ "`--macos-job`, but this is not macOS: a Mac job's test runs on a farm's Mac\n" },
        .{ .euid = 0, .want = P ++ "`--macos-job`, but this runs as root: a Mac job runs as a fresh account of its own, which is not root\n" },
        .{ .home = "", .want = P ++ "`--macos-job`, but HOME is ``, not an absolute path: a Mac job's account has a home of its own\n" },
        .{ .home = "HOME=home", .want = P ++ "`--macos-job`, but HOME is `home`, not an absolute path: a Mac job's account has a home of its own\n" },
    };
    for (cases) |bad| {
        var c = try kit.macCase();
        defer c.deinit();
        c.macos = bad.macos;
        c.euid = bad.euid;
        if (bad.home) |h| c.environ = try c.a.dupe([]const u8, if (h.len == 0) &[_][]const u8{"A=1"} else &[_][]const u8{h});
        try t.expectEqual(@as(u8, 1), try run.run(c.a, c.io(), kit.macArgs(&c, &.{})));
        try t.expectEqualStrings(bad.want, c.stderr());
        try t.expectEqual(@as(?[]const u8, null), c.plat.ran);
        try t.expect(!exists(&c, "macroot"));
    }
    // A home that is not there.
    var d = try kit.macCase();
    defer d.deinit();
    try d.tmp.dir.deleteTree("home");
    try t.expectEqual(@as(u8, 1), try run.run(d.a, d.io(), kit.macArgs(&d, &.{})));
    try t.expectEqualStrings(try std.fmt.allocPrint(d.a, P ++ "`--macos-job`, but the home {s} cannot be opened: FileNotFound\n", .{d.path("home")}), d.stderr());
}

test "a root that exists is not a fresh one, and a home that cannot be marked fails the run: the driver is not run" {
    var c = try kit.macCase();
    defer c.deinit();
    try c.tmp.dir.makePath("macroot");
    try t.expectEqual(@as(u8, 1), try run.run(c.a, c.io(), kit.macArgs(&c, &.{})));
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a, "{s}" ++ P ++ "the root {s} exists: a Mac job's packages go onto a fresh root, which the run makes\n", .{ jobLine(&c), c.path("macroot") }), c.stderr());
    try t.expectEqual(@as(?[]const u8, null), c.plat.ran);
    // The home was marked before the root was made: the account counts as used, as every package was checked by then.
    try t.expect(exists(&c, "home/" ++ run.marker));

    // The root's parent is not there.
    var p = try kit.macCase();
    defer p.deinit();
    const deep = [_][]const u8{ "--macos-job", "--root", p.path("no/such/root"), "--package", p.path("rel.tar.gz"), "--driver", "/d/drv" };
    try t.expectEqual(@as(u8, 1), try run.run(p.a, p.io(), &deep));
    try t.expectEqualStrings(try std.fmt.allocPrint(p.a, "{s}" ++ P ++ "cannot make the root {s}: FileNotFound\n", .{ jobLine(&p), p.path("no/such/root") }), p.stderr());

    // A mark that is a link to nothing: the check of the home finds no mark, and making the mark (never through a link) fails.
    var m = try kit.macCase();
    defer m.deinit();
    try m.tmp.dir.symLink("nowhere", "home/" ++ run.marker, .{});
    try t.expectEqual(@as(u8, 1), try run.run(m.a, m.io(), kit.macArgs(&m, &.{})));
    try t.expectEqualStrings(try std.fmt.allocPrint(m.a, "{s}" ++ P ++ "cannot mark the home {s} as used (.blackbox_run): PathAlreadyExists\n", .{ jobLine(&m), m.path("home") }), m.stderr());
    try t.expectEqual(@as(?[]const u8, null), m.plat.ran);
    try t.expect(!exists(&m, "macroot"));
}

test "a package that is not a release's tar archive is refused before the home is marked or the root made, each way, naming why" {
    var c = try kit.macCase();
    defer c.deinit();
    const deb_bytes = try debkit.packageOf(c.a, &.{.{ .name = "usr/bin/svc", .data = "x" }});
    const traversal = try debkit.tar(c.a, &.{.{ .name = "../escape", .data = "x" }});
    const cases = [_]struct { bytes: []const u8, why: []const u8 }{
        .{ .bytes = deb_bytes, .why = "it is a Debian package: a Mac job puts a release's tar archive (.tar, .tar.gz or .tar.xz) onto its root, not a .deb" },
        .{ .bytes = "plain text", .why = "it is not a tar archive (.tar, .tar.gz or .tar.xz)" },
        .{ .bytes = "\x1f\x8b not gzip", .why = "the archive cannot be read: Corrupt" },
        .{ .bytes = "\xfd7zXZ\x00 not xz", .why = "the archive cannot be read: Corrupt" },
    };
    for (cases) |case| {
        var d = try kit.macCase();
        defer d.deinit();
        d.put("rel.tar.gz", case.bytes);
        try t.expectEqual(@as(u8, 1), try run.run(d.a, d.io(), kit.macArgs(&d, &.{})));
        try t.expectEqualStrings(try std.fmt.allocPrint(d.a, "{s}" ++ P ++ "the package {s} cannot be put onto {s}: {s}\n", .{ jobLine(&d), d.path("rel.tar.gz"), d.path("macroot"), case.why }), d.stderr());
        try t.expect(!exists(&d, "macroot"));
        try t.expect(!exists(&d, "home/" ++ run.marker));
    }
    // An entry that climbs out of the root is listed, then refused when it is unpacked: the driver is not run.
    c.put("rel.tar.gz", traversal);
    try t.expectEqual(@as(u8, 1), try run.run(c.a, c.io(), kit.macArgs(&c, &.{})));
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a, "{s}" ++ P ++ "the package {s} cannot be put onto {s}: the archive cannot be unpacked: ParentComponent (at the entry `../escape`)\n", .{ jobLine(&c), c.path("rel.tar.gz"), c.path("macroot") }), c.stderr());
    try t.expectEqual(@as(?[]const u8, null), c.plat.ran);
    try t.expect(!exists(&c, "escape"));
}

test "two archives that ship the same path are refused onto the root, naming the path and both" {
    var c = try kit.macCase();
    defer c.deinit();
    c.put("other.tar.gz", kit.archiveOf(c.a, &.{.{ .name = "rel-1.0/LICENSE", .data = "other" }}));
    const argv = [_][]const u8{ "--macos-job", "--root", c.path("macroot"), "--package", c.path("rel.tar.gz"), "--package", c.path("other.tar.gz"), "--driver", "/d/drv" };
    try t.expectEqual(@as(u8, 1), try run.run(c.a, c.io(), &argv));
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a, "{s}" ++ P ++ "the packages {s} and {s} both ship /rel-1.0/LICENSE: a test puts each file onto the root from one package\n", .{ jobLine(&c), c.path("rel.tar.gz"), c.path("other.tar.gz") }), c.stderr());
    try t.expect(!exists(&c, "macroot"));
}

test "a Mac job's command line: no image, and not with --farm; each wrong one is exit 2 with its message" {
    var c = try kit.macCase();
    defer c.deinit();
    try t.expectEqual(@as(u8, 2), try run.run(c.a, c.io(), kit.macArgs(&c, &.{"--farm"})));
    try t.expectEqualStrings(P ++ "`--farm` and `--macos-job` are two kinds of job, and a run is one\n", c.stderr());
    c.err.clearRetainingCapacity();
    try t.expectEqual(@as(u8, 2), try run.run(c.a, c.io(), kit.macArgs(&c, &.{ "--image", kit.image })));
    try t.expectEqualStrings(P ++ "`--image` with `--macos-job`: a Mac job runs no container image\n", c.stderr());
    c.err.clearRetainingCapacity();
    // A Linux job still names its image.
    const linux = [_][]const u8{ "--root", c.path("root"), "--package", c.path("rel.tar.gz"), "--driver", "/d/drv" };
    try t.expectEqual(@as(u8, 2), try run.run(c.a, c.io(), &linux));
    try t.expectEqualStrings(P ++ "`--image` is required\n", c.stderr());
    try t.expectEqual(@as(?[]const u8, null), c.plat.ran);
}

test "kindOf: each format by its first bytes; a short or unknown file is none" {
    try t.expectEqual(tarball.Kind{ .format = .tar_gz }, tarball.kindOf("\x1f\x8b"));
    try t.expectEqual(tarball.Kind{ .format = .tar_xz }, tarball.kindOf("\xfd7zXZ\x00"));
    var ustar = [_]u8{0} ** 262;
    @memcpy(ustar[257..262], "ustar");
    try t.expectEqual(tarball.Kind{ .format = .tar }, tarball.kindOf(&ustar));
    try t.expectEqualStrings("it is not a tar archive (.tar, .tar.gz or .tar.xz)", tarball.kindOf(ustar[0..261]).why);
    try t.expectEqualStrings("it is not a tar archive (.tar, .tar.gz or .tar.xz)", tarball.kindOf("").why);
}

test "a Mac job's run: an allocation that fails is the error, at every allocation, in a run that passes and in one that fails" {
    for ([_]anyerror!u8{ 0, 3 }) |answer| {
        var c = try kit.macCase();
        defer c.deinit();
        var i: usize = 0;
        while (true) : (i += 1) {
            // Each attempt starts from a fresh account and no root, as a new job does.
            c.tmp.dir.deleteFile("home/" ++ run.marker) catch {};
            try c.tmp.dir.deleteTree("macroot");
            c.plat.* = .{ .a = c.a, .answer = answer };
            var failing = std.testing.FailingAllocator.init(c.a, .{ .fail_index = i });
            if (run.run(failing.allocator(), c.io(), kit.macArgs(&c, &.{}))) |status| {
                try t.expectEqual(answer catch unreachable, status);
                break;
            } else |e| try t.expectEqual(error.OutOfMemory, e);
        }
    }
    var b = try kit.macCase();
    defer b.deinit();
    b.put("rel.tar.gz", "\x1f\x8b not gzip");
    var i: usize = 0;
    while (true) : (i += 1) {
        var failing = std.testing.FailingAllocator.init(b.a, .{ .fail_index = i });
        if (run.run(failing.allocator(), b.io(), kit.macArgs(&b, &.{}))) |status| {
            try t.expectEqual(@as(u8, 1), status);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
    }
}

test "a Mac job's --driver-in-package: the driver run is the file the archive ships under the fresh root; a path no archive ships fails before the home is marked or the root made" {
    var c = try kit.macCase();
    defer c.deinit();
    const argv = [_][]const u8{ "--macos-job", "--root", c.path("macroot"), "--package", c.path("rel.tar.gz"), "--driver-in-package", "usr/bin/svc" };
    try t.expectEqual(@as(u8, 0), try run.run(c.a, c.io(), &argv));
    try t.expectEqualStrings(try std.fmt.allocPrint(c.a, "{s}/usr/bin/svc {s}", .{ c.path("macroot"), c.path("macroot") }), c.plat.ran.?);
    var d = try kit.macCase();
    defer d.deinit();
    const bad = [_][]const u8{ "--macos-job", "--root", d.path("macroot"), "--package", d.path("rel.tar.gz"), "--driver-in-package", "usr/bin/nope" };
    try t.expectEqual(@as(u8, 1), try run.run(d.a, d.io(), &bad));
    try t.expectEqualStrings(try std.fmt.allocPrint(d.a, "{s}" ++ P ++ "the driver usr/bin/nope is shipped by no package: --driver-in-package names a file one of the packages puts onto the root\n", .{jobLine(&d)}), d.stderr());
    try t.expectEqual(@as(?[]const u8, null), d.plat.ran);
    try t.expect(!exists(&d, "macroot"));
    try t.expect(!exists(&d, "home/" ++ run.marker));
}
