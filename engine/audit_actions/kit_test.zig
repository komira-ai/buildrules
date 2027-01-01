//! The tests' kit: every allocation refused in turn (`sweepRuns` and `sweep`, as engine/aquery's kit has them), a checkout in memory whose
//! targets the engine analyses (`Fixture`), and Buck2's listing of it (`listing_text`) as the script of bxl.zig prints one: its rule `cc`
//! runs a compiler with its flags, writes an object and reads its sources and, hidden, the headers of its dependencies; `hdr` writes a
//! header; `failing` fails.
const std = @import("std");
const Allocator = std.mem.Allocator;
const t = std.testing;

const tree = @import("tree");

/// RULES.toml of the checkout: the one cell `root`, and the platform `linux` every package gets.
pub const rules_src =
    \\globals = "prelude/prelude.bzl"
    \\
    \\[cells]
    \\root = "."
    \\
    \\[platforms]
    \\linux = "root//cfg:linux"
    \\
    \\[[platform_detectors]]
    \\path = "."
    \\platform = "linux"
    \\
;

const prelude_bzl =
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
;

pub const defs_bzl =
    \\def _cc(ctx):
    \\    o = ctx.actions.declare_output(ctx.label.name + ".o")
    \\    hidden = []
    \\    for d in ctx.attrs.deps:
    \\        hidden += d[DefaultInfo].default_outputs
    \\    ctx.actions.run(cmd_args("cc", ctx.attrs.flags, "-o", o.as_output(), ctx.attrs.srcs, hidden = hidden), category = "cc", identifier = ctx.label.name + ".o")
    \\    return [DefaultInfo(default_outputs = [o])]
    \\
    \\cc = rule(impl = _cc, attrs = {
    \\    "deps": attrs.list(attrs.dep(), default = []),
    \\    "flags": attrs.list(attrs.string(), default = []),
    \\    "srcs": attrs.list(attrs.source(), default = []),
    \\})
    \\
    \\def _hdr(ctx):
    \\    return [DefaultInfo(default_outputs = [ctx.actions.write("h.h", "#define H 1\n")])]
    \\
    \\hdr = rule(impl = _hdr, attrs = {})
    \\
    \\def _fail(ctx):
    \\    fail("boom")
    \\
    \\failing = rule(impl = _fail, attrs = {})
    \\
;

/// The package of the targets: `t` compiles `t.c` with `-c -O2` and reads `h`'s header, hidden; `h` writes it; `f` fails.
pub const pkg_buck =
    \\load("//:defs.bzl", "cc", "failing", "hdr")
    \\hdr(name = "h")
    \\cc(name = "t", srcs = ["t.c"], flags = ["-c", "-O2"], deps = [":h"])
    \\failing(name = "f")
    \\
;

pub const files = [_][2][]const u8{
    .{ "prelude/prelude.bzl", prelude_bzl },
    .{ "defs.bzl", defs_bzl },
    .{ "cfg/BUCK", "constraint_setting(name = \"os\")\nconstraint_value(name = \"linux_os\", constraint_setting = \":os\")\nplatform(name = \"linux\", constraint_values = [\":linux_os\"])\n" },
    .{ "pkg/BUCK", pkg_buck },
    .{ "pkg/t.c", "int t;\n" },
};

/// The checkout: RULES.toml and `files`, with `pkg/BUCK` replaced by `pkg` when it is given.
pub fn checkout(a: Allocator, pkg: ?[]const u8) !tree.Tree {
    const repo = try a.create(tree.MemTree);
    repo.* = try tree.MemTree.init(a);
    try repo.addFile("RULES.toml", rules_src);
    for (files) |f| try repo.addFile(f[0], if (pkg != null and std.mem.eql(u8, f[0], "pkg/BUCK")) pkg.? else f[1]);
    return repo.tree();
}

/// Buck2's listing of `root//pkg:t` and `root//pkg:h`, as the script prints it for the checkout, its configuration hash `0123456789abcdef`:
/// the paths of Buck2's layout, which the engine's spell otherwise.
pub const listing_text =
    \\target "root//pkg:t (root//cfg:linux#0123456789abcdef)"
    \\action 0
    \\attr "buck.executor_configuration" "local"
    \\attr "category" "cc"
    \\attr "cmd" "[cc, -c, -O2, -o, buck-out/v2/art/root/0123456789abcdef/pkg/__t__/t.o, pkg/t.c]"
    \\attr "identifier" "t.o"
    \\attr "kind" "run"
    \\owner "root//pkg:t (root//cfg:linux#0123456789abcdef)"
    \\output "t.o"
    \\input "root//pkg:h (root//cfg:linux#0123456789abcdef)" "h.h"
    \\end
    \\target "root//pkg:h (root//cfg:linux#0123456789abcdef)"
    \\action 0
    \\attr "category" "write"
    \\attr "contents" "#define H 1\n"
    \\attr "identifier" "h.h"
    \\attr "kind" "write"
    \\owner "root//pkg:h (root//cfg:linux#0123456789abcdef)"
    \\output "h.h"
    \\end
    \\
;

/// `text` with its first `old` replaced by `new`, which it must hold.
pub fn replaced(a: Allocator, text: []const u8, old: []const u8, new: []const u8) ![]const u8 {
    const at = std.mem.indexOf(u8, text, old) orelse return error.TestUnexpectedResult;
    return std.mem.concat(a, u8, &.{ text[0..at], new, text[at + old.len ..] });
}

/// A writer whose every write fails.
pub fn failingWriter(buffer: []u8) std.Io.Writer {
    return .{ .buffer = buffer, .vtable = &.{ .drain = failDrain } };
}

fn failDrain(_: *std.Io.Writer, _: []const []const u8, _: usize) std.Io.Writer.Error!usize {
    return error.WriteFailed;
}

/// Runs `f(a)` as `sweepRuns` does: it passes with nothing refused, and fails with `error.OutOfMemory` when an allocation is refused.
pub fn sweep(comptime f: fn (Allocator) anyerror!void) !void {
    const Run = struct {
        fn run(_: void, a: Allocator, refused: bool) !void {
            try f(a);
            // A run that refused an allocation and passed swallowed the refusal.
            if (refused) return error.TestUnexpectedResult;
        }
    };
    try sweepRuns({}, Run.run);
}

/// Runs `f(ctx, a)` with `a` an allocator over an arena of the testing allocator: once refusing nothing, then once for each allocation
/// that run made from a call stack no earlier allocation had, refusing that allocation and every one after it (`Refuser`). A run that
/// hits a refused allocation must fail with `error.OutOfMemory` (or `error.WriteFailed`) or pass. `f` is told whether an allocation was
/// refused in its run.
pub fn sweepRuns(ctx: anytype, comptime f: fn (@TypeOf(ctx), Allocator, bool) anyerror!void) !void {
    var plan = std.heap.ArenaAllocator.init(t.allocator);
    defer plan.deinit();
    var stacks: std.ArrayList(u64) = .empty;
    {
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .stacks = &stacks, .stacks_a = plan.allocator() };
        try f(ctx, r.allocator(), false);
        if (r.failed) return error.OutOfMemory;
    }
    var seen: std.AutoHashMapUnmanaged(u64, void) = .empty;
    for (stacks.items, 0..) |stack, i| {
        if ((try seen.getOrPut(plan.allocator(), stack)).found_existing) continue;
        betweenRuns();
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var r: Refuser = .{ .under = arena.allocator(), .refuse_from = i };
        f(ctx, r.allocator(), true) catch |e| {
            if (!r.refused) return e;
            if (e != error.OutOfMemory and e != error.WriteFailed) return e;
            continue;
        };
        try t.expect(r.refused);
    }
}

/// An allocator over `under` that counts its allocations and refuses each from the `refuse_from`th on, and every resize and remap. With
/// `stacks`, it appends there (in `stacks_a`) a hash of the call stack of each allocation it makes.
const Refuser = struct {
    under: Allocator,
    refuse_from: ?usize = null,
    stacks: ?*std.ArrayList(u64) = null,
    stacks_a: Allocator = undefined,
    count: usize = 0,
    refused: bool = false,
    failed: bool = false,

    fn allocator(r: *Refuser) Allocator {
        return .{ .ptr = r, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(ptr: *anyopaque, len: usize, alignment: std.mem.Alignment, ret: usize) ?[*]u8 {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        if (r.refuse_from) |from| if (r.count >= from) {
            r.refused = true;
            return null;
        };
        if (r.stacks) |s| s.append(r.stacks_a, stackHash()) catch {
            r.failed = true;
        };
        r.count += 1;
        return r.under.rawAlloc(len, alignment, ret);
    }

    fn resize(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) bool {
        return false;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ptr: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ret: usize) void {
        const r: *Refuser = @ptrCast(@alignCast(ptr));
        r.under.rawFree(memory, alignment, ret);
    }
};

/// A hash of the return addresses of the calls on the stack, by its frame pointers (the tests are built in Debug, which keeps them).
fn stackHash() u64 {
    var h = std.hash.Wyhash.init(0);
    var it = std.debug.StackIterator.init(null, null);
    defer it.deinit();
    while (it.next()) |address| h.update(std.mem.asBytes(&address));
    return h.final();
}

/// The coverage runner's step between the runs of a sweep (rules/coverage/tools/zig_cov_runner.zig, `saturateCounters`); nothing under
/// zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
