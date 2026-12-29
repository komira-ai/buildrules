//! `ctx.actions.download_file` and `ctx.actions.cas_artifact` (Buck2's app/buck2_action_impl/src/context/download.rs, its checksums
//! app/buck2_execute/src/materialize/http.rs `Checksum::new` and its digests app/buck2_common/src/cas_digest.rs `parse_digest`, at the
//! commit analysis.zig names). Each registers one action that reads bytes known by their hash (record.zig, "Pins"); nothing is fetched
//! here, and no URL is trusted alone: a download with no hash is refused.
//!
//! | method | output | action |
//! |---|---|---|
//! | `download_file(output, url, /, *, vpnless_url = None, sha1 = None, sha256 = None, sha512 = None, sha384 = None, size_bytes = None, is_executable = False, is_deferrable = False, has_content_based_path = None)` | a file | `download_file`: the URL, each hash given, the size when given, whether the file is executable |
//! | `cas_artifact(output, digest, use_case, /, *, expires_after_timestamp, is_executable = False, is_tree = False, is_directory = False, has_content_based_path = True)` | a file | `cas_artifact`: the blob of the store with that SHA-256 and size |
//!
//! Each action is identified by the path its output was declared with, and gives the artifact of its output, which carries nothing.
//!
//! **download_file.** The checks, in Buck2's order: the parameters' types (``Type of parameter `url` doesn't match, expected `str`,
//! actual `...` ``; `size_bytes` an int of 64 bits without a sign, ``Integer value is too big to fit in u64: <n>`` otherwise); then the
//! output (registry.zig, `output`), which is a file; then each hash in turn, `sha1`, `sha256`, `sha512`, `sha384`; then that one was given:
//!
//! | case | message |
//! |---|---|
//! | a hash of the wrong length | ``Invalid digest for `<kind>` argument, expected length of <2 × digest bytes> but got <length>, digest `<hash>` `` |
//! | a character that is not a hexadecimal digit | ``Invalid digest for `<kind>` argument, expected 0-9 a-z hex characters, but got `<char>`, digest `<hash>` `` |
//! | no hash | ``Must pass in at least one checksum (e.g. `sha1 = ...`)`` |
//!
//! A hash is its hexadecimal, in either case (recorded in lowercase), or its SRI form (Subresource Integrity, as npm's lockfiles write
//! `integrity`): `<kind>-` and the base64 of the digest, padded, e.g. `sha512-<88 characters>`. An SRI hash that is not that is refused
//! (``Invalid digest for `<kind>` argument, expected `<kind>-` and the padded base64 of <digest bytes> bytes, digest `<hash>` ``). Buck2
//! has neither `sha512`, `sha384` nor SRI; npm pins its packages by SHA-512, and an npm `integrity` may be a SHA-384 or a SHA-256, so the
//! engine takes them all. `is_deferrable`, which older Buck2 releases
//! take and which changes no byte of the file, is taken and not recorded. `vpnless_url` is refused unless None, as the parameters the
//! engine does not implement are (registry.zig, `unsupported`).
//!
//! **cas_artifact.** The blob is read from the store by its SHA-256: the engine's store keeps blobs by SHA-256 alone, so `digest` is
//! `<64 hexadecimal digits>:<size>` and a SHA-1 is refused as Buck2 refuses it when SHA-256 is its only algorithm. The checks, in
//! Buck2's order: the parameters' types (`expires_after_timestamp` required, an int of 64 bits); then `digest`, refused under ``Not a
//! valid RE digest: `<digest>` `` with Buck2's cause:
//!
//! | case | cause |
//! |---|---|
//! | no colon | ``The digest is missing a size separator, it should look like `HASH:SIZE` `` |
//! | a hash of any length but 64 | `The digest size (<length> chars) does not correspond to a supported digest size` |
//! | a hash with a byte that is not a hexadecimal digit | `The digest part of the CAS digest is not a valid SHA256 digest`, then `Invalid character '<c>' at position <i>` |
//! | a size that is not a decimal of 64 bits | `The size part of the CAS digest is invalid`, then Rust's words for it |
//!
//! then `expires_after_timestamp` within the seconds a timestamp has (``Out-of-range value `<n>` for expires_after_timestamp``); then
//! ``is_tree and is_directory are mutually exclusive``; then the output. `use_case` and `expires_after_timestamp` say where and how long
//! a remote store of Buck2's keeps the blob; the engine's store has neither, so they are checked and not recorded. `is_tree` and
//! `is_directory` are refused unless False, as the parameters the engine does not implement are: its store holds no trees.

const std = @import("std");
const eval = @import("starlark_eval");
const analysis = @import("analysis");
const registry = @import("registry.zig");
const record = @import("record.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const typing = analysis.typing;
const checkParam = analysis.builtin.checkParam;

const none_or_bool = typing.noneOr(&typing.bool);
const none_or_str = typing.noneOr(&typing.str);
const none_or_int = typing.noneOr(&typing.int);

/// The parameters of `download_file`, in Buck2's order, with `sha512` and `sha384` after `sha256` and `is_deferrable` after
/// `is_executable`.
const download_params = [_]eval.args.Param{
    .{ .name = "output", .required = true, .positional_only = true },
    .{ .name = "url", .required = true, .positional_only = true },
    .{ .name = "vpnless_url", .named_only = true },
    .{ .name = "sha1", .named_only = true },
    .{ .name = "sha256", .named_only = true },
    .{ .name = "sha512", .named_only = true },
    .{ .name = "sha384", .named_only = true },
    .{ .name = "size_bytes", .named_only = true },
    .{ .name = "is_executable", .named_only = true },
    .{ .name = "is_deferrable", .named_only = true },
    .{ .name = "has_content_based_path", .named_only = true },
};

/// The kinds of the hashes, as the parameters `sha1`, `sha256`, `sha512` and `sha384` give them: in the order of their numbers, the
/// order of a download's pins.
const hash_kinds = [_]record.HashKind{ .sha1, .sha256, .sha512, .sha384 };

/// `ctx.actions.download_file` (see the file comment).
pub fn downloadFile(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const x = registry.self(this);
    var given: [download_params.len]?Value = undefined;
    try eval.args.bind(ev, "download_file", args, &download_params, &given);
    try checkParam(ev, "output", &typing.output, given[0].?);
    try checkParam(ev, "url", &typing.str, given[1].?);
    for (given[2..7], download_params[2..7]) |v, p| if (v) |s| try checkParam(ev, p.name, &none_or_str, s);
    if (given[7]) |v| try checkParam(ev, "size_bytes", &none_or_int, v);
    const size = try sizeBytes(ev, given[7]);
    for (given[8..10], download_params[8..10]) |v, p| if (v) |b| try checkParam(ev, p.name, &typing.bool, b);
    if (given[10]) |v| try checkParam(ev, "has_content_based_path", &none_or_bool, v);
    try registry.unsupported(ev, "download_file", "vpnless_url", given[2]);
    const out = try registry.output(ev, x, given[0].?, .file, registry.optBool(given[10]));
    var pins: std.ArrayList(record.Pin) = .empty;
    for (given[3..7], hash_kinds) |v, k| {
        const s = (v orelse continue);
        if (s == .none) continue;
        try pins.append(ev.arena, try pinOf(ev, k, s.string));
    }
    if (pins.items.len == 0) return ev.fail("Must pass in at least one checksum (e.g. `sha1 = ...`)", &.{});
    const o = out.output().?;
    try registry.register(ev, x, .{
        .category = "download_file",
        .identifier = o.path,
        .outputs = try ev.arena.dupe(registry.Produced, &.{.{ .artifact = out, .type = registry.typeOf(o) }}),
        .work = .{ .download_file = .{ .url = given[1].?.string, .pins = pins.items, .size = size, .is_executable = registry.flag(given[8]) } },
    });
    return (try analysis.artifact.withAssociated(ev.arena, out, &.{})).toValue();
}

/// The value of `size_bytes` (its type checked), as Buck2's `u64` takes it; null for None or not given.
fn sizeBytes(ev: *Eval, v: ?Value) Error!?u64 {
    const x = v orelse return null;
    if (x == .none) return null;
    const n: ?u64 = switch (x.int) {
        .small => |i| std.math.cast(u64, i),
        .big => |c| c.toInt(u64) catch null,
    };
    return n orelse ev.fail("Integer value is too big to fit in u64: {}", &.{.{ .v = x }});
}

/// The pin of the hash `s` given as the parameter of the kind `k` (see the file comment): its hexadecimal or its SRI form.
fn pinOf(ev: *Eval, k: record.HashKind, s: []const u8) Error!record.Pin {
    const a = ev.arena;
    const name = @tagName(k);
    const digest = try a.alloc(u8, k.size());
    if (std.mem.startsWith(u8, s, name) and s.len > name.len and s[name.len] == '-') {
        const b64 = s[name.len + 1 ..];
        const d = std.base64.standard.Decoder;
        const n = d.calcSizeForSlice(b64) catch 0;
        if (n != digest.len) return sri(ev, k, s);
        d.decode(digest, b64) catch return sri(ev, k, s);
        return .{ .kind = k, .digest = digest };
    }
    if (s.len != 2 * digest.len) {
        return ev.fail("Invalid digest for `{}` argument, expected length of {} but got {}, digest `{}`", &.{ .{ .s = name }, .{ .u = 2 * digest.len }, .{ .u = s.len }, .{ .s = s } });
    }
    // Each byte in turn: one that is not a digit is named with the bytes after it that continue its character.
    for (s, 0..) |b, i| {
        const nibble = hexDigit(b) orelse {
            var end = i + 1;
            while (end < s.len and s[end] & 0xc0 == 0x80) end += 1;
            return ev.fail("Invalid digest for `{}` argument, expected 0-9 a-z hex characters, but got `{}`, digest `{}`", &.{ .{ .s = name }, .{ .s = s[i..end] }, .{ .s = s } });
        };
        digest[i / 2] = if (i % 2 == 0) nibble << 4 else digest[i / 2] | nibble;
    }
    return .{ .kind = k, .digest = digest };
}

/// The refusal of the SRI hash `s` given for the kind `k`.
fn sri(ev: *Eval, k: record.HashKind, s: []const u8) Error {
    const name = @tagName(k);
    return ev.fail("Invalid digest for `{}` argument, expected `{}-` and the padded base64 of {} bytes, digest `{}`", &.{ .{ .s = name }, .{ .s = name }, .{ .u = k.size() }, .{ .s = s } });
}

/// The value of the hexadecimal digit `c`, in either case, or null.
fn hexDigit(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => null,
    };
}

/// The parameters of `cas_artifact`, in Buck2's order.
const cas_params = [_]eval.args.Param{
    .{ .name = "output", .required = true, .positional_only = true },
    .{ .name = "digest", .required = true, .positional_only = true },
    .{ .name = "use_case", .required = true, .positional_only = true },
    .{ .name = "expires_after_timestamp", .required = true, .named_only = true },
    .{ .name = "is_executable", .named_only = true },
    .{ .name = "is_tree", .named_only = true },
    .{ .name = "is_directory", .named_only = true },
    .{ .name = "has_content_based_path", .named_only = true },
};

/// The seconds since the Unix epoch a Buck2 timestamp holds (jiff's `Timestamp`): from -9999-01-02T01:59:59Z to 9999-12-30T22:00:00Z.
const timestamp_min: i64 = -377705023201;
const timestamp_max: i64 = 253402207200;

/// `ctx.actions.cas_artifact` (see the file comment).
pub fn casArtifact(ev: *Eval, this: ?Value, args: Args) Error!Value {
    const x = registry.self(this);
    var given: [cas_params.len]?Value = undefined;
    try eval.args.bind(ev, "cas_artifact", args, &cas_params, &given);
    try checkParam(ev, "output", &typing.output, given[0].?);
    try checkParam(ev, "digest", &typing.str, given[1].?);
    try checkParam(ev, "use_case", &typing.str, given[2].?);
    try checkParam(ev, "expires_after_timestamp", &typing.int, given[3].?);
    const expires = given[3].?;
    const seconds = switch (expires.int) {
        .small => |i| i,
        .big => return ev.fail("Integer value is too big to fit in i64: {}", &.{.{ .v = expires }}),
    };
    for (given[4..7], cas_params[4..7]) |v, p| if (v) |b| try checkParam(ev, p.name, &typing.bool, b);
    if (given[7]) |v| try checkParam(ev, "has_content_based_path", &none_or_bool, v);
    const text = given[1].?.string;
    const blob = try casDigest(ev, text);
    if (seconds < timestamp_min or seconds > timestamp_max) {
        return ev.fail("Out-of-range value `{}` for expires_after_timestamp", &.{.{ .n = seconds }});
    }
    if (registry.flag(given[5]) and registry.flag(given[6])) return ev.fail("is_tree and is_directory are mutually exclusive", &.{});
    try registry.unsupported(ev, "cas_artifact", "is_tree", given[5]);
    try registry.unsupported(ev, "cas_artifact", "is_directory", given[6]);
    // Buck2's default for `has_content_based_path` here is True, not None.
    const content_based: ?bool = if (given[7]) |v| registry.optBool(v) else true;
    const out = try registry.output(ev, x, given[0].?, .file, content_based);
    const o = out.output().?;
    try registry.register(ev, x, .{
        .category = "cas_artifact",
        .identifier = o.path,
        .outputs = try ev.arena.dupe(registry.Produced, &.{.{ .artifact = out, .type = registry.typeOf(o) }}),
        .work = .{ .cas_artifact = .{ .pin = blob.pin, .size = blob.size, .is_executable = registry.flag(given[4]) } },
    });
    return (try analysis.artifact.withAssociated(ev.arena, out, &.{})).toValue();
}

/// A blob of the store: its SHA-256 and its size.
const Blob = struct { pin: record.Pin, size: u64 };

/// The blob the digest `text` names, `<SHA-256 in hexadecimal>:<size>` (Buck2's `CasDigest::parse_digest`), or its refusal (see the
/// file comment).
fn casDigest(ev: *Eval, text: []const u8) Error!Blob {
    const colon = std.mem.indexOfScalar(u8, text, ':') orelse {
        return notDigest(ev, text, "The digest is missing a size separator, it should look like `HASH:SIZE`", null);
    };
    const hex = text[0..colon];
    if (hex.len != 64) {
        const why = try std.fmt.allocPrint(ev.arena, "The digest size ({d} chars) does not correspond to a supported digest size", .{hex.len});
        return notDigest(ev, text, why, null);
    }
    const digest = try ev.arena.alloc(u8, 32);
    for (hex, 0..) |c, i| {
        const nibble = hexDigit(c) orelse {
            const cause = try std.fmt.allocPrint(ev.arena, "Invalid character {s} at position {d}", .{ try charDebug(ev.arena, c), i });
            return notDigest(ev, text, "The digest part of the CAS digest is not a valid SHA256 digest", cause);
        };
        digest[i / 2] = if (i % 2 == 0) nibble << 4 else digest[i / 2] | nibble;
    }
    const size = parseU64(text[colon + 1 ..]) catch |e| {
        const cause = switch (e) {
            error.Empty => "cannot parse integer from empty string",
            error.InvalidDigit => "invalid digit found in string",
            error.PosOverflow => "number too large to fit in target type",
        };
        return notDigest(ev, text, "The size part of the CAS digest is invalid", cause);
    };
    return .{ .pin = .{ .kind = .sha256, .digest = digest }, .size = size };
}

/// The refusal of the digest `text`: ``Not a valid RE digest: `<text>` ``, caused by `why`, and that by `cause` when there is one.
fn notDigest(ev: *Eval, text: []const u8, why: []const u8, cause: ?[]const u8) Error {
    const head = "Not a valid RE digest: `{}`\n\nCaused by:\n    ";
    const c = cause orelse return ev.fail(head ++ "{}", &.{ .{ .s = text }, .{ .s = why } });
    return ev.fail(head ++ "0: {}\n    1: {}", &.{ .{ .s = text }, .{ .s = why }, .{ .s = c } });
}

/// `s` as Rust's `u64::from_str` reads it: an optional `+`, then decimal digits, at least one.
fn parseU64(s: []const u8) error{ Empty, InvalidDigit, PosOverflow }!u64 {
    if (s.len == 0) return error.Empty;
    const digits = if (s[0] == '+') s[1..] else s;
    if (digits.len == 0) return error.InvalidDigit;
    var n: u64 = 0;
    for (digits) |c| {
        if (c < '0' or c > '9') return error.InvalidDigit;
        n = std.math.mul(u64, n, 10) catch return error.PosOverflow;
        n = std.math.add(u64, n, c - '0') catch return error.PosOverflow;
    }
    return n;
}

/// The byte `b` as Rust's `Debug` writes the `char` of its value (as the `hex` crate names a character it cannot read): quoted, with
/// a quote, a backslash, `\0`, `\t`, `\r` and `\n` escaped, and a character Rust does not print (a control, U+00A0, U+00AD) as
/// `\u{<hex>}`.
fn charDebug(a: std.mem.Allocator, b: u8) std.mem.Allocator.Error![]const u8 {
    return switch (b) {
        0 => "'\\0'",
        '\t' => "'\\t'",
        '\r' => "'\\r'",
        '\n' => "'\\n'",
        '\'' => "'\\''",
        '\\' => "'\\\\'",
        1...8, 0x0b, 0x0c, 0x0e...0x1f, 0x7f...0xa0, 0xad => std.fmt.allocPrint(a, "'\\u{{{x}}}'", .{b}),
        // The code point `b` in UTF-8: one byte below U+0080, two from there.
        else => if (b < 0x80) std.fmt.allocPrint(a, "'{c}'", .{b}) else std.fmt.allocPrint(a, "'{s}'", .{&[2]u8{ 0xc0 | b >> 6, 0x80 | (b & 0x3f) }}),
    };
}
