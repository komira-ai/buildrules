//! The limits of one analysis (the build engine's cache write rule 3: a limit on time and memory stops a runaway rule): a number of
//! interpreter steps and a number of bytes held, each a flag of the program that runs the analysis, with a default.
//!
//! | flag | what it caps | default |
//! |---|---|---|
//! | `--analysis-max-steps=<n>` | the interpreter's steps the analysis runs: each statement, each iteration of a loop or a comprehension, each call (the step limit of engine/starlark's `Limits`) | 200000000 |
//! | `--analysis-max-bytes=<n>` | the bytes the analysis holds, above what its package's session held before it began (the memory limit of `Limits`) | 2147483648 (2 GiB) |
//!
//! A step is the one measure of time the analysis has: it reads no clock, so a cap of steps stops the same rule at the same statement on
//! every machine. `<n>` is a decimal number of at least 1, with no sign; anything else is refused, naming the flag.

const std = @import("std");

pub const Limits = struct {
    max_steps: u64 = default_max_steps,
    max_bytes: usize = default_max_bytes,

    pub const default_max_steps: u64 = 200_000_000;
    pub const default_max_bytes: usize = 2 << 30;

    pub const steps_flag = "--analysis-max-steps";
    pub const bytes_flag = "--analysis-max-bytes";

    /// Why a flag was refused: the flag and the value it was given.
    pub const Refusal = struct { flag: []const u8 = "", value: []const u8 = "" };

    /// Reads the argument `arg` when it is one of the two flags, `<flag>=<n>`: sets its limit and gives true. Gives false for any other
    /// argument. A value that is not a number of at least 1 that fits is refused (`error.InvalidFlag`), with `refusal` set.
    pub fn flag(l: *Limits, arg: []const u8, refusal: *Refusal) error{InvalidFlag}!bool {
        if (valueOf(arg, steps_flag)) |v| {
            l.max_steps = try count(u64, steps_flag, v, refusal);
            return true;
        }
        if (valueOf(arg, bytes_flag)) |v| {
            l.max_bytes = try count(usize, bytes_flag, v, refusal);
            return true;
        }
        return false;
    }
};

/// The value of `arg` when it is `<name>=<value>`.
fn valueOf(arg: []const u8, name: []const u8) ?[]const u8 {
    if (!std.mem.startsWith(u8, arg, name) or arg.len == name.len or arg[name.len] != '=') return null;
    return arg[name.len + 1 ..];
}

/// The number `v` of the flag `name`: decimal digits only, at least 1.
fn count(comptime T: type, name: []const u8, v: []const u8, refusal: *Limits.Refusal) error{InvalidFlag}!T {
    const n = digits(T, v) orelse 0;
    if (n == 0) {
        refusal.* = .{ .flag = name, .value = v };
        return error.InvalidFlag;
    }
    return n;
}

/// The value of the decimal digits `v`, or null when `v` is empty, holds another character, or does not fit `T`.
fn digits(comptime T: type, v: []const u8) ?T {
    if (v.len == 0) return null;
    for (v) |c| if (!std.ascii.isDigit(c)) return null;
    return std.fmt.parseInt(T, v, 10) catch null;
}

/// The message of a refused flag: ``--analysis-max-steps: `<value>` is not a number of at least 1``.
pub fn message(a: std.mem.Allocator, r: Limits.Refusal) std.mem.Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "{s}: `{s}` is not a number of at least 1", .{ r.flag, r.value });
}
