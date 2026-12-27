//! The evaluator over a configured graph (fixture_kit_test.zig's `configured_memory`): a node is named by its `Id`, so two configurations of
//! one target are two nodes; the sets, the traversals and the output read the configured label; the environments `cquery` and `analysis`
//! answer as Buck2's do; and `Options.context` is the package a relative literal is read in.

const std = @import("std");
const fx = @import("fixture_kit_test.zig");
const query = @import("query.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

const lin = " (" ++ fx.linux_text ++ ")";
const mc = " (" ++ fx.mac_text ++ ")";
const ex = " (" ++ fx.exec_text ++ ")";

/// Checks that `q` in `environment` answers `want`, and again with each allocation failing in turn.
fn expectIn(environment: query.eval.Environment, q: []const u8, want: []const u8) !void {
    try fx.expectWith(q, fx.configuredOptions(environment), .{}, want);
}

fn expectCquery(q: []const u8, want: []const u8) !void {
    try expectIn(.cquery, q, want);
}

fn expectOut(q: []const u8, out: query.output.Options, want: []const u8) !void {
    try fx.expectWith(q, fx.configuredOptions(.cquery), out, want);
}

/// Checks that `q` in `environment` fails with `class` and the chain `chain`.
fn expectFailure(environment: query.eval.Environment, q: []const u8, class: query.Class, chain: []const []const u8) !void {
    try expectFailureWith(fx.configuredOptions(environment), q, class, chain);
}

/// Checks that `q` evaluated with `o` fails with `class` and the chain `chain`.
fn expectFailureWith(o: query.Options, q: []const u8, class: query.Class, chain: []const []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var want: std.ArrayList(u8) = .empty;
    try want.print(arena.allocator(), "error {s}", .{@tagName(class)});
    for (chain) |m| try want.print(arena.allocator(), "\n{s}", .{m});
    try fx.expectWith(q, o, .{}, want.items);
}

fn evaluating(a: Allocator, q: []const u8, sub: []const u8) ![]const u8 {
    return std.mem.concat(a, u8, &.{ "Error evaluating expression:", try fx.point(a, q, sub) });
}

/// The configured nodes of `app:bin` and the other targets, selected by their configuration.
const bin_lin = "attrfilter(buck.target_configuration, \"" ++ fx.linux_text ++ "\", //app:bin)";
const c_lin = "attrfilter(buck.target_configuration, \"" ++ fx.linux_text ++ "\", //lib:c)";

test "Id: the text is the label's, or the label with its configuration, and a toolchain's execution configuration" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const l = fx.label("lib", "a");
    try t.expectEqualStrings("root//lib:a", try (query.Id{ .label = l }).text(a));
    try t.expectEqualStrings("root//lib:a (root//platforms:linux#0123456789abcdef)", try (query.Id{ .label = l, .cfg = fx.linux }).text(a));
    try t.expectEqualStrings(
        "root//lib:a (root//platforms:linux#0123456789abcdef) (root//platforms:exec#00000000000000aa)",
        try (query.Id{ .label = l, .cfg = fx.linux, .exec = fx.exec }).text(a),
    );
    try t.expectEqualStrings("root//lib:a (root//p:plain)", try (query.Id{ .label = l, .cfg = .{ .name = "root//p:plain" } }).text(a));
    // Without a configuration the node is unconfigured: its execution configuration is not read.
    try t.expectEqualStrings("root//lib:a", try (query.Id{ .label = l, .exec = fx.exec }).text(a));
}

test "Id: equal when the label, the configuration and the execution configuration are" {
    const l = fx.label("lib", "a");
    const same: query.Id = .{ .label = l, .cfg = fx.linux, .exec = fx.exec };
    try t.expect(same.eql(.{ .label = l, .cfg = fx.linux, .exec = fx.exec }));
    try t.expect((query.Id{ .label = l }).eql(.{ .label = l }));
    try t.expect(!same.eql(.{ .label = fx.label("lib", "c"), .cfg = fx.linux, .exec = fx.exec }));
    // A configuration is its name and its hash.
    try t.expect(!same.eql(.{ .label = l, .cfg = fx.mac, .exec = fx.exec }));
    try t.expect(!same.eql(.{ .label = l, .cfg = .{ .name = fx.linux.name, .hash = "0123456789abcdee" }, .exec = fx.exec }));
    try t.expect(!same.eql(.{ .label = l, .cfg = .{ .name = fx.linux.name }, .exec = fx.exec }));
    try t.expect(!(query.Id{ .label = l, .cfg = .{ .name = fx.linux.name } }).eql(.{ .label = l, .cfg = fx.linux }));
    try t.expect((query.Id{ .label = l, .cfg = .{ .name = "x" } }).eql(.{ .label = l, .cfg = .{ .name = "x" } }));
    // A configured node is not the unconfigured one, and a toolchain is not the same target without its execution configuration.
    try t.expect(!same.eql(.{ .label = l }));
    try t.expect(!(query.Id{ .label = l }).eql(.{ .label = l, .cfg = fx.linux }));
    try t.expect(!same.eql(.{ .label = l, .cfg = fx.linux }));
    try t.expect(!(query.Id{ .label = l, .cfg = fx.linux }).eql(.{ .label = l, .cfg = fx.linux, .exec = fx.exec }));
}

test "a node is its id: its configuration and execution configuration are the ones it was given" {
    const n = fx.configured_lib[4];
    try t.expect(n.id().eql(.{ .label = fx.label("lib", "tc"), .cfg = fx.linux, .exec = fx.exec }));
    try t.expect(fx.lib[0].id().eql(fx.id("lib", "a")));
}

test "a pattern names each configuration of a target, a package its nodes in declaration order, a recursive pattern its packages by path" {
    try expectCquery("//lib:a", "root//lib:a" ++ lin ++ "\nroot//lib:a" ++ mc ++ "\n");
    try expectCquery("//lib:tc", "root//lib:tc" ++ lin ++ ex ++ "\n");
    try expectCquery("//lib:",
        "root//lib:a" ++ lin ++ "\nroot//lib:a" ++ mc ++ "\nroot//lib:c" ++ lin ++ "\nroot//lib:c" ++ mc ++ "\nroot//lib:tc" ++ lin ++ ex ++ "\n");
    try expectCquery("//...",
        "root//app:bin" ++ lin ++ "\nroot//app:bin" ++ mc ++ "\nroot//app:test" ++ lin ++ "\nroot//bad:x" ++ lin ++
            "\nroot//lib:a" ++ lin ++ "\nroot//lib:a" ++ mc ++ "\nroot//lib:c" ++ lin ++ "\nroot//lib:c" ++ mc ++ "\nroot//lib:tc" ++ lin ++ ex ++ "\n");
}

test "the view of a configured graph: a node is found by its whole id, and a target it lacks, or lacks in that configuration, is missing" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = fx.configured_memory.view();
    var f: query.Failure = .{};
    try t.expectEqualStrings("-m", (try v.node(a, fx.cid("lib", "a", fx.mac, null), &f)).attr("flags").?.list[0].string);
    try t.expectEqualStrings("-l", (try v.node(a, fx.cid("lib", "a", fx.linux, null), &f)).attr("flags").?.list[0].string);
    const d = try v.deps(a, fx.cid("app", "bin", fx.linux, null), &f);
    try t.expectEqual(@as(usize, 2), d.len);
    try t.expect(d[1].eql(fx.cid("lib", "tc", fx.linux, fx.exec)));
    // The toolchain exists with its execution configuration only.
    try t.expectError(error.QueryFailed, v.node(a, fx.cid("lib", "tc", fx.linux, null), &f));
    try t.expectEqual(query.Class.missing, f.class);
    try t.expectEqualStrings("Unknown target `tc` from package `root//lib`.", f.chain[0]);
    try t.expectError(error.QueryFailed, v.node(a, fx.cid("lib", "a", .{ .name = "root//platforms:other" }, null), &f));
    try t.expectEqualStrings("Unknown target `a` from package `root//lib`.", f.chain[0]);
    // An unconfigured id is no configured node's.
    try t.expectError(error.QueryFailed, v.node(a, fx.id("lib", "a"), &f));
    try t.expectError(error.QueryFailed, v.byPattern(a, .{ .target = fx.label("lib", "zz") }, &f));
    try t.expectEqualStrings("Unknown target `zz` from package `root//lib`.", f.chain[0]);
    try t.expectError(error.QueryFailed, v.byPattern(a, .{ .target = fx.label("nowhere", "x") }, &f));
    try t.expectEqualStrings("No package `root//nowhere`: no build file in its directory.", f.chain[0]);
    const by_name = try v.byPattern(a, .{ .target = fx.label("lib", "a") }, &f);
    try t.expectEqual(@as(usize, 2), by_name.len);
    try t.expect(by_name[0].eql(fx.cid("lib", "a", fx.linux, null)));
    try t.expect(by_name[1].eql(fx.cid("lib", "a", fx.mac, null)));
    const up = try v.rdeps(a, fx.cid("lib", "c", fx.mac, null), &f);
    try t.expectEqual(@as(usize, 1), up.len);
    try t.expect(up[0].eql(fx.cid("lib", "a", fx.mac, null)));
    const owners = try v.owner(a, .{ .cell = "root", .path = "lib/c.c" }, &f);
    try t.expectEqual(@as(usize, 2), owners.len);
    try t.expect(owners[1].eql(fx.cid("lib", "c", fx.mac, null)));
}

test "deps follow the configured ids: two configurations of a target are two nodes, and a toolchain keeps its execution configuration" {
    try expectCquery("deps(" ++ bin_lin ++ ")",
        "root//lib:tc" ++ lin ++ ex ++ "\nroot//lib:c" ++ lin ++ "\nroot//lib:a" ++ lin ++ "\nroot//app:bin" ++ lin ++ "\n");
    try expectCquery("deps(" ++ bin_lin ++ ", 1)", "root//app:bin" ++ lin ++ "\nroot//lib:a" ++ lin ++ "\nroot//lib:tc" ++ lin ++ ex ++ "\n");
    try expectCquery("deps(" ++ bin_lin ++ ", 0)", "root//app:bin" ++ lin ++ "\n");
    // The literal is both configurations: each is walked, the last root first.
    try expectCquery("deps(//app:bin, None, target_deps())",
        "root//lib:c" ++ mc ++ "\nroot//lib:a" ++ mc ++ "\nroot//app:bin" ++ mc ++ "\nroot//lib:c" ++ lin ++ "\nroot//lib:a" ++ lin ++ "\nroot//app:bin" ++ lin ++ "\n");
    try expectCquery("deps(" ++ bin_lin ++ ", None, toolchain_deps())", "root//lib:tc" ++ lin ++ ex ++ "\nroot//app:bin" ++ lin ++ "\n");
    try expectCquery("deps(" ++ bin_lin ++ ", None, exec_deps())", "root//app:bin" ++ lin ++ "\n");
    try expectCquery("deps(" ++ bin_lin ++ ", None, first_order_deps())",
        "root//lib:tc" ++ lin ++ ex ++ "\nroot//lib:c" ++ lin ++ "\nroot//lib:a" ++ lin ++ "\nroot//app:bin" ++ lin ++ "\n");
}

test "rdeps, allpaths and somepath over configured ids stay within one configuration" {
    const mac_all = "attrfilter(buck.target_configuration, \"" ++ fx.mac_text ++ "\", //...)";
    try expectCquery("rdeps(" ++ mac_all ++ ", //lib:c)", "root//app:bin" ++ mc ++ "\nroot//lib:a" ++ mc ++ "\nroot//lib:c" ++ mc ++ "\n");
    try expectCquery("rdeps(" ++ mac_all ++ ", //lib:c, 1)", "root//lib:a" ++ mc ++ "\nroot//lib:c" ++ mc ++ "\n");
    try expectCquery("rdeps(" ++ mac_all ++ ", //lib:c, 1, first_order_deps())", "root//lib:a" ++ mc ++ "\nroot//lib:c" ++ mc ++ "\n");
    try expectCquery("allpaths(" ++ bin_lin ++ ", " ++ c_lin ++ ")", "root//app:bin" ++ lin ++ "\nroot//lib:a" ++ lin ++ "\nroot//lib:c" ++ lin ++ "\n");
    try expectCquery("somepath(" ++ bin_lin ++ ", " ++ c_lin ++ ")", "root//app:bin" ++ lin ++ "\nroot//lib:a" ++ lin ++ "\nroot//lib:c" ++ lin ++ "\n");
    // The mac binary does not reach the linux `c`.
    try expectCquery("somepath(attrfilter(buck.target_configuration, \"" ++ fx.mac_text ++ "\", //app:bin), " ++ c_lin ++ ")", "");
    try expectCquery("allpaths(attrfilter(buck.target_configuration, \"" ++ fx.mac_text ++ "\", //app:bin), " ++ c_lin ++ ")", "");
}

test "a traversal that cannot read a configured node names it with its configuration" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var q: []const u8 = "deps(//bad:x)";
    try expectFailure(.cquery, q, .missing, &.{
        try evaluating(a, q, q),
        "Error traversing children of root//bad:x" ++ lin,
        "Unknown target `gone` from package `root//lib`.",
    });
    q = "somepath(//bad:x, //lib:c, first_order_deps())";
    try expectFailure(.cquery, q, .missing, &.{
        try evaluating(a, q, q),
        "Error traversing children of `root//bad:x" ++ lin ++ "`",
        "Unknown target `gone` from package `root//lib`.",
    });
}

test "the sets keep a target's configurations apart" {
    try expectCquery("//lib:c + //lib:c", "root//lib:c" ++ lin ++ "\nroot//lib:c" ++ mc ++ "\n");
    try expectCquery("//lib: ^ //lib:c", "root//lib:c" ++ lin ++ "\nroot//lib:c" ++ mc ++ "\n");
    try expectCquery("//lib:c - attrfilter(buck.target_configuration, \"" ++ fx.mac_text ++ "\", //lib:c)", "root//lib:c" ++ lin ++ "\n");
    try expectCquery("kind(cxx_binary, //app:)", "root//app:bin" ++ lin ++ "\nroot//app:bin" ++ mc ++ "\n");
}

test "filter matches the label without its configuration" {
    try expectCquery("filter('^root//lib:c$', //lib:)", "root//lib:c" ++ lin ++ "\nroot//lib:c" ++ mc ++ "\n");
    // The configuration is no part of the text it matches.
    try expectCquery("filter(platforms, //lib:)", "");
    try expectCquery("filter(linux, //lib:)", "");
}

test "attrfilter matches configured values: a select resolved, a dependency as its configured label, the special attributes of a configured node" {
    try expectCquery("attrfilter(flags, '-m', //lib:)", "root//lib:a" ++ mc ++ "\n");
    try expectCquery("nattrfilter(flags, '-m', //lib:a)", "root//lib:a" ++ lin ++ "\n");
    try expectCquery("attrfilter(dep, 'root//lib:c" ++ lin ++ "', //lib:)", "root//lib:a" ++ lin ++ "\n");
    try expectCquery("attrfilter(dep, 'root//lib:c', //lib:)", "");
    try expectCquery("attrregexfilter(dep, 'platforms:mac', //lib:)", "root//lib:a" ++ mc ++ "\n");
    try expectCquery("attrfilter(buck.type, cxx_test, //app:)", "root//app:test" ++ lin ++ "\n");
    try expectCquery("attrfilter(buck.package, 'root//app:BUCK', //app:test)", "root//app:test" ++ lin ++ "\n");
    try expectCquery("attrfilter(buck.oncall, team, //app:)", "root//app:bin" ++ lin ++ "\n");
    try expectCquery("attrfilter(buck.target_configuration, '" ++ fx.mac_text ++ "', //app:)", "root//app:bin" ++ mc ++ "\n");
    try expectCquery("attrfilter(buck.execution_platform, 'root//platforms:exec', //app:)", "root//app:bin" ++ lin ++ "\n");
    // A node with no execution platform is `<NONE>`.
    try expectCquery("attrfilter(buck.execution_platform, '<NONE>', //app:)", "root//app:bin" ++ mc ++ "\nroot//app:test" ++ lin ++ "\n");
    // A dependency of a configured node is a configured providers label: it has no execution configuration.
    try expectCquery("attrfilter(buck.deps, 'root//lib:tc" ++ lin ++ "', //app:bin)", "root//app:bin" ++ lin ++ "\n");
    try expectCquery("attrfilter(buck.deps, 'root//lib:tc" ++ lin ++ ex ++ "', //app:bin)", "");
    try expectCquery("attrfilter(buck.plugins, 'root//lib:plug', //app:)", "root//app:bin" ++ lin ++ "\n");
    try expectCquery("attrfilter(buck.exec_group_platforms, '<NONE>', //app:)", "root//app:bin" ++ mc ++ "\n");
    try expectCquery("attrfilter(buck.exec_group_platforms, 'root//platforms:exec', //app:)", "root//app:bin" ++ mc ++ "\n");
    // A configured node has neither `buck.configuration_deps` nor `buck.tree_modifiers`.
    try expectCquery("attrregexfilter(buck.configuration_deps, '.*', //app:)", "");
    try expectCquery("attrregexfilter(buck.tree_modifiers, '.*', //app:)", "");
    try expectCquery("attrregexfilter(buck.nothing, '.*', //app:)", "");
}

test "testsof reads the configured tests of each node" {
    try expectCquery("testsof(" ++ bin_lin ++ ")", "root//app:test" ++ lin ++ "\n");
    try expectCquery("testsof(//app:bin)", "root//app:test" ++ lin ++ "\n");
}

test "inputs and owner work over configured nodes in cquery, and buildfile names each package's build file once" {
    try expectCquery("inputs(//lib:c)", "lib/c.c\n");
    try expectCquery("owner(lib/c.c)", "root//lib:c" ++ lin ++ "\nroot//lib:c" ++ mc ++ "\n");
    try expectCquery("buildfile(//lib:)", "lib/BUCK\n");
}

test "the output prints each node's configured label, in lines, JSON and dot" {
    try expectOut("//lib:tc", .{}, "root//lib:tc" ++ lin ++ ex ++ "\n");
    try expectOut("//lib:c", .{ .format = .json },
        "[\n  \"root//lib:c" ++ lin ++ "\",\n  \"root//lib:c" ++ mc ++ "\"\n]\n");
    try expectOut(bin_lin ++ " + " ++ "attrfilter(buck.target_configuration, '" ++ fx.linux_text ++ "', //lib:a)", .{ .format = .dot },
        "digraph result_graph {\n" ++
            "  \"root//app:bin" ++ lin ++ "\" [style=filled,color=\"#DFECDF\"];\n" ++
            "  \"root//app:bin" ++ lin ++ "\" -> \"root//lib:a" ++ lin ++ "\";\n" ++
            "  \"root//lib:a" ++ lin ++ "\" [style=filled,color=\"#DFECDF\"];\n" ++
            "}\n");
}

test "the special attributes of a configured node, in Buck2's order, and no others" {
    try expectOut(bin_lin, .{ .attributes = &.{"^buck\\."} },
        "{\n" ++
            "  \"root//app:bin" ++ lin ++ "\": {\n" ++
            "    \"buck.type\": \"cxx_binary\",\n" ++
            "    \"buck.deps\": [\n" ++
            "      \"root//lib:a" ++ lin ++ "\",\n" ++
            "      \"root//lib:tc" ++ lin ++ "\"\n" ++
            "    ],\n" ++
            "    \"buck.package\": \"root//app:BUCK\",\n" ++
            "    \"buck.oncall\": \"team\",\n" ++
            "    \"buck.target_configuration\": \"" ++ fx.linux_text ++ "\",\n" ++
            "    \"buck.execution_platform\": \"root//platforms:exec\",\n" ++
            "    \"buck.plugins\": {\n" ++
            "      \"java\": [\n" ++
            "        \"root//lib:plug\"\n" ++
            "      ]\n" ++
            "    }\n" ++
            "  }\n" ++
            "}\n");
    // A node with execution groups lists their platforms last; a group with no platform is `<NONE>`.
    try expectOut("attrfilter(buck.target_configuration, '" ++ fx.mac_text ++ "', //app:bin)", .{ .attributes = &.{"^buck\\."} },
        "{\n" ++
            "  \"root//app:bin" ++ mc ++ "\": {\n" ++
            "    \"buck.type\": \"cxx_binary\",\n" ++
            "    \"buck.deps\": [\n" ++
            "      \"root//lib:a" ++ mc ++ "\"\n" ++
            "    ],\n" ++
            "    \"buck.package\": \"root//app:BUCK\",\n" ++
            "    \"buck.oncall\": null,\n" ++
            "    \"buck.target_configuration\": \"" ++ fx.mac_text ++ "\",\n" ++
            "    \"buck.execution_platform\": \"<NONE>\",\n" ++
            "    \"buck.plugins\": {},\n" ++
            "    \"buck.exec_group_platforms\": {\n" ++
            "      \"gen\": \"root//platforms:exec\",\n" ++
            "      \"other\": \"<NONE>\"\n" ++
            "    }\n" ++
            "  }\n" ++
            "}\n");
    // A configured node's own attributes follow its special ones.
    try expectOut("attrfilter(flags, '-l', //lib:a)", .{ .attributes = &.{"^(flags|buck\\.type)$"} },
        "{\n" ++
            "  \"root//lib:a" ++ lin ++ "\": {\n" ++
            "    \"buck.type\": \"cxx_library\",\n" ++
            "    \"flags\": [\n" ++
            "      \"-l\"\n" ++
            "    ]\n" ++
            "  }\n" ++
            "}\n");
}

test "cquery refuses targets_in_buildfile as Buck2's cquery does, after evaluating its argument" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var q: []const u8 = "targets_in_buildfile(inputs(//lib:c))";
    try expectFailure(.cquery, q, .unsupported, &.{try std.mem.concat(a, u8, &.{ "function `targets_in_buildfile` is not implemented yet:", try fx.point(a, q, q) })});
    q = "targets_in_buildfile(app/BUCK)";
    try expectFailure(.cquery, q, .unsupported, &.{try std.mem.concat(a, u8, &.{ "function `targets_in_buildfile` is not implemented yet:", try fx.point(a, q, q) })});
    // The load graph is refused as in uquery.
    q = "allbuildfiles(//lib:c)";
    try expectFailure(.cquery, q, .unsupported, &.{try std.mem.concat(a, u8, &.{ "function `allbuildfiles` reads the load graph of the build files, which a GraphView does not give:", try fx.point(a, q, q) })});
}

test "an analysis query refuses owner, targets_in_buildfile, allbuildfiles and rbuildfiles with Buck2's words" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for ([_][]const u8{ "owner", "targets_in_buildfile" }) |name| {
        const q = try std.mem.concat(a, u8, &.{ name, "(inputs(//lib:c))" });
        try expectFailure(.analysis, q, .unsupported, &.{try std.mem.concat(a, u8, &.{ "function `", name, "` is not implemented yet:", try fx.point(a, q, q) })});
    }
    var q: []const u8 = "allbuildfiles(//lib:c)";
    try expectFailure(.analysis, q, .unsupported, &.{try std.mem.concat(a, u8, &.{
        "function `allbuildfiles() is implemented only for uquery and cquery.` is not implemented yet:", try fx.point(a, q, q),
    })});
    q = "rbuildfiles(inputs(//lib:c), inputs(//lib:c))";
    try expectFailure(.analysis, q, .unsupported, &.{try std.mem.concat(a, u8, &.{
        "function `rbuildfiles() is implemented only for uquery and cquery.` is not implemented yet:", try fx.point(a, q, q),
    })});
    // `labels` is Buck2's in every environment.
    q = "labels(srcs, //lib:c)";
    try expectFailure(.analysis, q, .unsupported, &.{try std.mem.concat(a, u8, &.{ "function `labels` is not implemented yet:", try fx.point(a, q, q) })});
}

test "an analysis query refuses a file literal, wherever it stands, and reads the rest as cquery does" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const refused = "file literals aren't supported in query attributes (got `lib/c.c`)";
    var q: []const u8 = "owner(lib/c.c)";
    try expectFailure(.analysis, q, .literal, &.{ try evaluating(a, q, q), try evaluating(a, q, "lib/c.c"), refused });
    q = "buildfile(//lib:c) + lib/c.c";
    try expectFailure(.analysis, q, .literal, &.{ try evaluating(a, q, q), try evaluating(a, q, "lib/c.c"), refused });
    try expectIn(.analysis, "//lib:c", "root//lib:c" ++ lin ++ "\nroot//lib:c" ++ mc ++ "\n");
    try expectIn(.analysis, "deps(" ++ bin_lin ++ ", 1)", "root//app:bin" ++ lin ++ "\nroot//lib:a" ++ lin ++ "\nroot//lib:tc" ++ lin ++ ex ++ "\n");
    try expectIn(.analysis, "buildfile(//lib:c)", "lib/BUCK\n");
    try expectIn(.analysis, "inputs(//lib:c)", "lib/c.c\n");
}

test "the uquery environment is the default: owner and targets_in_buildfile answer" {
    try fx.expect("owner(app/main.c)", "root//app:bin\n");
    try fx.expect("targets_in_buildfile(app/BUCK)", "root//app:bin\nroot//app:test\n");
}

test "a context decides the package a relative target literal is read in, over the working directory" {
    var o = fx.configuredOptions(.cquery);
    o.context = .{ .cell = "root", .package = "lib" };
    try fx.expectWith(":a", o, .{}, "root//lib:a" ++ lin ++ "\nroot//lib:a" ++ mc ++ "\n");
    // The working directory still decides a file literal.
    o.working_dir = "lib";
    o.context = .{ .cell = "root", .package = "app" };
    try fx.expectWith(":test + owner(c.c)", o, .{}, "root//app:test" ++ lin ++ "\nroot//lib:c" ++ lin ++ "\nroot//lib:c" ++ mc ++ "\n");
    // With none, the working directory's package.
    o.context = null;
    try fx.expectWith(":a", o, .{}, "root//lib:a" ++ lin ++ "\nroot//lib:a" ++ mc ++ "\n");
    // A context of the other cell reads `//` as that cell's root, and its aliases.
    o.context = .{ .cell = "other", .package = "pkg" };
    try fx.expectWith("root//lib:tc", o, .{}, "root//lib:tc" ++ lin ++ ex ++ "\n");
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const q = "//lib:tc";
    try expectFailureWith(o, q, .missing, &.{ try evaluating(a, q, q), "No package `other//lib`: no build file in its directory." });
}

test "the evaluator caches a node by its id: a node read twice is read once" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: query.Failure = .{};
    var e: query.eval.Evaluator = .{
        .a = a,
        .query = "",
        .view = fx.configured_memory.view(),
        .resolver = &fx.resolver,
        .ctx = .{ .cell = "root" },
        .working_dir = "",
        .project_root = "/repo",
        .failure = &f,
    };
    const x = try e.node(fx.cid("lib", "a", fx.linux, null));
    try t.expect(x == try e.node(fx.cid("lib", "a", fx.linux, null)));
    try t.expect(x != try e.node(fx.cid("lib", "a", fx.mac, null)));
    var set: query.eval.TargetSet = .{};
    try set.add(a, x);
    try set.add(a, x);
    try set.add(a, try e.node(fx.cid("lib", "a", fx.mac, null)));
    try t.expectEqual(@as(usize, 2), set.nodes().len);
}
