//! The command `uquery QUERY` (uquery.zig) over a tree, through `TreeGraph` (tree_graph.zig) and the nodes of unconfigured.zig: each
//! answer the same over the graph in memory and over the stored graph, its output forms and flags, the multi-query, and each refusal.

const std = @import("std");
const Allocator = std.mem.Allocator;
const kit = @import("kit_test.zig");
const cquery = @import("cquery.zig");
const uquery = cquery.uquery;
const config = @import("config");
const query = @import("query");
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

/// The error chain the evaluator prints for `expr`, a whole query that failed with `message`: the expression, a caret line under it, a
/// blank line and the message.
inline fn chain(comptime expr: []const u8, comptime message: []const u8) []const u8 {
    return "Error evaluating expression:\n    " ++ expr ++ "\n    ^" ++ "-" ** (expr.len - 2) ++ "^\n\n" ++ message ++ "\n";
}

/// Expects `uquery` over `fs` with `argv` to exit 0 over either graph, printing the targets `want` in any order (`want` sorted, one to a
/// line): what the traversal's order is, engine/query's tests hold.
fn expectMembers(fs: []const [2][]const u8, argv: []const []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_]uquery.Over{ .memory, .stored }) |over| {
        const got = try run(a, fs, argv, over);
        try t.expect(std.mem.startsWith(u8, got, "exit 0\nout:\n"));
        const end = std.mem.indexOf(u8, got, "err:\n").?;
        try t.expectEqualStrings("err:\n", got[end..]);
        var lines: std.ArrayList([]const u8) = .empty;
        var it = std.mem.tokenizeScalar(u8, got["exit 0\nout:\n".len..end], '\n');
        while (it.next()) |l| try lines.append(a, l);
        std.mem.sort([]const u8, lines.items, {}, struct {
            fn less(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.less);
        var joined: std.ArrayList(u8) = .empty;
        for (lines.items) |l| {
            try joined.appendSlice(a, l);
            try joined.append(a, '\n');
        }
        try t.expectEqualStrings(want, joined.items);
    }
}

test "uquery: a query's targets one to a line, the same over the graph in memory and the stored graph" {
    try expectSwept(&files, &.{"deps(//pkg:b)"}, "exit 0\nout:\nroot//pkg:a\nroot//pkg:b\nerr:\n");
    try expectBoth(&files, &.{"set(//pkg:t //pkg:a)"}, "exit 0\nout:\nroot//pkg:t\nroot//pkg:a\nerr:\n");
    try expectBoth(&files, &.{"inputs(//pkg:a)"}, "exit 0\nout:\npkg/a.txt\nerr:\n");
    try expectBoth(&files, &.{"buildfile(//pkg:a)"}, "exit 0\nout:\npkg/RULES\nerr:\n");
}

test "uquery: every kind of dependency of an unconfigured target, a select's every branch among them" {
    // The kinds are the filters of deps()'s third argument, each read on the target being traversed.
    try expectMembers(&files, &.{"deps(//pkg:t, 1, target_deps())"}, "root//pkg:a\nroot//pkg:b\nroot//pkg:t\n");
    try expectMembers(&files, &.{"deps(//pkg:t, 1, exec_deps())"}, "root//pkg:e\nroot//pkg:t\n");
    try expectMembers(&files, &.{"deps(//pkg:t, 1, toolchain_deps())"}, "root//pkg:t\nroot//pkg:tc\n");
    try expectMembers(&files, &.{"deps(//pkg:t, 1, configuration_deps())"}, "root//cfg:is_linux\nroot//cfg:linux_os\nroot//pkg:t\n");
    try expectBoth(&files, &.{"testsof(//pkg:t)"}, "exit 0\nout:\nroot//pkg:b\nerr:\n");
    try expectBoth(&files, &.{"kind(tool, //pkg:)"}, "exit 0\nout:\nroot//pkg:tc\nerr:\n");
}

test "uquery: rdeps reads the parents among the packages its universe evaluated, owner the targets whose inputs hold a file" {
    try expectSwept(&files, &.{"rdeps(//pkg/..., //pkg:a)"}, "exit 0\nout:\nroot//pkg/sub:s\nroot//pkg:t\nroot//pkg:b\nroot//pkg:a\nerr:\n");
    try expectBoth(&files, &.{"owner(pkg/a.txt)"}, "exit 0\nout:\nroot//pkg:a\nerr:\n");
    // A file below no build file has no owner; a file of a package no target reads has none either.
    try expectBoth(&files, &.{"owner(loose/x.txt)"}, "exit 0\nout:\nerr:\n");
    try expectBoth(&files, &.{"owner(pkg/readme.txt)"}, "exit 0\nout:\nerr:\n");
}

test "uquery: a recursive pattern names the packages at or below its directory sorted by path; a directory that is none is refused" {
    try expectSwept(&files, &.{"//pkg/..."}, "exit 0\nout:\nroot//pkg:a\nroot//pkg:b\nroot//pkg:e\nroot//pkg:tc\nroot//pkg:t\nroot//pkg/sub:s\nerr:\n");
    try expectBoth(&files, &.{"//pkg/sub:"}, "exit 0\nout:\nroot//pkg/sub:s\nerr:\n");
    try expectBoth(&files, &.{"//nowhere/..."}, "exit 1\nout:\nerr:\n" ++ chain("//nowhere/...", "Directory `root//nowhere` does not exist"));
    try expectBoth(&files, &.{"//pkg/readme.txt/..."}, "exit 1\nout:\nerr:\n" ++ chain("//pkg/readme.txt/...", "Path `root//pkg/readme.txt` is `file`, not a directory"));
}

test "uquery: an unknown target is Buck2's message, and a build file that fails to evaluate fails the query with the evaluator's" {
    try expectBoth(&files, &.{"//pkg:nope"}, "exit 1\nout:\nerr:\n" ++ chain("//pkg:nope", "Unknown target `nope` from package `root//pkg`."));
    const bad = [_][2][]const u8{ .{ "pkg/RULES", "node(name = \"a\")\nfail(\"no\")\n" }, .{ "ok/RULES", "node(name = \"o\")\n" } };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const memory = try run(a, &bad, &.{"//ok: + //pkg:a"}, .memory);
    try t.expect(std.mem.startsWith(u8, memory, "exit 1\nout:\nerr:\nError evaluating expression:\n"));
    try t.expect(std.mem.indexOf(u8, memory, "\nError evaluating build file: ") != null);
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
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // -B is the rule type, the package and the attributes a user can set, as Buck2's --output-basic-attributes; none of the other
    // special attributes.
    const basic = try run(a, &files, &.{ "//pkg:e", "-B" }, .memory);
    try t.expect(std.mem.startsWith(u8, basic, "exit 0\nout:\n{\n  \"root//pkg:e\": {\n    \"buck.type\": \"node\",\n    \"buck.package\": \"root//pkg:RULES\",\n    \"name\": \"e\",\n"));
    try t.expect(std.mem.indexOf(u8, basic, "\"srcs\": []") != null);
    try t.expect(std.mem.indexOf(u8, basic, "buck.deps") == null);
    try expectBoth(&files, &.{ "//pkg:e", "--output-basic-attributes" }, basic);
    try expectBoth(&files, &.{ "//pkg:e", "-B" }, basic);
    for ([_][]const u8{ "-A", "--output-all-attributes" }) |flag| {
        const memory = try run(a, &files, &.{ "//pkg:t", flag }, .memory);
        try t.expectEqualStrings(memory, try run(a, &files, &.{ "//pkg:t", flag }, .stored));
        for ([_][]const u8{ "\"buck.deps\": [", "\"exec_deps\": [", "\"tests\": [", "\"srcs\": []" }) |part| try t.expect(std.mem.indexOf(u8, memory, part) != null);
    }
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
    try expectBoth(&files, &.{ "%s", "//pkg:a", "//pkg:nope" }, "exit 1\nout:\nerr:\n" ++ chain("//pkg:nope", "Unknown target `nope` from package `root//pkg`."));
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
    try expectSwept(&files, &.{ "%s", "--json", "deps(//pkg:b)", "inputs(//pkg:a)" },
        \\exit 0
        \\out:
        \\{
        \\  "deps(//pkg:b)": [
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
    // The error is the chain the run prints, its messages joined by a newline.
    try expectBoth(&files, &.{ "%s", "--json", "//pkg:nope", "//pkg:a" }, "exit 1\nout:\n{\n  \"//pkg:nope\": {\n" ++
        "    \"$error\": \"Error evaluating expression:\\n    //pkg:nope\\n    ^--------^\\n\\nUnknown target `nope` from package `root//pkg`.\"\n" ++
        "  },\n  \"//pkg:a\": [\n    \"root//pkg:a\"\n  ]\n}\nerr:\n" ++ chain("//pkg:nope", "Unknown target `nope` from package `root//pkg`."));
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
        try t.expect(std.mem.indexOf(u8, err.written(), "the directory cannot be listed") != null);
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

test "uquery: a package's modifiers are buck.tree_modifiers, a string as itself and any other value as its type's name" {
    const mods = [_][2][]const u8{
        .{ "listed/RULES", "node(name = \"l\")\n" },
        .{ "listed/RULES.defaults", "set_modifiers([\"root//cfg:linux_os\", {\"k\": \"v\"}])\n" },
        .{ "bare/RULES", "node(name = \"b\")\n" },
        .{ "bare/RULES.defaults", "set_modifiers(\"root//cfg:macos_os\")\n" },
        .{ "none/RULES", "node(name = \"n\")\n" },
    };
    try expectSwept(&mods, &.{ "//bare:b + //listed:l + //none:n", "-a", "buck.tree_modifiers" },
        \\exit 0
        \\out:
        \\{
        \\  "root//bare:b": {
        \\    "buck.tree_modifiers": "root//cfg:macos_os"
        \\  },
        \\  "root//listed:l": {
        \\    "buck.tree_modifiers": [
        \\      "root//cfg:linux_os",
        \\      "dict"
        \\    ]
        \\  },
        \\  "root//none:n": {
        \\    "buck.tree_modifiers": null
        \\  }
        \\}
        \\err:
        \\
    );
}

/// `expectSwept` with what the run over the graph in memory gives as `want`.
fn expectSweptSame(fs: []const [2][]const u8, argv: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try expectSwept(fs, argv, try run(arena.allocator(), fs, argv, .memory));
}

/// Two targets of the package `two` with a source in common; in `sel`, `e` has a select with no default, and `d` has selects with
/// defaults, one of them in a configuration attribute, whose labels count.
const more_files = files ++ [_][2][]const u8{
    .{ "two/RULES", "node(name = \"f\", srcs = [\"x.txt\", \"y.txt\"])\nnode(name = \"g\", srcs = [\"y.txt\", \"z.txt\"])\n" },
    .{ "two/x.txt", "x" },
    .{ "two/y.txt", "y" },
    .{ "two/z.txt", "z" },
    .{ "sel/RULES", "node(name = \"e\", deps = select({\"//cfg:is_macos\": []}))\n" ++
        "node(name = \"d\", deps = select({\"//cfg:is_linux\": [\":e\"], \"DEFAULT\": [\":e\"]}),\n" ++
        "     target_compatible_with = select({\"//cfg:is_linux\": [\"//cfg:linux_os\"], \"DEFAULT\": [\"//cfg:linux_os\"]}))\n" ++
        "node(name = \"m\", meta = {\"a\": [\"x\"] + select({\"//cfg:is_macos\": [\"y\"], \"DEFAULT\": []}), \"b\": select({\"//cfg:is_linux\": [\"z\"], \"DEFAULT\": []})})\n" },
};

test "uquery: the conditions of the selects that are values of a dict are configuration dependencies, in the order of the entries" {
    try expectSwept(&more_files, &.{ "//sel:m", "-a", "buck.configuration_deps" }, "exit 0\nout:\n{\n  \"root//sel:m\": {\n    \"buck.configuration_deps\": [\n      \"root//cfg:is_macos\",\n      \"root//cfg:is_linux\"\n    ]\n  }\n}\nerr:\n");
}

test "uquery: the files of a multi-query merged, each once in the order met; a select's conditions, and the labels of one in a configuration attribute, are configuration dependencies" {
    try expectSwept(&more_files, &.{ "inputs(%s)", "//two:f", "//two:g" }, "exit 0\nout:\ntwo/x.txt\ntwo/y.txt\ntwo/z.txt\nerr:\n");
    try expectSwept(&more_files, &.{ "//sel:d + //sel:e", "-a", "buck.configuration_deps" }, "exit 0\nout:\n{\n  \"root//sel:d\": {\n    \"buck.configuration_deps\": [\n      \"root//cfg:is_linux\",\n      \"root//cfg:linux_os\"\n    ]\n  },\n  \"root//sel:e\": {\n    \"buck.configuration_deps\": [\n      \"root//cfg:is_macos\"\n    ]\n  }\n}\nerr:\n");
}

/// A rule `cd` of an `attrs.configured_dep`: `//pkg:u` names `:b` built for the macOS platform, depends on `:a`, and names `:a` for the
/// Linux platform through a `one_of`.
const configured_dep_files = [_][2][]const u8{
    .{ "pkg/defs.bzl", "def _impl(ctx):\n    return [DefaultInfo()]\ncd = rule(impl = _impl, attrs = {\"pair\": attrs.configured_dep(), \"d\": attrs.list(attrs.dep(), default = []), \"o\": attrs.one_of(attrs.configured_dep(), attrs.string(), default = \"\")})\n" },
    .{ "pkg/RULES", "load(\":defs.bzl\", \"cd\")\nnode(name = \"a\")\nnode(name = \"b\")\ncd(name = \"u\", pair = (\":b\", \"//cfg:macos\"), d = [\":a\"], o = (\":a\", \"//cfg:linux\"))\n" },
};

test "uquery: a configured_dep's target is a dependency and its platform a configuration dependency, in a one_of too; its value is the pair, as Buck2 writes it" {
    try expectSwept(&configured_dep_files, &.{ "//pkg:u", "-a", "pair", "-a", "buck.deps", "-a", "buck.configuration_deps" },
        \\exit 0
        \\out:
        \\{
        \\  "root//pkg:u": {
        \\    "buck.configuration_deps": [
        \\      "root//cfg:linux",
        \\      "root//cfg:macos"
        \\    ],
        \\    "buck.deps": [
        \\      "root//pkg:a",
        \\      "root//pkg:b"
        \\    ],
        \\    "pair": [
        \\      "root//pkg:b",
        \\      "root//cfg:macos"
        \\    ]
        \\  }
        \\}
        \\err:
        \\
    );
    try expectMembers(&configured_dep_files, &.{"deps(//pkg:u, 1)"}, "root//pkg:a\nroot//pkg:b\nroot//pkg:u\n");
    try expectMembers(&configured_dep_files, &.{"deps(//pkg:u, 1, configuration_deps())"}, "root//cfg:linux\nroot//cfg:macos\nroot//pkg:u\n");
}

test "uquery: each allocation of each flag, refusal, multi-query and read of the tree can be refused, and the run is OutOfMemory or what it answers" {
    const argvs = [_][]const []const u8{
        &.{ "//pkg:e", "-A" },
        &.{ "//pkg:e", "-B" },
        &.{ "//pkg:a", "-a" },
        &.{ "//pkg:a", "--output-format=starlark" },
        &.{ "//pkg:a", "-x" },
        &.{ "deps(%Ss, 0)", "//pkg:e", "//pkg:a" },
        &.{ "%s", "//pkg:a", "//pkg:e", "//pkg:a" },
        &.{ "%s", "--json", "//pkg:nope", "//pkg:a" },
        &.{"//pkg:nope"},
        &.{"owner(pkg/a.txt)"},
        &.{"//pkg/sub:"},
        &.{"//nowhere/..."},
        &.{"//pkg/... + owner(pkg/a.txt)"},
    };
    for (argvs) |argv| try expectSweptSame(&files, argv);
}

test "uquery: each byte of the output can be the one the writer refuses, and the run ends with the reason, exit 1" {
    const argvs = [_][]const []const u8{
        &.{"deps(//pkg:b)"},
        &.{ "%s", "--json", "//pkg:nope", "//pkg:a" },
        &.{ "%s", "--json", "//pkg:a", "//pkg:b" },
    };
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var buffer: [512]u8 = undefined;
    for (argvs) |argv| {
        const whole = try run(a, &files, argv, .memory);
        const out_len = std.mem.indexOf(u8, whole, "err:\n").? - "exit 0\nout:\n".len;
        for (0..out_len + 1) |n| {
            var refusing = kit.failingWriter(buffer[0..n]);
            var err: std.Io.Writer.Allocating = .init(a);
            try t.expectEqual(@as(u8, 1), uquery.run(.{ .gpa = t.allocator, .out = &refusing, .err = &err.writer, .tree = repo.mem.tree() }, argv, .memory));
            try t.expectEqualStrings("cannot evaluate the query: WriteFailed\n", err.written());
        }
    }
}

test "uquery: an error stream that refuses at any byte changes nothing of a usage error's exit code" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var out: std.Io.Writer.Allocating = .init(a);
    var buffer: [256]u8 = undefined;
    for (0..("give a query\n" ++ uquery.usage_text).len + 1) |n| {
        var refusing = kit.failingWriter(buffer[0..n]);
        try t.expectEqual(@as(u8, 2), uquery.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &refusing, .tree = repo.mem.tree() }, &.{}, .memory));
    }
}

test "tree_graph: the view answers a target's node and dependencies, refuses a name its package lacks, and evaluates a package once; each allocation can be refused" {
    const Run = struct {
        fn run(_: @This(), a: Allocator, refused: bool) !void {
            var repo = kit.Repo.init(a, &files, kit.rules_src) catch |e| return if (e == error.Refused) error.OutOfMemory else e;
            var g = config.Graph.init(a, .{ .gpa = a, .rules = repo.rules, .resolver = repo.resolver, .repository = repo.mem.tree(), .natives = try cquery.command.buildFileNatives(a) });
            defer g.deinit();
            var tg = cquery.tree_graph.TreeGraph.init(a, &g, repo.mem.tree());
            const v = tg.view();
            var failure: query.graph.Failure = .{};
            const b: query.graph.Id = .{ .label = .{ .cell = "root", .package = "pkg", .name = "b" } };
            const deps = v.deps(a, b, &failure) catch |e| return if (e == error.QueryFailed) error.OutOfMemory else e;
            const n = v.node(a, b, &failure) catch |e| return if (e == error.QueryFailed) error.OutOfMemory else e;
            const nope: query.graph.Id = .{ .label = .{ .cell = "root", .package = "pkg", .name = "nope" } };
            if (v.node(a, nope, &failure)) |_| return error.TestExpectedRefusal else |e| if (e == error.OutOfMemory) return e;
            if (refused) return;
            try t.expectEqual(@as(usize, 1), deps.len);
            try t.expectEqualStrings("a", deps[0].label.name);
            try t.expectEqualStrings("node", n.rule_type);
            try t.expectEqualStrings("Unknown target `nope` from package `root//pkg`.", failure.chain[failure.chain.len - 1]);
            // The package was evaluated once, for all three reads.
            try t.expectEqual(@as(usize, 1), tg.packages.items.len);
            try t.expect(!tg.failed);
        }
    };
    try kit.sweepRuns(Run{}, Run.run);
}

test "uquery: a tree that runs out of memory reading RULES.toml, statting the directory of a recursive pattern or listing the repository ends the run with error.OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    for ([_]kit.Faulty.Op{ .read, .stat, .list }) |op| {
        var faulty: kit.Faulty = .{ .inner = repo.mem.tree(), .fails = op };
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        try t.expectError(error.OutOfMemory, uquery.runIn(a, .{ .gpa = a, .out = &out.writer, .err = &err.writer, .tree = faulty.asTree() }, &.{"//pkg/..."}, .memory));
        try t.expectEqualStrings("", out.written());
        try t.expectEqualStrings("", err.written());
    }
}

test "uquery: the tests of a target whose tests attribute is a select are none, the select's branches are not taken" {
    const fs = [_][2][]const u8{.{ "pkg/RULES", "node(name = \"b\")\n" ++
        "node(name = \"t\", tests = select({\"//cfg:is_linux\": [\":b\"], \"DEFAULT\": []}))\n" ++
        "node(name = \"u\", tests = [\":b\"])\n" }};
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("exit 0\nout:\nerr:\n", try run(a, &fs, &.{"testsof(//pkg:t)"}, .memory));
    try t.expectEqualStrings("exit 0\nout:\nroot//pkg:b\nerr:\n", try run(a, &fs, &.{"testsof(//pkg:u)"}, .memory));
}

test "tree_graph: the dependencies of a name its package lacks are refused by name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, &files, kit.rules_src);
    var g = config.Graph.init(a, .{ .gpa = a, .rules = repo.rules, .resolver = repo.resolver, .repository = repo.mem.tree(), .natives = try cquery.command.buildFileNatives(a) });
    defer g.deinit();
    var tg = cquery.tree_graph.TreeGraph.init(a, &g, repo.mem.tree());
    var failure: query.graph.Failure = .{};
    const nope: query.graph.Id = .{ .label = .{ .cell = "root", .package = "pkg", .name = "nope" } };
    try t.expectError(error.QueryFailed, tg.view().deps(a, nope, &failure));
    try t.expectEqualStrings("Unknown target `nope` from package `root//pkg`.", failure.chain[failure.chain.len - 1]);
}

test "uquery: a multi-query with --json and an attribute prints the merged targets' attributes, not an object of arguments" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const got = try run(a, &files, &.{ "%s", "--json", "//pkg:a", "//pkg:e", "-a", "name" }, .memory);
    try t.expect(std.mem.startsWith(u8, got, "exit 0\nout:\n{\n  \"root//pkg:a\": {"));
    try t.expect(std.mem.indexOf(u8, got, "\"name\": \"e\"") != null);
    try t.expect(std.mem.indexOf(u8, got, "\"//pkg:a\"") == null);
}

test "uquery: each allocation of a multi-query's attributes and dot output can be refused, and the run is OutOfMemory or what it answers" {
    const argvs = [_][]const []const u8{
        &.{ "%s", "--json", "//pkg:a", "//pkg:e", "-a", "name" },
        &.{ "%s", "//pkg:a", "//pkg:e", "--output-attribute=name" },
        &.{ "deps(%s)", "--dot-compact", "//pkg:b", "//pkg:e" },
        &.{ "deps(%Ss)", "--output-format", "dot", "//pkg:b", "//pkg:e" },
    };
    for (argvs) |argv| try expectSweptSame(&files, argv);
}
