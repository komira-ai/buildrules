//! The driver of the release's black-box tests (cli/blackbox/BUCK, `release_macos_arm64` and `release_linux_x86_64`): the command line of a release,
//! run the way a user runs it right after unpacking what the release ships, in a fresh account. Its one argument is the root the package was put onto
//! (`/` in a Linux job), which holds the package's one directory, `buildrules-cli-<version>-<target>/` with `buildrules` in it. The package is built in
//! the same build as the test, from the command line the build produces, and the version in the directory's name is the version that build stamped in
//! (`-c buildrules.release_version=N`), or `dev` for a build that was not stamped. Each step says `PASS` or `FAIL` and why:
//!
//!   version     `buildrules --version` prints `buildrules <version>`, the version the directory is named for; for `dev` it prints an unstamped
//!               version, `buildrules <MAJOR>.<MINOR>-dev`
//!   init        `buildrules init hello --git <this repository> --commit <40 hex>` in the account's home writes the files of a new repository, and
//!               `.buckconfig` pins that commit
//!   init-again  the same command again changes nothing (init never overwrites) and exits 0
//!   check       `buildrules check` in the new repository exits 1, naming the generated table `buildrules sync` has not written yet
//!   bad-commit  `init` with a commit that is not 40 hex digits exits 2, saying so
//!
//! The account's home is `HOME`. A Mac job's account has one, and a Mac job without one fails the `init` step. A Linux job's environment may hold
//! nothing (not even a PATH), so there the driver makes a home of its own, `<root>/tmp/buildrules-release-home`, when `HOME` is not set, says so, and
//! gives it to every command it runs. It exits 0 when every step passed and 1 otherwise. A fixture of the tests, run only on a farm: it is not measured.

const std = @import("std");
const builtin = @import("builtin");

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

fn run(a: std.mem.Allocator, env: *const std.process.EnvMap, cwd: []const u8, argv: []const []const u8) Ran {
    const r = std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = cwd, .env_map = env, .max_output_bytes = 1 << 20 }) catch |e| {
        return .{ .code = 255, .stdout = "", .stderr = @errorName(e) };
    };
    const code: u8 = switch (r.term) {
        .Exited => |c| c,
        else => 255,
    };
    return .{ .code = code, .stdout = r.stdout, .stderr = r.stderr };
}

/// The release targets a package's directory is named for: `buildrules-cli-<version>-<target>`. The version may hold a dash (`0.0-dev`), so the
/// version is what is left of the name once the target is taken off its end.
const release_targets = [_][]const u8{ "macos-arm64", "linux-x86_64", "linux-aarch64" };

/// The version in the directory name `name` (`buildrules-cli-<version>-<target>`), or null when it ends in no release target or names no version.
fn versionOf(name: []const u8) ?[]const u8 {
    const rest = name["buildrules-cli-".len..];
    inline for (release_targets) |target| {
        const suffix = "-" ++ target;
        if (std.mem.endsWith(u8, rest, suffix) and rest.len > suffix.len) return rest[0 .. rest.len - suffix.len];
    }
    return null;
}

/// True when `text` is `<digits>.<digits>-dev`, the version a build that was not stamped says (cli/version.bzl).
fn isDevVersion(text: []const u8) bool {
    const body = std.mem.trimRight(u8, text, "\n");
    if (!std.mem.endsWith(u8, body, "-dev")) return false;
    const numbers = body[0 .. body.len - "-dev".len];
    const dot = std.mem.indexOfScalar(u8, numbers, '.') orelse return false;
    const parts = [_][]const u8{ numbers[0..dot], numbers[dot + 1 ..] };
    for (parts) |part| {
        if (part.len == 0) return false;
        for (part) |c| if (c < '0' or c > '9') return false;
    }
    return true;
}

/// The package's one directory under `root`: its name and the version in it, or null, said. `root` is `/` in a Linux job, which holds many other
/// directories: only one whose name starts with `buildrules-cli-` is looked at.
fn release(a: std.mem.Allocator, root: []const u8) ?struct { dir: []const u8, version: []const u8 } {
    var dir = std.fs.cwd().openDir(root, .{ .iterate = true }) catch |e| {
        result("version", false, "cannot read the root {s}: {s}", .{ root, @errorName(e) });
        return null;
    };
    defer dir.close();
    var found: ?[]const u8 = null;
    var it = dir.iterate();
    while (it.next() catch null) |entry| {
        if ((entry.kind != .directory and entry.kind != .unknown) or !std.mem.startsWith(u8, entry.name, "buildrules-cli-")) continue;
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
    const version = versionOf(name) orelse {
        result("version", false, "the directory {s} is not named `buildrules-cli-<version>-<target>` for a release target ({s}, {s} or {s})", .{ name, release_targets[0], release_targets[1], release_targets[2] });
        return null;
    };
    return .{ .dir = name, .version = version };
}

/// The environment every command runs in: this process's, with a `HOME` when a Linux job has none. The home made then is `<root>/tmp/buildrules-release-home`.
/// Returns null, said, when there is no home to make a repository in.
fn environment(a: std.mem.Allocator, root: []const u8) ?std.process.EnvMap {
    var env = std.process.getEnvMap(a) catch {
        say("FAIL init: the environment cannot be read", .{});
        return null;
    };
    if (env.get("HOME") != null) return env;
    if (builtin.os.tag != .linux) {
        say("FAIL init: HOME is not set: the account has no home to make a repository in", .{});
        return null;
    }
    const home = std.fs.path.join(a, &.{ root, "tmp", "buildrules-release-home" }) catch return null;
    std.fs.cwd().makePath(home) catch |e| {
        say("FAIL init: HOME is not set and the home {s} cannot be made: {s}", .{ home, @errorName(e) });
        return null;
    };
    say("NOTE init: HOME is not set; the commands run with HOME={s}", .{home});
    env.put("HOME", home) catch return null;
    return env;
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
    const env = environment(a, root) orelse return 1;
    const home = env.get("HOME").?;
    const rel = release(a, root) orelse return 1;
    const bin = std.fs.path.join(a, &.{ root, rel.dir, "buildrules" }) catch return 1;

    const v = run(a, &env, home, &.{ bin, "--version" });
    const dev = std.mem.eql(u8, rel.version, "dev");
    const want_version: []const u8 = if (dev) "buildrules <MAJOR>.<MINOR>-dev\n" else std.fmt.allocPrint(a, "buildrules {s}\n", .{rel.version}) catch return 1;
    const said_version = if (dev)
        std.mem.startsWith(u8, v.stdout, "buildrules ") and isDevVersion(v.stdout["buildrules ".len..])
    else
        std.mem.eql(u8, v.stdout, want_version);
    result("version", v.code == 0 and said_version, "`buildrules --version` exited {d} printing `{s}` (want `{s}`) {s}", .{ v.code, std.mem.trimRight(u8, v.stdout, "\n"), std.mem.trimRight(u8, want_version, "\n"), v.stderr });

    const init = [_][]const u8{ bin, "init", "hello", "--git", origin, "--commit", commit };
    const first = run(a, &env, home, &init);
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

    const again = run(a, &env, home, &init);
    result("init-again", again.code == 0 and std.mem.indexOf(u8, again.stdout, "wrote") == null, "exited {d}, printing `{s}`", .{ again.code, std.mem.trimRight(u8, again.stdout, "\n") });

    const check = run(a, &env, repo, &.{ bin, "check" });
    result("check", check.code == 1 and std.mem.indexOf(u8, check.stderr, "buildrules.lock.bzl is missing") != null, "exited {d}, saying `{s}`", .{ check.code, std.mem.trimRight(u8, check.stderr, "\n") });

    const bad = run(a, &env, home, &.{ bin, "init", "bad", "--git", origin, "--commit", "abc" });
    result("bad-commit", bad.code == 2 and std.mem.indexOf(u8, bad.stderr, "--commit must be the full 40 lower-case hex digits") != null, "exited {d}, saying `{s}`", .{ bad.code, std.mem.trimRight(u8, bad.stderr, "\n") });

    return if (failed) 1 else 0;
}
