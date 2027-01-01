//! The actions of a target as `buck2 aquery` lists them, the engine's and Buck2's side by side, and their comparison.
//!
//! **Buck2's listing** is what tools/buck2_cases/prelude_actions.zig writes (`parse` reads it): comment lines (`#`), then for each target
//! a line `target <configured label>` and a line `platform <platform label>`, then for each of its actions `action <index>`, one line
//! `attr <name> <value>` for each attribute of its query node, one line `output <short path>` for each output, and `end`; then a line
//! `fails <pattern> <line>` for each package that fails to load. Every name, value, label and path is a JSON string. The listing of
//! `buildrules audit-actions` (engine/audit_actions's bxl.zig) has three more lines: in an action, `owner <configured label>`, the
//! target its outputs belong to, and `input <configured label> <short path>` for each output of each action it reads an output of
//! (Buck2's `aquery` deps of the action: the actions that produce its inputs, hidden ones too); after a `target`, `failed <line>`,
//! the first line of the error its analysis failed with, in place of its actions. A listing without them reads as before.
//!
//! **The engine's listing** (`fromRecords`) gives each action record (engine/actions's record.zig) the attributes Buck2 gives the same
//! action, of those this module compares (`compared`):
//!
//! | attribute | what |
//! |---|---|
//! | `kind` | the kind, as Buck2 names it (`kindName`) |
//! | `category` | the category |
//! | `identifier` | the identifier, empty when there is none |
//! | `cmd` | of a run: its command line, `exe` then the arguments, each rendered, as `[a, b, c]` |
//! | `contents` | of a write: the bytes written |
//! | `buck.exec_group` | of an action of a rule that declares a named execution group: its group, `DefaultExecGroup` or the group's name (engine/analysis/docs/execution-groups.md); none otherwise |
//!
//! Buck2's other attributes (the other `buck.*`, `executor_preference`, `weight` and the like) are not compared: each is a setting of an
//! action that no fixture changes from its default.
//!
//! **Paths.** The two layouts of the outputs differ: Buck2 puts an output of `cell//pkg:name` configured with the hash `H` at
//! `buck-out/v2/art/<cell>/<H>/<pkg>/__<name>__/<path>`, the engine at `out/<cell>/<pkg>/<name>__<H>/<path>` (engine/analysis's
//! docs/output-paths.md); a target analysed for its execution platform too has `-<hash>` after `H`. An output with a content-based path
//! has no configuration in Buck2's aquery: `buck-out/v2/art/<cell>/<pkg>/__<name>__/output_artifacts/<path>` as an output of an action,
//! `buck-out/v2/art/<cell>/<pkg>/__<name>__/aquery_placeholder/<path>` as an input (as that listing prints them). `normalize` writes all
//! of them as `$OUT(<cell>//<pkg>:<name>)/<path>`, where the path is a word, follows a `/` in one, follows the `@` that begins one
//! (an argument file, `@<path>`), or follows a one-letter option that begins one (`-o<path>`, rustc's output). An output of an anon
//! target with a content-based path (engine/anon's `anon//:<rule name>`, the prelude's compiler type argsfile) is, in that listing,
//! `buck-out/v2/art-anon/anon<output_artifacts or aquery_placeholder>/__<name>__/<path>`, the engine's `out/anon/<name>__<key>/<path>`:
//! both normalize to `$OUT(anon//:<name>)/<path>`. A path relative to an output's
//! directory (`relative_to`) climbs a different number of directories in each layout: in a written file's contents, each such path (a
//! part of a word beginning `../` at the start of the word or after a `/`) is first made a path below the project's root, then
//! normalized. The directory it is relative to is not always that of the output the file is written to (http_archive's unpack script
//! writes the archive's path relative to the directory it unpacks into, another output of the target): the bases tried are the
//! directory of the file's first output, then each output of each action of the target taken as a directory; the first under which the
//! path is an output path is taken, else the first. In Buck2's layout each output is also tried where its aquery prints it with a
//! content-based path (go_bootstrap_binary's `-o ../../output_artifacts/<name>`, from the directory of its sources). Last, the directory
//! of each output is tried (`relative_to = (output, 1)`: zig_distribution's link to the compiler of another target's directory). A path is
//! taken from a base under which what follows its target's directory is not named as another target's directory, when one gives it: from
//! the wrong base, a path to a sibling target's output lands inside the target's own directory (`__<name>__/__<sibling>__`). A command line's
//! relative paths are resolved so too, with no directory of its own first: a path no output's directory makes an output path stays as
//! it is. An absolute path below Buck2's project root (go_test's `test_env.json`, whose project is staged below another `buck-out/`) is
//! normalized from its last `/buck-out/v2/`, after a `/`, as the engine's absolute paths below its empty project root are.
//!
//! **Which actions.** Buck2's `all_actions` of a target gives each action once: first those that produced the `default_outputs` of its
//! `DefaultInfo` (whichever target declared them: an alias's are its actual's), then the target's own. project.zig lists the engine's so.
//!
//! **The comparison** (`compare`) takes Buck2's actions of one target and the engine's. Buck2 prints a target's actions in an order of its
//! own, not the order the rule registered them, so the order of neither side is compared: an action is identified by what it outputs,
//! its first output's short path (empty when it has none), both sides are sorted by it (stably), and the actions with the same one are
//! compared. It gives one line for each difference, naming the action by that path: an action only Buck2 has or only the engine has,
//! a compared attribute that differs, or outputs that differ (in their number or any path). None means the two listings match.

const std = @import("std");
const Allocator = std.mem.Allocator;
const actions = @import("actions");
const record = actions.record;

/// The attributes the comparison reads, in the order its lines name them.
pub const compared = [_][]const u8{ "kind", "category", "identifier", "cmd", "contents", "buck.exec_group" };

pub const Attr = struct { name: []const u8, value: []const u8 };

/// An output of another action that an action reads: that output's configured target and its short path.
pub const Input = struct { owner: []const u8, path: []const u8 };

/// One action: its attributes, and the short path of each of its outputs; in a listing that has them (the file comment), the configured
/// target its outputs belong to, and each output of each action it reads an output of.
pub const Action = struct {
    attrs: []const Attr,
    outputs: []const []const u8,
    owner: []const u8 = "",
    inputs: []const Input = &.{},

    /// The value of the attribute `name`, or null when it has none.
    pub fn get(x: Action, name: []const u8) ?[]const u8 {
        for (x.attrs) |at| if (std.mem.eql(u8, at.name, name)) return at.value;
        return null;
    }
};

/// The actions of one target configured for one platform.
pub const Target = struct {
    /// Its configured label: `cell//pkg:name (<platform>#<hash>)`.
    label: []const u8,
    platform: []const u8,
    actions: []const Action,
    /// The first line of the error its analysis failed with (a `failed` line), or null when it was analysed.
    failed: ?[]const u8 = null,
};

/// A package that fails to load, and the line of its error that holds `Missing`.
pub const Fails = struct { pattern: []const u8, line: []const u8 };

pub const Listing = struct {
    targets: []const Target,
    fails: []const Fails,

    /// The target whose unconfigured label is `label` and whose platform is `platform`, or null.
    pub fn find(l: Listing, label: []const u8, platform: []const u8) ?Target {
        for (l.targets) |x| {
            if (std.mem.eql(u8, x.platform, platform) and std.mem.eql(u8, unconfigured(x.label), label)) return x;
        }
        return null;
    }

    /// The line of the package pattern `pattern`, or null.
    pub fn failure(l: Listing, pattern: []const u8) ?[]const u8 {
        for (l.fails) |f| if (std.mem.eql(u8, f.pattern, pattern)) return f.line;
        return null;
    }
};

/// The label of a configured label, without its configuration: `cell//pkg:name` of `cell//pkg:name (cfg)`.
pub fn unconfigured(label: []const u8) []const u8 {
    return label[0 .. std.mem.indexOf(u8, label, " (") orelse label.len];
}

/// Why `parse` refused a listing: the line (counted from 1) and what is wrong with it.
pub const Refusal = struct { line: usize = 0, message: []const u8 = "" };

pub const ParseError = error{ OutOfMemory, InvalidListing };

/// Buck2's listing `text` (the file comment), made in `a`.
pub fn parse(a: Allocator, text: []const u8, refusal: *Refusal) ParseError!Listing {
    var targets: std.ArrayList(Target) = .empty;
    var fails: std.ArrayList(Fails) = .empty;
    var acts: std.ArrayList(Action) = .empty;
    var attrs: std.ArrayList(Attr) = .empty;
    var outputs: std.ArrayList([]const u8) = .empty;
    var inputs: std.ArrayList(Input) = .empty;
    var owner: []const u8 = "";
    var target: ?Target = null;
    var in_action = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    var n: usize = 0;
    while (lines.next()) |line| {
        n += 1;
        refusal.line = n;
        if (line.len == 0 or line[0] == '#') continue;
        const space = std.mem.indexOfScalar(u8, line, ' ') orelse line.len;
        const word = line[0..space];
        const rest = if (space == line.len) "" else line[space + 1 ..];
        if (std.mem.eql(u8, word, "end")) {
            if (!in_action) return refuse(refusal, "`end` outside an action");
            try acts.append(a, .{ .attrs = try attrs.toOwnedSlice(a), .outputs = try outputs.toOwnedSlice(a), .owner = owner, .inputs = try inputs.toOwnedSlice(a) });
            owner = "";
            in_action = false;
            continue;
        }
        if (in_action) {
            if (std.mem.eql(u8, word, "attr")) {
                const name = try string(a, rest, refusal);
                const value = try string(a, try after(name.rest, refusal), refusal);
                try ended(value.rest, refusal);
                try attrs.append(a, .{ .name = name.value, .value = value.value });
            } else if (std.mem.eql(u8, word, "output")) {
                const path = try string(a, rest, refusal);
                try ended(path.rest, refusal);
                try outputs.append(a, path.value);
            } else if (std.mem.eql(u8, word, "owner")) {
                const label = try string(a, rest, refusal);
                try ended(label.rest, refusal);
                owner = label.value;
            } else if (std.mem.eql(u8, word, "input")) {
                const label = try string(a, rest, refusal);
                const path = try string(a, try after(label.rest, refusal), refusal);
                try ended(path.rest, refusal);
                try inputs.append(a, .{ .owner = label.value, .path = path.value });
            } else return refuse(refusal, "an action holds `attr`, `owner`, `output` and `input` lines, then `end`");
            continue;
        }
        if (std.mem.eql(u8, word, "target")) {
            if (target) |x| try targets.append(a, .{ .label = x.label, .platform = x.platform, .actions = try acts.toOwnedSlice(a), .failed = x.failed });
            const label = try string(a, rest, refusal);
            try ended(label.rest, refusal);
            target = .{ .label = label.value, .platform = "", .actions = &.{} };
        } else if (std.mem.eql(u8, word, "platform")) {
            if (target == null) return refuse(refusal, "`platform` before a `target`");
            const p = try string(a, rest, refusal);
            try ended(p.rest, refusal);
            target.?.platform = p.value;
        } else if (std.mem.eql(u8, word, "failed")) {
            if (target == null) return refuse(refusal, "`failed` before a `target`");
            const why = try string(a, rest, refusal);
            try ended(why.rest, refusal);
            target.?.failed = why.value;
        } else if (std.mem.eql(u8, word, "action")) {
            if (target == null) return refuse(refusal, "`action` before a `target`");
            in_action = true;
        } else if (std.mem.eql(u8, word, "fails")) {
            const pattern = try string(a, rest, refusal);
            const l = try string(a, try after(pattern.rest, refusal), refusal);
            try ended(l.rest, refusal);
            try fails.append(a, .{ .pattern = pattern.value, .line = l.value });
        } else return refuse(refusal, "an unknown line");
    }
    if (in_action) return refuse(refusal, "an action with no `end`");
    if (target) |x| try targets.append(a, .{ .label = x.label, .platform = x.platform, .actions = try acts.toOwnedSlice(a), .failed = x.failed });
    return .{ .targets = targets.items, .fails = fails.items };
}

fn refuse(refusal: *Refusal, message: []const u8) error{InvalidListing} {
    refusal.message = message;
    return error.InvalidListing;
}

/// The rest of a line after one space.
fn after(rest: []const u8, refusal: *Refusal) error{InvalidListing}![]const u8 {
    if (rest.len == 0 or rest[0] != ' ') return refuse(refusal, "two JSON strings are separated by a space");
    return rest[1..];
}

fn ended(rest: []const u8, refusal: *Refusal) error{InvalidListing}!void {
    if (rest.len != 0) return refuse(refusal, "text after the last JSON string");
}

/// The JSON string at the start of `text`, decoded, and what follows it.
fn string(a: Allocator, text: []const u8, refusal: *Refusal) ParseError!struct { value: []const u8, rest: []const u8 } {
    if (text.len == 0 or text[0] != '"') return refuse(refusal, "a JSON string is expected");
    var i: usize = 1;
    while (i < text.len and text[i] != '"') : (i += 1) {
        if (text[i] == '\\') i += 1;
    }
    if (i >= text.len) return refuse(refusal, "a JSON string is not closed");
    const value = std.json.parseFromSliceLeaky([]const u8, a, text[0 .. i + 1], .{}) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return refuse(refusal, "a JSON string does not decode"),
    };
    return .{ .value = value, .rest = text[i + 1 ..] };
}

/// The name Buck2's aquery gives the kind of an action (its `ActionKind`'s variant name, lowercase). The engine's own npm actions, which
/// Buck2 has no kind for, are named the same way from their record kinds.
pub fn kindName(k: record.Kind) []const u8 {
    return switch (k) {
        .write, .write_json => "write",
        .write_macros_to_file => "writemacrostofile",
        .copy => "copy",
        .symlinked_dir => "symlinkeddir",
        .download_file => "downloadfile",
        .cas_artifact => "casartifact",
        .run => "run",
        .npm_unpack => "npmunpack",
        .npm_tree => "npmtree",
        .npm_scripts => "npmscripts",
    };
}

/// The engine's actions of a target, from its records, in their order (the file comment).
pub fn fromRecords(a: Allocator, records: []const record.Record) Allocator.Error![]const Action {
    const out = try a.alloc(Action, records.len);
    for (records, out) |r, *x| {
        const more: ?Attr = switch (r.payload) {
            .run => |run| .{ .name = "cmd", .value = try commandLine(a, run.exe, run.arguments) },
            .write => |w| .{ .name = "contents", .value = w.content },
            .write_json => |w| .{ .name = "contents", .value = w.content },
            else => null,
        };
        var attrs: std.ArrayList(Attr) = .empty;
        try attrs.appendSlice(a, &.{ .{ .name = "kind", .value = kindName(r.kind()) }, .{ .name = "category", .value = r.category }, .{ .name = "identifier", .value = r.identifier orelse "" } });
        if (more) |m| try attrs.append(a, m);
        if (r.exec_group) |g| try attrs.append(a, .{ .name = "buck.exec_group", .value = g });
        const outputs = try a.alloc([]const u8, r.outputs.len);
        for (r.outputs, outputs) |o, *p| p.* = shortPath(o.path);
        x.* = .{ .attrs = attrs.items, .outputs = outputs };
    }
    return out;
}

/// `[a, b, c]`: the words of `exe`, then those of `arguments`, as Buck2's aquery writes a command line.
fn commandLine(a: Allocator, exe: []const []const u8, arguments: []const []const u8) Allocator.Error![]const u8 {
    const words = try std.mem.concat(a, []const u8, &.{ exe, arguments });
    const body = try std.mem.join(a, ", ", words);
    return std.mem.concat(a, u8, &.{ "[", body, "]" });
}

/// The short path of the engine's output at `path`: what follows its target's directory (`<name>__<hash>`), or `path` when it has none.
fn shortPath(path: []const u8) []const u8 {
    var parts = std.mem.splitScalar(u8, path, '/');
    var at: usize = 0;
    while (parts.next()) |part| {
        at += part.len + 1;
        if (engineTargetDir(part) != null and at < path.len) return path[at..];
    }
    return path;
}

/// The target's name of an engine target directory `<name>__<16 hex>` (with `-<16 hex>` after it for an execution configuration), or null.
fn engineTargetDir(part: []const u8) ?[]const u8 {
    var rest = part;
    if (rest.len > 17 and rest[rest.len - 17] == '-' and isHex(rest[rest.len - 16 ..])) rest = rest[0 .. rest.len - 17];
    if (rest.len < 19 or !isHex(rest[rest.len - 16 ..]) or !std.mem.eql(u8, rest[rest.len - 18 ..][0..2], "__")) return null;
    return rest[0 .. rest.len - 18];
}

/// Whether `s` is a configuration hash of 16 hexadecimal digits, or of 16, `-` and 16 (with an execution configuration).
fn isConfigHash(s: []const u8) bool {
    if (s.len == 16) return isHex(s);
    return s.len == 33 and s[16] == '-' and isHex(s[0..16]) and isHex(s[17..]);
}

/// Whether `s` is the directory below a target's directory where Buck2 puts the outputs (`output_artifacts`) or the inputs
/// (`aquery_placeholder`) with content-based paths, as its aquery prints them.
fn isContentDir(s: []const u8) bool {
    return std.mem.eql(u8, s, "output_artifacts") or std.mem.eql(u8, s, "aquery_placeholder");
}

fn isHex(s: []const u8) bool {
    for (s) |c| if (!std.ascii.isDigit(c) and !(c >= 'a' and c <= 'f')) return false;
    return true;
}

/// Whether `c` may be part of a path in a command line or a written file.
fn pathByte(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or std.mem.indexOfScalar(u8, "_-./+@#", c) != null;
}

/// `text` with each output path of either layout written `$OUT(<cell>//<pkg>:<name>)/<path>` (the file comment).
pub fn normalize(a: Allocator, text: []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        if (!pathByte(text[i])) {
            try out.append(a, text[i]);
            i += 1;
            continue;
        }
        var end = i;
        while (end < text.len and pathByte(text[end])) end += 1;
        try out.appendSlice(a, try normalizeWord(a, text[i..end]));
        i = end;
    }
    return out.items;
}

/// One word, its output path normalized: one that is the word, or follows a `/` in it (a prefix glued to a path, such as command_alias's
/// `BUCK_COMMAND_ALIAS_ABSOLUTE_PREFIX/`), or follows the `@` of an argument file, or follows the last `/buck-out/v2/` of an absolute path
/// below Buck2's project root (go_test's `test_env.json`), or follows a one-letter option glued to it (rustc's `-o<path>`); the first
/// that is one.
fn normalizeWord(a: Allocator, word: []const u8) Allocator.Error![]const u8 {
    // An argument file, `@<path>` (the prelude's `@<argsfile>`): the path after the `@`.
    if (word.len > 1 and word[0] == '@') {
        const n = try normalizeWord(a, word[1..]);
        return if (n.ptr == word[1..].ptr) word else std.mem.concat(a, u8, &.{ "@", n });
    }
    // An absolute path below Buck2's project root, which is itself below another `buck-out/`: the output path after its last
    // `/buck-out/v2/`, after a `/` as the engine's are (the file comment).
    if (word.len > 0 and word[0] == '/') {
        if (std.mem.lastIndexOf(u8, word, "/buck-out/v2/")) |at| {
            const n = try normalizePath(a, word[at + 1 ..]);
            if (at != 0 and n.ptr != word[at + 1 ..].ptr) return std.mem.concat(a, u8, &.{ "/", n });
        }
    }
    // A one-letter option and its path in one word, `-o<path>` (the prelude's rustc output argument): the path after the letter, when
    // it is an output path.
    if (word.len > 2 and word[0] == '-' and std.ascii.isAlphabetic(word[1])) {
        const n = try normalizePath(a, word[2..]);
        if (n.ptr != word[2..].ptr) return std.mem.concat(a, u8, &.{ word[0..2], n });
    }
    var start: usize = 0;
    while (true) {
        const rest = word[start..];
        const n = try normalizePath(a, rest);
        if (n.ptr != rest.ptr) return std.mem.concat(a, u8, &.{ word[0..start], n });
        start += 1 + (std.mem.indexOfScalar(u8, rest, '/') orelse return word);
    }
}

/// One word: an output path of either layout normalized, or the word as it is.
fn normalizePath(a: Allocator, word: []const u8) Allocator.Error![]const u8 {
    const anon = "buck-out/v2/art-anon/";
    if (std.mem.startsWith(u8, word, anon)) {
        // An output of an anon target with a content-based path, as Buck2's aquery prints it: the cell and the directory of the
        // content-based paths are one part, then `__<name>__` (the rule's name) and the path.
        var parts: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, word[anon.len..], '/');
        while (it.next()) |p| try parts.append(a, p);
        if (parts.items.len >= 3) {
            const first = parts.items[0];
            const n = parts.items[1];
            for ([_][]const u8{ "output_artifacts", "aquery_placeholder" }) |dir| {
                if (first.len > dir.len and std.mem.endsWith(u8, first, dir) and n.len > 4 and std.mem.startsWith(u8, n, "__") and std.mem.endsWith(u8, n, "__")) {
                    return outPath(a, first[0 .. first.len - dir.len], &.{}, n[2 .. n.len - 2], parts.items[2..]);
                }
            }
        }
        return word;
    }
    const buck2 = "buck-out/v2/art/";
    if (std.mem.startsWith(u8, word, buck2)) {
        // <cell>/<hash>/<pkg...>/__<name>__/<path>
        var parts: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, word[buck2.len..], '/');
        while (it.next()) |p| try parts.append(a, p);
        // A content-based path has no configuration: <cell>/<pkg...>/__<name>__/output_artifacts|aquery_placeholder/<path>
        if (parts.items.len >= 3) {
            const hashed = isConfigHash(parts.items[1]);
            const from: usize = if (hashed) 2 else 1;
            for (parts.items[from..], from..) |p, k| {
                if (p.len > 4 and std.mem.startsWith(u8, p, "__") and std.mem.endsWith(u8, p, "__")) {
                    if (hashed) return outPath(a, parts.items[0], parts.items[2..k], p[2 .. p.len - 2], parts.items[k + 1 ..]);
                    if (k + 2 < parts.items.len and isContentDir(parts.items[k + 1])) {
                        return outPath(a, parts.items[0], parts.items[1..k], p[2 .. p.len - 2], parts.items[k + 2 ..]);
                    }
                }
            }
        }
        return word;
    }
    if (std.mem.startsWith(u8, word, "out/")) {
        // <cell>/<pkg...>/<name>__<hash>/<path>
        var parts: std.ArrayList([]const u8) = .empty;
        var it = std.mem.splitScalar(u8, word["out/".len..], '/');
        while (it.next()) |p| try parts.append(a, p);
        if (parts.items.len >= 2) {
            for (parts.items[1..], 1..) |p, k| {
                if (engineTargetDir(p)) |name| return outPath(a, parts.items[0], parts.items[1..k], name, parts.items[k + 1 ..]);
            }
        }
    }
    return word;
}

fn outPath(a: Allocator, cell: []const u8, pkg: []const []const u8, name: []const u8, rest: []const []const u8) Allocator.Error![]const u8 {
    const dir = try std.mem.join(a, "/", pkg);
    const tail = try std.mem.join(a, "/", rest);
    return std.fmt.allocPrint(a, "$OUT({s}//{s}:{s}){s}{s}", .{ cell, dir, name, if (rest.len == 0) "" else "/", tail });
}

/// `text` with each path relative to a directory made a path below the project's root: a part of a word that begins `../` at the start
/// of the word or after a `/`, taken from the first of `bases` (directories below the project's root, at least one) under which it is
/// an output path (`normalize` changes it), else from the first (the file comment).
pub fn resolveRelative(a: Allocator, text: []const u8, bases: []const []const u8) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < text.len) {
        const starts = std.mem.startsWith(u8, text[i..], "../") and (i == 0 or !pathByte(text[i - 1]) or text[i - 1] == '/');
        if (!starts) {
            try out.append(a, text[i]);
            i += 1;
            continue;
        }
        var end = i;
        while (end < text.len and pathByte(text[end])) end += 1;
        try out.appendSlice(a, try resolveFrom(a, bases, text[i..end]));
        i = end;
    }
    return out.items;
}

/// The path `rel` (beginning `../`) below the project's root, from the first of `bases` under which it is an output path whose part
/// below its target's directory does not begin with another target's directory; else from the first under which it is an output path
/// (a directory of the target named as a target's is, such as `__pycache__`); else from the first.
fn resolveFrom(a: Allocator, bases: []const []const u8, rel: []const u8) Allocator.Error![]const u8 {
    var first: []const u8 = "";
    var nested: ?[]const u8 = null;
    for (bases, 0..) |base, k| {
        const path = try join(a, base, rel);
        if (k == 0) first = path;
        switch (try outputPath(a, path)) {
            .none => {},
            .plain => return path,
            .nested => if (nested == null) {
                nested = path;
            },
        }
    }
    return nested orelse first;
}

/// Whether `path` is an output path (`normalize` changes it), and then whether its part below its target's directory begins with what is
/// named as another target's directory, of either layout (`__<name>__` or `<name>__<hash>`).
fn outputPath(a: Allocator, path: []const u8) Allocator.Error!enum { none, plain, nested } {
    const n = try normalizePath(a, path);
    if (n.ptr == path.ptr) return .none;
    const close = std.mem.indexOf(u8, n, ")/") orelse return .plain;
    const rest = n[close + 2 ..];
    const part = rest[0 .. std.mem.indexOfScalar(u8, rest, '/') orelse rest.len];
    const buck2_dir = part.len > 4 and std.mem.startsWith(u8, part, "__") and std.mem.endsWith(u8, part, "__");
    return if (buck2_dir or engineTargetDir(part) != null) .nested else .plain;
}

/// The path `rel` (beginning `../`) from the directory `base`, below the project's root; `..` above the root stays.
fn join(a: Allocator, base: []const u8, rel: []const u8) Allocator.Error![]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var b = std.mem.splitScalar(u8, base, '/');
    while (b.next()) |p| if (p.len != 0) try parts.append(a, p);
    var r = std.mem.splitScalar(u8, rel, '/');
    while (r.next()) |p| {
        if (std.mem.eql(u8, p, "..") and parts.items.len != 0 and !std.mem.eql(u8, parts.items[parts.items.len - 1], "..")) {
            _ = parts.pop();
        } else if (!std.mem.eql(u8, p, ".")) try parts.append(a, p);
    }
    return std.mem.join(a, "/", parts.items);
}

/// The layout of the outputs: Buck2's or the engine's (the file comment).
pub const Layout = enum { buck2, engine };

/// The directory of the outputs of the configured target `label` (`cell//pkg:name (<platform>#<hash>)`) in the layout `layout`:
/// `buck-out/v2/art/<cell>/<hash>/<pkg>/__<name>__` or `out/<cell>/<pkg>/<name>__<hash>`; null when the label has no hash.
pub fn targetDir(a: Allocator, label: []const u8, layout: Layout) Allocator.Error!?[]const u8 {
    const hash_at = std.mem.lastIndexOfScalar(u8, label, '#') orelse return null;
    const close = std.mem.lastIndexOfScalar(u8, label, ')') orelse return null;
    if (close < hash_at) return null;
    const hash = label[hash_at + 1 .. close];
    const bare = unconfigured(label);
    const sep = std.mem.indexOf(u8, bare, "//") orelse return null;
    const colon = std.mem.lastIndexOfScalar(u8, bare, ':') orelse return null;
    if (colon < sep) return null;
    const cell = bare[0..sep];
    const pkg = bare[sep + 2 .. colon];
    const name = bare[colon + 1 ..];
    const slash: []const u8 = if (pkg.len == 0) "" else "/";
    return switch (layout) {
        .buck2 => try std.mem.concat(a, u8, &.{ "buck-out/v2/art/", cell, "/", hash, slash, pkg, "/__", name, "__" }),
        .engine => try std.mem.concat(a, u8, &.{ "out/", cell, slash, pkg, "/", name, "__", hash }),
    };
}

/// The actions of one side made comparable: each compared attribute normalized, after a written file's relative paths are resolved from
/// the directory of its output (`dir` and the output's short path give it) and a command line's from no directory of its own, each
/// then from the target's outputs (`directories`).
pub fn comparable(a: Allocator, xs: []const Action, dir: []const u8) Allocator.Error![]Action {
    const out = try a.alloc(Action, xs.len);
    for (xs, out) |x, *y| {
        var attrs: std.ArrayList(Attr) = .empty;
        for (compared) |name| {
            var value = x.get(name) orelse continue;
            if (std.mem.eql(u8, name, "contents") and x.outputs.len != 0) {
                const full = try std.mem.concat(a, u8, &.{ dir, "/", x.outputs[0] });
                value = try resolveRelative(a, value, try directories(a, xs, full[0..std.mem.lastIndexOfScalar(u8, full, '/').?], dir));
            } else if (std.mem.eql(u8, name, "cmd")) {
                // A command line's relative path is taken from no directory of its own: one no output's directory makes an output path
                // is left as it is (taken from the empty directory).
                value = try resolveRelative(a, value, try directories(a, xs, "", dir));
            }
            try attrs.append(a, .{ .name = name, .value = try normalize(a, value) });
        }
        y.* = .{ .attrs = attrs.items, .outputs = x.outputs, .owner = x.owner, .inputs = x.inputs };
    }
    return out;
}

/// The directories a value's relative paths are taken from: `own` (the directory of a written file), then each output of each action
/// of the target (`xs`, its outputs below `dir`) as a directory, then, in Buck2's layout, each output again where its aquery prints a
/// content-based one (`contentDir`): as an input (`aquery_placeholder`), then as an output (`output_artifacts`); then the directory of
/// each output.
fn directories(a: Allocator, xs: []const Action, own: []const u8, dir: []const u8) Allocator.Error![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try out.append(a, own);
    for (xs) |x| for (x.outputs) |o| try out.append(a, try std.mem.concat(a, u8, &.{ dir, "/", o }));
    if (try contentDir(a, dir)) |content| {
        for ([_][]const u8{ "aquery_placeholder", "output_artifacts" }) |sub| {
            for (xs) |x| for (x.outputs) |o| try out.append(a, try std.mem.concat(a, u8, &.{ content, "/", sub, "/", o }));
        }
    }
    for (xs) |x| for (x.outputs) |o| {
        const full = try std.mem.concat(a, u8, &.{ dir, "/", o });
        try out.append(a, full[0..std.mem.lastIndexOfScalar(u8, full, '/').?]);
    };
    return out.items;
}

/// The directory of a target's content-based outputs in Buck2's layout, `buck-out/v2/art/<cell>/<pkg>/__<name>__`, from its directory
/// `buck-out/v2/art/<cell>/<hash>/<pkg>/__<name>__` (`targetDir`): the directory without its hash. Null for the engine's layout.
fn contentDir(a: Allocator, dir: []const u8) Allocator.Error!?[]const u8 {
    const prefix = "buck-out/v2/art/";
    if (!std.mem.startsWith(u8, dir, prefix)) return null;
    const cell_end = std.mem.indexOfScalarPos(u8, dir, prefix.len, '/') orelse return null;
    const hash_end = std.mem.indexOfScalarPos(u8, dir, cell_end + 1, '/') orelse return null;
    return try std.mem.concat(a, u8, &.{ dir[0..cell_end], dir[hash_end..] });
}

/// The key an action is matched by: its first output's short path, or empty when it has no output.
fn key(x: Action) []const u8 {
    return if (x.outputs.len == 0) "" else x.outputs[0];
}

fn keyLess(_: void, x: Action, y: Action) bool {
    return std.mem.order(u8, key(x), key(y)) == .lt;
}

/// The differences between Buck2's actions `want` of a target (its outputs below `want_dir`) and the engine's `got` (below `got_dir`),
/// one line each (the file comment); none when they match.
pub fn compare(a: Allocator, want: []const Action, want_dir: []const u8, got: []const Action, got_dir: []const u8) Allocator.Error![]const []const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    const w = try comparable(a, want, want_dir);
    const g = try comparable(a, got, got_dir);
    std.sort.insertion(Action, w, {}, keyLess);
    std.sort.insertion(Action, g, {}, keyLess);
    var i: usize = 0;
    var j: usize = 0;
    while (i < w.len or j < g.len) {
        const order: std.math.Order = if (i >= w.len) .gt else if (j >= g.len) .lt else std.mem.order(u8, key(w[i]), key(g[j]));
        switch (order) {
            .lt => {
                try add(a, &lines, "action {s}: Buck2 has it ({s}), the engine has not", .{ try quoted(a, key(w[i])), w[i].get("category") orelse "" });
                i += 1;
            },
            .gt => {
                try add(a, &lines, "action {s}: the engine has it ({s}), Buck2 has not", .{ try quoted(a, key(g[j])), g[j].get("category") orelse "" });
                j += 1;
            },
            .eq => {
                for (compared) |name| {
                    const x = w[i].get(name);
                    const y = g[j].get(name);
                    if (sameValue(x, y)) continue;
                    try add(a, &lines, "action {s} {s}: Buck2 {s}, the engine {s}", .{ try quoted(a, key(w[i])), name, try quoted(a, x), try quoted(a, y) });
                }
                if (!sameOutputs(w[i].outputs, g[j].outputs)) {
                    try add(a, &lines, "action {s} outputs: Buck2 {s}, the engine {s}", .{ try quoted(a, key(w[i])), try list(a, w[i].outputs), try list(a, g[j].outputs) });
                }
                i += 1;
                j += 1;
            },
        }
    }
    return lines.items;
}

/// Adds the line `fmt` gives `args` to `lines`.
fn add(a: Allocator, lines: *std.ArrayList([]const u8), comptime fmt: []const u8, args: anytype) Allocator.Error!void {
    try lines.append(a, try std.fmt.allocPrint(a, fmt, args));
}

/// Whether two values of an attribute are the same: both none, or both the same text.
fn sameValue(x: ?[]const u8, y: ?[]const u8) bool {
    const p = x orelse return y == null;
    const q = y orelse return false;
    return std.mem.eql(u8, p, q);
}

fn sameOutputs(x: []const []const u8, y: []const []const u8) bool {
    if (x.len != y.len) return false;
    for (x, y) |p, q| if (!std.mem.eql(u8, p, q)) return false;
    return true;
}

/// `s` as a quoted string, or `none` when it is null.
fn quoted(a: Allocator, s: ?[]const u8) Allocator.Error![]const u8 {
    const text = s orelse return "none";
    return std.fmt.allocPrint(a, "\"{f}\"", .{std.zig.fmtString(text)});
}

/// `["a", "b"]`: each of `xs` quoted.
fn list(a: Allocator, xs: []const []const u8) Allocator.Error![]const u8 {
    const items = try a.alloc([]const u8, xs.len);
    for (xs, items) |x, *q| q.* = try quoted(a, x);
    const body = try std.mem.join(a, ", ", items);
    return std.fmt.allocPrint(a, "[{s}]", .{body});
}
