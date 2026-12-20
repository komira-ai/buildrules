//! mojo-versions (mojo_versions.zig): on the graph of examples/mojo/versions as this repository has it, the program prints its line, and
//! the side-by-side check accepts it beside the script's under the committed exclusions; on each defect the script flags in the part this
//! program holds, the program flags it with the script's message; and a query output that lacks what the check reads is flagged by name.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const nodes = @import("nodes.zig");
const mojo_versions = @import("mojo_versions.zig");

/// The line ci/mojo_versions.bxl prints when all holds.
const script_ok = "ok: examples/mojo/versions is built at each Mojo version with its graph and toolchain, and so is the package it imports; 8 packages of one version build as before\n";

const P0 = "buildrules//platforms:linux_x86_64";
const P1 = "buildrules//platforms:linux_x86_64_mojo_1_1_0";
const P2 = "buildrules//platforms:linux_x86_64_mojo_1_2_0";
const P3 = "buildrules//platforms:linux_x86_64_mojo_1_3_0";

fn expectProblems(o: *kit.Output, want: []const []const u8) !void {
    const a = o.a;
    const n = (try nodes.Nodes.parse(a, try o.text())).?;
    const got = try mojo_versions.problems(a, n);
    for (want, 0..) |w, k| {
        if (k >= got.len) {
            std.debug.print("missing problem {d}: {s}\n", .{ k, w });
            return error.TestExpectedEqual;
        }
        try t.expectEqualStrings(w, got[k]);
    }
    try t.expectEqual(want.len, got.len);
    // the same check with each allocation failing in turn
    try kit.sweepLib(@as([]const u8, try o.text()), checkOnce);
}

fn checkOnce(text: []const u8, a: std.mem.Allocator) anyerror!void {
    _ = try mojo_versions.problems(a, (try nodes.Nodes.parse(a, text)).?);
}

fn branch(o: *kit.Output, label: []const u8, attr: []const u8, v: []const u8) !*nodes.Value {
    return kit.branchOf(o.a, o.attr(label, attr), v);
}

test "the graph of examples/mojo/versions gives the program's line, which the side-by-side check accepts beside the script's" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var o = try kit.mojo(ar.allocator());
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("q.json", try o.text());
    const r = c.run(&.{ "mojo-versions", "q.json" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqualStrings(mojo_versions.ok_line, r.out);
    try t.expectEqual(@as(u8, 0), r.status);

    try c.put("exclusions.txt", @embedFile("exclusions.txt"));
    try c.put("old.txt", script_ok);
    try c.put("new.txt", r.out);
    const s = c.run(&.{ "side-by-side", "--exclusions", "exclusions.txt", "mojo_versions", "old.txt", "new.txt" });
    try t.expectEqualStrings("", s.err);
    try t.expectEqualStrings("excluded: mojo_versions: the program holds the part of the script the unconfigured graph answers and its line says so; the configured part (where each version's outputs go, the name of :conda, the configuration of the library app imports, the mojo_at cells, that each library analyses, the archive's pin against the table and the default outputs of the golden packages) is held by the script alone (docs/bxl-replacements.md)\n", s.out);
    try t.expectEqual(@as(u8, 0), s.status);
}

test "a library built with another version's toolchain is flagged, with the script's message" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var o = try kit.mojo(ar.allocator());
    (try branch(&o, kit.util, "toolchain", "1.2.0")).* = kit.str("toolchains//:mojo_1_1_0");
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("q.json", try o.text());
    const r = c.run(&.{ "mojo-versions", "q.json" });
    try t.expectEqualStrings(
        \\query_checks mojo-versions: 1 problem(s):
        \\  //examples/mojo/versions/util on buildrules//platforms:linux_x86_64_mojo_1_2_0:lib_ungated: is built with mojo_1_1_0, not the toolchain of Mojo 1.2.0
        \\
    , r.err);
    try t.expectEqualStrings("", r.out);
    try t.expectEqual(@as(u8, 1), r.status);
    try t.expectEqual(@as(u8, 1), c.runMute(&.{ "mojo-versions", "q.json" }));
}

test "a unit of another version or package, a graph of another version and a library that says another version are flagged" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var o = try kit.mojo(a);
    (try branch(&o, kit.app, "unit_id", "1.3.0")).* = kit.str("versions_app@0.1.0#mojo1.2.0/lib");
    (try branch(&o, kit.app, "unit_id", "1.1.0")).* = kit.str("other@0.1.0#mojo1.1.0/lib");
    try o.graph(kit.app, "1.1.0").put("mojo", kit.str("1.0.0"));
    o.graph(kit.util, "1.3.0").getPtr("toolchain").?.object.getPtr("mojo").?.* = kit.str("1.2.0");
    try o.graph(kit.util, "1.2.0").put("toolchain", kit.str("not a dict"));
    (try branch(&o, kit.util, "mojo", "1.0.0")).* = kit.str("1.1.0");
    try expectProblems(&o, &.{
        "//examples/mojo/versions/util on " ++ P0 ++ ":lib_ungated: says Mojo 1.1.0, not 1.0.0",
        "//examples/mojo/versions/app on " ++ P1 ++ ":lib_ungated: is the unit other@0.1.0#mojo1.1.0/lib, not the versions_app unit for Mojo 1.1.0",
        "//examples/mojo/versions/app on " ++ P1 ++ ":lib_ungated: is given the graph for Mojo 1.0.0, not 1.1.0",
        "//examples/mojo/versions/util on " ++ P2 ++ ":lib_ungated: is given a graph whose toolchain is Mojo unknown, not 1.2.0",
        "//examples/mojo/versions/app on " ++ P3 ++ ":lib_ungated: is the unit versions_app@0.1.0#mojo1.2.0/lib, not the versions_app unit for Mojo 1.3.0",
        "//examples/mojo/versions/util on " ++ P3 ++ ":lib_ungated: is given a graph whose toolchain is Mojo 1.2.0, not 1.3.0",
    });
}

test "a library that imports another target than util's, or whose closure names another unit of util, is flagged" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var o = try kit.mojo(a);
    (try branch(&o, kit.app, "closure_ids", "1.2.0")).* = try kit.obj(a, &.{.{ "versions_util", kit.str("versions_util@0.1.0#mojo1.1.0/lib") }});
    (try branch(&o, kit.app, "closure_ids", "1.3.0")).* = try kit.obj(a, &.{});
    (try branch(&o, kit.util, "unit_id", "1.1.0")).* = .{ .integer = 7 };
    try expectProblems(&o, &.{
        "//examples/mojo/versions/util on " ++ P1 ++ ":lib_ungated: `unit_id` for Mojo 1.1.0 is not a string",
        "//examples/mojo/versions/app on " ++ P1 ++ ": its closure names util as versions_util@0.1.0#mojo1.1.0/lib, not as util's unit for Mojo 1.1.0, unknown",
        "//examples/mojo/versions/app on " ++ P2 ++ ": its closure names util as versions_util@0.1.0#mojo1.1.0/lib, not as util's unit for Mojo 1.2.0, versions_util@0.1.0#mojo1.2.0/lib",
        "//examples/mojo/versions/app on " ++ P3 ++ ": its closure names util as nothing, not as util's unit for Mojo 1.3.0, versions_util@0.1.0#mojo1.3.0/lib",
    });

    var other = try kit.mojo(a);
    other.attr(kit.app, "deps").* = try kit.list(a, &.{kit.str("buildrules//examples/mojo/versions/reg:lib")});
    try expectProblems(&other, &.{
        "//examples/mojo/versions/app on " ++ P0 ++ ": imports [\"buildrules//examples/mojo/versions/reg:lib\"], not util's :lib",
        "//examples/mojo/versions/app on " ++ P1 ++ ": imports [\"buildrules//examples/mojo/versions/reg:lib\"], not util's :lib",
        "//examples/mojo/versions/app on " ++ P2 ++ ": imports [\"buildrules//examples/mojo/versions/reg:lib\"], not util's :lib",
        "//examples/mojo/versions/app on " ++ P3 ++ ": imports [\"buildrules//examples/mojo/versions/reg:lib\"], not util's :lib",
    });

    var two = try kit.mojo(a);
    two.attr(kit.app, "deps").* = try kit.list(a, &.{ kit.str("buildrules//examples/mojo/versions/util:lib"), kit.str("buildrules//examples/mojo/versions/util:lib") });
    var none = try kit.mojo(a);
    _ = none.attrs(kit.app).orderedRemove("deps");
    try expectProblems(&none, &.{
        "//examples/mojo/versions/app on " ++ P0 ++ ": imports nothing, not util's :lib",
        "//examples/mojo/versions/app on " ++ P1 ++ ": imports nothing, not util's :lib",
        "//examples/mojo/versions/app on " ++ P2 ++ ": imports nothing, not util's :lib",
        "//examples/mojo/versions/app on " ++ P3 ++ ": imports nothing, not util's :lib",
    });
    const shown = "imports [\"buildrules//examples/mojo/versions/util:lib\",\"buildrules//examples/mojo/versions/util:lib\"], not util's :lib";
    try expectProblems(&two, &.{
        "//examples/mojo/versions/app on " ++ P0 ++ ": " ++ shown,
        "//examples/mojo/versions/app on " ++ P1 ++ ": " ++ shown,
        "//examples/mojo/versions/app on " ++ P2 ++ ": " ++ shown,
        "//examples/mojo/versions/app on " ++ P3 ++ ": " ++ shown,
    });
}

test "a registry package that unpacks another version's archive, says another unit, takes other natives or is named by no closure is flagged" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var o = try kit.mojo(a);
    (try branch(&o, kit.prebuilt, "archive", "1.1.0")).* = kit.str("buildrules//examples/mojo/versions/reg:prebuilt_nsshim.conda");
    (try branch(&o, kit.prebuilt, "unit_id", "1.2.0")).* = kit.str("example/nsshim@0.1.0#mojo1.2.0/lib");
    (try branch(&o, kit.prebuilt, "natives", "1.3.0")).* = try kit.obj(a, &.{.{ "libnsshim.a", kit.str("00") }});
    (try branch(&o, kit.reg_lib, "closure_ids", "1.0.0")).* = try kit.obj(a, &.{});
    (try branch(&o, kit.reg_lib, "closure_ids", "1.2.0")).* = try kit.obj(a, &.{.{ "nsshim", kit.str("example/nsshim@0.1.0#mojo1.2.0/lib") }});
    try expectProblems(&o, &.{
        "//examples/mojo/versions/reg on " ++ P0 ++ ":lib_ungated: its closure names nsshim as nothing, not example/nsshim@0.1.0#mojo1.0.0/lib",
        "//examples/mojo/versions/reg:prebuilt_nsshim on " ++ P1 ++ ": unpacks prebuilt_nsshim.conda, not prebuilt_nsshim.conda_mojo_1_1_0",
        "//examples/mojo/versions/reg:prebuilt_nsshim on " ++ P1 ++ ": unpacks prebuilt_nsshim.conda, the archive of Mojo 1.0.0",
        "//examples/mojo/versions/reg:prebuilt_nsshim on " ++ P2 ++ ": says it is example/nsshim@0.1.0#mojo1.2.0/lib, not example/nsshim@0.2.0#mojo1.2.0/lib",
        "//examples/mojo/versions/reg on " ++ P2 ++ ":lib_ungated: its closure names nsshim as example/nsshim@0.1.0#mojo1.2.0/lib, not example/nsshim@0.2.0#mojo1.2.0/lib",
        "//examples/mojo/versions/reg:prebuilt_nsshim on " ++ P3 ++ ": takes the natives {\"libnsshim.a\":\"00\"} out of the archive, not {\"libnsshim.a\":\"b8e51a1605e0f6196849554ca24fa1aec50c98f6f0e400656fd2183d5927be60\"}",
    });
}

test "natives are compared as dicts: another count, another name, or a value that is no string differ" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const sha0 = "50909f5da9e22fd69a84215328b774559eccf03c5239543ca6be022ae4948655";
    const sha1 = "7b07e34cd389f11fae525977dc11d5c1f0ab45dfaf43b59fc47b958846e8f1f6";
    const sha2 = "2bd03cdb1a8fdc1ac277d681dc530319b143fd61fe223d04be95b01cd97b21dd";
    var o = try kit.mojo(a);
    (try branch(&o, kit.prebuilt, "natives", "1.0.0")).* = try kit.obj(a, &.{ .{ "libnsshim.a", kit.str(sha0) }, .{ "libx.a", kit.str("1") } });
    (try branch(&o, kit.prebuilt, "natives", "1.1.0")).* = try kit.obj(a, &.{.{ "liby.a", kit.str(sha1) }});
    (try branch(&o, kit.prebuilt, "natives", "1.2.0")).* = try kit.obj(a, &.{.{ "libnsshim.a", .{ .integer = 1 } }});
    try expectProblems(&o, &.{
        "//examples/mojo/versions/reg:prebuilt_nsshim on " ++ P0 ++ ": takes the natives {\"libnsshim.a\":\"" ++ sha0 ++ "\",\"libx.a\":\"1\"} out of the archive, not {\"libnsshim.a\":\"" ++ sha0 ++ "\"}",
        "//examples/mojo/versions/reg:prebuilt_nsshim on " ++ P1 ++ ": takes the natives {\"liby.a\":\"" ++ sha1 ++ "\"} out of the archive, not {\"libnsshim.a\":\"" ++ sha1 ++ "\"}",
        "//examples/mojo/versions/reg:prebuilt_nsshim on " ++ P2 ++ ": takes the natives {\"libnsshim.a\":1} out of the archive, not {\"libnsshim.a\":\"" ++ sha2 ++ "\"}",
    });
}

test "a graph without a prebuilt unit is flagged; units, natives and natives of other packages that are not the prebuilt's are passed over" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var o = try kit.mojo(a);
    // 1.0.0: the units hold things that are no unit and natives that are no list or of another package; the prebuilt's natives are still found.
    const units = &o.graph(kit.reg_lib, "1.0.0").getPtr("units").?.array;
    try units.insert(0, kit.str("not a unit"));
    try units.append(try kit.obj(a, &.{ .{ "kind", kit.str("lib") }, .{ "natives", kit.str("not a list") } }));
    try units.append(try kit.obj(a, &.{ .{ "kind", kit.str("lib") }, .{ "natives", try kit.list(a, &.{ kit.str("not a native"), try kit.obj(a, &.{ .{ "package", kit.str("other") }, .{ "soname", kit.str("libother.a") }, .{ "sha256", kit.str("1") } }) }) } }));
    try units.append(try kit.obj(a, &.{.{ "kind", kit.str("lib") }}));
    // 1.1.0: no unit is prebuilt; 1.2.0: the units are no list; 1.3.0: the graph has no units.
    o.graph(kit.reg_lib, "1.1.0").getPtr("units").?.array.items[0].object.getPtr("kind").?.* = kit.str("lib");
    try o.graph(kit.reg_lib, "1.2.0").put("units", kit.str("none"));
    _ = o.graph(kit.reg_lib, "1.3.0").orderedRemove("units");
    try expectProblems(&o, &.{
        "//examples/mojo/versions/reg on " ++ P1 ++ ":lib_ungated: the graph for Mojo 1.1.0 has no prebuilt unit",
        "//examples/mojo/versions/reg on " ++ P2 ++ ":lib_ungated: the graph for Mojo 1.2.0 has no prebuilt unit",
        "//examples/mojo/versions/reg on " ++ P3 ++ ":lib_ungated: the graph for Mojo 1.3.0 has no prebuilt unit",
    });
}

test "a query output without the targets, attributes, branches and shapes the check reads is flagged by name" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();

    var empty = kit.Output.init(a);
    try expectProblems(&empty, &.{
        "the query output has no buildrules//examples/mojo/versions/app:lib_ungated",
        "the query output has no buildrules//examples/mojo/versions/reg:prebuilt_nsshim",
    });

    var no_util = try kit.mojo(a);
    _ = no_util.targets.orderedRemove(kit.util);
    _ = no_util.graphs.orderedRemove(kit.util);
    _ = no_util.targets.orderedRemove(kit.reg_lib);
    _ = no_util.graphs.orderedRemove(kit.reg_lib);
    try expectProblems(&no_util, &.{
        "the query output has no buildrules//examples/mojo/versions/util:lib_ungated",
        "the query output has no buildrules//examples/mojo/versions/reg:lib_ungated",
    });

    // An attribute missing, a select with no branch for the version and no DEFAULT, a value of the wrong type, a graph that is no JSON object.
    var o = try kit.mojo(a);
    _ = o.attrs(kit.app).orderedRemove("mojo");
    var bare = try kit.selectOf(a, .{ kit.str("1.0.0"), kit.str("1.1.0"), kit.str("1.2.0"), kit.str("1.3.0") });
    _ = bare.object.getPtr("entries").?.object.orderedRemove("DEFAULT");
    _ = bare.object.getPtr("entries").?.object.orderedRemove("buildrules//platforms:mojo_is_1_1_0");
    o.attr(kit.util, "mojo").* = bare;
    (try branch(&o, kit.app, "closure_ids", "1.2.0")).* = kit.str("not a dict");
    (try branch(&o, kit.util, "toolchain", "1.3.0")).* = .{ .integer = 3 };
    _ = o.graphs.orderedRemove(kit.util);
    const texts = try kit.selectOf(a, .{ kit.str("{\"mojo\":\"1.0.0\",\"toolchain\":{\"mojo\":\"1.0.0\"}}"), kit.str("not json"), kit.str("[]"), kit.str("{\"mojo\":\"1.3.0\",\"toolchain\":{\"mojo\":\"1.3.0\"}}") });
    try o.attrs(kit.util).put("graph", kit.str(try std.json.Stringify.valueAlloc(a, texts, .{})));
    _ = o.graphs.orderedRemove(kit.reg_lib);
    try expectProblems(&o, &.{
        "//examples/mojo/versions/app on " ++ P0 ++ ":lib_ungated: has no attribute `mojo`",
        "//examples/mojo/versions/util on " ++ P0 ++ ":lib_ungated: `mojo` has no branch for Mojo 1.0.0 and no DEFAULT",
        "//examples/mojo/versions/app on " ++ P1 ++ ":lib_ungated: has no attribute `mojo`",
        "//examples/mojo/versions/util on " ++ P1 ++ ":lib_ungated: `graph` for Mojo 1.1.0 is not a JSON object",
        "//examples/mojo/versions/util on " ++ P1 ++ ":lib_ungated: `mojo` has no branch for Mojo 1.1.0 and no DEFAULT",
        "//examples/mojo/versions/app on " ++ P2 ++ ":lib_ungated: has no attribute `mojo`",
        "//examples/mojo/versions/util on " ++ P2 ++ ":lib_ungated: `graph` for Mojo 1.2.0 is not a JSON object",
        "//examples/mojo/versions/app on " ++ P2 ++ ": `closure_ids` for Mojo 1.2.0 is not a dict",
        "//examples/mojo/versions/app on " ++ P3 ++ ":lib_ungated: has no attribute `mojo`",
        "//examples/mojo/versions/util on " ++ P3 ++ ":lib_ungated: `toolchain` for Mojo 1.3.0 is not a string",
        "//examples/mojo/versions/reg on " ++ P0 ++ ":lib_ungated: has no attribute `graph`",
        "//examples/mojo/versions/reg on " ++ P1 ++ ":lib_ungated: has no attribute `graph`",
        "//examples/mojo/versions/reg on " ++ P2 ++ ":lib_ungated: has no attribute `graph`",
        "//examples/mojo/versions/reg on " ++ P3 ++ ":lib_ungated: has no attribute `graph`",
    });
}

test "each attribute the check reads, missing from its target, is flagged by name at each version" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const reads = [_]struct { []const u8, []const u8 }{
        .{ kit.app, "closure_ids" },  .{ kit.app, "deps" },          .{ kit.app, "graph" },         .{ kit.app, "mojo" },
        .{ kit.app, "toolchain" },    .{ kit.app, "unit_id" },       .{ kit.util, "graph" },        .{ kit.util, "mojo" },
        .{ kit.util, "toolchain" },   .{ kit.util, "unit_id" },      .{ kit.reg_lib, "closure_ids" }, .{ kit.reg_lib, "graph" },
        .{ kit.prebuilt, "archive" }, .{ kit.prebuilt, "natives" },  .{ kit.prebuilt, "unit_id" },
    };
    for (reads) |r| {
        var o = try kit.mojo(a);
        if (std.mem.eql(u8, r[1], "graph")) {
            _ = o.graphs.orderedRemove(r[0]);
        } else {
            _ = o.attrs(r[0]).orderedRemove(r[1]);
        }
        const n = (try nodes.Nodes.parse(a, try o.text())).?;
        const got = try mojo_versions.problems(a, n);
        const want = if (std.mem.eql(u8, r[1], "deps")) "imports nothing, not util's :lib" else try std.fmt.allocPrint(a, "has no attribute `{s}`", .{r[1]});
        var found: usize = 0;
        for (got) |g| {
            if (std.mem.endsWith(u8, g, want)) found += 1;
        }
        // once a version, each where the attribute's target is read
        if (found != 4) {
            std.debug.print("{s} without {s}: {d} problems end `{s}`, not 4\n", .{ r[0], r[1], found, want });
            for (got) |g| std.debug.print("  {s}\n", .{g});
            return error.TestExpectedEqual;
        }
        try kit.sweepLib(@as([]const u8, try o.text()), checkOnce);
    }
}

test "every allocation of the check, failed in turn, ends the run with status 1" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var c = kit.Case.init();
    defer c.deinit();
    var o = try kit.mojo(ar.allocator());
    try c.put("q.json", try o.text());
    const ok = try kit.sweep(&c, &.{ "mojo-versions", "q.json" });
    try t.expectEqualStrings(mojo_versions.ok_line, ok.out);
    // and a run with a problem of every kind the registry and the chain have
    (try branch(&o, kit.prebuilt, "archive", "1.1.0")).* = kit.str("buildrules//examples/mojo/versions/reg:prebuilt_nsshim.conda");
    (try branch(&o, kit.prebuilt, "natives", "1.3.0")).* = try kit.obj(ar.allocator(), &.{});
    (try branch(&o, kit.util, "toolchain", "1.2.0")).* = kit.str("toolchains//:mojo_1_1_0");
    try c.put("q.json", try o.text());
    const red = try kit.sweep(&c, &.{ "mojo-versions", "q.json" });
    try t.expectEqual(@as(u8, 1), red.status);
}
