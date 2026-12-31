//! `compare` (compare.zig) over outputs written here: each kind of difference reported on its own, the order of the members of a set
//! (and of a select's branch and a concatenation's part of one) not a difference, the order of any other list a difference, and a refusal
//! of output that is not an object of objects.

const std = @import("std");
const Allocator = std.mem.Allocator;
const compare = @import("compare.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// The differences of `buck2` against `engine` (`failed` the engine's failed packages; `sets` the set-valued `node attribute` pairs),
/// one line each: `kind node attribute buck2 engine`, then `nodes N`.
fn differences(a: Allocator, buck2: []const u8, engine: []const u8, failed: []const compare.Failed, sets: []const [2][]const u8) ![]const u8 {
    var s: compare.Sets = .{};
    for (sets) |x| try s.add(a, x[0], x[1]);
    const theirs = try std.json.parseFromSliceLeaky(std.json.Value, a, buck2, .{});
    const ours = try std.json.parseFromSliceLeaky(std.json.Value, a, engine, .{});
    var why: []const u8 = "";
    const r = try compare.compare(a, theirs, .{ .nodes = ours.object, .failed = failed, .sets = &s }, &why);
    var out: std.Io.Writer.Allocating = .init(a);
    for (r.differences) |d| try out.writer.print("{s} {s} {s} {s} {s}\n", .{ d.kind.word(), d.node, d.attribute, d.buck2, d.engine });
    try out.writer.print("nodes {d}\n", .{r.nodes});
    return out.written();
}

test "check_corpus compare: an extra node, a missing node and a differing attribute are each reported, on their own" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const buck2 =
        \\{"r//:same": {"out": "x"}, "r//:gone": {"out": "y"}, "r//:diff": {"out": "1", "only_buck2": true}}
    ;
    const engine =
        \\{"r//:same": {"out": "x"}, "r//:diff": {"out": "2", "only_engine": [1]}, "r//:new": {"out": "z"}}
    ;
    try t.expectEqualStrings(
        \\missing node r//:gone  present absent
        \\attribute r//:diff out "1" "2"
        \\attribute r//:diff only_buck2 true absent
        \\attribute r//:diff only_engine absent [1]
        \\extra node r//:new  absent present
        \\nodes 3
        \\
    , try differences(a, buck2, engine, &.{}, &.{}));
}

test "check_corpus compare: the same targets with the same attributes are no difference, whatever the order of their keys" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const buck2 =
        \\{"r//:a": {"n": null, "b": false, "i": 3, "f": 1.5, "big": 123456789012345678901234567890, "s": "x", "l": [1, [2]], "o": {"k": "v", "j": 1}}}
    ;
    const engine =
        \\{"r//:a": {"o": {"j": 1, "k": "v"}, "l": [1, [2]], "s": "x", "big": 123456789012345678901234567890, "f": 1.5, "i": 3, "b": false, "n": null}}
    ;
    try t.expectEqualStrings("nodes 1\n", try differences(a, buck2, engine, &.{}, &.{}));
}

test "check_corpus compare: a value of another kind or another value is a difference, for each kind of JSON value" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const buck2 =
        \\{"r//:a": {"n": null, "b": true, "i": 3, "f": 1.5, "big": 123456789012345678901234567890, "s": "x", "l": [1, 2], "m": [1], "o": {"k": 1}, "p": {"k": 1}, "q": {"k": 1},
        \\ "kb": true, "ki": 3, "kf": 1.5, "kbig": 123456789012345678901234567890, "ks": "x", "kl": [1], "ko": {"k": 1}}}
    ;
    const engine =
        \\{"r//:a": {"n": 0, "b": false, "i": 4, "f": 2.5, "big": 123456789012345678901234567891, "s": "y", "l": [2, 1], "m": [1, 1], "o": {"k": 2}, "p": {"j": 1}, "q": {"k": 1, "j": 2},
        \\ "kb": "x", "ki": "x", "kf": "x", "kbig": "x", "ks": 1, "kl": "x", "ko": "x"}}
    ;
    try t.expectEqualStrings(
        \\attribute r//:a n null 0
        \\attribute r//:a b true false
        \\attribute r//:a i 3 4
        \\attribute r//:a f 1.5 2.5
        \\attribute r//:a big 123456789012345678901234567890 123456789012345678901234567891
        \\attribute r//:a s "x" "y"
        \\attribute r//:a l [1,2] [2,1]
        \\attribute r//:a m [1] [1,1]
        \\attribute r//:a o {"k":1} {"k":2}
        \\attribute r//:a p {"k":1} {"j":1}
        \\attribute r//:a q {"k":1} {"k":1,"j":2}
        \\attribute r//:a kb true "x"
        \\attribute r//:a ki 3 "x"
        \\attribute r//:a kf 1.5 "x"
        \\attribute r//:a kbig 123456789012345678901234567890 "x"
        \\attribute r//:a ks "x" 1
        \\attribute r//:a kl [1] "x"
        \\attribute r//:a ko {"k":1} "x"
        \\nodes 1
        \\
    , try differences(a, buck2, engine, &.{}, &.{}));
}

test "check_corpus compare: the order of a set's members alone is no difference, a member more or another member is, and other lists keep their order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const buck2 =
        \\{"r//:a": {"names": ["a", "b", "a"], "srcs": ["1", "2"], "more": ["a"], "other": ["a", "b"], "plain": "a"},
        \\ "r//:b": {"names": ["a", "b"]}}
    ;
    const engine =
        \\{"r//:a": {"names": ["b", "a", "a"], "srcs": ["2", "1"], "more": ["a", "a"], "other": ["a", "c"], "plain": "a"},
        \\ "r//:b": {"names": ["b", "a"]}}
    ;
    const sets = [_][2][]const u8{ .{ "r//:a", "names" }, .{ "r//:a", "more" }, .{ "r//:a", "other" }, .{ "r//:a", "plain" } };
    try t.expectEqualStrings(
        \\attribute r//:a srcs ["1","2"] ["2","1"]
        \\attribute r//:a more ["a"] ["a","a"]
        \\attribute r//:a other ["a","b"] ["a","c"]
        \\attribute r//:b names ["a","b"] ["b","a"]
        \\nodes 2
        \\
    , try differences(a, buck2, engine, &.{}, &sets));
}

test "check_corpus compare: a set's select branches and concatenation parts are each compared in any order, and not their order or keys" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const buck2 =
        \\{"r//:a": {
        \\  "sel": {"__type": "selector", "entries": {"DEFAULT": ["a", "b"], "r//:c": ["c", "d"]}},
        \\  "cat": {"__type": "concat", "items": [["a", "b"], {"__type": "selector", "entries": {"DEFAULT": ["x", "y"]}}]},
        \\  "keys": {"__type": "selector", "entries": {"DEFAULT": ["a"]}},
        \\  "count": {"__type": "selector", "entries": {"DEFAULT": ["a"]}},
        \\  "parts": {"__type": "concat", "items": [["a"], ["b"]]},
        \\  "shape": {"__type": "concat", "items": [["a"]]},
        \\  "kind": {"__type": "concat", "items": "a"},
        \\  "other": {"__type": "other", "entries": ["a", "b"]},
        \\  "typed": {"__type": 1, "entries": ["a", "b"]},
        \\  "untyped": {"entries": ["a", "b"]},
        \\  "flip": {"__type": "selector", "entries": {"DEFAULT": ["a"]}},
        \\  "short": {"__type": "concat", "items": [["a"]]},
        \\  "plain": ["x", "y"],
        \\  "diff": {"__type": "selector", "entries": {"DEFAULT": ["a"]}}
        \\}}
    ;
    const engine =
        \\{"r//:a": {
        \\  "sel": {"__type": "selector", "entries": {"r//:c": ["d", "c"], "DEFAULT": ["b", "a"]}},
        \\  "cat": {"__type": "concat", "items": [["b", "a"], {"__type": "selector", "entries": {"DEFAULT": ["y", "x"]}}]},
        \\  "keys": {"__type": "selector", "entries": {"r//:k": ["a"]}},
        \\  "count": {"__type": "selector", "entries": {"DEFAULT": ["a"], "r//:k": ["a"]}},
        \\  "parts": {"__type": "concat", "items": [["b"], ["a"]]},
        \\  "shape": {"__type": "concat", "items": {"0": ["a"]}},
        \\  "kind": {"__type": "concat", "items": "a"},
        \\  "other": {"__type": "other", "entries": ["b", "a"]},
        \\  "typed": {"__type": 1, "entries": ["b", "a"]},
        \\  "untyped": {"entries": ["b", "a"]},
        \\  "flip": {"__type": "selector", "entries": ["a"]},
        \\  "short": {"__type": "concat", "items": [["a"], ["b"]]},
        \\  "plain": {"__type": "selector", "entries": {"DEFAULT": ["x", "y"]}},
        \\  "diff": {"__type": "selector", "entries": {"DEFAULT": ["b"]}}
        \\}}
    ;
    const names = [_][]const u8{ "sel", "cat", "keys", "count", "parts", "shape", "kind", "other", "typed", "untyped", "flip", "short", "plain", "diff" };
    var sets: [names.len][2][]const u8 = undefined;
    for (names, &sets) |n, *s| s.* = .{ "r//:a", n };
    try t.expectEqualStrings(
        \\attribute r//:a keys {"__type":"selector","entries":{"DEFAULT":["a"]}} {"__type":"selector","entries":{"r//:k":["a"]}}
        \\attribute r//:a count {"__type":"selector","entries":{"DEFAULT":["a"]}} {"__type":"selector","entries":{"DEFAULT":["a"],"r//:k":["a"]}}
        \\attribute r//:a parts {"__type":"concat","items":[["a"],["b"]]} {"__type":"concat","items":[["b"],["a"]]}
        \\attribute r//:a shape {"__type":"concat","items":[["a"]]} {"__type":"concat","items":{"0":["a"]}}
        \\attribute r//:a other {"__type":"other","entries":["a","b"]} {"__type":"other","entries":["b","a"]}
        \\attribute r//:a typed {"__type":1,"entries":["a","b"]} {"__type":1,"entries":["b","a"]}
        \\attribute r//:a untyped {"entries":["a","b"]} {"entries":["b","a"]}
        \\attribute r//:a flip {"__type":"selector","entries":{"DEFAULT":["a"]}} {"__type":"selector","entries":["a"]}
        \\attribute r//:a short {"__type":"concat","items":[["a"]]} {"__type":"concat","items":[["a"],["b"]]}
        \\attribute r//:a plain ["x","y"] {"__type":"selector","entries":{"DEFAULT":["x","y"]}}
        \\attribute r//:a diff {"__type":"selector","entries":{"DEFAULT":["a"]}} {"__type":"selector","entries":{"DEFAULT":["b"]}}
        \\nodes 1
        \\
    , try differences(a, buck2, engine, &.{}, &sets));
}

test "check_corpus compare: the branches of a select of an attribute that is not a set keep their members' order" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const buck2 =
        \\{"r//:a": {"srcs": {"__type": "selector", "entries": {"DEFAULT": ["a", "b"]}}}}
    ;
    const engine =
        \\{"r//:a": {"srcs": {"__type": "selector", "entries": {"DEFAULT": ["b", "a"]}}}}
    ;
    try t.expectEqualStrings(
        \\attribute r//:a srcs {"__type":"selector","entries":{"DEFAULT":["a","b"]}} {"__type":"selector","entries":{"DEFAULT":["b","a"]}}
        \\nodes 1
        \\
    , try differences(a, buck2, engine, &.{}, &.{}));
}

test "check_corpus compare: a package the engine failed is one difference, with Buck2's count of its targets, which are not missing nodes" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const buck2 =
        \\{"r//bad:x": {}, "r//bad:y": {}, "r//bad/sub:z": {}, "r//ok:o": {}}
    ;
    const failed = [_]compare.Failed{
        .{ .package = "r//bad", .message = "Error evaluating build file: `r//bad/BUCK`\nboom" },
        .{ .package = "r//none", .message = "gone" },
    };
    try t.expectEqualStrings(
        \\package r//bad  2 targets Error evaluating build file: `r//bad/BUCK` boom
        \\package r//none  0 targets gone
        \\missing node r//bad/sub:z  present absent
        \\missing node r//ok:o  present absent
        \\nodes 4
        \\
    , try differences(a, buck2, "{}", &failed, &.{}));
}

test "check_corpus compare: output that is not an object of targets, or a target whose attributes are not an object, is refused" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s: compare.Sets = .{};
    var why: []const u8 = "";
    const empty = try std.json.parseFromSliceLeaky(std.json.Value, a, "{}", .{});
    const list = try std.json.parseFromSliceLeaky(std.json.Value, a, "[]", .{});
    try t.expectError(error.Refused, compare.compare(a, list, .{ .nodes = empty.object, .sets = &s }, &why));
    try t.expectEqualStrings("the uquery output is not an object of targets", why);
    const bad = try std.json.parseFromSliceLeaky(std.json.Value, a, "{\"r//:a\": 1}", .{});
    try t.expectError(error.Refused, compare.compare(a, bad, .{ .nodes = empty.object, .sets = &s }, &why));
    try t.expectEqualStrings("the attributes of r//:a in the uquery output are not an object", why);
}

test "check_corpus compare: a kind is read back from its word, and a word of no kind is none; a label's package is before its last colon" {
    for (std.enums.values(compare.Kind)) |k| try t.expectEqual(k, compare.Kind.of(k.word()).?);
    try t.expectEqual(@as(?compare.Kind, null), compare.Kind.of("node"));
    try t.expectEqualStrings("r//a/b", compare.packageOf("r//a/b:c"));
    try t.expectEqualStrings("r//a", compare.packageOf("r//a"));
}

test "check_corpus compare: two differences are equal when each of their fields is" {
    const d: compare.Difference = .{ .kind = .attribute, .node = "r//:a", .attribute = "x", .buck2 = "1", .engine = "2" };
    try t.expect(d.eql(d));
    var e = d;
    e.kind = .extra_node;
    try t.expect(!d.eql(e));
    e = d;
    e.node = "r//:b";
    try t.expect(!d.eql(e));
    e = d;
    e.attribute = "y";
    try t.expect(!d.eql(e));
    e = d;
    e.buck2 = "3";
    try t.expect(!d.eql(e));
    e = d;
    e.engine = "3";
    try t.expect(!d.eql(e));
}

const Swept = struct {
    fn run(_: void, a: Allocator, _: bool) !void {
        const buck2 =
            \\{"r//bad:x": {}, "r//:a": {"names": ["a", "b"], "out": "1", "gone": 1}, "r//:m": {}}
        ;
        const engine =
            \\{"r//:a": {"names": ["b", "a"], "out": "2", "new": 2}, "r//:e": {}}
        ;
        const failed = [_]compare.Failed{.{ .package = "r//bad", .message = "boom" }};
        const got = try differences(a, buck2, engine, &failed, &.{.{ "r//:a", "names" }});
        try t.expectEqualStrings(
            \\package r//bad  1 targets boom
            \\attribute r//:a out "1" "2"
            \\attribute r//:a gone 1 absent
            \\attribute r//:a new absent 2
            \\missing node r//:m  present absent
            \\extra node r//:e  absent present
            \\nodes 3
            \\
        , got);
        // Each the first difference of its comparison, so the list grows for it.
        try t.expectEqualStrings("missing node r//:m  present absent\nnodes 1\n", try differences(a, "{\"r//:m\": {}}", "{}", &.{}, &.{}));
        try t.expectEqualStrings("attribute r//:a new absent 2\nnodes 1\n", try differences(a, "{\"r//:a\": {}}", "{\"r//:a\": {\"new\": 2}}", &.{}, &.{}));
    }
};

test "check_corpus compare: with each allocation refused in turn, the comparison runs out of memory or gives its differences" {
    try kit.sweep({}, Swept.run);
}

test "check_corpus compare: a refusal that cannot be written runs out of memory" {
    var buf: [0]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    const s: compare.Sets = .{};
    var why: []const u8 = "";
    const list: std.json.Value = .{ .array = std.json.Array.init(fba.allocator()) };
    try t.expectError(error.OutOfMemory, compare.compare(fba.allocator(), list, .{ .nodes = std.json.ObjectMap.init(fba.allocator()), .sets = &s }, &why));
}
