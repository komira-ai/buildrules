//! `ctx.actions.download_file` and `ctx.actions.cas_artifact` (download.zig): their records, their pins, what their results carry, and
//! their refusals.

const std = @import("std");
const kit = @import("kit_test.zig");

/// The hashes of no bytes, in hexadecimal and in SRI form.
const sha1 = "da39a3ee5e6b4b0d3255bfef95601890afd80709";
const sha256 = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
const sha256_upper = "E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855";
const sha512 = "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e";
const sri1 = "sha1-2jmj7l5rSw0yVb/vlWAYkK/YBwk=";
const sri256 = "sha256-47DEQpj8HBSa+/TImW+5JCeuQeRkm5NMpJWZG3hSuFU=";
const sha384 = "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b";
const sri384 = "sha384-OLBgp1GsljhM2TJ+sbHjaiH9txEUvgdDTAzHv2P24donTt6/529l+9Ua0vFImLlb";
const sri512 = "sha512-z4PhNX7vuL3xVChQ1m2AB9Yg5AULVxXcg/SpIdNs6c5H0NE8XYXysP+DGNKHfuwvY7kxvUdBeoGlODJ6+SfaPg==";

/// A body that calls `download_file("a", "u", <args>)`.
fn download(comptime args: []const u8) []const u8 {
    return "    ctx.actions.download_file(\"a\", \"u\", " ++ args ++ ")\n";
}

test "download: no hash refused, None for each hash included (defect: unpinned download accepted)" {
    const missing = "Must pass in at least one checksum (e.g. `sha1 = ...`)";
    try kit.expectBodyRefused("    ctx.actions.download_file(\"a\", \"https://example.com/a\")\n", missing);
    try kit.expectBodyRefused(download("sha1 = None, sha256 = None, sha512 = None, size_bytes = 3, is_executable = True"), missing);
}

test "download: sha1 and sha256 disagree on size: a digest of one kind given as another is refused by its length (defect: a SHA-1 taken as a SHA-256)" {
    try kit.expectBodyRefused(download("sha256 = \"" ++ sha1 ++ "\""), "Invalid digest for `sha256` argument, expected length of 64 but got 40, digest `" ++ sha1 ++ "`");
    try kit.expectBodyRefused(download("sha1 = \"" ++ sha256 ++ "\""), "Invalid digest for `sha1` argument, expected length of 40 but got 64, digest `" ++ sha256 ++ "`");
    try kit.expectBodyRefused(download("sha512 = \"" ++ sha256 ++ "\""), "Invalid digest for `sha512` argument, expected length of 128 but got 64, digest `" ++ sha256 ++ "`");
    // Each hash in turn: a good SHA-1 does not let a bad SHA-256 pass.
    try kit.expectBodyRefused(download("sha1 = \"" ++ sha1 ++ "\", sha256 = \"" ++ sha1 ++ "\""), "Invalid digest for `sha256` argument, expected length of 64 but got 40, digest `" ++ sha1 ++ "`");
    try kit.expectBodyRefused(download("sha1 = \"\""), "Invalid digest for `sha1` argument, expected length of 40 but got 0, digest ``");
}

test "download: a character that is not a hexadecimal digit is refused, named whole (defect: a digest of non-digits pinned)" {
    const bad = "Invalid digest for `sha1` argument, expected 0-9 a-z hex characters, but got ";
    try kit.expectBodyRefused(download("sha1 = \"g" ++ sha1[1..] ++ "\""), bad ++ "`g`, digest `g" ++ sha1[1..] ++ "`");
    // Two bytes of one character: the length counts bytes, the refusal names the character.
    try kit.expectBodyRefused(download("sha1 = \"" ++ sha1[0..10] ++ "\u{e9}" ++ sha1[12..] ++ "\""), bad ++ "`\u{e9}`, digest `" ++ sha1[0..10] ++ "\u{e9}" ++ sha1[12..] ++ "`");
    // A kind's name not followed by `-` is no SRI hash: read as hexadecimal.
    try kit.expectBodyRefused(download("sha1 = \"sha1" ++ sha1[4..] ++ "\""), bad ++ "`s`, digest `sha1" ++ sha1[4..] ++ "`");
    try kit.expectBodyRefused(download("sha1 = \"sha1\""), "Invalid digest for `sha1` argument, expected length of 40 but got 4, digest `sha1`");
}

test "download: sri512 form parsed to hex, and the SRI form of each kind (defect: an npm integrity hash refused or pinned to other bytes)" {
    try kit.expectBody(
        \\    out = ctx.actions.download_file("a", "https://registry.npmjs.org/a/-/a-1.0.0.tgz", sha512 = "
    ++ sri512 ++
        \\")
        \\    ctx.actions.download_file("b", "u", sha1 = "
    ++ sri1 ++
        \\", sha256 = "
    ++ sri256 ++
        \\")
    , "<build artifact a bound to root//:t ({L})>" ++
        "\ndownload_file a [] -> [{t}/a file]: https://registry.npmjs.org/a/-/a-1.0.0.tgz sha512:" ++ sha512 ++
        "\ndownload_file b [] -> [{t}/b file]: u sha1:" ++ sha1 ++ " sha256:" ++ sha256);
}

test "download: an SRI hash of the wrong length, padding or alphabet is refused (defect: a truncated integrity hash pinned)" {
    const bad = "Invalid digest for `sha512` argument, expected `sha512-` and the padded base64 of 64 bytes, digest `";
    // A SHA-256's base64 given as a SHA-512; nothing after the dash; padding missing; a character outside base64.
    try kit.expectBodyRefused(download("sha512 = \"sha512-" ++ sri256[7..] ++ "\""), bad ++ "sha512-" ++ sri256[7..] ++ "`");
    try kit.expectBodyRefused(download("sha512 = \"sha512-\""), bad ++ "sha512-`");
    try kit.expectBodyRefused(download("sha512 = \"" ++ sri512[0 .. sri512.len - 2] ++ "\""), bad ++ sri512[0 .. sri512.len - 2] ++ "`");
    try kit.expectBodyRefused(download("sha512 = \"!" ++ sri512[1..] ++ "\""), "Invalid digest for `sha512` argument, expected length of 128 but got 95, digest `!" ++ sri512[1..] ++ "`");
    try kit.expectBodyRefused(download("sha512 = \"sha512-!" ++ sri512[8..] ++ "\""), bad ++ "sha512-!" ++ sri512[8..] ++ "`");
}

test "download: the pin text is stable: hexadecimal in either case and the SRI form of one digest give one pin (defect: one file pinned under two texts)" {
    try kit.expectBody(
        \\    ctx.actions.download_file("a", "u", sha256 = "
    ++ sha256_upper ++
        \\")
        \\    ctx.actions.download_file("b", "u", sha256 = "
    ++ sha256 ++
        \\")
        \\    ctx.actions.download_file("c", "u", sha256 = "
    ++ sri256 ++
        \\")
    , "ok" ++
        "\ndownload_file a [] -> [{t}/a file]: u sha256:" ++ sha256 ++
        "\ndownload_file b [] -> [{t}/b file]: u sha256:" ++ sha256 ++
        "\ndownload_file c [] -> [{t}/c file]: u sha256:" ++ sha256);
}

test "download: download_file records the URL, each hash in the order of its kind, the size and the executable bit; its result carries nothing" {
    try kit.expectBody(
        \\    a = ctx.actions.download_file("a", "https://example.com/a", sha512 = "
    ++ sha512 ++
        \\", sha1 = "
    ++ sha1 ++
        \\", sha256 = "
    ++ sha256 ++
        \\", size_bytes = 0, is_executable = True, is_deferrable = True)
        \\    o = ctx.actions.declare_output("b")
        \\    b = ctx.actions.download_file(o.as_output(), "u", sha1 = "
    ++ sha1 ++
        \\", vpnless_url = None, size_bytes = None, has_content_based_path = True, is_executable = False, is_deferrable = False)
        \\    c = ctx.actions.download_file("c", "u", sha256 = "
    ++ sha256 ++
        \\", size_bytes = 9223372036854775808, has_content_based_path = False)
        \\    out = [a, b, c, test_associated(a)]
    , "[<build artifact a bound to root//:t ({L})>, <build artifact b bound to root//:t ({L})>, <build artifact c bound to root//:t ({L})>, []]" ++
        "\ndownload_file a [] -> [{t}/a file]: https://example.com/a sha1:" ++ sha1 ++ " sha256:" ++ sha256 ++ " sha512:" ++ sha512 ++ " size 0 executable" ++
        "\ndownload_file b [] -> [{t}/b file_or_directory]: u sha1:" ++ sha1 ++
        "\ndownload_file c [] -> [{t}/c file fixed]: u sha256:" ++ sha256 ++ " size 9223372036854775808");
}

test "download: sha384, in hexadecimal or SRI form, records a sha384 pin; with sha512 given too the pins are in the order of their kinds' numbers, the SHA-512 first (defect: an npm SHA-384 integrity refused, or its pin written out of order)" {
    try kit.expectBody(
        \\    ctx.actions.download_file("a", "u", sha384 = "
    ++ sha384 ++
        \\")
        \\    ctx.actions.download_file("b", "u", sha384 = "
    ++ sri384 ++
        \\")
        \\    ctx.actions.download_file("c", "u", sha384 = "
    ++ sri384 ++
        \\", sha512 = "
    ++ sha512 ++
        \\", sha1 = "
    ++ sha1 ++
        \\", sha256 = None)
        \\    ctx.actions.download_file("d", "u", sha384 = None, sha256 = "
    ++ sha256 ++
        \\")
    , "ok" ++
        "\ndownload_file a [] -> [{t}/a file]: u sha384:" ++ sha384 ++
        "\ndownload_file b [] -> [{t}/b file]: u sha384:" ++ sha384 ++
        "\ndownload_file c [] -> [{t}/c file]: u sha1:" ++ sha1 ++ " sha512:" ++ sha512 ++ " sha384:" ++ sha384 ++
        "\ndownload_file d [] -> [{t}/d file]: u sha256:" ++ sha256);
}

test "download: a malformed sha384 is refused as the other kinds' are, naming `sha384` and its 48 bytes (defect: a SHA-384 taken as another length)" {
    try kit.expectBodyRefused(download("sha384 = \"" ++ sha256 ++ "\""), "Invalid digest for `sha384` argument, expected length of 96 but got 64, digest `" ++ sha256 ++ "`");
    try kit.expectBodyRefused(download("sha384 = \"g" ++ sha384[1..] ++ "\""), "Invalid digest for `sha384` argument, expected 0-9 a-z hex characters, but got `g`, digest `g" ++ sha384[1..] ++ "`");
    const bad = "Invalid digest for `sha384` argument, expected `sha384-` and the padded base64 of 48 bytes, digest `";
    try kit.expectBodyRefused(download("sha384 = \"sha384-" ++ sri512[7..] ++ "\""), bad ++ "sha384-" ++ sri512[7..] ++ "`");
    try kit.expectBodyRefused(download("sha384 = \"sha384-\""), bad ++ "sha384-`");
    // An SRI string of another kind is no SHA-384 hash.
    try kit.expectBodyRefused(download("sha384 = \"" ++ sri256 ++ "\""), "Invalid digest for `sha384` argument, expected length of 96 but got 51, digest `" ++ sri256 ++ "`");
    // Each hash in turn: a good SHA-512 does not let a bad SHA-384 pass.
    try kit.expectBodyRefused(download("sha512 = \"" ++ sha512 ++ "\", sha384 = \"" ++ sha1 ++ "\""), "Invalid digest for `sha384` argument, expected length of 96 but got 40, digest `" ++ sha1 ++ "`");
}

test "download: the output is checked before the hashes, and must be a file" {
    try kit.expectBodyRefused("    ctx.actions.download_file(ctx.actions.declare_output(\"d\", dir = True), \"u\")\n", "Expected File, but `d` is already declared as Directory");
}

test "download: each parameter's type is checked with Buck2's words; size_bytes is an unsigned 64-bit int; vpnless_url is refused" {
    const h = "sha1 = \"" ++ sha1 ++ "\"";
    try kit.expectBodyRefused("    ctx.actions.download_file(None, \"u\")\n", "Type of parameter `output` doesn't match, expected `Artifact | OutputArtifact | str`, actual `NoneType (repr: None)`");
    try kit.expectBodyRefused("    ctx.actions.download_file(\"a\", 1)\n", "Type of parameter `url` doesn't match, expected `str`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.download_file(\"a\")\n", "download_file: missing argument for url");
    try kit.expectBodyRefused(download("sha512 = 1"), "Type of parameter `sha512` doesn't match, expected `None | str`, actual `int (repr: 1)`");
    try kit.expectBodyRefused(download("size_bytes = \"3\""), "Type of parameter `size_bytes` doesn't match, expected `None | int`, actual `string (repr: \"3\")`");
    try kit.expectBodyRefused(download("is_deferrable = None"), "Type of parameter `is_deferrable` doesn't match, expected `bool`, actual `NoneType (repr: None)`");
    try kit.expectBodyRefused(download("has_content_based_path = 1"), "Type of parameter `has_content_based_path` doesn't match, expected `None | bool`, actual `int (repr: 1)`");
    // The size is read as its parameter is, before the parameters after it.
    try kit.expectBodyRefused(download("size_bytes = -1, is_executable = 1"), "Integer value is too big to fit in u64: -1");
    try kit.expectBodyRefused(download(h ++ ", size_bytes = 1 << 64"), "Integer value is too big to fit in u64: 18446744073709551616");
    try kit.expectBodyRefused(download(h ++ ", vpnless_url = \"v\""), "ctx.actions.download_file: `vpnless_url` is not supported by the engine yet");
    try kit.expectBodyRefused(download(h ++ ", sha384 = 1"), "Type of parameter `sha384` doesn't match, expected `None | str`, actual `int (repr: 1)`");
    try kit.expectBodyRefused(download(h ++ ", sha348 = \"x\""), "download_file: unexpected keyword argument \"sha348\"");
}

/// A body that calls `cas_artifact("a", "<digest>", "u", <args>)`.
fn cas(comptime digest: []const u8, comptime args: []const u8) []const u8 {
    return "    ctx.actions.cas_artifact(\"a\", \"" ++ digest ++ "\", \"u\", " ++ args ++ ")\n";
}

test "cas: cas_artifact records the blob's SHA-256, its size and the executable bit, and no URL; its result carries nothing" {
    try kit.expectBody(
        \\    a = ctx.actions.cas_artifact("a", "
    ++ sha256 ++
        \\:42", "my-use-case", expires_after_timestamp = 0)
        \\    b = ctx.actions.cas_artifact("b", "
    ++ sha256_upper ++
        \\:+7", "u", expires_after_timestamp = 253402207200, is_executable = True, is_tree = False, is_directory = False, has_content_based_path = None)
        \\    c = ctx.actions.cas_artifact("c", "
    ++ sha256 ++
        \\:18446744073709551615", "u", expires_after_timestamp = -377705023201, has_content_based_path = False)
        \\    out = [a, test_associated(b)]
    , "[<build artifact a bound to root//:t ({L})>, []]" ++
        "\ncas_artifact a [] -> [{t}/a file]: sha256:" ++ sha256 ++ " size 42" ++
        "\ncas_artifact b [] -> [{t}/b file]: sha256:" ++ sha256 ++ " size 7 executable" ++
        "\ncas_artifact c [] -> [{t}/c file fixed]: sha256:" ++ sha256 ++ " size 18446744073709551615");
}

test "cas: has_content_based_path is True unless given, as Buck2's default is (defect: a fixed-path output taken by a content-based read)" {
    try kit.expectBodyRefused(
        \\    o = ctx.actions.declare_output("o", has_content_based_path = False)
        \\    ctx.actions.cas_artifact(o, "
    ++ sha256 ++
        \\:0", "u", expires_after_timestamp = 0)
    , "Artifact `o` was declared with `has_content_based_path = false`, but is now being used with `has_content_based_path = true`");
}

/// The refusal of the digest `d`, caused by `why`.
fn notDigest(comptime d: []const u8, comptime why: []const u8) []const u8 {
    return "Not a valid RE digest: `" ++ d ++ "`\n\nCaused by:\n    " ++ why;
}

test "cas: cas_artifact with a malformed digest refused, with Buck2's cause (defect: a blob read by a digest that names no SHA-256 and size)" {
    try kit.expectBodyRefused(cas(sha256, "expires_after_timestamp = 0"), notDigest(sha256, "The digest is missing a size separator, it should look like `HASH:SIZE`"));
    // A SHA-1: the store keeps blobs by SHA-256 alone.
    try kit.expectBodyRefused(cas(sha1 ++ ":0", "expires_after_timestamp = 0"), notDigest(sha1 ++ ":0", "The digest size (40 chars) does not correspond to a supported digest size"));
    try kit.expectBodyRefused(cas(":0", "expires_after_timestamp = 0"), notDigest(":0", "The digest size (0 chars) does not correspond to a supported digest size"));
    const not_hex = "0: The digest part of the CAS digest is not a valid SHA256 digest\n    1: ";
    try kit.expectBodyRefused(cas(sha256[0..63] ++ "g:0", "expires_after_timestamp = 0"), notDigest(sha256[0..63] ++ "g:0", not_hex ++ "Invalid character 'g' at position 63"));
    // A character of two bytes: its first byte is named, as the character of that value.
    try kit.expectBodyRefused(cas(sha256[0..62] ++ "\u{e9}:0", "expires_after_timestamp = 0"), notDigest(sha256[0..62] ++ "\u{e9}:0", not_hex ++ "Invalid character '\u{c3}' at position 62"));
    const size = "0: The size part of the CAS digest is invalid\n    1: ";
    try kit.expectBodyRefused(cas(sha256 ++ ":", "expires_after_timestamp = 0"), notDigest(sha256 ++ ":", size ++ "cannot parse integer from empty string"));
    inline for (.{ "+", "-1", "1a", "1:2", " 1" }) |s| {
        try kit.expectBodyRefused(cas(sha256 ++ ":" ++ s, "expires_after_timestamp = 0"), notDigest(sha256 ++ ":" ++ s, size ++ "invalid digit found in string"));
    }
    try kit.expectBodyRefused(cas(sha256 ++ ":18446744073709551616", "expires_after_timestamp = 0"), notDigest(sha256 ++ ":18446744073709551616", size ++ "number too large to fit in target type"));
    try kit.expectBodyRefused(cas(sha256 ++ ":184467440737095516150", "expires_after_timestamp = 0"), notDigest(sha256 ++ ":184467440737095516150", size ++ "number too large to fit in target type"));
}

test "cas: a byte that is not a hexadecimal digit is named as Rust writes its character, escapes included" {
    // The byte as the Starlark source writes it, and as the refusal names it.
    const cases = .{
        .{ "\\x00", "\x00", "'\\0'" },
        .{ "\\t", "\t", "'\\t'" },
        .{ "\\r", "\r", "'\\r'" },
        .{ "\\n", "\n", "'\\n'" },
        .{ "'", "'", "'\\''" },
        .{ "\\\\", "\\", "'\\\\'" },
        .{ "\\x01", "\x01", "'\\u{1}'" },
        .{ "\\x1b", "\x1b", "'\\u{1b}'" },
        .{ "\\x7f", "\x7f", "'\\u{7f}'" },
        .{ "~", "~", "'~'" },
    };
    inline for (cases) |c| {
        const d = sha256[0..63] ++ c[1] ++ ":0";
        try kit.expectBodyRefused(cas(sha256[0..63] ++ c[0] ++ ":0", "expires_after_timestamp = 0"), notDigest(d, "0: The digest part of the CAS digest is not a valid SHA256 digest\n    1: Invalid character " ++ c[2] ++ " at position 63"));
    }
}

test "cas: expires_after_timestamp is within a timestamp's seconds; is_tree and is_directory are exclusive and not supported; the digest is checked first" {
    const d = sha256 ++ ":0";
    try kit.expectBodyRefused(cas(d, "expires_after_timestamp = 253402207201"), "Out-of-range value `253402207201` for expires_after_timestamp");
    try kit.expectBodyRefused(cas(d, "expires_after_timestamp = -377705023202"), "Out-of-range value `-377705023202` for expires_after_timestamp");
    try kit.expectBodyRefused(cas("x", "expires_after_timestamp = -377705023202"), notDigest("x", "The digest is missing a size separator, it should look like `HASH:SIZE`"));
    try kit.expectBodyRefused(cas(d, "expires_after_timestamp = 0, is_tree = True, is_directory = True"), "is_tree and is_directory are mutually exclusive");
    try kit.expectBodyRefused(cas(d, "expires_after_timestamp = 0, is_tree = True"), "ctx.actions.cas_artifact: `is_tree` is not supported by the engine yet");
    try kit.expectBodyRefused(cas(d, "expires_after_timestamp = 0, is_directory = True"), "ctx.actions.cas_artifact: `is_directory` is not supported by the engine yet");
}

test "cas: each parameter's type is checked with Buck2's words; expires_after_timestamp is required and of 64 bits" {
    const d = sha256 ++ ":0";
    try kit.expectBodyRefused("    ctx.actions.cas_artifact(\"a\", 1, \"u\", expires_after_timestamp = 0)\n", "Type of parameter `digest` doesn't match, expected `str`, actual `int (repr: 1)`");
    try kit.expectBodyRefused("    ctx.actions.cas_artifact(\"a\", \"" ++ d ++ "\", None, expires_after_timestamp = 0)\n", "Type of parameter `use_case` doesn't match, expected `str`, actual `NoneType (repr: None)`");
    try kit.expectBodyRefused("    ctx.actions.cas_artifact(\"a\", \"" ++ d ++ "\", \"u\")\n", "cas_artifact: missing argument for expires_after_timestamp");
    try kit.expectBodyRefused(cas(d, "expires_after_timestamp = \"0\""), "Type of parameter `expires_after_timestamp` doesn't match, expected `int`, actual `string (repr: \"0\")`");
    try kit.expectBodyRefused(cas(d, "expires_after_timestamp = 1 << 70, is_tree = 1"), "Integer value is too big to fit in i64: 1180591620717411303424");
    try kit.expectBodyRefused(cas(d, "expires_after_timestamp = 0, is_tree = 1"), "Type of parameter `is_tree` doesn't match, expected `bool`, actual `int (repr: 1)`");
    try kit.expectBodyRefused(cas(d, "expires_after_timestamp = 0, has_content_based_path = \"x\""), "Type of parameter `has_content_based_path` doesn't match, expected `None | bool`, actual `string (repr: \"x\")`");
}
