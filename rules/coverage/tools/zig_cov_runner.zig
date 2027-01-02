//! zig_cov_runner: the test runner of a coverage build (`zig test --test-runner`, zig 0.15, with -fllvm -ffuzz), and the source of the
//! branch numbers.
//!
//! It runs the tests as zig's own runner does when the binary is started by hand (every test, a fresh `std.testing.allocator` for each, a
//! leak or a logged error or a failure is a failed run, exit status 1), then, with `--cov-out=<file>`, writes what the build's
//! instrumentation recorded. `-ffuzz` makes LLVM count, in one byte per basic block, how often the block ran (the "inline 8-bit
//! counters" of sanitizer coverage) and list the address of each block; this runner resolves each address to a source position with
//! the debug information of its own executable and writes one row per block:
//!
//!   <file as the debug information names it> TAB <line> TAB <column> TAB <hits, 0..255> TAB <function>
//!
//! The first line is `# sancov v1 <blocks>`. A block whose address has no source position is written with the file `?`. The numbers
//! are blocks of the control-flow graph (the entry of every function, both arms of every branch, the join points), the nearest
//! thing to branch coverage the compiler gives; zig_cover.zig turns the rows into the package's report.
//!
//! `--shard=<k>/<n>` runs the k-th of n shares of the cases alone: the cases at k, k + n, k + 2n ... of the build's list, so each case is in
//! exactly one share. A share that holds no case fails the run. `zig_test` runs a file of its `shards` so (rules/zig/zig.bzl), in a build
//! without the instrumentation, where the runner is zig's own and this flag.
//!
//! `--sweep-share=<k>/<n>` runs every case, but a case that repeats one program over a sweep (a run with its first allocation refused, then its
//! second, and on: starlark/eval/testkit.zig) runs only the k-th of n shares of the sweep's runs: the runs at k - 1, k - 1 + n, k - 1 + 2n ... It asks
//! through `@import("root")` behind `@hasDecl` (`sweepShare`; zig's own runner has none, and then the case runs every run). Each run of the sweep is in
//! exactly one share, and each share also makes the run that ends its sweep, so the n shares together run what one run of the program runs: the coverage
//! rule spreads a program whose sweeps are long over n actions so (zig_cover.bzl, `sweep_shares`) and merges their counters (zig_cover.zig `merge`).
//!
//! `--skip=<name>` (any number) does not run the case of that exact name: it is a case the coverage rule lists as one that cannot run under kcov
//! (zig_cover.bzl, `not_under_kcov`, which says why). The runner prints `NOT UNDER KCOV` for it where a case's verdict goes, counts it apart from the
//! cases that passed or were skipped, and fails the run (exit 2) when a `--skip` names no case of the program, so an entry cannot outlive its case
//! under another name. The case still runs in the ordinary test action of its target, which no tracer runs.
//!
//! The position of a block is that of the instruction after its counter's increment (`afterCounter`), not that of the block's address. The compiler
//! puts the increment at the start of the block, before the block's first statement, and the increment (with any register it reloads first) carries
//! the source position of the code compiled just before it: for the error arm of `try f()` on one line, the `return g()` of the next line, which
//! the tests may well run. The first instruction after the increment is the block's own.
//!
//! The runner is a root module of its own, so its own functions carry `@disableInstrumentation()`: they must not count.
//!
//! It also defines the callbacks instrumented code calls for a comparison, a switch and an indirect call, as functions that do nothing. Zig's
//! own definitions belong to its fuzzer (lib/fuzzer.zig): they record every compared value in a table that is not safe to touch from two
//! threads, and a test that starts a thread crashed in it. Nothing here fuzzes, so the table is not needed, and with these definitions the
//! fuzzer is not linked at all.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;

pub const std_options: std.Options = .{ .logFn = log };

var log_err_count: usize = 0;

export threadlocal var __sancov_lowest_stack: usize = 0;

export fn __sanitizer_cov_trace_const_cmp1(a: u8, b: u8) void {
    @disableInstrumentation();
    _ = .{ a, b };
}
export fn __sanitizer_cov_trace_cmp1(a: u8, b: u8) void {
    @disableInstrumentation();
    _ = .{ a, b };
}
export fn __sanitizer_cov_trace_const_cmp2(a: u16, b: u16) void {
    @disableInstrumentation();
    _ = .{ a, b };
}
export fn __sanitizer_cov_trace_cmp2(a: u16, b: u16) void {
    @disableInstrumentation();
    _ = .{ a, b };
}
export fn __sanitizer_cov_trace_const_cmp4(a: u32, b: u32) void {
    @disableInstrumentation();
    _ = .{ a, b };
}
export fn __sanitizer_cov_trace_cmp4(a: u32, b: u32) void {
    @disableInstrumentation();
    _ = .{ a, b };
}
export fn __sanitizer_cov_trace_const_cmp8(a: u64, b: u64) void {
    @disableInstrumentation();
    _ = .{ a, b };
}
export fn __sanitizer_cov_trace_cmp8(a: u64, b: u64) void {
    @disableInstrumentation();
    _ = .{ a, b };
}
export fn __sanitizer_cov_trace_switch(value: u64, cases: [*]u64) void {
    @disableInstrumentation();
    _ = .{ value, cases };
}
export fn __sanitizer_cov_trace_pc_indir(callee: usize) void {
    @disableInstrumentation();
    _ = callee;
}
export fn __sanitizer_cov_8bit_counters_init(start: usize, end: usize) void {
    @disableInstrumentation();
    _ = .{ start, end };
}
export fn __sanitizer_cov_pcs_init(start: usize, end: usize) void {
    @disableInstrumentation();
    _ = .{ start, end };
}

/// The k-th of n shares of the cases (`--shard=<k>/<n>`, k from 1), or of the runs of a sweep (`--sweep-share=<k>/<n>`).
pub const Shard = struct {
    k: usize,
    n: usize,

    /// Whether the case (or the run of a sweep) at `index` of the build's list is in this share.
    pub fn holds(s: Shard, index: usize) bool {
        @disableInstrumentation();
        return index % s.n == s.k - 1;
    }
};

/// The index in `skips` of the one that is exactly `name`, or null: the case of that name is not run under kcov (`--skip`).
pub fn skipIndex(skips: []const []const u8, name: []const u8) ?usize {
    @disableInstrumentation();
    for (skips, 0..) |s, i| {
        if (std.mem.eql(u8, s, name)) return i;
    }
    return null;
}

/// The most `--skip` options a run takes.
pub const max_skips = 256;

/// The share of a sweep's runs this run makes (`--sweep-share`, every run when not given).
var sweep_share: Shard = .{ .k = 1, .n = 1 };

/// What a test kit that sweeps asks, through `@import("root")` behind `@hasDecl`: the share of its sweep's runs to make, the runs at `k - 1`,
/// `k - 1 + n`, ... (`Shard.holds`). `.{ .k = 1, .n = 1 }`, every run, unless `--sweep-share` was given.
pub fn sweepShare() Shard {
    @disableInstrumentation();
    return sweep_share;
}

/// `<k>/<n>`, two decimal numbers with 1 <= k <= n; null for any other text.
pub fn parseShard(text: []const u8) ?Shard {
    @disableInstrumentation();
    const slash = std.mem.indexOfScalar(u8, text, '/') orelse return null;
    const k = std.fmt.parseUnsigned(usize, text[0..slash], 10) catch return null;
    const n = std.fmt.parseUnsigned(usize, text[slash + 1 ..], 10) catch return null;
    if (k == 0 or k > n) return null;
    return .{ .k = k, .n = n };
}

pub fn main() void {
    @disableInstrumentation();
    var out_path: ?[]const u8 = null;
    var shard: Shard = .{ .k = 1, .n = 1 };
    var skip_buf: [max_skips][]const u8 = undefined;
    var skip_used = [_]bool{false} ** max_skips;
    var n_skips: usize = 0;
    var args = std.process.args();
    _ = args.skip();
    while (args.next()) |a| {
        if (std.mem.startsWith(u8, a, "--cov-out=")) {
            out_path = a["--cov-out=".len..];
        } else if (std.mem.startsWith(u8, a, "--skip=")) {
            if (n_skips == max_skips or a.len == "--skip=".len) {
                std.debug.print("zig_cov_runner: {s}: an empty name, or more than {d} --skip\n", .{ a, max_skips });
                std.process.exit(2);
            }
            skip_buf[n_skips] = a["--skip=".len..];
            n_skips += 1;
        } else if (std.mem.startsWith(u8, a, "--sweep-share=")) {
            sweep_share = parseShard(a["--sweep-share=".len..]) orelse {
                std.debug.print("zig_cov_runner: {s} is not --sweep-share=<k>/<n> with 1 <= k <= n\n", .{a});
                std.process.exit(2);
            };
        } else if (std.mem.startsWith(u8, a, "--shard=")) {
            shard = parseShard(a["--shard=".len..]) orelse {
                std.debug.print("zig_cov_runner: {s} is not --shard=<k>/<n> with 1 <= k <= n\n", .{a});
                std.process.exit(2);
            };
        } else {
            std.debug.print("zig_cov_runner: unknown argument {s}\n", .{a});
            std.process.exit(2);
        }
    }

    // A share with no case would pass having run nothing.
    if (shard.k > builtin.test_functions.len and shard.n > 1) {
        std.debug.print("zig_cov_runner: shard {d}/{d} holds no case: the file has {d}\n", .{ shard.k, shard.n, builtin.test_functions.len });
        std.process.exit(2);
    }

    var passed: usize = 0;
    var skipped: usize = 0;
    var failed: usize = 0;
    var leaks: usize = 0;
    var not_run: usize = 0;
    const skips = skip_buf[0..n_skips];
    // Before any case runs. A case of another share is still a case of the program.
    for (builtin.test_functions) |test_fn| {
        if (skipIndex(skips, test_fn.name)) |k| skip_used[k] = true;
    }
    var stale = false;
    for (skips, 0..) |name, k| {
        if (skip_used[k]) continue;
        std.debug.print("zig_cov_runner: --skip={s} names no case of this program: correct or remove the entry of not_under_kcov\n", .{name});
        stale = true;
    }
    if (stale) std.process.exit(2);
    for (builtin.test_functions, 0..) |test_fn, i| {
        if (!shard.holds(i)) continue;
        if (skipIndex(skips, test_fn.name) != null) {
            not_run += 1;
            std.debug.print("{d}/{d} {s}...NOT UNDER KCOV\n", .{ i + 1, builtin.test_functions.len, test_fn.name });
            continue;
        }
        testing.allocator_instance = .{};
        testing.log_level = .warn;
        std.debug.print("{d}/{d} {s}...", .{ i + 1, builtin.test_functions.len, test_fn.name });
        if (test_fn.func()) |_| {
            passed += 1;
            std.debug.print("OK\n", .{});
        } else |err| switch (err) {
            error.SkipZigTest => {
                skipped += 1;
                std.debug.print("SKIP\n", .{});
            },
            else => {
                failed += 1;
                std.debug.print("FAIL ({s})\n", .{@errorName(err)});
                if (@errorReturnTrace()) |trace| std.debug.dumpStackTrace(trace.*);
            },
        }
        if (testing.allocator_instance.deinit() == .leak) leaks += 1;
        saturateCounters();
    }
    if (failed == 0 and skipped == 0) {
        std.debug.print("All {d} tests passed.\n", .{passed});
    } else {
        std.debug.print("{d} passed; {d} skipped; {d} failed.\n", .{ passed, skipped, failed });
    }
    if (not_run != 0) std.debug.print("{d} not run under kcov (the coverage rule's not_under_kcov says why).\n", .{not_run});
    if (log_err_count != 0) std.debug.print("{d} errors were logged.\n", .{log_err_count});
    if (leaks != 0) std.debug.print("{d} tests leaked memory.\n", .{leaks});
    // The report is written even when a test failed: the caller decides what a failed run is worth (it refuses it).
    if (out_path) |p| writeBlocks(p) catch |e| {
        std.debug.print("zig_cov_runner: cannot write {s}: {s}\n", .{ p, @errorName(e) });
        std.process.exit(1);
    };
    if (failed != 0 or leaks != 0 or log_err_count != 0) std.process.exit(1);
}

fn writeBlocks(path: []const u8) !void {
    @disableInstrumentation();
    // Without the instrumentation there are no counters, and zig's own linker takes no reference to a section that is not there, weak or not.
    if (!builtin.fuzz) return error.NotBuiltWithFuzz;
    const cs = @extern([*]u8, .{ .name = "__start___sancov_cntrs", .linkage = .weak }) orelse return error.NotBuiltWithFuzz;
    const ce = @extern([*]u8, .{ .name = "__stop___sancov_cntrs", .linkage = .weak }) orelse return error.NotBuiltWithFuzz;
    const ps = @extern([*]usize, .{ .name = "__start___sancov_pcs1", .linkage = .weak }) orelse return error.NotBuiltWithFuzz;
    const pe = @extern([*]usize, .{ .name = "__stop___sancov_pcs1", .linkage = .weak }) orelse return error.NotBuiltWithFuzz;
    const counters = cs[0 .. ce - cs];
    const pcs = ps[0 .. pe - ps];
    if (counters.len != pcs.len) return error.CountersAndAddressesDiffer;

    var debug_allocator: std.heap.DebugAllocator(.{}) = .init;
    const gpa = debug_allocator.allocator();
    var rows = std.ArrayList(u8).empty;
    try rows.print(gpa, "# sancov v1 {d}\n", .{counters.len});
    const info = try std.debug.getSelfDebugInfo();
    var segments: Segments = .{};
    try std.posix.dl_iterate_phdr(&segments, Segments.Error, Segments.add);
    for (counters, pcs) |*hits, pc| {
        const code: [*]const u8 = @ptrFromInt(pc);
        const at = afterCounter(code[0..windowAt(segments.list[0..segments.len], pc)], pc, @intFromPtr(hits)) orelse pc;
        const located = locate(gpa, info, at);
        if (located) |l| {
            try rows.print(gpa, "{s}\t{d}\t{d}\t{d}\t{s}\n", .{ l.file, l.line, l.column, hits.*, l.function });
        } else {
            try rows.print(gpa, "?\t0\t0\t{d}\t?\n", .{hits.*});
        }
    }
    try std.fs.cwd().writeFile(.{ .sub_path = path, .data = rows.items });
}

/// How many bytes from a block's address the increment of its counter is looked for in. The increment follows the reload of the registers the block
/// starts with, and in a function's entry block the prologue and the stack check; 160 bytes hold them in the code zig 0.15 writes for a Debug build.
pub const counter_window = 160;

/// An executable segment of the program, as loaded: the code a block's address points into.
pub const Segment = struct { start: usize, end: usize };

/// The executable segments of the loaded program and its libraries (`dl_iterate_phdr`); more than `list` holds are left out, and a block in one of
/// those keeps its address.
const Segments = struct {
    list: [16]Segment = undefined,
    len: usize = 0,

    /// `add` never fails. The set is not empty because, with libc linked, `std.posix.dl_iterate_phdr` casts the C callback's result back to it,
    /// and zig refuses a cast to `error{}`.
    const Error = error{Unreachable};

    fn add(info: *std.posix.dl_phdr_info, size: usize, self: *Segments) Error!void {
        @disableInstrumentation();
        _ = size;
        for (info.phdr[0..info.phnum]) |ph| {
            if (ph.p_type != std.elf.PT_LOAD or ph.p_flags & std.elf.PF_X == 0 or self.len == self.list.len) continue;
            self.list[self.len] = .{ .start = info.addr + ph.p_vaddr, .end = info.addr + ph.p_vaddr + ph.p_memsz };
            self.len += 1;
        }
    }
};

/// How many bytes of code can be read from `pc`: up to the end of the executable segment that holds it, and no more than `counter_window`; none
/// when no segment holds it (an address of 0, or one outside the code), so nothing outside the loaded code is read.
pub fn windowAt(segments: []const Segment, pc: usize) usize {
    @disableInstrumentation();
    for (segments) |sg| {
        if (pc >= sg.start and pc < sg.end) return @min(counter_window, sg.end - pc);
    }
    return 0;
}

/// The address just after the instruction of `code` (the machine code at `pc`, x86_64) that writes the counter at address `counter` back: the second
/// instruction that names it, as a Debug build loads the byte, adds one and stores it; or the only one, for an increment of the byte in place. An
/// instruction names the counter by a 32-bit displacement that is its last field (a load, a store or an increment has no field after it): the
/// counter's absolute address, or its address relative to the instruction's end (the only form that matches when the counters lie above 4 GiB).
/// An instruction with a field after the displacement (`add byte [counter], 1`) is not read right; zig 0.15 writes none. Null when nothing in `code`
/// names the counter: the caller keeps the block's address.
pub fn afterCounter(code: []const u8, pc: usize, counter: usize) ?usize {
    @disableInstrumentation();
    var found: ?usize = null;
    var j: usize = 0;
    while (j + 4 <= code.len) : (j += 1) {
        const v = std.mem.readInt(u32, code[j..][0..4], .little);
        const end = pc +% j +% 4;
        const relative = end +% @as(usize, @bitCast(@as(isize, @as(i32, @bitCast(v)))));
        if (@as(usize, v) == counter or relative == counter) {
            if (found != null) return end;
            found = end;
            j += 3;
        }
    }
    return found;
}

const Located = struct { file: []const u8, line: u64, column: u64, function: []const u8 };

fn locate(gpa: std.mem.Allocator, info: *std.debug.SelfInfo, pc: usize) ?Located {
    @disableInstrumentation();
    const module = info.getModuleForAddress(pc) catch return null;
    const symbol = module.getSymbolAtAddress(gpa, pc) catch return null;
    const where = symbol.source_location orelse return null;
    return .{ .file = where.file_name, .line = where.line, .column = where.column, .function = symbol.name };
}

pub fn log(
    comptime message_level: std.log.Level,
    comptime scope: @Type(.enum_literal),
    comptime format: []const u8,
    args: anytype,
) void {
    @disableInstrumentation();
    if (@intFromEnum(message_level) <= @intFromEnum(std.log.Level.err)) log_err_count +|= 1;
    if (@intFromEnum(message_level) <= @intFromEnum(testing.log_level)) {
        std.debug.print("[" ++ @tagName(scope) ++ "] (" ++ @tagName(message_level) ++ "): " ++ format ++ "\n", args);
    }
}

/// A block's counter is one byte that wraps: a block that ran 256 times reads as one that did not run. Between the tests every counter that is not zero is set
/// to one, so a block that ran in one test stays a block that ran however often the next tests run it (the count itself is not reported as a count; a hit is a
/// non-zero counter). What this cannot repair: a block that one single test runs so often that the byte comes round to zero within that test: 255 more times when an earlier test left the counter at 1 (1 + 255 wraps), 256 times from zero (and 511, 512 ... likewise).
/// Public for that case: a test that runs the same code many times over (a sweep) calls it between the runs, through `@import("root")`
/// behind `@hasDecl` (zig's own runner has no such function), so its counters are set to one as between tests (starlark/eval/testkit.zig).
pub fn saturateCounters() void {
    @disableInstrumentation();
    if (!builtin.fuzz) return;
    const cs = @extern([*]u8, .{ .name = "__start___sancov_cntrs", .linkage = .weak }) orelse return;
    const ce = @extern([*]u8, .{ .name = "__stop___sancov_cntrs", .linkage = .weak }) orelse return;
    for (cs[0 .. ce - cs]) |*b| {
        if (b.* != 0) b.* = 1;
    }
}
