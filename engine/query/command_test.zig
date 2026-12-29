//! command.zig: each command's answer on the graph of fixture_kit_test.zig stored in an object store in memory (stored_kit_test.zig), in lines and
//! as JSON, the usage errors, the refusals to open the graph, the failures of a query, of the store and of the writers, and the commands run
//! with each allocation failing in turn. The store is frozen once the graph is in it, so a command that wrote would panic.

const std = @import("std");
const bg = @import("buck2_graph");
const fx = @import("fixture_kit_test.zig");
const kit = @import("stored_kit_test.zig");
const query = @import("query.zig");
const command = query.command;
const gs = bg.graph;
const gt = bg.tables;
const fb = bg.from_buck2;
const Allocator = std.mem.Allocator;
const t = std.testing;

/// What a command ran with `exec` wrote and answered.
const Run = struct {
    code: u8,
    out: std.Io.Writer.Allocating,
    err: std.Io.Writer.Allocating,

    fn deinit(r: *Run) void {
        r.out.deinit();
        r.err.deinit();
    }
};

/// Runs `verb` with `argv` on the store `ms`; the answer goes to `out` when it is given, else to `Run.out`.
fn execTo(gpa: Allocator, ms: *kit.MemStore, out: ?*std.Io.Writer, verb: []const u8, argv: []const []const u8) Run {
    var r: Run = .{ .code = 0, .out = .init(t.allocator), .err = .init(t.allocator) };
    r.code = command.run(.{ .gpa = gpa, .out = out orelse &r.out.writer, .err = &r.err.writer, .store = ms.store() }, verb, argv);
    return r;
}

fn exec(gpa: Allocator, ms: *kit.MemStore, verb: []const u8, argv: []const []const u8) Run {
    return execTo(gpa, ms, null, verb, argv);
}

fn expectRun(ms: *kit.MemStore, verb: []const u8, argv: []const []const u8, code: u8, out: []const u8, err: []const u8) !void {
    var r = exec(t.allocator, ms, verb, argv);
    defer r.deinit();
    try t.expectEqualStrings(out, r.out.written());
    try t.expectEqualStrings(err, r.err.written());
    try t.expectEqual(code, r.code);
}

/// `verb` answers `out` and says nothing on stderr.
fn expectOut(ms: *kit.MemStore, verb: []const u8, argv: []const []const u8, out: []const u8) !void {
    try expectRun(ms, verb, argv, 0, out, "");
}

/// `verb` fails (exit 1) with `err` on stderr, whatever it wrote on stdout.
fn expectFailed(ms: *kit.MemStore, verb: []const u8, argv: []const []const u8, err: []const u8) !void {
    var r = exec(t.allocator, ms, verb, argv);
    defer r.deinit();
    try t.expectEqualStrings(err, r.err.written());
    try t.expectEqual(command.exit_fail, r.code);
}

/// `verb` is refused as a usage error: the message, then the usage text, exit 2, nothing on stdout.
fn expectUsage(ms: *kit.MemStore, verb: []const u8, argv: []const []const u8, message: []const u8) !void {
    const want = try std.fmt.allocPrint(t.allocator, "buildrules: {s}: {s}\n{s}", .{ verb, message, command.usage_text });
    defer t.allocator.free(want);
    try expectRun(ms, verb, argv, command.exit_usage, "", want);
}

/// Writes `packages` as trunk 1 of the space `name`.
fn writeSpace(ms: *kit.MemStore, name: []const u8, packages: []const query.memory.Package) !gs.Digest {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const g = try kit.rows(arena.allocator(), packages, &fx.resolver, .kept);
    return (try fb.writeBase(t.allocator, ms.store(), name, 1, &g)).digest;
}

/// Stores `packages` as trunk 1 of main, and freezes the store.
fn populate(ms: *kit.MemStore, packages: []const query.memory.Package) !gs.Digest {
    const d = try kit.write(ms.store(), packages, &fx.resolver, 1, null);
    ms.clearLog();
    ms.reads = 0;
    ms.frozen = true;
    return d;
}

test "command_deps: the target and everything it depends on, to a depth, as lines, JSON and attributes" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    try expectOut(&ms, "deps", &.{ "//app:bin", "--cell", "root" }, "root//lib:c\nroot//lib:b\nroot//lib:a\nroot//app:bin\n");
    try expectOut(&ms, "deps", &.{ "--cell", "root", "//app:bin", "--depth", "1" }, "root//app:bin\nroot//lib:a\nroot//lib:b\n");
    try expectOut(&ms, "deps", &.{ "--depth", "0", "--cell", "root", "//app:bin" }, "root//app:bin\n");
    try expectOut(&ms, "deps", &.{ "//chain:n0", "--cell", "root", "--depth", "1", "--json" },
        \\[
        \\  "root//chain:n0",
        \\  "root//chain:n1"
        \\]
        \\
    );
    try expectOut(&ms, "deps", &.{ "//app:bin", "--cell", "root", "--depth", "0", "--output-attribute", "^name$", "--output-attribute", "^linkable$" },
        \\{
        \\  "root//app:bin": {
        \\    "name": "bin",
        \\    "linkable": true
        \\  }
        \\}
        \\
    );
}

test "command_deps: a sub-target names its target" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    try expectOut(&ms, "deps", &.{ "//lib:c[x]", "--cell", "root" }, "root//lib:c\n");
    try expectOut(&ms, "deps", &.{ "//app:bin[sub][more]", "--cell", "root", "--depth", "0" }, "root//app:bin\n");
    try expectOut(&ms, "rdeps", &.{ "//chain:n3[sub]", "--cell", "root", "--universe", "//chain:n0", "--depth", "0" }, "root//chain:n3\n");
    try t.expectEqualStrings("//a:b", command.withoutSub("//a:b[x][y]"));
    try t.expectEqualStrings("//a:b", command.withoutSub("//a:b"));
    try t.expectEqualStrings("x]", command.withoutSub("x]"));
    try t.expectEqualStrings("", command.withoutSub("[x]"));
}

test "command_rdeps: the target and the targets of the universe that depend on it, to a depth" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    const all = "root//chain:n0\nroot//chain:n1\nroot//chain:n2\nroot//chain:n3\n";
    try expectOut(&ms, "rdeps", &.{ "//chain:n3", "--cell", "root", "--universe", "//chain/..." }, all);
    try expectOut(&ms, "rdeps", &.{ "//chain:n3", "--universe", "//chain:n0", "--cell", "root" }, all);
    try expectOut(&ms, "rdeps", &.{ "//chain:n3", "--cell", "root", "--universe", "//chain/...", "--depth", "1" }, "root//chain:n2\nroot//chain:n3\n");
    try expectOut(&ms, "rdeps", &.{ "//chain:n3", "--cell", "root", "--universe", "//chain:n0", "--depth", "2", "--json" },
        \\[
        \\  "root//chain:n1",
        \\  "root//chain:n2",
        \\  "root//chain:n3"
        \\]
        \\
    );
}

test "command_rdeps: with no universe it is //..., the whole graph" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    // Without the package `odd`, which holds a target that depends on one the graph lacks.
    _ = try populate(&ms, fx.packages[0..5]);
    try expectOut(&ms, "rdeps", &.{ "//chain:n3", "--cell", "root" }, "root//chain:n0\nroot//chain:n1\nroot//chain:n2\nroot//chain:n3\n");
}

test "command_owners: the targets whose sources hold each path" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    try expectOut(&ms, "owners", &.{ "app/main.c", "--cell", "root" }, "root//app:bin\n");
    try expectOut(&ms, "owners", &.{ "lib/c.c", "--cell", "root", "app/main.c" }, "root//lib:c\nroot//app:bin\n");
    try expectOut(&ms, "owners", &.{ "--cell", "root", "lib/b.c", "--json" },
        \\[
        \\  "root//lib:b",
        \\  "root//lib:c"
        \\]
        \\
    );
    try expectOut(&ms, "owners", &.{ "nowhere/x.c", "--cell", "root" }, "");
}

test "command_owners: a path with a quote is written in the other kind of quote" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    try expectOut(&ms, "owners", &.{ "a\"b", "--cell", "root" }, "");
    try expectOut(&ms, "owners", &.{ "it's", "--cell", "root" }, "");
}

test "command_targets: the targets of each pattern" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    try expectOut(&ms, "targets", &.{ "//lib:a", "--cell", "root", "//chain:n0" }, "root//lib:a\nroot//chain:n0\n");
    try expectOut(&ms, "targets", &.{ "//lib/...", "--cell", "root" }, "root//lib:a\nroot//lib:b\nroot//lib:c\n");
    try expectOut(&ms, "targets", &.{ "//empty:", "--cell", "root" }, "");
    try expectOut(&ms, "targets", &.{ "//empty:", "--cell", "root", "--json" }, "[]\n");
    try expectOut(&ms, "targets", &.{ "//lib:a", "//chain:n0", "--cell", "root", "--json" },
        \\[
        \\  "root//lib:a",
        \\  "root//chain:n0"
        \\]
        \\
    );
}

test "command_uquery: any expression of the language, as lines and JSON" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    try expectOut(&ms, "uquery", &.{ "//lib:a + //lib:b", "--cell", "root" }, "root//lib:a\nroot//lib:b\n");
    try expectOut(&ms, "uquery", &.{ "--cell", "root", "deps(//lib:a)", "--json" },
        \\[
        \\  "root//lib:c",
        \\  "root//lib:a"
        \\]
        \\
    );
    try expectOut(&ms, "uquery", &.{ "inputs(//lib:c)", "--cell", "root" }, "lib/c.c\nlib/b.c\n");
}

test "command_usage: every misuse is refused with its message and the usage text, before the store is read" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    const Case = struct { verb: []const u8, argv: []const []const u8, message: []const u8 };
    const cases = [_]Case{
        .{ .verb = "deps", .argv = &.{"//lib:c"}, .message = "--cell is required" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell" }, .message = "--cell needs a value" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell", "root", "--depth" }, .message = "--depth needs a value" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell", "root", "--cell", "root" }, .message = "--cell given twice" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell", "root", "--depth", "1", "--depth", "2" }, .message = "--depth given twice" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell", "root", "--bogus" }, .message = "unknown flag --bogus" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell", "root", "--trunk", "1", "--at", "x" }, .message = "--trunk and --at name two trunks: give one" },
        .{ .verb = "owners", .argv = &.{ "a", "--cell", "root", "--depth", "1" }, .message = "--depth is a flag of deps and rdeps" },
        .{ .verb = "targets", .argv = &.{ "a", "--cell", "root", "--depth", "1" }, .message = "--depth is a flag of deps and rdeps" },
        .{ .verb = "uquery", .argv = &.{ "a", "--cell", "root", "--depth", "1" }, .message = "--depth is a flag of deps and rdeps" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell", "root", "--universe", "//..." }, .message = "--universe is a flag of rdeps" },
        .{ .verb = "owners", .argv = &.{ "a", "--cell", "root", "--universe", "//..." }, .message = "--universe is a flag of rdeps" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell", "root", "--depth", "" }, .message = "--depth  is not a number of edges" },
        .{ .verb = "rdeps", .argv = &.{ "//lib:c", "--cell", "root", "--depth", "01" }, .message = "--depth 01 is not a number of edges" },
        .{ .verb = "rdeps", .argv = &.{ "//lib:c", "--cell", "root", "--depth", "x1" }, .message = "--depth x1 is not a number of edges" },
        .{ .verb = "owners", .argv = &.{ "--cell", "root" }, .message = "no path given" },
        .{ .verb = "targets", .argv = &.{ "--cell", "root" }, .message = "no pattern given" },
        .{ .verb = "deps", .argv = &.{ "--cell", "root" }, .message = "takes one target, given 0" },
        .{ .verb = "deps", .argv = &.{ "//lib:a", "//lib:b", "--cell", "root" }, .message = "takes one target, given 2" },
        .{ .verb = "rdeps", .argv = &.{ "--cell", "root" }, .message = "takes one target, given 0" },
        .{ .verb = "rdeps", .argv = &.{ "//lib:a", "//lib:b", "--cell", "root" }, .message = "takes one target, given 2" },
        .{ .verb = "uquery", .argv = &.{ "--cell", "root" }, .message = "takes one expression, given 0" },
        .{ .verb = "uquery", .argv = &.{ "//lib:a", "//lib:b", "--cell", "root" }, .message = "takes one expression, given 2" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell", "root", "--trunk", "x" }, .message = "--trunk x is not a trunk number" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell", "root", "--trunk", "-1" }, .message = "--trunk -1 is not a trunk number" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell", "root", "--at", "abc" }, .message = "--at abc is not a digest (64 hexadecimal digits)" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell", "root", "--at", "zz" ** 32 }, .message = "--at " ++ ("zz" ** 32) ++ " is not a digest (64 hexadecimal digits)" },
        .{ .verb = "deps", .argv = &.{ "//lib:c", "--cell", "root", "--at", "00" ** 31 }, .message = "--at " ++ ("00" ** 31) ++ " is not a digest (64 hexadecimal digits)" },
    };
    for (cases) |c| try expectUsage(&ms, c.verb, c.argv, c.message);
    try t.expectEqual(@as(usize, 0), ms.reads);
}

test "command_usage: an argument that holds both kinds of quote cannot be written as a word" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    const both = "a\"b'c";
    const message = both ++ " holds both kinds of quote";
    try expectUsage(&ms, "deps", &.{ both, "--cell", "root" }, message);
    try expectUsage(&ms, "rdeps", &.{ both, "--cell", "root" }, message);
    try expectUsage(&ms, "owners", &.{ "x", both, "--cell", "root" }, message);
    try expectUsage(&ms, "targets", &.{ both, "--cell", "root" }, message);
    try expectUsage(&ms, "rdeps", &.{ "//lib:c", "--cell", "root", "--universe", both }, message);
    try t.expectEqual(@as(usize, 0), ms.reads);
}

test "command_space: a space other than main is read when it is asked for" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try writeSpace(&ms, "other", &fx.packages);
    ms.frozen = true;
    try expectOut(&ms, "deps", &.{ "//lib:a", "--cell", "root", "--space", "other", "--depth", "1" }, "root//lib:a\nroot//lib:c\n");
    const no_main = "buildrules: deps: main has no head: no graph was written to it\n";
    try expectRun(&ms, "deps", &.{ "//lib:a", "--cell", "root" }, command.exit_fail, "", no_main);
    try expectRun(&ms, "deps", &.{ "//lib:a", "--cell", "root", "--space", "main" }, command.exit_fail, "", no_main);
    try expectRun(&ms, "deps", &.{ "//lib:a", "--cell", "root", "--space", "nowhere" }, command.exit_fail, "", "buildrules: deps: nowhere has no head: no graph was written to it\n");
}

test "command_trunk: --trunk and --at read an older manifest of the chain, and a trunk off the chain is refused" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    const d1 = try populate(&ms, &fx.packages);
    // Trunk 2: the package `chain` holds only `n0`.
    const chain2 = [_]query.Node{.{ .label = fx.label("chain", "n0"), .rule_type = "genrule", .buildfile = "BUCK" }};
    var changed: [fx.packages.len]query.memory.Package = fx.packages;
    changed[2] = .{ .dir = .{ .cell = "root", .path = "chain" }, .nodes = &chain2 };
    ms.frozen = false;
    const d2 = try kit.write(ms.store(), &changed, &fx.resolver, 2, d1);
    ms.frozen = true;

    const old = "root//chain:n0\nroot//chain:n1\nroot//chain:n2\nroot//chain:n3\n";
    const new = "root//chain:n0\n";
    try expectOut(&ms, "targets", &.{ "//chain/...", "--cell", "root" }, new);
    try expectOut(&ms, "targets", &.{ "//chain/...", "--cell", "root", "--trunk", "2" }, new);
    try expectOut(&ms, "targets", &.{ "//chain/...", "--cell", "root", "--trunk", "1" }, old);
    const hex1 = std.fmt.bytesToHex(d1, .lower);
    const hex2 = std.fmt.bytesToHex(d2, .lower);
    try expectOut(&ms, "targets", &.{ "//chain/...", "--cell", "root", "--at", &hex1 }, old);
    try expectOut(&ms, "targets", &.{ "//chain/...", "--cell", "root", "--at", &hex2 }, new);

    const above = "buildrules: targets: no manifest of main is at trunk 3 (the head is at trunk 2, and its parents end above or skip it)\n";
    try expectRun(&ms, "targets", &.{ "//chain/...", "--cell", "root", "--trunk", "3" }, command.exit_fail, "", above);
    const below = "buildrules: targets: no manifest of main is at trunk 0 (the head is at trunk 2, and its parents end above or skip it)\n";
    try expectRun(&ms, "targets", &.{ "//chain/...", "--cell", "root", "--trunk", "0" }, command.exit_fail, "", below);
}

test "command_trunk: a trunk of a graph with no parents is refused when it is not the head's" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    const want = "buildrules: deps: no manifest of main is at trunk 5 (the head is at trunk 1, and its parents end above or skip it)\n";
    try expectRun(&ms, "deps", &.{ "//lib:a", "--cell", "root", "--trunk", "5" }, command.exit_fail, "", want);
    try expectOut(&ms, "deps", &.{ "//lib:a", "--cell", "root", "--trunk", "1", "--depth", "0" }, "root//lib:a\n");
}

test "command_open: a space with no graph, and a manifest without a table the commands read, are refused with the reason" {
    var empty: kit.MemStore = .{};
    defer empty.deinit();
    empty.frozen = true;
    try expectRun(&empty, "deps", &.{ "//lib:a", "--cell", "root" }, command.exit_fail, "", "buildrules: deps: main has no head: no graph was written to it\n");
    try expectRun(&empty, "uquery", &.{ "//lib:a", "--cell", "root", "--trunk", "1" }, command.exit_fail, "", "buildrules: uquery: main has no head: no graph was written to it\n");

    var ms: kit.MemStore = .{};
    defer ms.deinit();
    const d1 = try populate(&ms, &fx.packages);
    var m = try gs.manifest.read(t.allocator, ms.store(), kit.space, d1);
    defer m.deinit();
    var kept: std.ArrayList(gs.manifest.TableRef) = .empty;
    defer kept.deinit(t.allocator);
    for (m.manifest.tables) |ref| {
        if (!std.mem.eql(u8, ref.name, "attrs")) try kept.append(t.allocator, ref);
    }
    var v2 = gt.schema;
    v2[@intFromEnum(gt.Id.attrs)].version = 2;
    ms.frozen = false;
    const without = try gs.manifest.put(t.allocator, ms.store(), kit.space, &.{ .trunk = 1, .tables = kept.items, .schema = gt.schema[1..] });
    const newer = try gs.manifest.put(t.allocator, ms.store(), kit.space, &.{ .trunk = 1, .tables = m.manifest.tables, .schema = &v2 });
    ms.frozen = true;
    const hex_without = std.fmt.bytesToHex(without, .lower);
    const hex_newer = std.fmt.bytesToHex(newer, .lower);
    try expectRun(&ms, "targets", &.{ "//lib:a", "--cell", "root", "--at", &hex_without }, command.exit_fail, "", "buildrules: targets: the graph of main at trunk 1 has no table `attrs`\n");
    try expectRun(&ms, "targets", &.{ "//lib:a", "--cell", "root", "--at", &hex_newer }, command.exit_fail, "", "buildrules: targets: the graph of main at trunk 1 has table `attrs` at version 2, which this reader does not read\n");
}

test "command_store: a read of the store that fails is reported with its error" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    ms.fail_at = 1;
    try expectRun(&ms, "deps", &.{ "//lib:a", "--cell", "root" }, command.exit_fail, "", "buildrules: deps: cannot read the graph of main: InjectedStoreFailure\n");
    ms.fail_at = ms.reads + 1;
    try expectRun(&ms, "deps", &.{ "//lib:a", "--cell", "root", "--space", "x" }, command.exit_fail, "", "buildrules: deps: cannot read the graph of x: InjectedStoreFailure\n");
}

test "command_failure: a query that fails prints its class and chain, outermost first, and exits 1" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    try expectRun(&ms, "uquery", &.{ "deps(//odd:odd)", "--cell", "root" }, command.exit_fail, "",
        "buildrules: uquery: missing error\n" ++
            "Error evaluating expression:\n    deps(//odd:odd)\n    ^-------------^\n\n" ++
            "Error traversing children of root//odd:odd\n" ++
            "Unknown target `gone` from package `root//odd`.\n");

    var r = exec(t.allocator, &ms, "deps", &.{ "//odd:odd", "--cell", "root" });
    defer r.deinit();
    try t.expect(std.mem.startsWith(u8, r.err.written(), "buildrules: deps: missing error\n"));
    try t.expect(std.mem.endsWith(u8, r.err.written(), "Unknown target `gone` from package `root//odd`.\n"));
    try t.expectEqual(command.exit_fail, r.code);

    try expectFailed(&ms, "uquery", &.{ "//nowhere:", "--cell", "root" },
        "buildrules: uquery: missing error\n" ++
            "Error evaluating expression:\n    //nowhere:\n    ^--------^\n\n" ++
            "No package `root//nowhere`: no build file in its directory.\n");
}

test "command_failure: an attribute regex that does not parse, and an attribute JSON cannot hold, fail in the class of the output" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    try expectFailed(&ms, "uquery", &.{ "//lib:a", "--cell", "root", "--output-attribute", "[" }, "buildrules: uquery: regex error\nregex parse error in `[`: unclosed character class\n");
    try expectFailed(&ms, "targets", &.{ "//odd:odd", "--cell", "root", "--json", "--output-attribute", "^numbers$" }, "buildrules: targets: output error\nCannot serialize dict attr with non-string key type\n");
}

test "command_output: a writer that fails, when it is written to or when it is flushed, ends in 'cannot write the answer'" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    const want = "buildrules: targets: cannot write the answer\n";

    var failing: std.Io.Writer = .failing;
    var r = execTo(t.allocator, &ms, &failing, "targets", &.{ "//lib:a", "--cell", "root" });
    defer r.deinit();
    try t.expectEqualStrings(want, r.err.written());
    try t.expectEqual(command.exit_fail, r.code);

    // The answer fits the buffer, so only the flush meets the failure.
    var buf: [4096]u8 = undefined;
    var flush_fails: std.Io.Writer = .{ .vtable = &.{ .drain = std.Io.Writer.failingDrain }, .buffer = &buf };
    var f = execTo(t.allocator, &ms, &flush_fails, "targets", &.{ "//lib:a", "--cell", "root" });
    defer f.deinit();
    try t.expectEqualStrings(want, f.err.written());
    try t.expectEqual(command.exit_fail, f.code);
}

/// Runs `verb` with an stderr that fails every write: the command still exits `code` and writes nothing to stdout.
fn expectExitWithDeadStderr(ms: *kit.MemStore, verb: []const u8, argv: []const []const u8, code: u8) !void {
    var out: std.Io.Writer.Allocating = .init(t.allocator);
    defer out.deinit();
    var dead: std.Io.Writer = .failing;
    const got = command.run(.{ .gpa = t.allocator, .out = &out.writer, .err = &dead, .store = ms.store() }, verb, argv);
    try t.expectEqual(code, got);
    try t.expectEqualStrings("", out.written());
}

test "command_stderr: a stderr that cannot be written to does not change the exit code of a usage error, a failure or a failed query" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    try expectExitWithDeadStderr(&ms, "deps", &.{"//lib:c"}, command.exit_usage);
    try expectExitWithDeadStderr(&ms, "deps", &.{ "//lib:a", "--cell", "root", "--space", "nowhere" }, command.exit_fail);
    try expectExitWithDeadStderr(&ms, "uquery", &.{ "deps(//odd:odd)", "--cell", "root" }, command.exit_fail);
}

/// Runs `verb` with each allocation of the command failing in turn: each failed run prints 'out of memory' and exits 1 (the testing
/// allocator under it finds a leak), and the first run that needs no more allocations than it is given answers `want`.
fn expectSurvivesOom(ms: *kit.MemStore, verb: []const u8, argv: []const []const u8, want: []const u8) !void {
    const oom = try std.fmt.allocPrint(t.allocator, "buildrules: {s}: out of memory\n", .{verb});
    defer t.allocator.free(oom);
    var i: usize = 0;
    while (true) : (i += 1) {
        var failing = t.FailingAllocator.init(t.allocator, .{ .fail_index = i });
        var r = exec(failing.allocator(), ms, verb, argv);
        defer r.deinit();
        if (!failing.has_induced_failure) {
            try t.expectEqualStrings(want, r.out.written());
            try t.expectEqualStrings("", r.err.written());
            try t.expectEqual(command.exit_ok, r.code);
            return;
        }
        try t.expectEqualStrings(oom, r.err.written());
        try t.expectEqual(command.exit_fail, r.code);
    }
}

test "command_oom: every command that runs out of memory says so and frees what it took" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    try expectSurvivesOom(&ms, "deps", &.{ "//app:bin[x]", "--cell", "root", "--depth", "1" }, "root//app:bin\nroot//lib:a\nroot//lib:b\n");
    try expectSurvivesOom(&ms, "rdeps", &.{ "//chain:n3", "--cell", "root", "--universe", "//chain/...", "--depth", "1" }, "root//chain:n2\nroot//chain:n3\n");
    try expectSurvivesOom(&ms, "owners", &.{ "lib/c.c", "app/main.c", "--cell", "root" }, "root//lib:c\nroot//app:bin\n");
    try expectSurvivesOom(&ms, "targets", &.{ "//lib:a", "--cell", "root", "--json" }, "[\n  \"root//lib:a\"\n]\n");
    try expectSurvivesOom(&ms, "targets", &.{ "//app:bin", "--cell", "root", "--output-attribute", "^name$" }, "{\n  \"root//app:bin\": {\n    \"name\": \"bin\"\n  }\n}\n");
    try expectSurvivesOom(&ms, "uquery", &.{ "//lib:a + //lib:b", "--cell", "root" }, "root//lib:a\nroot//lib:b\n");
}

/// Runs `verb` through `runIn` with each allocation from the command's allocator failing in turn, counted one by one (the allocator `run`
/// hands it is an arena, which asks for memory only now and then): each failed run is `error.OutOfMemory`, and the
/// first run that needs no more allocations than it is given answers `want`. A failed run writes nothing to the error stream.
fn expectEveryAllocationFails(ms: *kit.MemStore, verb: []const u8, argv: []const []const u8, want: []const u8) !void {
    var i: usize = 0;
    while (true) : (i += 1) {
        var arena: std.heap.ArenaAllocator = .init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        var out: std.Io.Writer.Allocating = .init(t.allocator);
        defer out.deinit();
        var err: std.Io.Writer.Allocating = .init(t.allocator);
        defer err.deinit();
        const io: command.Io = .{ .gpa = t.allocator, .out = &out.writer, .err = &err.writer, .store = ms.store() };
        // An allocation can fail when part of the answer is written; nothing is said on the error stream.
        const code = command.runIn(io, failing.allocator(), verb, argv) catch {
            try t.expectEqualStrings("", err.written());
            continue;
        };
        try t.expectEqual(command.exit_ok, code);
        try t.expectEqualStrings(want, out.written());
        try t.expectEqualStrings("", err.written());
        // The command allocated before it answered, so some runs failed.
        try t.expect(i > 0);
        return;
    }
}

test "command_oom: an allocation of the command failing at each point, parsing, building the query, reading and writing, is OutOfMemory" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    try expectEveryAllocationFails(&ms, "deps", &.{ "//app:bin[x]", "--cell", "root", "--depth", "1" }, "root//app:bin\nroot//lib:a\nroot//lib:b\n");
    try expectEveryAllocationFails(&ms, "rdeps", &.{ "//chain:n3", "--cell", "root", "--universe", "//chain/...", "--depth", "1" }, "root//chain:n2\nroot//chain:n3\n");
    try expectEveryAllocationFails(&ms, "owners", &.{ "lib/c.c", "app/main.c", "--cell", "root" }, "root//lib:c\nroot//app:bin\n");
    try expectEveryAllocationFails(&ms, "targets", &.{ "//lib:a", "--cell", "root", "--json" }, "[\n  \"root//lib:a\"\n]\n");
    try expectEveryAllocationFails(&ms, "targets", &.{ "//app:bin", "--cell", "root", "--output-attribute", "^name$" }, "{\n  \"root//app:bin\": {\n    \"name\": \"bin\"\n  }\n}\n");
    try expectEveryAllocationFails(&ms, "uquery", &.{ "//lib:a + //lib:b", "--cell", "root" }, "root//lib:a\nroot//lib:b\n");

    // The universe `//...` when none is given, without the package `odd`, which holds a target that depends on one the graph lacks.
    var whole: kit.MemStore = .{};
    defer whole.deinit();
    _ = try populate(&whole, fx.packages[0..5]);
    try expectEveryAllocationFails(&whole, "rdeps", &.{ "//chain:n3", "--cell", "root" }, "root//chain:n0\nroot//chain:n1\nroot//chain:n2\nroot//chain:n3\n");
}

test "commands_read_only_the_object_store: every read is of a key of the graph's space or of a table, and nothing is written" {
    var ms: kit.MemStore = .{};
    defer ms.deinit();
    _ = try populate(&ms, &fx.packages);
    const argvs = [_]struct { []const u8, []const []const u8 }{
        .{ "deps", &.{ "//app:bin", "--cell", "root" } },
        .{ "rdeps", &.{ "//lib:c", "--cell", "root", "--universe", "//app/..." } },
        .{ "owners", &.{ "lib/c.c", "--cell", "root" } },
        .{ "targets", &.{ "//lib/...", "--cell", "root", "--json" } },
        .{ "uquery", &.{ "//lib:a", "--cell", "root", "--output-attribute", "name" } },
        .{ "deps", &.{ "//lib:a", "--cell", "root", "--trunk", "1" } },
    };
    for (argvs) |a| {
        var r = exec(t.allocator, &ms, a[0], a[1]);
        defer r.deinit();
        try t.expectEqual(command.exit_ok, r.code);
        try t.expectEqualStrings("", r.err.written());
    }
    try t.expect(ms.log.items.len > 0);
    for (ms.log.items) |key| {
        try t.expect(std.mem.startsWith(u8, key, "graph/main/") or std.mem.startsWith(u8, key, "cas/l/"));
    }
}
