//! The target key: the SHA-256 of one canonical encoding of everything a target's result is made from (docs/target-key.md says why each
//! part is there and lays out the bytes). `Inputs` holds the parts in the order they are encoded; gather.zig makes them from a configured
//! node, its analysis and its dependencies.
//!
//! A dependency contributes through `contribution` alone: the digest of its stored result record once it has one, so that a dependency
//! built again to the same result leaves the key of each target that depends on it the same (early cutoff); its own key before it has
//! one. A key every dependency of which contributed its result, made from an analysis, is final: the key a result is stored under. Any
//! other key is predicted: it orders work and is never stored.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const validity = @import("validity.zig");

pub const Digest = [Sha256.digest_length]u8;
pub const Read = validity.Read;

/// The first bytes of every encoding: its format and version, a change of which changes every key.
pub const format = "buildrules-target-key-1";

/// One attribute of the target's rule: its name and its configured value in engine/attrs's canonical text.
pub const Attribute = struct { name: []const u8, canonical: []const u8 };

/// A `toolchain_dep` of the target: its configured label, and the digest of the stored record its providers were read from.
pub const Toolchain = struct { label: []const u8, digest: Digest };

/// A configuration: its name (the platform's label, or a builtin's name) and its hash, empty for one that has none.
pub const Configuration = struct { name: []const u8, hash: []const u8 };

/// The execution platform: its name in RULES.toml, and its configuration.
pub const Execution = struct { name: []const u8, configuration: Configuration };

/// A dependency of the target: its configured label, its own key, and the digest of its stored result record once it has one.
pub const Dep = struct {
    label: []const u8,
    key: Digest,
    result: ?Digest = null,
};

/// What a dependency puts into the key of a target that depends on it.
pub const Contribution = struct {
    kind: Kind,
    digest: Digest,

    /// Its byte in the encoding.
    pub const Kind = enum(u8) { result = 'r', key = 'k' };
};

/// What `d` contributes: the digest of its result record once it has one, else its own key. The one place that decides it.
pub fn contribution(d: Dep) Contribution {
    if (d.result) |r| return .{ .kind = .result, .digest = r };
    return .{ .kind = .key, .digest = d.key };
}

/// The parts of a key, in the order of the encoding (docs/target-key.md, "Encoding"). Each list is in the order the encoding takes: gather.zig
/// sorts them.
pub const Inputs = struct {
    /// The target's label, unconfigured (`cell//package:name`).
    label: []const u8,
    /// Its rule's file and name, `cell//path.bzl:name`.
    rule: []const u8,
    /// Each attribute of its rule, by name.
    attributes: []const Attribute,
    /// Each source file it reads, by path.
    sources: []const Read,
    /// Each `.bzl` module its package loaded, by path.
    modules: []const Read,
    /// Each toolchain its analysis read, by label.
    toolchains: []const Toolchain,
    /// engine/rules_toml's `configKeysDigest`: the declared config keys and their values.
    config_keys: Digest,
    /// The target's configuration.
    configuration: Configuration,
    /// The version of the engine.
    engine: []const u8,
    /// Its execution platform; null when it needs none.
    execution: ?Execution,
    /// Each dependency, by label.
    deps: []const Dep,
};

/// A key: its digest, and whether it is final (the module comment).
pub const Key = struct {
    digest: Digest,
    final: bool,
};

/// The canonical encoding of `in` (docs/target-key.md, "Encoding"), made in `a`: measured, then written, into one allocation.
pub fn encode(a: Allocator, in: Inputs) Allocator.Error![]const u8 {
    var measure: Out = .{};
    measure.inputs(in);
    var o: Out = .{ .buf = try a.alloc(u8, measure.at) };
    o.inputs(in);
    return o.buf.?;
}

/// The key of `in`: the SHA-256 of its encoding; final when `analysed` (the inputs were made from an analysis) and every dependency
/// contributed its result.
pub fn key(a: Allocator, in: Inputs, analysed: bool) Allocator.Error!Key {
    var d: Digest = undefined;
    Sha256.hash(try encode(a, in), &d, .{});
    var final = analysed;
    for (in.deps) |x| final = final and contribution(x).kind == .result;
    return .{ .digest = d, .final = final };
}

/// The bytes of an encoding as it is made: with no `buf`, their number only (`at`); with one, written into it. anon_key.zig writes the key
/// of an anon target with it too.
pub const Out = struct {
    buf: ?[]u8 = null,
    at: usize = 0,

    fn inputs(o: *Out, in: Inputs) void {
        o.string(format);
        o.string(in.label);
        o.string(in.rule);
        o.count(in.attributes.len);
        for (in.attributes) |x| {
            o.string(x.name);
            o.string(x.canonical);
        }
        o.reads(in.sources);
        o.reads(in.modules);
        o.count(in.toolchains.len);
        for (in.toolchains) |x| {
            o.string(x.label);
            o.bytes(&x.digest);
        }
        o.bytes(&in.config_keys);
        o.configuration(in.configuration);
        o.string(in.engine);
        if (in.execution) |x| {
            o.bytes(&.{1});
            o.string(x.name);
            o.configuration(x.configuration);
        } else o.bytes(&.{0});
        o.count(in.deps.len);
        for (in.deps) |d| {
            o.string(d.label);
            const c = contribution(d);
            o.bytes(&.{@intFromEnum(c.kind)});
            o.bytes(&c.digest);
        }
    }

    pub fn bytes(o: *Out, b: []const u8) void {
        if (o.buf) |buf| @memcpy(buf[o.at..][0..b.len], b);
        o.at += b.len;
    }

    /// A number of items or of bytes: 8 bytes, little-endian.
    pub fn count(o: *Out, n: usize) void {
        var b: [8]u8 = undefined;
        std.mem.writeInt(u64, &b, n, .little);
        o.bytes(&b);
    }

    /// A text: its length (`count`), then its bytes.
    pub fn string(o: *Out, s: []const u8) void {
        o.count(s.len);
        o.bytes(s);
    }

    pub fn configuration(o: *Out, c: Configuration) void {
        o.string(c.name);
        o.string(c.hash);
    }

    /// A list of reads: their number, then each one's path and what it saw: `f`, `d` or `o` and the digest, or `x` and the class's name.
    pub fn reads(o: *Out, rs: []const Read) void {
        o.count(rs.len);
        for (rs) |r| {
            o.string(r.path);
            switch (r.seen) {
                .file, .directory, .other => |d| {
                    o.bytes(&.{@tagName(r.seen)[0]});
                    o.bytes(&d);
                },
                .failed => |c| {
                    o.bytes("x");
                    o.string(@tagName(c));
                },
            }
        }
    }
};
