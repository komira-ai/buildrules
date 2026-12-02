//! graph_cmd_unit: `buildrules graph compact` through `graph_cmd.run` and `main.run` over a directory store in a temporary directory: the JSON it
//! prints for a compaction that runs, one that is reused and one whose trigger is not met, the head as the default manifest, every usage error
//! by name with exit 2, and a failure of the library as exit 1 with the error's name.
//! Red if a flag is read wrongly, a usage error exits other than 2, a library error is not named, or the printed line is not the outcome.

const std = @import("std");
const graph = @import("graph");
const graph_cmd = @import("graph_cmd.zig");
const kit = @import("testkit.zig");
const main = @import("main.zig");
const t = std.testing;

const zeros = "0" ** 64;

const Setup = struct { h: *kit.Harness, manifest: graph.Digest };

/// A store at `store/` holding two level-0 tables of the table `deps`, the manifest over them (trunk 0) and a head naming it.
fn setup() !Setup {
    const h = try kit.Harness.create();
    errdefer h.destroy();
    try h.tmp.dir.makePath("store");
    var root = try h.tmp.dir.openDir("store", .{});
    defer root.close();
    var ds = graph.DirStore.init(h.a(), root);
    const store = ds.store();
    const first = try table(h, store, &.{ .{ .key = "a", .value = "1" }, .{ .key = "c", .value = "3" } });
    const second = try table(h, store, &.{ .{ .key = "b", .value = "2" }, .{ .key = "d", .value = "4" } });
    const m = graph.Manifest{ .trunk = 0, .tables = &.{ second, first }, .schema = &.{.{ .table = "deps", .version = 1 }} };
    const d = try graph.manifest.put(h.a(), store, "main", &m);
    _ = try graph.head.advance(h.a(), store, "main", .{ .trunk = 0, .manifest = d });
    return .{ .h = h, .manifest = d };
}

fn table(h: *kit.Harness, store: graph.ObjectStore, entries: []const graph.table.Entry) !graph.manifest.TableRef {
    var aw: std.Io.Writer.Allocating = .init(h.a());
    var w = graph.table.TableWriter.init(h.a(), &aw.writer, .{});
    for (entries) |e| try w.add(e.key, e.value);
    try w.finish();
    const bytes = aw.written();
    const d = graph.object_store.tagOf(bytes);
    const key = try std.fmt.allocPrint(h.a(), "cas/l/{x}", .{d[0..]});
    try store.put_create_only(key, bytes);
    return .{ .name = "deps", .level = 0, .key = key, .sha256 = d, .size = bytes.len, .first_key = entries[0].key, .last_key = entries[entries.len - 1].key, .kind = .delta };
}

/// `graph_cmd.run` with the output streams emptied first.
fn go(s: Setup, args: []const []const u8) u8 {
    s.h.out.clearRetainingCapacity();
    s.h.err.clearRetainingCapacity();
    return graph_cmd.run(&s.h.ctx, args);
}

const base = [_][]const u8{ "compact", "--store", "store", "--space", "main", "--level", "0", "--l0-tables", "2" };

fn withFlags(s: Setup, extra: []const []const u8) ![]const []const u8 {
    return std.mem.concat(s.h.a(), []const u8, &.{ &base, extra });
}

fn hex(d: graph.Digest) [64]u8 {
    return std.fmt.bytesToHex(d, .lower);
}

fn expectUsage(s: Setup, args: []const []const u8, needle: []const u8) !void {
    try t.expectEqual(@as(u8, 2), go(s, args));
    try t.expectEqualStrings("", s.h.out.written());
    try t.expect(kit.contains(s.h.err.written(), needle));
}

test "a level that meets its trigger is compacted: one JSON line with the job and the replacement manifest, reused false, and the head is not moved" {
    const s = try setup();
    defer s.h.destroy();
    try t.expectEqual(@as(u8, 0), go(s, &base));
    const out = s.h.out.written();
    try t.expect(std.mem.startsWith(u8, out, "{\"job\":\""));
    try t.expect(std.mem.endsWith(u8, out, "\",\"reused\":false}\n"));
    try t.expectEqualStrings("", s.h.err.written());
    // The manifest it names is in the store, one level up, and the head still names the one compacted.
    const mhex = out["{\"job\":\"".len + 64 + "\",\"manifest\":\"".len ..][0..64];
    var d: graph.Digest = undefined;
    _ = try std.fmt.hexToBytes(&d, mhex);
    var root = try s.h.tmp.dir.openDir("store", .{});
    defer root.close();
    var ds = graph.DirStore.init(s.h.a(), root);
    const store = ds.store();
    const m = try graph.manifest.read(s.h.a(), store, "main", d);
    try t.expectEqual(@as(usize, 1), m.manifest.tables.len);
    try t.expectEqual(@as(u32, 1), m.manifest.tables[0].level);
    const head = try graph.head.read(s.h.a(), store, "main");
    try t.expectEqualSlices(u8, &s.manifest, &head.head.manifest);
}

test "the same compaction run again prints the same job and manifest with reused true" {
    const s = try setup();
    defer s.h.destroy();
    try t.expectEqual(@as(u8, 0), go(s, &base));
    const first = try s.h.a().dupe(u8, s.h.out.written());
    try t.expectEqual(@as(u8, 0), go(s, &base));
    const again = s.h.out.written();
    try t.expectEqualStrings(first[0 .. first.len - "false}\n".len], again[0 .. again.len - "true}\n".len]);
    try t.expect(std.mem.endsWith(u8, again, "\"reused\":true}\n"));
}

test "a level below its trigger prints {\"job\":null} and exits 0" {
    const s = try setup();
    defer s.h.destroy();
    try t.expectEqual(@as(u8, 0), go(s, &[_][]const u8{ "compact", "--store", "store", "--space", "main", "--level", "0", "--l0-tables", "3" }));
    try t.expectEqualStrings("{\"job\":null}\n", s.h.out.written());
    try t.expectEqualStrings("", s.h.err.written());
}

test "--at names the manifest to compact (the head is not read), and --table, the thresholds and --retain are accepted" {
    const s = try setup();
    defer s.h.destroy();
    const at = hex(s.manifest);
    const extra = [_][]const u8{ "--at", &at, "--table", "deps", "--retain", &at, "--retain", &at, "--level-bytes", "1000", "--level-ratio", "4", "--table-bytes", "1048576" };
    try t.expectEqual(@as(u8, 0), go(s, try withFlags(s, &extra)));
    try t.expect(std.mem.endsWith(u8, s.h.out.written(), "\",\"reused\":false}\n"));
    // A space with no head still compacts a manifest named by --at: the head is read only when --at is absent.
    try s.h.tmp.dir.deleteFile("store/graph/main/head");
    try t.expectEqual(@as(u8, 0), go(s, try withFlags(s, &.{ "--at", &at, "--table-bytes", "1048576" })));
    try t.expect(std.mem.endsWith(u8, s.h.out.written(), "\",\"reused\":true}\n"));
    try t.expectEqual(@as(u8, 1), go(s, &base));
    try t.expectEqualStrings("buildrules: graph compact: NotFound\n", s.h.err.written());
}

test "each missing required flag is a usage error naming it" {
    const s = try setup();
    defer s.h.destroy();
    try expectUsage(s, &.{ "compact", "--space", "main", "--level", "0" }, "--store is needed");
    try expectUsage(s, &.{ "compact", "--store", "store", "--level", "0" }, "--space is needed");
    try expectUsage(s, &.{ "compact", "--store", "store", "--space", "main" }, "--level is needed");
    try expectUsage(s, &.{"compact"}, "--level is needed");
}

test "an unknown flag, a flag without its value, a bad number and a bad digest are usage errors naming the flag" {
    const s = try setup();
    defer s.h.destroy();
    try expectUsage(s, try withFlags(s, &.{ "--bogus", "1" }), "unknown flag --bogus");
    try expectUsage(s, try withFlags(s, &.{"--bogus"}), "unknown flag --bogus");
    try expectUsage(s, try withFlags(s, &.{"--retain"}), "--retain needs a value");
    try expectUsage(s, &.{ "compact", "--store" }, "--store needs a value");
    try expectUsage(s, try withFlags(s, &.{ "--table-bytes", "x" }), "--table-bytes: x is not a number");
    try expectUsage(s, try withFlags(s, &.{ "--level-ratio", "-1" }), "--level-ratio: -1 is not a number");
    try expectUsage(s, &.{ "compact", "--store", "store", "--space", "main", "--level", "4294967296" }, "--level: 4294967296 is not a number");
    try expectUsage(s, try withFlags(s, &.{ "--at", "abc" }), "--at: abc is not 64 lowercase hex digits");
    try expectUsage(s, try withFlags(s, &.{ "--at", "A" ** 64 }), "--at: " ++ "A" ** 64 ++ " is not 64 lowercase hex digits");
    try expectUsage(s, try withFlags(s, &.{ "--retain", "z" ** 64 }), "--retain: " ++ "z" ** 64 ++ " is not 64 lowercase hex digits");
    try expectUsage(s, try withFlags(s, &.{ "--retain", zeros ++ "0" }), "is not 64 lowercase hex digits");
}

test "a long --retain list is read whole, and an allocation failure for it is exit 1 with its name" {
    const s = try setup();
    defer s.h.destroy();
    // Every retained manifest is read before anything is written: with the store's manifest at the end of a long list of ones not in it,
    // the run stops at the first with NotFound; with only the store's manifest, many times over, it compacts.
    var args = std.ArrayList([]const u8).empty;
    try args.appendSlice(s.h.a(), &base);
    const good = hex(s.manifest);
    for (0..1000) |_| try args.appendSlice(s.h.a(), &.{ "--retain", &good });
    try t.expectEqual(@as(u8, 0), go(s, args.items));
    try t.expect(std.mem.startsWith(u8, s.h.out.written(), "{\"job\":\""));
    try args.appendSlice(s.h.a(), &.{ "--retain", zeros });
    try t.expectEqual(@as(u8, 1), go(s, args.items));
    try t.expectEqualStrings("buildrules: graph compact: NotFound\n", s.h.err.written());

    const a = s.h.ctx.a;
    defer s.h.ctx.a = a;
    var fa = std.testing.FailingAllocator.init(a, .{ .fail_index = 0 });
    s.h.ctx.a = fa.allocator();
    try t.expectEqual(@as(u8, 1), go(s, args.items));
    try t.expectEqualStrings("", s.h.out.written());
    try t.expectEqualStrings("buildrules: graph compact: OutOfMemory\n", s.h.err.written());
}

test "no subcommand and an unknown subcommand are usage errors that print the usage" {
    const s = try setup();
    defer s.h.destroy();
    try expectUsage(s, &.{}, "graph: the subcommand is `compact`");
    try expectUsage(s, &.{"merge"}, "usage: buildrules graph compact --store DIR");
    try expectUsage(s, &.{"--store"}, "graph: the subcommand is `compact`");
}

test "a failure of the library is exit 1 with the error's name" {
    const s = try setup();
    defer s.h.destroy();
    // A manifest that is not in the store.
    try t.expectEqual(@as(u8, 1), go(s, try withFlags(s, &.{ "--at", zeros })));
    try t.expectEqualStrings("buildrules: graph compact: NotFound\n", s.h.err.written());
    try t.expectEqualStrings("", s.h.out.written());
    // A retained manifest that is not in the store.
    try t.expectEqual(@as(u8, 1), go(s, try withFlags(s, &.{ "--retain", zeros })));
    try t.expectEqualStrings("buildrules: graph compact: NotFound\n", s.h.err.written());
    // A table the schema does not list.
    try t.expectEqual(@as(u8, 1), go(s, try withFlags(s, &.{ "--table", "nope" })));
    try t.expectEqualStrings("buildrules: graph compact: UnknownTable\n", s.h.err.written());
    // A threshold of 0.
    try t.expectEqual(@as(u8, 1), go(s, try withFlags(s, &.{ "--table-bytes", "0" })));
    try t.expectEqualStrings("buildrules: graph compact: BadConfig\n", s.h.err.written());
    // A store directory that does not exist, and a space with no head.
    try t.expectEqual(@as(u8, 1), go(s, &.{ "compact", "--store", "missing", "--space", "main", "--level", "0" }));
    try t.expectEqualStrings("buildrules: graph compact: FileNotFound\n", s.h.err.written());
    try t.expectEqual(@as(u8, 1), go(s, &.{ "compact", "--store", "store", "--space", "other", "--level", "0" }));
    try t.expectEqualStrings("buildrules: graph compact: NotFound\n", s.h.err.written());
}

test "buildrules graph --help prints the usage text, and the command is listed in the main usage" {
    const s = try setup();
    defer s.h.destroy();
    try t.expectEqual(@as(u8, 0), main.run(&s.h.ctx, &.{ "graph", "--help" }));
    try t.expect(kit.contains(s.h.out.written(), graph_cmd.usage_text));
    try t.expect(std.mem.startsWith(u8, graph_cmd.usage_text, "usage: buildrules graph compact --store DIR --space NAME --level L [--at DIGEST] [--table NAME] [--retain DIGEST ...]\n"));
    try t.expect(kit.contains(graph_cmd.usage_text, "Exit codes: 0 ok, 1 refused or failed, 2 usage."));
    s.h.out.clearRetainingCapacity();
    try t.expectEqual(@as(u8, 0), main.run(&s.h.ctx, &.{"--help"}));
    try t.expect(kit.contains(s.h.out.written(), "  graph   `graph compact`"));
}

test "buildrules graph compact through main.run compacts the same as through graph_cmd.run" {
    const s = try setup();
    defer s.h.destroy();
    const argv = [_][]const u8{"graph"} ++ base;
    try t.expectEqual(@as(u8, 0), main.run(&s.h.ctx, &argv));
    try t.expect(std.mem.endsWith(u8, s.h.out.written(), "\",\"reused\":false}\n"));
}
