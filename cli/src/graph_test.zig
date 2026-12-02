//! graph: `buildrules graph` reaches the build graph tables' command (graphstore/graph_cmd.zig, whose own tests hold what each subcommand
//! does): the top-level usage lists it, `graph --help` prints its flags, a usage error is exit 2, and `graph from-buck2` writes the tables of a
//! uquery output into a directory store and prints the manifest.

const std = @import("std");
const kit = @import("testkit.zig");
const graph_cmd = @import("buck2_graph").cmd;
const t = std.testing;

test "graph: listed in the usage, its own help, and a usage error" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const top = h.run(&.{"--help"});
    try t.expect(kit.contains(top.out, "\n  graph   `graph from-buck2` / `graph check`"));
    const help = h.run(&.{ "graph", "--help" });
    try t.expectEqual(@as(u8, 0), help.code);
    try t.expectEqualStrings(graph_cmd.usage_text ++ "\n", help.out);
    const none = h.run(&.{"graph"});
    try t.expectEqual(@as(u8, 2), none.code);
    try t.expect(std.mem.startsWith(u8, none.err, "buildrules: graph: no subcommand\n"));
}

test "graph: from-buck2 writes the tables of a uquery output and the head names its manifest" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put("repo/a/a.zig", "const a = 1;\n");
    try h.put("q.json",
        \\{"buildrules//a:a":{"buck.type":"zig_test","buck.deps":["buildrules//b:b"],"src":"buildrules//a/a.zig"},
        \\ "buildrules//b:b":{"buck.type":"zig_module","buck.deps":[]}}
    );
    const r = h.run(&.{ "graph", "from-buck2", "--uquery", "q.json", "--cell", "buildrules", "--trunk", "1", "--out", "o", "--repo", "repo" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("", r.err);
    try t.expect(std.mem.startsWith(u8, r.out, "manifest "));
    try t.expect(kit.contains(r.out, "\ntrunk 1\ngraph: 2 targets, 1 edges, 1 files\n"));
    const hex = r.out["manifest ".len..][0..64];
    try t.expect(kit.contains(h.read("o/graph/main/head"), hex));
}
