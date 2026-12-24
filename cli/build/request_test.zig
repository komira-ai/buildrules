//! request: the command line read against RULES.toml. Each `--config` is held to the keys RULES.toml declares and read as its type; the
//! patterns and `--platform` are resolved to RULES.toml's cells, a sub-target kept; `run` takes one target, not a pattern of many; a
//! RULES.toml or a pattern that is refused is refused with its message.
const std = @import("std");
const args = @import("args.zig");
const request = @import("request.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

fn resolve(a: std.mem.Allocator, verb: args.Verb, argv: []const []const u8, rules: []const u8, fault: *request.Fault) request.Error!request.Resolved {
    var refusal: args.Refusal = .{};
    const parsed = args.parse(a, verb, argv, &refusal) catch |e| {
        std.debug.print("the command line was not read: {s}: {s}\n", .{ @errorName(e), refusal.message });
        return error.Refused;
    };
    return request.resolve(a, &parsed, rules, fault);
}

test "request: each --config value is read as the type RULES.toml declares for its key (defect: a value passed as text, or a list not split)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var fault: request.Fault = .{};
    const r = try resolve(a, .build, &.{ "//a:b", "--config", "jobs=-12", "--config", "strip=false", "--config", "opt_level=3", "--config", "features=x,,y" }, kit.rules_toml, &fault);
    const c = r.request.config;
    try t.expectEqual(@as(usize, 4), c.len);
    try t.expectEqualStrings("jobs", c[0].key);
    try t.expectEqual(@as(i64, -12), c[0].value.int);
    try t.expectEqual(false, c[1].value.bool);
    try t.expectEqualStrings("3", c[2].value.string);
    try t.expectEqual(@as(usize, 3), c[3].value.list.len);
    try t.expectEqualStrings("x", c[3].value.list[0]);
    try t.expectEqualStrings("", c[3].value.list[1]);
    try t.expectEqualStrings("y", c[3].value.list[2]);
    const empty = try resolve(a, .build, &.{ "//a:b", "--config", "features=", "--config", "strip=true" }, kit.rules_toml, &fault);
    try t.expectEqual(@as(usize, 2), empty.request.config.len);
    try t.expectEqual(@as(usize, 0), empty.request.config[0].value.list.len);
    try t.expectEqual(true, empty.request.config[1].value.bool);
}

test "request: a --config that RULES.toml does not take is a usage refusal that says why (defect: an undeclared key, a repeat or a value of the wrong type passed on)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const cases = [_]struct { config: []const u8, again: ?[]const u8 = null, says: []const u8 }{
        .{ .config = "frob=1", .says = "--config frob: RULES.toml declares no config key frob; it declares features, jobs, opt_level and strip" },
        .{ .config = "build.jobs=1", .says = "--config build.jobs: RULES.toml declares no config key build.jobs; it declares features, jobs, opt_level and strip" },
        .{ .config = "jobs=many", .says = "--config jobs=many: jobs is an int in RULES.toml" },
        .{ .config = "jobs=", .says = "--config jobs=: jobs is an int in RULES.toml" },
        .{ .config = "strip=yes", .says = "--config strip=yes: strip is a bool in RULES.toml" },
        .{ .config = "jobs=1", .again = "jobs=2", .says = "--config jobs given twice" },
    };
    for (cases) |c| {
        var fault: request.Fault = .{};
        const argv: []const []const u8 = if (c.again) |x| &.{ "//a:b", "--config", c.config, "--config", x } else &.{ "//a:b", "--config", c.config };
        try t.expectError(error.Refused, resolve(a, .build, argv, kit.rules_toml, &fault));
        try t.expect(fault.usage);
        try t.expectEqualStrings(c.says, fault.message);
    }
    var fault: request.Fault = .{};
    try t.expectError(error.Refused, resolve(a, .build, &.{ "//a:b", "--config", "jobs=1" }, "[cells]\nroot = \".\"\n", &fault));
    try t.expectEqualStrings("--config jobs: RULES.toml declares no config key jobs; it declares none", fault.message);
    const one = "[cells]\nroot = \".\"\n[config.jobs]\ntype = \"int\"\ndefault = 1\ndoc = \"Jobs.\"\n[config.mode]\ntype = \"string\"\ndefault = \"a\"\ndoc = \"Mode.\"\n";
    try t.expectError(error.Refused, resolve(a, .build, &.{ "//a:b", "--config", "x=1" }, one, &fault));
    try t.expectEqualStrings("--config x: RULES.toml declares no config key x; it declares jobs and mode", fault.message);
}

test "request: a sub-target reaches the request as the target and its sub-targets, and patterns and --platform resolve to RULES.toml's cells (defect: a sub-target dropped or folded into the name)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var fault: request.Fault = .{};
    const r = try resolve(a, .@"test", &.{ "pkg:bin[shared][lib]", "other//x:", "//dir/...", "--platform", "//cfg:linux", "--tree", "ab" ** 32, "--no-keep-going" }, kit.rules_toml, &fault);
    if (r.patterns.len != 3 or r.patterns[0] != .target or r.patterns[1] != .package or r.patterns[2] != .recursive) {
        std.debug.print("expected a target, a package and a recursive pattern, got {d} patterns\n", .{r.patterns.len});
        for (r.patterns) |p| std.debug.print("  {s}\n", .{@tagName(p)});
        return error.TestUnexpectedResult;
    }
    const target = r.patterns[0].target;
    try t.expectEqualStrings("root", target.cell);
    try t.expectEqualStrings("pkg", target.package);
    try t.expectEqualStrings("bin", target.name);
    try t.expectEqual(@as(usize, 2), target.sub.len);
    try t.expectEqualStrings("shared", target.sub[0]);
    try t.expectEqualStrings("lib", target.sub[1]);
    try t.expectEqualStrings("other", r.patterns[1].package.cell);
    try t.expectEqualStrings("x", r.patterns[1].package.path);
    try t.expectEqualStrings("dir", r.patterns[2].recursive.path);
    try t.expectEqualStrings("root//cfg:linux", try (try kit.present("r.request.platform", r.request.platform)).text(a));
    try t.expectEqual(@as(u8, 0xab), (try kit.present("r.request.tree", r.request.tree))[5]);
    try t.expectEqual(false, r.request.keep_going);
    try t.expectEqual(args.Verb.@"test", r.request.verb);
}

test "request: a RULES.toml, a pattern, a --platform or a run of many targets that is refused is refused with its message, not as usage (defect: a bad label passed to the runner)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var fault: request.Fault = .{};
    try t.expectError(error.Refused, resolve(a, .build, &.{"//a:b"}, "[cells\n", &fault));
    try t.expect(!fault.usage);
    try t.expect(fault.message.len > 0);
    try t.expectError(error.Refused, resolve(a, .build, &.{"//a:b"}, "[cells]\nsub = \"sub\"\n", &fault));
    try t.expectEqualStrings("No cell name for the root path, add an entry for `.`", fault.message);
    try t.expectError(error.Refused, resolve(a, .build, &.{"nope//a:b"}, kit.rules_toml, &fault));
    try t.expect(!fault.usage);
    try t.expect(std.mem.startsWith(u8, fault.message, "Error parsing target pattern `nope//a:b`: unknown cell alias: `nope`"));
    try t.expectError(error.Refused, resolve(a, .build, &.{ "//a:b", "--platform", "//cfg/..." }, kit.rules_toml, &fault));
    try t.expectEqualStrings("--platform //cfg/...: Required a target literal, but got a non-literal pattern `//cfg/...`", fault.message);
    try t.expectError(error.Refused, resolve(a, .run, &.{"//pkg:"}, kit.rules_toml, &fault));
    try t.expectEqualStrings("run builds and runs one target, and //pkg: is a pattern of many", fault.message);
}

test "request: an allocation that fails is out of memory wherever it falls (defect: a failed allocation read as a refusal)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    var refusal: args.Refusal = .{};
    const parsed = try args.parse(ar.allocator(), .build, &.{ "//a:b[s]", "--platform", "//cfg:x", "--config", "features=a,b", "--config", "jobs=1" }, &refusal);
    var index: usize = 0;
    while (true) : (index += 1) {
        defer kit.betweenRuns();
        var scratch = std.heap.ArenaAllocator.init(t.allocator);
        defer scratch.deinit();
        var failing = t.FailingAllocator.init(scratch.allocator(), .{ .fail_index = index });
        var fault: request.Fault = .{};
        _ = request.resolve(failing.allocator(), &parsed, kit.rules_toml, &fault) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            try t.expect(failing.has_induced_failure);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        break;
    }
}

test "request: a refusal whose message cannot be made is out of memory, for every refusal (defect: a failed allocation read as a refusal)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const cases = [_]struct { verb: args.Verb = .build, argv: []const []const u8, rules: []const u8 = kit.rules_toml }{
        .{ .argv = &.{"//a:b"}, .rules = "[cells\n" },
        .{ .argv = &.{"//a:b"}, .rules = "[cells]\nsub = \"sub\"\n" },
        .{ .argv = &.{ "//a:b", "--config", "jobs=1", "--config", "jobs=2" } },
        .{ .argv = &.{ "//a:b", "--config", "frob=1" } },
        .{ .argv = &.{ "//a:b", "--config", "jobs=many" } },
        .{ .argv = &.{ "//a:b", "--platform", "//cfg/..." } },
        .{ .argv = &.{"nope//a:b"} },
        .{ .verb = .run, .argv = &.{"//pkg:"} },
    };
    for (cases) |c| {
        var refusal: args.Refusal = .{};
        const parsed = try args.parse(a, c.verb, c.argv, &refusal);
        var first: request.Fault = .{};
        try t.expectError(error.Refused, request.resolve(a, &parsed, c.rules, &first));
        var index: usize = 0;
        while (true) : (index += 1) {
            defer kit.betweenRuns();
            var scratch = std.heap.ArenaAllocator.init(t.allocator);
            defer scratch.deinit();
            var failing = t.FailingAllocator.init(scratch.allocator(), .{ .fail_index = index });
            var fault: request.Fault = .{};
            const got = request.resolve(failing.allocator(), &parsed, c.rules, &fault);
            if (failing.has_induced_failure) {
                try t.expectError(error.OutOfMemory, got);
                continue;
            }
            try t.expectError(error.Refused, got);
            try t.expectEqual(first.usage, fault.usage);
            try t.expectEqualStrings(first.message, fault.message);
            break;
        }
    }
}

test "request: the patterns, --jobs and --store are in the request, and a request without them has one job and no store (defect: the runner not told its patterns, a count lost, or a default of 0)" {
    var ar = std.heap.ArenaAllocator.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var fault: request.Fault = .{};
    const r = try resolve(a, .build, &.{ "//a:b", "other//c:d[s]", "//p/...", "--jobs", "7", "--store", "st" }, kit.rules_toml, &fault);
    try t.expectEqual(@as(u32, 7), r.request.jobs);
    try t.expectEqualStrings("st", (try kit.present("r.request.store", r.request.store)));
    try t.expectEqual(r.patterns.len, r.request.patterns.len);
    try t.expectEqual(@as(usize, 3), r.request.patterns.len);
    try t.expectEqualStrings("root//a:b", try r.request.patterns[0].text(a));
    try t.expectEqualStrings("other//c:d[s]", try r.request.patterns[1].text(a));
    try t.expectEqualStrings("root//p/...", try r.request.patterns[2].text(a));
    const plain = try resolve(a, .run, &.{"//a:b"}, kit.rules_toml, &fault);
    try t.expectEqual(@as(u32, 1), plain.request.jobs);
    try t.expectEqual(@as(?[]const u8, null), plain.request.store);
    try t.expectEqual(@as(usize, 1), plain.request.patterns.len);
}
