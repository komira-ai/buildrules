//! The `labels` module of the build engine (engine/README.md): labels, target patterns and configured labels, parsed and printed the way
//! Buck2 parses and prints them; and the cell resolver that maps paths, cell aliases and load strings to cells.
//!
//! - this file: what a parse gives (`Label`, `Pattern`, `ConfiguredLabel`, `CellPath`), their canonical text (`text`), whether a pattern
//!   matches a label (`Pattern.matches`), and how a parse or a resolver fails (`Failure`, `Class`, `Error`).
//! - label.zig: the grammar. `parsePattern`, `parseConfigured` and `parseLoad` read text into the written forms (`Written`,
//!   `WrittenConfigured`, `WrittenLoad`), which still hold the cell alias as written; `checkTargetName` and `checkProviderName`.
//! - cells.zig: `Resolver`, built from a loaded `RULES.toml`. It resolves a written form to the forms of this file (cell aliases to cell
//!   names, a relative package against the package it is read in), maps a path of the repository to its cell, package or ignore entry, and
//!   lists the packages a recursive pattern holds.
//! - glob.zig: the `ignore` entries of RULES.toml, compiled and matched.
//!
//! Upstream: the grammar and every message quoted as Buck2's are those of facebook/buck2 at commit
//! 5b3b13d3eacefe325bf971369197e33c5f4b3968 (app/buck2_core/src/pattern, target, provider, configuration and cells,
//! app/buck2_fs/src/paths, app/buck2_interpreter/src/parse_import.rs, app/buck2_common/src/ignores). Where Buck2 wraps a message in a
//! context ("Error parsing target pattern `x`"), `Failure.input` holds the `x` and `Failure.message` the message under the context.
//!
//! Everything a parse returns and every message is allocated from the allocator it is handed, meant to be an arena freed as a whole.
//! Parts of the result that are slices of the input stay slices of the input.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const label = @import("label.zig");
pub const cells = @import("cells.zig");
pub const glob = @import("glob.zig");

pub const Resolver = cells.Resolver;

/// The class of a failure. A caller matches on the class, never on the message.
pub const Class = enum {
    /// Buck2's `UnexpectedFormat`: no `:`, no trailing `/...` and not `...`, where a target name is not inferred.
    unexpected_format,
    /// Buck2's `PackageIsEmpty`: a target name inferred from a path with no last part.
    package_is_empty,
    /// Buck2's `AbsoluteRequired`: a relative pattern where only `//`, `cell//` (or, for a build file, `:name`) is accepted.
    absolute_required,
    /// Buck2's `PackageTrailingSlash`.
    package_trailing_slash,
    /// Buck2's `TargetLiteralRequired`: a package or recursive pattern where a label is required; also a package or recursive pattern
    /// with a configuration, which Buck2 refuses with its own message.
    literal_required,
    /// Buck2's `PossibleMacroUsage`.
    possible_macro_usage,
    /// A `?modifier` suffix, which Buck2 accepts only on the commands that take modifiers.
    modifiers,
    /// `[` with no `]` closing it, or text after a `]` that does not open another `[`.
    unclosed_providers,
    /// Buck2's `InvalidProviderName`: a sub-target name with a character outside its set.
    provider_name,
    /// Buck2's `TargetNameError`: a target name too long, with a character outside its set, `_eqsb_` or `...`.
    target_name,
    /// Buck2's `PathError`: a package path or a load path that is absolute, has a backslash, an empty part, or a `.` or `..` part.
    path,
    /// Buck2's `InvalidCurrentPathWhenFileRelativeImport`: a relative package or load path that is not a forward relative path.
    relative_path,
    /// A buck1 `#flavor` suffix on a target (Buck2 refuses it with its own message: a sub-target is `[name]`).
    flavor,
    /// The configuration of a configured label: missing, or a label or hash Buck2 refuses.
    configuration,
    /// Buck2's `UnknownCellAlias`.
    unknown_cell_alias,
    /// Buck2's `ImportParseError`: a load string of no form Buck2 accepts.
    load_string,
    /// Buck2's `UnknownCellName`: a cell path of a cell RULES.toml does not declare.
    unknown_cell_name,
    /// Buck2's `NoRootCell`: RULES.toml has no cell at `.`.
    no_root_cell,
    /// Buck2's `DuplicatePaths`: a cell at the mount point of an external cell.
    duplicate_paths,
    /// Buck2's `AliasOnlyCell`: a cell alias whose value is neither a cell nor an alias of a cell.
    alias_only_cell,
    /// Buck2's `NestedInExternalCell`: a cell inside the mount point of an external cell.
    nested_in_external_cell,
    /// An `ignore` entry that is not a glob this module reads.
    bad_ignore,
    /// An absolute path outside the root of the checkout it is relativized against.
    outside_root,
};

pub const Failure = struct {
    class: Class = .unexpected_format,
    /// The text that failed: the pattern, label or load string handed to the parse, the alias or ignore entry of RULES.toml, or the path.
    input: []const u8 = "",
    /// The message, Buck2's text where Buck2 has one (each `Class` says which).
    message: []const u8 = "",
};

pub const Error = error{ OutOfMemory, InvalidLabel };

/// Fills `failure` with the class, the input and the message (the concatenation of `parts`), and answers `error.InvalidLabel`.
pub fn fail(a: Allocator, failure: *Failure, class: Class, input: []const u8, parts: []const []const u8) Error {
    const message = std.mem.concat(a, u8, parts) catch return error.OutOfMemory;
    failure.* = .{ .class = class, .input = input, .message = message };
    return error.InvalidLabel;
}

/// A path in a cell: `cell//path`. The path is relative to the cell's root, `/` between its parts, and empty for the root.
pub const CellPath = struct {
    cell: []const u8,
    path: []const u8,

    /// `cell//path`, Buck2's `CellPath` display.
    pub fn text(self: CellPath, a: Allocator) Allocator.Error![]const u8 {
        return std.mem.concat(a, u8, &.{ self.cell, "//", self.path });
    }

    pub fn eql(self: CellPath, other: CellPath) bool {
        return std.mem.eql(u8, self.cell, other.cell) and std.mem.eql(u8, self.path, other.path);
    }

    /// Whether `self` is `prefix` or below it: the same cell, and `prefix.path` a whole-part prefix of `self.path` (`a` is not a prefix
    /// of `ab`; the empty path is a prefix of every path). Buck2's `CellPathRef::starts_with`.
    pub fn startsWith(self: CellPath, prefix: CellPath) bool {
        return std.mem.eql(u8, self.cell, prefix.cell) and pathStartsWith(self.path, prefix.path);
    }
};

/// Whether `prefix` is `path` or a directory above it, part by part.
pub fn pathStartsWith(path: []const u8, prefix: []const u8) bool {
    if (prefix.len == 0) return true;
    if (!std.mem.startsWith(u8, path, prefix)) return false;
    return path.len == prefix.len or path[prefix.len] == '/';
}

/// A target with its sub-target path: `cell//package:name[a][b]`. `sub` is empty for the target's default outputs.
pub const Label = struct {
    cell: []const u8,
    package: []const u8,
    name: []const u8,
    sub: []const []const u8 = &.{},

    /// `cell//package:name` and one `[s]` per sub-target name, Buck2's `ProvidersLabel` display.
    pub fn text(self: Label, a: Allocator) Allocator.Error![]const u8 {
        return std.mem.concat(a, u8, &.{ self.cell, "//", self.package, ":", self.name, try subText(a, self.sub) });
    }

    pub fn eql(self: Label, other: Label) bool {
        if (!std.mem.eql(u8, self.cell, other.cell) or !std.mem.eql(u8, self.package, other.package)) return false;
        if (!std.mem.eql(u8, self.name, other.name) or self.sub.len != other.sub.len) return false;
        for (self.sub, other.sub) |x, y| {
            if (!std.mem.eql(u8, x, y)) return false;
        }
        return true;
    }

    pub fn packagePath(self: Label) CellPath {
        return .{ .cell = self.cell, .path = self.package };
    }
};

/// `[a][b]`: each sub-target name in brackets, outermost first.
pub fn subText(a: Allocator, sub: []const []const u8) Allocator.Error![]const u8 {
    var len: usize = 0;
    for (sub) |s| len += s.len + 2;
    const out = try a.alloc(u8, len);
    var i: usize = 0;
    for (sub) |s| {
        out[i] = '[';
        @memcpy(out[i + 1 ..][0..s.len], s);
        out[i + 1 + s.len] = ']';
        i += s.len + 2;
    }
    return out;
}

/// A target pattern: one target (`cell//p:n`, with sub-targets), every target of one package (`cell//p:`), or every target of a
/// directory and the directories below it in the same cell (`cell//p/...`, `cell//...`).
pub const Pattern = union(enum) {
    target: Label,
    package: CellPath,
    recursive: CellPath,

    /// Buck2's `ParsedPattern` display: `cell//p:n[s]`, `cell//p:`, `cell//p/...`, and `cell//...` for the root of a cell.
    pub fn text(self: Pattern, a: Allocator) Allocator.Error![]const u8 {
        return switch (self) {
            .target => |l| l.text(a),
            .package => |p| std.mem.concat(a, u8, &.{ p.cell, "//", p.path, ":" }),
            .recursive => |p| std.mem.concat(a, u8, &.{ p.cell, "//", p.path, if (p.path.len == 0) "..." else "/..." }),
        };
    }

    /// Whether the pattern holds the target of `l` (its sub-targets are not compared): Buck2's `ParsedPattern::matches`. A target pattern
    /// holds the one target; a package pattern the targets of that package and not of the packages below it; a recursive pattern the
    /// targets of its directory and below it, in its cell only.
    pub fn matches(self: Pattern, l: Label) bool {
        return switch (self) {
            .target => |t| t.packagePath().eql(l.packagePath()) and std.mem.eql(u8, t.name, l.name),
            .package => |p| p.eql(l.packagePath()),
            .recursive => |p| l.packagePath().startsWith(p),
        };
    }
};

/// The configuration of a configured label: a platform label and the hash of its constraints (`cfg//:linux#0123456789abcdef`), a
/// platform label with no hash (as a pattern writes it), or one of Buck2's built-in configurations (`<unbound>`, `<unbound_exec>`,
/// `<unspecified>`, `<unspecified_exec>`), which have no hash.
pub const Configuration = struct {
    name: []const u8,
    /// 16 hexadecimal digits, as written.
    hash: ?[]const u8 = null,

    pub fn text(self: Configuration, a: Allocator) Allocator.Error![]const u8 {
        return std.mem.concat(a, u8, &.{ self.name, if (self.hash == null) "" else "#", self.hash orelse "" });
    }
};

/// A label with its configuration, and the execution configuration of a toolchain dependency: `cell//p:n[s] (cfg)` or
/// `cell//p:n (cfg) (exec)`, Buck2's `ConfiguredTargetLabel` display (which `ConfiguredProvidersLabel` shares).
pub const ConfiguredLabel = struct {
    label: Label,
    cfg: Configuration,
    exec: ?Configuration = null,

    pub fn text(self: ConfiguredLabel, a: Allocator) Allocator.Error![]const u8 {
        const l = try self.label.text(a);
        const c = try self.cfg.text(a);
        const e = if (self.exec) |x| try x.text(a) else "";
        return std.mem.concat(a, u8, &.{ l, " (", c, ")", if (self.exec == null) "" else " (", e, if (self.exec == null) "" else ")" });
    }
};
