//! json_graph.zig: a graph printed by `buck2 uquery --output-all-attributes --json`, read into memory and queried, and every refusal of
//! an input that is not such a graph. Each case that loads is also run with each allocation failing in turn.

const std = @import("std");
const query = @import("query.zig");
const json_graph = @import("json_graph.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// Two cells: `root` (the packages `app`, `cfg`, `lib` and the root package) and `crates` (`crates//c`), each node as Buck2 prints it.
const two_cells =
    \\{
    \\  "root//app:bin": {
    \\    "buck.type": "cxx_binary",
    \\    "buck.deps": ["root//lib:a", "crates//c:c"],
    \\    "buck.configuration_deps": ["root//cfg:linux"],
    \\    "buck.package": "root//app:BUCK",
    \\    "buck.oncall": "team",
    \\    "buck.tree_modifiers": ["root//cfg:linux"],
    \\    "name": "bin",
    \\    "srcs": ["root//app/main.c", "root//app/main.c", "root//app:gen", "root//app/..."],
    \\    "headers": {"root//app/h.h": "h.h"},
    \\    "visibility": ["root//app/vis.c"],
    \\    "labels": ["prod", "ci"],
    \\    "tests": ["root//app:test", 3, "not a label"],
    \\    "count": 2,
    \\    "ratio": 0.5,
    \\    "flags": {"__type": "selector", "entries": {"root//cfg:linux": ["-l"], "DEFAULT": ["-d"]}},
    \\    "joined": {"__type": "concat", "items": [["-a"], ["-b"]]},
    \\    "broken": {"__type": "select_fail", "message": "no match"},
    \\    "never": {"__type": "select_incompatible", "message": "incompatible"},
    \\    "env": {"Z": "z", "K": null, "T": true}
    \\  },
    \\  "root//app:test": {"buck.type": "cxx_test", "buck.deps": ["root//app:bin"], "buck.package": "root//app:TARGETS"},
    \\  "root//lib:a": {"buck.type": "cxx_library", "buck.deps": [], "buck.package": 7, "srcs": ["root//lib/a.c"]},
    \\  "root//:top": {"buck.type": "filegroup", "buck.deps": ["root//app:bin"], "srcs": ["root///top.txt"]},
    \\  "root//cfg:linux": {"buck.type": "config_setting", "buck.deps": [], "buck.package": "BUCK"},
    \\  "crates//c:c": {"buck.type": "rust_library", "buck.deps": [], "labels": ["ci"]}
    \\}
;

/// The labels `q` answers over `json`, one per line, or the failure's text.
fn answer(a: Allocator, json: []const u8, q: []const u8) ![]const u8 {
    var f: query.Failure = .{};
    const g = json_graph.load(a, json, "root", &f) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => return std.mem.concat(a, u8, &.{ "load: ", f.chain[0] }),
    };
    const result = query.evaluate(a, q, g.options(), &f) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.QueryFailed => return std.mem.concat(a, u8, &.{ "query: ", f.chain[f.chain.len - 1] }),
    };
    var w: std.Io.Writer.Allocating = .init(a);
    query.output.write(a, &w.writer, result, .{}, &g.resolver, &f) catch |err| switch (err) {
        error.OutOfMemory, error.WriteFailed => return error.OutOfMemory,
        error.QueryFailed => return std.mem.concat(a, u8, &.{ "output: ", f.chain[0] }),
    };
    return w.written();
}

fn answerFailing(a: Allocator, json: []const u8, q: []const u8, want: []const u8) !void {
    const got = try answer(a, json, q);
    try t.expectEqualStrings(want, got);
}

/// Checks that `q` over `json` answers `want`, and that with each allocation failing in turn it answers `error.OutOfMemory`.
fn expectAnswer(json: []const u8, q: []const u8, want: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try t.expectEqualStrings(want, try answer(arena.allocator(), json, q));
    var i: usize = 0;
    while (true) : (i += 1) {
        var inner: std.heap.ArenaAllocator = .init(t.allocator);
        defer inner.deinit();
        var failing = t.FailingAllocator.init(inner.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        const got = answer(failing.allocator(), json, q) catch |err| {
            try t.expectEqual(error.OutOfMemory, err);
            continue;
        };
        try t.expectEqualStrings(want, got);
        break;
    }
}

test "a dependency closure and a recursive pattern over two cells" {
    try expectAnswer(two_cells, "deps(//app:bin)", "crates//c:c\nroot//lib:a\nroot//app:bin\n");
    try expectAnswer(two_cells, "crates//...", "crates//c:c\n");
    try expectAnswer(two_cells, "//...", "root//:top\nroot//app:bin\nroot//app:test\nroot//cfg:linux\nroot//lib:a\n");
    try expectAnswer(two_cells, "rdeps(//..., //app:bin)", "root//app:test\nroot//:top\nroot//app:bin\n");
}

test "the attributes a filter reads, the kind and the tests" {
    try expectAnswer(two_cells, "attrfilter(labels, ci, //... + crates//...)", "root//app:bin\ncrates//c:c\n");
    try expectAnswer(two_cells, "kind('^cxx_', //...)", "root//app:bin\nroot//app:test\nroot//lib:a\n");
    try expectAnswer(two_cells, "testsof(//app:bin)", "root//app:test\n");
    try expectAnswer(two_cells, "attrfilter(count, '2', //...)", "root//app:bin\n");
}

test "the input files: a package's source, the root package's, a dict key's; never a visibility pattern, a label or a pattern" {
    try expectAnswer(two_cells, "inputs(//app:bin)", "app/main.c\napp/h.h\n");
    try expectAnswer(two_cells, "owner(top.txt)", "root//:top\n");
    try expectAnswer(two_cells, "owner(app/vis.c)", "");
    try expectAnswer(two_cells, "owner(lib/a.c)", "root//lib:a\n");
}

test "every shape of attribute value, and the special attributes of a node" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: query.Failure = .{};
    const g = try json_graph.load(a, two_cells, "root", &f);
    const bin = g.memory.packages[0].nodes[0];
    try t.expectEqualStrings("cxx_binary", bin.rule_type);
    try t.expectEqualStrings("BUCK", bin.buildfile);
    try t.expectEqualStrings("team", bin.oncall.?);
    try t.expectEqualStrings("root//cfg:linux", bin.tree_modifiers.?.list[0].string);
    try t.expect(!bin.dep_kinds);
    try t.expectEqualStrings("linux", bin.configuration_deps[0].label.name);
    try t.expectEqualStrings("0.5", bin.attr("ratio").?.string);
    try t.expectEqual(2, bin.attr("count").?.int);
    const flags = bin.attr("flags").?.select;
    try t.expectEqualStrings("root//cfg:linux", flags.entries[0].key);
    try t.expectEqualStrings("-l", flags.entries[0].value.list[0].string);
    try t.expectEqualStrings("-d", flags.default.?.list[0].string);
    try t.expectEqualStrings("-b", bin.attr("joined").?.concat[1].list[0].string);
    try t.expectEqualStrings("no match", bin.attr("broken").?.select_fail);
    try t.expectEqualStrings("incompatible", bin.attr("never").?.select_incompatible);
    const env = bin.attr("env").?.dict;
    try t.expectEqualStrings("K", env[0].key.string);
    try t.expect(env[0].value == .none);
    try t.expect(env[1].value.bool);
    try t.expectEqualStrings("z", env[2].value.string);
    // The attributes sorted by name, none of Buck2's own.
    try t.expectEqualStrings("broken", bin.attrs[0].name);
    for (bin.attrs) |x| try t.expect(!std.mem.startsWith(u8, x.name, "buck."));
    const test_node = g.memory.packages[0].nodes[1];
    try t.expectEqualStrings("TARGETS", test_node.buildfile);
    try t.expect(test_node.oncall == null);
    try t.expect(test_node.tree_modifiers == null);
    // A `buck.package` that is not a string names the build file BUCK, and so does one with no separator.
    try t.expectEqualStrings("BUCK", g.memory.packages[1].nodes[0].buildfile);
    try t.expectEqualStrings("BUCK", g.memory.packages[3].nodes[0].buildfile);
}

test "an object that only looks like a select, a concatenation or a select failure is a dict" {
    const shapes =
        \\{"root//x:x": {"buck.type": "r", "buck.deps": [],
        \\  "a": {"__type": 1, "entries": {}},
        \\  "b": {"__type": "selector", "entries": {}, "more": 1},
        \\  "c": {"__type": "selector", "entries": []},
        \\  "d": {"__type": "selector", "other": {}},
        \\  "e": {"__type": "concat", "items": {}},
        \\  "f": {"__type": "concat", "other": []},
        \\  "g": {"__type": "select_fail", "message": 1},
        \\  "h": {"__type": "select_fail", "other": "m"},
        \\  "i": {"__type": "other", "message": "m"},
        \\  "j": {"__type": "selector", "entries": {"root//c:c": 1}},
        \\  "k": 12345678901234567890123
        \\}}
    ;
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: query.Failure = .{};
    const g = try json_graph.load(a, shapes, "root", &f);
    const n = g.memory.packages[0].nodes[0];
    for ([_][]const u8{ "a", "b", "c", "d", "e", "f", "g", "h", "i" }) |name| try t.expect(n.attr(name).? == .dict);
    try t.expect(n.attr("j").? == .select);
    try t.expect(n.attr("j").?.select.default == null);
    try t.expectEqualStrings("12345678901234567890123", n.attr("k").?.string);
    try t.expectEqualStrings("BUCK", n.buildfile);
    try t.expectEqual(0, n.tests.len);
}

test "a tests attribute that is not a list names no tests" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    var f: query.Failure = .{};
    const g = try json_graph.load(arena.allocator(), "{\"root//x:x\": {\"buck.type\": \"r\", \"buck.deps\": [], \"tests\": \"root//x:t\"}}", "root", &f);
    try t.expectEqual(0, g.memory.packages[0].nodes[0].tests.len);
}

test "the root cell is a cell even when no label names it" {
    try expectAnswer("{\"other//x:x\": {\"buck.type\": \"r\", \"buck.deps\": []}}", "other//...", "other//x:x\n");
}

test "a target that is not in the output is missing, as Buck2 has it" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    try answerFailing(arena.allocator(), two_cells, "//lib:b", "query: Unknown target `b` from package `root//lib`.");
}

/// Checks that loading `json` is refused with `want`.
fn expectRefused(json: []const u8, want: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var f: query.Failure = .{};
    try t.expectError(error.QueryFailed, json_graph.load(a, json, "root", &f));
    try t.expectEqual(query.Class.graph, f.class);
    try t.expectEqualStrings(want, f.chain[0]);
    var i: usize = 0;
    while (true) : (i += 1) {
        var inner: std.heap.ArenaAllocator = .init(t.allocator);
        defer inner.deinit();
        var failing = t.FailingAllocator.init(inner.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        var g: query.Failure = .{};
        const err = json_graph.load(failing.allocator(), json, "root", &g);
        if (err) |_| return error.TestUnexpectedResult else |e| if (e == error.QueryFailed) break;
    }
}

test "what is not a graph printed by uquery is refused, naming what" {
    try expectRefused("{", "the query output is not JSON (UnexpectedEndOfInput)");
    try expectRefused("[]", "the query output is not an object of targets");
    try expectRefused("{\"no label\": {}}", "`no label` in the query output is not a label");
    try expectRefused("{\"root//x:x\": []}", "the attributes of root//x:x are not an object");
    try expectRefused("{\"root//x:x\": {\"buck.deps\": []}}", "root//x:x has no buck.type string");
    try expectRefused("{\"root//x:x\": {\"buck.type\": 1, \"buck.deps\": []}}", "root//x:x has no buck.type string");
    try expectRefused("{\"root//x:x\": {\"buck.type\": \"r\"}}", "root//x:x has no buck.deps list");
    try expectRefused("{\"root//x:x\": {\"buck.type\": \"r\", \"buck.deps\": \"root//x:y\"}}", "buck.deps of root//x:x is not a list");
    try expectRefused("{\"root//x:x\": {\"buck.type\": \"r\", \"buck.deps\": [1]}}", "an entry of buck.deps of root//x:x is not a string");
    try expectRefused("{\"root//x:x\": {\"buck.type\": \"r\", \"buck.deps\": [\"y\"]}}", "`y` in the query output is not a label");
    try expectRefused(
        "{\"root//x:x\": {\"buck.type\": \"r\", \"buck.deps\": [\"root//x:gone\"]}}",
        "the query output has no node for root//x:gone, a dependency of root//x:x: query deps(...) of what it holds",
    );
    try expectRefused(
        "{\"root//x:x\": {\"buck.type\": \"r\", \"buck.deps\": [], \"buck.configuration_deps\": {}}}",
        "buck.configuration_deps of root//x:x is not a list",
    );
}

/// A graph wider than the first allocation of each list `load` grows: many cells, and a target whose input files are many keys of an
/// object and many entries of a list inside an object (whose dict value is that list).
fn wideGraph(a: Allocator) ![]const u8 {
    var s: std.ArrayList(u8) = .empty;
    try s.appendSlice(a, "{\"root//p:x\": {\"buck.type\": \"r\", \"buck.deps\": [], \"keys\": {");
    for (0..20) |i| try s.print(a, "{s}\"root//p/k{d}.c\": null", .{ if (i == 0) "" else ", ", i });
    try s.appendSlice(a, "}, \"values\": {\"root//p:gen\": [");
    for (0..20) |i| try s.print(a, "{s}\"root//p/v{d}.c\"", .{ if (i == 0) "" else ", ", i });
    try s.appendSlice(a, "]}}");
    for (0..20) |i| try s.print(a, ", \"c{d}//p:x\": {{\"buck.type\": \"r\", \"buck.deps\": []}}", .{i});
    try s.appendSlice(a, "}");
    return s.items;
}

test "a graph wider than any first allocation: every cell, every input file and every dict value read, and each allocation failing in turn is OutOfMemory" {
    var arena: std.heap.ArenaAllocator = .init(t.allocator);
    defer arena.deinit();
    const json = try wideGraph(arena.allocator());
    var i: usize = 0;
    while (true) : (i += 1) {
        var inner: std.heap.ArenaAllocator = .init(t.allocator);
        defer inner.deinit();
        var failing = t.FailingAllocator.init(inner.allocator(), .{ .fail_index = i, .resize_fail_index = 0 });
        var f: query.Failure = .{};
        const g = json_graph.load(failing.allocator(), json, "root", &f) catch |err| {
            try t.expectEqual(error.OutOfMemory, err);
            continue;
        };
        // The root cell and the twenty others.
        try t.expectEqual(21, g.resolver.cells.len);
        var x: ?query.graph.Node = null;
        for (g.memory.packages) |p| {
            if (std.mem.eql(u8, p.dir.cell, "root")) x = p.nodes[0];
        }
        // The forty files: twenty keys and twenty list entries; the label key is no file.
        try t.expectEqual(40, x.?.inputs.len);
        try t.expectEqual(20, x.?.attr("values").?.dict[0].value.list.len);
        break;
    }
}
