//! The `rules_toml` module of the build engine (engine/README.md): `RULES.toml`, the one file at the root of a repository that holds its
//! cells, external cells, cell aliases, ignored paths, platforms, toolchains, globals, declared config keys, platform detectors and the
//! settings of npm packages (`[npm]`). docs/rules-toml.md is its schema.
//!
//! - this file: what a load gives (`Rules` and the values it holds) and how it fails (`Refusal`, `Class`); `Rules.readConfig`, which
//!   refuses a read of a key the file does not declare; `configKeysDigest`, the digest of the declared keys and their values that a target
//!   key includes.
//! - load.zig: `load`, the text of the file to `Rules`, each malformed shape refused with a `Refusal` that names its file, line and key.
//! - tree_digest.zig: `treeDigest`, the digest of the tree of an external cell, and `verifyTree`, which refuses a tree whose digest is not
//!   the `sha256` the cell's entry pins.

const std = @import("std");
const loader = @import("load.zig");
const tree_digest = @import("tree_digest.zig");
const Allocator = std.mem.Allocator;

pub const load = loader.load;
pub const TreeFile = tree_digest.File;
pub const treeDigest = tree_digest.treeDigest;
pub const verifyTree = tree_digest.verifyTree;

/// The class of a fault.
pub const Class = enum {
    /// The text is not TOML 1.0.
    toml_syntax,
    /// A key the schema does not have: a misspelled section, or a field an entry does not have.
    unknown_key,
    /// A section of .buckconfig with no equivalent in RULES.toml.
    gone_section,
    /// A section of .buckconfig that a key of RULES.toml replaces.
    moved_section,
    /// A value of another TOML type than the schema gives the key.
    wrong_type,
    /// A field an entry must have and does not.
    missing_key,
    /// A value of the right TOML type that the schema does not accept: a malformed name, path, commit or digest, an empty text, an unknown
    /// build file name or config type.
    bad_value,
    /// A config default outside the type its key declares.
    config_type_mismatch,
    /// A read of a config key that RULES.toml does not declare.
    undeclared_config_key,
    /// Cell aliases that lead back to the alias they start from.
    alias_cycle,
    /// Two cells with one path.
    duplicate_path,
    /// A name given twice: an external cell or an alias with the name of a cell, an execution platform listed twice.
    duplicate_name,
    /// A name that names nothing: an alias of no cell, an execution platform or a detector's platform not in [platforms].
    unknown_name,
    /// The tree of an external cell holds a path that no line of its digest can name: a path with a newline or a backslash.
    tree_path,
    /// The tree of an external cell is not the tree its `sha256` pins: a file added, removed or changed.
    tree_digest_mismatch,
};

pub const Refusal = struct {
    class: Class = .toml_syntax,
    /// The file the fault is in: the file `load` was handed, or the file of a config read (`Rules.readConfig`).
    file: []const u8 = "",
    /// The line of the fault, from 1. For an item of an array, the line of the array's key (the tree holds no line for an item).
    line: u32 = 0,
    /// The key of the fault, dotted from the top of the file (`external_cells.zlib.commit`, `platform_detectors[1].platform`); empty for
    /// a fault of the TOML syntax.
    key: []const u8 = "",
    /// `<file>:<line>: <key>: <why>`, or `<file>:<line>: <why>` when there is no key.
    message: []const u8 = "",
};

pub const Error = error{ OutOfMemory, InvalidRules };

pub const BuildFileName = enum { RULES, BUCK };

pub const ConfigType = enum { string, int, bool, list };

pub const ConfigValue = union(ConfigType) {
    string: []const u8,
    int: i64,
    bool: bool,
    list: []const []const u8,
};

pub const Cell = struct { name: []const u8, path: []const u8, line: u32 };

pub const ExternalCell = struct {
    name: []const u8,
    git: []const u8,
    /// 40 lowercase hexadecimal digits.
    commit: []const u8,
    /// The directory of the commit that is the cell, a path; empty for the root of the commit (no `subdir`, or `subdir = "."`).
    subdir: []const u8 = "",
    /// The digest (`treeDigest`) of the cell's tree, the commit unpacked and `subdir` of it: 64 lowercase hexadecimal digits.
    sha256: []const u8,
    /// The line of the entry's table.
    line: u32,
    /// The line of its `sha256`, where a refusal of the tree points.
    sha256_line: u32,
};

/// An entry `name = "target"`: a cell alias (the target is a cell, an external cell or an alias), a platform or a toolchain (the target
/// is a target label).
pub const Named = struct { name: []const u8, target: []const u8, line: u32 };

pub const ConfigKey = struct {
    name: []const u8,
    type: ConfigType,
    default: ConfigValue,
    doc: []const u8,
    line: u32,
};

pub const PlatformDetector = struct { path: []const u8, platform: []const u8, line: u32 };

/// The `[npm]` section (docs/design/npm-from-package-lock.md, section 1, "The settings"): where npm packages are downloaded from, and the
/// cap of a download whose pin has no size. Each has its default when the section, or its key, is absent.
pub const Npm = struct {
    /// An `https` URL with no `/` at its end: a package's tarball is `<registry>/<name>/-/<base>-<version>.tgz`.
    registry: []const u8 = default_registry,
    /// At least 1.
    max_download_bytes: u64 = default_max_download_bytes,

    pub const default_registry = "https://registry.npmjs.org";
    /// 256 MiB.
    pub const default_max_download_bytes: u64 = 256 << 20;
};

/// Where a config key is read: a file and a line of it.
pub const Site = struct { file: []const u8, line: u32 };

pub const Rules = struct {
    /// The file the rules were loaded from, as `load` was handed it.
    file: []const u8,
    build_file_name: BuildFileName = .RULES,
    /// The one `.bzl` file whose symbols each build file sees: a path of the repository, or `cell//path` for a file of a cell.
    globals: ?[]const u8 = null,
    ignore: []const []const u8 = &.{},
    /// The names of the platforms that can run actions, in the order of the file; each is in `platforms`.
    execution_platforms: []const []const u8 = &.{},
    /// Each list below is in the order of the file, except `config`.
    cells: []const Cell = &.{},
    external_cells: []const ExternalCell = &.{},
    cell_aliases: []const Named = &.{},
    platforms: []const Named = &.{},
    toolchains: []const Named = &.{},
    /// Sorted by name, in byte order.
    config: []const ConfigKey = &.{},
    /// The first that matches a package gives its platform.
    platform_detectors: []const PlatformDetector = &.{},
    npm: Npm = .{},

    /// Whether RULES.toml declares the config key `key`.
    pub fn declares(self: *const Rules, key: []const u8) bool {
        for (self.config) |c| if (std.mem.eql(u8, c.name, key)) return true;
        return false;
    }

    /// The value of the config key `key`, read at `site`. A key RULES.toml does not declare is refused (`undeclared_config_key`) with the
    /// file and line of the read; the message is allocated from `arena`.
    pub fn readConfig(self: *const Rules, arena: Allocator, key: []const u8, site: Site, refusal: *Refusal) Error!ConfigValue {
        for (self.config) |c| {
            if (std.mem.eql(u8, c.name, key)) return c.default;
        }
        return loader.refuse(arena, refusal, .undeclared_config_key, site.file, site.line, &.{key}, &.{ "the key is read, but ", self.file, " does not declare it in [config]" });
    }
};

/// The digest of the declared config keys and their values that a target key includes: SHA-256 over the encoding docs/rules-toml.md
/// gives ("The digest of the configuration keys"). `rules.config` is sorted by name, so the order of the keys in the file does not change
/// it; a `doc` is not part of it.
pub fn configKeysDigest(rules: *const Rules) [32]u8 {
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    h.update("rules-config-keys-1\x00");
    for (rules.config) |c| {
        h.update(c.name);
        h.update("\x00");
        h.update(@tagName(c.type));
        h.update("\x00");
        switch (c.default) {
            .string => |s| digestString(&h, s),
            .int => |i| {
                var b: [8]u8 = undefined;
                std.mem.writeInt(i64, &b, i, .little);
                h.update(&b);
            },
            .bool => |x| h.update(if (x) "\x01" else "\x00"),
            .list => |items| {
                digestLength(&h, items.len);
                for (items) |s| digestString(&h, s);
            },
        }
    }
    return h.finalResult();
}

fn digestLength(h: *std.crypto.hash.sha2.Sha256, n: usize) void {
    var b: [8]u8 = undefined;
    std.mem.writeInt(u64, &b, n, .little);
    h.update(&b);
}

fn digestString(h: *std.crypto.hash.sha2.Sha256, s: []const u8) void {
    digestLength(h, s.len);
    h.update(s);
}

