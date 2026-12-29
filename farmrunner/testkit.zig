//! What the tests of the C ABI share: a repository and a store in scratch directories, and the farm's gateway on the loopback interface,
//! port 0, which takes every submit and answers each job's result as built.
const std = @import("std");
const t = std.testing;
const Allocator = std.mem.Allocator;

/// `//p:a` and `//p:b` read one file each; `//p:c` depends on `//p:a`; `//p:x` is not declared.
pub const files = [_][2][]const u8{
    .{ "RULES.toml", "execution_platforms = [\"exec\"]\nglobals = \"prelude/prelude.bzl\"\n\n[cells]\nroot = \".\"\n\n[platforms]\nexec = \"root//cfg:exec\"\nlinux = \"root//cfg:linux\"\n" },
    .{ "prelude/prelude.bzl",
    \\def _impl(ctx):
    \\    return [DefaultInfo()]
    \\
    \\constraint_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {})
    \\constraint_value = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_setting": attrs.dep(providers = [ConstraintSettingInfo]),
    \\})
    \\platform = rule(impl = _impl, is_configuration_rule = True, attrs = {
    \\    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),
    \\})
    \\
    },
    .{ "cfg/RULES",
    \\constraint_setting(name = "os")
    \\constraint_value(name = "linux_os", constraint_setting = ":os")
    \\constraint_value(name = "exec_os", constraint_setting = ":os")
    \\platform(name = "linux", constraint_values = [":linux_os"])
    \\platform(name = "exec", constraint_values = [":exec_os"])
    \\
    },
    .{ "p/defs.bzl",
    \\def _keep(ctx):
    \\    out = ctx.actions.copy_file("o.txt", ctx.attrs.src)
    \\    return [DefaultInfo(default_output = out)]
    \\keep = rule(impl = _keep, attrs = {
    \\    "src": attrs.source(),
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\})
    \\
    },
    .{ "p/RULES",
    \\load("//p:defs.bzl", "keep")
    \\keep(name = "a", src = "a.txt", visibility = ["PUBLIC"])
    \\keep(name = "b", src = "b.txt")
    \\
    },
    .{ "p/a.txt", "the input of a" },
    .{ "p/b.txt", "the input of b" },
    .{ "q/RULES", "load(\"//p:defs.bzl\", \"keep\")\nkeep(name = \"c\", src = \"c.txt\", deps = [\"//p:a\"])\n" },
    .{ "q/c.txt", "the input of c" },
};

/// The digest of the record every job of the gateway says it stored.
pub const built_record = "ab" ** 32;

pub const Gateway = struct {
    server: std.net.Server,
    thread: std.Thread = undefined,
    stopping: std.atomic.Value(bool) = .init(false),
    arena: std.heap.ArenaAllocator,
    /// The bodies of the submits, in order, and the bearer token of the last call. Read once every call was answered.
    submits: std.ArrayList([]const u8) = .empty,
    authorization: []const u8 = "",
    /// The answer to every submit in place of 201: its status, and its body.
    refusal: ?struct { status: u16, body: []const u8 } = null,
    /// The answer to every ask of a result in place of a job built.
    result: ?[]const u8 = null,

    pub fn start(gpa: Allocator) !*Gateway {
        const g = try gpa.create(Gateway);
        errdefer gpa.destroy(g);
        const addr = try std.net.Address.parseIp4("127.0.0.1", 0);
        g.* = .{ .server = try addr.listen(.{ .reuse_address = true }), .arena = .init(gpa) };
        errdefer g.server.deinit();
        g.thread = try std.Thread.spawn(.{}, serve, .{g});
        return g;
    }

    pub fn stop(g: *Gateway) void {
        g.stopping.store(true, .release);
        if (std.net.tcpConnectToAddress(g.server.listen_address)) |c| c.close() else |_| {}
        g.thread.join();
        g.server.deinit();
        const gpa = g.arena.child_allocator;
        g.arena.deinit();
        gpa.destroy(g);
    }

    /// The gateway's endpoint, in `buf`.
    pub fn endpoint(g: *Gateway, buf: []u8) ![]const u8 {
        return std.fmt.bufPrint(buf, "http://127.0.0.1:{d}", .{g.server.listen_address.getPort()});
    }

    fn serve(g: *Gateway) void {
        while (true) {
            const conn = g.server.accept() catch continue;
            defer conn.stream.close();
            if (g.stopping.load(.acquire)) return;
            g.handle(conn) catch {};
        }
    }

    fn handle(g: *Gateway, conn: std.net.Server.Connection) !void {
        const a = g.arena.allocator();
        var rbuf: [8192]u8 = undefined;
        var wbuf: [1024]u8 = undefined;
        var reader = conn.stream.reader(&rbuf);
        var writer = conn.stream.writer(&wbuf);
        const w = &writer.interface;
        var srv = std.http.Server.init(reader.interface(), w);
        var req = try srv.receiveHead();
        const post = req.head.method == .POST;
        var it = req.iterateHeaders();
        while (it.next()) |h| {
            if (std.ascii.eqlIgnoreCase(h.name, "authorization")) g.authorization = try a.dupe(u8, h.value);
        }
        if (req.head.content_length) |n| {
            var bbuf: [4096]u8 = undefined;
            const body = try req.readerExpectNone(&bbuf).readAlloc(a, @intCast(n));
            if (post) try g.submits.append(a, body);
        }
        var status: u16 = if (post) 201 else 200;
        var answer: []const u8 = "{\"job\":{}}";
        if (post) {
            if (g.refusal) |r| {
                status = r.status;
                answer = r.body;
            }
        } else answer = g.result orelse blk: {
            const line = "built " ++ built_record ++ " shared written ran 1\n";
            var text: [std.base64.standard.Encoder.calcSize(line.len)]u8 = undefined;
            break :blk try std.fmt.allocPrint(a, "{{\"result\":{{\"state\":\"JOB_STATE_SUCCEEDED\",\"exitCode\":0,\"stdoutTail\":\"{s}\"}}}}", .{std.base64.standard.Encoder.encode(&text, line)});
        };
        try w.print("HTTP/1.1 {d} X\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{ status, answer.len });
        try w.writeAll(answer);
        try w.flush();
    }
};

/// The repository and an empty store in scratch directories of a test, and the gateway.
pub const World = struct {
    repo: t.TmpDir,
    store: t.TmpDir,
    repo_path: []const u8,
    store_path: []const u8,
    gateway: *Gateway,
    endpoint_buf: [64]u8 = undefined,

    pub fn init(w: *World) !void {
        w.* = .{ .repo = t.tmpDir(.{}), .store = t.tmpDir(.{}), .repo_path = "", .store_path = "", .gateway = try Gateway.start(t.allocator) };
        for (files) |f| {
            if (std.fs.path.dirname(f[0])) |d| try w.repo.dir.makePath(d);
            try w.repo.dir.writeFile(.{ .sub_path = f[0], .data = f[1] });
        }
        w.repo_path = try w.repo.dir.realpathAlloc(t.allocator, ".");
        w.store_path = try w.store.dir.realpathAlloc(t.allocator, ".");
    }

    pub fn deinit(w: *World) void {
        w.gateway.stop();
        t.allocator.free(w.repo_path);
        t.allocator.free(w.store_path);
        w.repo.cleanup();
        w.store.cleanup();
    }

    pub fn endpoint(w: *World) ![]const u8 {
        return w.gateway.endpoint(&w.endpoint_buf);
    }

    /// The bytes of the object `key` of the store. The caller frees them.
    pub fn object(w: *World, key: []const u8) ![]u8 {
        return w.store.dir.readFileAlloc(t.allocator, key, 1 << 20);
    }
};

/// The names of a tree list a text holds: whether `name` is one of them. A list keeps each name once, whole, in its blob of names.
pub fn holds(list: []const u8, name: []const u8) bool {
    return std.mem.indexOf(u8, list, name) != null;
}
