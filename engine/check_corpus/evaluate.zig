//! `evaluate`: every package of a checkout's root cell evaluated through the engine, as `buck2 uquery //...` reads them, and their targets
//! printed as `buck2 uquery //... --output-all-attributes --json` prints them: engine/cquery's unconfigured nodes, written by engine/query's
//! output.
//!
//! The packages are the directories of the root cell that hold a build file named `BUCK`, the name Buck2 reads (the caller sets RULES.toml's
//! `build_file_name` to it, whatever the checkout's says), that RULES.toml does not ignore and that no other cell holds, in the order of
//! their paths. Each is evaluated once (engine/config's `Graph`), with the globals of a package whose targets are analysed (engine/check_load's
//! `corpus.natives`, which Buck2's prelude loads with: its `attrs.exec_dep(providers = [RunInfo])` takes their `RunInfo`) and Buck2's
//! configuration (`read_config` answers the values given, or its default: engine/rule's buck2_config.zig). A package that fails is
//! recorded with engine/config's message and the others are still evaluated: the comparison reports it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const config = @import("config");
const query = @import("query");
const cquery = @import("cquery");
const check_load = @import("check_load");
const compare = @import("compare.zig");
const graph = query.graph;

/// The name of the build file Buck2 reads.
pub const build_file: rules_toml.BuildFileName = .BUCK;

pub const Options = struct {
    /// The sessions of the packages.
    gpa: Allocator,
    /// RULES.toml, its `build_file_name` `build_file`.
    rules: *const rules_toml.Rules,
    resolver: *const labels.Resolver,
    /// The checkout: RULES.toml at its root.
    repository: tree.Tree,
    /// The tree of each external cell a load may read.
    external: []const tree.loader.Mount = &.{},
    /// The machine `host_info()` describes.
    machine: rule.load_natives.Machine = .{},
    /// Buck2's configuration: the `-c` flags its query was run with.
    buck2_config: []const rule.buck2_config.Setting = &.{},
};

pub const Evaluated = struct {
    /// How many packages were evaluated, those that failed among them.
    packages: usize,
    /// The targets, printed (an object from each label to the object of its attributes).
    json: []const u8,
    failed: []const compare.Failed,
    sets: compare.Sets,
};

pub const Error = error{ OutOfMemory, Refused };

/// The packages of `o.repository`'s root cell, evaluated and printed; a tree that cannot be walked is refused, `why` saying where.
/// Everything is allocated from `a`, the sessions from `o.gpa`, freed before it returns.
pub fn evaluate(a: Allocator, o: Options, why: *[]const u8) Error!Evaluated {
    var g = config.Graph.init(a, .{
        .gpa = o.gpa,
        .rules = o.rules,
        .resolver = o.resolver,
        .repository = o.repository,
        .natives = try check_load.corpus.natives(a),
        .external = o.external,
        .machine = o.machine,
        .buck2_config = o.buck2_config,
    });
    defer g.deinit();
    var walked: std.ArrayList([]const u8) = .empty;
    var tf: tree.Failure = .{};
    cquery.command.walk(a, o.repository, o.resolver, @tagName(o.rules.build_file_name), "", &walked, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => {
            why.* = try std.mem.concat(a, u8, &.{ "cannot list `", tf.input, "`: ", tf.message });
            return error.Refused;
        },
    };
    const under = try o.resolver.packagesUnder(a, .{ .cell = o.resolver.root, .path = "" }, walked.items);
    const dirs = try a.dupe(labels.CellPath, under);
    std.mem.sort(labels.CellPath, dirs, {}, pathLess);

    var nodes: std.ArrayList(*const graph.Node) = .empty;
    var failed: std.ArrayList(compare.Failed) = .empty;
    var sets: compare.Sets = .{};
    for (dirs) |cp| {
        const p = g.package(cp) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Refused => {
                try failed.append(a, .{ .package = try cp.text(a), .message = g.message });
                continue;
            },
        };
        for (p.nodes) |*n| {
            const node = try a.create(graph.Node);
            node.* = try cquery.unconfigured.convert(a, p, n);
            try nodes.append(a, node);
            // The rule's attributes live in the package's session: what is kept of them is copied.
            for (n.rule.spec) |e| {
                if (e.attr.set) try sets.add(a, try a.dupe(u8, n.text), try a.dupe(u8, e.name));
            }
        }
    }
    var out: std.Io.Writer.Allocating = .init(a);
    var qf: query.Failure = .{};
    // Every attribute is printed, and no regex of `all_attributes` (the empty one) can refuse a name: what is left is memory.
    query.output.write(a, &out.writer, .{ .targets = nodes.items }, .{ .format = .json, .attributes = &.{query.output.all_attributes} }, o.resolver, &qf) catch
        return error.OutOfMemory;
    return .{ .packages = dirs.len, .json = out.written(), .failed = failed.items, .sets = sets };
}

fn pathLess(_: void, x: labels.CellPath, y: labels.CellPath) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}
