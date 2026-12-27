//! What the tests of the local runner's request share (request_test.zig, request_arena_test.zig, outputs_test.zig and
//! outputs_fail_test.zig): package `x`, whose targets fail in the ways a request has to tell apart, a sandbox that ends each run the way
//! it is told to, a store that answers no read of a blob, and the entry of a plan by its target.
const std = @import("std");
const Allocator = std.mem.Allocator;
const graph = @import("buck2_graph").graph;
const job = @import("job");
const executor = job.executor;
const store_mod = @import("store");
const ac = store_mod.ac_record;
const kit = @import("local_kit_test.zig");
const request = @import("request.zig");

// ---------------------------------------------------------------------------------------------------------------------------------
// The repository: `kit.files` and package `x`.

/// `boom` is a rule whose implementation fails, so no key can be made for its targets; `dyn` has a dynamic step that reads a file an
/// action of the target wrote.
pub const x_defs =
    \\def _boom(ctx):
    \\    fail("boom: this rule refuses its target")
    \\boom = rule(impl = _boom, attrs = {})
    \\def _dyn(ctx):
    \\    out = ctx.actions.declare_output("out.txt")
    \\    mid = ctx.actions.write("mid.txt", "m")
    \\    def f(ctx, artifacts, outputs):
    \\        ctx.actions.write(outputs[out].as_output(), artifacts[mid].read_string())
    \\    ctx.actions.dynamic_output(dynamic = [mid], outputs = [out.as_output()], f = f)
    \\    copy = ctx.actions.copy_file("copy.txt", out)
    \\    return [DefaultInfo(default_output = copy)]
    \\dyn = rule(impl = _dyn, attrs = {})
    \\
;

pub const x_build =
    \\load("//p:defs.bzl", "lib", "app", "bad")
    \\load("//x:defs.bzl", "boom", "dyn")
    \\bad(name = "bad")
    \\bad(name = "bad2")
    \\lib(name = "ok", src = "ok.c")
    \\boom(name = "boom")
    \\dyn(name = "dyn")
    \\app(name = "over_two_bad", deps = [":bad", ":bad2"])
    \\app(name = "over_boom", deps = [":boom"])
    \\app(name = "mixed", deps = [":ok", ":bad"])
    \\
;

pub const x_files = kit.files ++ [_][2][]const u8{
    .{ "x/defs.bzl", x_defs },
    .{ "x/RULES", x_build },
    .{ "x/ok.c", "int ok;\n" },
};

// ---------------------------------------------------------------------------------------------------------------------------------
// What the tests use to stand in for the machine.

/// A sandbox whose every run ends the way it is told to: an error, or a status with a log and no output.
pub const Scripted = struct {
    status: executor.Status,
    stdout: []const u8 = "",
    stderr: []const u8 = "",
    /// Every run is an error that is not a result.
    broken: bool = false,
    /// What the sandbox says of a broken run, as the host's `Opened.why` gives it (empty: nothing).
    says: []const u8 = "",
    runs: usize = 0,

    pub fn sandbox(x: *Scripted) executor.Sandbox {
        return .{ .ctx = x, .vtable = &vtable };
    }

    const vtable = executor.Sandbox.VTable{ .run = run };

    fn run(ctx: *anyopaque, a: Allocator, req: executor.Request) anyerror!executor.Finished {
        const x: *Scripted = @ptrCast(@alignCast(ctx));
        x.runs += 1;
        if (x.broken) return error.SandboxBroke;
        const outs = try a.alloc(executor.Produced, req.outputs.len);
        @memset(outs, .missing);
        return .{ .status = x.status, .stdout = x.stdout, .stderr = x.stderr, .outputs = outs };
    }
};

/// A store that answers no read of a blob: what it was given is not there when a job reads it back.
pub const Hiding = struct {
    inner: graph.ObjectStore,

    pub fn store(h: *Hiding) graph.ObjectStore {
        return .{ .ctx = h, .vtable = &vtable };
    }

    const vtable = graph.ObjectStore.VTable{ .get = get, .get_range = getRange, .put_create_only = put, .put_replace = putReplace };

    fn of(ctx: *anyopaque) *Hiding {
        return @ptrCast(@alignCast(ctx));
    }

    fn get(ctx: *anyopaque, gpa: Allocator, key: []const u8) anyerror![]u8 {
        if (std.mem.startsWith(u8, key, ac.blob_prefix)) return error.NotFound;
        return of(ctx).inner.get(gpa, key);
    }

    fn getRange(ctx: *anyopaque, key: []const u8, offset: u64, buf: []u8) anyerror!void {
        return of(ctx).inner.get_range(key, offset, buf);
    }

    fn put(ctx: *anyopaque, key: []const u8, bytes: []const u8) anyerror!void {
        return of(ctx).inner.put_create_only(key, bytes);
    }

    fn putReplace(ctx: *anyopaque, key: []const u8, bytes: []const u8, tag: graph.object_store.Tag) anyerror!void {
        return of(ctx).inner.put_replace(key, bytes, tag);
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// The plan.

/// The entry of the plan of `req` whose target is `target`.
pub fn entryOf(req: *const request.Req, target: []const u8) !u32 {
    for (req.plan.entries, 0..) |e, i| {
        if (std.mem.eql(u8, e.target, target)) {
            const found: u32 = @intCast(i);
            return found;
        }
    }
    std.debug.print("the plan holds no target {s}\n", .{target});
    return error.TestUnexpectedResult;
}
