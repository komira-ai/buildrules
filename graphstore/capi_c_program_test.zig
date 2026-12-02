//! c_program_reads_golden_tables: a C program (testdata/capi_reads_golden.c), compiled against graphstore.h and linked with the built
//! libgraphstore.so by zig's C compiler, reads the graph of the golden fixture tables (capi_testkit.zig) from a directory store: it checks the
//! library's ABI version, is refused with another, scans every table at the head (the delta applied: key00010 gone, key00020 rewritten,
//! key00150a added), makes point reads at the head and at trunk 1's digest, and gets codes, not crashes, for a closed scan, a closed reader,
//! a store with open readers and a store closed twice; it calls gs_store_open_http through the header (refused endpoint and credentials),
//! and reads a gs_get view again after a scan on the same reader. Its output is compared with the rows the fixtures hold. Red if a function
//! called through the header does not answer as the library does (a code's number, an argument's place), a symbol is not exported, or a
//! view does not hold its bytes until the next call that may move it.
const std = @import("std");
const K = @import("testkit.zig");
const C = @import("capi_testkit.zig");
const CK = @import("capi_c_kit.zig");
const t = std.testing;

fn hexLine(out: *std.ArrayList(u8), table: []const u8, key: []const u8, value: []const u8) !void {
    try out.print(t.allocator, "{s} {s} {x}\n", .{ table, key, value });
}

test "c_program_reads_golden_tables: the C program reads every row of every fixture table" {
    var s = try C.Scratch.init();
    defer s.deinit();
    var work = t.tmpDir(.{});
    defer work.cleanup();
    const work_path = try work.dir.realpathAlloc(t.allocator, ".");
    defer t.allocator.free(work_path);
    const trunk1 = std.fmt.bytesToHex(s.graph.trunk1, .lower);
    const trunk2 = std.fmt.bytesToHex(s.graph.trunk2, .lower);

    var want: std.ArrayList(u8) = .empty;
    defer want.deinit(t.allocator);
    try want.print(t.allocator, "abi 1\nopen with abi 2: 11 AbiVersion store 0\nhttp ftp 50 BadEndpoint\nhttp key without secret 51 BadCredentials\nhead {s}\n", .{&trunk2});
    // The fixtures' rows, in the order the program scans the tables; multi with the delta of trunk 2 applied.
    for ([_]usize{ 1, 2, 3, 0 }) |fi| {
        const f = C.fixtures[fi];
        for (0..f.n) |i| {
            var kb: [8]u8 = undefined;
            var vb: [7]u8 = undefined;
            const k = K.key(&kb, i);
            const is_multi = fi == 0;
            if (is_multi and i == 10) continue;
            try hexLine(&want, f.name, k, if (is_multi and i == 20) "\x00w00020" else K.value(&vb, i));
            if (is_multi and i == 150) try hexLine(&want, f.name, "key00150a", "\x00new");
        }
        try want.appendSlice(t.allocator, "scan_next after close 10\n");
    }
    try want.appendSlice(t.allocator,
        \\get multi key00020 0 00773030303230
        \\get multi key00010 1 null
        \\get multi key00150a 0 006e6577
        \\get t16 key00016 1 null
        \\get nosuch key00000 30 UnknownTable
        \\get multi key00010 0 00763030303130
        \\get multi key00150a 1 null
        \\view after a scan 00773030303230
        \\close store with readers 13
        \\get multi key00020 10 InvalidHandle
        \\close store 0
        \\close store again 10
        \\
    );

    const r = try CK.buildAndRun(work.dir, work_path, @embedFile("testdata/capi_reads_golden.c"), &.{ s.path, &trunk1 });
    defer t.allocator.free(r.stdout);
    defer t.allocator.free(r.stderr);
    try CK.expectOutput(r, want.items);
}
