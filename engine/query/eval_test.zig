//! The evaluator and the functions on the graph of fixture_kit_test.zig: each query's answer, one label or path a line, or its failure's
//! class and chain. Every case is also run with each allocation failing in turn (fixture_kit_test.zig, `expectAnswer`).

const std = @import("std");
const fx = @import("fixture_kit_test.zig");
const query = @import("query.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// The two lines that point at the bytes `n` bytes long at `i` of `q`, written apart from syntax.zig: `^` under a span of fewer than
/// three bytes, else `^`, dashes, `^`.
fn pointAt(a: Allocator, q: []const u8, i: usize, n: usize) ![]const u8 {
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
fn point(a: Allocator, q: []const u8, sub: []const u8) ![]const u8 {
    return pointAt(a, q, std.mem.indexOf(u8, q, sub).?, sub.len);
}

/// The lines that point at the last `sub` of `q`.
fn pointLast(a: Allocator, q: []const u8, sub: []const u8) ![]const u8 {
    return pointAt(a, q, std.mem.lastIndexOf(u8, q, sub).?, sub.len);
}

fn evaluating(a: Allocator, q: []const u8, sub: []const u8) ![]const u8 {
    return std.mem.concat(a, u8, &.{ "Error evaluating expression:", try point(a, q, sub) });
}

/// Checks that `q` fails with `class` and the chain `chain`.
fn expectFailure(q: []const u8, class: query.Class, chain: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var want: std.ArrayList(u8) = .empty;
    try want.print(arena.allocator(), "error {s}", .{@tagName(class)});
    for (chain) |m| try want.print(arena.allocator(), "\n{s}", .{m});
    try fx.expect(q, want.items);
}

test "rdeps depth limit: depth 0 is the targets, depth 1 adds their parents, no depth the whole closure up to the universe" {
    try fx.expect("rdeps(//chain:n0, //chain:n3, 0)", "root//chain:n3\n");
    try fx.expect("rdeps(//chain:n0, //chain:n3, 1)", "root//chain:n2\nroot//chain:n3\n");
    try fx.expect("rdeps(//chain:n0, //chain:n3, 2)", "root//chain:n1\nroot//chain:n2\nroot//chain:n3\n");
    try fx.expect("rdeps(//chain:n0, //chain:n3)", "root//chain:n0\nroot//chain:n1\nroot//chain:n2\nroot//chain:n3\n");
    try fx.expect("rdeps(//chain:n0, //chain:n3, None)", "root//chain:n0\nroot//chain:n1\nroot//chain:n2\nroot//chain:n3\n");
    // Above 1000000000, and above what 32 bits hold, the depth is no bound.
    try fx.expect("rdeps(//chain:n0, //chain:n3, 1000000001)", "root//chain:n0\nroot//chain:n1\nroot//chain:n2\nroot//chain:n3\n");
    try fx.expect("rdeps(//chain:n1, //chain:n3, 99999999999)", "root//chain:n1\nroot//chain:n2\nroot//chain:n3\n");
    // The universe bounds it: n0 is outside the closure of n1. A target outside the universe adds nothing.
    try fx.expect("rdeps(//chain:n1, //chain:n3 + //lib:c, 5)", "root//chain:n1\nroot//chain:n2\nroot//chain:n3\n");
    try fx.expect("rdeps(//chain:n2, //chain:n0)", "");
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const q = "rdeps(//chain:n0, //chain:n3, foo)";
    try expectFailure(q, .type, &.{ try evaluating(a, q, q), try std.mem.concat(a, u8, &.{ "expected value of type `uint`, got `String`:", try point(a, q, "foo") }) });
}

test "allpaths vs somepath on a diamond: allpaths gives both sides of bin -> a, b -> c, somepath the first path found" {
    try fx.expect("allpaths(//app:bin, //lib:c)", "root//app:bin\nroot//lib:b\nroot//lib:a\nroot//lib:c\n");
    try fx.expect("somepath(//app:bin, //lib:c)", "root//app:bin\nroot//lib:a\nroot//lib:c\n");
    // The traversal expression replaces the dependencies: with only the target deps, b is off every path.
    try fx.expect("allpaths(//app:bin, //lib:c, target_deps() + first_order_deps() ^ //lib/...)", "root//app:bin\nroot//lib:b\nroot//lib:a\nroot//lib:c\n");
    try fx.expect("allpaths(//app:bin, //lib:c, target_deps())", "");
    try fx.expect("somepath(//app:bin, //lib:b, target_deps())", "");
    try fx.expect("somepath(//app:bin, //lib:b, first_order_deps())", "root//app:bin\nroot//lib:b\n");
    // A root that is a target of `to` is the path.
    try fx.expect("somepath(//lib:a + //app:bin, //app:bin + //lib:c)", "root//app:bin\n");
    try fx.expect("somepath(//lib:c, //app:bin)", "");
}

test "kind with a regex: the regex matches anywhere in the rule's name unless anchored" {
    try fx.expect("kind('cxx_(binary|test)$', //app:)", "root//app:bin\nroot//app:test\n");
    try fx.expect("kind(library, //...)", "root//lib:a\nroot//lib:b\nroot//lib:c\n");
    try fx.expect("kind('^library', //lib:)", "");
    try fx.expect("kind('(?i)CXX_TEST', //app:)", "root//app:test\n");
    try fx.expect("kind(gen, set(//chain:n0 other//pkg:t //lib:a))", "root//chain:n0\nother//pkg:t\n");
}

test "owner of a generated-looking path and of a missing path: no package or no owning target answers no targets, not an error" {
    try fx.expect("owner(app/main.c)", "root//app:bin\n");
    try fx.expect("owner(buck-out/v2/gen/root/app/main.c)", "");
    try fx.expect("owner(app/gen/main.o)", "");
    try fx.expect("owner(nowhere/x.c)", "");
    // Every target of the package that reads the file, in the build file's order.
    try fx.expect("owner(lib/b.c)", "root//lib:b\nroot//lib:c\n");
    try fx.expect("owner(fileset(lib/c.c app/main.c))", "root//lib:c\nroot//app:bin\n");
    // A package directory is not a file of the package.
    try fx.expect("owner(app)", "");
    // No package of the other cell encloses its root.
    try fx.expect("owner(o//nothing.txt)", "");
}

test "a cycle in deps does not loop: every traversal over x -> y -> x ends" {
    try fx.expect("deps(//cyc:x)", "root//cyc:y\nroot//cyc:x\n");
    try fx.expect("deps(//cyc:x, 5)", "root//cyc:x\nroot//cyc:y\n");
    try fx.expect("rdeps(//cyc:x, //cyc:x)", "root//cyc:y\nroot//cyc:x\n");
    try fx.expect("rdeps(//cyc:x, //cyc:x, 7)", "root//cyc:y\nroot//cyc:x\n");
    try fx.expect("allpaths(//cyc:x, //cyc:y)", "root//cyc:x\nroot//cyc:y\n");
    try fx.expect("somepath(//cyc:x, //chain:n0)", "");
    try fx.expect("deps(//cyc:x, None, first_order_deps())", "root//cyc:y\nroot//cyc:x\n");
    // A target met twice before it is walked is walked once.
    try fx.expect("deps(//lib:c + //lib:b)", "root//lib:c\nroot//lib:b\n");
    try fx.expect("rdeps(//lib:a + //lib:c, //lib:c)", "root//lib:a\nroot//lib:c\n");
    try fx.expect("somepath(//lib:a + //lib:b, //app:bin)", "");
}

test "set operator precedence as Buck2: one precedence, grouped from the left" {
    // (a + b) - a, not a + (b - a).
    try fx.expect("//lib:a + //lib:b - //lib:a", "root//lib:b\n");
    try fx.expect("//lib:a + (//lib:b - //lib:a)", "root//lib:a\nroot//lib:b\n");
    // (a ^ b) + c, not a ^ (b + c).
    try fx.expect("//lib:a ^ //lib:b + //lib:c", "root//lib:c\n");
    try fx.expect("set(//lib:a //lib:b) intersect //lib:b union //lib:a", "root//lib:b\nroot//lib:a\n");
    try fx.expect("//lib/... except //lib:b", "root//lib:a\nroot//lib:c\n");
    try fx.expect("//lib:c+//lib:a ^//lib:a", "root//lib:a\n");
}

test "an unknown function names its position: the message points at the call, before anything is evaluated" {
    const q = "deps(//nowhere:) + nope(//lib:b)";
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var f: query.Failure = .{};
    try t.expectError(error.QueryFailed, query.evaluate(arena.allocator(), q, fx.options(""), &f));
    try t.expectEqual(query.Class.unknown_function, f.class);
    try t.expectEqual(@as(usize, 19), f.span.?.start);
    try t.expectEqual(@as(usize, 32), f.span.?.end);
    try t.expectEqualStrings(
        \\unknown function `nope`:
        \\    deps(//nowhere:) + nope(//lib:b)
        \\                       ^-----------^
        \\
    , f.chain[0]);
    try t.expectEqual(@as(usize, 1), f.chain.len);
    // The check runs in the order of the text: the outer call's count before the unknown name inside it.
    for ([_][]const u8{ "deps(nope(x))", "nope(x) + //lib:a", "//lib:a ^ deps(nope(x))" }) |r| {
        var h: query.Failure = .{};
        try t.expectError(error.QueryFailed, query.evaluate(arena.allocator(), r, fx.options(""), &h));
        try t.expectEqual(query.Class.unknown_function, h.class);
    }
    var g: query.Failure = .{};
    try t.expectError(error.QueryFailed, query.evaluate(arena.allocator(), "deps(nope(x), 1, first_order_deps(), 4)", fx.options(""), &g));
    try t.expectEqual(query.Class.arguments, g.class);
    try t.expectEqual(@as(usize, 0), g.span.?.start);
}

test "arguments: too many, too few, None where a value is required, and a value of another type" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var q: []const u8 = "kind(a, //lib:a, 3)";
    try expectFailure(q, .arguments, &.{try std.mem.concat(a, u8, &.{ "too many args. function `kind` accepts maximum 2 args, got 3:", try point(a, q, q) })});
    q = "first_order_deps(1)";
    try expectFailure(q, .arguments, &.{try std.mem.concat(a, u8, &.{ "too many args. function `first_order_deps` accepts maximum 0 args, got 1:", try point(a, q, q) })});
    q = "deps()";
    try expectFailure(q, .arguments, &.{try std.mem.concat(a, u8, &.{ "too few args. function `deps` requires at least 1 args, got 0. Missing at least arg `targets`.:", try point(a, q, q) })});
    q = "rdeps(//lib:a)";
    try expectFailure(q, .arguments, &.{try std.mem.concat(a, u8, &.{ "too few args. function `rdeps` requires at least 2 args, got 1. Missing at least arg `targets`.:", try point(a, q, q) })});
    // Buck2 counts to the first missing argument, not to the last required one.
    q = "kind()";
    try expectFailure(q, .arguments, &.{try std.mem.concat(a, u8, &.{ "too few args. function `kind` requires at least 1 args, got 0. Missing at least arg `regex`.:", try point(a, q, q) })});
    q = "attrfilter(name)";
    try expectFailure(q, .arguments, &.{try std.mem.concat(a, u8, &.{ "too few args. function `attrfilter` requires at least 2 args, got 1. Missing at least arg `value`.:", try point(a, q, q) })});
    q = "kind(None, //lib:a)";
    try expectFailure(q, .arguments, &.{try std.mem.concat(a, u8, &.{ "None is not a valid value for function `kind` argument [0] `regex: *string*`:", try point(a, q, q) })});
    q = "filter(x, None)";
    try expectFailure(q, .arguments, &.{try std.mem.concat(a, u8, &.{ "None is not a valid value for function `filter` argument [1] `set: *target or file expression*`:", try point(a, q, q) })});
    q = "owner(None)";
    try expectFailure(q, .arguments, &.{try std.mem.concat(a, u8, &.{ "None is not a valid value for function `owner` argument [0] `files: *file expression*`:", try point(a, q, q) })});
    q = "deps(None)";
    try expectFailure(q, .arguments, &.{try std.mem.concat(a, u8, &.{ "None is not a valid value for function `deps` argument [0] `targets: *target expression*`:", try point(a, q, q) })});
    q = "kind(//lib:a + //lib:b, //lib:a)";
    try expectFailure(q, .type, &.{
        try evaluating(a, q, q),
        try std.mem.concat(a, u8, &.{ "expected value of type `string`, got `TargetSet`:", try point(a, q, "//lib:a + //lib:b") }),
    });
    q = "deps(//lib:a, foo)";
    try expectFailure(q, .type, &.{ try evaluating(a, q, q), try std.mem.concat(a, u8, &.{ "expected value of type `uint`, got `String`:", try point(a, q, "foo") }) });
    q = "deps(5)";
    try expectFailure(q, .type, &.{ try evaluating(a, q, q), try std.mem.concat(a, u8, &.{ "expected value of type `target_set`, got `Integer`:", try point(a, q, "5") }) });
    q = "owner(//lib:a + //lib:b)";
    try expectFailure(q, .type, &.{ try evaluating(a, q, q), try std.mem.concat(a, u8, &.{ "expected value of type `target_set`, got `TargetSet`:", try point(a, q, "//lib:a + //lib:b") }) });
    q = "filter(x, 5)";
    try expectFailure(q, .type, &.{ try evaluating(a, q, q), try std.mem.concat(a, u8, &.{ "expected value of type `file or target set`, got `Integer`:", try point(a, q, "5") }) });
    q = "5";
    try expectFailure(q, .type, &.{try std.mem.concat(a, u8, &.{ "expected value of type `targets`, got `Integer`:", try point(a, q, q) })});
    q = "None";
    try expectFailure(q, .type, &.{try std.mem.concat(a, u8, &.{ "expected value of type `targets`, got `None`:", try point(a, q, q) })});
}

test "set operators: sets of one kind, a set and a string read as its kind, and operands of no set operation" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try fx.expect("//lib:a + //lib:b", "root//lib:a\nroot//lib:b\n");
    try fx.expect("deps(//lib:a) ^ //lib:c", "root//lib:c\n");
    try fx.expect("//lib:c - deps(//lib:a)", "");
    try fx.expect("inputs(//lib:c) ^ fileset(lib/b.c)", "lib/b.c\n");
    try fx.expect("inputs(//lib:c) - lib/c.c", "lib/b.c\n");
    try fx.expect("app/main.c + inputs(//lib:c)", "app/main.c\nlib/c.c\nlib/b.c\n");
    try fx.expect("fileset(lib/c.c) union fileset(lib/c.c app/BUCK)", "lib/c.c\napp/BUCK\n");
    var q: []const u8 = "//lib:a + 5";
    try expectFailure(q, .type, &.{
        try evaluating(a, q, q),
        try std.mem.concat(a, u8, &.{ "Set operation requires either two set types, or one set and one string, got `String` and `Integer`:", try point(a, q, "5") }),
    });
    // A string beside a set of files is a file literal, `//` and all.
    try fx.expect("fileset(lib/c.c) + //lib:a", "lib/c.c\nlib:a\n");
    q = "fileset(lib/c.c) + set(//lib:a)";
    try expectFailure(q, .type, &.{
        try evaluating(a, q, q),
        try std.mem.concat(a, u8, &.{ "Set operation requires either two set types, or one set and one string, got `FileSet` and `TargetSet`:", try point(a, q, "set(//lib:a)") }),
    });
    q = "set(//lib:a) - fileset(lib/c.c)";
    try expectFailure(q, .type, &.{
        try evaluating(a, q, q),
        try std.mem.concat(a, u8, &.{ "Set operation requires either two set types, or one set and one string, got `TargetSet` and `FileSet`:", try point(a, q, "fileset(lib/c.c)") }),
    });
    q = "None ^ //lib:a";
    try expectFailure(q, .type, &.{
        try evaluating(a, q, q),
        try std.mem.concat(a, u8, &.{ "Set operation requires either two set types, or one set and one string, got `None` and `String`:", try point(a, q, "//lib:a") }),
    });
    // A literal of an operand that fails is placed at that operand.
    q = "//lib:a + //lib:zz";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), try evaluating(a, q, "//lib:zz"), "Unknown target `zz` from package `root//lib`." });
    q = "inputs(//lib:c) + ../x";
    try expectFailure(q, .literal, &.{ try evaluating(a, q, q), try evaluating(a, q, "../x"), "The path `../x` is outside the project root" });
}

test "target literals: relative to the working directory, patterns, cell aliases, and the literals Buck2 refuses" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try fx.expectAnswer(":a", "lib", .{}, "root//lib:a\n");
    try fx.expectAnswer("...", "lib", .{}, "root//lib:a\nroot//lib:b\nroot//lib:c\n");
    try fx.expectAnswer("lib:b + chain/...", "", .{}, "root//lib:b\nroot//chain:n0\nroot//chain:n1\nroot//chain:n2\nroot//chain:n3\n");
    try fx.expectAnswer("t", "other/pkg", .{}, "error literal\n" ++ "Error evaluating expression:\n    t\n    ^\n" ++ "\nError parsing target pattern `t`\n" ++
        "Expected pattern to contain `:`, trailing `/...` or literal `...`.");
    try fx.expectAnswer(":t", "other/pkg", .{}, "other//pkg:t\n");
    try fx.expect("o//pkg:t + other//...", "other//pkg:t\n");
    try fx.expect("//empty:", "");
    try fx.expect("set()", "");
    try fx.expect("set(//lib:a //app:bin //lib:a)", "root//lib:a\nroot//app:bin\n");
    try fx.expect("'//lib:b'", "root//lib:b\n");
    var q: []const u8 = "'//lib:a[sub]'";
    try expectFailure(q, .literal, &.{ try evaluating(a, q, q), "Expected a target pattern without providers, got: `//lib:a[sub]`" });
    q = "zz//x:y";
    try expectFailure(q, .literal, &.{ try evaluating(a, q, q), "Error parsing target pattern `zz//x:y`", "unknown cell alias: `zz`. In cell `root`, known aliases are: `o, other, root`" });
    q = "//nowhere:";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), "No package `root//nowhere`: no build file in its directory." });
    q = "set(//lib:a //lib:zz)";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), "Unknown target `zz` from package `root//lib`." });
    q = "deps(//nowhere:)";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), try evaluating(a, q, "//nowhere:"), "No package `root//nowhere`: no build file in its directory." });
}

test "file literals: below the working directory, absolute in the project, in a cell, and outside the project" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try fx.expectAnswer("owner(../app/./main.c)", "lib", .{}, "root//app:bin\n");
    try fx.expectAnswer("owner(c.c)", "lib", .{}, "root//lib:c\n");
    try fx.expect("owner(/repo/app/main.c)", "root//app:bin\n");
    try fx.expect("owner(o//pkg/in.txt)", "other//pkg:t\n");
    try fx.expect("owner(other/pkg/in.txt)", "other//pkg:t\n");
    try fx.expectAnswer("owner(//pkg/in.txt)", "other", .{}, "other//pkg:t\n");
    var q: []const u8 = "owner(/elsewhere/x)";
    try expectFailure(q, .literal, &.{ try evaluating(a, q, q), try evaluating(a, q, "/elsewhere/x"), "`/elsewhere/x` is not below the root `/repo` of the checkout" });
    q = "owner(zz//x)";
    try expectFailure(q, .literal, &.{ try evaluating(a, q, q), try evaluating(a, q, "zz//x"), "unknown cell alias: `zz`. In cell `root`, known aliases are: `o, other, root`" });
    q = "fileset(a ../../b)";
    try expectFailure(q, .literal, &.{ try evaluating(a, q, q), "The path `../../b` is outside the project root" });
}

test "deps: unbounded in post-order, bounded breadth-first, and each kind of dependency in the traversal expression" {
    try fx.expect("deps(//app:bin)", "root//lib:c\nroot//lib:b\nroot//lib:a\nroot//app:bin\n");
    try fx.expect("deps(//app:test)", "root//lib:c\nroot//lib:b\nroot//lib:a\nroot//app:bin\nroot//app:test\n");
    try fx.expect("deps(//chain:n0, 0)", "root//chain:n0\n");
    try fx.expect("deps(//chain:n0, 2)", "root//chain:n0\nroot//chain:n1\nroot//chain:n2\n");
    try fx.expect("deps(//chain:n0, 2000000000)", "root//chain:n3\nroot//chain:n2\nroot//chain:n1\nroot//chain:n0\n");
    try fx.expect("deps(//app:bin, 1)", "root//app:bin\nroot//lib:a\nroot//lib:b\n");
    try fx.expect("deps(//app:bin, 1, target_deps())", "root//app:bin\nroot//lib:a\n");
    try fx.expect("deps(//lib:a, 1, exec_deps())", "root//lib:a\nroot//lib:c\n");
    try fx.expect("deps(//lib:a, 1, toolchain_deps())", "root//lib:a\nroot//lib:b\n");
    try fx.expect("deps(//app:bin, 1, configuration_deps())", "root//app:bin\nroot//lib:c\n");
    try fx.expect("deps(//lib:a, 1, '//lib:b')", "root//lib:a\nroot//lib:b\n");
    // The last root is walked first.
    try fx.expect("deps(//lib:a + //chain:n2)", "root//chain:n3\nroot//chain:n2\nroot//lib:c\nroot//lib:a\n");
}

test "the traversal expression: its functions refused outside one, and its errors naming the target they were met for" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var q: []const u8 = "first_order_deps()";
    try expectFailure(q, .unsupported, &.{try std.mem.concat(a, u8, &.{ "query function first_order_deps not available in this context:", try point(a, q, q) })});
    q = "toolchain_deps()";
    try expectFailure(q, .unsupported, &.{try std.mem.concat(a, u8, &.{ "query function toolchain_deps not available in this context:", try point(a, q, q) })});
    q = "configuration_deps()";
    try expectFailure(q, .unsupported, &.{try std.mem.concat(a, u8, &.{ "query function configuration_deps not available in this context:", try point(a, q, q) })});
    q = "deps(//app:bin, 1, kind('(', first_order_deps()))";
    try expectFailure(q, .regex, &.{ try evaluating(a, q, q), "Error traversing children of `root//app:bin`", "regex parse error in `(`: unclosed group" });
    q = "deps(//lib:a, 1, 5)";
    try expectFailure(q, .type, &.{ try evaluating(a, q, q), "Error traversing children of `root//lib:a`", "expected value of type `target_set`, got `Integer`" });
    q = "rdeps(//odd:odd, //odd:odd)";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), "Error traversing children of root//odd:odd", "Unknown target `gone` from package `root//odd`." });
    q = "deps(//odd:odd)";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), "Error traversing children of root//odd:odd", "Unknown target `gone` from package `root//odd`." });
    q = "somepath(//odd:odd, //lib:a, first_order_deps())";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), "Error traversing children of `root//odd:odd`", "Unknown target `gone` from package `root//odd`." });
}

test "a target that cannot be read names each target above it, up to the root it was reached from" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const gone = "Unknown target `gone` from package `root//odd`.";
    const up = "Error traversing children of root//odd:up";
    const odd = "Error traversing children of root//odd:odd";
    for ([_][]const u8{ "deps(//odd:up)", "deps(//odd:up, 5)", "rdeps(//odd:up, //lib:c)", "allpaths(//odd:up, //lib:c)" }) |q| {
        try expectFailure(q, .missing, &.{ try evaluating(a, q, q), up, odd, gone });
    }
    // The expression fails for `odd`: it names `odd` itself, then the targets above.
    var q: []const u8 = "deps(//odd:up, 5, first_order_deps())";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), up, "Error traversing children of `root//odd:odd`", gone });
    q = "rdeps(//odd:up, //lib:c, 5, first_order_deps())";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), up, "Error traversing children of `root//odd:odd`", gone });
    // Buck2's walk of `somepath` names the target it could not read, and each above it, as `traversing`; an error of the expression
    // gains none of them.
    q = "somepath(//odd:up, //lib:a)";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), "traversing root//odd:up", "traversing root//odd:odd", "traversing root//odd:gone", gone });
    q = "somepath(//odd:up, //lib:a, first_order_deps())";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), "Error traversing children of `root//odd:odd`", gone });
    // A walk that stops before it reads the missing target answers.
    try fx.expect("deps(//odd:up, 1)", "root//odd:up\nroot//odd:odd\nroot//lib:c\n");
    try fx.expect("somepath(//odd:up, //lib:c)", "root//odd:up\nroot//lib:c\n");
}

test "filter, attrfilter, nattrfilter and attrregexfilter over every shape of attribute value" {
    try fx.expect("filter('lib:[ab]$', //lib:)", "root//lib:a\nroot//lib:b\n");
    try fx.expect("filter('b\\.c$', inputs(//lib:c))", "lib/b.c\n");
    try fx.expect("filter('^root//lib', inputs(//lib/...))", "lib/b.c\nlib/c.c\n");
    try fx.expect("filter(b, '//lib:b')", "root//lib:b\n");
    const cases = [_][2][]const u8{
        .{ "labels, prod", "root//app:bin\n" },
        .{ "labels, 'say \"hi\"'", "root//app:bin\n" },
        .{ "linkable, True", "root//app:bin\n" },
        .{ "linkable, true", "root//app:bin\n" },
        .{ "linkable, false", "" },
        .{ "stripped, False", "root//app:bin\n" },
        .{ "stripped, false", "root//app:bin\n" },
        .{ "count, -3", "root//app:bin\n" },
        .{ "env, K", "root//app:bin\n" },
        .{ "env, z", "root//app:bin\n" },
        .{ "env, y", "" },
        .{ "pair, '1'", "root//app:bin\n" },
        .{ "pair, 'None'", "" },
        .{ "flags, -l", "root//app:bin\n" },
        .{ "flags, -d", "root//app:bin\n" },
        .{ "flags, -x", "" },
        .{ "joined, -d", "root//app:bin\n" },
        .{ "joined, -x", "" },
        .{ "broken, 'no match'", "" },
        .{ "never, incompatible", "" },
        .{ "srcs, root//app/main.c", "root//app:bin\n" },
        .{ "buck.type, cxx_test", "root//app:test\n" },
        .{ "buck.deps, root//app:bin", "root//app:test\n" },
        .{ "buck.configuration_deps, root//lib:c", "root//app:bin\n" },
        .{ "buck.package, 'root//app:BUCK'", "root//app:bin\nroot//app:test\n" },
        .{ "buck.oncall, team", "root//app:bin\n" },
        .{ "buck.tree_modifiers, root//cfg:linux", "root//app:bin\n" },
        .{ "no_such_attr, x", "" },
    };
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (cases) |c| try fx.expect(try std.mem.concat(a, u8, &.{ "attrfilter(", c[0], ", //app:)" }), c[1]);
    try fx.expect("attrfilter(flags, -d, //app:bin + //lib:a)", "root//app:bin\n");
    try fx.expect("attrfilter(choose, x, //odd:odd)", "");
    try fx.expect("attrfilter(pick, x, //odd:odd)", "root//odd:odd\n");
    for ([_][]const u8{ "u_list", "u_key", "u_value", "u_select", "u_default" }) |attr| {
        const r = try std.mem.concat(a, u8, &.{ "attrregexfilter(", attr, ", '\\d', //odd:odd)" });
        try expectFailure(r, .regex, &.{ try evaluating(a, r, r), "the regex uses a class or flag that follows Unicode's tables, and the text `\u{e9}` is not ASCII" });
    }
    for ([_][]const u8{ "attrfilter(5, x, //app:)", "attrfilter(x, 5, //app:)", "nattrfilter(x, 5, //app:)", "attrregexfilter(x, 5, //app:)" }) |r| {
        try expectFailure(r, .type, &.{ try evaluating(a, r, r), try std.mem.concat(a, u8, &.{ "expected value of type `string`, got `Integer`:", try point(a, r, "5") }) });
    }
    try fx.expect("nattrfilter(name, foo, //app:)", "root//app:bin\n");
    try fx.expect("nattrfilter(name, bin, //app:)", "");
    // nattrfilter reads the special attributes too, as Buck2's test_nattrfilter_special_attribute holds.
    try fx.expect("nattrfilter(buck.type, x, //app:)", "root//app:bin\nroot//app:test\n");
    try fx.expect("nattrfilter(buck.type, cxx_test, //app:)", "root//app:bin\n");
    try fx.expect("attrregexfilter(labels, '^pr', //app:)", "root//app:bin\n");
    try fx.expect("attrregexfilter(buck.type, '_test$', //app:)", "root//app:test\n");
    try fx.expect("attrregexfilter(linkable, 'rue$', //app:)", "root//app:bin\n");
    try fx.expect("attrregexfilter(stripped, '^false', //app:)", "root//app:bin\n");
    try fx.expect("attrregexfilter(stripped, '^x', //app:)", "");
    var q: []const u8 = "attrregexfilter(labels, '[', //app:)";
    try expectFailure(q, .regex, &.{ try evaluating(a, q, q), "regex parse error in `[`: unclosed character class" });
    q = "attrregexfilter(control, '\\w', //odd:odd)";
    try fx.expect(q, "");
    q = "filter('\\d', set(//odd:odd))";
    try fx.expect(q, "");
    q = "attrregexfilter(name, '\\w', //app:bin + //app:test)";
    try fx.expect(q, "root//app:bin\n");
}

test "a regex that follows Unicode's tables refuses a non-ASCII text it would have to judge" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const r = "kind('\\w', //app:bin) + filter('\\s', fileset('caf\u{e9}.c'))";
    try expectFailure(r, .regex, &.{
        try evaluating(a, r, r),
        try evaluating(a, r, "filter('\\s', fileset('caf\u{e9}.c'))"),
        "the regex uses a class or flag that follows Unicode's tables, and the text `root//caf\u{e9}.c` is not ASCII",
    });
}

test "buildfile, inputs, targets_in_buildfile and testsof" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try fx.expect("buildfile(//app:bin + //lib:a + //lib:b)", "app/BUCK\nlib/BUCK\n");
    try fx.expect("buildfile(other//pkg:t + //odd:odd)", "other/pkg/BUCK\nodd/TARGETS\n");
    try fx.expect("inputs(//lib/...)", "lib/b.c\nlib/c.c\n");
    try fx.expect("targets_in_buildfile(app/BUCK)", "root//app:bin\nroot//app:test\n");
    try fx.expect("targets_in_buildfile(fileset(odd/TARGETS odd/BUCK app/main.c nowhere/BUCK BUCK))", "root//odd:odd\nroot//odd:up\nroot//:top\n");
    try fx.expect("buildfile(//:top)", "BUCK\n");
    try fx.expect("targets_in_buildfile(buildfile(other//pkg:t))", "other//pkg:t\n");
    try fx.expect("targets_in_buildfile(empty/BUCK)", "");
    try fx.expect("testsof(//app:bin + //lib:a)", "root//app:test\n");
    const q = "testsof(//app:test)";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), "Error getting test of target root//app:test", "Unknown target `missing` from package `root//app`." });
}

test "the arguments are evaluated and checked in order, before the function's own work" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // The type of the first argument fails before the second is found missing.
    var q: []const u8 = "kind(//lib:a + //lib:b)";
    try expectFailure(q, .type, &.{
        try evaluating(a, q, q),
        try std.mem.concat(a, u8, &.{ "expected value of type `string`, got `TargetSet`:", try point(a, q, "//lib:a + //lib:b") }),
    });
    // The targets fail before the regex is compiled.
    q = "kind(\"[\", //lib:nope)";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), try evaluating(a, q, "//lib:nope"), "Unknown target `nope` from package `root//lib`." });
    q = "attrregexfilter(name, \"[\", //lib:nope)";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), try evaluating(a, q, "//lib:nope"), "Unknown target `nope` from package `root//lib`." });
    // The attribute name is read before its value.
    q = "attrfilter(//lib:a + //lib:b, None, //lib:a)";
    try expectFailure(q, .type, &.{
        try evaluating(a, q, q),
        try std.mem.concat(a, u8, &.{ "expected value of type `string`, got `TargetSet`:", try point(a, q, "//lib:a + //lib:b") }),
    });
    q = "attrfilter(name, None, //lib:nope)";
    try expectFailure(q, .arguments, &.{try std.mem.concat(a, u8, &.{ "None is not a valid value for function `attrfilter` argument [1] `value: *string*`:", try point(a, q, q) })});
    q = "filter(\"[\", //lib:nope)";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), try evaluating(a, q, "//lib:nope"), "Unknown target `nope` from package `root//lib`." });
    // A refused function evaluates its arguments first.
    q = "labels(srcs, //lib:nope)";
    try expectFailure(q, .missing, &.{ try evaluating(a, q, q), try evaluating(a, q, "//lib:nope"), "Unknown target `nope` from package `root//lib`." });
    q = "rbuildfiles(a, None)";
    try expectFailure(q, .arguments, &.{try std.mem.concat(a, u8, &.{ "None is not a valid value for function `rbuildfiles` argument [1] `argset: *file expression*`:", try point(a, q, q) })});
}

test "labels, allbuildfiles and rbuildfiles are refused by name" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var q: []const u8 = "labels(srcs, //app:bin)";
    try expectFailure(q, .unsupported, &.{try std.mem.concat(a, u8, &.{ "function `labels` is not implemented yet:", try point(a, q, q) })});
    q = "allbuildfiles(//app:bin)";
    try expectFailure(q, .unsupported, &.{try std.mem.concat(a, u8, &.{ "function `allbuildfiles` reads the load graph of the build files, which a GraphView does not give:", try point(a, q, q) })});
    q = "deps(rbuildfiles(a, b))";
    try expectFailure(q, .unsupported, &.{
        try evaluating(a, q, q),
        try std.mem.concat(a, u8, &.{ "function `rbuildfiles` reads the load graph of the build files, which a GraphView does not give:", try point(a, q, "rbuildfiles(a, b)") }),
    });
}

test "a long expression is cut in the middle of the line that points at it, on character boundaries" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // 100 bytes of arguments: the span of 106 bytes is cut to its first 34 and last 34 around `<<omitted>>`.
    const q = "nope(" ++ "a" ** 100 ++ ")";
    const cut = "nope(" ++ "a" ** 29 ++ "<<omitted>>" ++ "a" ** 33 ++ ")";
    try expectFailure(q, .unknown_function, &.{try std.mem.concat(a, u8, &.{ "unknown function `nope`:\n    ", cut, "\n    ^", "-" ** 77, "^\n" })});
    // A two-byte character across a cut moves the head's end forward and the tail's start back.
    const u = "nope('" ++ "a" ** 27 ++ "\u{e9}" ** 30 ++ "x')";
    const ucut = "nope('" ++ "a" ** 27 ++ "\u{e9}" ++ "<<omitted>>" ++ "\u{e9}" ** 16 ++ "x')";
    var f: query.Failure = .{};
    try t.expectError(error.QueryFailed, query.evaluate(a, u, fx.options(""), &f));
    try t.expectEqualStrings(try std.mem.concat(a, u8, &.{ "unknown function `nope`:\n    ", ucut, "\n    ^", "-" ** (ucut.len - 2), "^\n" }), f.chain[0]);
}

test "the GraphView of memory.zig: deps, rdeps and a missing target" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = fx.memory.view();
    var f: query.Failure = .{};
    const d = try v.deps(a, fx.id("app", "bin"), &f);
    try t.expectEqual(@as(usize, 2), d.len);
    try t.expectEqualStrings("b", d[1].label.name);
    const r = try v.rdeps(a, fx.id("lib", "c"), &f);
    try t.expectEqual(@as(usize, 3), r.len);
    try t.expectEqualStrings("a", r[0].label.name);
    try t.expectError(error.QueryFailed, v.node(a, fx.id("nowhere", "x"), &f));
    try t.expectEqualStrings("No package `root//nowhere`: no build file in its directory.", f.chain[0]);
    try t.expectError(error.QueryFailed, v.deps(a, fx.id("lib", "zz"), &f));
    try t.expectEqual(query.Class.missing, f.class);
    try t.expectEqualStrings("Unknown target `zz` from package `root//lib`.", f.chain[0]);
}
