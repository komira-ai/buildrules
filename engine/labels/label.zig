//! The grammar of labels, target patterns, configured labels and load strings, as Buck2 reads them (labels.zig names the upstream
//! commit). A parse gives a written form: the cell alias as written (one leading `@` dropped), the package as written and checked, and
//! the target, package or recursive kind. cells.zig resolves a written form to the cell names and packages of labels.zig.
//!
//! A pattern is read in this order, Buck2's: the configuration suffix (configured labels only), a `?modifier` (refused; the text is cut
//! at the `?`, and more than one `?` in the text is an error), the cell alias (up to the first `//` of what is left), the target (after
//! the first `:`; its `[sub]` names, then its name), else a trailing `/...` or `...`, else a path whose last part names the target
//! (`Mode.relative` only); then the package (a trailing `/`, dropped in `Mode.relative` only). A configured label whose target is a
//! package or recursive pattern is refused next, then its configuration is read; then comes whether a relative form is accepted where
//! the pattern is read, and last the package path.

const std = @import("std");
const labels = @import("labels.zig");
const Allocator = std.mem.Allocator;
const Class = labels.Class;
const Failure = labels.Failure;
const Error = labels.Error;

fn fail(a: Allocator, failure: *Failure, class: Class, input: []const u8, parts: []const []const u8) Error {
    return labels.fail(a, failure, class, input, parts);
}

/// Where a pattern is read, and so which relative forms it may take.
pub const Mode = enum {
    /// Buck2's `RequireAbsolute`: `cell//...` or `//...` only (an attribute default in a `.bzl` file).
    absolute,
    /// Buck2's `AllowLimitedRelative`: also `:name`, a target of the package it is read in (an attribute of a build file).
    limited_relative,
    /// Buck2's `parse_relaxed`, the command line: also a path relative to the package it is read in (`foo:bar`, `foo/...`, `...`), and
    /// a path with no `:`, whose last part names the target (`foo/bar` is `foo/bar:bar`); one trailing `/` of a package is dropped.
    relative,
    /// Buck2's `parse_not_relaxed` with `AllowRelative`, a literal of a query: a path relative to the package it is read in (`foo:bar`,
    /// `foo/...`, `...`), but no target named by the last part of a path and no trailing `/` of a package, as in `limited_relative`.
    relative_strict,
};

pub const Target = struct {
    name: []const u8,
    /// The sub-target names, outermost first: `[a][b]` is `a`, `b`.
    sub: []const []const u8 = &.{},
};

pub const Kind = union(enum) {
    target: Target,
    package,
    recursive,
};

/// A pattern as written.
pub const Written = struct {
    /// null: no `//`, relative to the package it is read in. Empty: `//`, the cell it is read in. Else the cell alias before `//`, with
    /// one leading `@` dropped.
    cell: ?[]const u8,
    /// The package path; relative to the package it is read in when `cell` is null.
    package: []const u8,
    kind: Kind,
    /// Whether a `?modifier` followed the pattern (cut off here). `checkPattern` refuses it once the rest of the pattern is checked.
    modifiers: bool = false,

    /// The pattern as Buck2 prints it, with the cell as written: `cell//p:n[s]`, `//p:`, `cell//p/...`, `//...`, `:n`, `p/...`.
    pub fn text(self: Written, a: Allocator) Allocator.Error![]const u8 {
        const cell = self.cell orelse "";
        const sep = if (self.cell == null) "" else "//";
        return switch (self.kind) {
            .target => |t| std.mem.concat(a, u8, &.{ cell, sep, self.package, ":", t.name, try labels.subText(a, t.sub) }),
            .package => std.mem.concat(a, u8, &.{ cell, sep, self.package, ":" }),
            .recursive => std.mem.concat(a, u8, &.{ cell, sep, self.package, if (self.package.len == 0) "..." else "/..." }),
        };
    }
};

/// A configured label as written: a target with its sub-targets, then ` (cfg)`, and ` (exec)` for a toolchain dependency.
pub const WrittenConfigured = struct {
    target: Written,
    cfg: labels.Configuration,
    exec: ?labels.Configuration = null,
};

/// A load string as written: a file of a cell (`@cell//pkg:file.bzl`, `//pkg:file.bzl`, `@cell//dir/file.bzl`), or a file relative to
/// the directory of the file that loads it (`:file.bzl`, `file.bzl`, `dir/file.bzl`).
pub const WrittenLoad = struct {
    /// null: relative to the directory of the loading file. Empty: the cell of the loading file. Else the alias after `@`.
    cell: ?[]const u8,
    /// The path of the file in its cell, or below the loading file's directory.
    path: []const u8,
    /// The path as written after `//` (before `:` when there is one), which `checkLoad` checks; empty for a relative load.
    written: []const u8 = "",
};

/// Whether a load string may name a file relative to the loading file (Buck2's `RelativeImports`).
pub const Relative = enum { allow, disallow };

/// Buck2's built-in configurations, which carry no hash.
pub const builtin_configurations = [_][]const u8{ "<unbound>", "<unbound_exec>", "<unspecified>", "<unspecified_exec>" };

/// The most bytes in a target name (Buck2's `MAX_NAME_LEN`).
pub const max_target_name = 65535;

/// The most bytes in a configuration label (Buck2's `BoundConfigurationLabel`).
pub const max_configuration_label = 1000;

pub const msg = struct {
    pub const unexpected_format = "Expected pattern to contain `:`, trailing `/...` or literal `...`.";
    pub const package_is_empty = "Package is empty";
    pub const absolute_required = "Target pattern must be absolute (e.g. `//package:target`). Relative patterns like `:target` are not permitted in this context.";
    pub const package_trailing_slash = "Packages may not end with a trailing `/` (except when provided on the command line where it's tolerated)";
    pub const possible_macro_usage = "You may be trying to use a macro instead of a target pattern. Macro usage is invalid here";
    pub const many_modifiers = "Expected at most one ? in pattern, question marks in file, target, modifier, or cell names are not supported";
    pub const modifiers = "The ?modifier syntax is unsupported for this command";
    pub const unclosed_providers = "target pattern with `[` must end with `]` to mark end of providers set label";
    pub const no_configuration = "a configured label ends with its configuration in parentheses: `cell//package:name (configuration)`";
    pub const not_relative = "expected a relative path but got an absolute path instead";
    pub const backslash = "Relative path contains a backslash";
    pub const empty_component = "Relative path contains an empty path component";
    pub const not_normalized = "expected a normalized path but got an un-normalized path instead";
    pub const import_format = "Unable to parse import spec. Expected format `(@<cell>)//package/name:filename.bzl` or `:filename.bzl`";
};

const Parser = struct {
    a: Allocator,
    input: []const u8,
    failure: *Failure,
    mode: Mode,
    /// The pattern text `pattern` was given, which a flavor error quotes.
    full: []const u8 = "",
    /// The configuration groups of a configured label, which Buck2 reads before it refuses an ambiguous pattern (`readPattern` does so).
    groups: ?SplitConfiguration = null,

    fn refuse(p: *Parser, class: Class, parts: []const []const u8) Error {
        return labels.fail(p.a, p.failure, class, p.input, parts);
    }

    /// A pattern after its configuration suffix, up to its package path, which `checkPattern` checks.
    fn pattern(p: *Parser, s: []const u8) Error!Written {
        const w = try p.readPattern(s);
        try p.requireAbsolute(w);
        return w;
    }

    /// `pattern` without its check that a relative form is accepted.
    fn readPattern(p: *Parser, s: []const u8) Error!Written {
        p.full = s;
        if (std.mem.count(u8, s, "?") > 1) return p.refuse(.modifiers, &.{msg.many_modifiers});
        const modifiers = std.mem.indexOfScalar(u8, s, '?');
        // The modifiers come off before the cell alias is split at `//`, so a modifier may be qualified with a cell.
        const text = if (modifiers) |q| s[0..q] else s;
        var cell: ?[]const u8 = null;
        var rest = text;
        if (std.mem.indexOf(u8, text, "//")) |i| {
            const alias = text[0..i];
            cell = if (alias.len > 0 and alias[0] == '@') alias[1..] else alias;
            rest = text[i + 2 ..];
        }
        var w: Written = if (std.mem.indexOfScalar(u8, rest, ':')) |c| blk: {
            const after = rest[c + 1 ..];
            if (after.len == 0) break :blk .{ .cell = cell, .package = try p.package(rest[0..c]), .kind = .package };
            const t = try p.target(after);
            break :blk .{ .cell = cell, .package = try p.package(rest[0..c]), .kind = .{ .target = t } };
        } else if (std.mem.endsWith(u8, rest, "/..."))
            .{ .cell = cell, .package = rest[0 .. rest.len - 4], .kind = .recursive }
        else if (std.mem.eql(u8, rest, "..."))
            .{ .cell = cell, .package = "", .kind = .recursive }
        else if (rest.len == 0)
            return p.refuse(.unexpected_format, &.{msg.unexpected_format})
        else blk: {
            if (p.groups) |g| _ = try p.readConfiguration(g, modifiers != null);
            break :blk try p.ambiguous(cell, rest);
        };

        w.modifiers = modifiers != null;
        return w;
    }

    /// The configuration of a configured label and its execution configuration, read in Buck2's order: a `?modifier` is refused with a
    /// platform configuration.
    fn readConfiguration(p: *Parser, g: SplitConfiguration, modifiers: bool) Error!struct { cfg: labels.Configuration, exec: ?labels.Configuration } {
        const cfg = try configuration(p, g.cfg);
        const exec = if (g.exec) |e| try configuration(p, e) else null;
        if (modifiers and !isBuiltin(cfg.name)) return p.refuse(.modifiers, &.{"Modifiers incompatible with explicit configuration"});
        return .{ .cfg = cfg, .exec = exec };
    }

    /// A pattern with no cell is relative: whether `mode` accepts that.
    fn requireAbsolute(p: *Parser, w: Written) Error!void {
        const adjacent = w.package.len == 0 and w.kind == .target;
        const relative = p.mode == .relative or p.mode == .relative_strict;
        if (w.cell == null and ((!relative and !adjacent) or p.mode == .absolute))
            return p.refuse(.absolute_required, &.{msg.absolute_required});
    }

    /// Buck2's `is_buck1_flavored_target`: `name#flavors` is a target name and a comma-separated list of flavors, each a non-empty run of
    /// letters, digits and `-_.`. Any other `#` stays in the text, which is later refused as an invalid target name.
    fn isFlavored(p: *Parser, name: []const u8, flavors: []const u8) Error!bool {
        var scratch: Failure = .{};
        checkTargetName(p.a, name, p.input, &scratch) catch |e| switch (e) {
            error.OutOfMemory => return e,
            error.InvalidLabel => return false,
        };
        var each = std.mem.splitScalar(u8, flavors, ',');
        while (each.next()) |flavor| {
            if (flavor.len == 0) return false;
            for (flavor) |c| {
                if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "-_.", c) == null) return false;
            }
        }
        return true;
    }

    /// A path with no `:`, no trailing `/...` and not `...`: on the command line the last part of the path names the target.
    fn ambiguous(p: *Parser, cell: ?[]const u8, s: []const u8) Error!Written {
        // Buck2 looks for a `#` only with a `[`: without one, a `#` is a character of the (invalid) last part of the path, as in `data#1.json`.
        const split: Target = if (std.mem.indexOfScalar(u8, s, '[') != null) try p.providers(s) else .{ .name = s };
        if (p.mode != .relative) {
            if (isMacro(split.name)) return p.refuse(.possible_macro_usage, &.{msg.possible_macro_usage});
            return p.refuse(.unexpected_format, &.{msg.unexpected_format});
        }
        const pkg = try p.package(split.name);
        // Buck2 names the target by the last part of the path that is a name: empty and `.` parts are passed over, and a last `..`, like
        // no part at all, names none. The package path is checked after (`checkPattern`).
        var parts = std.mem.splitBackwardsScalar(u8, pkg, '/');
        const last = while (parts.next()) |part| {
            if (part.len > 0 and !std.mem.eql(u8, part, ".")) break part;
        } else "";
        if (last.len == 0 or std.mem.eql(u8, last, ".."))
            return p.refuse(.package_is_empty, &.{msg.package_is_empty});
        try checkTargetName(p.a, last, p.input, p.failure);
        return .{ .cell = cell, .package = pkg, .kind = .{ .target = .{ .name = last, .sub = split.sub } } };
    }

    /// The text after `:`: a name and its sub-targets.
    fn target(p: *Parser, s: []const u8) Error!Target {
        const t = try p.providers(s);
        try checkTargetName(p.a, t.name, p.input, p.failure);
        return t;
    }

    /// `name[a][b]` split into the name and the sub-target names, each checked.
    fn providers(p: *Parser, s: []const u8) Error!Target {
        if (std.mem.indexOfScalar(u8, s, '#')) |h| {
            const flavors = s[h + 1 ..];
            if (try p.isFlavored(s[0..h], flavors)) return p.refuse(.flavor, &.{
                "buck1 flavor `#", flavors, "` on `", p.full,
                "` is not supported: write a secondary output as a subtarget (`[name]`) and pick the platform with a mode file, `--target-platforms` or `-m`",
            });
        }
        const open = std.mem.indexOfScalar(u8, s, '[') orelse return .{ .name = s };
        var sub: std.ArrayList([]const u8) = .empty;
        var rest = s[open + 1 ..];
        while (true) {
            const close = std.mem.indexOfScalar(u8, rest, ']') orelse return p.refuse(.unclosed_providers, &.{msg.unclosed_providers});
            try checkProviderName(p.a, rest[0..close], p.input, p.failure);
            try sub.append(p.a, rest[0..close]);
            rest = rest[close + 1 ..];
            if (rest.len == 0) break;
            if (rest[0] != '[') return p.refuse(.unclosed_providers, &.{msg.unclosed_providers});
            rest = rest[1..];
        }
        return .{ .name = s[0..open], .sub = sub.items };
    }

    /// A package as written: a trailing `/` is dropped on the command line and refused elsewhere.
    fn package(p: *Parser, s: []const u8) Error![]const u8 {
        if (!std.mem.endsWith(u8, s, "/")) return s;
        if (p.mode == .relative) return s[0 .. s.len - 1];
        return p.refuse(.package_trailing_slash, &.{msg.package_trailing_slash});
    }
};

/// Buck2's `reject_ambiguity`: a text with all of `$`, ` `, `(` and `)` looks like a macro.
fn isMacro(s: []const u8) bool {
    for ("$ ()") |c| {
        if (std.mem.indexOfScalar(u8, s, c) == null) return false;
    }
    return true;
}

/// Why `s` is not a forward relative path (Buck2's `verify_relative_path`, in its order: a leading `/`, a backslash, then part by part an
/// empty part or a `.` or `..` part), or null when it is one. The empty path is the root.
pub fn pathFault(s: []const u8) ?[]const u8 {
    if (s.len == 0) return null;
    if (s[0] == '/') return msg.not_relative;
    if (std.mem.indexOfScalar(u8, s, '\\') != null) return msg.backslash;
    var parts = std.mem.splitScalar(u8, s, '/');
    while (parts.next()) |part| {
        if (part.len == 0) return msg.empty_component;
        if (std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return msg.not_normalized;
    }
    return null;
}

/// Parses a target pattern read in `mode`. A failure fills `failure` (its input is `input`) and answers `error.InvalidLabel`. It is
/// `lexPattern` and then `checkPattern`.
pub fn parsePattern(a: Allocator, input: []const u8, mode: Mode, failure: *Failure) Error!Written {
    const w = try lexPattern(a, input, mode, failure);
    try checkPattern(a, input, w, failure);
    return w;
}

/// The first steps of `parsePattern`: all but the package path and a `?modifier`, which Buck2 checks once the cell alias is resolved
/// (cells.zig resolves it between the two steps).
pub fn lexPattern(a: Allocator, input: []const u8, mode: Mode, failure: *Failure) Error!Written {
    var p: Parser = .{ .a = a, .input = input, .failure = failure, .mode = mode };
    return p.pattern(input);
}

/// The last steps of `parsePattern`: the package path (Buck2's `PathError` when a cell is written; `relative_path` when it is
/// relative to the package read in), then a `?modifier`, which Buck2 refuses where modifiers are not taken.
pub fn checkPattern(a: Allocator, input: []const u8, w: Written, failure: *Failure) Error!void {
    if (pathFault(w.package)) |why| {
        if (w.cell == null)
            return fail(a, failure, .relative_path, input, &.{ "Invalid path `", w.package, "` for file relative import path. Should be a forward relative path." });
        return fail(a, failure, .path, input, &.{ why, ": `", w.package, "`" });
    }
    if (w.modifiers) return fail(a, failure, .modifiers, input, &.{msg.modifiers});
}

/// Parses a configured label: a target (`mode` says which relative forms it may take), ` (cfg)`, and ` (exec)` for a toolchain dependency.
/// It is `lexConfigured` and then `checkPattern` of its target.
pub fn parseConfigured(a: Allocator, input: []const u8, mode: Mode, failure: *Failure) Error!WrittenConfigured {
    const w = try lexConfigured(a, input, mode, failure);
    try checkPattern(a, input, w.target, failure);
    return w;
}

/// The first steps of `parseConfigured`: the target (as `lexPattern` reads it), which must be one target, not a package or recursive
/// pattern; then the configuration groups. A `?modifier` with a platform configuration is refused here, as Buck2 refuses it.
pub fn lexConfigured(a: Allocator, input: []const u8, mode: Mode, failure: *Failure) Error!WrittenConfigured {
    var p: Parser = .{ .a = a, .input = input, .failure = failure, .mode = mode };
    const split = splitConfiguration(input) orelse return p.refuse(.configuration, &.{msg.no_configuration});
    p.groups = split;
    const target = try p.readPattern(split.target);
    // Buck2 refuses this before it reads the configuration: a package or recursive pattern has nowhere to keep one.
    if (target.kind != .target) return p.refuse(.literal_required, &.{ "Configuration is not supported on package or recursive pattern `", input, "`" });
    const read = try p.readConfiguration(split, target.modifiers);
    try p.requireAbsolute(target);
    return .{ .target = target, .cfg = read.cfg, .exec = read.exec };
}

fn isBuiltin(name: []const u8) bool {
    for (builtin_configurations) |b| {
        if (std.mem.eql(u8, name, b)) return true;
    }
    return false;
}

pub const SplitConfiguration = struct { target: []const u8, cfg: []const u8, exec: ?[]const u8 };

/// Buck2's `split_cfg`: the text ends with `)`, and its last `(` follows a space; then the text before it, if it ends the same way, holds
/// a second group (`target (cfg) (exec)`). The groups are returned without their parentheses; null when the text has no group.
pub fn splitConfiguration(s: []const u8) ?SplitConfiguration {
    const last = group(s) orelse return null;
    const rest = s[0 .. last - 1];
    const inner = s[last + 1 .. s.len - 1];
    if (group(rest)) |first| return .{ .target = rest[0 .. first - 1], .cfg = rest[first + 1 .. rest.len - 1], .exec = inner };
    return .{ .target = rest, .cfg = inner, .exec = null };
}

/// The index of the `(` of a trailing ` (...)` group of `s`.
fn group(s: []const u8) ?usize {
    if (!std.mem.endsWith(u8, s, ")")) return null;
    const i = std.mem.lastIndexOfScalar(u8, s, '(') orelse return null;
    if (i == 0 or s[i - 1] != ' ') return null;
    return i;
}

/// One configuration group without its parentheses: `label#hash`, a built-in configuration, or a label with no hash.
fn configuration(p: *Parser, s: []const u8) Error!labels.Configuration {
    if (std.mem.indexOfScalar(u8, s, '#')) |h| {
        try configurationLabel(p, s[0..h]);
        const hash = s[h + 1 ..];
        const hex = for (hash) |c| {
            if (!std.ascii.isHex(c)) break false;
        } else true;
        if (hash.len != 16 or !hex) return p.refuse(.configuration, &.{ "Configuration hash must be 16 hex digits, got: `", hash, "`" });
        return .{ .name = s[0..h], .hash = hash };
    }
    if (!isBuiltin(s)) try configurationLabel(p, s);
    return .{ .name = s };
}

/// Buck2's `BoundConfigurationLabel::new`: not empty, at most 1000 bytes, printable ASCII with no space, `#`, `(` or `)`, and not a
/// built-in configuration.
fn configurationLabel(p: *Parser, s: []const u8) Error!void {
    if (s.len == 0) return p.refuse(.configuration, &.{"Configuration label is empty"});
    if (s.len > max_configuration_label) return p.refuse(.configuration, &.{ "Configuration label is too long: ", try debugString(p.a, s) });
    for (s) |c| {
        if (c <= ' ' or c >= 0x7f or c == '#' or c == '(' or c == ')')
            return p.refuse(.configuration, &.{ "Invalid characters in configuration label: ", try debugString(p.a, s) });
    }
    if (isBuiltin(s)) return p.refuse(.configuration, &.{ "Configuration label must not be equal to builtin configuration label: ", s });
}

/// `s` as Rust's `{:?}` prints a string: in double quotes, with `"` and `\` escaped, NUL, tab, line feed and carriage return as `\0`, `\t`,
/// `\n`, `\r`, other ASCII control bytes as `\u{..}`; other bytes as they are. (Rust also escapes the non-printable characters above ASCII,
/// such as U+200B; this writes their bytes as they are.)
pub fn debugString(a: Allocator, s: []const u8) Allocator.Error![]const u8 {
    var len: usize = 2;
    for (s) |c| len += escape(c).len;
    const out = try a.alloc(u8, len);
    out[0] = '"';
    var i: usize = 1;
    for (s) |c| {
        const e = escape(c);
        @memcpy(out[i..][0..e.len], e);
        i += e.len;
    }
    out[i] = '"';
    return out;
}

/// How `{:?}` writes the byte `c` (`debugString`).
fn escape(c: u8) []const u8 {
    const all = comptime blk: {
        @setEvalBranchQuota(100_000);
        var table: [256][]const u8 = undefined;
        for (&table, 0..) |*e, b| e.* = switch (b) {
            '"' => "\\\"",
            '\\' => "\\\\",
            '\t' => "\\t",
            '\n' => "\\n",
            '\r' => "\\r",
            0 => "\\0",
            1...8, 11, 12, 14...31, 127 => std.fmt.comptimePrint("\\u{{{x}}}", .{b}),
            else => &[_]u8{@intCast(b)},
        };
        break :blk table;
    };
    return all[c];
}

/// Whether `c` may be in a target name: Buck2's `TARGET_NAME_VALID_CHARS`, letters, digits and `_ , . = - \ / ~ @ ! + $`.
fn targetNameChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "_,.=-\\/~@!+$", c) != null;
}

/// Buck2's `TargetName::verify`, in its order: at most 65535 bytes; not empty and only the characters of `targetNameChar`; no `_eqsb_`;
/// not `...`. `input` is the failure's input.
pub fn checkTargetName(a: Allocator, name: []const u8, input: []const u8, failure: *Failure) Error!void {
    if (name.len > max_target_name) {
        const len = try std.fmt.allocPrint(a, "{d}", .{name.len});
        return fail(a, failure, .target_name, input, &.{ "Target name is ", len, " bytes long, which exceeds the limit of 65535" });
    }
    const valid = for (name) |c| {
        if (!targetNameChar(c)) break false;
    } else name.len > 0;
    if (!valid) {
        const open = std.mem.indexOfScalar(u8, name, '[');
        if (open != null and std.mem.indexOfScalar(u8, name[open.? + 1 ..], ']') != null)
            return fail(a, failure, .target_name, input, &.{ "found inner providers label when target names are expected. remove `[...]` portion of the target name from `", name, "`" });
        return fail(a, failure, .target_name, input, &.{ "Invalid target name `", name, "`. Target names are non-empty strings and can only contain alpha numeric characters, and symbols `,`, `.`, `=`, `-`, `/`, `~`, `@`, `!`, `+`, `$`, and `_`. No other characters are allowed." });
    }
    if (std.mem.indexOf(u8, name, "_eqsb_") != null)
        return fail(a, failure, .target_name, input, &.{ "Target name `", name, "` should not contain pattern: `_eqsb_`" });
    if (std.mem.eql(u8, name, "...")) return fail(a, failure, .target_name, input, &.{"Target name must not be equal to `...`"});
}

/// Buck2's `ProviderName::verify`: not empty, and only letters, digits and `_ \ / . = , + -`.
pub fn checkProviderName(a: Allocator, name: []const u8, input: []const u8, failure: *Failure) Error!void {
    const valid = for (name) |c| {
        if (!std.ascii.isAlphanumeric(c) and std.mem.indexOfScalar(u8, "_\\/.=,+-", c) == null) break false;
    } else name.len > 0;
    if (!valid) return fail(a, failure, .provider_name, input, &.{ "Invalid provider name `", name, "`. Inner providers names can only contain non-empty alpha numeric characters, and symbols `,`, `=`, `-`, `/`, `+` and `_`. No other characters are allowed." });
}

/// Parses a load string, Buck2's `parse_import` (the `@` before a cell alias is required). `relative` says whether a file relative to the
/// loading file's directory is accepted. It is `lexLoad` and then `checkLoad`.
pub fn parseLoad(a: Allocator, input: []const u8, relative: Relative, failure: *Failure) Error!WrittenLoad {
    const w = try lexLoad(a, input, relative, failure);
    try checkLoad(a, input, w, failure);
    return w;
}

/// The first steps of `parseLoad`: all but the path after `//`, which Buck2 checks once the cell alias is resolved.
pub fn lexLoad(a: Allocator, input: []const u8, relative: Relative, failure: *Failure) Error!WrittenLoad {
    const colon = std.mem.indexOfScalar(u8, input, ':') orelse {
        if (cellParts(input)) |parts| return .{ .cell = parts.cell, .path = parts.path, .written = parts.path };
        return relativeLoad(a, input, input, relative, failure);
    };
    const dir = input[0..colon];
    const file = input[colon + 1 ..];
    if (file.len == 0) return fail(a, failure, .load_string, input, &.{ msg.import_format, ", but got an empty filename. Got `", input, "`" });
    if (std.mem.eql(u8, file, ".") or std.mem.eql(u8, file, "..") or std.mem.indexOfAny(u8, file, "/\\") != null)
        return fail(a, failure, .load_string, input, &.{ msg.import_format, ", but got a path. Got `", input, "`" });
    if (dir.len == 0) return relativeLoad(a, input, file, relative, failure);
    const parts = cellParts(dir) orelse return fail(a, failure, .load_string, input, &.{ msg.import_format, ". Got `", input, "`" });
    const path = if (parts.path.len == 0) file else try std.mem.concat(a, u8, &.{ parts.path, "/", file });
    return .{ .cell = parts.cell, .path = path, .written = parts.path };
}

/// The last step of `parseLoad`: the path after `//` is a forward relative path (Buck2's `PathError`).
pub fn checkLoad(a: Allocator, input: []const u8, w: WrittenLoad, failure: *Failure) Error!void {
    if (pathFault(w.written)) |why| return fail(a, failure, .path, input, &.{ why, ": `", w.written, "`" });
}

/// A load relative to the loading file's directory: `path`, a forward relative path.
fn relativeLoad(a: Allocator, input: []const u8, path: []const u8, relative: Relative, failure: *Failure) Error!WrittenLoad {
    if (relative == .disallow) return fail(a, failure, .load_string, input, &.{ "Unexpected relative import spec. Got `", input, "`" });
    if (pathFault(path) != null)
        return fail(a, failure, .relative_path, input, &.{ "Invalid path `", path, "` for file relative import path. Should be a forward relative path." });
    return .{ .cell = null, .path = path };
}

/// Buck2's `has_cell_alias_prefix` and `parse_cell_path` (pattern/parse_package.rs): `@cell//path` or `//path`; null for anything else (no `//`, or an alias without `@`).
fn cellParts(s: []const u8) ?struct { cell: []const u8, path: []const u8 } {
    const i = std.mem.indexOf(u8, s, "//") orelse return null;
    const alias = s[0..i];
    if (alias.len > 0 and alias[0] != '@') return null;
    return .{ .cell = if (alias.len == 0) alias else alias[1..], .path = s[i + 2 ..] };
}
