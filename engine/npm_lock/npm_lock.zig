//! The `npm_lock` module of the build engine (engine/README.md): a package-lock.json read, bytes in, values out
//! (docs/design/npm-from-package-lock.md, section 3). `read` returns the entries of `packages` of a lockfileVersion 2 or 3 file, with the
//! pin and registry path of every package to download, or every refusal of the file, each with its message. It reads no file: the caller
//! hands it the bytes, and whether an npm-shrinkwrap.json is beside the lockfile. `agree` holds a read lock to package.json and the package.json
//! of each workspace member (section 7, check 1). `choose` gives the entries of a read lock that one target platform installs (section 4,
//! Platforms), and `platform_names` the platforms it knows. `script` reads a script of package.json, with its `pre` and `post` scripts, into the commands an action runs without a shell
//! (section 4, Running a script in the tree), and gives the lifecycle scripts of a package.json (section 5).
//!
//! - this file: what a read gives (`Lock`, `Entry`, `Download`) and `read`.
//! - agree.zig: package.json against the root entry and the members' entries, and `overrides` against the entries.
//! - platform.zig: `choose`, the platform choice by each entry's `os`, `cpu` and `libc`, and `names`, the platforms it knows.
//! - script.zig: `script.plan`, the commands of `npm run <name>` read without a shell, or the refusal of the script that needs one;
//!   `script.read`, one script's text read the same way; `script.lifecycle`, the install scripts of a package.json.
//! - sri.zig: an `integrity` to its pin, the strongest of its SHA-512, SHA-384 and SHA-256 hashes.
//! - source.zig: the kind of a `resolved`, the registry layout of a tarball URL, and the paths of the file.

const std = @import("std");
/// An `integrity` to its pin; engine/fetch reads one with it into the pin of a download.
pub const sri = @import("sri.zig");
const source = @import("source.zig");
const agreement = @import("agree.zig");
const platform = @import("platform.zig");
/// A script of package.json to the commands an action runs without a shell, and the lifecycle scripts of a package.json; engine/rule
/// reads them when a BUCK file loads.
pub const script = @import("script.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;

pub const Algo = sri.Algo;
pub const Pin = sri.Pin;
pub const Manifest = agreement.Manifest;
pub const agree = agreement.agree;
pub const Choice = platform.Choice;
pub const choose = platform.choose;
pub const platform_names = platform.names;

/// What an entry of `packages` is.
pub const Kind = enum {
    /// `""`, the package of the lockfile itself: read for its dependency maps, not installed.
    root,
    /// A path with no `node_modules` segment: a workspace member's own entry, read for its dependency maps; its files are its sources.
    member,
    /// A package downloaded from the registry by name and version: `resolved` absent or a URL in the registry layout.
    registry,
    /// `inBundle`: its files come from the tarball of the package that bundles it; nothing is downloaded.
    bundled,
    /// `link`: a symlink to a directory inside the directory of the lockfile.
    link,
};

/// A key and its text: an item of a dependency map (name and range) or of `bin` (command and path).
pub const Pair = struct { key: []const u8, value: []const u8 };

/// An entry of `packages`.
pub const Entry = struct {
    /// The key, relative to the directory of the lockfile; `""` for the root.
    path: []const u8,
    kind: Kind,
    /// `name`; when absent, the text after the last `node_modules/` of an installed path, else `""`. An alias's `name` is its real name.
    name: []const u8,
    /// `version`, or `""` when absent (only a registry package must have one).
    version: []const u8,
    /// The pin of a registry package; null for the other kinds.
    pin: ?Pin = null,
    /// The tarball of a registry package below the registry, `<name>/-/<base>-<version>.tgz` (`tarballUrl`); `""` for the other kinds.
    tarball: []const u8 = "",
    /// The directory a link points to, relative to the directory of the lockfile (`""` when it is that directory); `""` for the other
    /// kinds.
    link: []const u8 = "",
    optional: bool = false,
    has_install_script: bool = false,
    /// `os`, `cpu` and `libc`: the platforms the package is for, as the lockfile lists them.
    os_list: []const []const u8 = &.{},
    cpu_list: []const []const u8 = &.{},
    libc_list: []const []const u8 = &.{},
    bin: []const Pair = &.{},
    dependencies: []const Pair = &.{},
    optional_dependencies: []const Pair = &.{},
    peer_dependencies: []const Pair = &.{},
    /// `devDependencies` and `bundleDependencies`, read of the root and of a member only (section 7).
    dev_dependencies: []const Pair = &.{},
    bundle_dependencies: []const []const u8 = &.{},
};

/// One package to download: a `name@version` of the registry and the paths it is installed at.
pub const Download = struct {
    name: []const u8,
    version: []const u8,
    pin: Pin,
    tarball: []const u8,
    /// The paths of its entries, in the order of the file.
    paths: []const []const u8,
};

/// A lockfile read.
pub const Lock = struct {
    /// 2 or 3.
    lockfile_version: u8,
    /// Every entry of `packages`, in the order of the file.
    entries: []const Entry,
    /// Every registry `name@version`, once, in the order of its first entry.
    downloads: []const Download,
};

/// What `read` gives: the lock, or every refusal of the file.
pub const Outcome = union(enum) {
    lock: Lock,
    /// The messages, in the order of the file. One that names an entry starts with `package-lock.json: packages["<path>"]: `.
    refused: []const []const u8,
};

/// The URL of the tarball of a registry package (`Entry.tarball`) at `registry` (a URL, with or without its last `/`).
pub fn tarballUrl(a: Allocator, registry: []const u8, tarball: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "{s}/{s}", .{ std.mem.trimRight(u8, registry, "/"), tarball });
}

/// Reads `lockfile`, the bytes of a package-lock.json; `shrinkwrap_beside` says an npm-shrinkwrap.json is in its directory. Everything
/// is allocated with `a` and freed by its owner as one: pass an arena.
pub fn read(a: Allocator, lockfile: []const u8, shrinkwrap_beside: bool) Allocator.Error!Outcome {
    var r: Reader = .{ .a = a };
    if (shrinkwrap_beside) r.add(&.{"npm-shrinkwrap.json is beside package-lock.json; npm ci reads the shrinkwrap, so name it as the lockfile or delete one"});
    const top = std.json.parseFromSliceLeaky(Value, a, lockfile, .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return r.refuseFile(&.{ "package-lock.json is not JSON (", @errorName(e), ")" }),
    };
    const object = switch (top) {
        .object => |o| o,
        else => return r.refuseFile(&.{"package-lock.json is not a JSON object"}),
    };
    const version: u8 = switch (object.get("lockfileVersion") orelse Value.null) {
        .integer => |n| if (n == 1) 1 else if (n == 2) 2 else if (n == 3) 3 else 0,
        else => 0,
    };
    if (version == 1) return r.refuseFile(&.{"package-lock.json is lockfileVersion 1, which has no \"packages\" paths; run npm install --lockfile-version=3 with npm 7 or later"});
    if (version == 0) return r.refuseFile(&.{"package-lock.json has no lockfileVersion 2 or 3"});
    const packages = switch (object.get("packages") orelse Value.null) {
        .object => |o| o,
        else => return r.refuseFile(&.{"package-lock.json has no \"packages\" object"}),
    };
    var entries: std.ArrayList(Entry) = .empty;
    var it = packages.iterator();
    while (it.next()) |kv| {
        const e = try r.entry(kv.key_ptr.*, kv.value_ptr.*) orelse continue;
        if (e.pin) |pin| {
            if (!try r.download(e, pin)) continue;
        }
        try entries.append(a, e);
    }
    if (r.oom or r.refusals.items.len > 0) return r.outcome();
    for (r.downloads.items, r.paths.items) |*d, p| d.paths = p.items;
    return .{ .lock = .{ .lockfile_version = version, .entries = entries.items, .downloads = r.downloads.items } };
}

const Reader = struct {
    a: Allocator,
    refusals: std.ArrayList([]const u8) = .empty,
    /// An allocation of a refusal failed.
    oom: bool = false,
    /// The registry packages read so far, one per `name@version`, by `name@version`; and the paths of each.
    downloads: std.ArrayList(Download) = .empty,
    at: std.StringArrayHashMapUnmanaged(usize) = .empty,
    paths: std.ArrayList(std.ArrayList([]const u8)) = .empty,

    /// A refusal of the whole file, after which nothing more is read: what `read` gives.
    fn refuseFile(r: *Reader, parts: []const []const u8) Allocator.Error!Outcome {
        r.add(parts);
        return r.outcome();
    }

    /// A refusal of the entry at `path`: its message is `parts` after the entry's prefix.
    fn refuse(r: *Reader, path: []const u8, parts: []const []const u8) void {
        const body = std.mem.concat(r.a, u8, parts) catch {
            r.oom = true;
            return;
        };
        r.add(&.{ "package-lock.json: packages[\"", path, "\"]: ", body });
    }

    /// Adds the message `parts`, joined. A refusal does not fail where it is made: an allocation it cannot make sets `oom`, and `read` fails
    /// with OutOfMemory at its end.
    fn add(r: *Reader, parts: []const []const u8) void {
        const message = std.mem.concat(r.a, u8, parts) catch {
            r.oom = true;
            return;
        };
        r.refusals.append(r.a, message) catch {
            r.oom = true;
        };
    }

    /// The refusals, when there are any, or OutOfMemory when one could not be made.
    fn outcome(r: *Reader) Allocator.Error!Outcome {
        if (r.oom) return error.OutOfMemory;
        return .{ .refused = r.refusals.items };
    }

    /// The entry at `path`, or null when it is refused.
    fn entry(r: *Reader, path: []const u8, value: Value) Allocator.Error!?Entry {
        const object = switch (value) {
            .object => |o| o,
            else => {
                r.refuse(path, &.{"is not an object"});
                return null;
            },
        };
        if (path.len > 0 and !source.isPackagePath(path)) {
            r.refuse(path, &.{"is not the path of a package below the directory of package-lock.json"});
            return null;
        }
        var f: Fields = .{ .r = r, .path = path, .object = object };
        const name = f.string("name");
        const version = f.string("version");
        const resolved = f.string("resolved");
        const integrity = f.string("integrity");
        const link = f.flag("link");
        const in_bundle = f.flag("inBundle");
        var e: Entry = .{
            .path = path,
            .kind = .root,
            .name = "",
            .version = version orelse "",
            .optional = f.flag("optional"),
            .has_install_script = f.flag("hasInstallScript"),
            .os_list = try f.list("os"),
            .cpu_list = try f.list("cpu"),
            .libc_list = try f.list("libc"),
            .bin = try f.map("bin"),
            .dependencies = try f.map("dependencies"),
            .optional_dependencies = try f.map("optionalDependencies"),
            .peer_dependencies = try f.map("peerDependencies"),
        };
        if (!f.ok) return null;
        if (path.len == 0) {
            e.name = name orelse "";
            return try f.top(e);
        }
        const installed = source.nameOfPath(path) orelse {
            e.kind = .member;
            e.name = name orelse "";
            // A workspace member's own entry has no resolved; one that has is read as the source it names, and none is a member's.
            if (resolved) |url| {
                if (r.refuseSource(path, url)) return null;
                r.refuse(path, &.{ url, not_registry });
                return null;
            }
            return try f.top(e);
        };
        e.name = name orelse installed;
        if (!source.isPackageName(e.name)) {
            r.refuse(path, &.{ "name ", e.name, " is not the name of an npm package" });
            return null;
        }
        if (in_bundle) {
            e.kind = .bundled;
            return e;
        }
        if (link) {
            e.kind = .link;
            const to = resolved orelse {
                r.refuse(path, &.{"is a link with no resolved"});
                return null;
            };
            e.link = try source.linkTarget(r.a, to) orelse {
                r.refuse(path, &.{ "links to ", to, ", outside the directory of package-lock.json; make it a workspace member or publish it" });
                return null;
            };
            return e;
        }
        return r.registry(e, resolved, integrity);
    }

    /// `e`, an installed entry that is neither bundled nor a link, as a registry package; null when it is refused.
    fn registry(r: *Reader, entry_: Entry, resolved: ?[]const u8, integrity: ?[]const u8) Allocator.Error!?Entry {
        var e = entry_;
        e.kind = .registry;
        const path = e.path;
        if (resolved) |url| {
            if (r.refuseSource(path, url)) return null;
        }
        if (e.version.len == 0) {
            r.refuse(path, &.{"has no version"});
            return null;
        }
        var ok = true;
        if (resolved) |url| {
            if (!try source.inRegistryLayout(r.a, url, e.name, e.version)) {
                r.refuse(path, &.{ url, not_registry });
                ok = false;
            }
        }
        const text = integrity orelse {
            r.refuse(path, &.{"has no integrity; nothing pins its bytes"});
            return null;
        };
        switch (try sri.parse(r.a, text)) {
            .pin => |p| e.pin = p,
            .sha1 => {
                r.refuse(path, &.{ e.name, "@", e.version, ": integrity is sha1, which is not a pin these rules accept; delete the entry from package-lock.json and run npm install to record the registry's sha512" });
                return null;
            },
            .two => |algo| {
                r.refuse(path, &.{ "integrity has two ", @tagName(algo), " hashes" });
                return null;
            },
            .malformed => {
                r.refuse(path, &.{ "integrity ", text, " is not sha512-, sha384- or sha256-<base64>" });
                return null;
            },
        }
        if (!ok) return null;
        e.tarball = try source.tarball(r.a, e.name, e.version);
        return e;
    }

    /// Refuses the entry at `path` when `resolved` is a `file:`, git or other source that is not a URL, and says so.
    fn refuseSource(r: *Reader, path: []const u8, resolved: []const u8) bool {
        switch (source.kindOf(resolved)) {
            .url => return false,
            .file => r.refuse(path, &.{ "resolved ", resolved, " is a file: source; only registry packages and workspace members are read. Publish it, or make it a workspace member" }),
            .git => r.refuse(path, &.{ "is a git dependency (", resolved, "); only registry packages are downloaded. Publish it to the registry" }),
            .other => r.refuse(path, &.{ resolved, not_registry }),
        }
        return true;
    }

    /// Adds the registry package `e`, pinned by `pin`, to its `name@version`'s download; false, with a refusal, when an earlier entry of
    /// that `name@version` has another pin.
    fn download(r: *Reader, e: Entry, pin: Pin) Allocator.Error!bool {
        const key = try std.fmt.allocPrint(r.a, "{s}@{s}", .{ e.name, e.version });
        const slot = try r.at.getOrPut(r.a, key);
        if (!slot.found_existing) {
            slot.value_ptr.* = r.downloads.items.len;
            try r.downloads.append(r.a, .{ .name = e.name, .version = e.version, .pin = pin, .tarball = e.tarball, .paths = &.{} });
            try r.paths.append(r.a, .empty);
        }
        const d = r.downloads.items[slot.value_ptr.*];
        const p = &r.paths.items[slot.value_ptr.*];
        if (!d.pin.eql(pin)) {
            r.refuse(e.path, &.{ key, " has two integrities (", d.pin.text, " at ", p.items[0], ", ", pin.text, " at ", e.path, ")" });
            return false;
        }
        try p.append(r.a, e.path);
        return true;
    }
};

const not_registry = " is not a package of the npm registry; only registry packages are downloaded. Publish it to the registry";

/// The fields of one entry, read with their types checked: a field of another type is refused and clears `ok`.
const Fields = struct {
    r: *Reader,
    path: []const u8,
    object: std.json.ObjectMap,
    ok: bool = true,

    /// `e`, the root or a member, with the fields only those entries have read; null when one is refused.
    fn top(f: *Fields, e: Entry) Allocator.Error!?Entry {
        var out = e;
        out.dev_dependencies = try f.map("devDependencies");
        out.bundle_dependencies = try f.list("bundleDependencies");
        return if (f.ok) out else null;
    }

    fn wrong(f: *Fields, key: []const u8, what: []const u8) void {
        f.ok = false;
        f.r.refuse(f.path, &.{ key, " is not ", what });
    }

    fn string(f: *Fields, key: []const u8) ?[]const u8 {
        return switch (f.object.get(key) orelse return null) {
            .string => |s| s,
            else => {
                f.wrong(key, "a string");
                return null;
            },
        };
    }

    fn flag(f: *Fields, key: []const u8) bool {
        return switch (f.object.get(key) orelse return false) {
            .bool => |b| b,
            else => {
                f.wrong(key, "true or false");
                return false;
            },
        };
    }

    /// A list of strings, or one string as a list of one (as npm reads `os`, `cpu` and `libc`).
    fn list(f: *Fields, key: []const u8) Allocator.Error![]const []const u8 {
        switch (f.object.get(key) orelse return &.{}) {
            .string => |s| {
                const one = try f.r.a.alloc([]const u8, 1);
                one[0] = s;
                return one;
            },
            .array => |items| {
                const out = try f.r.a.alloc([]const u8, items.items.len);
                for (items.items, out) |item, *o| switch (item) {
                    .string => |s| o.* = s,
                    else => {
                        f.wrong(key, "a list of strings");
                        return &.{};
                    },
                };
                return out;
            },
            else => {
                f.wrong(key, "a list of strings");
                return &.{};
            },
        }
    }

    /// An object whose values are strings, as pairs in the order of the file.
    fn map(f: *Fields, key: []const u8) Allocator.Error![]const Pair {
        switch (f.object.get(key) orelse return &.{}) {
            .object => |o| {
                const out = try f.r.a.alloc(Pair, o.count());
                for (o.keys(), o.values(), out) |k, v, *p| switch (v) {
                    .string => |s| p.* = .{ .key = k, .value = s },
                    else => {
                        f.wrong(key, "an object of strings");
                        return &.{};
                    },
                };
                return out;
            },
            else => {
                f.wrong(key, "an object of strings");
                return &.{};
            },
        }
    }
};
