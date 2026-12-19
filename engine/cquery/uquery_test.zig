//! The command `uquery QUERY` (uquery.zig) over a tree, through `TreeGraph` (tree_graph.zig) and the nodes of unconfigured.zig: each
//! answer the same over the graph in memory and over the stored graph, its output forms and flags, the multi-query, and each refusal.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const cquery = @import("cquery.zig");
const uquery = cquery.uquery;
const t = std.testing;

/// `t` depends on `b` (and on `a` by a select), on the execution dependency `e` and the toolchain `tc`, is tested by `b` and is
/// compatible with Linux alone; `a` has a source, `b` depends on `a`.
const build =
    \\node(name = "a", srcs = ["a.txt"])
    \\node(name = "b", deps = [":a"])
    \\node(name = "e")
    \\tool(name = "tc")
    \\node(name = "t", deps = [":b"] + select({"//cfg:is_linux": [":a"], "DEFAULT": []}), exec_deps = [":e"], toolchain = ":tc",
    \\     tests = [":b"], target_compatible_with = ["//cfg:linux_os"])
    \\
;

const files = [_][2][]const u8{
    .{ "pkg/RULES", build },
    .{ "pkg/a.txt", "a" },
    .{ "pkg/sub/RULES", "node(name = \"s\", deps = [\"//pkg:a\"])\n" },
    .{ "pkg/sub/RULES.defaults", "set_modifiers([\"root//cfg:linux_os\"])\n" },
    .{ "pkg/readme.txt", "r" },
    .{ "loose/x.txt", "x" },
};

/// What `uquery` gave for `argv` over `files` and the graph `over`: `exit N\n`, then `out:\n...`, then `err:\n...`.
fn run(a: Allocator, fs: []const [2][]const u8, argv: []const []const u8, over: uquery.Over) ![]const u8 {
    var repo = try kit.Repo.init(a, fs, kit.rules_src);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = try uquery.runIn(a, .{ .gpa = a, .out = &out.writer, .err = &err.writer, .tree = repo.mem.tree() }, argv, over);
    return std.fmt.allocPrint(a, "exit {d}\nout:\n{s}err:\n{s}", .{ code, out.written(), err.written() });
}

/// Expects `uquery` over `fs` with `argv` to give `want` over the graph in memory and over the stored graph.
fn expectBoth(fs: []const [2][]const u8, argv: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    for ([_]uquery.Over{ .memory, .stored }) |over| try t.expectEqualStrings(want, try run(arena.allocator(), fs, argv, over));
}

/// `expectBoth`, and, with allocations refused as `kit.sweepRuns` refuses them, to fail with `error.OutOfMemory`, refuse (exit 1) or give
/// `want`, over either graph.
fn expectSwept(fs: []const [2][]const u8, argv: []const []const u8, want: []const u8) !void {
    const Run = struct {
        fs: []const [2][]const u8,
        argv: []const []const u8,
        want: []const u8,
        fn run(r: @This(), a: Allocator, refused: bool) !void {
            for ([_]uquery.Over{ .memory, .stored }) |over| {
                const got = run_(a, r.fs, r.argv, over) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
                if (!refused) try t.expectEqualStrings(r.want, got) else if (!std.mem.eql(u8, got, r.want)) try t.expect(std.mem.startsWith(u8, got, "exit 1\n"));
            }
        }
    };
    try kit.sweepRuns(Run{ .fs = fs, .argv = argv, .want = want }, Run.run);
}

const run_ = run;

test "uquery: a query's targets one to a line, the same over the graph in memory and the stored graph" {
    try expectSwept(&files, &.{"deps(//pkg:b)"}, "exit 0\nout:\nroot//pkg:a\nroot//pkg:b\nerr:\n");
    try expectBoth(&files, &.{"set(//pkg:t //pkg:a)"}, "exit 0\nout:\nroot//pkg:t\nroot//pkg:a\nerr:\n");
    try expectBoth(&files, &.{"inputs(//pkg:a)"}, "exit 0\nout:\npkg/a.txt\nerr:\n");
    try expectBoth(&files, &.{"buildfile(//pkg:a)"}, "exit 0\nout:\npkg/RULES\nerr:\n");
}

test "uquery: every kind of dependency of an unconfigured target, a select's every branch among them" {
    try expectBoth(&files, &.{"deps(//pkg:t, 1) - //pkg:t"}, "exit 0\nout:\nroot//pkg:b\nroot//pkg:a\nroot//pkg:e\nroot//pkg:tc\nerr:\n");
    try expectBoth(&files, &.{"exec_deps(//pkg:t)"}, "exit 0\nout:\nroot//pkg:e\nerr:\n");
    try expectBoth(&files, &.{"toolchain_deps(//pkg:t)"}, "exit 0\nout:\nroot//pkg:tc\nerr:\n");
    try expectBoth(&files, &.{"target_deps(//pkg:t)"}, "exit 0\nout:\nroot//pkg:b\nroot//pkg:a\nerr:\n");
    try expectBoth(&files, &.{"configuration_deps(//pkg:t)"}, "exit 0\nout:\nroot//cfg:linux_os\nroot//cfg:is_linux\nerr:\n");
    try expectBoth(&files, &.{"testsof(//pkg:t)"}, "exit 0\nout:\nroot//pkg:b\nerr:\n");
    try expectBoth(&files, &.{"kind(tool, //pkg:)"}, "exit 0\nout:\nroot//pkg:tc\nerr:\n");
}

test "uquery: rdeps reads the parents among the packages its universe evaluated, owner the targets whose inputs hold a file" {
    try expectSwept(&files, &.{"rdeps(//pkg/..., //pkg:a)"}, "exit 0\nout:\nroot//pkg:a\nroot//pkg:b\nroot//pkg:t\nroot//pkg/sub:s\nerr:\n");
    try expectBoth(&files, &.{"owner(pkg/a.txt)"}, "exit 0\nout:\nroot//pkg:a\nerr:\n");
    // A file below no build file has no owner; a file of a package no target reads has none either.
    try expectBoth(&files, &.{"owner(loose/x.txt)"}, "exit 0\nout:\nerr:\n");
    try expectBoth(&files, &.{"owner(pkg/readme.txt)"}, "exit 0\nout:\nerr:\n");
}

test "uquery: a recursive pattern names the packages at or below its directory sorted by path; a directory that is none is refused" {
    try expectSwept(&files, &.{"//pkg/..."}, "exit 0\nout:\nroot//pkg:a\nroot//pkg:b\nroot//pkg:e\nroot//pkg:tc\nroot//pkg:t\nroot//pkg/sub:s\nerr:\n");
    try expectBoth(&files, &.{"//pkg/sub:"}, "exit 0\nout:\nroot//pkg/sub:s\nerr:\n");
    try expectBoth(&files, &.{"//nowhere/..."}, "exit 1\nout:\nerr:\nError parsing target pattern `//nowhere/...`: Directory `root//nowhere` does not exist\n");
    try expectBoth(&files, &.{"//pkg/readme.txt/..."}, "exit 1\nout:\nerr:\nError parsing target pattern `//pkg/readme.txt/...`: Path `root//pkg/readme.txt` is `file`, not a directory\n");
}

test "uquery: an unknown target is Buck2's message, and a build file that fails to evaluate fails the query with the evaluator's" {
    try expectBoth(&files, &.{"//pkg:nope"}, "exit 1\nout:\nerr:\nUnknown target `nope` from package `root//pkg`.\n");
    const bad = [_][2][]const u8{ .{ "pkg/RULES", "node(name = \"a\")\nfail(\"no\")\n" }, .{ "ok/RULES", "node(name = \"o\")\n" } };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const memory = try run(a, &bad, &.{"//ok: + //pkg:a"}, .memory);
    try t.expect(std.mem.startsWith(u8, memory, "exit 1\nout:\nerr:\nError evaluating build file: "));
    // The stored graph has nothing for a package that failed: the run answers what the run in memory answered.
    try t.expectEqualStrings(memory, try run(a, &bad, &.{"//ok: + //pkg:a"}, .stored));
}

test "uquery: --json, --dot, --dot-compact and --output-format, the last given winning" {
    try expectBoth(&files, &.{ "deps(//pkg:b)", "--json" }, "exit 0\nout:\n[\n  \"root//pkg:a\",\n  \"root//pkg:b\"\n]\nerr:\n");
    try expectBoth(&files, &.{ "--output-format", "json", "//pkg:a" }, "exit 0\nout:\n[\n  \"root//pkg:a\"\n]\nerr:\n");
    const dot = "exit 0\nout:\ndigraph result_graph {\n  \"root//pkg:a\" [style=filled,color=\"#DFECDF\"];\n  \"root//pkg:b\" [style=filled,color=\"#DFECDF\"];\n  \"root//pkg:b\" -> \"root//pkg:a\";\n}\nerr:\n";
    try expectBoth(&files, &.{ "deps(//pkg:b)", "--dot" }, dot);
    try expectBoth(&files, &.{ "deps(//pkg:b)", "--json", "--output-format=dot" }, dot);
    const compact = "exit 0\nout:\ndigraph result_graph {\n  1 [style=filled,color=\"#DFECDF\",label=\"root//pkg:a\"];\n  2 [style=filled,color=\"#DFECDF\",label=\"root//pkg:b\"];\n  2 -> 1;\n}\nerr:\n";
    try expectBoth(&files, &.{ "deps(//pkg:b)", "--dot-compact" }, compact);
    try expectBoth(&files, &.{ "deps(//pkg:b)", "--output-format=dot_compact" }, compact);
}

test "uquery: -a, -A and -B select the attributes of each target, as JSON, the same over either graph" {
    try expectSwept(&files, &.{ "//pkg:t", "-a", "buck.type", "--output-attribute=buck.configuration_deps", "-a=buck.tree_modifiers" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:t": {
        \\    "buck.type": "node",
        \\    "buck.configuration_deps": [
        \\      "root//cfg:linux_os",
        \\      "root//cfg:is_linux"
        \\    ],
        \\    "buck.tree_modifiers": null
        \\  }
        \\}
        \\err:
        \\
    );
    try expectBoth(&files, &.{ "//pkg/sub:s", "--output-attribute", "buck.tree_modifiers|buck.package" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg/sub:s": {
        \\    "buck.package": "root//pkg/sub:RULES",
        \\    "buck.tree_modifiers": [
        \\      "root//cfg:linux_os"
        \\    ]
        \\  }
        \\}
        \\err:
        \\
    );
    try expectBoth(&files, &.{ "//pkg:e", "-B" }, "exit 0\nout:\n{\n  \"root//pkg:e\": {\n    \"buck.type\": \"node\",\n    \"buck.package\": \"root//pkg:RULES\"\n  }\n}\nerr:\n");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "-A", "--output-all-attributes" }) |flag| {
        const memory = try run(a, &files, &.{ "//pkg:t", flag }, .memory);
        try t.expectEqualStrings(memory, try run(a, &files, &.{ "//pkg:t", flag }, .stored));
        for ([_][]const u8{ "\"buck.deps\": [", "\"exec_deps\": [", "\"tests\": [", "\"srcs\": []" }) |part| try t.expect(std.mem.indexOf(u8, memory, part) != null);
    }
    try expectBoth(&files, &.{ "//pkg:e", "--output-basic-attributes" }, "exit 0\nout:\n{\n  \"root//pkg:e\": {\n    \"buck.type\": \"node\",\n    \"buck.package\": \"root//pkg:RULES\"\n  }\n}\nerr:\n");
}

test "uquery: an output the writer refuses fails the query in the class of the output" {
    try expectBoth(&files, &.{ "inputs(//pkg:a)", "-a", "name" }, "exit 1\nout:\nerr:\nquery result was a set of files and one or more --output-attribute was requested, but files have not attributes\n");
    try expectBoth(&files, &.{ "//pkg:a", "-a", "(" }, "exit 1\nout:\nerr:\nregex parse error in `(`: unclosed group\n");
}

test "uquery: %s makes one query of each argument, their results merged, each target or file once" {
    try expectSwept(&files, &.{ "deps(%s)", "//pkg:b", "//pkg:a", "//pkg:e" }, "exit 0\nout:\nroot//pkg:a\nroot//pkg:b\nroot//pkg:e\nerr:\n");
    try expectBoth(&files, &.{ "inputs(%s)", "//pkg:a", "//pkg:b" }, "exit 0\nout:\npkg/a.txt\nerr:\n");
    try expectBoth(&files, &.{ "%s", "inputs(//pkg:a)", "//pkg:a" }, "exit 1\nout:\nerr:\ncan only merge results of one kind\n");
    try expectBoth(&files, &.{ "%s", "//pkg:a", "inputs(//pkg:a)" }, "exit 1\nout:\nerr:\ncan only merge results of one kind\n");
    try expectBoth(&files, &.{ "%s", "//pkg:a", "//pkg:nope" }, "exit 1\nout:\nerr:\nUnknown target `nope` from package `root//pkg`.\n");
    // With attributes the merged targets' attributes are printed.
    try expectBoth(&files, &.{ "%s", "//pkg:a", "//pkg:e", "-a", "name" }, "exit 0\nout:\n{\n  \"root//pkg:a\": {\n    \"name\": \"a\"\n  },\n  \"root//pkg:e\": {\n    \"name\": \"e\"\n  }\n}\nerr:\n");
}

test "uquery: %Ss is one query of set(ARG ...); with no argument a query is taken as written, `%s` and all" {
    try expectBoth(&files, &.{ "deps(%Ss, 0)", "//pkg:e", "//pkg:a" }, "exit 0\nout:\nroot//pkg:e\nroot//pkg:a\nerr:\n");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "deps(%s)", "deps(%Ss)" }) |q| {
        const memory = try run(a, &files, &.{q}, .memory);
        try t.expect(std.mem.startsWith(u8, memory, "exit 1\nout:\nerr:\n"));
        try t.expectEqualStrings(memory, try run(a, &files, &.{q}, .stored));
    }
}

test "uquery: a multi-query with --json is an object from each argument to its result, or to the error of one that failed" {
    try expectSwept(&files, &.{ "deps(%s)", "--json", "//pkg:b", "inputs(//pkg:a)" },
        \\exit 0
        \\out:
        \\{
        \\  "//pkg:b": [
        \\    "root//pkg:a",
        \\    "root//pkg:b"
        \\  ],
        \\  "inputs(//pkg:a)": [
        \\    "pkg/a.txt"
        \\  ]
        \\}
        \\err:
        \\
    );
    try expectBoth(&files, &.{ "%s", "--json", "//pkg:nope", "//pkg:a" },
        \\exit 1
        \\out:
        \\{
        \\  "//pkg:nope": {
        \\    "$error": "Unknown target `nope` from package `root//pkg`."
        \\  },
        \\  "//pkg:a": [
        \\    "root//pkg:a"
        \\  ]
        \\}
        \\err:
        \\Unknown target `nope` from package `root//pkg`.
        \\
    );
}

test "uquery: every misuse is refused with its message and the usage text, exit 2" {
    const usage = uquery.usage_text;
    try expectBoth(&files, &.{}, "exit 2\nout:\nerr:\ngive a query\n" ++ usage);
    try expectBoth(&files, &.{"--json"}, "exit 2\nout:\nerr:\ngive a query\n" ++ usage);
    try expectBoth(&files, &.{ "//pkg:a", "--nonesuch" }, "exit 2\nout:\nerr:\nunknown flag --nonesuch\n" ++ usage);
    try expectBoth(&files, &.{ "//pkg:a", "-a" }, "exit 2\nout:\nerr:\nno value for -a\n" ++ usage);
    try expectBoth(&files, &.{ "//pkg:a", "--output-format" }, "exit 2\nout:\nerr:\nno value for --output-format\n" ++ usage);
    try expectBoth(&files, &.{ "//pkg:a", "--output-format=starlark" }, "exit 2\nout:\nerr:\n--output-format starlark is not supported: json, dot or dot_compact\n" ++ usage);
    try expectBoth(&files, &.{ "//pkg:a", "--output-format", "lines" }, "exit 2\nout:\nerr:\n--output-format lines is not supported: json, dot or dot_compact\n" ++ usage);
    // A flag that only begins with a value flag's name is no value flag.
    try expectBoth(&files, &.{ "//pkg:a", "-ab" }, "exit 2\nout:\nerr:\nunknown flag -ab\n" ++ usage);
    try expectBoth(&files, &.{ "//pkg:a", "//pkg:b" }, "exit 2\nout:\nerr:\nquery arguments were given, but the query has no `%s` or `%Ss`\n" ++ usage);
}

test "uquery: a query that fails prints its chain, and a query that does not parse says where" {
    try expectBoth(&files, &.{"nonesuch(//pkg:a)"}, "exit 1\nout:\nerr:\nunknown function `nonesuch`:\n    nonesuch(//pkg:a)\n    ^" ++ "-" ** 15 ++ "^\n\n");
}

/// The command over a repository whose RULES.toml is `rules_text` (none when null), its exit code and its error stream.
fn runOver(a: Allocator, rules_text: ?[]const u8) !struct { code: u8, err: []const u8 } {
    var mem = try @import("tree").MemTree.init(a);
    if (rules_text) |x| try mem.addFile("RULES.toml", x);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = try uquery.runIn(a, .{ .gpa = a, .out = &out.writer, .err = &err.writer, .tree = mem.tree() }, &.{"//pkg:a"}, .memory);
    return .{ .code = code, .err = err.written() };
}

test "uquery: a RULES.toml that cannot be read, parsed or turned into a resolver is refused with the reason, exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const missing = try runOver(a, null);
    try t.expectEqual(@as(u8, 1), missing.code);
    try t.expect(std.mem.startsWith(u8, missing.err, "cannot read RULES.toml: "));
    const garbled = try runOver(a, "= =\n");
    try t.expectEqual(@as(u8, 1), garbled.code);
    try t.expect(garbled.err.len > 0);
    const glob = try runOver(a, "ignore = [\"a/{b\"]\n[cells]\nroot = \".\"\n");
    try t.expectEqual(@as(u8, 1), glob.code);
    try t.expect(std.mem.indexOf(u8, glob.err, "a `{` with no `}`") != null);
}

test "uquery: a directory the repository cannot list fails a recursive pattern and an owner with the reason" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var failing: kit.ListFails = .{ .inner = repo.mem.tree() };
    for ([_][]const u8{ "//pkg/...", "owner(pkg/a.txt)" }) |q| {
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        const code = try uquery.runIn(a, .{ .gpa = a, .out = &out.writer, .err = &err.writer, .tree = failing.asTree() }, &.{q}, .memory);
        try t.expectEqual(@as(u8, 1), code);
        try t.expect(std.mem.startsWith(u8, err.written(), "cannot list `"));
    }
}

test "uquery: run frees what it took, and a writer that fails ends the run with the reason, exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r = try kit.Repo.init(a, &files, kit.rules_src);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 0), uquery.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .tree = r.mem.tree() }, &.{"deps(//pkg:b)"}, .stored));
    try t.expectEqualStrings("root//pkg:a\nroot//pkg:b\n", out.written());
    var none: [0]u8 = .{};
    var refusing = kit.failingWriter(&none);
    var err2: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 1), uquery.run(.{ .gpa = t.allocator, .out = &refusing, .err = &err2.writer, .tree = r.mem.tree() }, &.{"//pkg:a"}, .memory));
    try t.expectEqualStrings("cannot evaluate the query: WriteFailed\n", err2.written());
    // A multi-query's --json writes through the same writer.
    var err3: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 1), uquery.run(.{ .gpa = t.allocator, .out = &refusing, .err = &err3.writer, .tree = r.mem.tree() }, &.{ "%s", "--json", "//pkg:a" }, .memory));
    try t.expectEqualStrings("cannot evaluate the query: WriteFailed\n", err3.written());
    // An error stream that cannot be written to changes nothing of the exit code.
    try t.expectEqual(@as(u8, 2), uquery.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &refusing, .tree = r.mem.tree() }, &.{}, .memory));
}
