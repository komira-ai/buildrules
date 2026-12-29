//! `ctx.actions.digest_config()`: the daemon's digest configuration as a rule's implementation reads it (Buck2's `StarlarkDigestConfig`,
//! app/buck2_build_api/src/interpreter/rule_defs/digest_config.rs, and `CasDigestConfig`, app/buck2_common/src/cas_digest.rs, at the
//! commit analysis.zig names), whose type is `DigestConfig`.
//!
//! Buck2 reads the configuration from `[buck2] digest_algorithms` of the root cell's `.buckconfig` (app/buck2_common/src/init.rs,
//! `DaemonStartupConfig`; app/buck2_server/src/daemon/state.rs): a comma-separated list of `SHA1`, `SHA256`, `BLAKE3` and
//! `BLAKE3-KEYED` (any other name is refused: ``Invalid Digest algorithm: `<name>` ``), the first the preferred one, at most one of
//! each width (`SHA1` is 160 bits, the others 256). Unset, an open-source Buck2 uses `SHA256`. The engine's store names every blob
//! and tree by SHA-256 alone, so it answers as `[buck2] digest_algorithms = SHA256` does, whatever the repository's own file holds:
//!
//! | method | answer |
//! |---|---|
//! | `allows_sha1()` | `False` |
//! | `allows_sha256()` | `True` |
//! | `allows_blake3()` | `False` |
//! | `allows_blake3_keyed()` | `False` |
//!
//! Written `CasDigestConfig(preferred = SHA256, source preferred = SHA256)` (Buck2's `Display` of the configuration), equal only to
//! itself and not hashable: Buck2 makes a new value at each call.

const std = @import("std");
const eval = @import("starlark_eval");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const Writer = std.Io.Writer;

pub const kind: eval.value.HostKind = .{ .name = "DigestConfig", .repr = write, .attr = attr, .attr_names = attrNames };

/// A new digest configuration value, made in the evaluator's arena.
pub fn make(ev: *Eval) Error!Value {
    const marker = try ev.arena.create(u8);
    marker.* = 0;
    return .{ .host = .{ .kind = &kind, .ptr = marker } };
}

fn write(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return w.writeAll("CasDigestConfig(preferred = SHA256, source preferred = SHA256)");
}

/// The method `name`, which answers `answer` and takes no argument.
fn method(comptime name: []const u8, comptime answer: bool) eval.value.Builtin {
    const S = struct {
        fn call(ev: *Eval, _: ?Value, args: Args) Error!Value {
            try args.count(ev, name, 0, 0);
            return .{ .bool = answer };
        }
    };
    return .{ .name = name, .call = S.call };
}

const builtins = [_]eval.value.Builtin{
    method("allows_blake3", false),
    method("allows_blake3_keyed", false),
    method("allows_sha1", false),
    method("allows_sha256", true),
};

const names = blk: {
    var out: [builtins.len][]const u8 = undefined;
    for (&out, builtins) |*n, m| n.* = m.name;
    break :blk out;
};

fn attr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    for (&builtins) |*b| {
        if (!std.mem.eql(u8, b.name, name)) continue;
        const bound = try ev.arena.create(eval.value.Bound);
        bound.* = .{ .receiver = .{ .host = .{ .kind = &kind, .ptr = ptr } }, .method = b };
        return .{ .bound = bound };
    }
    return null;
}

fn attrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &names;
}
