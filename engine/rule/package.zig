//! `evalPackage`: one package evaluated (Buck2's `eval_package` of app/buck2_interpreter_for_build at the commit attrs.zig names). Its
//! build file is read from the repository's tree, run in a session of the interpreter, and frozen; each rule call in it makes one target
//! node, its attribute values coerced to the rule's attribute types. The result is the package (`Package`): its nodes in the order they
//! were declared, the files its evaluation loaded, the edges of its load graph (`Package.loads`), and its validity set.
//!
//! Before the build file runs, the package files of the package's directory and of the directories above it are evaluated in the same
//! session (package_file.zig, `chain`): they give the package its super package, the `visibility` and `within_view` of a target that
//! gives none and the package values `read_package_value` reads.
//!
//! Every file the evaluation reads goes through one `Recording` of the repository's tree: the build file, each module a `load` names
//! (the loader below, over engine/tree's `Loader`, reads `load` bytes with `Tree.read`), the `globals` file of RULES.toml, the listings of
//! `glob()`, the stats of each source an attribute names, each package file read or looked for, each lockfile `npm_lock()` reads
//! and the npm-shrinkwrap.json it looks for beside it, and each package.json `npm_script()` reads. Those records are the package's validity set (`Package.validity`): the package
//! holds at another tree when each call, made again there, sees what it saw (rule.zig, `holds`). A package of an external cell is read
//! through engine/tree's `Overlay` over the repository and `Options.external`, which mounts the tree of each external cell at its
//! project path (`.external/<cell>`): its build file, `glob()` listings and sources are recorded there. The files a `load` of an external
//! cell reads come from the mounted tree directly (pinned by its digest) and are not recorded.
//!
//! What a file sees (Buck2 registers its natives as globals of every file, and its prelude's `native` struct names them again):
//!
//! - every file: the universe, `anon_rule` and `rule` (spec.zig), `attrs`, `exec_group` and `DefaultExecGroup` (engine/attrs), `plugins` (plugins.zig), `transition`
//!   (transition.zig), `call_stack` (call_stack.zig), the natives below and those of package_file.zig and load_natives.zig, the stubs of the natives the engine does not
//!   implement yet (stubs.zig), `__buck2_builtins__` (the namespace of every global that is not one of starlark-rust's standard ones, nor `native` or `__internal__`), and
//!   `native`, the namespace of the natives and `fail`; and the globals of the host (`Natives`, `Options.natives`): what a later module
//!   gives an evaluation (engine/config: `select()` and its kin, and the providers), with the provider an `attrs.dep(providers = ...)`
//!   names and the coercion of a `select()` in an attribute Buck2 makes configurable (spec.zig, `Entry.configurable`);
//! - the build file: also each symbol the `globals` file of RULES.toml exports, which wins over a name of the same text (as Buck2's root
//!   implicit import does), and which `implicit_package_symbol` reads. The `globals` file is a path of the root cell or `cell//path`
//!   (`prelude//prelude.bzl`), and the build files of every cell, an external cell's own included, see it. Each member of its exported
//!   `native` struct is also a global of the build file (Buck2's `native_globals_for_buck_files`, as the prelude's `native = _native` gives
//!   its rules), winning over a symbol of the same name; `native` exported as anything but a struct is refused;
//! - a `.bzl` file outside the directory of the `globals` file (in another cell, or not below it), loaded once that file is evaluated:
//!   also each symbol it exports, `native` among them, as Buck2's prelude import gives a load file not under the prelude's directory (a
//!   `.bzl` a package file loads first, before the `globals` file is evaluated, keeps every file's globals);
//! - every file: `__internal__`, the namespace of `sub_packages()`, which only a build file may call.
//!
//! The natives, with Buck2's parameters and texts. A native that needs the build file's context fails elsewhere with
//! ``` `glob()` can only be called from a build file context; current file context is Bzl ```, the context being Buck2's (`Context`):
//! `Build` while the build file runs, `Package` while a package file runs, and `Bzl` while a `.bzl` file is loaded (a macro of a `.bzl`
//! file that the build file calls runs in the build file's context):
//!
//! | native | what it gives |
//! |---|---|
//! | `glob(include, *, exclude=[])` | the files of the package that match (engine/tree's `glob`); build file only |
//! | `package_name()` | the package's path in its cell, and in a package file its directory's; not in a `.bzl` file being loaded (`Base path is only defined for build file or PACKAGE file; current file context is Bzl`) |
//! | `repository_name()` | `@` and the package's cell |
//! | `get_base_path()` | `package_name()`, by Buck2's other name for it |
//! | `get_cell_name()` | the package's cell |
//! | `rule_exists(name)` | whether the package has a target of that name so far; build file only |
//! | `oncall(name)` | names the package's team: once, before any target is declared, `rule_exists` is asked or `read_oncall` is called (Buck2's three refusals); build file only; `Package.oncall` |
//! | `read_oncall()` | the team `oncall` gave, or None; after it `oncall` is refused; build file only |
//! | `__internal__.sub_packages()` | the packages below the package (each directory below it that holds a build file, not those below another one), as paths relative to it, sorted; build file only |
//! | `read_config(section, key, default=None)` | the value of the key `key` RULES.toml declares in `[config]`, of its declared type; a key it does not declare is refused with the file and line of the read (`section` is not part of the name: RULES.toml keys have none), but read by a file of an external cell (Buck2's prelude) it is `default`, as Buck2 gives the default of a key nothing sets. Each key read is kept, in order (`Host.config_reads`), the package's own reads apart from those of an implementation of its rules. With `Options.buck2_config`, Buck2's answer instead: the value set for the section and key, or `default` (buck2_config.zig) |
//! | `read_root_config(section, key, default=None)` | `read_config`: Buck2 reads the root cell's configuration, and RULES.toml is the one configuration |
//! | `load_symbols(symbols)` | sets each entry of the dict as a symbol of the file being evaluated, which a `load` of it finds, and names the value as an assignment of a global does (a rule takes its key as its name) |
//! | `npm_lock(path)` | the entries of the package-lock.json at `path` in the package, read through the recording (npm.zig); build file only |
//! | `npm_platforms(path)` | the entries each target platform installs from the package-lock.json at `path` in the package, or the refusals of its entries that are not optional, by platform, read through the recording (npm.zig); build file only |
//! | `npm_script(path, script)` | the commands of the script `script` of the package.json at `path` in the package, with its `pre` and `post` scripts, read without a shell through the recording (npm.zig); build file only |
//! | `implicit_package_symbol(name, default=None)` | the symbol of the `globals` file, or `default`; build file only |
//!
//! A rule call (`call`) checks, in Buck2's order: that the rule's file was loaded (`The output of rule() may only be called after the
//! module is loaded`) and the rule named (``Rule defined in `x` must be assigned to a variable, e.g. `my_rule = rule(...)` ``; the
//! package is refused with those words, and a transition no global names with Buck2's, once its build file has run); that it
//! runs in the build file's context (`` `my_rule()` can only be called from a build file context; current file context is Bzl ``); its
//! arguments, all named (starlark-rust's texts, repeated first, then missing, then extra positional, then extra named); then each
//! attribute in the order of the rule's attributes, `name` first and checked as a target name; then that each dependency a value names is
//! within the target's `within_view` (visibility.zig, `outsideView`); then that no target of the package has the name (``Attempted to
//! register target root//p:a twice, ...``).
//!
//! A node holds the value of each attribute a target gave, and the default for the others: `visibility` and `within_view` are always
//! held (the super package's when not given or given `None`: `[]` and `PUBLIC` with no package file), and `None` given for an attribute
//! is its default, as Buck2's `Attribute::coerce` has it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const syntax = @import("starlark_syntax");
const labels = @import("labels");
const tree = @import("tree");
const attrs = @import("attrs");
const rules_toml = @import("rules_toml");
const spec = @import("spec.zig");
const package_file = @import("package_file.zig");
const vis = @import("visibility.zig");
const plugins = @import("plugins.zig");
const buck2_config = @import("buck2_config.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;
const NodeValue = attrs.NodeValue;
const Rule = spec.Rule;
const Session = eval.module.Session;

/// A target node: the target's label, the rule that made it, and the value of each attribute of the rule. The rule lives in the
/// package's session: a node is read only until `Package.deinit`.
pub const Node = struct {
    label: labels.Label,
    /// `cell//package:name`.
    text: []const u8,
    rule: *const Rule,
    /// One per attribute of the rule (`rule.spec`), in its order: the value the target gave, null where it takes the attribute's
    /// default.
    given: []const ?NodeValue,
    /// The targets that may depend on this one: its `visibility`, or its package's.
    visibility: vis.Spec = vis.Spec.nothing,
    /// The targets this one may depend on: its `within_view`, or its package's.
    within_view: vis.Spec = .public,

    /// The value of the attribute at `i` of the rule's attributes: the target's, or the attribute's default.
    pub fn value(n: *const Node, i: usize) NodeValue {
        return n.given[i] orelse n.rule.spec[i].attr.default.?;
    }

    /// The value of the attribute `name`, or null when the rule has no such attribute.
    pub fn get(n: *const Node, name: []const u8) ?NodeValue {
        return n.value(n.rule.index(name) orelse return null);
    }
};

/// A `load` edge: the file that holds the load and the file it names, each `cell//path`.
pub const Load = struct { loader: []const u8, loaded: []const u8 };

/// An evaluated package. It owns the session its rules were made in: `deinit` frees it, and with it the rules its nodes point at.
pub const Package = struct {
    path: labels.CellPath,
    /// The build file, `cell//path/RULES`.
    build_file: []const u8,
    /// In the order the build file declared them.
    nodes: []const Node,
    /// Each file a `load` (or RULES.toml's `globals`) read, `cell//path`, in the order they were first read.
    loaded_files: []const []const u8,
    /// Each edge of the load graph the evaluation made, in the order they were made, each pair once: the build file's load of RULES.toml's
    /// `globals` file first, when RULES.toml has one and the build file ran, then every `load` the session ran (those of the package
    /// files, of the build file and of each `.bzl` file).
    loads: []const Load,
    /// Each package file evaluated for the package, `cell//path`, from the cell's root down.
    package_files: []const []const u8,
    /// The super package its package files made (package_file.zig); its values live in the session.
    super: package_file.Super,
    /// The contact the build file's `oncall()` gave, or null.
    oncall: ?[]const u8,
    /// Every call the evaluation made of the repository's tree, in order (the module comment).
    validity: []const tree.Recording.Record,
    session: *Session,

    pub fn deinit(p: *Package) void {
        p.session.deinit();
    }

    /// The node named `name`, or null.
    pub fn node(p: *const Package, name: []const u8) ?*const Node {
        for (p.nodes) |*n| if (std.mem.eql(u8, n.label.name, name)) return n;
        return null;
    }
};

pub const Options = struct {
    /// Under the session; what the package owns is freed by `Package.deinit`.
    gpa: Allocator,
    resolver: *const labels.Resolver,
    rules: *const rules_toml.Rules,
    /// The repository: its root is the root of the repository.
    repository: tree.Tree,
    /// The tree of each external cell a `load` may read.
    external: []const tree.loader.Mount = &.{},
    /// The package: its cell and its path in the cell.
    package: labels.CellPath,
    /// Where `print()` writes while the package and its package files are evaluated; null: nowhere.
    print: ?*Writer = null,
    limits: eval.interp.Limits = .{},
    /// The allocations of the interpreter to make before each later one is refused as out of memory (the interpreter's
    /// `heap.Budget.fail_after`, as its own tests use it); null: none is. The tests set it to stop an evaluation at each allocation in turn.
    fail_after: ?usize = null,
    /// What the modules after this one give every file (`Natives`); none by default.
    natives: Natives = .{},
    /// The machine `host_info()` describes; unknown by default.
    machine: @import("load_natives.zig").Machine = .{},
    /// Whether to evaluate the package files of the package's directory and those above it only, and not its build file (engine/config
    /// reads the configuration constructor of the root package file so): the package has no target, and needs no build file.
    package_files_only: bool = false,
    /// Whether a source of a target that the repository holds nothing at is taken as a file (engine/attrs's `Package.missing_sources`).
    missing_sources: bool = false,
    /// Buck2's configuration, which `read_config` then reads in place of RULES.toml's `[config]` (buck2_config.zig); null: RULES.toml's.
    buck2_config: ?[]const buck2_config.Setting = null,
};

/// What a host gives the evaluation besides the natives of this module: the globals of the modules after it (engine/select's `select`,
/// engine/config's providers), which values are providers (`attrs.dep(providers = [...])` names them), and what reads a `select()`
/// in a target's value and in an attribute's default (engine/select's coercion). With none, a `select()` is refused as a value of the
/// wrong type and no value is a provider.
pub const Natives = struct {
    /// Every file's globals besides the module's own, sorted by name; one with the name of a native of this module replaces it.
    globals: []const eval.value.Named = &.{},
    /// The provider `v` is, or null when it is not one.
    provider: *const fn (v: Value) ?attrs.types.ProviderId = noProvider,
    selector: ?*const attrs.coerce.Selector = null,
    /// A `PlatformInfo` the host makes, which `transition()` tries the annotations of an `impl` on (transition.zig); null: they are
    /// not tried.
    platform: ?*const fn (ev: *Eval) Error!Value = null,
};

/// Why a package was not evaluated: the error's message, and the error as the interpreter renders it (with the file, line and source
/// line when it has a location).
pub const Failure = struct {
    message: []const u8 = "",
    rendered: []const u8 = "",
};

pub const EvalError = error{ OutOfMemory, PackageFailed };

/// The package `o.package`, its results allocated from `a` (an arena that outlives it; the session is on `o.gpa`).
pub fn evalPackage(a: Allocator, o: Options, failure: *Failure) EvalError!Package {
    const h = try begin(a, o, failure);
    errdefer h.session.deinit();
    const file_name = @tagName(o.rules.build_file_name);
    var tf: tree.Failure = .{};
    const text = if (o.package_files_only) "" else h.recording.tree().read(a, try join(a, h.repo_dir, file_name), &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return refuse(a, failure, try std.fmt.allocPrint(a, "cannot read the build file `{s}`: {s}", .{ h.build_file, tf.message })),
    };
    h.super = try package_file.chain(h, failure);
    if (o.package_files_only) return try result(h);
    var predeclared = h.base;
    if (o.rules.globals) |g| {
        const cp = try globalsFile(a, o.resolver, g, failure);
        const at: eval.loader.Path = .{ .cell = cp.cell, .path = cp.path };
        const file = try Host.read(h, a, at) orelse return refuse(a, failure, try std.fmt.allocPrint(a, "cannot load the globals file `{s}`: {s}", .{ g, h.load_failure.? }));
        const m = h.session.run(.{ .path = try cp.text(a), .text = file.text, .file_type = .bzl, .at = at }) catch |e| return h.failed(failure, e);
        h.globals = m;
        predeclared = try overlay(a, h.base, m);
        h.loaded_bzl = .{ .predeclared = predeclared, .cell = cp.cell, .dir = cp.path[0 .. std.mem.lastIndexOfScalar(u8, cp.path, '/') orelse 0] };
        predeclared = try nativeMembers(a, predeclared, m, failure);
    }
    h.file = .build;
    const path = try join(a, o.package.path, file_name);
    _ = h.session.run(.{ .path = h.build_file, .text = text, .file_type = .buck, .at = .{ .cell = o.package.cell, .path = path }, .predeclared = predeclared }) catch |e| return h.failed(failure, e);
    h.file = .none;
    for (h.made.items) |r| {
        if (r.name == null) {
            return refuse(a, failure, try std.fmt.allocPrint(a, "Rule defined in `{s}` must be assigned to a variable, e.g. `my_rule = rule(...)`", .{r.path}));
        }
    }
    for (h.transitions.items) |tr| if (tr.name == null) return refuse(a, failure, attrs.transition.unassigned);
    return try result(h);
}

/// RULES.toml's `globals` as a file of a cell: `cell//path` names a cell (a name or alias the root cell knows) and a path in it, any other
/// value is a path of the repository, in whichever cell holds it.
fn globalsFile(a: Allocator, resolver: *const labels.Resolver, g: []const u8, failure: *Failure) EvalError!labels.CellPath {
    const sep = std.mem.indexOf(u8, g, "//") orelse return resolver.locate(g);
    var lf: labels.Failure = .{};
    const cell = resolver.cellOf(a, g[0..sep], .{ .cell = resolver.root }, g, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return refuse(a, failure, try std.fmt.allocPrint(a, "cannot load the globals file `{s}`: {s}", .{ g, lf.message })),
    };
    return .{ .cell = cell, .path = g[sep + 2 ..] };
}

/// `base` with each member of the `native` struct the `globals` module `m` exports as a global (Buck2's `native_globals_for_buck_files`,
/// app/buck2_interpreter/src/file_loader.rs, which the prelude import gives a build file): a member wins over a name of the same text.
/// A `native` that is not a struct is refused with Buck2's words.
fn nativeMembers(a: Allocator, base: eval.resolve.Predeclared, m: *const eval.module.Module, failure: *Failure) EvalError!eval.resolve.Predeclared {
    const exported = switch (m.symbol("native")) {
        .exported => |v| v,
        else => return base,
    };
    const members = switch (exported) {
        .structure => |s| s,
        else => return refuse(a, failure, "`native` in `prelude.bzl` must be a struct"),
    };
    const over = try a.alloc(eval.value.Named, members.names.len);
    for (over, members.names, members.values) |*o, name, v| o.* = .{ .name = name, .value = v };
    return layer(a, base, over);
}

/// The host of an evaluation of the package `o.package` and its session, started with every file's globals (`Host.base`) and nothing
/// evaluated yet; `Host.session.deinit` frees the session. modules.zig loads `.bzl` files in it.
pub fn begin(a: Allocator, o: Options, failure: *Failure) EvalError!*Host {
    const h = try a.create(Host);
    const session = try a.create(Session);
    const recording = try a.create(tree.Recording);
    // A repository with external cells mounted reads a package of one of them as it reads any other: by its path in the repository.
    var base = o.repository;
    if (o.external.len != 0) {
        const mounted = try a.create(tree.Overlay);
        mounted.* = tree.Overlay.init(o.repository, o.external);
        base = mounted.tree();
    }
    recording.* = tree.Recording.init(a, base);
    var lf: labels.Failure = .{};
    const repo_dir = o.resolver.projectPath(a, o.package, &lf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return refuse(a, failure, lf.message),
    };
    const file_name = @tagName(o.rules.build_file_name);
    h.* = .{
        .a = a,
        .resolver = o.resolver,
        .rules = o.rules,
        .session = session,
        .recording = recording,
        .loader = .{ .resolver = o.resolver, .repository = recording.tree(), .external = o.external },
        .package = o.package,
        .repo_dir = repo_dir,
        .build_file = try (labels.CellPath{ .cell = o.package.cell, .path = try join(a, o.package.path, file_name) }).text(a),
        .attrs_package = .{ .path = o.package.path, .tree = recording.tree(), .tree_dir = repo_dir, .repo_dir = repo_dir, .build_file = file_name, .missing_sources = o.missing_sources },
        .env = .{ .resolver = o.resolver, .provider = o.natives.provider, .plugin_kind = plugins.kindOf, .all_plugins = plugins.isAll, .selector = o.natives.selector },
        .natives = o.natives,
        .machine = o.machine,
        .buck2_config = o.buck2_config,
    };
    h.base = try h.predeclared();
    session.init(o.gpa, .{
        .kinds = .{
            .bzl = .{ .dialect = syntax.dialect.Dialect.bzl, .predeclared = h.base },
            .buck = .{ .dialect = syntax.dialect.Dialect.buck, .predeclared = h.base },
            .package = .{ .dialect = syntax.dialect.Dialect.buck, .predeclared = h.base },
        },
        .limits = o.limits,
        .loader = .{ .ctx = h, .read = Host.read },
        .out = o.print,
    });
    session.budget.fail_after = o.fail_after;
    return h;
}

/// The package `h` evaluated; its `loads` are allocated from the package's arena.
fn result(h: *Host) Allocator.Error!Package {
    h.package_config_reads = h.config_reads.items.len;
    var loads: std.ArrayList(Load) = .empty;
    var seen: std.HashMapUnmanaged(Load, void, LoadContext, std.hash_map.default_max_load_percentage) = .empty;
    if (h.globals) |m| try addLoad(h.a, &loads, &seen, .{ .loader = h.build_file, .loaded = m.path });
    for (h.session.loads.items) |l| try addLoad(h.a, &loads, &seen, .{ .loader = l.from, .loaded = l.to });
    return .{
        .path = h.package,
        .build_file = h.build_file,
        .nodes = h.nodes.items,
        .loaded_files = h.loaded.items,
        .loads = loads.items,
        .package_files = h.package_files.items,
        .super = h.super,
        .oncall = h.oncall,
        .validity = h.recording.records.items,
        .session = h.session,
    };
}

const LoadContext = struct {
    pub fn hash(_: LoadContext, l: Load) u64 {
        var h = std.hash.Wyhash.init(0);
        h.update(l.loader);
        h.update("\x00");
        h.update(l.loaded);
        return h.final();
    }

    pub fn eql(_: LoadContext, x: Load, y: Load) bool {
        return std.mem.eql(u8, x.loader, y.loader) and std.mem.eql(u8, x.loaded, y.loaded);
    }
};

/// Appends `l` to `loads` unless `seen` has the pair.
fn addLoad(a: Allocator, loads: *std.ArrayList(Load), seen: *std.HashMapUnmanaged(Load, void, LoadContext, std.hash_map.default_max_load_percentage), l: Load) Allocator.Error!void {
    if ((try seen.getOrPut(a, l)).found_existing) return;
    try loads.append(a, l);
}

pub fn refuse(a: Allocator, failure: *Failure, message: []const u8) EvalError {
    failure.* = .{ .message = message, .rendered = try std.fmt.allocPrint(a, "error: {s}\n", .{message}) };
    return error.PackageFailed;
}

fn noProvider(_: Value) ?attrs.types.ProviderId {
    return null;
}

/// `dir/name`, or the one that is not empty.
pub fn join(a: Allocator, dir: []const u8, name: []const u8) Allocator.Error![]const u8 {
    if (dir.len == 0) return name;
    if (name.len == 0) return dir;
    return std.mem.concat(a, u8, &.{ dir, "/", name });
}

/// The evaluation of one package: what its rules, natives and loader read and write. The receiver of `rule` and of each native.
pub const Host = struct {
    /// The package's arena: its nodes and their values, the records of its tree.
    a: Allocator,
    resolver: *const labels.Resolver,
    rules: *const rules_toml.Rules,
    session: *Session,
    recording: *tree.Recording,
    loader: tree.Loader,
    package: labels.CellPath,
    /// The package's directory, relative to the root of the repository.
    repo_dir: []const u8,
    /// `cell//path/RULES`.
    build_file: []const u8,
    attrs_package: attrs.Package,
    env: attrs.Env,
    natives: Natives,
    machine: @import("load_natives.zig").Machine,
    buck2_config: ?[]const buck2_config.Setting, // `Options.buck2_config`
    /// What every file sees (`predeclared`), made once by `begin`.
    base: eval.resolve.Predeclared = .{ .names = &.{}, .values = &.{} },
    nodes: std.ArrayList(Node) = .empty,
    /// Every rule `rule()` made in this evaluation.
    made: std.ArrayList(*Rule) = .empty,
    /// Every transition `transition()` made in this evaluation.
    transitions: std.ArrayList(*const attrs.transition.Transition) = .empty,
    loaded: std.ArrayList([]const u8) = .empty,
    /// The module of RULES.toml's `globals` file, once evaluated.
    globals: ?*eval.module.Module = null,
    /// Once that module is evaluated: what a `.bzl` file outside its directory sees, every file's globals with the module's exported
    /// symbols over them (Buck2's prelude import, `InterpreterForDir::create_env`, which a load file not under the directory of the
    /// prelude import gets: `native` among them); and that directory.
    loaded_bzl: ?struct { predeclared: eval.resolve.Predeclared, cell: []const u8, dir: []const u8 } = null,
    /// The file the session runs at the top of its stack: the build file, a package file, or neither (RULES.toml's `globals` file).
    file: enum { none, package, build } = .none,
    /// The package file being evaluated, while one is.
    package_file: ?*package_file.File = null,
    /// The super package: what the package files gave, then what the build file's `package()` gave.
    super: package_file.Super = .{},
    /// What the build file's `package()` gave, once it called it.
    build_fields: ?package_file.Fields = null,
    package_files: std.ArrayList([]const u8) = .empty,
    /// What the build file's `oncall()` gave, once it called it.
    oncall: ?[]const u8 = null,
    /// Whether the build file called `read_oncall()`, after which `oncall()` is refused.
    oncall_read: bool = false,
    /// Whether the build file made a target or asked whether one exists, after which `oncall()` is refused (Buck2's `RecordingTargets` state).
    targets_started: bool = false,
    /// The refusal of the last load the tree could not answer, said after the interpreter's error.
    load_failure: ?[]const u8 = null,
    /// Each config key `read_config` read, in the order of the reads (a key read twice is here twice): those of the package's evaluation,
    /// then those of its rules' implementations that ran after it in its session (engine/analyze reads those of one analysis).
    config_reads: std.ArrayList([]const u8) = .empty,
    /// How many of `config_reads` the package's evaluation made: set when it is done.
    package_config_reads: usize = 0,

    /// The type of the receiver of `rule` and of the natives (their `repr` names it: `<built-in method glob of package value>`).
    pub const receiver_kind: eval.value.HostKind = .{ .name = "package", .repr = writeHost };

    fn writeHost(_: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
        return w.writeAll("package");
    }

    pub fn of(self: ?Value) *Host {
        return @ptrCast(@alignCast(@constCast(self.?.host.ptr)));
    }

    fn receiver(h: *Host) Value {
        return .{ .host = .{ .kind = &receiver_kind, .ptr = h } };
    }

    /// Whether `cell` is an external cell of RULES.toml (`[external_cells]`).
    pub fn isExternal(h: *const Host, cell: []const u8) bool {
        for (h.resolver.cells) |c| if (c.external and std.mem.eql(u8, c.name, cell)) return true;
        return false;
    }

    /// Buck2's context of the code running: the build file's or a package file's while that file runs and no `.bzl` file is being
    /// loaded (a function of a `.bzl` file that file calls runs in its context), else `Bzl`.
    pub fn context(h: *const Host, ev: *const Eval) Context {
        if (ev.session.stack.items.len != 1) return .bzl;
        return switch (h.file) {
            .none => .bzl,
            .package => .package,
            .build => .build,
        };
    }

    /// Fills `failure` from the error `e` of the evaluation.
    pub fn failed(h: *Host, failure: *Failure, e: Error) EvalError {
        var out: Writer.Allocating = .init(h.a);
        h.session.render(&out.writer, e) catch return error.OutOfMemory;
        // The reason of a load the tree could not answer, under the interpreter's error (a failed load stops the evaluation, so it is
        // that error), and not under a failure of memory.
        if (e == error.Starlark) if (h.load_failure) |why| out.writer.print("caused by: {s}\n", .{why}) catch return error.OutOfMemory;
        const message = if (e == error.Starlark) try h.a.dupe(u8, h.session.failure().message) else out.written();
        failure.* = .{ .message = message, .rendered = out.written() };
        return error.PackageFailed;
    }

    /// The loader of the session: the file at `path` (a cell as written and a path in it), read through engine/tree's `Loader`, at its
    /// place in its cell.
    pub fn read(ctx: *anyopaque, arena: Allocator, path: eval.loader.Path) Allocator.Error!?eval.loader.File {
        const h: *Host = @ptrCast(@alignCast(ctx));
        const slash = std.mem.lastIndexOfScalar(u8, path.path, '/');
        const dir = if (slash) |i| path.path[0..i] else "";
        const name = if (slash) |i| path.path[i + 1 ..] else path.path;
        const spec_text = try std.fmt.allocPrint(arena, "@{s}//{s}:{s}", .{ path.cell, dir, name });
        var lf: tree.loader.LoadFailure = .{};
        const got = h.loader.load(h.a, spec_text, .disallow, .{ .cell = path.cell }, &lf) catch |e| switch (e) {
            error.OutOfMemory => return error.OutOfMemory,
            error.LoadFailed => {
                h.load_failure = lf.message;
                return null;
            },
        };
        const file = try got.file.text(h.a);
        for (h.loaded.items) |f| {
            if (std.mem.eql(u8, f, file)) break;
        } else try h.loaded.append(h.a, file);
        const outside = if (h.loaded_bzl) |l| !std.mem.eql(u8, got.file.cell, l.cell) or !under(got.file.path, l.dir) else false;
        return .{ .text = got.bytes, .at = .{ .cell = got.file.cell, .path = got.file.path }, .predeclared = if (outside) h.loaded_bzl.?.predeclared else null };
    }

    /// What every file sees besides the universe (the module comment): `anon_rule`, `attrs`, `call_stack`, `host_info`, `native`, `rule`, `transition` and the natives, sorted.
    fn predeclared(h: *Host) Allocator.Error!eval.resolve.Predeclared {
        const a = h.a;
        const self = h.receiver();
        const natives = try a.alloc(Value, native_builtins.len);
        for (natives, &native_builtins) |*v, *b| v.* = try bound(a, self, b);
        var members: std.ArrayList(eval.value.Named) = .empty;
        try members.append(a, .{ .name = "fail", .value = universeValue("fail") });
        for (native_builtins, natives) |b, v| try members.append(a, .{ .name = b.name, .value = v });
        // `native`: the natives and `fail`, sorted by name.
        const ns_set = try layer(a, .{ .names = &.{}, .values = &.{} }, members.items);
        const ns = try a.create(eval.value.Struct);
        ns.* = .{ .names = ns_set.names, .values = ns_set.values, .kind = .namespace };
        const attrs_ns = try attrs.namespace.predeclared(a, &h.env);
        const anon_rule_v = try bound(a, self, &b_anon_rule);
        const exec_group_v: Value = .{ .builtin = &b_exec_group };
        const rule_v = try bound(a, self, &b_rule);
        const transition_v = try bound(a, self, &b_transition);
        const host_info_v = try bound(a, self, &@import("load_natives.zig").b_host_info);
        const call_stack_v = try bound(a, self, &@import("call_stack.zig").b_call_stack);
        const internal_names = try a.dupe([]const u8, &.{"sub_packages"});
        const internal_values = try a.dupe(Value, &.{try bound(a, self, &b_sub_packages)});
        const internal = try a.create(eval.value.Struct);
        internal.* = .{ .names = internal_names, .values = internal_values, .kind = .namespace };
        const fixed = [_]eval.value.Named{
            .{ .name = "DefaultExecGroup", .value = attrs.exec_group.default },
            .{ .name = "__internal__", .value = .{ .structure = internal } },
            .{ .name = "anon_rule", .value = anon_rule_v },
            .{ .name = "attrs", .value = attrs_ns.values[0] },
            .{ .name = "call_stack", .value = call_stack_v },
            .{ .name = "exec_group", .value = exec_group_v },
            .{ .name = "host_info", .value = host_info_v },
            .{ .name = "native", .value = .{ .structure = ns } },
            .{ .name = "plugins", .value = plugins.namespace },
            .{ .name = "rule", .value = rule_v },
            .{ .name = "transition", .value = transition_v },
        };
        var named: std.ArrayList(eval.value.Named) = try .initCapacity(a, fixed.len + members.items.len - 1);
        named.appendSliceAssumeCapacity(&fixed);
        named.appendSliceAssumeCapacity(members.items[1..]);
        // The stubs first, so that a module that implements one replaces it.
        return globalsOf(a, eval.builtins.universe, &.{ &@import("stubs.zig").globals, named.items, &@import("load_natives.zig").globals, h.natives.globals });
    }
};

/// The globals of every file, sorted by name: `base` (the language's universe) with each of `overs` laid over it in turn, a name of a later
/// one replacing the same name of an earlier one, and `__buck2_builtins__`, Buck2's namespace of its natives (globals.rs, `base_globals`):
/// every one of them but starlark-rust's standard globals, which Buck2 does not repeat there, and the two the engine adds that Buck2
/// registers elsewhere (`native`, which only the prelude gives a file, and `__internal__`, a namespace of its own: `inBuiltins`). So a
/// prelude's `native` made from `__buck2_builtins__` (as Buck2's native.bzl does) has no member `native` to replace itself as the build
/// file's global. Every package evaluation makes them, so each array is allocated once, at its size.
fn globalsOf(a: Allocator, base: eval.resolve.Predeclared, overs: []const []const eval.value.Named) Allocator.Error!eval.resolve.Predeclared {
    var total: usize = base.names.len + 1;
    for (overs) |o| total += o.len;
    const all = try a.alloc(eval.value.Named, total);
    var n: usize = 0;
    for (base.names, base.values) |name, v| {
        if (namedIn(overs, name)) continue;
        all[n] = .{ .name = name, .value = v };
        n += 1;
    }
    for (overs, 1..) |o, later| {
        for (o) |x| {
            if (namedIn(overs[later..], x.name)) continue;
            all[n] = x;
            n += 1;
        }
    }
    std.mem.sort(eval.value.Named, all[0..n], {}, byName);
    var kept: usize = 0;
    for (all[0..n]) |x| kept += @intFromBool(inBuiltins(x.name));
    const ns_names = try a.alloc([]const u8, kept);
    const ns_values = try a.alloc(Value, kept);
    var j: usize = 0;
    for (all[0..n]) |x| {
        if (!inBuiltins(x.name)) continue;
        ns_names[j] = x.name;
        ns_values[j] = x.value;
        j += 1;
    }
    const ns = try a.create(eval.value.Struct);
    ns.* = .{ .names = ns_names, .values = ns_values, .kind = .namespace };
    // `__buck2_builtins__` into its place, the sorted ones after it moved up one.
    const builtins: eval.value.Named = .{ .name = "__buck2_builtins__", .value = .{ .structure = ns } };
    var at = n;
    while (at > 0 and byName({}, builtins, all[at - 1])) : (at -= 1) all[at] = all[at - 1];
    all[at] = builtins;
    n += 1;
    const names = try a.alloc([]const u8, n);
    const values = try a.alloc(Value, n);
    for (all[0..n], names, values) |x, *name, *v| {
        name.* = x.name;
        v.* = x.value;
    }
    return .{ .names = names, .values = values };
}

/// Whether one of `overs` has a global named `name`.
fn namedIn(overs: []const []const eval.value.Named, name: []const u8) bool {
    for (overs) |o| for (o) |x| if (std.mem.eql(u8, x.name, name)) return true;
    return false;
}

/// starlark-rust's standard globals (`GlobalsBuilder::standard`): the language's, not Buck2's library extensions or natives.
const standard_names = [_][]const u8{ "False", "None", "True", "abs", "all", "any", "bool", "chr", "dict", "dir", "enumerate", "fail", "float", "getattr", "hasattr", "hash", "int", "isinstance", "len", "list", "max", "min", "ord", "range", "repr", "reversed", "sorted", "str", "tuple", "type", "zip" };

fn isStandard(name: []const u8) bool {
    for (standard_names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// Whether the global `name` is a member of `__buck2_builtins__`: not a standard one, and not one of the engine's that Buck2's
/// `base_globals` puts outside that namespace.
fn inBuiltins(name: []const u8) bool {
    return !isStandard(name) and !std.mem.eql(u8, name, "native") and !std.mem.eql(u8, name, "__internal__");
}

/// The kind of file whose evaluation the code running is part of, as Buck2's messages name it (`StarlarkFileType`).
pub const Context = enum {
    bzl,
    package,
    build,

    pub fn text(c: Context) []const u8 {
        return switch (c) {
            .bzl => "Bzl",
            .package => "Package",
            .build => "Build",
        };
    }
};

/// `base` with each of `over` added, a name of `base` with the same text replaced; sorted by name.
fn layer(a: Allocator, base: eval.resolve.Predeclared, over: []const eval.value.Named) Allocator.Error!eval.resolve.Predeclared {
    var all: std.ArrayList(eval.value.Named) = .empty;
    outer: for (base.names, base.values) |n, v| {
        for (over) |o| if (std.mem.eql(u8, o.name, n)) continue :outer;
        try all.append(a, .{ .name = n, .value = v });
    }
    try all.appendSlice(a, over);
    std.mem.sort(eval.value.Named, all.items, {}, byName);
    const names = try a.alloc([]const u8, all.items.len);
    const values = try a.alloc(Value, all.items.len);
    for (all.items, names, values) |x, *n, *v| {
        n.* = x.name;
        v.* = x.value;
    }
    return .{ .names = names, .values = values };
}

fn byName(_: void, x: eval.value.Named, y: eval.value.Named) bool {
    return std.mem.lessThan(u8, x.name, y.name);
}

/// `base` with the symbols the module `m` exports over it.
fn overlay(a: Allocator, base: eval.resolve.Predeclared, m: *const eval.module.Module) Allocator.Error!eval.resolve.Predeclared {
    var over: std.ArrayList(eval.value.Named) = .empty;
    for (m.resolution.globals) |n| switch (m.symbol(n)) {
        .exported => |v| try over.append(a, .{ .name = n, .value = v }),
        else => {},
    };
    return layer(a, base, over.items);
}

/// Whether `path` is in the directory `dir` of its cell, or below it (`""` is the cell's root).
fn under(path: []const u8, dir: []const u8) bool {
    if (dir.len == 0) return true;
    return std.mem.startsWith(u8, path, dir) and path.len > dir.len and path[dir.len] == '/';
}

fn universeValue(name: []const u8) Value {
    return eval.builtins.universe.values[eval.builtins.universe.find(name).?];
}

fn bound(a: Allocator, self: Value, b: *const eval.value.Builtin) Allocator.Error!Value {
    const x = try a.create(eval.value.Bound);
    x.* = .{ .receiver = self, .method = b };
    return .{ .bound = x };
}

const b_anon_rule: eval.value.Builtin = .{ .name = "anon_rule", .call = spec.anonRuleFn };
const b_exec_group: eval.value.Builtin = .{ .name = "exec_group", .call = attrs.exec_group.execGroupFn };
const b_rule: eval.value.Builtin = .{ .name = "rule", .call = spec.ruleFn };
const b_transition: eval.value.Builtin = .{ .name = "transition", .call = @import("transition.zig").transitionFn };
const b_sub_packages: eval.value.Builtin = .{ .name = "sub_packages", .call = subPackagesFn };

/// The natives, sorted by name.
const native_builtins = [_]eval.value.Builtin{
    .{ .name = "get_base_path", .call = getBasePathFn },
    .{ .name = "get_cell_name", .call = getCellNameFn },
    .{ .name = "get_parent_modifiers", .call = package_file.getParentModifiersFn },
    .{ .name = "glob", .call = globFn },
    .{ .name = "implicit_package_symbol", .call = implicitPackageSymbolFn },
    .{ .name = "load_symbols", .call = loadSymbolsFn },
    .{ .name = "npm_lock", .call = @import("npm.zig").npmLockFn },
    .{ .name = "npm_platforms", .call = @import("npm.zig").npmPlatformsFn },
    .{ .name = "npm_script", .call = @import("npm.zig").npmScriptFn },
    .{ .name = "oncall", .call = oncallFn },
    .{ .name = "package", .call = package_file.packageFn },
    .{ .name = "package_name", .call = packageNameFn },
    .{ .name = "read_config", .call = readConfigFn },
    .{ .name = "read_oncall", .call = readOncallFn },
    .{ .name = "read_package_value", .call = package_file.readPackageValueFn },
    .{ .name = "read_parent_package_value", .call = package_file.readParentPackageValueFn },
    .{ .name = "read_root_config", .call = readRootConfigFn },
    .{ .name = "repository_name", .call = repositoryNameFn },
    .{ .name = "rule_exists", .call = ruleExistsFn },
    .{ .name = "set_cfg_constructor", .call = package_file.setCfgConstructorFn },
    .{ .name = "set_modifiers", .call = package_file.setModifiersFn },
    .{ .name = "write_package_value", .call = package_file.writePackageValueFn },
};

/// Fails unless the code running is in the build file's context.
pub fn requireBuild(ev: *Eval, h: *const Host, func: []const u8) Error!void {
    const c = h.context(ev);
    if (c != .build) return ev.fail("`{}()` can only be called from a build file context; current file context is {}", &.{ .{ .s = func }, .{ .s = c.text() } });
}

fn globFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "glob", args, &.{ .{ .name = "include", .required = true }, .{ .name = "exclude", .named_only = true } }, &out);
    const include = try strings(ev, "include", out[0].?);
    const exclude = if (out[1]) |x| try strings(ev, "exclude", x) else &.{};
    try requireBuild(ev, h, "glob");
    var tf: tree.Failure = .{};
    const pkg: tree.glob.Package = .{ .tree = h.recording.tree(), .dir = h.repo_dir, .build_files = &.{@tagName(h.rules.build_file_name)}, .cells = h.resolver };
    const files = tree.glob.glob(h.a, pkg, include, exclude, true, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return ev.fail("{}", &.{.{ .s = tf.message }}),
    };
    return list(ev, files);
}

/// The strings of a list or tuple argument (starlark-rust's `UnpackListOrTuple<String>`).
pub fn strings(ev: *Eval, param: []const u8, v: Value) Error![]const []const u8 {
    return stringsOf(ev, param, "list[str] | tuple[str, ...]", v);
}

/// `strings`, the parameter's type `want` in its refusal.
pub fn stringsOf(ev: *Eval, param: []const u8, want: []const u8, v: Value) Error![]const []const u8 {
    const items: []const Value = switch (v) {
        .list => |l| l.items.items,
        .tuple => |t| t,
        else => return spec.paramType(ev, param, want, v),
    };
    const out = try ev.arena.alloc([]const u8, items.len);
    for (out, items) |*o, x| o.* = if (x == .string) x.string else return spec.paramType(ev, param, want, v);
    return out;
}

/// A new list of the strings `xs`.
pub fn list(ev: *Eval, xs: []const []const u8) Error!Value {
    const l = try ev.arena.create(eval.value.List);
    l.* = .{};
    try l.items.ensureTotalCapacity(ev.arena, xs.len);
    for (xs) |x| l.items.appendAssumeCapacity(.{ .string = x });
    return .{ .list = l };
}

fn packageNameFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return basePath(ev, self, args, "package_name");
}

/// `get_base_path()`: Buck2's other name of `package_name()`.
fn getBasePathFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return basePath(ev, self, args, "get_base_path");
}

fn basePath(ev: *Eval, self: ?Value, args: Args, func: []const u8) Error!Value {
    const h = Host.of(self);
    try args.count(ev, func, 0, 0);
    return switch (h.context(ev)) {
        .build => .{ .string = h.package.path },
        .package => .{ .string = h.package_file.?.dir },
        .bzl => ev.fail("Base path is only defined for build file or PACKAGE file; current file context is Bzl", &.{}),
    };
}

/// `get_cell_name()`: the package's cell, without `repository_name()`'s `@`.
fn getCellNameFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    try args.count(ev, "get_cell_name", 0, 0);
    return .{ .string = h.package.cell };
}

fn repositoryNameFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    try args.count(ev, "repository_name", 0, 0);
    return .{ .string = try std.fmt.allocPrint(ev.arena, "@{s}", .{h.package.cell}) };
}

fn ruleExistsFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "rule_exists", args, &.{.{ .name = "name", .required = true }}, &out);
    const name = out[0].?;
    if (name != .string) return spec.paramType(ev, "name", "str", name);
    try requireBuild(ev, h, "rule_exists");
    h.targets_started = true;
    for (h.nodes.items) |n| if (std.mem.eql(u8, n.label.name, name.string)) return Value.@"true";
    return Value.@"false";
}

/// `oncall(name)` (app/buck2_interpreter_for_build/src/interpreter/natives.rs and `ModuleInternals::set_oncall`): the contact of the
/// package, a string given by position. Build file only; it is refused after a target was made or `rule_exists()` asked
/// (``Called `oncall` after one or more targets were declared, `oncall` must be first.``), after `read_oncall()` (``Called `oncall` after
/// calling `read_oncall`, `oncall` must be first.``), and when called twice (``Called `oncall` more than once in the file.``).
fn oncallFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "oncall", args, &.{.{ .name = "name", .required = true, .positional_only = true }}, &out);
    const name = out[0].?;
    if (name != .string) return spec.paramType(ev, "name", "str", name);
    try requireBuild(ev, h, "oncall");
    if (h.targets_started) return ev.fail("Called `oncall` after one or more targets were declared, `oncall` must be first.", &.{});
    if (h.oncall_read) return ev.fail("Called `oncall` after calling `read_oncall`, `oncall` must be first.", &.{});
    if (h.oncall != null) return ev.fail("Called `oncall` more than once in the file.", &.{});
    h.oncall = try h.a.dupe(u8, name.string);
    return .none;
}

/// `read_oncall()`: the contact `oncall()` gave, or None; after it `oncall()` is refused. Build file only.
fn readOncallFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    try args.count(ev, "read_oncall", 0, 0);
    try requireBuild(ev, h, "read_oncall");
    h.oncall_read = true;
    const name = h.oncall orelse return .none;
    return .{ .string = name };
}

/// `__internal__.sub_packages()` (app/buck2_interpreter_for_build/src/interpreter/functions/internals.rs): the subpackages of the package,
/// as paths relative to it, sorted byte for byte, a list of strings: each directory below the package that holds a build file and has
/// none above it below the package (engine/tree's `glob.subPackages`, over the package's recorded tree). Build file only.
fn subPackagesFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    try args.count(ev, "sub_packages", 0, 0);
    try requireBuild(ev, h, "sub_packages");
    var tf: tree.Failure = .{};
    const pkg: tree.glob.Package = .{ .tree = h.recording.tree(), .dir = h.repo_dir, .build_files = &.{@tagName(h.rules.build_file_name)}, .cells = h.resolver };
    const found = tree.glob.subPackages(h.a, pkg, &tf) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => return ev.fail("{}", &.{.{ .s = tf.message }}),
    };
    return list(ev, found);
}

fn readConfigFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return readConfigAs(ev, self, args, "read_config");
}

/// `read_root_config(section, key, default=None)`: Buck2 reads the root cell's configuration; RULES.toml has one, so it is
/// `read_config`.
fn readRootConfigFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return readConfigAs(ev, self, args, "read_root_config");
}

fn readConfigAs(ev: *Eval, self: ?Value, args: Args, func: []const u8) Error!Value {
    const h = Host.of(self);
    var out: [3]?Value = undefined;
    try eval.args.bind(ev, func, args, &.{ .{ .name = "section", .required = true }, .{ .name = "key", .required = true }, .{ .name = "default" } }, &out);
    if (out[0].? != .string) return spec.paramType(ev, "section", "str", out[0].?);
    const key = out[1].?;
    if (key != .string) return spec.paramType(ev, "key", "str", key);
    if (h.buck2_config) |settings| return buck2_config.read(settings, out[0].?.string, key.string, out[2]);
    var refusal: rules_toml.Refusal = .{};
    // A file of an external cell (Buck2's prelude) reading a key RULES.toml does not declare gets its default, as Buck2 gives the default
    // of a key the configuration does not set: the cell is not the repository's to change. No key is read, so none is kept.
    if (h.isExternal(ev.module.at.cell) and !h.rules.declares(key.string)) return out[2] orelse .none;
    const site: rules_toml.Site = .{ .file = ev.module.path, .line = lineOf(ev.module.src, ev.call_span.begin) };
    const v = h.rules.readConfig(ev.arena, key.string, site, &refusal) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRules => return ev.fail("{}", &.{.{ .s = refusal.message }}),
    };
    try h.config_reads.append(h.a, try h.a.dupe(u8, key.string));
    return switch (v) {
        .string => |s| .{ .string = s },
        .int => |i| Value.of(i),
        .bool => |b| .{ .bool = b },
        .list => |xs| list(ev, xs),
    };
}

/// The line, from 1, of the byte `at` of `src`.
fn lineOf(src: []const u8, at: usize) u32 {
    return @intCast(std.mem.count(u8, src[0..at], "\n") + 1);
}

fn loadSymbolsFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, "load_symbols", args, &.{.{ .name = "symbols", .required = true }}, &out);
    const d = out[0].?;
    const want = "dict[str, typing.Any]";
    if (d != .dict) return spec.paramType(ev, "symbols", want, d);
    for (d.dict.map.keys()) |k| if (k.value != .string) return spec.paramType(ev, "symbols", want, d);
    const m = running(ev);
    // Buck2 sets each as a module variable (`set_module_variable_at_some_point`), which names the value as an assignment does
    // (`export_as`): a rule `load_symbols` sets is named by its key.
    for (d.dict.map.keys(), d.dict.map.values()) |k, v| {
        eval.record.exportAs(v, k.value.string);
        try m.setSymbol(k.value.string, v);
    }
    return .none;
}

/// The module being evaluated (the last the session entered): Buck2 sets a symbol of the file being evaluated, wherever the function
/// that sets it was defined. The top of the session's stack is the key of a module it entered and has not frozen, so one matches.
pub fn running(ev: *Eval) *eval.module.Module {
    const key = ev.session.stack.items[ev.session.stack.items.len - 1];
    var found = ev.session.all.items[0];
    for (ev.session.all.items) |m| {
        if (!m.frozen and std.mem.eql(u8, m.path, key)) found = m;
    }
    return found;
}

fn implicitPackageSymbolFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const h = Host.of(self);
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "implicit_package_symbol", args, &.{ .{ .name = "name", .required = true }, .{ .name = "default" } }, &out);
    const name = out[0].?;
    if (name != .string) return spec.paramType(ev, "name", "str", name);
    try requireBuild(ev, h, "implicit_package_symbol");
    if (h.globals) |m| switch (m.symbol(name.string)) {
        .exported => |v| return v,
        else => {},
    };
    return out[1] orelse .none;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// A rule call.

/// Calls the rule `r` with `args`: one target node of the package (the module comment).
pub fn call(ev: *Eval, r: *const Rule, args: Args) Error!Value {
    if (!r.loaded()) return ev.fail("The output of rule() may only be called after the module is loaded", &.{});
    const name = r.name orelse return ev.fail("Rule defined in `{}` must be assigned to a variable, e.g. `my_rule = rule(...)`", &.{.{ .s = r.path }});
    const h = r.host;
    const c = h.context(ev);
    if (c != .build) return ev.fail("`{}()` can only be called from a build file context; current file context is {}", &.{ .{ .s = name }, .{ .s = c.text() } });
    const slots = try ev.arena.alloc(?Value, r.spec.len);
    @memset(slots, null);
    var extra: std.ArrayList([]const u8) = .empty;
    for (args.named) |n| {
        const i = r.index(n.name) orelse {
            try extra.append(ev.arena, n.name);
            continue;
        };
        if (slots[i] != null) return ev.fail("Argument `{}` occurs more than once", &.{.{ .s = n.name }});
        slots[i] = n.value;
    }
    for (r.spec, slots) |e, s| {
        if (s == null and e.attr.default == null) return ev.fail("Missing named-only parameter `{}` for call to `{}`", &.{ .{ .s = e.name }, .{ .s = name } });
    }
    if (args.positional.len != 0) return ev.fail("Found {} extra positional argument(s) for call to {}", &.{ .{ .u = args.positional.len }, .{ .s = name } });
    if (extra.items.len != 0) {
        const names = try std.mem.join(ev.arena, "` `", extra.items);
        return ev.fail("Found `{}` extra named parameter(s) for call to {}", &.{ .{ .s = names }, .{ .s = name } });
    }

    var where: attrs.Labels = .{ .resolver = h.resolver, .cell = h.package.cell, .package = &h.attrs_package };
    var ctx: attrs.coerce.Ctx = .{ .ev = ev, .arena = h.a, .labels = &where, .selector = h.natives.selector };
    const given = try h.a.alloc(?NodeValue, r.spec.len);
    // The `visibility` and `within_view` of the target, as `coerceOne` reads them.
    var specs: [2]vis.Spec = .{ h.super.visibility, h.super.within_view };
    for (r.spec, slots, given) |e, s, *g| {
        ctx.configurable = e.configurable;
        g.* = coerceOne(&ctx, h, e, s orelse .none, &specs) catch |err| return attrs.raise(&ctx, err);
    }
    const target = given[0].?.string;
    var lf: labels.Failure = .{};
    labels.label.checkTargetName(h.a, target, target, &lf) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidLabel => return ev.fail("{}", &.{.{ .s = lf.message }}),
    };
    const label: labels.Label = .{ .cell = h.package.cell, .package = h.package.path, .name = target };
    const node: Node = .{ .label = label, .text = try label.text(h.a), .rule = r, .given = given, .visibility = specs[0], .within_view = specs[1] };
    // In a rule that declares a named execution group, an `attrs.arg` with no `exec_group` may not hold a tool.
    for (r.ungrouped_args) |i| {
        const value = given[i] orelse continue;
        const tool = (try attrs.exec_group.firstUngroupedTool(ev.arena, r.spec[i].attr.ty, value)) orelse continue;
        return ev.fail("Target `{}`: attribute `{}` contains `$({})`, a tool, in an `attrs.arg()` without `exec_group`. The rule declares named execution groups, so an `attrs.arg()` that refers to tools must name its execution group; this is fixed in the rule, by giving that `attrs.arg()` an `exec_group`, not in the BUCK file", &.{ .{ .s = node.text }, .{ .s = r.spec[i].name }, .{ .s = tool } });
    }
    if (vis.outsideView(&node, node.within_view)) |o| {
        const message = vis.outsideText(ev.arena, &node, o, node.within_view) catch return ev.oom();
        return ev.fail("{}", &.{.{ .s = message }});
    }
    for (h.nodes.items) |n| {
        if (!std.mem.eql(u8, n.label.name, target)) continue;
        return ev.fail("Attempted to register target {} twice, re-run the command with `--stack` to obtain a call stack of the first registration", &.{.{ .s = node.text }});
    }
    try h.nodes.append(h.a, node);
    h.targets_started = true;
    return .none;
}

/// A target's value `v` for the attribute `e`: null where it takes the default (the module comment). The specification of its
/// `visibility` and `within_view` is set in `specs`, which holds the super package's.
fn coerceOne(ctx: *attrs.coerce.Ctx, h: *Host, e: spec.Entry, v: Value, specs: *[2]vis.Spec) attrs.coerce.Error!?NodeValue {
    switch (e.special) {
        .visibility, .within_view => {
            const use: vis.Use = if (e.special == .visibility) .visibility else .within_view;
            const s = &specs[@intFromEnum(use)];
            if (v != .none) s.* = try visibilityOf(ctx, h, v, use);
            return try s.value(ctx.arena);
        },
        .metadata => {
            if (v == .none) return null;
            const m = try attrs.coerce.coerceAttribute(ctx, e.attr, e.name, v);
            for (m.dict) |entry| {
                if (std.mem.count(u8, entry.key.string, ".") != 1) return ctx.fail("key must contain exactly one dot: `{}`", &.{.{ .s = entry.key.string }});
            }
            return m;
        },
        .name, .none => {
            // `None` takes the default; given for an attribute with none (`name = None`), it is refused as missing.
            if (v == .none and e.attr.default != null) return null;
            return try attrs.coerce.coerceAttribute(ctx, e.attr, e.name, v);
        },
    }
}

/// A value of `visibility` or `within_view` (Buck2's `parse_visibility_with_view`): a list of `"PUBLIC"` and target patterns read in the
/// package, each checked; with `"PUBLIC"` anywhere, it is `PUBLIC`, and an empty `within_view` is too (visibility.zig, `build`).
fn visibilityOf(ctx: *attrs.coerce.Ctx, h: *Host, v: Value, use: vis.Use) attrs.coerce.Error!vis.Spec {
    const items: []const Value = switch (v) {
        .list => |l| l.items.items,
        .tuple => |t| t,
        else => return attrs.coerce.expected(ctx, "list", v),
    };
    const ps = try ctx.arena.alloc(labels.Pattern, items.len);
    var n: usize = 0;
    var public = false;
    for (items) |x| {
        if (x != .string) return ctx.fail("Visibility must be a list of strings or target_name_glob values, got `{}`", &.{.{ .v = x }});
        if (std.mem.eql(u8, x.string, vis.public_text)) {
            public = true;
            continue;
        }
        var lf: labels.Failure = .{};
        ps[n] = h.resolver.pattern(ctx.arena, try ctx.arena.dupe(u8, x.string), .limited_relative, .{ .cell = h.package.cell, .package = h.package.path }, &lf) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidLabel => return ctx.fail("{}", &.{.{ .s = lf.message }}),
        };
        n += 1;
    }
    return vis.build(ps[0..n], public, use);
}
