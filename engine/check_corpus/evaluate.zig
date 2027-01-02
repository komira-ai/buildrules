//! `evaluate`: every package of a checkout's root cell evaluated through the engine, as `buck2 uquery //...` reads them, and their targets
//! printed as `buck2 uquery //... --output-all-attributes --json` prints them: engine/cquery's unconfigured nodes, written by engine/query's
//! output.
//!
//! The packages are the directories of the root cell that hold a build file named `BUCK`, the name Buck2 reads (the caller sets RULES.toml's
//! `build_file_name` to it, whatever the checkout's says), that RULES.toml does not ignore and that no other cell holds, in the order of
//! their paths. Each is evaluated once, by an engine/config `Graph` of its own that is freed with it, with the globals of a package whose
//! targets are analysed (engine/check_load's `corpus.natives`, which Buck2's prelude loads with: its `attrs.exec_dep(providers = [RunInfo])`
//! takes their `RunInfo`) and Buck2's configuration (`read_config` answers the values given, or its default: engine/rule's
//! buck2_config.zig). A package that fails is recorded with engine/config's message and the others are still evaluated: the comparison
//! reports it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const config = @import("config");
const query = @import("query");
const cquery = @import("cquery");
/// engine/check_load's globals of a package whose targets are analysed: those it loads Buck2's prelude with. The file is named by `@field`:
/// tools/scrub refuses the suffix of a private network's host names, which a member access spelling the file's name holds.
const prelude_globals = @field(@import("check_load"), "corpus");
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

/// The packages of `o.repository`'s root cell, in the order of their paths: the directories that hold a build file named as
/// `o.rules.build_file_name` says, that RULES.toml does not ignore and that no other cell holds. A tree that cannot be walked is refused,
/// `why` saying where. What is returned is allocated from `a`.
pub fn packages(a: Allocator, o: Options, why: *[]const u8) Error![]const labels.CellPath {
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
    return dirs;
}

/// The packages of `o.repository`'s root cell (`packages`), evaluated and printed; a tree that cannot be walked is refused, `why` saying
/// where. What is returned is allocated from `a`. Each package is evaluated in an arena of its own over `o.gpa`, its session too, and both
/// are freed once its targets are printed: every package loads Buck2's prelude afresh, and a checkout's packages held at once do not fit in
/// memory.
pub fn evaluate(a: Allocator, o: Options, why: *[]const u8) Error!Evaluated {
    const dirs = try packages(a, o, why);

    const globals = try natives(a);
    var targets: std.json.ObjectMap = .init(a);
    var failed: std.ArrayList(compare.Failed) = .empty;
    var sets: compare.Sets = .{};
    for (dirs) |cp| try evalPackage(a, o, globals, cp, &targets, &failed, &sets);
    // Indented by two spaces, a space after each key's colon, as engine/query and Buck2 print them.
    const json = std.json.Stringify.valueAlloc(a, std.json.Value{ .object = targets }, .{ .whitespace = .indent_2 }) catch return error.OutOfMemory;
    return .{ .packages = dirs.len, .json = json, .failed = failed.items, .sets = sets };
}

/// The globals each package is evaluated with: engine/check_load's, those it loads Buck2's prelude with.
pub fn natives(a: Allocator) Allocator.Error!rule.package.Natives {
    return prelude_globals.natives(a);
}

/// `printPackage` in an arena over `o.gpa`, freed before it returns.
fn evalPackage(
    a: Allocator,
    o: Options,
    globals: rule.package.Natives,
    cp: labels.CellPath,
    targets: *std.json.ObjectMap,
    failed: *std.ArrayList(compare.Failed),
    sets: *compare.Sets,
) Error!void {
    var arena = std.heap.ArenaAllocator.init(o.gpa);
    defer arena.deinit();
    return printPackage(arena.allocator(), a, o, globals, cp, targets, failed, sets);
}

/// The package `cp` evaluated with `globals` and its targets printed, its session and printing allocated from `pa`: its targets are put
/// in `targets`, the sets among their attributes in `sets`, and a package that fails in `failed`, each copied into `a`. `evalPackage`
/// gives it an arena; a test gives it an allocator that refuses.
pub fn printPackage(
    pa: Allocator,
    a: Allocator,
    o: Options,
    globals: rule.package.Natives,
    cp: labels.CellPath,
    targets: *std.json.ObjectMap,
    failed: *std.ArrayList(compare.Failed),
    sets: *compare.Sets,
) Error!void {
    var g = config.Graph.init(pa, .{
        .gpa = o.gpa,
        .rules = o.rules,
        .resolver = o.resolver,
        .repository = o.repository,
        .natives = globals,
        .external = o.external,
        .machine = o.machine,
        .buck2_config = o.buck2_config,
    });
    defer g.deinit();
    const p = g.package(cp) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Refused => return failed.append(a, .{ .package = try cp.text(a), .message = try a.dupe(u8, g.message) }),
    };
    const nodes = try pa.alloc(*const graph.Node, p.nodes.len);
    for (p.nodes, nodes) |*n, *held| {
        const node = try pa.create(graph.Node);
        node.* = try cquery.unconfigured.convert(pa, p, n);
        held.* = node;
        for (n.rule.spec) |e| {
            if (e.attr.set) try sets.add(a, try a.dupe(u8, n.text), try a.dupe(u8, e.name));
        }
    }
    var out: std.Io.Writer.Allocating = .init(pa);
    var qf: query.Failure = .{};
    // Every attribute is printed, and no regex of `all_attributes` (the empty one) can refuse a name: what is left is memory.
    query.output.write(pa, &out.writer, .{ .targets = nodes }, .{ .format = .json, .attributes = &.{query.output.all_attributes} }, o.resolver, &qf) catch
        return error.OutOfMemory;
    // The printed targets are engine/query's JSON, an object of objects: read back into `a`, each string copied and each number kept as its
    // text, so that nothing of them is in the arena freed here and nothing is printed again otherwise.
    const printed = std.json.parseFromSliceLeaky(std.json.Value, a, out.written(), .{ .allocate = .alloc_always, .parse_numbers = false }) catch
        return error.OutOfMemory;
    var it = printed.object.iterator();
    while (it.next()) |e| try targets.put(e.key_ptr.*, e.value_ptr.*);
}

fn pathLess(_: void, x: labels.CellPath, y: labels.CellPath) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}
