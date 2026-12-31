//! The command `cquery EXPR` (command.zig): its output and its flags, the targets of a recursive pattern, each refusal, and `wants`, the
//! routing of a command line. Each want writes the configurations `{L}`, `{M}` and `{E}` (kit_test.zig).

const std = @import("std");
const kit = @import("kit_test.zig");
const cquery = @import("cquery.zig");
const t = std.testing;

const on_linux = kit.on_linux;
const on_macos = kit.on_macos;
const files = kit.buildFiles;
const select_build = kit.select_build;

test "cquery: a recursive pattern names the targets of the packages below the directory, by package, and RULES.toml's ignore leaves a directory out" {
    const fs = [_][2][]const u8{
        .{ "pkg/RULES", "node(name = \"a\")\n" },
        .{ "pkg/sub/RULES", "node(name = \"s\")\n" },
        .{ "pkg/skipped/RULES", "node(name = \"x\")\n" },
        .{ "pkg/readme.txt", "x" },
    };
    try kit.expectRun(&fs, &.{ "set(//pkg/...)", on_linux }, "exit 0\nout:\nroot//pkg:a ({L})\nroot//pkg/skipped:x ({L})\nroot//pkg/sub:s ({L})\nerr:\n");
    try kit.expectSweptWith(kit.rules_ignoring, &fs, &.{ "set(//pkg/...)", on_linux }, "exit 0\nout:\nroot//pkg:a ({L})\nroot//pkg/sub:s ({L})\nerr:\n");
    try kit.expectRun(&fs, &.{ "set(//pkg/sub/...)", on_linux }, "exit 0\nout:\nroot//pkg/sub:s ({L})\nerr:\n");
    // A directory that is none, and a file, are refused as Buck2 refuses them.
    try kit.expectEvery(&fs, &.{ "set(other//nowhere/...)", on_linux }, "exit 1\nout:\nerr:\nError parsing target pattern `other//nowhere/...`: Directory `other//nowhere` does not exist\n");
    try kit.expectEvery(&fs, &.{ "set(//pkg/readme.txt/...)", "--target-platforms", "macos" }, "exit 1\nout:\nerr:\nError parsing target pattern `//pkg/readme.txt/...`: Path `root//pkg/readme.txt` is `file`, not a directory\n");
}

test "cquery: a `!` entry of RULES.toml's ignore brings back a directory an earlier entry leaves out, and the others stay out" {
    const fs = [_][2][]const u8{
        .{ "pkg/RULES", "node(name = \"a\")\n" },
        .{ "pkg/sub/RULES", "node(name = \"s\")\n" },
        .{ "pkg/skipped/RULES", "node(name = \"x\")\n" },
    };
    const negated = "ignore = [\"pkg/*\", \"!pkg/sub\"]\n" ++ kit.rules_src;
    try kit.expectSweptWith(negated, &fs, &.{ "set(//pkg/...)", on_linux }, "exit 0\nout:\nroot//pkg:a ({L})\nroot//pkg/sub:s ({L})\nerr:\n");
    // Without the `!` entry, both directories are left out.
    try kit.expectSweptWith("ignore = [\"pkg/*\"]\n" ++ kit.rules_src, &fs, &.{ "set(//pkg/...)", on_linux }, "exit 0\nout:\nroot//pkg:a ({L})\nerr:\n");
}

test "cquery: --json is a JSON array of the configured labels" {
    const fs = files(select_build);
    try kit.expectSwept(&fs, &.{ "deps(//pkg:t)", on_linux, "--json" }, "exit 0\nout:\n[\n  \"root//pkg:a ({L})\",\n  \"root//pkg:t ({L})\"\n]\nerr:\n");
    try kit.expectRun(&fs, &.{ "--json", "set()", "--target-universe", "//pkg:t", on_linux }, "exit 0\nout:\n[]\nerr:\n");
}

test "cquery: an unknown target, a bad pattern and a bad platform are refused with the reason" {
    const fs = files(select_build);
    try kit.expectRun(&fs, &.{ "set(//pkg:nope)", on_linux }, "exit 1\nout:\nerr:\nUnknown target `nope` from package `root//pkg`.\n");
    try kit.expectEveryPrefix(&fs, &.{ "set(//pkg:a)", "--target-platforms", "nowhere//:x" }, "exit 1\nout:\nerr:\n--target-platforms `nowhere//:x`: ");
}

test "cquery: a query that fails prints its error chain, one message to a line, and exits 1" {
    const fs = files(select_build);
    try kit.expectRun(&fs, &.{ "nonesuch(//pkg:a)", on_linux }, "exit 1\nout:\nerr:\nunknown function `nonesuch`:\n    nonesuch(//pkg:a)\n    ^" ++ "-" ** 15 ++ "^\n\n");
    // A query that does not parse says where.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.run(arena.allocator(), &fs, &.{ "deps(//pkg:a", on_linux });
    try t.expect(std.mem.startsWith(u8, got, "exit 1\nout:\nerr:\ncannot parse the query at byte "));
}

test "cquery: -a, more than one query, and a bad command line are refused" {
    const fs = files(select_build);
    try kit.expectSwept(&fs, &.{ "set(//pkg:a)", "-a", "deps" }, "exit 1\nout:\nerr:\ncquery: -a/--output-attribute with a query expression is not supported\n");
    try kit.expectRun(&fs, &.{ "set(//pkg:a)", "--output-attribute=deps" }, "exit 1\nout:\nerr:\ncquery: -a/--output-attribute with a query expression is not supported\n");
    try kit.expectSwept(&fs, &.{ "deps(%s)", "//pkg:a", "//pkg:b" }, "exit 1\nout:\nerr:\ncquery: more than one query argument (the multi-query `%s`) is not supported\n");
    const usage = "usage: cquery EXPR [--target-platforms PLATFORM] [--target-universe PATTERN[,PATTERN]...] [--json]\n";
    try kit.expectSwept(&fs, &.{}, "exit 2\nout:\nerr:\ngive a query expression\n" ++ usage);
    try kit.expectSwept(&fs, &.{ "set(//pkg:a)", "--nonesuch" }, "exit 2\nout:\nerr:\nunknown flag --nonesuch\n" ++ usage);
    try kit.expectSwept(&fs, &.{ "set(//pkg:a)", "--json=1" }, "exit 2\nout:\nerr:\nunknown flag --json=1\n" ++ usage);
    try kit.expectSwept(&fs, &.{ "set(//pkg:a)", "--target-platforms" }, "exit 2\nout:\nerr:\nno value for --target-platforms\n" ++ usage);
    try kit.expectSwept(&fs, &.{ "set(//pkg:a)", on_linux, on_macos }, "exit 2\nout:\nerr:\n--target-platforms given twice\n" ++ usage);
    try kit.expectSwept(&fs, &.{ "set(//pkg:a)", "--target-universe=//pkg:a", "--target-universe", "//pkg:b" }, "exit 2\nout:\nerr:\n--target-universe given twice\n" ++ usage);
}

test "cquery: wants says an expression, --target-universe or --json is this command's and a pattern list is engine/config's" {
    try t.expect(cquery.command.wants(&.{"deps(//a:b)"}));
    try t.expect(cquery.command.wants(&.{ "//a:b + //a:c", "--target-platforms", "//cfg:linux" }));
    try t.expect(cquery.command.wants(&.{ "--target-platforms=//cfg:linux", "'//a:b'" }));
    try t.expect(cquery.command.wants(&.{ "//a:b", "--target-universe", "//a:c" }));
    try t.expect(cquery.command.wants(&.{ "//a:b", "--target-universe=//a:c" }));
    try t.expect(cquery.command.wants(&.{ "//a:b", "--json" }));
    // A flag's value is not a positional argument.
    try t.expect(!cquery.command.wants(&.{ "//a:b", "--target-platforms", "set(x)" }));
    try t.expect(!cquery.command.wants(&.{ "//a:b", "-a", "deps(x)" }));
    try t.expect(!cquery.command.wants(&.{ "//a:b", "--output-attribute=deps(x)" }));
    // One target pattern word, several, and none are engine/config's.
    try t.expect(!cquery.command.wants(&.{"//a:b"}));
    try t.expect(!cquery.command.wants(&.{"//a/b:c"}));
    try t.expect(!cquery.command.wants(&.{ "//a:b", "//a:c" }));
    try t.expect(!cquery.command.wants(&.{ "deps(//a:b)", "//a:c" }));
    try t.expect(!cquery.command.wants(&.{}));
    // A recursive pattern is an expression: engine/config's `cquery` does not take one.
    try t.expect(cquery.command.wants(&.{"//a/..."}));
    try t.expect(cquery.command.wants(&.{ "//...", "--target-platforms=//cfg:linux" }));
    try t.expect(!cquery.command.wants(&.{ "//a/...", "//a:b" }));
    // An unknown flag takes no value; an empty argument is an expression, which does not parse.
    try t.expect(!cquery.command.wants(&.{ "--nonesuch", "//a:b" }));
    try t.expect(cquery.command.wants(&.{ "--nonesuch", "deps(//a:b)" }));
    try t.expect(cquery.command.wants(&.{""}));
}

fn expectMessage(rules_text: []const u8, files_in: []const [2][]const u8, argv: []const []const u8, starts: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.runWith(arena.allocator(), rules_text, files_in, argv);
    try t.expect(std.mem.startsWith(u8, got, starts));
    try t.expect(got.len > starts.len);
}

/// The command over a repository whose RULES.toml is `rules_text` (not loaded by the kit), its exit code and its error stream.
fn runOver(a: std.mem.Allocator, rules_text: ?[]const u8) !struct { code: u8, err: []const u8 } {
    var mem = try @import("tree").MemTree.init(a);
    if (rules_text) |x| try mem.addFile("RULES.toml", x);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    const code = try kit.runTree(a, mem.tree(), &out.writer, &err.writer, &.{"set(//pkg:a)"});
    return .{ .code = code, .err = err.written() };
}

test "cquery: a RULES.toml that cannot be read, parsed or turned into a resolver is refused with the reason, exit 1" {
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

test "cquery: a pattern that is no pattern is refused as Buck2 refuses it" {
    const fs = files(select_build);
    try kit.expectSwept(&fs, &.{ "set(//pkg:a)", "--target-universe=//pkg:a,//pkg:a", on_linux }, "exit 0\nout:\nroot//pkg:a ({L})\nerr:\n");
    try kit.expectEveryPrefix(&fs, &.{ "set(//pkg:a)", "--target-universe=:::", on_linux }, "exit 1\nout:\nerr:\nError parsing target pattern `:::`: ");
}

test "cquery: a directory the repository cannot list is refused for a recursive pattern" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = files(select_build);
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    var failing: kit.ListFails = .{ .inner = repo.mem.tree() };
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 1), try kit.runTree(a, failing.asTree(), &out.writer, &err.writer, &.{ "set(//pkg/...)", on_linux }));
    try t.expectEqualStrings("cannot list ``: the directory cannot be listed\n", err.written());
}

const modifier_files = blk: {
    const ctor =
        \\def s0(legacy_platform, package_modifiers, target_modifiers, cli_modifiers, rule_name, aliases, extra_data, configuring_exec_dep):
        \\    return ([], struct(platform = legacy_platform))
        \\
        \\def s1(refs, params):
        \\    return params.platform
        \\
    ;
    break :blk [_][2][]const u8{
        .{ "ctor/ctor.bzl", ctor },
        .{ "RULES.defaults", "load(\"//ctor:ctor.bzl\", \"s0\", \"s1\")\nset_cfg_constructor(stage0 = s0, stage1 = s1, key = \"buck.cfg_modifiers\")\n" },
        .{ "pkg/RULES", "node(name = \"word\", modifiers = [\"not a label\"])\n" },
    };
};

test "cquery: a soft error of a modifier is warned of on the error stream, and the target is still in the result" {
    const fs = modifier_files;
    try kit.expectRun(&fs, &.{ "set(//pkg:word)", on_linux }, "exit 0\nout:\nroot//pkg:word ({L})\nerr:\nWarning: soft error cfg_modifier_unresolvable: Modifier is not a target label: `not a label`\n");
}

test "cquery: a writer that refuses what is written to it ends the command with its error, whatever it has written" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = files(select_build);
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    // The usage error, written to a stream that fails: the command still ends with its exit code.
    var none: [0]u8 = .{};
    var err = kit.failingWriter(&none);
    var out: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 2), try kit.runIo(a, &repo, &out.writer, &err, &.{}));
    // The result, which the output stream refuses once it is flushed.
    var buffer: [4096]u8 = undefined;
    var refusing = kit.failingWriter(&buffer);
    var quiet: std.Io.Writer.Allocating = .init(a);
    try t.expectError(error.WriteFailed, kit.runIo(a, &repo, &refusing, &quiet.writer, &.{ "deps(//pkg:t)", on_linux }));
}

test "cquery: each byte of the output and of the error stream can be the one that fails, and the command ends with the error" {
    const build =
        \\node(name = "ok")
        \\[node(name = "m%d" % i, target_compatible_with = ["//cfg:is_macos"]) for i in range(10, 22)]
        \\
    ;
    const fs = files(build);
    try expectEveryCapacity(&fs, &.{ "set(//pkg:)", on_linux });
    try expectEveryCapacity(&fs, &.{ "set(//pkg:ok)", on_linux });
    try expectEveryCapacity(&fs, &.{ "set(//pkg:ok)", on_linux, "--json" });
    try expectEveryCapacity(&fs, &.{ "set()", on_linux });
    try expectEveryCapacity(&modifier_files, &.{ "set(//pkg:word)", on_linux });
    const few = files("node(name = \"ok\")\nnode(name = \"mac_only\", target_compatible_with = [\"//cfg:is_macos\"])\n");
    try expectEveryCapacity(&few, &.{ "set(//pkg:ok //pkg:mac_only)", on_linux });
}

test "cquery: each byte of a usage error can be the one that fails; the command still ends with its exit code" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = files(select_build);
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 2), try kit.runIo(a, &repo, &out.writer, &err.writer, &.{}));
    for (0..err.written().len) |k| {
        var small = std.Io.Writer.fixed(try a.alloc(u8, k));
        try t.expectEqual(@as(u8, 2), try kit.runIo(a, &repo, &out.writer, &small, &.{}));
    }
}

/// Runs the command with each stream able to hold one byte fewer than the command writes to it: it fails with `error.WriteFailed` until
/// the streams hold what it writes.
fn expectEveryCapacity(fs: []const [2][]const u8, argv: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var repo = try kit.Repo.init(a, fs, kit.rules_src);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 0), try kit.runIo(a, &repo, &out.writer, &err.writer, argv));
    for ([_]bool{ false, true }) |on_out| {
        const total = if (on_out) out.written().len else err.written().len;
        var k: usize = 0;
        while (k < total) : (k += 1) {
            const buffer = try a.alloc(u8, k);
            var small = std.Io.Writer.fixed(buffer);
            var rest: std.Io.Writer.Allocating = .init(a);
            const result = if (on_out) kit.runIo(a, &repo, &small, &rest.writer, argv) else kit.runIo(a, &repo, &rest.writer, &small, argv);
            try t.expectError(error.WriteFailed, result);
        }
    }
}

test "cquery: a build file loads a .bzl that declares a provider, as the rules of Buck2's tests do" {
    const fs = [_][2][]const u8{
        .{ "pkg/defs.bzl", "FooInfo = provider(fields = [\"x\"])\nBarInfo = provider(fields = {\"y\": provider_field(typing.Any, default = None)})\n" },
        .{ "pkg/RULES", "load(\":defs.bzl\", \"BarInfo\", \"FooInfo\")\nnode(name = \"a\")\n" },
    };
    try kit.expectRun(&fs, &.{ "set(//pkg:a)", on_linux }, "exit 0\nout:\nroot//pkg:a ({L})\nerr:\n");
}

test "cquery: the globals of a build file give each name once, Select and ProviderCollection among them" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const globals = (try cquery.command.buildFileNatives(arena.allocator())).globals;
    // Sorted by name with no name twice: engine/analysis's globals also name both types, and only cquery's are kept (the test after
    // this one writes them in annotations and calls them).
    for (globals[1..], globals[0 .. globals.len - 1]) |g, before| try t.expect(std.mem.lessThan(u8, before.name, g.name));
    for ([_][]const u8{ "ProviderCollection", "Select" }) |name| {
        const g = for (globals) |g| {
            if (std.mem.eql(u8, g.name, name)) break g;
        } else return error.TestExpectedEqual;
        try t.expectEqualStrings(name, g.value.builtin.name);
    }
}

test "cquery: Select and ProviderCollection are types a .bzl file can write in an annotation, a select() is a Select, and neither is callable" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const ok = [_][2][]const u8{
        .{ "pkg/defs.bzl", "def sel() -> Select:\n    return select({\"DEFAULT\": [1]})\n\ndef take(c: ProviderCollection | None) -> int:\n    return 1\n\nx = sel()\ny = take(None)\n" },
        .{ "pkg/RULES", "load(\":defs.bzl\", \"x\", \"y\")\nnode(name = \"a\")\n" },
    };
    try kit.expectRun(&ok, &.{ "set(//pkg:a)", on_linux }, "exit 0\nout:\nroot//pkg:a ({L})\nerr:\n");
    const wrong = [_][2][]const u8{
        .{ "pkg/defs.bzl", "def sel() -> Select:\n    return 1\n\nx = sel()\n" },
        .{ "pkg/RULES", "load(\":defs.bzl\", \"x\")\nnode(name = \"a\")\n" },
    };
    const got = try kit.runWith(a, kit.rules_src, &wrong, &.{ "set(//pkg:a)", on_linux });
    try t.expect(std.mem.startsWith(u8, got, "exit 1\nout:\nerr:\nError evaluating build file: `root//pkg"));
    try t.expect(std.mem.indexOf(u8, got, "Select") != null);
    for ([_][]const u8{ "Select", "ProviderCollection" }) |name| {
        const called = [_][2][]const u8{
            .{ "pkg/defs.bzl", try std.fmt.allocPrint(a, "x = {s}()\n", .{name}) },
            .{ "pkg/RULES", "load(\":defs.bzl\", \"x\")\nnode(name = \"a\")\n" },
        };
        const out = try kit.runWith(a, kit.rules_src, &called, &.{ "set(//pkg:a)", on_linux });
        try t.expect(std.mem.indexOf(u8, out, "Operation `call` not supported on type `type`") != null);
    }
}

test "cquery: the target of a configuration rule is configured <unbound>, with or without --target-platforms, and the target of another rule is not" {
    const fs = files(select_build);
    try kit.expectRun(&fs, &.{ "set(//cfg:linux //cfg:os)", on_linux }, "exit 0\nout:\nroot//cfg:linux (<unbound>)\nroot//cfg:os (<unbound>)\nerr:\n");
    try kit.expectRun(&fs, &.{ "set(//cfg:linux //pkg:a)", on_macos }, "exit 0\nout:\nroot//cfg:linux (<unbound>)\nroot//pkg:a ({M})\nerr:\n");
    try kit.expectRun(&fs, &.{"set(//cfg:linux)"}, "exit 0\nout:\nroot//cfg:linux (<unbound>)\nerr:\n");
}

test "cquery: run prints the result and exits 0, and a writer that fails ends the run with the reason on the error stream, exit 1" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = files(select_build);
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    var out: std.Io.Writer.Allocating = .init(a);
    var err: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 0), cquery.command.run(.{ .gpa = a, .out = &out.writer, .err = &err.writer, .tree = repo.mem.tree() }, &.{ "deps(//pkg:t)", on_linux }));
    try t.expectEqualStrings(try kit.expand(a, "root//pkg:a ({L})\nroot//pkg:t ({L})\n"), out.written());
    try t.expectEqualStrings("", err.written());
    // The result is refused when the output stream is flushed.
    var buffer: [4096]u8 = undefined;
    var refusing = kit.failingWriter(&buffer);
    var err2: std.Io.Writer.Allocating = .init(a);
    try t.expectEqual(@as(u8, 1), cquery.command.run(.{ .gpa = a, .out = &refusing, .err = &err2.writer, .tree = repo.mem.tree() }, &.{ "deps(//pkg:t)", on_linux }));
    try t.expectEqualStrings("cannot evaluate the query: WriteFailed\n", err2.written());
}

test "cquery: two recursive patterns in one query walk the repository once and name each target once" {
    const fs = [_][2][]const u8{
        .{ "pkg/RULES", "node(name = \"a\")\n" },
        .{ "pkg/sub/RULES", "node(name = \"s\")\n" },
    };
    try kit.expectSwept(&fs, &.{ "set(//pkg/... //pkg/sub/...)", on_linux }, "exit 0\nout:\nroot//pkg:a ({L})\nroot//pkg/sub:s ({L})\nerr:\n");
    try kit.expectRun(&fs, &.{ "set(//pkg/sub:s)", "--target-universe=//pkg/...,//pkg/sub/...", on_linux }, "exit 0\nout:\nroot//pkg/sub:s ({L})\nerr:\n");
}

test "cquery: a tree that runs out of memory reading RULES.toml, statting the directory of a recursive pattern or listing the repository ends the command with error.OutOfMemory" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fs = files(select_build);
    var repo = try kit.Repo.init(a, &fs, kit.rules_src);
    for ([_]kit.Faulty.Op{ .read, .stat, .list }) |op| {
        var faulty: kit.Faulty = .{ .inner = repo.mem.tree(), .fails = op };
        var out: std.Io.Writer.Allocating = .init(a);
        var err: std.Io.Writer.Allocating = .init(a);
        try t.expectError(error.OutOfMemory, kit.runTree(a, faulty.asTree(), &out.writer, &err.writer, &.{ "set(//pkg/...)", on_linux }));
        try t.expectEqualStrings("", out.written());
        try t.expectEqualStrings("", err.written());
    }
}

test "cquery: an argument that only begins with the name of a flag is no flag, and an unknown one" {
    const fs = files(select_build);
    const usage = "usage: cquery EXPR [--target-platforms PLATFORM] [--target-universe PATTERN[,PATTERN]...] [--json]\n";
    try kit.expectSwept(&fs, &.{ "set(//pkg:a)", "--jsonx" }, "exit 2\nout:\nerr:\nunknown flag --jsonx\n" ++ usage);
    try kit.expectSwept(&fs, &.{ "set(//pkg:a)", "--target-platformsx=//cfg:linux" }, "exit 2\nout:\nerr:\nunknown flag --target-platformsx=//cfg:linux\n" ++ usage);
    try kit.expectSwept(&fs, &.{ "set(//pkg:a)", "--target-universex=//pkg:a" }, "exit 2\nout:\nerr:\nunknown flag --target-universex=//pkg:a\n" ++ usage);
    try kit.expectSwept(&fs, &.{ "set(//pkg:a)", "-ab" }, "exit 2\nout:\nerr:\nunknown flag -ab\n" ++ usage);
    try t.expect(cquery.command.wants(&.{ "--jsonx", "deps(//a:b)" }));
    try t.expect(cquery.command.wants(&.{ "-ab", "deps(//a:b)" }));
    try t.expect(!cquery.command.wants(&.{ "--target-universex", "//a:b" }));
}

test "cquery: a value of another kind than the annotation names is refused by the build file's evaluation" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const wrong = [_][2][]const u8{
        .{ "pkg/defs.bzl", "def sel() -> ProviderCollection:\n    return select({\"DEFAULT\": [1]})\n\nx = sel()\n" },
        .{ "pkg/RULES", "load(\":defs.bzl\", \"x\")\nnode(name = \"a\")\n" },
    };
    const got = try kit.runWith(a, kit.rules_src, &wrong, &.{ "set(//pkg:a)", on_linux });
    try t.expect(std.mem.startsWith(u8, got, "exit 1\nout:\nerr:\nError evaluating build file: `root//pkg"));
}
