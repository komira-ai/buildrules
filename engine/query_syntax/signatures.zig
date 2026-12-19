//! The signatures of the functions of Buck2's uquery set (app/buck2_query/src/query/syntax/simple/functions at the commit
//! engine/query/query.zig names): each function's name and its arguments, in Buck2's order, each with its name, its type and whether it
//! is optional. engine/query's functions.zig keeps the work of each function and reads its arguments from here, and literals.zig reads
//! which arguments take target expressions.
//!
//! Buck2's `QueryArgType::Value` is the type of the operators' operands only (`union`, `intersect`, `except`, `+`, `-`, `^`), which are not
//! functions here, so the type has no case.

const std = @import("std");

pub const ArgType = enum {
    string,
    integer,
    targets,
    files,
    set,
    query,

    /// The type Buck2 names in its message about a None argument.
    pub fn text(t: ArgType) []const u8 {
        return switch (t) {
            .string => "*string*",
            .integer => "*integer*",
            .targets => "*target expression*",
            .files => "*file expression*",
            .set => "*target or file expression*",
            .query => "*query expression*",
        };
    }

    /// Whether an argument of this type is read as target literals: Buck2's `TargetSet` and `Set`.
    pub fn takesTargets(t: ArgType) bool {
        return t == .targets or t == .set;
    }
};

pub const Arg = struct { name: []const u8, type: ArgType, optional: bool = false };

pub const Signature = struct { name: []const u8, args: []const Arg };

const targets_arg: Arg = .{ .name = "targets", .type = .targets };
const depth_arg: Arg = .{ .name = "depth", .type = .integer, .optional = true };
const captured_arg: Arg = .{ .name = "captured_expr", .type = .query, .optional = true };
const attr_args = [_]Arg{ .{ .name = "attr", .type = .string }, .{ .name = "value", .type = .string }, targets_arg };
const paths_args = [_]Arg{ .{ .name = "from", .type = .targets }, .{ .name = "to", .type = .targets }, captured_arg };

/// Every function, by name, in the order of the name.
pub const table = [_]Signature{
    .{ .name = "allbuildfiles", .args = &.{.{ .name = "universe", .type = .targets }} },
    .{ .name = "allpaths", .args = &paths_args },
    .{ .name = "attrfilter", .args = &attr_args },
    .{ .name = "attrregexfilter", .args = &attr_args },
    .{ .name = "buildfile", .args = &.{targets_arg} },
    .{ .name = "configuration_deps", .args = &.{} },
    .{ .name = "deps", .args = &.{ targets_arg, depth_arg, captured_arg } },
    .{ .name = "exec_deps", .args = &.{} },
    .{ .name = "filter", .args = &.{ .{ .name = "regex", .type = .string }, .{ .name = "set", .type = .set } } },
    .{ .name = "first_order_deps", .args = &.{} },
    .{ .name = "inputs", .args = &.{targets_arg} },
    .{ .name = "kind", .args = &.{ .{ .name = "regex", .type = .string }, targets_arg } },
    .{ .name = "labels", .args = &.{ .{ .name = "attr", .type = .string }, targets_arg } },
    .{ .name = "nattrfilter", .args = &attr_args },
    .{ .name = "owner", .args = &.{.{ .name = "files", .type = .files }} },
    .{ .name = "rbuildfiles", .args = &.{ .{ .name = "universe", .type = .files }, .{ .name = "argset", .type = .files } } },
    .{ .name = "rdeps", .args = &.{ .{ .name = "universe", .type = .targets }, targets_arg, depth_arg, captured_arg } },
    .{ .name = "somepath", .args = &paths_args },
    .{ .name = "target_deps", .args = &.{} },
    .{ .name = "targets_in_buildfile", .args = &.{.{ .name = "files", .type = .files }} },
    .{ .name = "testsof", .args = &.{targets_arg} },
    .{ .name = "toolchain_deps", .args = &.{} },
};

/// The signature of the function `name`, or null when there is none.
pub fn find(name: []const u8) ?*const Signature {
    for (&table) |*s| {
        if (std.mem.eql(u8, s.name, name)) return s;
    }
    return null;
}
