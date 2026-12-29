//! Buck2's configuration, for a package evaluated as Buck2 evaluates one (package.zig's `Options.buck2_config`): `read_config` and
//! `read_root_config` answer the value set for their section and key, a string, or else their default (None when they give none), as
//! Buck2 answers them over a `.buckconfig` and its `-c SECTION.KEY=VALUE` flags. RULES.toml's `[config]` is not read, and no key read is
//! kept (`Host.config_reads`: the keys a target's key holds are RULES.toml's). engine/check_corpus evaluates a checkout so, to compare
//! its targets with those Buck2's uquery prints for the same flags.

const std = @import("std");
const Value = @import("starlark_eval").value.Value;

/// One `-c SECTION.KEY=VALUE`.
pub const Setting = struct { section: []const u8, key: []const u8, value: []const u8 };

/// The value `settings` set for `section` and `key`: the last that sets it, as a later `-c` replaces an earlier one; null when none does.
pub fn lookup(settings: []const Setting, section: []const u8, key: []const u8) ?[]const u8 {
    var found: ?[]const u8 = null;
    for (settings) |s| {
        if (std.mem.eql(u8, s.section, section) and std.mem.eql(u8, s.key, key)) found = s.value;
    }
    return found;
}

/// What `read_config(section, key, default)` answers over `settings`: the value set, as a string, or `default`, or None.
pub fn read(settings: []const Setting, section: []const u8, key: []const u8, default: ?Value) Value {
    const v = lookup(settings, section, key) orelse return default orelse .none;
    return .{ .string = v };
}
