//! blackbox-candidate (blackbox_candidate.zig): on the graph of each state as this repository has it, the program prints the line
//! ci/blackbox_candidate.bxl prints; on each defect the script flags, the program flags it too, with the exact message.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");

const absent_ok = "ok (absent): //ci/blackbox_candidate:released_package runs the package that state names\n";
const given_ok = "ok (given): //ci/blackbox_candidate:released_package runs the package that state names\n";

fn expectRun(o: *kit.Output, state: []const u8, status: u8, out: []const u8, err: []const u8) !void {
    var c = kit.Case.init();
    defer c.deinit();
    try c.put("q.json", try o.text());
    const r = c.run(&.{ "blackbox-candidate", "--state", state, "q.json" });
    try t.expectEqualStrings(err, r.err);
    try t.expectEqualStrings(out, r.out);
    try t.expectEqual(status, r.status);
    // the same run with each allocation failing in turn, and with streams that cannot be written
    const swept = try kit.sweep(&c, &.{ "blackbox-candidate", "--state", state, "q.json" });
    try t.expectEqual(status, swept.status);
    try t.expectEqual(@as(u8, 1), c.runMute(&.{ "blackbox-candidate", "--state", state, "q.json" }));
}

test "the graph of each state gives the line the script prints for it" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var absent = try kit.blackboxAbsent(ar.allocator());
    try expectRun(&absent, "absent", 0, absent_ok, "");
    var given = try kit.blackboxGiven(ar.allocator());
    try expectRun(&given, "given", 0, given_ok, "");
}

test "a pin in the build file that is not the absent package's is flagged, as the script flags it" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    // One hex digit of the BUCK file's sha256 changed: the test checks another package than the one the state names.
    var o = try kit.blackbox(a, "ad6f920216588ed6f4cc58c9c684d77683a18c7f669ae2cf7d0dd79d6018f2f8", "995196", kit.absent_url);
    try expectRun(&o, "absent", 1, "",
        \\query_checks blackbox-candidate (absent): 1 problem(s):
        \\  the test does not check the absent package (sha256 ad6f920216588ed6f4cc58c9c684d77683a18c7f669ae2cf7d0dd79d6018f2f7, 995196 bytes): its pins are ["ad6f920216588ed6f4cc58c9c684d77683a18c7f669ae2cf7d0dd79d6018f2f8:995196"]
        \\
    );
}

test "a candidate the keys do not reach is flagged three ways, as the script flags it" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    // The keys of ci/blackbox_candidate.buckconfig not read (a key renamed, or the package's `candidate` dropped): the graph of the given state is the
    // absent state's.
    var o = try kit.blackboxAbsent(ar.allocator());
    try expectRun(&o, "given", 1, "",
        \\query_checks blackbox-candidate (given): 3 problem(s):
        \\  the test does not check the given package (sha256 fa0da6e10aa6ffc0a9424942c909d8eb0d3d28aa60d5971e29710a5aa7f7a7d1, 995192 bytes): its pins are ["ad6f920216588ed6f4cc58c9c684d77683a18c7f669ae2cf7d0dd79d6018f2f7:995196"]
        \\  the test's pins name the sha256 of the other package, ad6f920216588ed6f4cc58c9c684d77683a18c7f669ae2cf7d0dd79d6018f2f7
        \\  the package is downloaded from https://github.com/komira-ai/buildrules/releases/download/v0.0.85/buildrules_0.0.85_amd64.deb, not https://github.com/komira-ai/buildrules/releases/download/v0.0.86/buildrules_0.0.86_amd64.deb
        \\
    );
}

test "a download from another address than the state's package is flagged, as the script flags it" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var o = try kit.blackbox(ar.allocator(), kit.given_sha, "995192", "https://example.invalid/x.deb");
    try expectRun(&o, "given", 1, "",
        \\query_checks blackbox-candidate (given): 1 problem(s):
        \\  the package is downloaded from https://example.invalid/x.deb, not https://github.com/komira-ai/buildrules/releases/download/v0.0.86/buildrules_0.0.86_amd64.deb
        \\
    );
}

test "a test that lists no package's pin, or the other package beside its own, is flagged" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var none = try kit.blackboxAbsent(a);
    none.attr("buildrules//ci/blackbox_candidate:released_package", "pins").* = try kit.list(a, &.{});
    try expectRun(&none, "absent", 1, "",
        \\query_checks blackbox-candidate (absent): 1 problem(s):
        \\  the test does not check the absent package (sha256 ad6f920216588ed6f4cc58c9c684d77683a18c7f669ae2cf7d0dd79d6018f2f7, 995196 bytes): its pins are []
        \\
    );
    var both = try kit.blackboxAbsent(a);
    both.attr("buildrules//ci/blackbox_candidate:released_package", "pins").* = try kit.list(a, &.{ kit.str(kit.absent_sha ++ ":995196"), kit.str(kit.given_sha ++ ":995192") });
    try expectRun(&both, "absent", 1, "",
        \\query_checks blackbox-candidate (absent): 1 problem(s):
        \\  the test's pins name the sha256 of the other package, fa0da6e10aa6ffc0a9424942c909d8eb0d3d28aa60d5971e29710a5aa7f7a7d1
        \\
    );
}

test "a query output without the targets, or without the attributes the check reads, is flagged by name" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var empty = kit.Output.init(a);
    try expectRun(&empty, "absent", 1, "",
        \\query_checks blackbox-candidate (absent): 2 problem(s):
        \\  the query output has no buildrules//ci/blackbox_candidate:released_package
        \\  the query output has no buildrules//ci/blackbox_candidate:released_package.package0
        \\
    );
    var bare = try kit.blackboxAbsent(a);
    _ = bare.attrs("buildrules//ci/blackbox_candidate:released_package").orderedRemove("pins");
    bare.attr("buildrules//ci/blackbox_candidate:released_package.package0", "url").* = .{ .integer = 1 };
    try expectRun(&bare, "absent", 1, "",
        \\query_checks blackbox-candidate (absent): 2 problem(s):
        \\  buildrules//ci/blackbox_candidate:released_package has no attribute `pins` that is a list of strings
        \\  buildrules//ci/blackbox_candidate:released_package.package0 has no attribute `url` that is a string
        \\
    );
}

test "every allocation of a check, failed in turn, ends the run with status 1" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var c = kit.Case.init();
    defer c.deinit();
    var absent = try kit.blackboxAbsent(ar.allocator());
    try c.put("q.json", try absent.text());
    const ok = try kit.sweep(&c, &.{ "blackbox-candidate", "--state", "absent", "q.json" });
    try t.expectEqualStrings(absent_ok, ok.out);
    const red = try kit.sweep(&c, &.{ "blackbox-candidate", "--state", "given", "q.json" });
    try t.expectEqual(@as(u8, 1), red.status);
}
