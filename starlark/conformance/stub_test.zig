//! The stub run: the runner against stub_interp (STUB_INTERP, the test target's `exec_tools`) on the vendored data and the package's own
//! asserts.star and stub_expected_pass.txt, as `:run_stub` runs it.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const sys = @import("sys.zig");

test "stub run: every chunk of the 10 pinned scripts fails with the stub's message: scripts 0/10 chunks 0/75, exit 0 with nothing listed" {
    var c = kit.Case.init();
    defer c.deinit();
    const a = c.alloc();
    const out = try c.at("report.txt");
    const args = [_][]const u8{
        "--interp",        try kit.env(a, "STUB_INTERP"),
        "--data",          try kit.staged(a, "data"),
        "--asserts",       try kit.staged(a, "asserts.star"),
        "--expected-pass", try kit.staged(a, "stub_expected_pass.txt"),
        "--work",          try c.at("work"),
        "--out",           out,
    };
    const r = kit.run(a, sys.real(), &args);
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.status);
    try kit.expectLines(try kit.linesOf(a, r.out, "scripts "), &.{"scripts 0/10 chunks 0/75"});
    var summaries: std.ArrayList([]const u8) = .empty;
    var chunks: usize = 0;
    var it = std.mem.splitScalar(u8, r.out, '\n');
    while (it.next()) |line| {
        if (std.mem.indexOf(u8, line, " chunk ") != null) {
            chunks += 1;
            try t.expect(std.mem.endsWith(u8, line, ": not implemented"));
            try t.expect(std.mem.indexOf(u8, line, " FAIL") != null);
        } else if (line.len != 0 and !std.mem.startsWith(u8, line, "scripts ")) {
            try summaries.append(a, line);
        }
    }
    try t.expectEqual(@as(usize, 75), chunks);
    try kit.expectLines(summaries.items, &.{
        "assign.star 0/42 FAIL",
        "bool.star 0/1 FAIL",
        "builtin.star 0/5 FAIL",
        "control.star 0/1 FAIL",
        "dict.star 0/4 FAIL",
        "float.star 0/1 FAIL",
        "function.star 0/10 FAIL",
        "misc.star 0/9 FAIL",
        "set.star 0/1 FAIL",
        "tuple.star 0/1 FAIL",
    });
    // The tolerated chunks of the data (tolerated.tsv) fail too, and say so.
    try kit.expectLines(try kit.linesOf(a, r.out, "dict.star chunk 2 "), &.{"dict.star chunk 2 (line 225) FAIL (tolerated): exited 1, and the error does not match \"unhashable type: list\": not implemented"});
    try kit.expectLines(try kit.linesOf(a, r.out, "assign.star chunk 33 "), &.{"assign.star chunk 33 (line 280) FAIL (tolerated): exited 1, want 0: not implemented"});
    try t.expectEqualStrings(r.out, try c.read("report.txt"));
}
