//! Runs through the C ABI's `Api`, against a repository and a store in scratch directories and a gateway on the loopback interface.
const std = @import("std");
const buck2_graph = @import("buck2_graph");
const store = @import("store");
const capi = @import("capi.zig");
const run = @import("run.zig");
const kit = @import("testkit.zig");
const t = std.testing;
const Code = capi.Code;

fn expect(code: Code, got: i32) !void {
    if (@intFromEnum(code) != got) std.debug.print("the last error is {s}\n", .{capi.lastError()});
    try t.expectEqual(@intFromEnum(code), got);
}

/// An `Api` with one run over `w`, every option it needs set.
const Driven = struct {
    api: capi.Api,
    run: u64 = 0,

    fn init(gpa: std.mem.Allocator, w: *kit.World) !Driven {
        var d: Driven = .{ .api = .{ .gpa = gpa } };
        errdefer d.deinit();
        try d.check(d.api.runOpen(capi.abi_version, &d.run));
        const options = [_]struct { run.Option, []const u8 }{
            .{ .root, w.repo_path },
            .{ .store, w.store_path },
            .{ .endpoint, try w.endpoint() },
            .{ .token, "secret" },
            .{ .principal, "ann" },
            .{ .platform, "//cfg:linux" },
            .{ .image, "registry/buildrules@sha256:00" },
            .{ .program, "/usr/bin/buildrules" },
            .{ .provider, "tree" },
            .{ .store_path, "/store" },
            .{ .engine, "engine 1" },
            .{ .poll_ms, "0" },
        };
        for (options) |o| try d.set(o[0], o[1]);
        return d;
    }

    /// `error.OutOfMemory` for its code, so an allocation sweep sees it; any other code but `ok` fails the test with the run's message.
    fn check(d: *Driven, code: i32) !void {
        if (code == @intFromEnum(Code.out_of_memory)) return error.OutOfMemory;
        if (code != @intFromEnum(Code.ok)) std.debug.print("the message is {s}\n", .{d.message() catch "none"});
        try expect(.ok, code);
    }

    fn set(d: *Driven, option: run.Option, value: []const u8) !void {
        try d.check(d.api.runSet(d.run, @intFromEnum(option), value.ptr, value.len));
    }

    fn begin(d: *Driven) !void {
        try d.check(d.api.runBegin(d.run));
    }

    fn build(d: *Driven, pattern: []const u8) i32 {
        return d.api.runBuild(d.run, pattern.ptr, pattern.len);
    }

    fn message(d: *Driven) ![]const u8 {
        var p: ?[*]const u8 = null;
        var n: usize = 0;
        try expect(.ok, d.api.message(d.run, &p, &n));
        return if (n == 0) "" else p.?[0..n];
    }

    /// jobs, cached, ran, failed.
    fn summary(d: *Driven) ![4]u64 {
        var c: [4]u64 = undefined;
        try expect(.ok, d.api.runSummary(d.run, &c[0], &c[1], &c[2], &c[3]));
        return c;
    }

    fn deinit(d: *Driven) void {
        if (d.run != 0) _ = d.api.close(d.run);
        d.api.deinit();
    }
};

test "farmrunner run: the targets of a pattern are built, each job given its own target's inputs, and the summary counts them" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    var d = try Driven.init(t.allocator, &w);
    defer d.deinit();
    try d.begin();
    // The tree of the run is the record of the repository's root in the store.
    var root: [32]u8 = undefined;
    try expect(.ok, d.api.runTree(d.run, &root));
    const record = try w.object(&store.tstr.keyOf(root));
    defer t.allocator.free(record);
    try t.expect(kit.holds(record, "RULES.toml"));

    try expect(.ok, d.build("//p:"));
    try t.expectEqualStrings("", try d.message());
    try t.expectEqual([4]u64{ 2, 0, 2, 0 }, try d.summary());

    try t.expectEqualStrings("Bearer secret", w.gateway.authorization);
    try t.expectEqual(@as(usize, 2), w.gateway.submits.items.len);
    for (w.gateway.submits.items, [_][3][]const u8{ .{ "//p:a", "a.txt", "b.txt" }, .{ "//p:b", "b.txt", "a.txt" } }) |body, want| {
        try t.expect(std.mem.indexOf(u8, body, want[0]) != null);
        const at = std.mem.indexOf(u8, body, "cas/l/") orelse return error.NoTreeInSpec;
        const list = try w.object(body[at..][0.."cas/l/".len + 64]);
        defer t.allocator.free(list);
        try t.expect(kit.holds(list, want[1]));
        try t.expect(!kit.holds(list, want[2]));
    }

    // A pattern built again sends nothing, and the counts are of the run.
    try expect(.ok, d.build("//p:a"));
    try t.expectEqual(@as(usize, 2), w.gateway.submits.items.len);
    try t.expectEqual([4]u64{ 2, 0, 2, 0 }, try d.summary());
}

/// The id of the job the body of a submit asks for.
fn jobId(body: []const u8) ![]const u8 {
    const name = "\"jobId\":\"";
    const at = (std.mem.indexOf(u8, body, name) orelse return error.NoJobId) + name.len;
    return std.mem.sliceTo(body[at..], '"');
}

test "farmrunner run: the principal of an untrusted run is in the ids of its jobs, and a trusted run's ids are of the shared namespace" {
    var ids: [3][]const u8 = undefined;
    var worlds: [3]kit.World = undefined;
    for (&worlds, &ids, [_][2][]const u8{ .{ "ann", "untrusted" }, .{ "bob", "untrusted" }, .{ "bob", "trusted" } }, 0..) |*w, *id, who, n| {
        try w.init();
        errdefer for (worlds[0 .. n + 1]) |*x| x.deinit();
        var d = try Driven.init(t.allocator, w);
        defer d.deinit();
        try d.set(.principal, who[0]);
        try d.set(.class, who[1]);
        try d.begin();
        try expect(.ok, d.build("//p:a"));
        id.* = try jobId(w.gateway.submits.items[0]);
    }
    defer for (&worlds) |*w| w.deinit();
    try t.expectEqualStrings(ids[0][0..64], ids[1][0..64]);
    try t.expectEqualStrings(ids[0][0..64], ids[2][0..64]);
    try t.expect(!std.mem.eql(u8, ids[0], ids[1]));
    try t.expectEqualStrings("-shared", ids[2][64..]);
}

test "farmrunner run: a target that is not built is a line of the message, and the call answers that targets failed" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    w.gateway.result = "{\"result\":{\"state\":\"JOB_STATE_FAILED\",\"exitCode\":1,\"stderrTail\":\"\"}}";
    var d = try Driven.init(t.allocator, &w);
    defer d.deinit();
    try d.set(.keep_going, "false");
    try d.begin();
    try expect(.targets_failed, d.build("//p:"));
    const text = try d.message();
    var lines = std.mem.tokenizeScalar(u8, text, '\n');
    try t.expect(std.mem.indexOf(u8, lines.next().?, "//p:a: failed: the job ") != null);
    try t.expect(std.mem.indexOf(u8, lines.next().?, "//p:b: ") != null);
    try t.expectEqual(@as(?[]const u8, null), lines.next());
    try t.expect((try d.summary())[3] >= 1);

    // What depends on a failed target is skipped, a line with no more to say.
    try expect(.targets_failed, d.build("//q:c"));
    try t.expect(std.mem.indexOf(u8, try d.message(), "//q:c: skipped\n") != null);
}

/// The configuration of the platform every run here builds for, as a configured label writes it.
const linux = "root//cfg:linux#b1009a36130db53e";

test "farmrunner run: a target with a dependency is refused naming the dependency, whose providers nothing reads back yet" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    var d = try Driven.init(t.allocator, &w);
    defer d.deinit();
    try d.begin();
    try expect(.targets_failed, d.build("//q:c"));
    const text = try d.message();
    try t.expectStringStartsWith(text, "root//q:c: failed: root//q:c (" ++ linux ++ "): the store holds no result of its dependency `root//p:a (" ++ linux ++ ")` under the key ");
    // The dependency itself was built, though its job left no record in this store.
    try t.expectEqual([4]u64{ 1, 0, 1, 0 }, try d.summary());

    // Its record in the store, under the key its job was named by: it is found, and its providers are what cannot be read.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var objects = buck2_graph.graph.DirStore.init(t.allocator, w.store.dir);
    var key: [32]u8 = undefined;
    _ = try std.fmt.hexToBytes(&key, (try jobId(w.gateway.submits.items[0]))[0..64]);
    const records = store.records;
    const ns: records.Namespace = .{ .private = try .init("ann") };
    _ = try records.put_target_result(arena.allocator(), objects.store(), ns, .{ .digest = key, .final = true }, .{
        .key = key,
        .providers = try records.put_blob(objects.store(), "providers"),
        .outputs = &.{},
        .actions = &.{},
        .tests = &.{},
        .validity = .{ .package = &.{}, .reads = &.{} },
        .engine = "engine 1",
    });
    var again = try Driven.init(t.allocator, &w);
    defer again.deinit();
    try again.begin();
    try expect(.targets_failed, again.build("//q:c"));
    const why = try again.message();
    try t.expectEqualStrings("root//q:c: failed: root//q:c (" ++ linux ++ "): the stored providers of its dependency `root//p:a (" ++ linux ++ ")` cannot be read back\n", why);
    try t.expectEqual([4]u64{ 1, 1, 0, 0 }, try again.summary());
}

test "farmrunner run: each option refused at begin is named, and the run begins once it is set again" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    var d = try Driven.init(t.allocator, &w);
    defer d.deinit();
    const cases = [_]struct { run.Option, []const u8, []const u8, []const u8 }{
        .{ .principal, "Ann", "ann", "the option principal is not 1 to 128 lowercase letters, digits, -, _ and ., not first ." },
        .{ .class, "some", "untrusted", "the option class is `some`, not trusted or untrusted" },
        .{ .keep_going, "yes", "true", "the option keep_going is `yes`, not true or false" },
        .{ .poll_ms, "soon", "0", "the option poll_ms is `soon`, not a number of milliseconds" },
        .{ .root, "no/such/directory", w.repo_path, "the option root: cannot open the directory no/such/directory: FileNotFound" },
        .{ .store, "no/such/directory", w.store_path, "the option store: cannot open the directory no/such/directory: FileNotFound" },
        .{ .endpoint, "ftp://h", try w.endpoint(), "the option endpoint is not http://host[:port] or https://host[:port]" },
        .{ .token, "", "secret", "the option token is empty or holds a byte a header cannot carry" },
    };
    for (cases) |c| {
        try d.set(c[0], c[1]);
        try expect(.bad_option, d.api.runBegin(d.run));
        try t.expectEqualStrings(c[3], try d.message());
        try d.set(c[0], c[2]);
    }
    try d.set(.platform, "//cfg");
    try expect(.bad_option, d.api.runBegin(d.run));
    try t.expectStringStartsWith(try d.message(), "the option platform: ");
    try d.set(.platform, "//cfg:linux");
    try d.set(.request, "Not One");
    try expect(.bad_option, d.api.runBegin(d.run));
    try t.expectStringStartsWith(try d.message(), "the request id Not One is not ");
    try d.set(.request, "request-1");
    try d.set(.isa_level, "x86-64-v3");
    try d.set(.store_host, "/data/store");
    try d.begin();
    try t.expectEqualStrings("", try d.message());
    try expect(.ok, d.build("//p:a"));
    for ([_][]const u8{ "x86-64-v3", "/data/store" }) |x| try t.expect(std.mem.indexOf(u8, w.gateway.submits.items[0], x) != null);
}

test "farmrunner run: every option a run needs is refused by name when it is not set" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    const needed = [_]run.Option{ .root, .store, .endpoint, .token, .principal, .platform, .image, .program, .provider, .store_path, .engine };
    for (needed) |o| {
        var d = try Driven.init(t.allocator, &w);
        defer d.deinit();
        const r: *run.Run = @ptrCast(@alignCast(try d.api.handles.get(d.run, .run)));
        r.options.set(o, null);
        try expect(.bad_option, d.api.runBegin(d.run));
        var buf: [64]u8 = undefined;
        try t.expectEqualStrings(try std.fmt.bufPrint(&buf, "the option {s} is not set", .{@tagName(o)}), try d.message());
    }
}

test "farmrunner run: a repository with no RULES.toml, a refused one, one with no root cell or one that cannot be captured is refused, and begins once mended" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    var d = try Driven.init(t.allocator, &w);
    defer d.deinit();
    const text = kit.files[0][1];
    try w.repo.dir.deleteFile("RULES.toml");
    try expect(.bad_tree, d.api.runBegin(d.run));
    try t.expectStringStartsWith(try d.message(), "cannot read RULES.toml: ");
    try w.repo.dir.writeFile(.{ .sub_path = "RULES.toml", .data = "no toml" });
    try expect(.bad_tree, d.api.runBegin(d.run));
    try t.expect(std.mem.indexOf(u8, try d.message(), "RULES.toml") != null);
    try w.repo.dir.writeFile(.{ .sub_path = "RULES.toml", .data = "[cells]\nother = \"other\"\n" });
    try expect(.bad_tree, d.api.runBegin(d.run));
    try t.expectEqualStrings("RULES.toml: No cell name for the root path, add an entry for `.`", try d.message());
    try w.repo.dir.writeFile(.{ .sub_path = "RULES.toml", .data = text });
    // A link whose target is not UTF-8, which no folder record holds.
    try w.repo.dir.symLink("\xff", "p/link", .{});
    try expect(.bad_tree, d.api.runBegin(d.run));
    try t.expectEqualStrings("the repository cannot be captured: Unrecordable p/link", try d.message());
    try w.repo.dir.deleteFile("p/link");
    try d.begin();
}

test "farmrunner run: a store that cannot be written is the store's error, naming the object" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    // A file where the store keeps its objects.
    try w.store.dir.writeFile(.{ .sub_path = "cas", .data = "" });
    var d = try Driven.init(t.allocator, &w);
    defer d.deinit();
    try expect(.other, d.api.runBegin(d.run));
    try t.expectStringStartsWith(try d.message(), "the store failed at cas/");
}

test "farmrunner run: what the farm refuses or does not answer is the call's error with the farm's message, and a pattern that is none is refused" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    var d = try Driven.init(t.allocator, &w);
    defer d.deinit();
    try d.begin();
    try expect(.bad_pattern, d.build("//p:a:b"));
    try t.expectStringStartsWith(try d.message(), "//p:a:b: ");
    w.gateway.refusal = .{ .status = 403, .body = "{\"error\":\"forbidden\"}" };
    try expect(.farm_refused, d.build("//p:a"));
    try t.expect(std.mem.indexOf(u8, try d.message(), "the farm answered 403 forbidden") != null);
    w.gateway.refusal = .{ .status = 503, .body = "{\"error\":\"busy\"}" };
    try expect(.farm_unavailable, d.build("//p:a"));
    w.gateway.refusal = null;
    w.gateway.result = "no json";
    try expect(.farm_bad_answer, d.build("//p:a"));
}

test "farmrunner run: a call at the wrong time, a wrong handle and a bad argument are codes" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    var d = try Driven.init(t.allocator, &w);
    defer d.deinit();
    var n: [4]u64 = undefined;
    var digest: [32]u8 = undefined;
    try expect(.bad_argument, d.api.runOpen(capi.abi_version, null));
    try expect(.bad_option, d.api.runSet(d.run, 99, "x", 1));
    try expect(.bad_argument, d.api.runSet(d.run, 1, null, 1));
    try expect(.wrong_state, d.build("//p:a"));
    try expect(.wrong_state, d.api.runSummary(d.run, &n[0], &n[1], &n[2], &n[3]));
    try expect(.wrong_state, d.api.runTree(d.run, &digest));
    try d.begin();
    try expect(.wrong_state, d.api.runBegin(d.run));
    try expect(.wrong_state, d.api.runSet(d.run, 1, "x", 1));
    try expect(.bad_argument, d.api.runTree(d.run, null));
    try expect(.bad_argument, d.api.runBuild(d.run, null, 4));
    try expect(.bad_argument, d.api.runSummary(d.run, &n[0], null, &n[2], &n[3]));
    try expect(.bad_argument, d.api.message(d.run, null, &n[0]));
    var p: ?[*]const u8 = null;
    try expect(.bad_argument, d.api.message(d.run, &p, null));

    const closed = d.run;
    try expect(.ok, d.api.close(closed));
    d.run = 0;
    var len: usize = 0;
    for ([_]u64{ closed, 0 }) |h| {
        try expect(.invalid_handle, d.api.close(h));
        try expect(.invalid_handle, d.api.runSet(h, 1, "x", 1));
        try expect(.invalid_handle, d.api.runBegin(h));
        try expect(.invalid_handle, d.api.runTree(h, &digest));
        try expect(.invalid_handle, d.api.runBuild(h, "//p:", 4));
        try expect(.invalid_handle, d.api.runSummary(h, &n[0], &n[1], &n[2], &n[3]));
        try expect(.invalid_handle, d.api.message(h, &p, &len));
        try expect(.invalid_handle, d.api.treeAddPath(h, "p", 1));
    }
    try t.expectEqualStrings("InvalidHandle", std.mem.span(capi.lastError()));
}

test "farmrunner run: a close whose end of the log cannot be written is the store's error, and the handle is closed" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    var d = try Driven.init(t.allocator, &w);
    defer d.deinit();
    try d.set(.request, "request-1");
    try d.begin();
    try expect(.ok, d.build("//p:a"));
    // The log's directory gives way to a file.
    try w.store.dir.rename("requests", "gone");
    try w.store.dir.writeFile(.{ .sub_path = "requests", .data = "" });
    const h = d.run;
    d.run = 0;
    try expect(.other, d.api.close(h));
    try expect(.invalid_handle, d.api.close(h));
}

fn wholeRun(gpa: std.mem.Allocator, w: *kit.World) !void {
    var d = try Driven.init(gpa, w);
    defer d.deinit();
    try d.set(.request, "request-1");
    try d.begin();
    const code = d.build("//p:a");
    // The interpreter reports an allocation refused inside it as the evaluation's error, so it is a target that failed; the standard
    // library's HTTP client reports one refused while it connects as a connection that failed.
    const message_end = switch (@as(Code, @enumFromInt(code))) {
        .targets_failed => "error: out of memory\n",
        .farm_unavailable => ": UnexpectedConnectFailure",
        else => return d.check(code),
    };
    if (std.mem.endsWith(u8, try d.message(), message_end)) return error.OutOfMemory;
    try d.check(code);
}

test "farmrunner run: an allocation that fails in any call is out of memory, or the failure the header says it is, and nothing leaks" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    try t.checkAllAllocationFailures(t.allocator, wholeRun, .{&w});
}

/// A name longer than what an arena has left, so what is made of it asks for memory of its own; a target's name may be this long.
const long = "n" ** 60000;

/// A call with a long text, refused with `code`: `option` set to `text` and the run begun, or with none `text` built.
fn refusedLong(gpa: std.mem.Allocator, w: *kit.World, option: ?run.Option, text: []const u8, code: Code) !void {
    var d = try Driven.init(gpa, w);
    defer d.deinit();
    try d.set(.request, "request-1");
    if (option) |o| try d.set(o, text);
    const got = if (option == null) blk: {
        try d.begin();
        break :blk d.build(text);
    } else d.api.runBegin(d.run);
    if (got == @intFromEnum(Code.out_of_memory)) return error.OutOfMemory;
    if (got == @intFromEnum(Code.targets_failed) and std.mem.endsWith(u8, try d.message(), "error: out of memory\n")) return error.OutOfMemory;
    try expect(code, got);
    try t.expect((try d.message()).len > long.len);
}

test "farmrunner run: an allocation that fails while a long text is refused is out of memory, and nothing leaks" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    const cases = [_]struct { ?run.Option, []const u8, Code }{
        .{ .class, long, .bad_option },
        .{ .platform, "//cfg:" ++ long ++ ":", .bad_option },
        .{ null, "//p:" ++ long ++ ":", .bad_pattern },
        .{ null, "//p:" ++ long, .targets_failed },
    };
    for (cases) |c| try t.checkAllAllocationFailures(t.allocator, refusedLong, .{ &w, c[0], c[1], c[2] });
}

fn longPlatform(gpa: std.mem.Allocator, w: *kit.World) !void {
    var d = try Driven.init(gpa, w);
    defer d.deinit();
    try d.set(.request, "request-1");
    try d.set(.platform, "//cfg:" ++ long);
    try d.begin();
}

test "farmrunner run: an allocation that fails in a begin with a long platform is out of memory, and nothing leaks" {
    var w: kit.World = undefined;
    try w.init();
    defer w.deinit();
    try t.checkAllAllocationFailures(t.allocator, longPlatform, .{&w});
}
