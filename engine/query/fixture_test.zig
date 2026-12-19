//! The graph the tests of this module query, and the helpers that evaluate a query on it and print the answer or the failure.
//!
//! Cells: `root` at the root, `other` at `other/`. Packages of `root`:
//!
//! - `app`: `bin` (cxx_binary: deps `//lib:a`, `//lib:b`; tests `//app:test`; input `app/main.c`; every shape of attribute value) and
//!   `test` (cxx_test: deps `//app:bin`; tests `//app:missing`, a target the graph does not hold).
//! - `lib`: the diamond `a` and `b` (cxx_library, each depending on `c`) and `c`; `a` has `c` as its exec dependency too.
//! - `chain`: `n0` -> `n1` -> `n2` -> `n3`.
//! - `cyc`: `x` -> `y` -> `x`, a cycle.
//! - the root package: `top`.
//! - `empty`, with no targets.
//! - `odd`: `odd` (build file `TARGETS`), which depends on `//odd:gone`, a target the graph does not hold, reads a file of a cell the
//!   resolver does not know, and has an attribute with a non-ASCII name, a dict with a key given twice, a select with no conditions and
//!   one with no default, a dict with an integer key, a string of control characters, and a non-ASCII string in a list, a dict key, a dict
//!   value, a select's condition and a select's default (`u_*`); and `up` (build file `TARGETS`), which depends on `odd` and `//lib:c`.
//!
//! and `other//pkg:t` (genrule, input `other//pkg/in.txt`).

const std = @import("std");
const labels = @import("labels");
const query = @import("query.zig");
const graph = query.graph;
const Allocator = std.mem.Allocator;
const Label = labels.Label;
const Node = graph.Node;
const Value = graph.Value;

pub fn label(comptime pkg: []const u8, comptime name: []const u8) Label {
    return .{ .cell = "root", .package = pkg, .name = name };
}

/// The id of an unconfigured target of `root`, the form a dependency is written in.
pub fn id(comptime pkg: []const u8, comptime name: []const u8) graph.Id {
    return .{ .label = label(pkg, name) };
}

const linux_flags = [_]Value{.{ .string = "-l" }};
const default_flags = [_]Value{.{ .string = "-d" }};
const default_value: Value = .{ .list = &default_flags };

pub const bin_attrs = [_]graph.Attr{
    .{ .name = "name", .value = .{ .string = "bin" } },
    .{ .name = "srcs", .value = .{ .list = &.{.{ .text = "root//app/main.c" }} } },
    .{ .name = "labels", .value = .{ .list = &.{ .{ .string = "prod" }, .{ .string = "say \"hi\"" } } } },
    .{ .name = "linkable", .value = .{ .bool = true } },
    .{ .name = "stripped", .value = .{ .bool = false } },
    .{ .name = "count", .value = .{ .int = -3 } },
    .{ .name = "env", .value = .{ .dict = &.{ .{ .key = .{ .string = "Z" }, .value = .{ .string = "z" } }, .{ .key = .{ .string = "K" }, .value = .{ .string = "v" } } } } },
    .{ .name = "pair", .value = .{ .tuple = &.{ .{ .int = 1 }, .none } } },
    .{ .name = "flags", .value = .{ .select = .{ .entries = &.{.{ .key = "root//cfg:linux", .value = .{ .list = &linux_flags } }}, .default = &default_value } } },
    .{ .name = "joined", .value = .{ .concat = &.{ .{ .list = &linux_flags }, .{ .list = &default_flags } } } },
    .{ .name = "broken", .value = .{ .select_fail = "no match" } },
    .{ .name = "never", .value = .{ .select_incompatible = "incompatible" } },
    .{ .name = "nothing", .value = .none },
};

pub const app = [_]Node{
    .{
        .label = label("app", "bin"),
        .rule_type = "cxx_binary",
        .buildfile = "BUCK",
        .deps = &.{ id("lib", "a"), id("lib", "b") },
        .target_deps = &.{id("lib", "a")},
        .configuration_deps = &.{id("lib", "c")},
        .tests = &.{id("app", "test")},
        .inputs = &.{.{ .cell = "root", .path = "app/main.c" }},
        .oncall = "team",
        .tree_modifiers = .{ .list = &.{.{ .text = "root//cfg:linux" }} },
        .attrs = &bin_attrs,
    },
    .{ .label = label("app", "test"), .rule_type = "cxx_test", .buildfile = "BUCK", .deps = &.{id("app", "bin")}, .tests = &.{id("app", "missing")} },
};

pub const lib = [_]Node{
    .{ .label = label("lib", "a"), .rule_type = "cxx_library", .buildfile = "BUCK", .deps = &.{id("lib", "c")}, .exec_deps = &.{id("lib", "c")}, .toolchain_deps = &.{id("lib", "b")} },
    .{ .label = label("lib", "b"), .rule_type = "cxx_library", .buildfile = "BUCK", .deps = &.{id("lib", "c")}, .inputs = &.{.{ .cell = "root", .path = "lib/b.c" }} },
    .{ .label = label("lib", "c"), .rule_type = "cxx_library", .buildfile = "BUCK", .inputs = &.{ .{ .cell = "root", .path = "lib/c.c" }, .{ .cell = "root", .path = "lib/b.c" } } },
};

pub const chain = [_]Node{
    .{ .label = label("chain", "n0"), .rule_type = "genrule", .buildfile = "BUCK", .deps = &.{id("chain", "n1")} },
    .{ .label = label("chain", "n1"), .rule_type = "genrule", .buildfile = "BUCK", .deps = &.{id("chain", "n2")} },
    .{ .label = label("chain", "n2"), .rule_type = "genrule", .buildfile = "BUCK", .deps = &.{id("chain", "n3")} },
    .{ .label = label("chain", "n3"), .rule_type = "genrule", .buildfile = "BUCK" },
};

pub const cyc = [_]Node{
    .{ .label = label("cyc", "x"), .rule_type = "genrule", .buildfile = "BUCK", .deps = &.{id("cyc", "y")} },
    .{ .label = label("cyc", "y"), .rule_type = "genrule", .buildfile = "BUCK", .deps = &.{id("cyc", "x")} },
};

pub const other = [_]Node{
    .{
        .label = .{ .cell = "other", .package = "pkg", .name = "t" },
        .rule_type = "genrule",
        .buildfile = "BUCK",
        .inputs = &.{.{ .cell = "other", .path = "pkg/in.txt" }},
    },
};

pub const odd = [_]Node{
    .{
        .label = label("odd", "odd"),
        .rule_type = "odd_rule",
        .buildfile = "TARGETS",
        .deps = &.{id("odd", "gone")},
        .inputs = &.{.{ .cell = "gone", .path = "x" }},
        .attrs = &.{
            .{ .name = "na\u{ef}ve", .value = .none },
            .{ .name = "dup", .value = .{ .dict = &.{ .{ .key = .{ .text = "a" }, .value = .{ .int = 1 } }, .{ .key = .{ .string = "a" }, .value = .{ .int = 2 } } } } },
            .{ .name = "pick", .value = .{ .select = .{ .entries = &.{}, .default = &.{ .string = "x" } } } },
            .{ .name = "choose", .value = .{ .select = .{ .entries = &.{.{ .key = "root//cfg:linux", .value = .{ .tuple = &.{} } }} } } },
            .{ .name = "numbers", .value = .{ .dict = &.{.{ .key = .{ .int = 1 }, .value = .{ .string = "x" } }} } },
            .{ .name = "u_list", .value = .{ .list = &.{.{ .string = "\u{e9}" }} } },
            .{ .name = "u_key", .value = .{ .dict = &.{.{ .key = .{ .string = "\u{e9}" }, .value = .{ .string = "x" } }} } },
            .{ .name = "u_value", .value = .{ .dict = &.{.{ .key = .{ .string = "k" }, .value = .{ .string = "\u{e9}" } }} } },
            .{ .name = "u_select", .value = .{ .select = .{ .entries = &.{.{ .key = "root//cfg:linux", .value = .{ .string = "\u{e9}" } }} } } },
            .{ .name = "u_default", .value = .{ .select = .{ .entries = &.{.{ .key = "root//cfg:linux", .value = .{ .string = "k" } }}, .default = &.{ .string = "\u{e9}" } } } },
            .{ .name = "control", .value = .{ .string = "\t\n\r\x08\x0c\x01\\\"" } },
        },
    },
    .{ .label = label("odd", "up"), .rule_type = "odd_rule", .buildfile = "TARGETS", .deps = &.{ id("odd", "odd"), id("lib", "c") } },
};

pub const top = [_]Node{.{ .label = label("", "top"), .rule_type = "filegroup", .buildfile = "BUCK" }};

pub const packages = [_]query.memory.Package{
    .{ .dir = .{ .cell = "root", .path = "lib" }, .nodes = &lib },
    .{ .dir = .{ .cell = "root", .path = "app" }, .nodes = &app },
    .{ .dir = .{ .cell = "root", .path = "chain" }, .nodes = &chain },
    .{ .dir = .{ .cell = "root", .path = "cyc" }, .nodes = &cyc },
    .{ .dir = .{ .cell = "root", .path = "empty" } },
    .{ .dir = .{ .cell = "root", .path = "odd" }, .nodes = &odd },
    .{ .dir = .{ .cell = "other", .path = "pkg" }, .nodes = &other },
    // Last, so that `owner` meets a deeper package before it.
    .{ .dir = .{ .cell = "root", .path = "" }, .nodes = &top },
};

pub const memory: query.Memory = .{ .packages = &packages };

pub const resolver: labels.Resolver = .{
    .root = "root",
    .cells = &.{ .{ .name = "other", .path = "other" }, .{ .name = "root", .path = "" } },
    .aliases = &.{ .{ .name = "o", .cell = "other" }, .{ .name = "other", .cell = "other" }, .{ .name = "root", .cell = "root" } },
    .ignore = .{},
};

pub fn options(working_dir: []const u8) query.Options {
    return .{ .view = memory.view(), .resolver = &resolver, .working_dir = working_dir, .project_root = "/repo" };
}

/// The failure as the tests compare it: its class, then each message of its chain on its own lines.
pub fn failureText(a: Allocator, f: query.Failure) Allocator.Error![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.print(a, "error {s}", .{@tagName(f.class)});
    for (f.chain) |m| try out.print(a, "\n{s}", .{m});
    return out.items;
}

/// The answer of `q` evaluated in `working_dir` and written in `out`, or the failure's text.
pub fn answerIn(a: Allocator, q: []const u8, working_dir: []const u8, out: query.output.Options) Allocator.Error![]const u8 {
    return answerWith(a, q, options(working_dir), out);
}

/// The answer of `q` evaluated with `opts` and written in `out`, or the failure's text.
pub fn answerWith(a: Allocator, q: []const u8, opts: query.Options, out: query.output.Options) Allocator.Error![]const u8 {
    var f: query.Failure = .{};
    const result = query.evaluate(a, q, opts, &f) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => return failureText(a, f),
    };
    var w: std.Io.Writer.Allocating = .init(a);
    query.output.write(a, &w.writer, result, out, &resolver, &f) catch |err| switch (err) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
        error.QueryFailed => return failureText(a, f),
    };
    return w.written();
}

/// The labels or paths `q` answers, one per line, or the failure's text.
pub fn answer(a: Allocator, q: []const u8) Allocator.Error![]const u8 {
    return answerIn(a, q, "", .{});
}

/// Checks that `q` answers `want`; then that with each allocation failing in turn it answers `error.OutOfMemory`, until one run
/// needs no more allocations than it is given, which answers `want` again.
pub fn expectAnswer(q: []const u8, working_dir: []const u8, out: query.output.Options, want: []const u8) !void {
    return expectWith(q, options(working_dir), out, want);
}

/// `expectAnswer` for a query evaluated with `opts`.
pub fn expectWith(q: []const u8, opts: query.Options, out: query.output.Options, want: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(want, try answerWith(arena.allocator(), q, opts, out));
    var i: usize = 0;
    while (true) : (i += 1) {
        var inner: std.heap.ArenaAllocator = .init(std.testing.allocator);
        defer inner.deinit();
        var failing = std.testing.FailingAllocator.init(inner.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        const got = answerWith(failing.allocator(), q, opts, out) catch continue;
        try std.testing.expectEqualStrings(want, got);
        return;
    }
}

pub fn expect(q: []const u8, want: []const u8) !void {
    return expectAnswer(q, "", .{}, want);
}

/// The two lines that point at the bytes `n` bytes long at `i` of `q`, as the evaluator's failures show them: `^` under a span of fewer
/// than three bytes, else `^`, dashes, `^`.
pub fn pointAt(a: Allocator, q: []const u8, i: usize, n: usize) ![]const u8 {
    var line: std.ArrayList(u8) = .empty;
    try line.appendNTimes(a, ' ', i);
    try line.append(a, '^');
    if (n >= 3) {
        try line.appendNTimes(a, '-', n - 2);
        try line.append(a, '^');
    }
    return std.mem.concat(a, u8, &.{ "\n    ", q, "\n    ", line.items, "\n" });
}

/// The lines that point at the first `sub` of `q`.
pub fn point(a: Allocator, q: []const u8, sub: []const u8) ![]const u8 {
    return pointAt(a, q, std.mem.indexOf(u8, q, sub).?, sub.len);
}

// The configured graph (cquery): the targets of `app` and `lib` in two configurations, each a node of its own.
//
// - `app:bin` in `linux`: cxx_binary, deps `lib:a` and the toolchain `lib:tc` (execution configuration `exec`), execution platform `exec`,
//   a plugin of kind `java`, the test `app:test`, oncall `team`. `app:test` (cxx_test): deps `app:bin`.
// - `app:bin` in `mac`: deps `lib:a`; no execution platform; two execution groups, one with a platform and one with none.
// - `bad:x` in `linux`, which depends on `lib:gone`, a target the graph does not hold.
// - `lib:a` and `lib:c` in each configuration, `a` depending on `c`; `a` has the attributes `flags` (`-l` or `-m`) and `dep` (a
//   dependency, as the configured label of `c`). `lib:c` has an input. `lib:tc` in `linux` with `exec`: no dependencies.

pub const linux: labels.Configuration = .{ .name = "root//platforms:linux", .hash = "0123456789abcdef" };
pub const mac: labels.Configuration = .{ .name = "root//platforms:mac", .hash = "fedcba9876543210" };
pub const exec: labels.Configuration = .{ .name = "root//platforms:exec", .hash = "00000000000000aa" };

/// The text of the configurations, as a label prints them.
pub const linux_text = "root//platforms:linux#0123456789abcdef";
pub const mac_text = "root//platforms:mac#fedcba9876543210";
pub const exec_text = "root//platforms:exec#00000000000000aa";

/// The id of a configured target of `root`, with its execution configuration when `x` is not null.
pub fn cid(comptime pkg: []const u8, comptime name: []const u8, cfg: labels.Configuration, x: ?labels.Configuration) graph.Id {
    return .{ .label = label(pkg, name), .cfg = cfg, .exec = x };
}

const java_plugins = [_]graph.PluginList{.{ .kind = "java", .targets = &.{label("lib", "plug")} }};
const mac_groups = [_]graph.GroupPlatform{ .{ .group = "gen", .platform = "root//platforms:exec" }, .{ .group = "other" } };

pub const configured_app = [_]Node{
    .{
        .label = label("app", "bin"),
        .cfg = linux,
        .rule_type = "cxx_binary",
        .buildfile = "BUCK",
        .deps = &.{ cid("lib", "a", linux, null), cid("lib", "tc", linux, exec) },
        .target_deps = &.{cid("lib", "a", linux, null)},
        .toolchain_deps = &.{cid("lib", "tc", linux, exec)},
        .tests = &.{cid("app", "test", linux, null)},
        .oncall = "team",
        .execution_platform = "root//platforms:exec",
        .plugins = &java_plugins,
    },
    .{
        .label = label("app", "bin"),
        .cfg = mac,
        .rule_type = "cxx_binary",
        .buildfile = "BUCK",
        .deps = &.{cid("lib", "a", mac, null)},
        .target_deps = &.{cid("lib", "a", mac, null)},
        .exec_group_platforms = &mac_groups,
    },
    .{ .label = label("app", "test"), .cfg = linux, .rule_type = "cxx_test", .buildfile = "BUCK", .deps = &.{cid("app", "bin", linux, null)} },
};

const linux_flags_value = [_]Value{.{ .string = "-l" }};
const mac_flags_value = [_]Value{.{ .string = "-m" }};
const linux_a_attrs = [_]graph.Attr{
    .{ .name = "flags", .value = .{ .list = &linux_flags_value } },
    .{ .name = "dep", .value = .{ .text = "root//lib:c (" ++ linux_text ++ ")" } },
};
const mac_a_attrs = [_]graph.Attr{
    .{ .name = "flags", .value = .{ .list = &mac_flags_value } },
    .{ .name = "dep", .value = .{ .text = "root//lib:c (" ++ mac_text ++ ")" } },
};

pub const configured_lib = [_]Node{
    .{
        .label = label("lib", "a"),
        .cfg = linux,
        .rule_type = "cxx_library",
        .buildfile = "BUCK",
        .deps = &.{cid("lib", "c", linux, null)},
        .target_deps = &.{cid("lib", "c", linux, null)},
        .attrs = &linux_a_attrs,
    },
    .{
        .label = label("lib", "a"),
        .cfg = mac,
        .rule_type = "cxx_library",
        .buildfile = "BUCK",
        .deps = &.{cid("lib", "c", mac, null)},
        .target_deps = &.{cid("lib", "c", mac, null)},
        .attrs = &mac_a_attrs,
    },
    .{ .label = label("lib", "c"), .cfg = linux, .rule_type = "cxx_library", .buildfile = "BUCK", .inputs = &.{.{ .cell = "root", .path = "lib/c.c" }} },
    .{ .label = label("lib", "c"), .cfg = mac, .rule_type = "cxx_library", .buildfile = "BUCK", .inputs = &.{.{ .cell = "root", .path = "lib/c.c" }} },
    .{ .label = label("lib", "tc"), .cfg = linux, .exec = exec, .rule_type = "toolchain", .buildfile = "BUCK" },
};

/// `bad:x` in `linux` depends on `lib:gone`, a target the graph does not hold.
pub const configured_bad = [_]Node{
    .{ .label = label("bad", "x"), .cfg = linux, .rule_type = "genrule", .buildfile = "BUCK", .deps = &.{cid("lib", "gone", linux, null)} },
};

pub const configured_packages = [_]query.memory.Package{
    .{ .dir = .{ .cell = "root", .path = "app" }, .nodes = &configured_app },
    .{ .dir = .{ .cell = "root", .path = "bad" }, .nodes = &configured_bad },
    .{ .dir = .{ .cell = "root", .path = "lib" }, .nodes = &configured_lib },
};

pub const configured_memory: query.Memory = .{ .packages = &configured_packages };

/// The options of a query evaluated in `environment` over the configured graph.
pub fn configuredOptions(environment: query.eval.Environment) query.Options {
    return .{ .view = configured_memory.view(), .resolver = &resolver, .project_root = "/repo", .environment = environment };
}
