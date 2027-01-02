//! buildrules.mojo.lock.bzl: the unit graph of one package, as mopm printed it, plus what `buildrules mojo check` needs to tell
//! whether it is still the graph of the files on disk (docs/contract.md, section 12). Pure Starlark data:
//!
//!     SCHEMA = 1
//!     MOPM = {"version": "0.0.48", "origin": "builtin"}      # and , "workspace_root": True for a mopm that was given --workspace-root (Starlark's True)
//!     MOJO = "1.0.0"
//!     CLOSURE_SHA256 = "<mopm's hash of the toolchain closure, a second copy of the graph's>"
//!     MANIFEST_SHA256 = {"mopm.toml": "<sha256>", ...}
//!     GRAPH_JSON = r'''<mopm plan --unit-graph --locked, path dependencies by identity only (rules/mojo/tools/graph_norm.zig)>'''
//!     GRAPH = json.decode(GRAPH_JSON)
//!     GRAPH_JSON_LINUX_AARCH64 = r'''<the same for plan --subdir linux-aarch64>'''     # and GRAPH_JSON_OSX_ARM64, only when mopm takes --subdir
//!     GRAPHS = {"linux-64": GRAPH, "linux-aarch64": json.decode(GRAPH_JSON_LINUX_AARCH64), ...}
//!     UNAVAILABLE = {"linux-aarch64": "<mopm's reason>"}     # only for a subdir the lock records and mopm cannot plan: no graph, and builds for it are refused
//!
//! The graph text is mopm's, line for line, but for the sources and keys of path dependencies (their own tables hold those), so reviewing
//! the diff of the table is reviewing mopm's output, and `check` reads the same bytes the rules do.

const std = @import("std");
const valid = @import("valid.zig");
const Diag = @import("diag.zig").Diag;

pub const Manifest = struct { path: []const u8, sha256: []const u8 };

pub const Lock = struct {
    schema: u32,
    mopm_version: []const u8,
    mopm_origin: []const u8,
    /// The graph was asked for with `--workspace-root` (its paths are relative to the cell root, not to the package). Written only when true, so a
    /// table made before the flag existed is unchanged.
    workspace_root: bool = false,
    mojo: []const u8,
    closure_sha256: []const u8,
    manifests: []const Manifest,
    /// The graph of `linux-64` (`GRAPH`, which a table made before graphs per subdir existed holds alone).
    graph_json: []const u8,
    /// The graphs of the other subdirs, in the order of `extra_subdirs`: `GRAPH_JSON_<SUBDIR>` blocks and the `GRAPHS` table that names them all. Empty
    /// when mopm was not asked for them, and then the table is byte for byte what it was.
    extra: []const SubGraph = &.{},
    /// A package whose mopm.toml lists several Mojo versions: every listed version in mopm.toml's order, the default (`mojo`) included, and the graphs of the
    /// others, version by version, linux-64 first: `MOJOS` and the `GRAPH_JSON_MOJO_*` blocks. Empty for a one-version package, and then the table is byte for
    /// byte what it was.
    mojos: []const MojoEntry = &.{},
    mojo_blocks: []const MojoBlock = &.{},
    /// The subdirs the lock records a toolchain for and mopm cannot plan, because a dependency is not in mopm.lock for them, each with mopm's reason, in the
    /// order of `extra_subdirs`: `UNAVAILABLE`. No graph of any Mojo version is kept for them. Empty when mopm planned every subdir, and then the table is byte
    /// for byte what it was.
    unavailable: []const Unavailable = &.{},
};

/// A subdir mopm cannot plan from the lock, and why, in mopm's words (one line: `<package> is not in mopm.lock for <subdir>`, or `<package> needs
/// <dependency>, which mopm.lock does not lock for <subdir>`).
pub const Unavailable = struct { subdir: []const u8, why: []const u8 };

const unavailable_open = "\nUNAVAILABLE = {\n";

/// One line of `MOJOS`: the version and its `CLOSURE_SHA256` (the text between the quotes; empty for the default's entry, which names `CLOSURE_SHA256` itself).
pub const MojoEntry = struct { mojo: []const u8, closure_sha256: []const u8 };

/// The graph of one subdir of a Mojo version other than the default: `GRAPH_JSON_MOJO_<V>[_<SUBDIR>]`.
pub const MojoBlock = struct { mojo: []const u8, subdir: []const u8, graph_json: []const u8 };

/// The subdir whose graph is `GRAPH` (mopm's default) and the others `sync` asks mopm for with `plan --subdir`, in the order they are written.
pub const base_subdir = "linux-64";
pub const extra_subdirs = [_][]const u8{ "linux-aarch64", "osx-arm64" };

pub const SubGraph = struct { subdir: []const u8, graph_json: []const u8 };

/// `linux-aarch64` -> `GRAPH_JSON_LINUX_AARCH64`: the name of the Starlark variable that holds the graph of a subdir.
pub fn graphVar(a: std.mem.Allocator, subdir: []const u8) ![]u8 {
    const prefix = "GRAPH_JSON_";
    const out = try a.alloc(u8, prefix.len + subdir.len);
    @memcpy(out[0..prefix.len], prefix);
    for (subdir, 0..) |c, i| out[prefix.len + i] = if (c == '-') '_' else std.ascii.toUpper(c);
    return out;
}

/// `1.2.0`, `linux-aarch64` -> `GRAPH_JSON_MOJO_1_2_0_LINUX_AARCH64`: the variable of a graph of a Mojo version other than the default; the linux-64 graph has no subdir part.
pub fn graphVarMojo(a: std.mem.Allocator, mojo: []const u8, subdir: []const u8) ![]u8 {
    var o = std.ArrayList(u8).empty;
    try o.appendSlice(a, mojo_var_prefix);
    for (mojo) |c| try o.append(a, if (c == '.') '_' else c);
    if (!std.mem.eql(u8, subdir, base_subdir)) {
        try o.append(a, '_');
        for (subdir) |c| try o.append(a, if (c == '-') '_' else std.ascii.toUpper(c));
    }
    return o.toOwnedSlice(a);
}

const mojo_var_prefix = "GRAPH_JSON_MOJO_";
const blocks_open = " = r'''";

/// What follows the origin on the MOPM line of a table whose graph was asked for with --workspace-root. Starlark's boolean is `True`.
const workspace_root_tail = ", \"workspace_root\": True}";

const graph_open = "GRAPH_JSON = r'''";
const graph_close = "'''\n";

pub const header = "# Generated by `buildrules mojo sync`. Do not edit.\n" ++
    "# The unit graph of this package for the Mojo version of mopm-toolchain.toml: mopm's own output (docs/contract.md, section 12).\n";

/// `<open><graph>` and the closing quotes, the graph ending in a newline.
fn appendGraph(a: std.mem.Allocator, o: *std.ArrayList(u8), open: []const u8, graph: []const u8) !void {
    try o.appendSlice(a, open);
    try o.appendSlice(a, graph);
    if (graph.len == 0 or graph[graph.len - 1] != '\n') try o.append(a, '\n');
    try o.appendSlice(a, graph_close);
}

pub fn render(a: std.mem.Allocator, l: Lock) ![]u8 {
    var o = std.ArrayList(u8).empty;
    try o.appendSlice(a, header);
    try o.print(a, "SCHEMA = {d}\n", .{l.schema});
    try o.print(a, "MOPM = {{\"version\": \"{s}\", \"origin\": \"{s}\"{s}\n", .{ l.mopm_version, l.mopm_origin, if (l.workspace_root) workspace_root_tail else "}" });
    try o.print(a, "MOJO = \"{s}\"\n", .{l.mojo});
    try o.print(a, "CLOSURE_SHA256 = \"{s}\"\n", .{l.closure_sha256});
    try o.appendSlice(a, "MANIFEST_SHA256 = {\n");
    for (l.manifests) |m| try o.print(a, "    \"{s}\": \"{s}\",\n", .{ m.path, m.sha256 });
    try o.appendSlice(a, "}\n");
    try appendGraph(a, &o, graph_open, l.graph_json);
    try o.appendSlice(a, "GRAPH = json.decode(GRAPH_JSON)\n");
    if (l.extra.len > 0) {
        for (l.extra) |x| {
            try appendGraph(a, &o, try std.fmt.allocPrint(a, "{s}{s}", .{ try graphVar(a, x.subdir), graph_open["GRAPH_JSON".len..] }), x.graph_json);
        }
        try o.appendSlice(a, "GRAPHS = {\n    \"" ++ base_subdir ++ "\": GRAPH,\n");
        for (l.extra) |x| try o.print(a, "    \"{s}\": json.decode({s}),\n", .{ x.subdir, try graphVar(a, x.subdir) });
        try o.appendSlice(a, "}\n");
    }
    if (l.unavailable.len > 0) {
        try o.appendSlice(a, unavailable_open[1..]);
        for (l.unavailable) |u| {
            try o.print(a, "    \"{s}\": \"", .{u.subdir});
            // A Starlark string: the backslash and the quote are escaped. The reason is one line of printable text (`mojo_plan.zig` makes it so).
            for (u.why) |c| {
                if (c == '\\' or c == '"') try o.append(a, '\\');
                try o.append(a, c);
            }
            try o.appendSlice(a, "\",\n");
        }
        try o.appendSlice(a, "}\n");
    }
    if (l.mojos.len > 0) {
        for (l.mojo_blocks) |b| try appendGraph(a, &o, try std.fmt.allocPrint(a, "{s}{s}", .{ try graphVarMojo(a, b.mojo, b.subdir), blocks_open }), b.graph_json);
        try o.appendSlice(a, "MOJOS = {\n");
        for (l.mojos) |e| {
            if (std.mem.eql(u8, e.mojo, l.mojo)) {
                try o.print(a, "    \"{s}\": {{\"CLOSURE_SHA256\": CLOSURE_SHA256, \"GRAPHS\": {s}}},\n", .{ e.mojo, if (l.extra.len > 0) "GRAPHS" else "{\"" ++ base_subdir ++ "\": GRAPH}" });
                continue;
            }
            try o.print(a, "    \"{s}\": {{\"CLOSURE_SHA256\": \"{s}\", \"GRAPHS\": {{", .{ e.mojo, e.closure_sha256 });
            var first = true;
            for (l.mojo_blocks) |b| {
                if (!std.mem.eql(u8, b.mojo, e.mojo)) continue;
                try o.print(a, "{s}\"{s}\": json.decode({s})", .{ if (first) "" else ", ", b.subdir, try graphVarMojo(a, b.mojo, b.subdir) });
                first = false;
            }
            try o.appendSlice(a, "}},\n");
        }
        try o.appendSlice(a, "}\n");
    }
    return o.toOwnedSlice(a);
}

/// What `render` writes: line formats are fixed, so a reader is a few prefix matches. Every problem goes into `diag`.
pub fn parse(a: std.mem.Allocator, name: []const u8, text: []const u8, diag: *Diag) error{Invalid}!Lock {
    const before = diag.count();
    var l = Lock{ .schema = 0, .mopm_version = "", .mopm_origin = "", .mojo = "", .closure_sha256 = "", .manifests = &.{}, .graph_json = "" };
    const gi = std.mem.indexOf(u8, text, graph_open) orelse {
        diag.add("{s}: no GRAPH_JSON = r'''...''' block", .{name});
        return error.Invalid;
    };
    const body = gi + graph_open.len;
    const ge = std.mem.indexOfPos(u8, text, body, graph_close) orelse {
        diag.add("{s}: the GRAPH_JSON block is not closed", .{name});
        return error.Invalid;
    };
    l.graph_json = text[body..ge];
    var extra = std.ArrayList(SubGraph).empty;
    for (extra_subdirs) |sd| {
        const open = std.fmt.allocPrint(a, "\n{s}{s}", .{ graphVar(a, sd) catch return error.Invalid, graph_open["GRAPH_JSON".len..] }) catch return error.Invalid;
        const at = std.mem.indexOfPos(u8, text, ge, open) orelse continue;
        const eb = at + open.len;
        const ee = std.mem.indexOfPos(u8, text, eb, graph_close) orelse {
            diag.add("{s}: the {s} block is not closed", .{ name, open[1 .. open.len - "= r'''".len - 1] });
            return error.Invalid;
        };
        extra.append(a, .{ .subdir = sd, .graph_json = text[eb..ee] }) catch return error.Invalid;
    }
    l.extra = extra.items;
    l.unavailable = try parseUnavailable(a, name, text[ge..], diag);
    // The blocks of the other Mojo versions, and the MOJOS table, which follow everything above.
    var blocks = std.ArrayList(MojoBlock).empty;
    var pos = ge;
    while (std.mem.indexOfPos(u8, text, pos, "\n" ++ mojo_var_prefix)) |at| {
        const ns = at + 1 + mojo_var_prefix.len;
        const eq = std.mem.indexOfPos(u8, text, ns, blocks_open) orelse {
            diag.add("{s}: cannot read the name of the GRAPH_JSON_MOJO_ block at byte {d}", .{ name, at + 1 });
            return error.Invalid;
        };
        const eb = eq + blocks_open.len;
        const ee = std.mem.indexOfPos(u8, text, eb, graph_close) orelse {
            diag.add("{s}: the {s}{s} block is not closed", .{ name, mojo_var_prefix, text[ns..eq] });
            return error.Invalid;
        };
        var version_part = text[ns..eq];
        var block_subdir: []const u8 = base_subdir;
        for (extra_subdirs) |sd| {
            const tail = (graphVar(a, sd) catch return error.Invalid)["GRAPH_JSON".len..];
            if (std.mem.endsWith(u8, version_part, tail)) {
                version_part = version_part[0 .. version_part.len - tail.len];
                block_subdir = sd;
            }
        }
        const version = a.dupe(u8, version_part) catch return error.Invalid;
        std.mem.replaceScalar(u8, version, '_', '.');
        blocks.append(a, .{ .mojo = version, .subdir = block_subdir, .graph_json = text[eb..ee] }) catch return error.Invalid;
        pos = ee;
    }
    l.mojo_blocks = blocks.items;
    var entries = std.ArrayList(MojoEntry).empty;
    const table = "\nMOJOS = {\n";
    if (std.mem.indexOfPos(u8, text, ge, table)) |ti| {
        var rows = std.mem.splitScalar(u8, text[ti + table.len ..], '\n');
        while (rows.next()) |row| {
            if (std.mem.eql(u8, row, "}")) break;
            // `    "1.2.0": {"CLOSURE_SHA256": "<sha>", "GRAPHS": ...},`; the default's entry names CLOSURE_SHA256 itself
            const sep = "\": {\"CLOSURE_SHA256\": ";
            const key_end = std.mem.indexOf(u8, row, sep) orelse {
                diag.add("{s}: cannot read the MOJOS line {s}", .{ name, row });
                continue;
            };
            if (key_end < 5 or !std.mem.startsWith(u8, row, "    \"")) {
                diag.add("{s}: cannot read the MOJOS line {s}", .{ name, row });
                continue;
            }
            const value = row[key_end + sep.len ..];
            var closure: []const u8 = "";
            if (std.mem.startsWith(u8, value, "\"")) closure = value[1 .. std.mem.indexOfScalarPos(u8, value, 1, '"') orelse value.len];
            entries.append(a, .{ .mojo = row[5..key_end], .closure_sha256 = closure }) catch return error.Invalid;
        }
    }
    l.mojos = entries.items;
    var ms = std.ArrayList(Manifest).empty;
    var in_manifests = false;
    var it = std.mem.splitScalar(u8, text[0..gi], '\n');
    while (it.next()) |line| {
        if (in_manifests) {
            if (std.mem.eql(u8, line, "}")) {
                in_manifests = false;
                continue;
            }
            // `    "path": "sha",`
            const t = std.mem.trim(u8, line, " ,");
            const sep = std.mem.indexOf(u8, t, "\": \"") orelse {
                diag.add("{s}: cannot read the MANIFEST_SHA256 line {s}", .{ name, line });
                continue;
            };
            if (t.len < 2 or t[0] != '"' or t[t.len - 1] != '"') {
                diag.add("{s}: cannot read the MANIFEST_SHA256 line {s}", .{ name, line });
                continue;
            }
            ms.append(a, .{ .path = t[1..sep], .sha256 = t[sep + 4 .. t.len - 1] }) catch return error.Invalid;
        } else if (std.mem.startsWith(u8, line, "SCHEMA = ")) {
            l.schema = std.fmt.parseInt(u32, line["SCHEMA = ".len..], 10) catch 0;
        } else if (std.mem.startsWith(u8, line, "MOPM = {\"version\": \"")) {
            const rest = line["MOPM = {\"version\": \"".len..];
            const q = std.mem.indexOfScalar(u8, rest, '"') orelse continue;
            l.mopm_version = rest[0..q];
            const mark = "\"origin\": \"";
            const oi = std.mem.indexOf(u8, rest, mark) orelse continue;
            const o2 = rest[oi + mark.len ..];
            const q2 = std.mem.indexOfScalar(u8, o2, '"') orelse continue;
            l.mopm_origin = o2[0..q2];
            // After the origin: `}`, or `, "workspace_root": True}`. The table is Starlark, whose boolean is `True`: Buck2 cannot load a table that
            // says `true`, so it is refused here instead of being read as "not rooted".
            const tail = o2[q2 + 1 ..];
            if (std.mem.eql(u8, tail, workspace_root_tail)) {
                l.workspace_root = true;
            } else if (std.mem.indexOf(u8, tail, "workspace_root") != null) {
                diag.add("{s}: the MOPM line is not `{{..., \"origin\": \"...\"{s}`: Starlark spells the boolean True, so a lowercase true is not a name Buck2 knows, and the table cannot be loaded. Run `buildrules mojo sync`", .{ name, workspace_root_tail });
            }
        } else if (std.mem.startsWith(u8, line, "MOJO = \"")) {
            l.mojo = std.mem.trimRight(u8, line["MOJO = \"".len..], "\"");
        } else if (std.mem.startsWith(u8, line, "CLOSURE_SHA256 = \"")) {
            l.closure_sha256 = std.mem.trimRight(u8, line["CLOSURE_SHA256 = \"".len..], "\"");
        } else if (std.mem.eql(u8, line, "MANIFEST_SHA256 = {")) {
            in_manifests = true;
        }
    }
    l.manifests = ms.toOwnedSlice(a) catch return error.Invalid;
    if (l.schema == 0) diag.add("{s}: no SCHEMA", .{name});
    if (l.mopm_version.len == 0) diag.add("{s}: no MOPM", .{name});
    if (l.mojo.len == 0) diag.add("{s}: no MOJO", .{name});
    if (!valid.isSha256(l.closure_sha256)) diag.add("{s}: CLOSURE_SHA256 is not a sha256", .{name});
    if (diag.count() != before) return error.Invalid;
    return l;
}

/// The rows of `UNAVAILABLE` in `rest` (the table after the GRAPH_JSON block), as `render` writes them: `    "<subdir>": "<reason>",`, the reason a Starlark
/// string whose backslashes and quotes are escaped. None when the table has no such block. A row that is not of that form is a problem in `diag`.
fn parseUnavailable(a: std.mem.Allocator, name: []const u8, rest: []const u8, diag: *Diag) error{Invalid}![]const Unavailable {
    var out = std.ArrayList(Unavailable).empty;
    const at = std.mem.indexOf(u8, rest, unavailable_open) orelse return out.items;
    var rows = std.mem.splitScalar(u8, rest[at + unavailable_open.len ..], '\n');
    while (rows.next()) |row| {
        if (std.mem.eql(u8, row, "}")) return out.items;
        // An empty line (the end of the file, or anything else) is where the table should have been closed.
        if (row.len == 0) break;
        const u = unavailableRow(a, row) catch |e| switch (e) {
            error.OutOfMemory => return error.Invalid,
            error.Unreadable => {
                diag.add("{s}: cannot read the UNAVAILABLE line {s}", .{ name, row });
                continue;
            },
        };
        out.append(a, u) catch return error.Invalid;
    }
    diag.add("{s}: the UNAVAILABLE table is not closed", .{name});
    return out.items;
}

fn unavailableRow(a: std.mem.Allocator, row: []const u8) error{ OutOfMemory, Unreadable }!Unavailable {
    const lead = "    \"";
    const sep = "\": \"";
    const tail = "\",";
    if (!std.mem.startsWith(u8, row, lead) or !std.mem.endsWith(u8, row, tail)) return error.Unreadable;
    const key_end = std.mem.indexOfPos(u8, row, lead.len, sep) orelse return error.Unreadable;
    if (key_end + sep.len > row.len - tail.len) return error.Unreadable;
    const body = row[key_end + sep.len .. row.len - tail.len];
    var why = std.ArrayList(u8).empty;
    var i: usize = 0;
    while (i < body.len) : (i += 1) {
        var c = body[i];
        if (c == '"') return error.Unreadable;
        if (c == '\\') {
            i += 1;
            if (i == body.len or (body[i] != '\\' and body[i] != '"')) return error.Unreadable;
            c = body[i];
        }
        try why.append(a, c);
    }
    return .{ .subdir = row[lead.len..key_end], .why = why.items };
}

pub fn manifestHash(l: Lock, path: []const u8) ?[]const u8 {
    for (l.manifests) |m| if (std.mem.eql(u8, m.path, path)) return m.sha256;
    return null;
}

// ---- the graph ---------------------------------------------------------------------------------------

pub const Src = struct { path: []const u8, sha256: []const u8 };

/// An entry of a unit's `natives` that a workspace member builds: the library, and the id of the native unit that builds it.
pub const Built = struct { soname: []const u8, unit: []const u8 };

pub const Unit = struct {
    id: []const u8,
    /// The package's name: `<namespace>/<name>` (a full name) in a graph of format 6, the bare name before it.
    package: []const u8,
    /// The package's import name (format 6: the graph's `import`, the part of `package` after its `/`; before it, `package` itself). It names the library's directory
    /// (`src/<import>`) and its `.mojoc`.
    import: []const u8 = "",
    kind: []const u8,
    root: []const u8,
    srcs: []const Src,
    built: []const Built = &.{},
    /// A `native` unit whose archive a rule of the build system supplies (format 4).
    provided: bool = false,
    /// The system libraries the unit's final link adds after every archive (format 5), as mopm lists them.
    link: []const []const u8 = &.{},
    /// A `lib` unit's `generated` (format 8): the ids of the `generate` units whose output it compiles, as mopm lists them. A `generate` unit is a library source a
    /// generator writes; its `srcs` are the generator's inputs, and its output is a directory the build makes, which is no file of the tree.
    generated: []const []const u8 = &.{},
};

pub const Graph = struct {
    package: []const u8,
    mojo: []const u8,
    closure_sha256: []const u8,
    /// The `toolchain` object, re-printed in one fixed layout: what two graphs of one Mojo version must agree on.
    toolchain: std.json.Value,
    units: []const Unit,
};

fn str(v: std.json.Value) ?[]const u8 {
    return switch (v) {
        .string => |s| s,
        else => null,
    };
}

fn field(o: std.json.ObjectMap, k: []const u8) ?std.json.Value {
    return o.get(k);
}

/// The newest unit graph format this reads: 4 adds `provided`, 5 adds `link`, 6 names every package by its full name, `<namespace>/<name>`, and gives each unit its
/// `import` (mopm's spec/unit-graph.md, "Names"), 7 adds where a program runs (`runs_on`, `host` in the profile of a `bin` or `test` unit, mopm's "Build setting"):
/// `mopm unit build` reads them from the unit's slice, so the table keeps the graph as mopm printed it and nothing here reads them. 8 adds a library source a generator
/// writes (mopm's "Generated sources"): a unit of kind `generate`, whose `srcs` are the generator's inputs, and `generated` on the library that compiles its output.
pub const newest_format: i64 = 8;

/// The first format with `generate` units and a library's `generated`.
pub const generated_format: i64 = 8;

/// The first format whose packages have full names and whose units have `import`.
pub const names_format: i64 = 6;

/// The import name of the package `full`: the part after its last `/` (`json` for `example/json`), or the whole of a name of a graph before format 6, which has none.
pub fn importName(full: []const u8) []const u8 {
    return if (std.mem.lastIndexOfScalar(u8, full, '/')) |i| full[i + 1 ..] else full;
}

/// `import` of a unit, held to what mopm prints: in a graph of format 6 every unit has it, and it is the part of `package` after the `/`; a graph before
/// format 6 has no such key (its package names are the import names). The answer is the import name either way; a problem is in `diag`.
fn readImport(diag: *Diag, name: []const u8, id: []const u8, package: []const u8, format: i64, v: ?std.json.Value) []const u8 {
    const want = importName(package);
    if (format < names_format) {
        if (v != null) diag.add("{s}: {s}: has `import` in a graph of format {d}; it is a format 6 key: run `buildrules mojo sync`", .{ name, id, format });
        return want;
    }
    const x = v orelse {
        diag.add("{s}: {s}: a unit of a graph of format 6 has no `import`", .{ name, id });
        return want;
    };
    const got = str(x) orelse {
        diag.add("{s}: {s}: `import` is not a string", .{ name, id });
        return want;
    };
    if (!std.mem.eql(u8, got, want) or std.mem.indexOfScalar(u8, package, '/') == null) {
        diag.add("{s}: {s}: `import` is {s} but the package is {s}: in a graph of format 6 a package is `<namespace>/<name>` and its import name is the name", .{ name, id, got, package });
    }
    return want;
}

/// The system libraries mopm lets a native name in `link` (`mopm.toml`, the metadata, the lock and the graph are all held to this list): they reach a linker command
/// line as `-l<name>`, so a name outside it is refused here as mopm refuses it.
pub const link_names = [_][]const u8{ "c++", "dl", "m", "pthread" };

/// `provided` of a unit: true only on a `native` unit of a format 4 graph or later. A reader that did not know it would make an empty archive of a unit with no sources,
/// so a graph that has it says 4. Anything mopm does not print is a problem in `diag`.
fn readProvided(diag: *Diag, name: []const u8, id: []const u8, is_native: bool, format: i64, v: ?std.json.Value) bool {
    const x = v orelse return false;
    if (x != .bool) {
        diag.add("{s}: {s}: `provided` is not true or false", .{ name, id });
        return false;
    }
    if (!x.bool) return false;
    if (!is_native) diag.add("{s}: {s}: `provided` is a key of a native unit", .{ name, id });
    if (format < 4) diag.add("{s}: {s}: has `provided` in a graph of format {d}; it is a format 4 key: run `buildrules mojo sync`", .{ name, id, format });
    return true;
}

/// `link` of a unit: the names of the system libraries its final link adds, in the order the graph gives (mopm's: c++, dl, m, pthread). Every name is one of `link_names`
/// and none is twice; the key is a format 5 key and a `native` unit has none (an archive is not linked). Anything else is a problem in `diag`.
fn readLink(a: std.mem.Allocator, diag: *Diag, name: []const u8, id: []const u8, is_native: bool, format: i64, v: ?std.json.Value) ![]const []const u8 {
    const x = v orelse return &.{};
    if (x != .array) {
        diag.add("{s}: {s}: `link` is not a list of names", .{ name, id });
        return &.{};
    }
    if (x.array.items.len == 0) return &.{};
    if (format < 5) diag.add("{s}: {s}: has `link` in a graph of format {d}; it is a format 5 key: run `buildrules mojo sync`", .{ name, id, format });
    if (is_native) diag.add("{s}: {s}: a native unit has no `link`: an archive is not linked", .{ name, id });
    var out = std.ArrayList([]const u8).empty;
    for (x.array.items) |item| {
        const n = str(item) orelse {
            diag.add("{s}: {s}: `link` is not a list of names", .{ name, id });
            return &.{};
        };
        var known = false;
        for (link_names) |k| known = known or std.mem.eql(u8, k, n);
        if (!known) {
            diag.add("{s}: {s}: `link` names {s}, which is not one of c++, dl, m, pthread", .{ name, id, n });
            continue;
        }
        var seen = false;
        for (out.items) |o| seen = seen or std.mem.eql(u8, o, n);
        if (seen) {
            diag.add("{s}: {s}: `link` names {s} twice", .{ name, id, n });
            continue;
        }
        try out.append(a, n);
    }
    return out.toOwnedSlice(a);
}

/// `generated` of a unit: the ids of the `generate` units whose output a `lib` unit compiles, in the graph's order. The key is a format 8 key and only a library has it (a
/// test or a program imports the library's `.mojoc`); an empty list is what a graph without the key says. Anything else is a problem in `diag`.
fn readGenerated(a: std.mem.Allocator, diag: *Diag, name: []const u8, id: []const u8, is_lib: bool, format: i64, v: ?std.json.Value) ![]const []const u8 {
    const x = v orelse return &.{};
    if (x != .array) {
        diag.add("{s}: {s}: `generated` is not a list of unit ids", .{ name, id });
        return &.{};
    }
    if (x.array.items.len == 0) return &.{};
    if (format < generated_format) diag.add("{s}: {s}: has `generated` in a graph of format {d}; it is a format 8 key: run `buildrules mojo sync`", .{ name, id, format });
    if (!is_lib) diag.add("{s}: {s}: `generated` is a key of a lib unit: a test or a program imports the library's .mojoc and compiles no generated source", .{ name, id });
    var out = std.ArrayList([]const u8).empty;
    for (x.array.items) |item| {
        const g = str(item) orelse {
            diag.add("{s}: {s}: `generated` is not a list of unit ids", .{ name, id });
            return &.{};
        };
        try out.append(a, g);
    }
    return out.toOwnedSlice(a);
}

pub fn parseGraph(a: std.mem.Allocator, name: []const u8, text: []const u8, diag: *Diag) error{Invalid}!Graph {
    const root = std.json.parseFromSliceLeaky(std.json.Value, a, text, .{}) catch {
        diag.add("{s}: the GRAPH_JSON block is not JSON", .{name});
        return error.Invalid;
    };
    const o = switch (root) {
        .object => |x| x,
        else => {
            diag.add("{s}: the unit graph is not a JSON object", .{name});
            return error.Invalid;
        },
    };
    const version = field(o, "unit_graph") orelse {
        diag.add("{s}: the unit graph has no `unit_graph` format number", .{name});
        return error.Invalid;
    };
    if (version != .integer or version.integer < 1 or version.integer > newest_format) {
        diag.add("{s}: unit_graph format is not 1, 2, 3, 4, 5, 6, 7 or 8 (this buildrules reads 1, 2, which adds the native unit of a member's own library, 3, which adds the system libraries a test loads, " ++
            "4, which adds the native unit whose archive a rule of the build system supplies (`provided`), 5, which adds the system libraries of a final link (`link`), " ++
            "6, which names each package `<namespace>/<name>` and gives each unit its `import`, 7, which says where a program runs (`runs_on`, `host`), " ++
            "and 8, which adds a library source a generator writes (a `generate` unit, and `generated` on the library that compiles it)); " ++
            "a newer format needs a newer buildrules: update buildrules", .{name});
        return error.Invalid;
    }
    const format: i64 = version.integer;
    const pkg = str(field(o, "package") orelse .null) orelse "";
    const mojo = str(field(o, "mojo") orelse .null) orelse "";
    const tc = field(o, "toolchain") orelse std.json.Value.null;
    const tco = switch (tc) {
        .object => |x| x,
        else => {
            diag.add("{s}: the unit graph has no `toolchain` object", .{name});
            return error.Invalid;
        },
    };
    const closure = str(field(tco, "closure_sha256") orelse .null) orelse "";
    const units_v = field(o, "units") orelse std.json.Value.null;
    const arr = switch (units_v) {
        .array => |x| x.items,
        else => {
            diag.add("{s}: the unit graph has no `units` array", .{name});
            return error.Invalid;
        },
    };
    var units = std.ArrayList(Unit).empty;
    const unit_problems = diag.count();
    for (arr) |uv| {
        const uo = switch (uv) {
            .object => |x| x,
            else => {
                diag.add("{s}: a unit is not an object", .{name});
                return error.Invalid;
            },
        };
        var srcs = std.ArrayList(Src).empty;
        if (field(uo, "srcs")) |sv| {
            if (sv == .array) {
                for (sv.array.items) |s| {
                    if (s != .object) continue;
                    const p = str(field(s.object, "path") orelse .null) orelse continue;
                    const h = str(field(s.object, "sha256") orelse .null) orelse continue;
                    srcs.append(a, .{ .path = p, .sha256 = h }) catch return error.Invalid;
                }
            }
        }
        var built = std.ArrayList(Built).empty;
        if (field(uo, "natives")) |nv| {
            if (nv == .array) {
                for (nv.array.items) |n| {
                    if (n != .object) continue;
                    const b = str(field(n.object, "built") orelse .null) orelse continue;
                    if (b.len == 0) continue;
                    built.append(a, .{ .soname = str(field(n.object, "soname") orelse .null) orelse "", .unit = b }) catch return error.Invalid;
                }
            }
        }
        const id = str(field(uo, "id") orelse .null) orelse "";
        const kind = str(field(uo, "kind") orelse .null) orelse "";
        const is_native = std.mem.eql(u8, kind, "native");
        const provided = readProvided(diag, name, id, is_native, format, field(uo, "provided"));
        const link = readLink(a, diag, name, id, is_native, format, field(uo, "link")) catch return error.Invalid;
        const generated = readGenerated(a, diag, name, id, std.mem.eql(u8, kind, "lib"), format, field(uo, "generated")) catch return error.Invalid;
        const package = str(field(uo, "package") orelse .null) orelse "";
        const import = readImport(diag, name, id, package, format, field(uo, "import"));
        units.append(a, .{
            .id = id,
            .package = package,
            .import = import,
            .kind = kind,
            .root = str(field(uo, "root") orelse .null) orelse "",
            .srcs = srcs.toOwnedSlice(a) catch return error.Invalid,
            .built = built.toOwnedSlice(a) catch return error.Invalid,
            .provided = provided,
            .link = link,
            .generated = generated,
        }) catch return error.Invalid;
    }
    if (diag.count() != unit_problems) return error.Invalid;
    // A native a member builds is a unit of the graph (`native:<package>/<id>`, the package a full name in format 6), and every entry that says `built` names one: a graph in which an entry
    // names a unit that is not there cannot be linked, and the rules would only find that out when a test fails to link.
    const before = diag.count();
    for (units.items) |u| {
        for (u.built) |b| {
            var found = false;
            for (units.items) |other| {
                if (std.mem.eql(u8, other.id, b.unit)) found = true;
            }
            if (!found) diag.add("{s}: {s} links the native library {s}, built by {s}, but the graph has no such native unit", .{ name, u.id, b.soname, b.unit });
        }
        // Likewise every id of a library's `generated` names a `generate` unit of the graph (`generate:<package>/<id>`): the rules give the library's compile the output of
        // each, and `mopm unit build` refuses a library whose `generated` names no such unit only when the library is built.
        for (u.generated) |g| {
            const kind: ?[]const u8 = for (units.items) |other| {
                if (std.mem.eql(u8, other.id, g)) break other.kind;
            } else null;
            if (kind == null) {
                diag.add("{s}: {s} compiles the output of {s}, but the graph has no such generate unit", .{ name, u.id, g });
            } else if (!std.mem.eql(u8, kind.?, "generate")) {
                diag.add("{s}: {s} compiles the output of {s}, which is a {s} unit, not a generate unit", .{ name, u.id, g, kind.? });
            }
        }
    }
    if (diag.count() != before) return error.Invalid;
    return .{ .package = pkg, .mojo = mojo, .closure_sha256 = closure, .toolchain = tc, .units = units.toOwnedSlice(a) catch return error.Invalid };
}

// ---- toolchains/mojo_pins.bzl ----------------------------------------------------------------------------

pub const pins_header = "# Generated by `buildrules mojo sync` from mopm's unit graphs. Do not edit.\n" ++
    "# The Mojo toolchains this repository builds with: mopm's `toolchain` section, verbatim (docs/contract.md, section 12).\n";

pub const pins_empty = pins_header ++ "MOJO_TOOLCHAINS = {}\n";

const Check = struct {
    fn string(d: *Diag, what: []const u8, v: ?std.json.Value, comptime ok: fn ([]const u8) bool) ?[]const u8 {
        const s = if (v) |x| str(x) else null;
        if (s == null or !ok(s.?)) {
            d.add("the unit graph's toolchain: {s} is missing or has characters a table may not carry", .{what});
            return null;
        }
        return s;
    }
};

fn isTriple(s: []const u8) bool {
    if (s.len == 0 or s.len > 64) return false;
    for (s) |c| if (!((c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '_' or c == '-' or c == '.')) return false;
    return true;
}

fn isName(s: []const u8) bool {
    return valid.isToken(s);
}

fn sizeOf(v: ?std.json.Value) ?i64 {
    const x = v orelse return null;
    return if (x == .integer and x.integer > 0) x.integer else null;
}

/// One toolchain object as a Starlark dict entry, or null with the reason in `diag`. `closures` are the closure hashes of every graph that pinned this toolchain (sorted, the
/// first is `closure_sha256` of the row); a row with more than one lists them all as `closures`.
fn renderToolchain(a: std.mem.Allocator, d: *Diag, o: *std.ArrayList(u8), tc: std.json.Value, closures: []const []const u8) !bool {
    const before = d.count();
    const t = if (tc == .object) tc.object else {
        d.add("the unit graph's toolchain is not an object", .{});
        return false;
    };
    const subdir = Check.string(d, "subdir", t.get("subdir"), isName);
    const cc = Check.string(d, "cc_target", t.get("cc_target"), isTriple);
    const closure = Check.string(d, "closure_sha256", t.get("closure_sha256"), valid.isSha256);
    const zig = if (t.get("zig")) |z| (if (z == .object) z.object else null) else null;
    if (zig == null) d.add("the unit graph's toolchain has no zig", .{});
    if (subdir == null or cc == null or closure == null or zig == null) return false;
    const zv = Check.string(d, "zig.version", zig.?.get("version"), valid.isVersion);
    const zu = Check.string(d, "zig.url", zig.?.get("url"), valid.isUrl);
    const zs = Check.string(d, "zig.sha256", zig.?.get("sha256"), valid.isSha256);
    const zz = sizeOf(zig.?.get("size"));
    if (zz == null) d.add("the unit graph's toolchain: zig.size is missing", .{});
    const comps = if (t.get("components")) |c| (if (c == .array) c.array.items else null) else null;
    if (comps == null) d.add("the unit graph's toolchain has no components", .{});
    if (zv == null or zu == null or zs == null or zz == null or comps == null) return false;
    try o.print(a, "        \"subdir\": \"{s}\",\n        \"cc_target\": \"{s}\",\n        \"closure_sha256\": \"{s}\",\n", .{ subdir.?, cc.?, if (closures.len > 1) closures[0] else closure.? });
    if (closures.len > 1) {
        try o.appendSlice(a, "        \"closures\": [");
        for (closures, 0..) |c, i| try o.print(a, "{s}\"{s}\"", .{ if (i == 0) "" else ", ", c });
        try o.appendSlice(a, "],\n");
    }
    try o.print(a, "        \"zig\": {{\"version\": \"{s}\", \"url\": \"{s}\", \"sha256\": \"{s}\", \"size\": {d}}},\n", .{ zv.?, zu.?, zs.?, zz.? });
    try o.appendSlice(a, "        \"components\": [\n");
    for (comps.?) |cv| {
        if (cv != .object) {
            d.add("the unit graph's toolchain: a component is not an object", .{});
            continue;
        }
        const n = Check.string(d, "component name", cv.object.get("name"), isName);
        const v = Check.string(d, "component version", cv.object.get("version"), valid.isVersion);
        const u = Check.string(d, "component url", cv.object.get("url"), valid.isUrl);
        const s = Check.string(d, "component sha256", cv.object.get("sha256"), valid.isSha256);
        const z = sizeOf(cv.object.get("size"));
        if (z == null) d.add("the unit graph's toolchain: a component has no size", .{});
        if (n == null or v == null or u == null or s == null or z == null) continue;
        try o.print(a, "            {{\"name\": \"{s}\", \"version\": \"{s}\", \"url\": \"{s}\", \"sha256\": \"{s}\", \"size\": {d}}},\n", .{ n.?, v.?, u.?, s.?, z.? });
    }
    try o.appendSlice(a, "        ],\n");
    return d.count() == before;
}

pub const Tc = struct { mojo: []const u8, toolchain: std.json.Value, subdir: []const u8 = base_subdir };

/// toolchains/mojo_pins.bzl for the toolchains of the graphs: one entry of `MOJO_TOOLCHAINS` per Mojo version and subdir. Two graphs of one version and subdir must have the
/// same toolchain object but for `closure_sha256`: mopm hashes its whole solve of the Mojo environment (the packages the compiler's own tooling needs as well as the three
/// buildrules unpacks), and two releases of mopm that pin the same compiler, runtime packages and zig may still hash differently. The entry then holds every closure its graphs
/// pinned (`closures`, sorted; `closure_sha256` is the first), and a unit is given the closure of its own graph (rules/mojo/unit.bzl). Any other difference is refused.
/// The key of a linux-64 entry is the version, as it always was; the key of another subdir's is
/// `<version>@<subdir>` (`1.0.0@linux-aarch64`), which `mojo_toolchains()` declares as `mojo_1_0_0_linux_aarch64`. Sorted by version, then by subdir with
/// linux-64 first. Without graphs for other subdirs, or with one closure, the file is what it was before they existed.
pub fn renderPins(a: std.mem.Allocator, tcs: []const Tc, diag: *Diag) error{Invalid}![]const u8 {
    const before = diag.count();
    var order = std.ArrayList(usize).empty;
    // The closures of each entry, by the index of its first graph.
    var closures = std.AutoHashMap(usize, std.ArrayList([]const u8)).init(a);
    for (tcs, 0..) |x, i| {
        var seen: ?usize = null;
        for (order.items) |j| if (std.mem.eql(u8, tcs[j].mojo, x.mojo) and std.mem.eql(u8, tcs[j].subdir, x.subdir)) {
            seen = j;
        };
        const mine = closureOf(x.toolchain);
        if (seen) |j| {
            if (!sameButClosure(a, tcs[j].toolchain, x.toolchain)) {
                diag.add("two packages' unit graphs pin different toolchains for Mojo {s}{s}{s}: mopm pins one", .{ x.mojo, if (std.mem.eql(u8, x.subdir, base_subdir)) "" else " on ", if (std.mem.eql(u8, x.subdir, base_subdir)) "" else x.subdir });
                continue;
            }
            if (!valid.isSha256(mine)) {
                diag.add("the unit graph's toolchain: closure_sha256 is missing or has characters a table may not carry", .{});
                continue;
            }
            const list = closures.getPtr(j).?;
            var have = false;
            for (list.items) |c| have = have or std.mem.eql(u8, c, mine);
            if (!have) list.append(a, mine) catch return error.Invalid;
            continue;
        }
        order.append(a, i) catch return error.Invalid;
        var list = std.ArrayList([]const u8).empty;
        list.append(a, mine) catch return error.Invalid;
        closures.put(i, list) catch return error.Invalid;
    }
    if (diag.count() != before) return error.Invalid;
    std.mem.sort(usize, order.items, tcs, struct {
        fn lt(ctx: []const Tc, x: usize, y: usize) bool {
            if (!std.mem.eql(u8, ctx[x].mojo, ctx[y].mojo)) return std.mem.lessThan(u8, ctx[x].mojo, ctx[y].mojo);
            return std.mem.lessThan(u8, ctx[x].subdir, ctx[y].subdir);
        }
    }.lt);
    var o = std.ArrayList(u8).empty;
    o.appendSlice(a, pins_header) catch return error.Invalid;
    if (order.items.len == 0) {
        o.appendSlice(a, "MOJO_TOOLCHAINS = {}\n") catch return error.Invalid;
        return o.toOwnedSlice(a) catch error.Invalid;
    }
    o.appendSlice(a, "MOJO_TOOLCHAINS = {\n") catch return error.Invalid;
    for (order.items) |i| {
        if (!valid.isVersion(tcs[i].mojo)) {
            diag.add("Mojo version {s} has characters a table may not carry", .{tcs[i].mojo});
            continue;
        }
        if (std.mem.eql(u8, tcs[i].subdir, base_subdir)) {
            o.print(a, "    \"{s}\": {{\n", .{tcs[i].mojo}) catch return error.Invalid;
        } else {
            o.print(a, "    \"{s}@{s}\": {{\n", .{ tcs[i].mojo, tcs[i].subdir }) catch return error.Invalid;
        }
        const list = closures.getPtr(i).?;
        std.mem.sort([]const u8, list.items, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.lt);
        const ok = renderToolchain(a, diag, &o, tcs[i].toolchain, list.items) catch return error.Invalid;
        if (!ok) continue;
        o.appendSlice(a, "    },\n") catch return error.Invalid;
    }
    if (diag.count() != before) return error.Invalid;
    o.appendSlice(a, "}\n") catch return error.Invalid;
    return o.toOwnedSlice(a) catch error.Invalid;
}


/// The `closure_sha256` of a graph's toolchain object ("" when it has none as a string).
fn closureOf(tc: std.json.Value) []const u8 {
    if (tc != .object) return "";
    const v = tc.object.get("closure_sha256") orelse return "";
    return if (v == .string) v.string else "";
}

/// Whether two toolchain objects are the same but for `closure_sha256`.
fn sameButClosure(a: std.mem.Allocator, x: std.json.Value, y: std.json.Value) bool {
    if (x != .object or y != .object) return jsonEqual(a, x, y);
    var cx = x.object.clone() catch return false;
    var cy = y.object.clone() catch return false;
    _ = cx.orderedRemove("closure_sha256");
    _ = cy.orderedRemove("closure_sha256");
    return jsonEqual(a, .{ .object = cx }, .{ .object = cy });
}

fn jsonEqual(a: std.mem.Allocator, x: std.json.Value, y: std.json.Value) bool {
    const sx = std.json.Stringify.valueAlloc(a, x, .{}) catch return false;
    const sy = std.json.Stringify.valueAlloc(a, y, .{}) catch return false;
    return std.mem.eql(u8, sx, sy);
}

// ---- test discovery (the cross-check of `check`) -------------------------------------------------------------

/// Whether `rel` (relative to a package root, '/'-separated) is a test file by mopm's convention: `tests/**/test_*.mojo` and
/// `src/**/tests/test_*.mojo`. A copy of mopm's rule (test_harness.isTestPath), used only to notice a test file the committed
/// graph does not know; the graph itself is always mopm's.
pub fn isTestPath(rel: []const u8) bool {
    var first: []const u8 = "";
    var parent: []const u8 = "";
    var base: []const u8 = "";
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, rel, '/');
    while (it.next()) |p| {
        if (p.len == 0 or p[0] == '.') return false;
        if (n == 0) first = p;
        parent = base;
        base = p;
        n += 1;
    }
    if (n < 2) return false;
    if (!std.mem.startsWith(u8, base, "test_") or !std.mem.endsWith(u8, base, ".mojo")) return false;
    if (std.mem.eql(u8, first, "tests")) return true;
    return std.mem.eql(u8, first, "src") and std.mem.eql(u8, parent, "tests");
}

/// The `subdir` a graph's `toolchain` object names ("" when it is not an object, or names none as a string): what a graph kept for a subdir must say.
pub fn toolchainSubdir(toolchain: std.json.Value) []const u8 {
    if (toolchain != .object) return "";
    const v = toolchain.object.get("subdir") orelse return "";
    return if (v == .string) v.string else "";
}
