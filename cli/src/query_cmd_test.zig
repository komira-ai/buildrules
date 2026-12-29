//! query_commands: `buildrules deps`, `rdeps`, `owners`, `targets`, `uquery` and `affected` (query_cmd.zig) read the graph from the store the
//! command line names: a directory store (`--store DIR`, under the context's directory) or an S3 front (`--endpoint URL --bucket NAME`, here a front faked in
//! this process on loopback, port 0, that answers 404 to every request). At most one store is named; a request to the front is signed when the
//! injected environment holds both a key id and a secret, and anonymous otherwise. The queries themselves are held by the engine's tests; here
//! each command is run on a graph written by `buildrules graph from-buck2`. `affected` asks the context's directory whether each path is in it.
//! With no store named, each command is run on the packages of the context's directory, all evaluated first, with `--cell` the root cell.

const std = @import("std");
const kit = @import("testkit.zig");
const main = @import("main.zig");
const query_cmd = @import("query_cmd.zig");
const command = @import("query").command;
const t = std.testing;

fn envNone(_: []const u8) ?[]const u8 {
    return null;
}

fn envWithoutSecret(name: []const u8) ?[]const u8 {
    return if (std.mem.eql(u8, name, "AWS_ACCESS_KEY_ID")) "testkey" else null;
}

fn envWithoutId(name: []const u8) ?[]const u8 {
    return if (std.mem.eql(u8, name, "AWS_SECRET_ACCESS_KEY")) "testsecret" else null;
}

fn envKeys(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "AWS_ACCESS_KEY_ID")) return "testkey";
    if (std.mem.eql(u8, name, "AWS_SECRET_ACCESS_KEY")) return "testsecret";
    return null;
}

fn envKeysAndRegion(name: []const u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "AWS_REGION")) return "eu-west-1";
    return envKeys(name);
}

/// The fake front: every request is recorded and answered 404.
const Front = struct {
    server: std.net.Server,
    thread: std.Thread = undefined,
    stopping: std.atomic.Value(bool) = std.atomic.Value(bool).init(false),
    port: u16,
    mutex: std.Thread.Mutex = .{},
    requests: usize = 0,
    auth: [512]u8 = undefined,
    auth_len: ?usize = null,

    const gpa = std.heap.page_allocator;

    fn start() !*Front {
        const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
        const f = try gpa.create(Front);
        f.* = .{ .server = try addr.listen(.{ .reuse_address = true }), .port = 0 };
        f.port = f.server.listen_address.getPort();
        f.thread = try std.Thread.spawn(.{}, serve, .{f});
        return f;
    }

    fn stop(f: *Front) void {
        f.stopping.store(true, .release);
        if (std.net.tcpConnectToAddress(f.server.listen_address)) |s| s.close() else |_| {}
        f.thread.join();
        f.server.deinit();
        gpa.destroy(f);
    }

    fn endpoint(f: *Front, buf: []u8) ![]const u8 {
        return std.fmt.bufPrint(buf, "http://127.0.0.1:{d}", .{f.port});
    }

    /// The Authorization header of the last request, copied; null when it carried none.
    fn authorization(f: *Front, out: []u8) ?[]const u8 {
        f.mutex.lock();
        defer f.mutex.unlock();
        const n = f.auth_len orelse return null;
        @memcpy(out[0..n], f.auth[0..n]);
        return out[0..n];
    }

    fn count(f: *Front) usize {
        f.mutex.lock();
        defer f.mutex.unlock();
        return f.requests;
    }

    fn serve(f: *Front) void {
        while (!f.stopping.load(.acquire)) {
            const conn = f.server.accept() catch continue;
            defer conn.stream.close();
            if (f.stopping.load(.acquire)) return;
            f.handle(conn) catch {};
        }
    }

    fn handle(f: *Front, conn: std.net.Server.Connection) !void {
        var rbuf: [8192]u8 = undefined;
        var wbuf: [1024]u8 = undefined;
        var reader = conn.stream.reader(&rbuf);
        var writer = conn.stream.writer(&wbuf);
        const w = &writer.interface;
        var srv = std.http.Server.init(reader.interface(), w);
        const req = try srv.receiveHead();
        f.mutex.lock();
        f.requests += 1;
        f.auth_len = null;
        var it = req.iterateHeaders();
        while (it.next()) |h| {
            if (!std.ascii.eqlIgnoreCase(h.name, "authorization")) continue;
            const n = @min(h.value.len, f.auth.len);
            @memcpy(f.auth[0..n], h.value[0..n]);
            f.auth_len = n;
        }
        f.mutex.unlock();
        try w.writeAll("HTTP/1.1 404 X\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        try w.flush();
    }
};

/// A harness whose directory holds a graph store `o`: the tables of two targets, `//a:a` depending on `//b:b`, written by `graph from-buck2`.
fn withGraph() !*kit.Harness {
    const h = try kit.Harness.create();
    errdefer h.destroy();
    try h.put("repo/a/a.zig", "const a = 1;\n");
    try h.put("q.json",
        \\{"buildrules//a:a":{"buck.type":"zig_test","buck.deps":["buildrules//b:b"],"src":"buildrules//a/a.zig"},
        \\ "buildrules//b:b":{"buck.type":"zig_module","buck.deps":[]}}
    );
    const code = main.run(&h.ctx, &.{ "graph", "from-buck2", "--uquery", "q.json", "--cell", "buildrules", "--trunk", "1", "--out", "o", "--repo", "repo" });
    try t.expectEqual(@as(u8, 0), code);
    return h;
}

fn io(h: *kit.Harness) query_cmd.Io {
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    return .{ .gpa = h.a(), .dir = h.tmp.dir, .out = &h.out.writer, .err = &h.err.writer };
}

fn expectUsage(h: *kit.Harness, argv: []const []const u8, says: []const u8) !void {
    try t.expectEqual(@as(u8, 2), query_cmd.runWith(io(h), envNone, "targets", argv));
    try t.expectEqualStrings("", h.out.written());
    const want = try std.fmt.allocPrint(t.allocator, "buildrules: targets: {s}\n{s}", .{ says, command.usage_text });
    defer t.allocator.free(want);
    try t.expectEqualStrings(want, h.err.written());
}

test "query_commands: targets, deps, rdeps, owners and uquery answer from a directory store, whose flag is the program's and not the command's" {
    const h = try withGraph();
    defer h.destroy();
    const store = [_][]const u8{ "--store", "o", "--cell", "buildrules" };
    try t.expectEqual(@as(u8, 0), query_cmd.runWith(io(h), envNone, "targets", &(store ++ [_][]const u8{"//..."})));
    try t.expectEqualStrings("", h.err.written());
    try t.expect(kit.contains(h.out.written(), "a:a"));
    try t.expect(kit.contains(h.out.written(), "b:b"));
    // The store flags may come after the command's arguments.
    try t.expectEqual(@as(u8, 0), query_cmd.runWith(io(h), envNone, "deps", &([_][]const u8{"//a:a"} ++ store)));
    try t.expect(kit.contains(h.out.written(), "b:b"));
    try t.expectEqual(@as(u8, 0), query_cmd.runWith(io(h), envNone, "rdeps", &(store ++ [_][]const u8{"//b:b"})));
    try t.expect(kit.contains(h.out.written(), "a:a"));
    try t.expectEqual(@as(u8, 0), query_cmd.runWith(io(h), envNone, "owners", &(store ++ [_][]const u8{"a/a.zig"})));
    try t.expect(kit.contains(h.out.written(), "a:a"));
    try t.expectEqual(@as(u8, 0), query_cmd.runWith(io(h), envNone, "uquery", &(store ++ [_][]const u8{ "deps(//a:a, 0)", "--json" })));
    try t.expect(kit.contains(h.out.written(), "a:a"));
    try t.expect(!kit.contains(h.out.written(), "b:b"));
}

test "query_commands: affected asks the context's directory for each path: one it holds marks its owners, one it lacks the package above it" {
    const h = try withGraph();
    defer h.destroy();
    try h.put("a/a.zig", "const a = 1;\n");
    const store = [_][]const u8{ "--store", "o", "--cell", "buildrules" };
    try t.expectEqual(@as(u8, 0), query_cmd.runWith(io(h), envNone, "affected", &(store ++ [_][]const u8{ "--paths", "a/a.zig" })));
    try t.expectEqualStrings("0 buildrules//a:a zig_test\n", h.out.written());
    try t.expectEqualStrings("buildrules: affected: rule files: unrecorded\n", h.err.written());
    // b/gone.zig is in no tree: package b, the nearest above it, is marked, and a:a depends on it.
    try t.expectEqual(@as(u8, 0), query_cmd.runWith(io(h), envNone, "affected", &(store ++ [_][]const u8{ "--paths", "b/gone.zig" })));
    try t.expectEqualStrings("0 buildrules//b:b zig_module\n1 buildrules//a:a zig_test\n", h.out.written());
    try t.expectEqualStrings(
        \\buildrules: affected: rule files: unrecorded
        \\buildrules: affected: note: `b/gone.zig` is not in the tree: every target of package `buildrules//b` is marked
        \\
    , h.err.written());
}

test "query_commands: a store directory that cannot be opened is a failure naming it" {
    const h = try withGraph();
    defer h.destroy();
    try t.expectEqual(@as(u8, 1), query_cmd.runWith(io(h), envNone, "targets", &.{ "--store", "missing", "--cell", "buildrules", "//..." }));
    try t.expectEqualStrings("", h.out.written());
    try t.expectEqualStrings("buildrules: targets: cannot open the store missing: FileNotFound\n", h.err.written());
}

test "query_commands: a store that holds no graph says so" {
    const h = try withGraph();
    defer h.destroy();
    try h.tmp.dir.makePath("empty");
    try t.expectEqual(@as(u8, 1), query_cmd.runWith(io(h), envNone, "targets", &.{ "--store", "empty", "--cell", "buildrules", "//..." }));
    try t.expectEqualStrings("buildrules: targets: main has no head: no graph was written to it\n", h.err.written());
}

test "query_commands: at most one store is named, and each store flag has a value, once" {
    const h = try withGraph();
    defer h.destroy();
    const cell = [_][]const u8{ "--cell", "buildrules", "//..." };
    try expectUsage(h, &([_][]const u8{ "--bucket", "graphs" } ++ cell), "--bucket needs --endpoint");
    try expectUsage(h, &([_][]const u8{ "--endpoint", "http://127.0.0.1:1" } ++ cell), "--endpoint needs --bucket");
    try expectUsage(h, &([_][]const u8{ "--store", "o", "--endpoint", "http://127.0.0.1:1" } ++ cell), "--store and --endpoint name two stores: give one");
    try expectUsage(h, &([_][]const u8{ "--store", "o", "--bucket", "graphs" } ++ cell), "--store and --endpoint name two stores: give one");
    try expectUsage(h, &([_][]const u8{ "--store", "o", "--store", "o" } ++ cell), "--store given twice");
    try expectUsage(h, &([_][]const u8{ "--endpoint", "a", "--endpoint", "b" } ++ cell), "--endpoint given twice");
    try expectUsage(h, &([_][]const u8{ "--bucket", "a", "--bucket", "b" } ++ cell), "--bucket given twice");
    try expectUsage(h, &.{"--store"}, "--store needs a value");
    try expectUsage(h, &.{"--endpoint"}, "--endpoint needs a value");
    try expectUsage(h, &.{"--bucket"}, "--bucket needs a value");
}

test "query_commands: an endpoint that is not an http or https address is refused by name" {
    const h = try withGraph();
    defer h.destroy();
    try t.expectEqual(@as(u8, 1), query_cmd.runWith(io(h), envNone, "targets", &.{ "--endpoint", "ftp://x", "--bucket", "graphs", "--cell", "buildrules", "//..." }));
    try t.expectEqualStrings("buildrules: targets: cannot use the store ftp://x: BadEndpoint\n", h.err.written());
}

test "query_commands: the whole run reads the process environment and a usage error needs none" {
    const h = try withGraph();
    defer h.destroy();
    try t.expectEqual(@as(?[]const u8, null), query_cmd.processEnv("BUILDRULES_QUERY_CMD_TEST_UNSET_VARIABLE"));
    try t.expectEqual(@as(u8, 2), query_cmd.run(io(h), "targets", &.{ "--bucket", "graphs", "--cell", "buildrules", "//..." }));
    try t.expect(std.mem.startsWith(u8, h.err.written(), "buildrules: targets: --bucket needs --endpoint"));
}

test "query_commands: an S3 front that holds no head is a failure of the graph, and the request is unsigned without both keys" {
    const h = try withGraph();
    defer h.destroy();
    const f = try Front.start();
    defer f.stop();
    var ep: [64]u8 = undefined;
    const argv = [_][]const u8{ "--endpoint", try f.endpoint(&ep), "--bucket", "graphs", "--cell", "buildrules", "//..." };
    var seen: [512]u8 = undefined;
    const envs = [_]query_cmd.Env{ envNone, envWithoutSecret, envWithoutId };
    for (envs) |env| {
        const before = f.count();
        try t.expectEqual(@as(u8, 1), query_cmd.runWith(io(h), env, "targets", &argv));
        try t.expectEqualStrings("buildrules: targets: main has no head: no graph was written to it\n", h.err.written());
        try t.expect(f.count() > before);
        try t.expectEqual(@as(?[]const u8, null), f.authorization(&seen));
    }
}

test "query_commands: with a key id and a secret in the environment every request is signed, for the region of the environment when it names one" {
    const h = try withGraph();
    defer h.destroy();
    const f = try Front.start();
    defer f.stop();
    var ep: [64]u8 = undefined;
    const argv = [_][]const u8{ "--endpoint", try f.endpoint(&ep), "--bucket", "graphs", "--cell", "buildrules", "//..." };
    var seen: [512]u8 = undefined;
    try t.expectEqual(@as(u8, 1), query_cmd.runWith(io(h), envKeys, "targets", &argv));
    const plain = f.authorization(&seen) orelse return error.TestUnexpectedResult;
    try t.expect(std.mem.startsWith(u8, plain, "AWS4-HMAC-SHA256 Credential=testkey/"));
    try t.expect(kit.contains(plain, "/us-east-1/s3/aws4_request"));
    try t.expectEqual(@as(u8, 1), query_cmd.runWith(io(h), envKeysAndRegion, "targets", &argv));
    const regional = f.authorization(&seen) orelse return error.TestUnexpectedResult;
    try t.expect(kit.contains(regional, "/eu-west-1/s3/aws4_request"));
    try t.expectEqualStrings("buildrules: targets: main has no head: no graph was written to it\n", h.err.written());
}

test "query_commands: a region that is not a name is refused as a store that cannot be used" {
    const h = try withGraph();
    defer h.destroy();
    const Bad = struct {
        fn env(name: []const u8) ?[]const u8 {
            if (std.mem.eql(u8, name, "AWS_REGION")) return "a/b";
            return envKeys(name);
        }
    };
    try t.expectEqual(@as(u8, 1), query_cmd.runWith(io(h), Bad.env, "targets", &.{ "--endpoint", "http://127.0.0.1:1", "--bucket", "graphs", "--cell", "buildrules", "//..." }));
    try t.expectEqualStrings("buildrules: targets: cannot use the store http://127.0.0.1:1: BadCredentials\n", h.err.written());
}

test "query_commands: an allocation that fails before the command starts is a failure, not a crash" {
    const h = try withGraph();
    defer h.destroy();
    const argv = [_][]const u8{ "--store", "o", "--cell", "buildrules", "//..." };
    const says = [_][]const u8{
        "buildrules: targets: cannot resolve the root of the repository: OutOfMemory\n",
        "buildrules: targets: out of memory\n",
    };
    for (says, 0..) |want, i| {
        var fa = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = i });
        var c = io(h);
        c.gpa = fa.allocator();
        try t.expectEqual(@as(u8, 1), query_cmd.runWith(c, envNone, "targets", &argv));
        try t.expectEqualStrings(want, h.err.written());
    }
}

test "query_commands: the program lists the commands and prints the command's usage for each, which names the working directory as the graph with no store (defect: the usage still says a store is required)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    // The next run writes over the harness's buffers, so the program's usage is copied first.
    const top = try h.a().dupe(u8, h.run(&.{"--help"}).out);
    for ([_][]const u8{ "deps", "rdeps", "owners", "targets", "uquery", "affected" }) |verb| {
        const line = try std.fmt.allocPrint(h.a(), "\n  {s} ", .{verb});
        try t.expect(kit.contains(top, line));
        const help = h.run(&.{ verb, "--help" });
        try t.expectEqual(@as(u8, 0), help.code);
        try t.expectEqualStrings(command.usage_text ++ "\n", help.out);
        try t.expect(kit.contains(help.out, "With no STORE, every\npackage of the working directory"));
        try t.expect(kit.contains(help.out, "slow in a big repository"));
    }
    try t.expect(kit.contains(top, "from the packages of the working directory, all evaluated first (slow in a big repository)"));
    try t.expect(!kit.contains(top, "from a graph store\n"));
}

test "query_commands: a command with no store evaluates the working directory, so with no RULES.toml it fails naming it, and with one a command line it cannot take is a usage error (defect: a command without a store is refused as a usage error)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const none = h.run(&.{ "deps", "//a:a" });
    try t.expectEqual(@as(u8, 1), none.code);
    try t.expectEqualStrings("", none.out);
    try t.expect(std.mem.startsWith(u8, none.err, "buildrules: deps: cannot read RULES.toml: "));
    try h.put("RULES.toml", local_rules);
    try h.put("rules/defs.bzl", local_defs);
    try h.put("p/RULES", "load(\"//rules:defs.bzl\", \"node\")\nnode(name = \"p\")\n");
    const bad = h.run(&.{"deps"});
    try t.expectEqual(@as(u8, 2), bad.code);
    try t.expectEqualStrings("", bad.out);
    try t.expectEqualStrings("buildrules: deps: takes one target, given 0\n" ++ command.usage_text, bad.err);
}

test "query_commands: the program runs a query on the graph of a directory store" {
    const h = try withGraph();
    defer h.destroy();
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    try t.expectEqual(@as(u8, 0), main.run(&h.ctx, &.{ "targets", "--store", "o", "--cell", "buildrules", "//..." }));
    try t.expectEqualStrings("", h.err.written());
    try t.expect(kit.contains(h.out.written(), "a:a"));
}

test "query_commands: an error stream that refuses writes does not change the exit code of a failure or a usage error" {
    const h = try withGraph();
    defer h.destroy();
    const prefix = "buildrules: targets: ";
    // 0: the very first write fails; 25: the prefix fits and the message does not; 200: the message fits and the usage text does not.
    for ([_]usize{ 0, 25, 200 }) |size| {
        var buf: [200]u8 = undefined;
        var w = std.Io.Writer.fixed(buf[0..size]);
        var c = io(h);
        c.err = &w;
        try t.expectEqual(@as(u8, 2), query_cmd.runWith(c, envNone, "targets", &.{"--store"}));
        try t.expectEqual(@as(u8, 1), query_cmd.runWith(c, envNone, "targets", &.{ "--store", "missing" }));
        try t.expectEqualStrings("", h.out.written());
    }
    var whole: [200]u8 = undefined;
    var fw = std.Io.Writer.fixed(&whole);
    var wc = io(h);
    wc.err = &fw;
    try t.expectEqual(@as(u8, 2), query_cmd.runWith(wc, envNone, "targets", &.{"--store"}));
    try t.expect(std.mem.startsWith(u8, fw.buffered(), prefix ++ "--store needs a value\n"));
}

test "query_commands: targets --json with no store evaluates the build files of the context's directory and prints their targets" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put("RULES.toml", "[cells]\nroot = \".\"\n");
    try h.put("rules/defs.bzl", "simple = rule(impl = len, attrs = {\"out\": attrs.string(default = \"\")})\n");
    try h.put("pkg/RULES", "load(\"//rules:defs.bzl\", \"simple\")\nsimple(name = \"a\", out = package_name())\n");
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    try t.expectEqual(@as(u8, 0), main.run(&h.ctx, &.{ "targets", "--json", "//pkg:" }));
    try t.expectEqualStrings("", h.err.written());
    try t.expectEqualStrings(
        \\[
        \\  {
        \\    "buck.type":"root//rules/defs.bzl:simple",
        \\    "buck.deps":[],
        \\    "buck.inputs":[],
        \\    "buck.package":"root//pkg",
        \\    "name":"a",
        \\    "visibility":[],
        \\    "within_view":["PUBLIC"],
        \\    "out":"pkg"
        \\  }
        \\]
        \\
    , h.out.written());
    // With a store, --json is the query's own flag.
    try t.expectEqual(@as(u8, 1), query_cmd.runWith(io(h), envNone, "targets", &.{ "--json", "--store", "missing", "//..." }));
    try t.expect(kit.contains(h.err.written(), "cannot open the store missing"));
}

const local_rules = "[cells]\nroot = \".\"\n";
const local_defs = "node = rule(impl = len, attrs = {\"deps\": attrs.list(attrs.dep(), default = []), \"srcs\": attrs.list(attrs.source(), default = [])})\n";

/// A harness whose directory holds a repository: package `app` (`app:app`, which depends on `lib:lib`) and package `lib` (`lib:lib`, and
/// `lib:extra`, which depends on it), with no graph store.
fn withRepo() !*kit.Harness {
    const h = try kit.Harness.create();
    errdefer h.destroy();
    try h.put("RULES.toml", local_rules);
    try h.put("rules/defs.bzl", local_defs);
    try h.put("app/RULES", "load(\"//rules:defs.bzl\", \"node\")\nnode(name = \"app\", deps = [\"//lib:lib\"], srcs = [\"main.txt\"])\n");
    try h.put("app/main.txt", "main");
    try h.put("lib/RULES", "load(\"//rules:defs.bzl\", \"node\")\nnode(name = \"lib\", srcs = [\"lib.txt\"])\nnode(name = \"extra\", deps = [\":lib\"])\n");
    try h.put("lib/lib.txt", "lib");
    return h;
}

/// `main.run` on `argv` and what it printed, with none of the replays of `Harness.run`: a command that prints its answer ends 1 when its
/// output stream fails, where the replays expect the exit code it ended with when the streams worked.
fn direct(h: *kit.Harness, argv: []const []const u8) kit.Run {
    h.out.clearRetainingCapacity();
    h.err.clearRetainingCapacity();
    const code = main.run(&h.ctx, argv);
    return .{ .code = code, .out = h.out.written(), .err = h.err.written() };
}

/// The lines of `text`, sorted and joined, for an answer whose order the test does not pin.
fn sortedLines(h: *kit.Harness, text: []const u8) ![]const u8 {
    var lines: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| if (l.len > 0) try lines.append(h.a(), l);
    std.mem.sort([]const u8, lines.items, {}, struct {
        fn less(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.lessThan(u8, x, y);
        }
    }.less);
    return std.mem.join(h.a(), "\n", lines.items);
}

test "query_commands: with no store each command answers from every package of the working directory, its cell the root cell (defect: a command with no store needs a graph store, or sees only the packages its pattern names)" {
    const h = try withRepo();
    defer h.destroy();
    const targets = direct(h, &.{ "targets", "//..." });
    try t.expectEqual(@as(u8, 0), targets.code);
    try t.expectEqualStrings("", targets.err);
    try t.expectEqualStrings("root//app:app\nroot//lib:extra\nroot//lib:lib", try sortedLines(h, targets.out));
    // `app:app`, in another package than `lib:lib`, and `lib:extra` depend on it: neither package is named.
    const rdeps = direct(h, &.{ "rdeps", "//lib:lib" });
    try t.expectEqual(@as(u8, 0), rdeps.code);
    try t.expectEqualStrings("root//app:app\nroot//lib:extra\nroot//lib:lib", try sortedLines(h, rdeps.out));
    const deps = direct(h, &.{ "deps", "//app:app" });
    try t.expectEqual(@as(u8, 0), deps.code);
    try t.expectEqualStrings("root//app:app\nroot//lib:lib", try sortedLines(h, deps.out));
    const owners = direct(h, &.{ "owners", "lib/lib.txt" });
    try t.expectEqual(@as(u8, 0), owners.code);
    try t.expectEqualStrings("root//lib:lib\n", owners.out);
    const uquery = direct(h, &.{ "uquery", "deps(//app:app, 0)", "--json" });
    try t.expectEqual(@as(u8, 0), uquery.code);
    try t.expect(kit.contains(uquery.out, "root//app:app"));
    try t.expect(!kit.contains(uquery.out, "root//lib:lib"));
    // A command that prints nothing is also run as the harness replays it, with its output streams and its allocations failing.
    const unowned = h.run(&.{ "owners", "app/other.txt" });
    try t.expectEqual(@as(u8, 0), unowned.code);
    try t.expectEqualStrings("", unowned.out);
}

test "query_commands: affected with no store marks the owners of an edited file of the working directory and what depends on them, in waves (defect: affected needs a graph store)" {
    const h = try withRepo();
    defer h.destroy();
    const edited = direct(h, &.{ "affected", "--paths", "lib/lib.txt" });
    try t.expectEqual(@as(u8, 0), edited.code);
    try t.expectEqualStrings("0 root//lib:lib node\n1 root//app:app node\n1 root//lib:extra node\n", edited.out);
    try t.expect(kit.contains(edited.err, "rule files: unrecorded"));
}

test "query_commands: with no store --cell may be the root cell and no other, and --space, --trunk and --at, which name a stored graph, are refused (defect: a cell the graph does not hold answers an empty graph)" {
    const h = try withRepo();
    defer h.destroy();
    try t.expectEqual(@as(u8, 0), query_cmd.runWith(io(h), envNone, "owners", &.{ "--cell", "root", "lib/lib.txt" }));
    try t.expectEqualStrings("root//lib:lib\n", h.out.written());
    try t.expectEqual(@as(u8, 2), query_cmd.runWith(io(h), envNone, "owners", &.{ "lib/lib.txt", "--cell", "other" }));
    try t.expectEqualStrings("buildrules: owners: --cell other is not the root cell of this directory, root\n" ++ command.usage_text, h.err.written());
    try t.expectEqual(@as(u8, 2), query_cmd.runWith(io(h), envNone, "owners", &.{ "lib/lib.txt", "--cell" }));
    try t.expectEqualStrings("buildrules: owners: --cell needs a value\n" ++ command.usage_text, h.err.written());
    for ([_][]const u8{ "--space", "--trunk", "--at" }) |flag| {
        try t.expectEqual(@as(u8, 2), query_cmd.runWith(io(h), envNone, "targets", &.{ flag, "1", "//..." }));
        const says = try std.fmt.allocPrint(h.a(), "buildrules: targets: {s} names a stored graph: give --store DIR, or --endpoint URL --bucket NAME\n", .{flag});
        try t.expectEqualStrings(try std.mem.concat(h.a(), u8, &.{ says, command.usage_text }), h.err.written());
    }
}

test "query_commands: with a store --cell is still required (defect: --cell defaults for a store, whose cell is not the working directory's)" {
    const h = try withGraph();
    defer h.destroy();
    try t.expectEqual(@as(u8, 2), query_cmd.runWith(io(h), envNone, "targets", &.{ "--store", "o", "//..." }));
    try t.expectEqualStrings("buildrules: targets: --cell is required\n" ++ command.usage_text, h.err.written());
}

test "query_commands: a package that fails to evaluate fails a command with no store, with the evaluator's message and nothing printed (defect: the failing package is left out and rdeps answers without it)" {
    const h = try withRepo();
    defer h.destroy();
    try h.put("bad/RULES", "fail(\"boom\")\n");
    const r = h.run(&.{ "rdeps", "//lib:lib" });
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("", r.out);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: rdeps: Error evaluating build file: "));
    try t.expect(kit.contains(r.err, "boom"));
}

test "query_commands: targets --json with no store still prints the build files' targets as Buck2 does, not the graph's rows (defect: the local graph takes over targets --json)" {
    const h = try withRepo();
    defer h.destroy();
    try t.expectEqual(@as(u8, 0), query_cmd.runWith(io(h), envNone, "targets", &.{ "--json", "//lib:lib" }));
    try t.expect(kit.contains(h.out.written(), "\"buck.package\":\"root//lib\""));
}

test "query_commands: an allocation that fails while the working directory's graph is loaded fails the command with out of memory, and no answer is printed from half a graph (defect: a failed allocation is swallowed into a graph that lacks a package)" {
    const h = try withRepo();
    defer h.destroy();
    var said_out_of_memory = false;
    var k: usize = 0;
    while (k < 48) : (k += 1) {
        var fa = t.FailingAllocator.init(h.a(), .{ .fail_index = k });
        var c = io(h);
        c.gpa = fa.allocator();
        const code = query_cmd.runWith(c, envNone, "owners", &.{"lib/lib.txt"});
        if (!fa.has_induced_failure) {
            try t.expectEqual(@as(u8, 0), code);
            try t.expectEqualStrings("root//lib:lib\n", h.out.written());
            continue;
        }
        try t.expectEqual(@as(u8, 1), code);
        try t.expectEqualStrings("", h.out.written());
        try t.expect(std.mem.startsWith(u8, h.err.written(), "buildrules: owners: "));
        if (std.mem.eql(u8, h.err.written(), "buildrules: owners: out of memory\n")) said_out_of_memory = true;
    }
    try t.expect(said_out_of_memory);
}

/// An allocator that refuses the `fail_at`th request (counting from 0) for `min` bytes or more, and every attempt to grow a block
/// in place to that size, so that a block that large is always a request of its own. Everything smaller goes to `under`.
const RefusesLarge = struct {
    under: std.mem.Allocator,
    min: usize,
    fail_at: usize,
    seen: usize = 0,
    refused: bool = false,

    fn allocator(self: *RefusesLarge) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const self: *RefusesLarge = @ptrCast(@alignCast(ctx));
        if (len >= self.min) {
            self.seen += 1;
            if (self.seen - 1 == self.fail_at) {
                self.refused = true;
                return null;
            }
        }
        return self.under.rawAlloc(len, alignment, ra);
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const self: *RefusesLarge = @ptrCast(@alignCast(ctx));
        if (new_len >= self.min) return false;
        return self.under.rawResize(memory, alignment, new_len, ra);
    }

    fn remap(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) ?[*]u8 {
        const self: *RefusesLarge = @ptrCast(@alignCast(ctx));
        if (new_len >= self.min) return null;
        return self.under.rawRemap(memory, alignment, new_len, ra);
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const self: *RefusesLarge = @ptrCast(@alignCast(ctx));
        self.under.rawFree(memory, alignment, ra);
    }
};

test "query_commands: a command line too large to be copied after the graph is loaded fails the command with out of memory, the error of the copy and not a crash (defect: the copy of the command line into the graph's arguments is unchecked)" {
    const h = try withRepo();
    defer h.destroy();
    const n: usize = 1 << 18;
    const argv = try h.a().alloc([]const u8, n);
    @memset(argv, "lib/lib.txt");
    // The first argument is a flag the command does not know, so a run that gets past the copy ends at once in its usage error.
    argv[0] = "--no-such-flag";
    var refused: usize = 0;
    var k: usize = 0;
    while (k < 16) : (k += 1) {
        var big: RefusesLarge = .{ .under = h.a(), .min = n * @sizeOf([]const u8), .fail_at = k };
        var c = io(h);
        c.gpa = big.allocator();
        const code = query_cmd.runWith(c, envNone, "owners", argv);
        if (!big.refused) {
            try t.expectEqual(@as(u8, 2), code);
            try t.expect(kit.contains(h.err.written(), "unknown flag --no-such-flag"));
            break;
        }
        refused += 1;
        try t.expectEqual(@as(u8, 1), code);
        try t.expectEqualStrings("buildrules: owners: out of memory\n", h.err.written());
    } else return error.TestUnexpectedResult;
    // The copy of the command line into the list the command reads, and the list of the store arguments before it, each fail it.
    try t.expect(refused >= 2);
}
