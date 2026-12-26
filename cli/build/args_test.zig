//! args: the command line of `build`, `test` and `run` read into `Args`. Each flag lands in its own field; `--keep-going` is the default;
//! `run` takes what follows `--` verbatim; a flag another verb has, an unknown one, a flag given twice or with no value, a `--tree` that is
//! not a digest and a count of targets the verb does not take are refused with their message.
const std = @import("std");
const args = @import("args.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

const digest_hex = "00ff0123456789abcdef00000000000000000000000000000000000000000a0b";

fn parse(a: std.mem.Allocator, verb: args.Verb, argv: []const []const u8) !args.Args {
    var refusal: args.Refusal = .{};
    return args.parse(a, verb, argv, &refusal) catch |e| {
        std.debug.print("refused: {s}\n", .{refusal.message});
        return e;
    };
}

test "args: each flag of build lands in its own field, the patterns in their order (defect: a flag dropped, or read into another's field)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const p = try parse(ar.allocator(), .build, &.{
        "//a:b",       "--tree",   digest_hex,   "--platform",      "//cfg:linux", "--config",   "jobs=8", "--config", "features=",
        "--no-keep-going", "--out", "dist", "--json", "--build-report", "report.json", "other//c:d[s]",
    });
    try t.expectEqual(args.Verb.build, p.verb);
    try t.expectEqual(@as(usize, 2), p.patterns.len);
    try t.expectEqualStrings("//a:b", p.patterns[0]);
    try t.expectEqualStrings("other//c:d[s]", p.patterns[1]);
    try t.expectEqual(@as(u8, 0x00), (try kit.present("p.tree", p.tree))[0]);
    try t.expectEqual(@as(u8, 0xff), (try kit.present("p.tree", p.tree))[1]);
    try t.expectEqual(@as(u8, 0x0b), (try kit.present("p.tree", p.tree))[31]);
    try t.expectEqualStrings("//cfg:linux", (try kit.present("p.platform", p.platform)));
    try t.expectEqual(@as(usize, 2), p.config.len);
    try t.expectEqualStrings("jobs", p.config[0].key);
    try t.expectEqualStrings("8", p.config[0].value);
    try t.expectEqualStrings("features", p.config[1].key);
    try t.expectEqualStrings("", p.config[1].value);
    try t.expectEqual(false, p.keep_going);
    try t.expectEqualStrings("dist", (try kit.present("p.out", p.out)));
    try t.expect(p.json);
    try t.expectEqualStrings("report.json", (try kit.present("p.report", p.report)));
    try t.expectEqual(@as(usize, 0), p.args.len);
}

test "args: --keep-going is the default, and --keep-going keeps it (defect: a default that stops at the first failure)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const none = try parse(ar.allocator(), .build, &.{"//a:b"});
    try t.expect(none.keep_going);
    try t.expectEqual(@as(?[32]u8, null), none.tree);
    try t.expectEqual(@as(?[]const u8, null), none.out);
    try t.expect(!none.json);
    const given = try parse(ar.allocator(), .@"test", &.{ "--keep-going", "//a:b" });
    try t.expect(given.keep_going);
}

test "args: a --config value keeps every = after the first, and run takes what follows -- verbatim, flags and -- included (defect: arguments split, dropped or read as flags)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const p = try parse(ar.allocator(), .run, &.{ "//a:b", "--config", "opt_level=a=b", "--", "a", "--json", "--", "", "b c" });
    try t.expectEqualStrings("opt_level", p.config[0].key);
    try t.expectEqualStrings("a=b", p.config[0].value);
    try t.expectEqual(@as(usize, 5), p.args.len);
    const want = [_][]const u8{ "a", "--json", "--", "", "b c" };
    for (want, p.args) |w, got| try t.expectEqualStrings(w, got);
    const bare = try parse(ar.allocator(), .run, &.{ "//a:b", "--" });
    try t.expectEqual(@as(usize, 0), bare.args.len);
}

test "args: a --tree of 64 lowercase hexadecimal digits is its digest, and any other text is refused (defect: a short, long, uppercase or non-hex digest taken)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const all = "0123456789abcdef" ** 4;
    const p = try parse(a, .build, &.{ "//a:b", "--tree", all });
    try t.expectEqual(@as(u8, 0x01), (try kit.present("p.tree", p.tree))[0]);
    try t.expectEqual(@as(u8, 0xef), (try kit.present("p.tree", p.tree))[31]);
    const bad = [_][]const u8{ all[0..63], all ++ "0", "0123456789ABCDEF" ** 4, "g" ++ all[1..], all[0..63] ++ "/", all[0..63] ++ ":", all[0..63] ++ "`", all[0..63] ++ "G" };
    for (bad) |text| {
        var refusal: args.Refusal = .{};
        try t.expectError(error.Usage, args.parse(a, .build, &.{ "//a:b", "--tree", text }, &refusal));
        const want = try std.fmt.allocPrint(a, "--tree takes the SHA-256 digest of a tree, 64 lowercase hexadecimal digits, not {s}", .{text});
        try t.expectEqualStrings(want, refusal.message);
    }
}

test "args: a command line the verb does not take is refused with its message (defect: an unknown flag, a flag of another verb, a repeat or a missing value taken)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const cases = [_]struct { verb: args.Verb, argv: []const []const u8, says: []const u8 }{
        .{ .verb = .build, .argv = &.{}, .says = "give at least one TARGET" },
        .{ .verb = .@"test", .argv = &.{"--json"}, .says = "give at least one TARGET" },
        .{ .verb = .run, .argv = &.{}, .says = "run takes one TARGET, not 0" },
        .{ .verb = .run, .argv = &.{ "//a:b", "//a:c" }, .says = "run takes one TARGET, not 2" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--frob" }, .says = "unknown argument --frob" },
        .{ .verb = .build, .argv = &.{ "//a:b", "-" }, .says = "unknown argument -" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--out=dist" }, .says = "unknown argument --out=dist" },
        .{ .verb = .@"test", .argv = &.{ "//a:b", "--out", "dist" }, .says = "unknown argument --out" },
        .{ .verb = .run, .argv = &.{ "//a:b", "--json" }, .says = "unknown argument --json" },
        .{ .verb = .run, .argv = &.{ "//a:b", "--keep-going" }, .says = "unknown argument --keep-going" },
        .{ .verb = .run, .argv = &.{ "//a:b", "--no-keep-going" }, .says = "unknown argument --no-keep-going" },
        .{ .verb = .run, .argv = &.{ "//a:b", "--out", "dist" }, .says = "unknown argument --out" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--", "x" }, .says = "ARGS after -- are for run only" },
        .{ .verb = .@"test", .argv = &.{ "//a:b", "--" }, .says = "ARGS after -- are for run only" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--tree" }, .says = "--tree needs a value" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--config" }, .says = "--config needs a value" },
        .{ .verb = .run, .argv = &.{ "//a:b", "--build-report" }, .says = "--build-report needs a value" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--platform", "x", "--platform", "y" }, .says = "--platform given twice" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--out", "x", "--out", "y" }, .says = "--out given twice" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--tree", digest_hex, "--tree", digest_hex }, .says = "--tree given twice" },
        .{ .verb = .@"test", .argv = &.{ "//a:b", "--build-report", "x", "--build-report", "y" }, .says = "--build-report given twice" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--json", "--json" }, .says = "--json given twice" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--keep-going", "--no-keep-going" }, .says = "--no-keep-going after --keep-going: give one" },
        .{ .verb = .@"test", .argv = &.{ "//a:b", "--no-keep-going", "--no-keep-going" }, .says = "--no-keep-going after --no-keep-going: give one" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--config", "jobs" }, .says = "--config takes KEY=VALUE, not jobs" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--config", "=8" }, .says = "--config takes KEY=VALUE, not =8" },
        .{ .verb = .build, .argv = &.{ "//a:b", "--json", "--out", "-" }, .says = "--json and --out - both write standard output: give one" },
    };
    for (cases) |c| {
        var refusal: args.Refusal = .{};
        try t.expectError(error.Usage, args.parse(a, c.verb, c.argv, &refusal));
        try t.expectEqualStrings(c.says, refusal.message);
    }
    // Each refusal again with the allocator failing at each allocation in turn: a run that meets the failure is out of memory, the
    // first that meets none is the refusal.
    for (cases) |c| try refusedWhereverMemoryRunsOut(c.verb, c.argv, c.says);
    try refusedWhereverMemoryRunsOut(.build, &.{ "//a:b", "--tree", "xyz" }, "--tree takes the SHA-256 digest of a tree, 64 lowercase hexadecimal digits, not xyz");
    // `--json` with an --out that is not standard output is a command line build takes.
    const p = try parse(a, .build, &.{ "//a:b", "--json", "--out", "dist" });
    try t.expect(p.json);
}

test "args: a refusal whose message cannot be made is out of memory, and so is a list that cannot grow (defect: an allocation failure read as a refusal or as success)" {
    var buf: [0]u8 = undefined;
    var fba = std.heap.FixedBufferAllocator.init(&buf);
    var refusal: args.Refusal = .{};
    try t.expectError(error.OutOfMemory, args.parse(fba.allocator(), .build, &.{"--frob"}, &refusal));
    try t.expectError(error.OutOfMemory, args.parse(fba.allocator(), .build, &.{"//a:b"}, &refusal));
}

fn refusedWhereverMemoryRunsOut(verb: args.Verb, argv: []const []const u8, says: []const u8) !void {
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.betweenRuns();
        var scratch = std.heap.ArenaAllocator.init(t.allocator);
        defer scratch.deinit();
        var failing = t.FailingAllocator.init(scratch.allocator(), .{ .fail_index = index });
        var refusal: args.Refusal = .{};
        const got = args.parse(failing.allocator(), verb, argv, &refusal);
        if (failing.has_induced_failure) {
            try t.expectError(error.OutOfMemory, got);
            continue;
        }
        try t.expectError(error.Usage, got);
        try t.expectEqualStrings(says, refusal.message);
        break;
    }
}

test "args: --jobs and --store land in their fields for every verb, and are null when not given (defect: a flag of one verb refused, or a default that is not null)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    for ([_]args.Verb{ .build, .@"test", .run }) |verb| {
        const p = try parse(a, verb, &.{ "//a:b", "--jobs", "16", "--store", "dir/x" });
        try t.expectEqual(@as(?u32, 16), p.jobs);
        try t.expectEqualStrings("dir/x", (try kit.present("p.store", p.store)));
        const none = try parse(a, verb, &.{"//a:b"});
        try t.expectEqual(@as(?u32, null), none.jobs);
        try t.expectEqual(@as(?[]const u8, null), none.store);
    }
    const edges = try parse(a, .build, &.{ "--jobs", "1", "//a:b" });
    try t.expectEqual(@as(?u32, 1), edges.jobs);
    const top = try parse(a, .build, &.{ "--jobs", "1024", "//a:b" });
    try t.expectEqual(@as(?u32, 1024), top.jobs);
}

test "args: --jobs outside 1 to 1024 or not a decimal number, a repeat, and a missing value are refused naming the flag (defect: 0, a sign, text or a count too large for the runner taken)" {
    const bad = [_][]const u8{ "0", "-1", "+1", "1025", "99999999999", "x", "", "0x10", "1_0" };
    for (bad) |text| {
        const says = try std.fmt.allocPrint(t.allocator, "--jobs takes a number from 1 to 1024, not {s}", .{text});
        defer t.allocator.free(says);
        try refusedWhereverMemoryRunsOut(.build, &.{ "//a:b", "--jobs", text }, says);
    }
    try refusedWhereverMemoryRunsOut(.run, &.{ "//a:b", "--jobs", "2", "--jobs", "2" }, "--jobs given twice");
    try refusedWhereverMemoryRunsOut(.@"test", &.{ "//a:b", "--store", "a", "--store", "b" }, "--store given twice");
    try refusedWhereverMemoryRunsOut(.build, &.{ "//a:b", "--jobs" }, "--jobs needs a value");
    try refusedWhereverMemoryRunsOut(.build, &.{ "//a:b", "--store" }, "--store needs a value");
}
