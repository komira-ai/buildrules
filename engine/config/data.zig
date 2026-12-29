//! A configuration as Buck2 has it (app/buck2_core/src/configuration/data.rs at the commit config.zig names): a platform's label and the
//! constraint value it has for each constraint setting, or one of Buck2's built-in configurations; its hash, and its name as Buck2 prints
//! it.
//!
//! A bound configuration's name is `<label>#<hash>`; a built-in one's is its label alone (`<unspecified>`, `<unspecified_exec>`,
//! `<unbound>`, `<unbound_exec>`). The hash is Buck2's output hash: BLAKE3 over Buck2's `StrongHash` of the configuration
//! (`ConfigurationPlatform::Bound(label, data, Unmarked)`), its first 8 bytes as 16 lowercase hexadecimal digits. The bytes hashed, a
//! string being its bytes and one `0xff`, a count 8 bytes little-endian:
//!
//! 1. `Bound`, the variant's name;
//! 2. the platform's label text;
//! 3. the number of constraints, then each, in the order below: the setting (`cell`, `package`, `name`, then its default: `0x00` when it
//!    has none, else `0x01` and the default as a value), then the value (`cell`, `package`, `name`, then `Default` for a value with no
//!    sub-target, else `NonDefault`, `Named`, the number of sub-target names and each name). A setting has a default when its
//!    `ConstraintSettingInfo` gives one (the unified `constraint` rule does: `label[default]`). Buck2 keys a configuration's constraints
//!    by the setting and its default (`ConstraintKey`, app/buck2_core/src/configuration/constraints.rs), and a value is a
//!    `ProvidersLabel` (`ConstraintValue`), whose name (`ProvidersName`) is `Default`, or `NonDefault` of `Named` names;
//! 4. `0x00`: the configuration is not marked as an execution platform's.
//!
//! The hash depends on the labels' text only: not on where the repository is checked out. Buck2's own vectors
//! (`test_stable_output_hash`, and `root//:p-cat#80a6d043e3330ec7` of tests/core/configurations) are data_test.zig's.
//!
//! Constraints are ordered as Buck2's `BTreeMap` orders its keys: by cell, then package path, then name, each byte for byte (not by the
//! label's text: `a//b/c:x` is after `a//b:y`). A configuration has at most one value per setting.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");

/// A constraint: the `constraint_setting` and the `constraint_value` of it a configuration has (the value may name a sub-target:
/// `os[linux]`), and the setting's default value when its `ConstraintSettingInfo` gives one (Buck2's `ConstraintKey.default`).
pub const Constraint = struct {
    setting: labels.Label,
    value: labels.Label,
    default: ?labels.Label = null,
};

/// Buck2's built-in configurations, which have no platform and no hash.
pub const Builtin = enum {
    unspecified,
    unspecified_exec,
    unbound,
    unbound_exec,

    pub fn label(b: Builtin) []const u8 {
        return switch (b) {
            .unspecified => "<unspecified>",
            .unspecified_exec => "<unspecified_exec>",
            .unbound => "<unbound>",
            .unbound_exec => "<unbound_exec>",
        };
    }
};

/// A configuration made from a platform: its label, its constraints in Buck2's order, and its hash.
pub const Bound = struct {
    label: []const u8,
    constraints: []const Constraint,
    /// 16 lowercase hexadecimal digits.
    hash: [16]u8,
};

pub const Configuration = union(enum) {
    bound: Bound,
    builtin: Builtin,

    /// The configuration of the platform `label` with `constraints` (in any order, at most one per setting: a later one for a setting
    /// replaces an earlier, as a platform's `constraint_values` do), its constraints and label copied into `a`. The caller has checked
    /// the label (`check`).
    pub fn of(a: Allocator, label: []const u8, constraints: []const Constraint) Allocator.Error!Configuration {
        const held = try normalize(a, constraints);
        return .{ .bound = .{ .label = try a.dupe(u8, label), .constraints = held, .hash = hash(label, held) } };
    }

    /// The value the configuration has for `setting`, or null.
    pub fn get(c: Configuration, setting: labels.Label) ?labels.Label {
        const b = switch (c) {
            .bound => |x| x,
            .builtin => return null,
        };
        for (b.constraints) |k| if (k.setting.eql(setting)) return k.value;
        return null;
    }

    /// Whether the configuration has each constraint of `want` (the setting with that value). A configuration that sets none for a
    /// setting has its default, when the setting has one (Buck2's `configuration_matches`, app/buck2_configured/src/configuration.rs).
    pub fn has(c: Configuration, want: []const Constraint) bool {
        for (want) |w| {
            const v = c.get(w.setting) orelse w.default orelse return false;
            if (!v.eql(w.value)) return false;
        }
        return true;
    }

    /// As labels prints a configured label's configuration: `label#hash`, or a built-in's label.
    pub fn name(c: *const Configuration) labels.Configuration {
        return switch (c.*) {
            .bound => |*b| .{ .name = b.label, .hash = &b.hash },
            .builtin => |b| .{ .name = b.label() },
        };
    }

    /// Buck2's full name of the configuration: `label#hash`, or a built-in's label.
    pub fn text(c: *const Configuration, a: Allocator) Allocator.Error![]const u8 {
        return c.name().text(a);
    }

    pub fn eql(x: Configuration, y: Configuration) bool {
        return switch (x) {
            .builtin => |b| y == .builtin and y.builtin == b,
            .bound => |b| y == .bound and std.mem.eql(u8, &b.hash, &y.bound.hash) and std.mem.eql(u8, b.label, y.bound.label),
        };
    }
};

/// `constraints` with one per setting (a later one for a setting replacing an earlier), in Buck2's order; made in `a`.
pub fn normalize(a: Allocator, constraints: []const Constraint) Allocator.Error![]const Constraint {
    var held: std.ArrayList(Constraint) = .empty;
    for (constraints) |c| {
        for (held.items) |*h| {
            if (h.setting.eql(c.setting)) {
                h.value = c.value;
                h.default = c.default;
                break;
            }
        } else try held.append(a, c);
    }
    std.mem.sort(Constraint, held.items, {}, constraintLess);
    return held.items;
}

/// `label` with the configuration `cfg`: `cell//p:n (cfg)`, Buck2's `ConfiguredTargetLabel`.
pub fn configured(label: labels.Label, cfg: *const Configuration) labels.ConfiguredLabel {
    return .{ .label = label, .cfg = cfg.name() };
}

/// Why Buck2 refuses `label` as the label of a bound configuration (`BoundConfigurationLabel::new`), or null when it accepts it.
pub fn check(label: []const u8) ?[]const u8 {
    if (label.len == 0) return "configuration label is empty";
    if (label.len > 1000) return "configuration label is too long";
    for ([_]Builtin{ .unspecified, .unspecified_exec, .unbound, .unbound_exec }) |b| {
        if (std.mem.eql(u8, label, b.label())) return "configuration label is a builtin configuration label";
    }
    for (label) |ch| {
        if (ch >= 0x80) return "configuration label must be ASCII";
        if (ch == '#' or ch == '(' or ch == ')' or ch <= ' ' or ch == 0x7f) return "configuration label contains a character it may not have";
    }
    return null;
}

/// Buck2's output hash of the platform `label` with `constraints` (in Buck2's order): the file comment says which bytes.
pub fn hash(label: []const u8, constraints: []const Constraint) [16]u8 {
    var h = std.crypto.hash.Blake3.init(.{});
    str(&h, "Bound");
    str(&h, label);
    count(&h, constraints.len);
    for (constraints) |c| {
        target(&h, c.setting);
        if (c.default) |d| {
            h.update(&.{0x01});
            providersLabel(&h, d);
        } else h.update(&.{0x00});
        providersLabel(&h, c.value);
    }
    h.update(&.{0x00});
    var digest: [32]u8 = undefined;
    h.final(&digest);
    return std.fmt.bytesToHex(digest[0..8].*, .lower);
}

fn str(h: *std.crypto.hash.Blake3, s: []const u8) void {
    h.update(s);
    h.update(&.{0xff});
}

fn count(h: *std.crypto.hash.Blake3, n: usize) void {
    var b: [8]u8 = undefined;
    std.mem.writeInt(u64, &b, n, .little);
    h.update(&b);
}

/// A `ProvidersLabel`: its target, then its `ProvidersName`.
fn providersLabel(h: *std.crypto.hash.Blake3, l: labels.Label) void {
    target(h, l);
    if (l.sub.len == 0) {
        str(h, "Default");
    } else {
        str(h, "NonDefault");
        str(h, "Named");
        count(h, l.sub.len);
        for (l.sub) |s| str(h, s);
    }
}

fn target(h: *std.crypto.hash.Blake3, l: labels.Label) void {
    str(h, l.cell);
    str(h, l.package);
    str(h, l.name);
}

/// Buck2's order of target labels: cell, package path, name, each byte for byte; then the sub-targets (none first, then by their names).
pub fn labelOrder(x: labels.Label, y: labels.Label) std.math.Order {
    for ([_][2][]const u8{ .{ x.cell, y.cell }, .{ x.package, y.package }, .{ x.name, y.name } }) |p| {
        const o = std.mem.order(u8, p[0], p[1]);
        if (o != .eq) return o;
    }
    const n = @min(x.sub.len, y.sub.len);
    for (x.sub[0..n], y.sub[0..n]) |a, b| {
        const o = std.mem.order(u8, a, b);
        if (o != .eq) return o;
    }
    return std.math.order(x.sub.len, y.sub.len);
}

fn constraintLess(_: void, x: Constraint, y: Constraint) bool {
    return labelOrder(x.setting, y.setting) == .lt;
}
