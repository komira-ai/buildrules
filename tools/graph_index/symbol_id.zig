//! SCIP global symbol ids: how the syntactic indexer writes one, and the check that a line of public.syms is one.
//!
//! A symbol id is five parts separated by one space: `<scheme> <manager> <package> <version> <descriptors>`. The ids written here are
//! `buildrules . <package> . <descriptors>`. A space in the package is written twice, and an empty package is `.`. The descriptors are one
//! namespace descriptor `<segment>/` for each segment of the source's name without its extension, then the definition itself:
//!
//!   function  `name().`    type  `name#`    module  `name/`    term  `name.`    macro  `name!`
//!
//! A name is written bare when it is made of ASCII letters, digits and `_ + - $`, and otherwise between backticks, a backtick in it doubled.

const std = @import("std");
const common = @import("common.zig");
const Alloc = common.Alloc;

pub const scheme = "buildrules";

pub const Kind = enum {
    function,
    type,
    module,
    term,
    macro,

    /// What follows the name in the descriptor.
    pub fn suffix(k: Kind) []const u8 {
        return switch (k) {
            .function => "().",
            .type => "#",
            .module => "/",
            .term => ".",
            .macro => "!",
        };
    }
};

fn bareChar(c: u8) bool {
    return std.ascii.isAlphanumeric(c) or c == '_' or c == '+' or c == '-' or c == '$';
}

fn bare(name: []const u8) bool {
    if (name.len == 0) return false;
    for (name) |c| {
        if (!bareChar(c)) return false;
    }
    return true;
}

/// Writes `name`, escaped.
fn putName(o: *common.Out, name: []const u8) void {
    if (bare(name)) return o.put(name);
    o.byte('`');
    for (name) |c| {
        if (c == '`') o.byte('`');
        o.byte(c);
    }
    o.byte('`');
}

/// Writes the namespace descriptors of a source name: its segments, the last without its extension.
fn putNamespaces(o: *common.Out, source: []const u8) void {
    const base = if (std.mem.lastIndexOfScalar(u8, source, '/')) |s| s + 1 else 0;
    const dot = std.mem.lastIndexOfScalar(u8, source[base..], '.');
    const end = if (dot) |k| (if (k > 0) base + k else source.len) else source.len;
    var it = std.mem.splitScalar(u8, source[0..end], '/');
    while (it.next()) |seg| {
        putName(o, seg);
        o.byte('/');
    }
}

const Definition = struct {
    package: []const u8,
    source: []const u8,
    kind: Kind,
    name: []const u8,
};

fn emit(def: Definition, o: *common.Out) void {
    o.put(scheme ++ " . ");
    if (def.package.len == 0) {
        o.byte('.');
    } else {
        for (def.package) |c| {
            if (c == ' ') o.byte(' ');
            o.byte(c);
        }
    }
    o.put(" . ");
    putNamespaces(o, def.source);
    putName(o, def.name);
    o.put(def.kind.suffix());
}

/// The id of the definition `name` of kind `kind` in the source named `source` of the package `package`.
pub fn build(a: Alloc, package: []const u8, source: []const u8, kind: Kind, name: []const u8) Alloc.Error![]u8 {
    return common.built(a, Definition{ .package = package, .source = source, .kind = kind, .name = name }, emit);
}

/// What is wrong with a line that is not a symbol id.
pub const Fault = enum {
    scheme,
    manager,
    package,
    version,
    descriptors,
    descriptor_name,
    descriptor_suffix,
};

/// The end of the part that starts at `at` and runs to the next space; null when there is no space or the part is empty.
fn word(text: []const u8, at: usize) ?usize {
    const end = std.mem.indexOfScalarPos(u8, text, at, ' ') orelse return null;
    if (end == at) return null;
    return end;
}

/// Whether `text` is a global SCIP symbol id (the forms above and the other descriptor suffixes `:` and `(disambiguator).`): the fault when
/// it is not, null when it is.
pub fn check(text: []const u8) ?Fault {
    const scheme_end = word(text, 0) orelse return .scheme;
    const manager_end = word(text, scheme_end + 1) orelse return .manager;
    var at = manager_end + 1;
    const package_start = at;
    while (true) {
        if (at >= text.len) return .package;
        if (text[at] == ' ') {
            if (at + 1 < text.len and text[at + 1] == ' ') {
                at += 2;
                continue;
            }
            break;
        }
        at += 1;
    }
    if (at == package_start) return .package;
    const version_end = word(text, at + 1) orelse return .version;
    return descriptors(text[version_end + 1 ..]);
}

fn descriptors(text: []const u8) ?Fault {
    if (text.len == 0) return .descriptors;
    var at: usize = 0;
    while (at < text.len) {
        if (text[at] == '`') {
            at += 1;
            while (true) {
                if (at >= text.len) return .descriptor_name;
                if (text[at] == '`') {
                    if (at + 1 < text.len and text[at + 1] == '`') {
                        at += 2;
                        continue;
                    }
                    break;
                }
                at += 1;
            }
            at += 1;
        } else {
            const start = at;
            while (at < text.len and bareChar(text[at])) at += 1;
            if (at == start) return .descriptor_name;
        }
        if (at >= text.len) return .descriptor_suffix;
        switch (text[at]) {
            '/', '#', '.', '!', ':' => at += 1,
            '(' => {
                at += 1;
                while (at < text.len and bareChar(text[at])) at += 1;
                if (at + 1 >= text.len or text[at] != ')' or text[at + 1] != '.') return .descriptor_suffix;
                at += 2;
            },
            else => return .descriptor_suffix,
        }
    }
    return null;
}
