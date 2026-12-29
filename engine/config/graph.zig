//! The target nodes configuration reads: the packages of a repository, each evaluated (engine/rule's `evalPackage`) the first time one of
//! its targets is asked for, with the globals a host gives (`Options.natives`: engine/select's and the providers of providers.zig), and
//! kept for the graph's life; and the configuration targets' providers once computed (rules.zig).
//!
//! A refusal (a package that fails to evaluate, a target its package does not have, a configuration target that is not what it must be)
//! is `error.Refused`, its message in `Graph.message`, as Buck2 words it where Buck2 has the case:
//!
//! - a package that fails: `Error evaluating build file: `<build file>``, then the interpreter's error;
//! - a missing target: ``Unknown target `<name>` from package `<cell//path>`.``.

const std = @import("std");
const Allocator = std.mem.Allocator;
const labels = @import("labels");
const tree = @import("tree");
const rules_toml = @import("rules_toml");
const rule = @import("rule");
const data = @import("data.zig");
const rules = @import("rules.zig");
const transition = @import("transition.zig");

pub const Error = error{ OutOfMemory, Refused };

pub const Options = struct {
    /// The sessions of the packages (engine/rule's `Options.gpa`).
    gpa: Allocator,
    rules: *const rules_toml.Rules,
    resolver: *const labels.Resolver,
    /// The repository: RULES.toml at its root.
    repository: tree.Tree,
    natives: rule.package.Natives = .{},
    /// The tree of each external cell (engine/rule's `Options.external`): a package of an external cell is read from it, and a `load()` of a
    /// file of one. With none mounted, a package of an external cell is refused as its build file is not in the repository.
    external: []const tree.loader.Mount = &.{},
    /// The machine `host_info()` describes to every package (engine/rule's `Options.machine`).
    machine: rule.load_natives.Machine = .{},
    /// engine/rule's `Options.fail_after`, given to each package's evaluation: the tests set it to refuse each allocation of the interpreter
    /// in turn, which reaches the allocations inside its arenas.
    fail_after: ?usize = null,
    /// engine/rule's `Options.missing_sources`, given to each package's evaluation.
    missing_sources: bool = false,
    /// engine/rule's `Options.buck2_config`, given to each package's evaluation: `read_config` answers as Buck2 does.
    buck2_config: ?[]const rule.buck2_config.Setting = null,
};

pub const Graph = struct {
    /// What the graph's results are made in: an arena that outlives it.
    a: Allocator,
    o: Options,
    /// Each package evaluated so far; each lives at its address until `deinit`.
    packages: std.ArrayList(*rule.Package) = .empty,
    /// The providers of each configuration target computed so far (rules.zig).
    infos: std.ArrayList(Known) = .empty,
    /// The configuration targets whose providers are being computed, outermost first: one met again is a cycle.
    computing: std.ArrayList(labels.Label) = .empty,
    /// Why the last `error.Refused` was given.
    message: []const u8 = "",
    /// What each transition gave so far, by its key (transition.zig, `apply`).
    transitions: std.StringHashMapUnmanaged(transition.Applied) = .empty,
    /// The value of each label a transition was given so far, by its text (transition.zig, `labelValue`).
    label_values: std.StringHashMapUnmanaged(@import("starlark_eval").value.Value) = .empty,
    /// How many times a transition's `impl` was called.
    impl_calls: usize = 0,
    /// The package files of the root cell's root directory, evaluated once for the configuration constructor (modifier.zig).
    root_files: ?*rule.Package = null,
    /// The configuration the constructor gave, by what it was given (modifier.zig).
    constructed: std.StringHashMapUnmanaged(*const data.Configuration) = .empty,
    /// The soft errors so far, in their order: each a message of the category `cfg_modifier_unresolvable` (modifier.zig).
    soft_errors: std.ArrayList([]const u8) = .empty,

    pub const Known = struct { label: labels.Label, info: rules.Info };

    pub fn init(a: Allocator, o: Options) Graph {
        return .{ .a = a, .o = o };
    }

    pub fn deinit(g: *Graph) void {
        for (g.packages.items) |p| p.deinit();
        if (g.root_files) |p| p.deinit();
    }

    /// Fails with `message`: `fmt` with each `{s}` in it replaced by the next of `args` (one per `{s}`), made in the graph's arena.
    pub fn refuse(g: *Graph, fmt: []const u8, args: []const []const u8) Error {
        var len = fmt.len - 3 * args.len;
        for (args) |x| len += x.len;
        const out = try g.a.alloc(u8, len);
        var rest = fmt;
        var at: usize = 0;
        for (args) |x| {
            const i = std.mem.indexOf(u8, rest, "{s}").?;
            @memcpy(out[at..][0..i], rest[0..i]);
            @memcpy(out[at + i ..][0..x.len], x);
            at += i + x.len;
            rest = rest[i + 3 ..];
        }
        @memcpy(out[at..], rest);
        g.message = out;
        return error.Refused;
    }

    /// The package `cp`, evaluated the first time it is asked for.
    pub fn package(g: *Graph, cp: labels.CellPath) Error!*const rule.Package {
        for (g.packages.items) |p| if (p.path.eql(cp)) return p;
        var failure: rule.package.Failure = .{};
        const o = g.o;
        const p = rule.evalPackage(g.a, .{ .gpa = o.gpa, .resolver = o.resolver, .rules = o.rules, .repository = o.repository, .external = o.external, .machine = o.machine, .package = cp, .natives = o.natives, .fail_after = o.fail_after, .missing_sources = o.missing_sources, .buck2_config = o.buck2_config }, &failure) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.PackageFailed => return g.refuse("Error evaluating build file: `{s}//{s}`\n{s}", &.{ cp.cell, try buildFile(g, cp), std.mem.trimEnd(u8, failure.rendered, "\n") }),
        };
        const held = g.a.create(rule.Package) catch |e| {
            var dropped = p;
            dropped.deinit();
            return e;
        };
        held.* = p;
        g.packages.append(g.a, held) catch |e| {
            held.deinit();
            return e;
        };
        return held;
    }

    /// The node of the target `l` (its sub-targets are not read).
    pub fn node(g: *Graph, l: labels.Label) Error!*const rule.Node {
        const p = try g.package(l.packagePath());
        return p.node(l.name) orelse g.refuse("Unknown target `{s}` from package `{s}//{s}`.", &.{ l.name, l.cell, l.package });
    }

    /// The providers of the configuration target `l` (rules.zig, `info`).
    pub fn info(g: *Graph, l: labels.Label) Error!rules.Info {
        return rules.info(g, l);
    }
};

fn buildFile(g: *Graph, cp: labels.CellPath) Allocator.Error![]const u8 {
    const name = @tagName(g.o.rules.build_file_name);
    return rule.package.join(g.a, cp.path, name);
}
