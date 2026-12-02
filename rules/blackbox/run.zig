//! `blackbox_run run`: one black-box test (README.md, defs.bzl): packages put onto an image, then a driver run in it.
//!
//!   blackbox_run run (--image REF [--farm] | --macos-job) --root DIR --package FILE [--sha256 HEX --size N] [--package FILE [--sha256 HEX --size N]]...
//!                    (--driver PROGRAM | --driver-in-package PATH)
//!
//! In order: with `--farm`, it requires to be a farm job whose frontend received REF as `container-image`, and prints the job's action digest
//! (farm.zig). With `--macos-job` (a Mac job runs no image), it requires to run on macOS, as an account that is not root, whose home (HOME) holds no
//! mark of an earlier black-box run (`marker`). It reads every package and refuses one whose size and sha256 are given and are not its own (nothing is
//! written before every package is checked), and refuses two packages that ship the same file, naming the path and both. A Linux job's packages are
//! Debian packages, unpacked over DIR (deb.zig: the data member, not the maintainer scripts), so each file is at the path its package ships it,
//! replacing the image's own file there. A Mac job's are a release's tar archives (tarball.zig), unpacked onto DIR, which the run makes and which must
//! not exist before (a fresh root); the home is marked before they are. It runs PROGRAM with DIR, made absolute, as its one argument, with this
//! process's environment and streams, and waits for it. PROGRAM is a path the test gives; with `--driver-in-package` the driver is a file a package
//! ships instead (a consumer whose driver is built elsewhere, for a Mac by its own Mac build, ships it as a pinned package beside the service): PATH
//! is its path inside the packages, relative, as a package's listing names it (no leading `/`, no `./`, no empty, `.` or `..` component), a run is
//! given exactly one of the two, and a PATH that no package ships fails the run before anything is written. The driver run is then DIR/PATH. What the test does (start the service and the fakes the packages hold, drive them, stop them,
//! print what they said) is the driver's.
//!
//! The status is the driver's when it failed, 1 when anything else failed (a package that is not the pinned one or cannot be unpacked, a driver that
//! cannot be started, a farm job that is not the test's, a Mac job that is not a fresh account's), 2 for a wrong command line, and 0 when the driver
//! passed.

const std = @import("std");
const io_mod = @import("io.zig");
const deb = @import("deb.zig");
const farm = @import("farm.zig");
const probe = @import("probe.zig");
const tarball = @import("tarball.zig");

const Alloc = io_mod.Alloc;
const Oom = io_mod.Oom;
const Io = io_mod.Io;

/// The largest package read (a service's package is tens of MiB).
pub const max_package: usize = 1 << 31;

pub const Package = struct { path: []const u8, sha256: ?[]const u8 = null, size: ?u64 = null };

pub const Options = struct {
    image: []const u8 = "",
    root: []const u8 = "",
    packages: std.ArrayList(Package) = .empty,
    driver: []const u8 = "",
    /// The driver a package ships, as a package's listing names it; empty when the driver is `driver`.
    driver_in_package: []const u8 = "",
    farm: bool = false,
    macos_job: bool = false,
};

/// The file a Mac job's run leaves in its account's home: a home that holds it is not a fresh account's.
pub const marker = ".blackbox_run";

fn usage(io: Io, comptime fmt: []const u8, args: anytype) ?Options {
    io.say("run: " ++ fmt, args);
    return null;
}

/// Why `path` is not a path as a package's listing names a file, or null when it is one.
fn pathProblem(path: []const u8) ?[]const u8 {
    if (path.len == 0) return "it is empty";
    if (path[0] == '/') return "it starts with `/`: it is relative to the root";
    var parts = std.mem.splitScalar(u8, path, '/');
    while (parts.next()) |part| {
        if (part.len == 0) return "it has an empty component (`//`, or a `/` at its end)";
        if (std.mem.eql(u8, part, ".")) return "it has a `.` component (a listing names no `./`)";
        if (std.mem.eql(u8, part, "..")) return "it has a `..` component";
    }
    return null;
}

/// The options of `args`, or null when they are wrong (said on stderr).
pub fn parse(a: Alloc, io: Io, args: []const []const u8) Oom!?Options {
    var o = Options{};
    var i: usize = 0;
    while (i < args.len) : (i += 1) {
        const opt = args[i];
        if (std.mem.eql(u8, opt, "--farm")) {
            o.farm = true;
            continue;
        }
        if (std.mem.eql(u8, opt, "--macos-job")) {
            o.macos_job = true;
            continue;
        }
        if (i + 1 == args.len) return usage(io, "`{s}` is not an option, or it has no value", .{opt});
        i += 1;
        const v = args[i];
        if (std.mem.eql(u8, opt, "--image")) {
            o.image = v;
        } else if (std.mem.eql(u8, opt, "--root")) {
            o.root = v;
        } else if (std.mem.eql(u8, opt, "--package")) {
            try o.packages.append(a, .{ .path = v });
        } else if (std.mem.eql(u8, opt, "--sha256") or std.mem.eql(u8, opt, "--size")) {
            // The pin of the package given just before it.
            if (o.packages.items.len == 0) return usage(io, "`{s}` comes before any `--package`: it pins the package given before it", .{opt});
            const p = &o.packages.items[o.packages.items.len - 1];
            if (std.mem.eql(u8, opt, "--sha256")) {
                if (p.sha256 != null) return usage(io, "the package {s} is given two sha256", .{p.path});
                p.sha256 = v;
            } else {
                if (p.size != null) return usage(io, "the package {s} is given two sizes", .{p.path});
                p.size = std.fmt.parseInt(u64, v, 10) catch return usage(io, "`--size {s}` is not a number of bytes", .{v});
            }
        } else if (std.mem.eql(u8, opt, "--driver")) {
            o.driver = v;
        } else if (std.mem.eql(u8, opt, "--driver-in-package")) {
            if (pathProblem(v)) |why| return usage(io, "`--driver-in-package {s}` is not a path inside the packages: {s}", .{ v, why });
            o.driver_in_package = v;
        } else {
            return usage(io, "`{s}` is not an option", .{opt});
        }
    }
    if (o.macos_job and o.farm) return usage(io, "`--farm` and `--macos-job` are two kinds of job, and a run is one", .{});
    if (o.macos_job and o.image.len > 0) return usage(io, "`--image` with `--macos-job`: a Mac job runs no container image", .{});
    // A Mac job has no image; every other run names the one its packages are put onto.
    const image_req: []const u8 = if (o.macos_job) "-" else o.image;
    for ([_]struct { []const u8, []const u8 }{ .{ "--image", image_req }, .{ "--root", o.root } }) |req| {
        if (req[1].len == 0) return usage(io, "`{s}` is required", .{req[0]});
    }
    if (o.driver.len > 0 and o.driver_in_package.len > 0) return usage(io, "`--driver` and `--driver-in-package` are two drivers, and a run has one", .{});
    if (o.driver.len == 0 and o.driver_in_package.len == 0) return usage(io, "`--driver` or `--driver-in-package` is required", .{});
    if (o.packages.items.len == 0) return usage(io, "no `--package`: a test puts at least one package onto its image", .{});
    for (o.packages.items) |p| {
        if ((p.sha256 == null) != (p.size == null)) return usage(io, "the package {s}: `--sha256` and `--size` go together, it is pinned by both or by neither", .{p.path});
    }
    return o;
}

/// The image reference without `docker://`.
fn dockerRef(image: []const u8) []const u8 {
    return if (std.mem.startsWith(u8, image, "docker://")) image["docker://".len..] else image;
}

/// The status of `blackbox_run run ARGS`.
pub fn run(a: Alloc, io: Io, args: []const []const u8) Oom!u8 {
    const o = (try parse(a, io, args)) orelse return 2;
    if (o.farm) {
        if (!(try onFarm(a, io, o.image))) return 1;
    }
    // The home of a Mac job's account, checked before anything is read and marked only once every package is checked.
    const home: []const u8 = if (o.macos_job) (try macosJob(a, io)) orelse return 1 else "";
    // Every package is read and checked before anything is written: a package that is not the pinned one leaves the image as it was.
    const bytes = try a.alloc([]const u8, o.packages.items.len);
    for (o.packages.items, bytes) |p, *b| {
        b.* = std.fs.cwd().readFileAlloc(a, p.path, max_package) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {
                io.say("run: cannot read the package {s}: {s}", .{ p.path, @errorName(e) });
                return 1;
            },
        };
        const want = p.sha256 orelse continue;
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(b.*, &digest, .{});
        const got = std.fmt.bytesToHex(digest, .lower);
        if (b.len != p.size.? or !std.mem.eql(u8, &got, want)) {
            io.say("run: the package {s} is {d} bytes of sha256 {s}, not the pinned {d} bytes of sha256 {s}", .{ p.path, b.len, &got, p.size.?, want });
            return 1;
        }
    }
    const root = try std.fs.path.resolve(a, &.{ io.cwd, o.root });
    // Two packages that ship the same file is a test that could not say which one the driver ran: refused, naming the path and both, before anything
    // is written.
    var owner = std.StringHashMap(usize).init(a);
    // What the packages are put onto, in a message: a Linux job's image, a Mac job's fresh root.
    const onto = if (o.macos_job) "the root" else "the image";
    for (o.packages.items, bytes, 0..) |p, b, k| {
        const listing = if (o.macos_job) try tarball.files(a, b) else try deb.files(a, b);
        if (listing.why) |why| {
            io.say("run: the package {s} cannot be put onto {s}: {s}", .{ p.path, root, why });
            return 1;
        }
        for (listing.paths) |path| {
            const got = try owner.getOrPut(path);
            if (got.found_existing) {
                io.say("run: the packages {s} and {s} both ship /{s}: a test puts each file onto {s} from one package", .{ o.packages.items[got.value_ptr.*].path, p.path, path, onto });
                return 1;
            }
            got.value_ptr.* = k;
        }
    }
    if (o.driver_in_package.len > 0 and !owner.contains(o.driver_in_package)) {
        io.say("run: the driver {s} is shipped by no package: --driver-in-package names a file one of the packages puts onto {s}", .{ o.driver_in_package, onto });
        return 1;
    }
    if (o.macos_job and !(try freshRoot(a, io, home, root))) return 1;
    var dir = std.fs.cwd().openDir(root, .{}) catch |e| {
        io.say("run: cannot open the root {s}: {s}", .{ root, @errorName(e) });
        return 1;
    };
    defer dir.close();
    for (o.packages.items, bytes) |p, b| {
        if (try (if (o.macos_job) tarball.unpack(a, b, dir) else deb.unpack(a, b, dir))) |why| {
            io.say("run: the package {s} cannot be put onto {s}: {s}", .{ p.path, root, why });
            return 1;
        }
    }
    var env = std.process.EnvMap.init(a);
    for (io.environ) |entry| {
        const eq = std.mem.indexOfScalar(u8, entry, '=') orelse continue;
        try env.put(entry[0..eq], entry[eq + 1 ..]);
    }
    const packaged = o.driver_in_package.len > 0;
    const driver = if (packaged) try std.fs.path.join(a, &.{ root, o.driver_in_package }) else o.driver;
    const status = io.plat.runInherit(io.plat.ctx, a, &.{ driver, root }, &env) catch |e| {
        io.say("run: cannot run the driver {s}{s}: {s}", .{ driver, if (packaged) " (shipped by a package, `--driver-in-package`)" else "", @errorName(e) });
        return 1;
    };
    if (status != 0) {
        io.say("run: the driver exited {d}", .{status});
        return status;
    }
    io.say("run: passed: {d} package(s) put onto {s}, and the driver exited 0", .{ o.packages.items.len, root });
    return 0;
}

/// True when this is a farm job whose frontend received `image` as the job's `container-image` (said, with the job's action digest); false, said, when
/// it is not.
fn onFarm(a: Alloc, io: Io, image: []const u8) Oom!bool {
    const job = (farm.read(a, io.root) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {
            io.say("run: the farm job's Action or Command cannot be read: {s}", .{@errorName(e)});
            return false;
        },
    }) orelse {
        io.say("run: `--farm`, but this is not a farm job: the root holds no {s}; a black-box test runs on a farm only", .{farm.job_dir});
        return false;
    };
    try probe.report(a, io, job);
    const want = try std.fmt.allocPrint(a, "docker://{s}", .{dockerRef(image)});
    const got: []const u8 = if (farm.value(job.properties, "container-image")) |v| v else "";
    if (!std.mem.eql(u8, got, want)) {
        io.say("run: the job's container-image is `{s}`, not the test's `{s}`", .{ got, want });
        return false;
    }
    return true;
}

/// The home of this Mac job's account, or null (said) when this is not a Mac job of a fresh account: not macOS, run as root, no absolute HOME that is
/// a directory, or a HOME that holds the mark of an earlier black-box run (`marker`). Writes nothing.
fn macosJob(a: Alloc, io: Io) Oom!?[]const u8 {
    if (!io.macos) {
        io.say("run: `--macos-job`, but this is not macOS: a Mac job's test runs on a farm's Mac", .{});
        return null;
    }
    if (io.euid == 0) {
        io.say("run: `--macos-job`, but this runs as root: a Mac job runs as a fresh account of its own, which is not root", .{});
        return null;
    }
    var home: []const u8 = "";
    for (io.environ) |entry| {
        if (std.mem.startsWith(u8, entry, "HOME=")) home = entry["HOME=".len..];
    }
    if (!std.fs.path.isAbsolute(home)) {
        io.say("run: `--macos-job`, but HOME is `{s}`, not an absolute path: a Mac job's account has a home of its own", .{home});
        return null;
    }
    var dir = std.fs.cwd().openDir(home, .{}) catch |e| {
        io.say("run: `--macos-job`, but the home {s} cannot be opened: {s}", .{ home, @errorName(e) });
        return null;
    };
    defer dir.close();
    if (dir.access(marker, .{})) |_| {
        io.say("run: the job's account is not a fresh one: its home {s} holds `{s}`, left by an earlier black-box run", .{ home, marker });
        return null;
    } else |_| {}
    io.say("run: a macOS job, as uid {d}, its home {s} holding no earlier black-box run", .{ io.euid, home });
    return try a.dupe(u8, home);
}

/// Marks `home` as used by this run (made exclusively, so two runs in one account cannot both pass as fresh) and makes `root`, which must not exist:
/// a Mac job's packages go onto a root of their own. False, said, when either cannot be done.
fn freshRoot(a: Alloc, io: Io, home: []const u8, root: []const u8) Oom!bool {
    const mark = try std.fs.path.join(a, &.{ home, marker });
    const f = std.fs.cwd().createFile(mark, .{ .exclusive = true }) catch |e| {
        io.say("run: cannot mark the home {s} as used ({s}): {s}", .{ home, marker, @errorName(e) });
        return false;
    };
    f.close();
    std.fs.cwd().makeDir(root) catch |e| {
        if (e == error.PathAlreadyExists) {
            io.say("run: the root {s} exists: a Mac job's packages go onto a fresh root, which the run makes", .{root});
        } else {
            io.say("run: cannot make the root {s}: {s}", .{ root, @errorName(e) });
        }
        return false;
    };
    return true;
}
