//! `ctx.actions.digest_config()` (digest_config.zig): the answers of the digest configuration of a store that hashes with SHA-256 alone.

const kit = @import("kit_test.zig");

test "digest_config: the engine answers as `[buck2] digest_algorithms = SHA256` does: SHA-256 allowed, no other algorithm" {
    try kit.expectBody(
        \\    d = ctx.actions.digest_config()
        \\    out = [repr(d), str(d), type(d), d.allows_sha1(), d.allows_sha256(), d.allows_blake3(), d.allows_blake3_keyed(), dir(d), hasattr(d, "nope")]
    , "[\"CasDigestConfig(preferred = SHA256, source preferred = SHA256)\", \"CasDigestConfig(preferred = SHA256, source preferred = SHA256)\", \"DigestConfig\", " ++
        "False, True, False, False, [\"allows_blake3\", \"allows_blake3_keyed\", \"allows_sha1\", \"allows_sha256\"], False]");
}

test "digest_config: each call gives a new value, equal to itself only, and not hashable (Buck2 allocates one at each call)" {
    try kit.expectBody(
        \\    d = ctx.actions.digest_config()
        \\    out = [d == d, d == ctx.actions.digest_config()]
    , "[True, False]");
    try kit.expectBodyRefused("    x = {ctx.actions.digest_config(): 1}\n", "Value of type `DigestConfig` is not hashable");
}

test "digest_config: http_archive's choice of where to run a download (prelude/http_archive/http_archive.bzl) is local for a sha1 or a sha256" {
    try kit.expectBody(
        \\    sha1 = "a"
        \\    sha256 = None
        \\    digest_config = ctx.actions.digest_config()
        \\    prefer_local = True
        \\    if sha1 != None and digest_config.allows_sha1():
        \\        prefer_local = False
        \\    elif sha256 != None and digest_config.allows_sha256():
        \\        prefer_local = False
        \\    sha256 = "b"
        \\    sha1 = None
        \\    other_local = True
        \\    if sha1 != None and digest_config.allows_sha1():
        \\        other_local = False
        \\    elif sha256 != None and digest_config.allows_sha256():
        \\        other_local = False
        \\    out = [prefer_local, other_local]
    , "[True, False]");
}

test "digest_config: DigestConfig is a type an annotation names, and the call and the methods take no argument" {
    try kit.expectBody(
        \\    def f(x: DigestConfig) -> bool:
        \\        return x.allows_sha256()
        \\    out = f(ctx.actions.digest_config())
    , "True");
    try kit.expectBodyRefused("    ctx.actions.digest_config(1)\n", "digest_config: got 1 arguments, want at most 0");
    try kit.expectBodyRefused("    ctx.actions.digest_config().allows_sha1(1)\n", "allows_sha1: got 1 arguments, want at most 0");
    try kit.expectBodyRefused("    ctx.actions.digest_config().allows_blake3(x = 1)\n", "allows_blake3: unexpected keyword argument \"x\"");
}

test "digest_config: allows_sha256 and allows_blake3_keyed refuse an argument as the other two methods do" {
    try kit.expectBodyRefused("    ctx.actions.digest_config().allows_sha256(1)\n", "allows_sha256: got 1 arguments, want at most 0");
    try kit.expectBodyRefused("    ctx.actions.digest_config().allows_blake3_keyed(1)\n", "allows_blake3_keyed: got 1 arguments, want at most 0");
}
