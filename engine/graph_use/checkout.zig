//! `open`: the options a package of a checkout is evaluated with, made from the checkout's tree. It reads RULES.toml at the root of the tree,
//! names its build files `BUCK` (what `buck2 uquery` reads, whatever RULES.toml's `build_file_name` says), resolves its cells, and mounts the
//! tree given for each external cell after checking that RULES.toml pins the cell. `graph build` (command.zig), `job-analyze` (job.zig) and
//! the engine's C library open a checkout this way.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const check_corpus = @import("check_corpus");
const produce = @import("produce.zig");

/// The tree of an external cell (`--cell-dir CELL=DIR`).
pub const CellTree = struct { cell: []const u8, tree: tree.Tree };

pub const Inputs = struct {
    /// The sessions of the packages.
    gpa: Allocator,
    /// The checkout, RULES.toml at its root.
    repo: tree.Tree,
    /// The tree of each external cell a load may read.
    cells: []const CellTree = &.{},
    /// Buck2's configuration: the `-c` settings.
    config: []const rule.buck2_config.Setting = &.{},
    /// The machine `host_info()` describes.
    machine: rule.load_natives.Machine = .{},
};

pub const Error = error{ OutOfMemory, Refused };

/// The options of the checkout `in.repo`, with no table `configured`, allocated from `a`. RULES.toml that cannot be read or is refused, a
/// cell it names that does not resolve, and a cell of `in.cells` that RULES.toml does not pin are refused, `why` saying which.
pub fn open(a: Allocator, in: Inputs, why: *[]const u8) Error!produce.Options {
    var tf: tree.Failure = .{};
    const text = in.repo.read(a, produce.rules_file, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return refuse(a, why, &.{ "cannot read RULES.toml: ", tf.message }),
    };
    var refusal: rules_toml.Refusal = .{};
    const rules = try a.create(rules_toml.Rules);
    rules.* = rules_toml.load(a, produce.rules_file, text, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => return refuse(a, why, &.{refusal.message}),
    };
    rules.build_file_name = check_corpus.evaluate.build_file;
    var lf: labels.Failure = .{};
    const resolver = try a.create(labels.Resolver);
    resolver.* = labels.Resolver.init(a, rules, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return refuse(a, why, &.{lf.message}),
    };
    const mounts = try a.alloc(tree.loader.Mount, in.cells.len);
    for (in.cells, mounts) |c, *m| {
        const pin = for (rules.external_cells) |*x| {
            if (std.mem.eql(u8, x.name, c.cell)) break x;
        } else return refuse(a, why, &.{ "--cell-dir names `", c.cell, "`, which is not an external cell of RULES.toml" });
        const external = try a.create(tree.ExternalTree);
        external.* = tree.ExternalTree.init(a, c.tree, rules, pin);
        m.* = .{ .cell = c.cell, .tree = external.tree() };
    }
    return .{
        .gpa = in.gpa,
        .rules = rules,
        .resolver = resolver,
        .repository = in.repo,
        .external = mounts,
        .machine = in.machine,
        .buck2_config = in.config,
    };
}

fn refuse(a: Allocator, why: *[]const u8, parts: []const []const u8) Error {
    why.* = try std.mem.concat(a, u8, parts);
    return error.Refused;
}
