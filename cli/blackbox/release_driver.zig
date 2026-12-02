//! The driver of the release's black-box test on a Mac (cli/blackbox/BUCK, `release_macos_arm64`): the command line of a release, run the way a user
//! runs it right after unpacking the tarball the release published, in a fresh account. Its one argument is the root the tarball was put onto, which
//! holds the tarball's one directory, `buildrules-cli-<version>-<target>/` with `buildrules` in it. Each step says `PASS` or `FAIL` and why:
//!
//!   version     `buildrules --version` prints `buildrules <version>`, the version the tarball's directory is named for
//!   init        `buildrules init hello --git <this repository> --commit <40 hex>` in the account's home writes the files of a new repository, and
//!               `.buckconfig` pins that commit
//!   init-again  the same command again changes nothing (init never overwrites) and exits 0
//!   check       `buildrules check` in the new repository exits 1, naming the generated table `buildrules sync` has not written yet
//!   bad-commit  `init` with a commit that is not 40 hex digits exits 2, saying so
//!
//! It exits 0 when every step passed and 1 otherwise. A fixture of the test, run only on a farm's Mac: it is not measured.

const std = @import("std");

const origin = "https://github.com/komira-ai/buildrules";
const commit = "0" ** 40;
const written = [_][]const u8{ ".buckconfig", "toolchains/BUCK", "platforms/BUCK", "rust-toolchain.toml", "Cargo.toml", ".gitignore" };

var failed = false;

fn say(comptime fmt: []const u8, args: anytype) void {
    var buf: [2048]u8 = undefined;
    const line = std.fmt.bufPrint(&buf, fmt ++ "\n", args) catch return;
    std.fs.File.stdout().writeAll(line) catch {};
}

fn result(step: []const u8, ok: bool, comptime why: []const u8, args: anytype) void {
    if (!ok) failed = true;
    var buf: [1024]u8 = undefined;
    const text = std.fmt.bufPrint(&buf, why, args) catch why;
    say("{s} {s}: {s}", .{ if (ok) "PASS" else "FAIL", step, text });
}

const Ran = struct { code: u8, stdout: []const u8, stderr: []const u8 };

fn run(a: std.mem.Allocator, cwd: []const u8, argv: []const []const u8) Ran {
    const r = std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = cwd, .max_output_bytes = 1 << 20 }) catch |e| {
        return .{ .code = 255, .stdout = "", .stderr = @errorName(e) };
    };
    const code: u8 = switch (r.term) {
        .Exited => |c| c,
        else => 255,
    };
    return .{ .code = code, .stdout = r.stdout, .stderr = r.stderr };
}

/// The tarball's one directory under `root`: its name and the version in it (`buildrules-cli-<version>-<target>`), or null, said.
fn release(a: std.mem.Allocator, root: []const u8) ?struct { dir: []const u8, version: []const u8 } {
    var dir = std.fs.cwd().openDir(root, .{ .iterate = true }) catch |e| {
        result("version", false, "cannot read the root {s}: {s}", .{ root, @errorName(e) });
        return null;
    };
    defer dir.close();
    var found: ?[]const u8 = null;
    var it = dir.iterate();
    while (it.next() catch null) |entry| {
        if (entry.kind != .directory or !std.mem.startsWith(u8, entry.name, "buildrules-cli-")) continue;
        if (found != null) {
            result("version", false, "the root {s} holds two release directories", .{root});
            return null;
        }
        found = a.dupe(u8, entry.name) catch return null;
    }
    const name = found orelse {
        result("version", false, "the root {s} holds no `buildrules-cli-<version>-<target>` directory", .{root});
        return null;
    };
    const rest = name["buildrules-cli-".len..];
    const dash = std.mem.indexOfScalar(u8, rest, '-') orelse rest.len;
    return .{ .dir = name, .version = rest[0..dash] };
}

pub fn main() u8 {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    const a = arena.allocator();
    const argv = std.process.argsAlloc(a) catch return 1;
    if (argv.len != 2) {
        say("release_driver: the one argument is the root the release was put onto", .{});
        return 2;
    }
    const root = argv[1];
    const home = std.process.getEnvVarOwned(a, "HOME") catch {
        say("FAIL init: HOME is not set: the account has no home to make a repository in", .{});
        return 1;
    };
    const rel = release(a, root) orelse return 1;
    const bin = std.fs.path.join(a, &.{ root, rel.dir, "buildrules" }) catch return 1;

    const v = run(a, home, &.{ bin, "--version" });
    const want_version = std.fmt.allocPrint(a, "buildrules {s}\n", .{rel.version}) catch return 1;
    result("version", v.code == 0 and std.mem.eql(u8, v.stdout, want_version), "`buildrules --version` exited {d} printing `{s}` (want `{s}`) {s}", .{ v.code, std.mem.trimRight(u8, v.stdout, "\n"), std.mem.trimRight(u8, want_version, "\n"), v.stderr });

    const init = [_][]const u8{ bin, "init", "hello", "--git", origin, "--commit", commit };
    const first = run(a, home, &init);
    const repo = std.fs.path.join(a, &.{ home, "hello" }) catch return 1;
    var missing: []const u8 = "";
    for (written) |f| {
        const p = std.fs.path.join(a, &.{ repo, f }) catch return 1;
        std.fs.cwd().access(p, .{}) catch {
            missing = f;
            break;
        };
    }
    const cfg = std.fs.cwd().readFileAlloc(a, std.fs.path.join(a, &.{ repo, ".buckconfig" }) catch return 1, 1 << 20) catch "";
    const pinned = std.mem.indexOf(u8, cfg, "commit_hash = " ++ commit) != null;
    result("init", first.code == 0 and missing.len == 0 and pinned, "exited {d}; missing file `{s}`; .buckconfig pins the commit: {} {s}", .{ first.code, missing, pinned, first.stderr });

    const again = run(a, home, &init);
    result("init-again", again.code == 0 and std.mem.indexOf(u8, again.stdout, "wrote") == null, "exited {d}, printing `{s}`", .{ again.code, std.mem.trimRight(u8, again.stdout, "\n") });

    const check = run(a, repo, &.{ bin, "check" });
    result("check", check.code == 1 and std.mem.indexOf(u8, check.stderr, "buildrules.lock.bzl is missing") != null, "exited {d}, saying `{s}`", .{ check.code, std.mem.trimRight(u8, check.stderr, "\n") });

    const bad = run(a, home, &.{ bin, "init", "bad", "--git", origin, "--commit", "abc" });
    result("bad-commit", bad.code == 2 and std.mem.indexOf(u8, bad.stderr, "--commit must be the full 40 lower-case hex digits") != null, "exited {d}, saying `{s}`", .{ bad.code, std.mem.trimRight(u8, bad.stderr, "\n") });

    return if (failed) 1 else 0;
}
