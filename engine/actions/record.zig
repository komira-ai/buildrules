//! The action record (`TACT`, version 1, or 2 with an execution group): one action an analysis registered, as data and as canonical bytes. A record names what the
//! action reads (its inputs), what it writes (its outputs) and what it does (its payload, one shape for each kind of action), and holds
//! nothing of the evaluator: no Starlark value, no pointer into an analysis. Its bytes are what the action key hashes and what the store
//! keeps.
//!
//! The kinds, each with Buck2's category and identifier (app/buck2_action_impl/src/actions/impls at the commit analysis.zig names):
//!
//! | kind | category | identifier | inputs | outputs | payload |
//! |---|---|---|---|---|---|
//! | `write` | `write` | the output's declared path | none | the file | the bytes, whether the file is executable, whether its paths are absolute, the macro files it names (`allow_args`) |
//! | `write_json` | `write_json` | the output's declared path | none | the file | the bytes, `pretty`, `absolute` |
//! | `write_macros_to_file` | `write_macros_to_file` | the short path of the write's output | none | one file per macro | the bytes of each file |
//! | `copy` | `copy` | the output's declared path | the source | the copy | copy or symlink, and the executable bit's override |
//! | `symlinked_dir` | `symlinked_dir` | the output's declared path | each entry's artifact, once | the directory | copy or symlink, the override, and each entry: its path in the directory and its input |
//! | `download_file` | `download_file` | the output's declared path | none | the file | the URL, each pin given, the size when given, whether the file is executable |
//! | `cas_artifact` | `cas_artifact` | the output's declared path | none | the file | the blob's pin (its SHA-256), its size, whether the file is executable |
//! | `run` | as given | as given, or none | what its command, `exe` and `env` read, hidden ones too, each once | each output artifact of its command, `exe` and `env` | the command, its environment and every other argument of `run` (run.zig) |
//! | `npm_unpack` | `npm_unpack` | the output's declared path | the tarball | the directory | the name and version its package.json must give |
//! | `npm_tree` | `npm_tree` | the output's declared path | each unpacked package, once | the directory | each package of the tree: its path, its input (none for a bundled one) and its bins; each link to a workspace member: its path and the member's directory |
//! | `npm_scripts` | `npm_scripts` | the output's declared path | the tree, then node | the directory | the package's path in the tree, its name and its version |
//!
//! The three `npm_` kinds are the engine's own, not Buck2's: the node_modules tree of a package-lock.json and the install scripts of a
//! package of it (npm.zig; docs/design/npm-from-package-lock.md, sections 4 and 5).
//!
//! A write's bytes are rendered when the analysis is done (registry.zig), so a record holds them and reads no input: a path is all a
//! write needs of an artifact, and a path is known without the artifact being built (analysis/docs/output-paths.md).
//!
//! **Pins.** A download is pinned by one hash or more: the bytes fetched from its URL must have each. A `cas_artifact` is a blob of the
//! store, read by its SHA-256 and size, with no URL. A pin is written `<kind>:<hex>` (`Pin`): the kind `sha1`, `sha256`, `sha384` or
//! `sha512`, a colon, and the digest in lowercase hexadecimal, as long as the kind's digest. A download's pins are in the order of their
//! kinds' numbers (`HashKind`), one of each kind at most. `download_file` gives `sha1`, `sha256`, `sha512` and `sha384` (an npm
//! `integrity` is one of the last three; engine/fetch reads one into a pin with `sriPin`).
//!
//! The bytes:
//!
//!     "TACT"  version u8 (1, or 2)  kind u8  category str  identifier opt(str)  [exec_group str, version 2 alone]  input_count uvarint
//!     input*  output_count uvarint  output*  payload
//!     input:   base u8 (1 source, 2 output, 3 dynamic)
//!              source: cell str  path str                          (the path below the cell)
//!              output: owner str  action uvarint  path str         (the configured target that declared it, the index of the
//!                                                                  action that produces it in that target's analysis, its path
//!                                                                  below the project's root)
//!              dynamic: owner str  step uvarint  action opt(uvarint)  path str
//!                                                                  (an output a dynamic step of the target produces: the step's
//!                                                                  number, the index of the action among the step's actions once
//!                                                                  the step ran and none before, its path below the project's
//!                                                                  root)
//!              tree opt(str)                                       (the directory output it is, or is below: its path below the
//!                                                                  project's root)
//!     output:  path str  type u8 (0 file or directory, 1 file, 2 directory)  content_based bool
//!     payload: write:                 content str  is_executable bool  absolute bool  macro_files opt(count uvarint  str*)
//!              write_json:            content str  pretty bool  absolute bool
//!              write_macros_to_file:  count uvarint  str*         (as many as there are outputs, in their order)
//!              copy:                  mode u8 (1 copy, 2 symlink)  executable opt(bool)
//!              symlinked_dir:         mode u8  executable opt(bool)  count uvarint  entry*
//!              entry:                 path str  input uvarint     (an index into the inputs)
//!              download_file:         url str  count uvarint  pin*  size opt(uvarint)  is_executable bool
//!              cas_artifact:          pin  size uvarint  is_executable bool
//!              npm_unpack:            name str  version str
//!              npm_tree:              count uvarint  package*  [links count uvarint (1 at least) link*]
//!              package:               path str  input opt(uvarint)  bin map
//!                                     (in the order of the lockfile; an input an index into the inputs, none for a bundled package)
//!              link:                  path str  target str     (a link to a workspace member, in the order of the lockfile: its
//!                                                                  path and the member's directory, both below the tree's root, the
//!                                                                  directory `""` for the root)
//!              npm_scripts:           path str  name str  version str
//!              run:                   exe strs  arguments strs  env map  executor u8 (0 default, 1 local_only, 2 prefer_local,
//!                                     3 prefer_remote)  low_pass_filter bool  always_print_stderr bool  weight u8 (1 permits,
//!                                     2 percentage) uvarint  metadata opt(env_var str  path str)  no_outputs_cleanup bool
//!                                     incremental_remote_outputs bool  allow_cache_upload opt(bool)  allow_dep_file_cache_upload bool
//!                                     allow_offline_output_cache bool  force_full_hybrid_if_capable bool  unique_input_inodes bool
//!                                     error_handler opt(module str  name str)  remote_execution_dependencies count map*
//!                                     re_gang_workers count map*  remote_execution_dynamic_image opt(str)  timeout_seconds
//!                                     opt(uvarint)  meta_internal_extra_params opt(str)  outputs_for_error_handler count uvarint*
//!                                     expect_eligible_for_dedupe opt(bool)  [dep_files count uvarint (1 at least) dep_file*]
//!     dep_file: key str  output uvarint  inputs count uvarint*  (the run's `dep_files`, in the dict's order, each present only when
//!                                     there is one at least: its key, the index of the output it is (the dep file the tool writes),
//!                                     and the indexes of the inputs it may narrow, the inputs tagged with its tag, increasing)
//!     pin: str, the text `<kind>:<hex>`.
//!     map: count uvarint, then each entry's key str and value str.  strs: count uvarint, then each str.
//!     str: length uvarint, then the bytes.  opt(x): 0, or 1 then x.  bool: 0 or 1.
//!
//! Every varint is in its shortest form, every byte that holds a choice holds one of its values, every pin is in its form (above), and
//! the counts agree with the kind (one output for each kind but `write_macros_to_file`, which has as many as its contents, and `run`,
//! which has at least one; one input for `copy` and `npm_unpack`, two for `npm_scripts`; none for the writes and the reads of a download or a blob; an entry's
//! input among the inputs, and a package's too; one pin at least for a download, of kinds of increasing numbers; a SHA-256 for a blob),
//! and a run's values are the ones `run` accepts
//! (a weight of at least one permit, a percentage of at most 100, a timeout of at least one second, its environment sorted by name with
//! each name once, each output for the error handler an output of the action, given once; each dep file's key given once, its output
//! an output of the action and its inputs inputs of it, increasing), so one record has one encoding. A run with no dep file ends at
//! `expect_eligible_for_dedupe`, as the records written before dep files did, byte for byte (docs/dep-files.md); a tree with no link
//! ends at its last package, as the records written before links did. A record with no execution group is version 1, byte for byte as before groups; one with a group,
//! version 2, which holds its name (`Record.exec_group`) after the identifier. `decode`
//! refuses whatever is not that form; `encode` refuses a record that breaks those rules, so every record it writes is one `decode` reads
//! back equal.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const magic = "TACT";
pub const version: u8 = 1;
/// The version of a record with an execution group.
pub const version_grouped: u8 = 2;

/// The kind of an action, as its record's kind byte holds it.
pub const Kind = enum(u8) {
    write = 1,
    write_json = 2,
    write_macros_to_file = 3,
    copy = 4,
    symlinked_dir = 5,
    download_file = 6,
    cas_artifact = 7,
    run = 8,
    npm_unpack = 9,
    npm_tree = 10,
    npm_scripts = 11,
};

/// Whether an output is a file, a directory, or either (Buck2's `OutputType`).
pub const OutputType = enum(u8) {
    file_or_directory = 0,
    file = 1,
    directory = 2,
};

/// How a copy lays out its source (Buck2's `CopyMode`).
pub const Mode = enum(u8) {
    copy = 1,
    symlink = 2,
};

/// An artifact an action reads.
pub const Input = struct {
    base: Base,
    /// The directory output the artifact is, or is below: its path below the project's root, the edge to the tree the executor reads
    /// the artifact from (the directory's `Output.tree`, analysis/artifact.zig). Null for a source and for a file output.
    tree: ?[]const u8 = null,
};

pub const Base = union(enum) {
    /// A file or directory of a cell: the cell and the path below it.
    source: struct { cell: []const u8, path: []const u8 },
    /// An output of an action: the configured target that declared it (its text, `cell//pkg:name (cfg)`), the index of the action that
    /// produces it among that target's actions, and its path below the project's root (out_path.zig, `output`), projection included.
    output: struct { owner: []const u8, action: u32, path: []const u8 },
    /// An output a dynamic step of a target produces (engine/dynamic): the target, as `output` names it; the step's number; the index of
    /// the action that produces it among the step's actions, or null where it is read before the step ran (the target's own actions,
    /// and the steps after it, read it so); and its path below the project's root.
    dynamic: struct { owner: []const u8, step: u32, action: ?u32, path: []const u8 },
};

/// A file or directory an action writes.
pub const Output = struct {
    /// Below the project's root (out_path.zig, `output`).
    path: []const u8,
    type: OutputType,
    /// What `has_content_based_path` said when it was declared; its path does not depend on it.
    content_based: bool,
};

pub const Write = struct {
    content: []const u8,
    is_executable: bool = false,
    absolute: bool = false,
    /// With `allow_args = True`: the files the write's macros were written to (their paths below the project's root), in order.
    macro_files: ?[]const []const u8 = null,
};

pub const WriteJson = struct {
    content: []const u8,
    pretty: bool = false,
    absolute: bool = false,
};

pub const WriteMacros = struct {
    /// The bytes of each output, in their order.
    contents: []const []const u8,
};

pub const Copy = struct {
    mode: Mode,
    /// Sets (true) or clears (false) the copy's executable bit; null keeps the source's. `symlink_file` gives null.
    executable: ?bool = null,
};

pub const Entry = struct {
    /// Below the directory.
    path: []const u8,
    /// Its index among the record's inputs.
    input: u32,
};

pub const Dir = struct {
    mode: Mode,
    executable: ?bool = null,
    /// In the order the directory is laid out in: a later copy over an earlier one wins.
    entries: []const Entry,
};

/// The kind of a hash. Its number is its byte in an action key (engine/key/action_key.zig) and orders a download's pins; a number is never
/// changed, so `sha384`, added after the others, has the last one.
pub const HashKind = enum(u8) {
    sha1 = 1,
    sha256 = 2,
    sha512 = 3,
    sha384 = 4,

    /// The length of its digest, in bytes.
    pub fn size(k: HashKind) usize {
        return switch (k) {
            .sha1 => 20,
            .sha256 => 32,
            .sha384 => 48,
            .sha512 => 64,
        };
    }
};

/// A hash the bytes of a download or a blob must have (see the file comment).
pub const Pin = struct {
    kind: HashKind,
    /// The digest's bytes, `kind.size()` of them.
    digest: []const u8,

    /// Whether the digest is as long as its kind's.
    pub fn valid(p: Pin) bool {
        return p.digest.len == p.kind.size();
    }

    /// The pin's text, `<kind>:<hex>`, the hexadecimal in lowercase.
    pub fn format(p: Pin, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{s}:", .{@tagName(p.kind)});
        for (p.digest) |b| try w.print("{x:0>2}", .{b});
    }

    /// The pin the text `s` is, its digest made in `a`; null when `s` is not a pin's text: a kind, a colon, and as many lowercase
    /// hexadecimal digits as the kind's digest has.
    pub fn parse(a: Allocator, s: []const u8) Allocator.Error!?Pin {
        const colon = std.mem.indexOfScalar(u8, s, ':') orelse return null;
        const k = std.meta.stringToEnum(HashKind, s[0..colon]) orelse return null;
        const hex = s[colon + 1 ..];
        if (hex.len != 2 * k.size()) return null;
        const digest = try a.alloc(u8, k.size());
        for (digest, 0..) |*b, i| {
            const hi = lowerHex(hex[2 * i]) orelse return null;
            const lo = lowerHex(hex[2 * i + 1]) orelse return null;
            b.* = hi << 4 | lo;
        }
        return .{ .kind = k, .digest = digest };
    }
};

/// The value of the lowercase hexadecimal digit `c`, or null.
fn lowerHex(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        else => null,
    };
}

pub const Download = struct {
    url: []const u8,
    /// One of each kind given at most, in the order of their kinds' numbers; one at least. The fetched bytes must have each.
    pins: []const Pin,
    /// The length of the file in bytes, when it was given.
    size: ?u64 = null,
    is_executable: bool = false,
};

pub const CasArtifact = struct {
    /// A SHA-256.
    pin: Pin,
    /// The length of the blob in bytes.
    size: u64,
    is_executable: bool = false,
};

/// A key and its value: a variable of a run's environment, an entry of a dict of strings.
pub const Pair = struct { key: []const u8, value: []const u8 };

/// An npm package's tarball unpacked (npm.zig): what its package.json must name.
pub const NpmUnpack = struct {
    name: []const u8,
    version: []const u8,
};

/// A node_modules tree laid out from a lockfile's packages (npm.zig).
pub const NpmTree = struct {
    /// In the order of the lockfile, each path once: an earlier package's bin takes a name of one `.bin` directory first.
    packages: []const NpmPackage,
    /// The links to workspace members, in the order of the lockfile.
    links: []const NpmLink = &.{},
};

/// A link of an `NpmTree` to a workspace member.
pub const NpmLink = struct {
    /// Its path key in the lockfile, below the tree's root.
    path: []const u8,
    /// The member's directory, below the tree's root; `""` for the root itself.
    target: []const u8,
};

/// One package of an `NpmTree`.
pub const NpmPackage = struct {
    /// Its path key in the lockfile, below the tree's root.
    path: []const u8,
    /// The index of its unpacked directory among the record's inputs; null for a bundled package, whose files come from the tarball
    /// of the package it is below.
    input: ?u32,
    /// Its `bin`: each command's name and the file below the package it runs, in the lockfile's order.
    bin: []const Pair = &.{},
};

/// The install scripts of one package of a node_modules tree run (npm.zig): its first input is the tree, its second node's directory.
pub const NpmScripts = struct {
    /// The package's path key in the lockfile, below the tree's root.
    path: []const u8,
    /// Its name and version, which its refusals are named by.
    name: []const u8,
    version: []const u8,
};

/// Where a run asked to run (Buck2's `ExecutorPreference`): `local_only`, `prefer_local`, `prefer_remote`, or none of them.
pub const Executor = enum(u8) {
    default = 0,
    local_only = 1,
    prefer_local = 2,
    prefer_remote = 3,
};

/// How heavy a run is (Buck2's `WeightClass`): a number of permits (`weight`, at least 1), or a percentage of the host's (at most 100).
pub const Weight = union(enum) {
    permits: u32,
    percentage: u8,

    /// The cores a job running the action asks for on a host of `cores` cores (Buck2's `HostSharingBroker::requested_permits`, capped
    /// as its `into_count` caps): the permits, or the percentage of the host's cores rounded up; never more than the host has.
    pub fn cores(w: Weight, host: u32) u32 {
        const count: u64 = switch (w) {
            .permits => |n| n,
            .percentage => |p| (@as(u64, host) * p + 99) / 100,
        };
        return @intCast(@min(count, host));
    }
};

/// `metadata_env_var` and `metadata_path`, given together.
pub const Metadata = struct { env_var: []const u8, path: []const u8 };

/// The function `error_handler` names: the module that defines it at its top level (its path, `cell//path`) and its name there.
pub const Handler = struct { module: []const u8, name: []const u8 };

/// A `run`: its command, rendered once the analysis is done (run.zig), and every other argument it was given, as given (Buck2's
/// defaults where it was not). `run-arguments.md` says what each does.
pub const Run = struct {
    /// The arguments of `exe` (a `RunInfo`'s `args`, or a `WorkerRunInfo`'s `exe`), then `arguments`: together, the command.
    exe: []const []const u8 = &.{},
    arguments: []const []const u8,
    /// Sorted by name.
    env: []const Pair = &.{},
    executor: Executor = .default,
    low_pass_filter: bool = true,
    always_print_stderr: bool = false,
    weight: Weight = .{ .permits = 1 },
    metadata: ?Metadata = null,
    no_outputs_cleanup: bool = false,
    incremental_remote_outputs: bool = false,
    allow_cache_upload: ?bool = null,
    allow_dep_file_cache_upload: bool = false,
    allow_offline_output_cache: bool = false,
    force_full_hybrid_if_capable: bool = false,
    unique_input_inodes: bool = false,
    error_handler: ?Handler = null,
    /// Each a dict of strings, its entries in the dict's order.
    remote_execution_dependencies: []const []const Pair = &.{},
    re_gang_workers: []const []const Pair = &.{},
    /// The dict as JSON (json.zig, compact).
    remote_execution_dynamic_image: ?[]const u8 = null,
    timeout_seconds: ?u32 = null,
    /// The dict as JSON (json.zig, compact).
    meta_internal_extra_params: ?[]const u8 = null,
    /// Indexes into the record's outputs.
    outputs_for_error_handler: []const u32 = &.{},
    expect_eligible_for_dedupe: ?bool = null,
    /// `dep_files`, in the dict's order (docs/dep-files.md).
    dep_files: []const DepFile = &.{},
};

/// A dep file of a run: its key in `dep_files`, the index of the output it is among the record's outputs, and the indexes of the
/// inputs tagged with its tag, increasing: those the dep file the tool writes may leave out of the action's key (docs/dep-files.md).
pub const DepFile = struct {
    key: []const u8,
    output: u32,
    inputs: []const u32,
};

pub const Payload = union(Kind) {
    write: Write,
    write_json: WriteJson,
    write_macros_to_file: WriteMacros,
    copy: Copy,
    symlinked_dir: Dir,
    download_file: Download,
    cas_artifact: CasArtifact,
    run: Run,
    npm_unpack: NpmUnpack,
    npm_tree: NpmTree,
    npm_scripts: NpmScripts,
};

/// One action.
pub const Record = struct {
    category: []const u8,
    identifier: ?[]const u8,
    inputs: []const Input,
    outputs: []const Output,
    payload: Payload,
    /// The execution group of the action (`DefaultExecGroup` or a named group's name) when its rule declares a named group.
    exec_group: ?[]const u8 = null,

    pub fn kind(r: Record) Kind {
        return r.payload;
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Names.

/// The names of the actions of one analysis seen so far, in the order they were registered (Buck2's `ActionsRegistry::finalize`, at the
/// commit analysis.zig names, which checks each action as it registers it).
pub const Names = struct {
    seen: std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(void)) = .empty,

    /// Adds the name of `r`, or gives Buck2's refusal of it, made in `a`: an action with an identifier is refused when an earlier one of
    /// its category had that identifier (``Action category `<category>` contains duplicate identifier `<identifier>`;
    /// category-identifier pairs must be unique within a rule``); one without an identifier is refused when an earlier one had its
    /// category, with or without an identifier (``Analysis produced multiple actions with category `<category>` and at least one of
    /// them had no identifier. Add an identifier to these actions to disambiguate them``). An action with an identifier after one
    /// without, of one category, passes, as it does in Buck2.
    pub fn add(n: *Names, a: Allocator, r: Record) Allocator.Error!?[]const u8 {
        const ids = try n.seen.getOrPut(a, r.category);
        const id = r.identifier orelse {
            if (ids.found_existing) {
                return try std.fmt.allocPrint(a, "Analysis produced multiple actions with category `{s}` and at least one of them had no identifier. Add an identifier to these actions to disambiguate them", .{r.category});
            }
            ids.value_ptr.* = .empty;
            return null;
        };
        if (!ids.found_existing) ids.value_ptr.* = .empty;
        if ((try ids.value_ptr.getOrPut(a, id)).found_existing) {
            return try std.fmt.allocPrint(a, "Action category `{s}` contains duplicate identifier `{s}`; category-identifier pairs must be unique within a rule", .{ r.category, id });
        }
        return null;
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Writing.

/// Why a record cannot be written: its counts do not agree with its kind, or a run's values are not ones `run` accepts (see the file
/// comment).
pub const EncodeError = Allocator.Error || error{Inconsistent};

/// The canonical bytes of `r`, made in `a`.
pub fn encode(a: Allocator, r: Record) EncodeError![]u8 {
    if (!consistent(r)) return error.Inconsistent;
    // Measured, then written into a buffer of that length.
    var measure: Out = .{};
    emit(&measure, r);
    var w: Out = .{ .buf = try a.alloc(u8, measure.len) };
    emit(&w, r);
    return w.buf;
}

fn emit(w: *Out, r: Record) void {
    w.bytes(magic);
    w.byte(if (r.exec_group == null) version else version_grouped);
    w.byte(@intFromEnum(r.kind()));
    w.str(r.category);
    w.optStr(r.identifier);
    if (r.exec_group) |g| w.str(g);
    w.uvarint(r.inputs.len);
    for (r.inputs) |in| {
        switch (in.base) {
            .source => |s| {
                w.byte(1);
                w.str(s.cell);
                w.str(s.path);
            },
            .output => |o| {
                w.byte(2);
                w.str(o.owner);
                w.uvarint(o.action);
                w.str(o.path);
            },
            .dynamic => |o| {
                w.byte(3);
                w.str(o.owner);
                w.uvarint(o.step);
                w.boolean(o.action != null);
                if (o.action) |n| w.uvarint(n);
                w.str(o.path);
            },
        }
        w.optStr(in.tree);
    }
    w.uvarint(r.outputs.len);
    for (r.outputs) |o| {
        w.str(o.path);
        w.byte(@intFromEnum(o.type));
        w.boolean(o.content_based);
    }
    switch (r.payload) {
        .write => |x| {
            w.str(x.content);
            w.boolean(x.is_executable);
            w.boolean(x.absolute);
            w.boolean(x.macro_files != null);
            if (x.macro_files) |files| w.strs(files);
        },
        .write_json => |x| {
            w.str(x.content);
            w.boolean(x.pretty);
            w.boolean(x.absolute);
        },
        .write_macros_to_file => |x| w.strs(x.contents),
        .copy => |x| {
            w.byte(@intFromEnum(x.mode));
            w.optBool(x.executable);
        },
        .symlinked_dir => |x| {
            w.byte(@intFromEnum(x.mode));
            w.optBool(x.executable);
            w.uvarint(x.entries.len);
            for (x.entries) |e| {
                w.str(e.path);
                w.uvarint(e.input);
            }
        },
        .download_file => |x| {
            w.str(x.url);
            w.uvarint(x.pins.len);
            for (x.pins) |p| w.pin(p);
            w.boolean(x.size != null);
            if (x.size) |n| w.uvarint(n);
            w.boolean(x.is_executable);
        },
        .cas_artifact => |x| {
            w.pin(x.pin);
            w.uvarint(x.size);
            w.boolean(x.is_executable);
        },
        .run => |x| emitRun(w, x),
        .npm_unpack => |x| {
            w.str(x.name);
            w.str(x.version);
        },
        .npm_tree => |x| {
            w.uvarint(x.packages.len);
            for (x.packages) |p| {
                w.str(p.path);
                w.boolean(p.input != null);
                if (p.input) |i| w.uvarint(i);
                w.map(p.bin);
            }
            // A tree with no link ends at its last package (see the file comment).
            if (x.links.len != 0) {
                w.uvarint(x.links.len);
                for (x.links) |l| {
                    w.str(l.path);
                    w.str(l.target);
                }
            }
        },
        .npm_scripts => |x| {
            w.str(x.path);
            w.str(x.name);
            w.str(x.version);
        },
    }
}

fn emitRun(w: *Out, x: Run) void {
    w.strs(x.exe);
    w.strs(x.arguments);
    w.map(x.env);
    w.byte(@intFromEnum(x.executor));
    w.boolean(x.low_pass_filter);
    w.boolean(x.always_print_stderr);
    switch (x.weight) {
        .permits => |n| {
            w.byte(1);
            w.uvarint(n);
        },
        .percentage => |p| {
            w.byte(2);
            w.uvarint(p);
        },
    }
    w.boolean(x.metadata != null);
    if (x.metadata) |m| {
        w.str(m.env_var);
        w.str(m.path);
    }
    w.boolean(x.no_outputs_cleanup);
    w.boolean(x.incremental_remote_outputs);
    w.optBool(x.allow_cache_upload);
    w.boolean(x.allow_dep_file_cache_upload);
    w.boolean(x.allow_offline_output_cache);
    w.boolean(x.force_full_hybrid_if_capable);
    w.boolean(x.unique_input_inodes);
    w.boolean(x.error_handler != null);
    if (x.error_handler) |h| {
        w.str(h.module);
        w.str(h.name);
    }
    w.maps(x.remote_execution_dependencies);
    w.maps(x.re_gang_workers);
    w.optStr(x.remote_execution_dynamic_image);
    w.boolean(x.timeout_seconds != null);
    if (x.timeout_seconds) |n| w.uvarint(n);
    w.optStr(x.meta_internal_extra_params);
    w.uvarint(x.outputs_for_error_handler.len);
    for (x.outputs_for_error_handler) |i| w.uvarint(i);
    w.optBool(x.expect_eligible_for_dedupe);
    if (x.dep_files.len == 0) return;
    w.uvarint(x.dep_files.len);
    for (x.dep_files) |d| {
        w.str(d.key);
        w.uvarint(d.output);
        w.uvarint(d.inputs.len);
        for (d.inputs) |i| w.uvarint(i);
    }
}

/// Whether the counts and the pins of `r` agree with its kind, and a run's values are ones `run` accepts (see the file comment).
fn consistent(r: Record) bool {
    const outputs: usize = switch (r.payload) {
        .write_macros_to_file => |x| x.contents.len,
        .run => |x| return r.outputs.len != 0 and runConsistent(x, r.outputs.len, r.inputs.len),
        else => 1,
    };
    if (r.outputs.len != outputs) return false;
    return switch (r.payload) {
        .copy, .npm_unpack => r.inputs.len == 1,
        .npm_scripts => r.inputs.len == 2,
        .symlinked_dir => |x| for (x.entries) |e| {
            if (e.input >= r.inputs.len) break false;
        } else true,
        .npm_tree => |x| for (x.packages) |p| {
            if (p.input) |i| if (i >= r.inputs.len) break false;
        } else true,
        .download_file => |x| r.inputs.len == 0 and increasing(x.pins),
        .cas_artifact => |x| r.inputs.len == 0 and x.pin.kind == .sha256 and x.pin.valid(),
        // The writes; a run returned above.
        else => r.inputs.len == 0,
    };
}

/// Whether `pins` are one at least, each valid, of kinds of increasing numbers.
fn increasing(pins: []const Pin) bool {
    if (pins.len == 0) return false;
    for (pins, 0..) |p, i| {
        if (!p.valid()) return false;
        if (i != 0 and @intFromEnum(pins[i - 1].kind) >= @intFromEnum(p.kind)) return false;
    }
    return true;
}

/// Whether the values of the run `x`, of `outputs` outputs and `inputs` inputs, are ones `run` accepts (see the file comment).
fn runConsistent(x: Run, outputs: usize, inputs: usize) bool {
    const weight_ok = switch (x.weight) {
        .permits => |n| n != 0,
        .percentage => |p| p <= 100,
    };
    if (!weight_ok) return false;
    if (x.timeout_seconds) |n| if (n == 0) return false;
    for (x.env[@min(1, x.env.len)..], 0..) |e, i| {
        if (!std.mem.lessThan(u8, x.env[i].key, e.key)) return false;
    }
    for (x.outputs_for_error_handler, 0..) |o, i| {
        if (o >= outputs) return false;
        if (std.mem.indexOfScalar(u32, x.outputs_for_error_handler[0..i], o) != null) return false;
    }
    for (x.dep_files, 0..) |d, i| {
        if (d.output >= outputs) return false;
        for (x.dep_files[0..i]) |e| if (std.mem.eql(u8, e.key, d.key)) return false;
        for (d.inputs, 0..) |in, k| {
            if (in >= inputs) return false;
            if (k != 0 and d.inputs[k - 1] >= in) return false;
        }
    }
    return true;
}

/// Where `emit` writes: `buf`, or, while it is empty, nowhere (the length is measured).
const Out = struct {
    buf: []u8 = &.{},
    len: usize = 0,

    fn byte(w: *Out, b: u8) void {
        w.bytes(&.{b});
    }

    fn bytes(w: *Out, s: []const u8) void {
        if (w.buf.len != 0) @memcpy(w.buf[w.len..][0..s.len], s);
        w.len += s.len;
    }

    fn boolean(w: *Out, b: bool) void {
        w.byte(@intFromBool(b));
    }

    fn uvarint(w: *Out, n: u64) void {
        var x = n;
        while (x >= 0x80) : (x >>= 7) w.byte(@as(u8, @truncate(x)) | 0x80);
        w.byte(@truncate(x));
    }

    fn str(w: *Out, s: []const u8) void {
        w.uvarint(s.len);
        w.bytes(s);
    }

    fn strs(w: *Out, xs: []const []const u8) void {
        w.uvarint(xs.len);
        for (xs) |x| w.str(x);
    }

    fn optStr(w: *Out, s: ?[]const u8) void {
        w.boolean(s != null);
        if (s) |x| w.str(x);
    }

    fn optBool(w: *Out, b: ?bool) void {
        w.boolean(b != null);
        if (b) |x| w.boolean(x);
    }

    fn map(w: *Out, xs: []const Pair) void {
        w.uvarint(xs.len);
        for (xs) |x| {
            w.str(x.key);
            w.str(x.value);
        }
    }

    fn maps(w: *Out, xs: []const []const Pair) void {
        w.uvarint(xs.len);
        for (xs) |x| w.map(x);
    }

    /// The text of `p` as a str.
    fn pin(w: *Out, p: Pin) void {
        const name = @tagName(p.kind);
        w.uvarint(name.len + 1 + 2 * p.digest.len);
        w.bytes(name);
        w.byte(':');
        for (p.digest) |b| w.bytes(&std.fmt.bytesToHex([1]u8{b}, .lower));
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Reading.

/// Why bytes are not a record.
pub const DecodeError = Allocator.Error || error{
    /// The bytes do not begin with `TACT`.
    BadMagic,
    /// A version other than 1 and 2.
    UnsupportedVersion,
    /// The bytes end inside a field.
    Truncated,
    /// Bytes after the payload.
    TrailingBytes,
    /// A varint with a last byte of zero after the first: not in its shortest form.
    NonMinimalVarint,
    /// A varint that does not fit in 64 bits, or a count or an index that does not fit its field.
    VarintOverflow,
    /// A kind, an input's base, an output's type or a mode that is none of its values.
    UnknownValue,
    /// A bool or an option's byte other than 0 and 1.
    BadFlag,
    /// Counts or pins that do not agree with the kind, or a run's values that `run` does not accept.
    Inconsistent,
    /// A pin's text that is not in its form (`Pin.parse`).
    BadPin,
};

/// The record `bytes` hold, its strings borrowed from `bytes` and its lists made in `a`.
pub fn decode(a: Allocator, bytes: []const u8) DecodeError!Record {
    var r: In = .{ .bytes = bytes };
    if (!std.mem.eql(u8, try r.take(magic.len), magic)) return error.BadMagic;
    const v = try r.byte();
    if (v != version and v != version_grouped) return error.UnsupportedVersion;
    const k = try r.choice(Kind);
    const category = try r.str();
    const identifier = try r.optStr();
    const exec_group: ?[]const u8 = if (v == version_grouped) try r.str() else null;
    const inputs = try a.alloc(Input, try r.count());
    for (inputs) |*in| {
        const base: Base = switch (try r.byte()) {
            1 => .{ .source = .{ .cell = try r.str(), .path = try r.str() } },
            2 => .{ .output = .{ .owner = try r.str(), .action = try r.int(u32), .path = try r.str() } },
            3 => .{ .dynamic = .{ .owner = try r.str(), .step = try r.int(u32), .action = if (try r.boolean()) try r.int(u32) else null, .path = try r.str() } },
            else => return error.UnknownValue,
        };
        in.* = .{ .base = base, .tree = try r.optStr() };
    }
    const outputs = try a.alloc(Output, try r.count());
    for (outputs) |*o| o.* = .{ .path = try r.str(), .type = try r.choice(OutputType), .content_based = try r.boolean() };
    const payload: Payload = switch (k) {
        .write => .{ .write = .{
            .content = try r.str(),
            .is_executable = try r.boolean(),
            .absolute = try r.boolean(),
            .macro_files = if (try r.boolean()) try r.strs(a) else null,
        } },
        .write_json => .{ .write_json = .{ .content = try r.str(), .pretty = try r.boolean(), .absolute = try r.boolean() } },
        .write_macros_to_file => .{ .write_macros_to_file = .{ .contents = try r.strs(a) } },
        .copy => .{ .copy = .{ .mode = try r.choice(Mode), .executable = try r.optBool() } },
        .symlinked_dir => blk: {
            const mode = try r.choice(Mode);
            const executable = try r.optBool();
            const entries = try a.alloc(Entry, try r.count());
            for (entries) |*e| e.* = .{ .path = try r.str(), .input = try r.int(u32) };
            break :blk .{ .symlinked_dir = .{ .mode = mode, .executable = executable, .entries = entries } };
        },
        .download_file => blk: {
            const url = try r.str();
            const pins = try a.alloc(Pin, try r.count());
            for (pins) |*p| p.* = try r.pin(a);
            const size = if (try r.boolean()) try r.uvarint() else null;
            break :blk .{ .download_file = .{ .url = url, .pins = pins, .size = size, .is_executable = try r.boolean() } };
        },
        .cas_artifact => .{ .cas_artifact = .{ .pin = try r.pin(a), .size = try r.uvarint(), .is_executable = try r.boolean() } },
        .run => .{ .run = try readRun(a, &r) },
        .npm_unpack => .{ .npm_unpack = .{ .name = try r.str(), .version = try r.str() } },
        .npm_tree => blk: {
            const packages = try a.alloc(NpmPackage, try r.count());
            for (packages) |*p| p.* = .{ .path = try r.str(), .input = if (try r.boolean()) try r.int(u32) else null, .bin = try r.map(a) };
            // A tree with no link ends here (see the file comment).
            if (r.at == r.bytes.len) break :blk .{ .npm_tree = .{ .packages = packages } };
            const links = try a.alloc(NpmLink, try r.count());
            if (links.len == 0) return error.Inconsistent;
            for (links) |*l| l.* = .{ .path = try r.str(), .target = try r.str() };
            break :blk .{ .npm_tree = .{ .packages = packages, .links = links } };
        },
        .npm_scripts => .{ .npm_scripts = .{ .path = try r.str(), .name = try r.str(), .version = try r.str() } },
    };
    if (r.at != bytes.len) return error.TrailingBytes;
    const rec: Record = .{ .category = category, .identifier = identifier, .inputs = inputs, .outputs = outputs, .payload = payload, .exec_group = exec_group };
    if (!consistent(rec)) return error.Inconsistent;
    return rec;
}

fn readRun(a: Allocator, r: *In) DecodeError!Run {
    var x: Run = .{ .exe = try r.strs(a), .arguments = try r.strs(a), .env = try r.map(a) };
    x.executor = try r.choice(Executor);
    x.low_pass_filter = try r.boolean();
    x.always_print_stderr = try r.boolean();
    x.weight = switch (try r.byte()) {
        1 => .{ .permits = try r.int(u32) },
        2 => .{ .percentage = try r.int(u8) },
        else => return error.UnknownValue,
    };
    if (try r.boolean()) x.metadata = .{ .env_var = try r.str(), .path = try r.str() };
    x.no_outputs_cleanup = try r.boolean();
    x.incremental_remote_outputs = try r.boolean();
    x.allow_cache_upload = try r.optBool();
    x.allow_dep_file_cache_upload = try r.boolean();
    x.allow_offline_output_cache = try r.boolean();
    x.force_full_hybrid_if_capable = try r.boolean();
    x.unique_input_inodes = try r.boolean();
    if (try r.boolean()) x.error_handler = .{ .module = try r.str(), .name = try r.str() };
    x.remote_execution_dependencies = try r.maps(a);
    x.re_gang_workers = try r.maps(a);
    x.remote_execution_dynamic_image = try r.optStr();
    if (try r.boolean()) x.timeout_seconds = try r.int(u32);
    x.meta_internal_extra_params = try r.optStr();
    const indexes = try a.alloc(u32, try r.count());
    for (indexes) |*i| i.* = try r.int(u32);
    x.outputs_for_error_handler = indexes;
    x.expect_eligible_for_dedupe = try r.optBool();
    // A run with no dep file ends here (see the file comment).
    if (r.at == r.bytes.len) return x;
    const deps = try a.alloc(DepFile, try r.count());
    if (deps.len == 0) return error.Inconsistent;
    for (deps) |*d| {
        d.* = .{ .key = try r.str(), .output = try r.int(u32), .inputs = undefined };
        const ins = try a.alloc(u32, try r.count());
        for (ins) |*i| i.* = try r.int(u32);
        d.inputs = ins;
    }
    x.dep_files = deps;
    return x;
}

const In = struct {
    bytes: []const u8,
    at: usize = 0,

    fn take(r: *In, n: u64) DecodeError![]const u8 {
        if (n > r.bytes.len - r.at) return error.Truncated;
        const s = r.bytes[r.at..][0..@intCast(n)];
        r.at += @intCast(n);
        return s;
    }

    fn byte(r: *In) DecodeError!u8 {
        return (try r.take(1))[0];
    }

    fn boolean(r: *In) DecodeError!bool {
        return switch (try r.byte()) {
            0 => false,
            1 => true,
            else => error.BadFlag,
        };
    }

    fn choice(r: *In, comptime E: type) DecodeError!E {
        return std.enums.fromInt(E, try r.byte()) orelse error.UnknownValue;
    }

    fn uvarint(r: *In) DecodeError!u64 {
        var n: u64 = 0;
        var shift: u7 = 0;
        while (true) : (shift += 7) {
            const b = try r.byte();
            if (shift == 63 and b > 1) return error.VarintOverflow;
            n |= @as(u64, b & 0x7f) << @intCast(shift);
            if (b & 0x80 == 0) {
                if (b == 0 and shift != 0) return error.NonMinimalVarint;
                return n;
            }
        }
    }

    fn int(r: *In, comptime T: type) DecodeError!T {
        return std.math.cast(T, try r.uvarint()) orelse error.VarintOverflow;
    }

    /// A count of elements, each at least one byte long: more than the bytes left is truncated before anything is allocated for them.
    fn count(r: *In) DecodeError!usize {
        const n = try r.uvarint();
        if (n > r.bytes.len - r.at) return error.Truncated;
        return @intCast(n);
    }

    fn str(r: *In) DecodeError![]const u8 {
        return r.take(try r.uvarint());
    }

    fn strs(r: *In, a: Allocator) DecodeError![]const []const u8 {
        const xs = try a.alloc([]const u8, try r.count());
        for (xs) |*x| x.* = try r.str();
        return xs;
    }

    fn optStr(r: *In) DecodeError!?[]const u8 {
        return if (try r.boolean()) try r.str() else null;
    }

    fn optBool(r: *In) DecodeError!?bool {
        return if (try r.boolean()) try r.boolean() else null;
    }

    fn map(r: *In, a: Allocator) DecodeError![]const Pair {
        const xs = try a.alloc(Pair, try r.count());
        for (xs) |*x| x.* = .{ .key = try r.str(), .value = try r.str() };
        return xs;
    }

    fn maps(r: *In, a: Allocator) DecodeError![]const []const Pair {
        const xs = try a.alloc([]const Pair, try r.count());
        for (xs) |*x| x.* = try r.map(a);
        return xs;
    }

    /// A pin, its digest made in `a`.
    fn pin(r: *In, a: Allocator) DecodeError!Pin {
        return try Pin.parse(a, try r.str()) orelse error.BadPin;
    }
};
