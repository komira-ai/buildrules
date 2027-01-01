//! A static link (`-C target-feature=+crt-static`) for the glibc target, through the pinned rustc and the launcher (rustc_launch.zig) on the farm:
//! the compile of a binary and the `RUSTC` a build script runs both fail and name the flag, and nothing is written in place of the program. The
//! linker is `zig cc` for the glibc target, which cannot link glibc statically: without the refusal both runs succeed and give a dynamically
//! linked program (one with a program interpreter, PT_INTERP). The same runs without the static link, and a static library build, which links
//! nothing, succeed, so the refusal is for the static link and not for the compile around it.
//!
//! The musl target links statically (`rust_binary(target_libc = "musl")`, rules/rust/rust.bzl): the binaries the rule made for x86_64 and, through a
//! transition to linux aarch64, for aarch64 are read as ELF files (a static program has no program interpreter, PT_INTERP, no DYNAMIC segment and no
//! dynamic symbol table), and the link the rule chose for the C runtime, zig's own musl (`-C link-self-contained=no`), is compared with the others: rustc's
//! self-contained crt*.o and libc.a, with zig told `-nostdlib`, without it, and as rustc's default, each of which links zig's crt1.o beside rustc's.

const std = @import("std");
const Allocator = std.mem.Allocator;
const t = std.testing;

/// The zig spelling of the glibc target the toolchain links for (rules/rust/pins.bzl, ZIG_CC_TARGET).
const glibc_target = "x86_64-linux-gnu.2.34";

/// What the launcher says, in full, when it refuses (rustc prints the linker's standard error in its own error).
const refusal = "rustc_launch: a static link (-static-pie, which rustc passes for -C target-feature=+crt-static) for the glibc target " ++
    glibc_target ++ " is refused: zig cc cannot link glibc statically, and the link would succeed with a dynamically linked program. " ++
    "Build without +crt-static.";

fn getenv(a: Allocator, name: []const u8) ![]u8 {
    return std.process.getEnvVarOwned(a, name) catch |e| {
        std.debug.print("{s} is not in the environment (the zig_test's exec_tools)\n", .{name});
        return e;
    };
}

/// What a reading of an ELF file says about how it was linked.
const Elf = struct {
    /// e_machine: 62 is x86_64, 183 is aarch64.
    machine: u16,
    /// A PT_INTERP program header: the program asks for a program interpreter (the dynamic loader).
    interp: bool,
    /// A PT_DYNAMIC program header: the program has a DYNAMIC segment, what a dynamic loader reads.
    dynamic: bool,
    /// A .dynsym section: symbols for a dynamic loader to resolve, of which a static program has none. (A non-weak undefined symbol in a static link
    /// is refused by lld itself; the programs carry no .symtab to read them from.)
    dynsym: bool,
};

const pt_interp = 3;
const pt_dynamic = 2;
const sht_dynsym = 11;

/// Reads the 64-bit little-endian ELF file at `path` (the program headers and the section types).
fn readElf(a: Allocator, path: []const u8) !Elf {
    const elf = try std.fs.cwd().readFileAlloc(a, path, 1 << 28);
    if (elf.len < 64 or !std.mem.eql(u8, elf[0..4], "\x7fELF") or elf[4] != 2) return error.NotAnElf64;
    var r = Elf{ .machine = std.mem.readInt(u16, elf[0x12..0x14], .little), .interp = false, .dynamic = false, .dynsym = false };
    const phoff = std.mem.readInt(u64, elf[0x20..0x28], .little);
    const phentsize = std.mem.readInt(u16, elf[0x36..0x38], .little);
    const phnum = std.mem.readInt(u16, elf[0x38..0x3a], .little);
    var i: usize = 0;
    while (i < phnum) : (i += 1) {
        const at: usize = @intCast(phoff + i * phentsize);
        switch (std.mem.readInt(u32, elf[at..][0..4], .little)) {
            pt_interp => r.interp = true,
            pt_dynamic => r.dynamic = true,
            else => {},
        }
    }
    const shoff: usize = @intCast(std.mem.readInt(u64, elf[0x28..0x30], .little));
    const shentsize = std.mem.readInt(u16, elf[0x3a..0x3c], .little);
    const shnum = std.mem.readInt(u16, elf[0x3c..0x3e], .little);
    i = 0;
    while (i < shnum) : (i += 1) {
        const sh = elf[shoff + i * shentsize ..][0..64];
        if (std.mem.readInt(u32, sh[4..8], .little) == sht_dynsym) r.dynsym = true;
    }
    return r;
}

/// Whether the ELF file at `path` asks for a program interpreter: a PT_INTERP program header, which a statically linked program has none of.
fn hasInterp(a: Allocator, path: []const u8) !bool {
    return (try readElf(a, path)).interp;
}

const Work = struct { dir: []const u8, main_rs: []const u8, out: []const u8 };

/// A directory of the test's own holding `fn main() {}` as main.rs; `out` is where a compile writes its program.
fn work(a: Allocator, tmp: *std.testing.TmpDir) !Work {
    const dir = try tmp.dir.realpathAlloc(a, ".");
    try tmp.dir.writeFile(.{ .sub_path = "main.rs", .data = "fn main() {}\n" });
    return .{ .dir = dir, .main_rs = try std.fs.path.join(a, &.{ dir, "main.rs" }), .out = try std.fs.path.join(a, &.{ dir, "out" }) };
}

const Ran = struct { code: u8, err: []const u8 };

/// Runs `argv` in `w.dir`, with the launcher's scratch directory inside it.
fn run(a: Allocator, w: Work, argv: []const []const u8) !Ran {
    return runWith(a, w, argv, &.{});
}

/// `run` with the variables `extra` set as well.
fn runWith(a: Allocator, w: Work, argv: []const []const u8, extra: []const [2][]const u8) !Ran {
    var env = try std.process.getEnvMap(a);
    try env.put("BUCK_SCRATCH_PATH", try std.fs.path.join(a, &.{ w.dir, "scratch" }));
    for (extra) |kv| try env.put(kv[0], kv[1]);
    const r = try std.process.Child.run(.{ .allocator = a, .argv = argv, .cwd = w.dir, .env_map = &env, .max_output_bytes = 16 << 20 });
    const code: u8 = switch (r.term) {
        .Exited => |c| c,
        else => 255,
    };
    return .{ .code = code, .err = r.stderr };
}

/// The launcher as a compile action runs it: `rustc_launch <sysroot> <zig> <cc target> -- <rustc arguments>`.
fn compile(a: Allocator, w: Work, rustc_args: []const []const u8) !Ran {
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, &.{ try getenv(a, "LAUNCH"), try getenv(a, "SYSROOT"), try getenv(a, "ZIG"), glibc_target, "--" });
    try argv.appendSlice(a, rustc_args);
    return run(a, w, argv.items);
}

/// The launcher as a build script's `RUSTC` (what bs_runner.zig hands the script): a link named `rustc` beside `rustc.cfg`.
fn buildScriptRustc(a: Allocator, w: Work, rustc_args: []const []const u8) !Ran {
    const bin = try std.fs.path.join(a, &.{ w.dir, "bin" });
    try std.fs.cwd().makePath(bin);
    try std.fs.cwd().symLink(try getenv(a, "LAUNCH"), try std.fs.path.join(a, &.{ bin, "rustc" }), .{});
    const cfg = try std.fmt.allocPrint(a, "{s}\n{s}\n{s}\n", .{ try getenv(a, "SYSROOT"), try getenv(a, "ZIG"), glibc_target });
    try std.fs.cwd().writeFile(.{ .sub_path = try std.fs.path.join(a, &.{ bin, "rustc.cfg" }), .data = cfg });
    var argv = std.ArrayList([]const u8).empty;
    try argv.append(a, try std.fs.path.join(a, &.{ bin, "rustc" }));
    try argv.appendSlice(a, rustc_args);
    return run(a, w, argv.items);
}

/// A run that must be refused: it failed, its standard error holds the refusal, and it wrote no program. A run that succeeded instead is
/// reported with what it linked.
fn expectRefused(a: Allocator, w: Work, r: Ran) !void {
    if (r.code == 0) {
        const dynamic = hasInterp(a, w.out) catch |e| {
            std.debug.print("the static link succeeded and its output is not a program ({s})\n", .{@errorName(e)});
            return error.TestUnexpectedResult;
        };
        std.debug.print("the static link succeeded and linked a {s} program\n", .{if (dynamic) "DYNAMICALLY linked (PT_INTERP)" else "static"});
        return error.TestUnexpectedResult;
    }
    if (std.mem.indexOf(u8, r.err, refusal) == null) {
        std.debug.print("the run failed ({d}) without the refusal:\n{s}\n", .{ r.code, r.err });
        return error.TestUnexpectedResult;
    }
    std.fs.cwd().access(w.out, .{}) catch return;
    std.debug.print("the refused link left a file at {s}\n", .{w.out});
    return error.TestUnexpectedResult;
}

test "a binary compiled with -C target-feature=+crt-static for the glibc target is refused, naming the flag, and no program is written" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const w = try work(a, &tmp);
    try expectRefused(a, w, try compile(a, w, &.{ "--edition", "2021", "--crate-type", "bin", "-C", "target-feature=+crt-static", "-o", w.out, w.main_rs }));
}

test "the static link is refused however the flag is spelled: one argument, and among other target features" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const w = try work(a, &tmp);
    try expectRefused(a, w, try compile(a, w, &.{ "--edition", "2021", "--crate-type", "bin", "-Ctarget-feature=+sse2,+crt-static", "-o", w.out, w.main_rs }));
}

test "a build script's RUSTC linking a small static program with +crt-static, -C panic=abort and -C strip=symbols is refused naming the flag" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const w = try work(a, &tmp);
    try expectRefused(a, w, try buildScriptRustc(a, w, &.{
        "--edition", "2021", "--crate-type", "bin", "--target", "x86_64-unknown-linux-gnu", "-C", "target-feature=+crt-static",
        "-C", "panic=abort", "-C", "opt-level=s", "-C", "strip=symbols", "-o", w.out, w.main_rs,
    }));
}

test "the same compile without the static link succeeds and gives the dynamically linked program asked for" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const w = try work(a, &tmp);
    for ([_][]const u8{ "target-feature=-crt-static", "opt-level=0" }) |c| {
        const r = try compile(a, w, &.{ "--edition", "2021", "--crate-type", "bin", "-C", c, "-o", w.out, w.main_rs });
        if (r.code != 0) std.debug.print("-C {s} failed ({d}):\n{s}\n", .{ c, r.code, r.err });
        try t.expectEqual(@as(u8, 0), r.code);
        try t.expect(try hasInterp(a, w.out));
        try std.fs.cwd().deleteFile(w.out);
    }
    const r = try buildScriptRustc(a, w, &.{ "--edition", "2021", "--crate-type", "bin", "--target", "x86_64-unknown-linux-gnu", "-o", w.out, w.main_rs });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(try hasInterp(a, w.out));
}

test "a library compiled with +crt-static links nothing and is not refused" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const w = try work(a, &tmp);
    try tmp.dir.writeFile(.{ .sub_path = "lib.rs", .data = "pub fn f() -> u8 { 1 }\n" });
    const r = try compile(a, w, &.{ "--edition", "2021", "--crate-type", "rlib", "-C", "target-feature=+crt-static", "-o", w.out, try std.fs.path.join(a, &.{ w.dir, "lib.rs" }) });
    if (r.code != 0) std.debug.print("the library compile failed ({d}):\n{s}\n", .{ r.code, r.err });
    try t.expectEqual(@as(u8, 0), r.code);
}

// ---- the musl target --------------------------------------------------------------------------------------------------------------

const machine_x86_64 = 62;
const machine_aarch64 = 183;

/// A static program for `machine`: no program interpreter, no DYNAMIC segment, no dynamic symbol table (each part is reported when it is not so).
fn expectStatic(a: Allocator, path: []const u8, machine: u16) !void {
    const e = try readElf(a, path);
    if (e.machine != machine) std.debug.print("{s}: e_machine {d}, not {d}\n", .{ path, e.machine, machine });
    if (e.interp) std.debug.print("{s}: asks for a program interpreter (PT_INTERP)\n", .{path});
    if (e.dynamic) std.debug.print("{s}: has a DYNAMIC segment\n", .{path});
    if (e.dynsym) std.debug.print("{s}: has a dynamic symbol table (.dynsym)\n", .{path});
    try t.expectEqual(machine, e.machine);
    try t.expect(!e.interp);
    try t.expect(!e.dynamic);
    try t.expect(!e.dynsym);
}

test "a rust_binary with target_libc = \"musl\" and a library it depends on is a static x86_64 program: no PT_INTERP, no DYNAMIC segment, no .dynsym" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectStatic(a, try getenv(a, "MUSL_X86_64"), machine_x86_64);
}

test "the same rust_binary built for a linux aarch64 target platform is a static aarch64 program" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try expectStatic(a, try getenv(a, "MUSL_AARCH64"), machine_aarch64);
}

/// The launcher as a musl compile of the rule runs it (rules/rust/rust.bzl): the musl sysroot, the zig target `x86_64-linux-musl`, rustc told the musl
/// triple and `-Z unstable-options` (with RUSTC_BOOTSTRAP, let through the launcher by BR_PASSTHROUGH) for the launcher's `-C linker-features=-lld`.
fn compileMusl(a: Allocator, w: Work, rustc_args: []const []const u8) !Ran {
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, &.{ try getenv(a, "LAUNCH"), try getenv(a, "MUSL_SYSROOT"), try getenv(a, "ZIG"), "x86_64-linux-musl", "--" });
    try argv.appendSlice(a, &.{ "--edition", "2021", "--crate-type", "bin", "--target", "x86_64-unknown-linux-musl", "-Z", "unstable-options", "-o", w.out, w.main_rs });
    try argv.appendSlice(a, rustc_args);
    return runWith(a, w, argv.items, &.{ .{ "BR_PASSTHROUGH", "RUSTC_BOOTSTRAP" }, .{ "RUSTC_BOOTSTRAP", "1" } });
}

test "the C runtime of a musl link: zig's musl gives one static program; rustc's self-contained crt*.o beside zig's is two C runtimes and does not link" {
    var arena = std.heap.ArenaAllocator.init(std.heap.page_allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = t.tmpDir(.{});
    defer tmp.cleanup();
    const w = try work(a, &tmp);

    // The rule's link (rules/rust/rust.bzl, `_MUSL_LINK`): zig's own musl crt1.o and libc.a, none of rustc's.
    const chosen = try compileMusl(a, w, &.{ "-C", "link-self-contained=no" });
    if (chosen.code != 0) std.debug.print("-C link-self-contained=no failed ({d}):\n{s}\n", .{ chosen.code, chosen.err });
    try t.expectEqual(@as(u8, 0), chosen.code);
    try expectStatic(a, w.out, machine_x86_64);

    // rustc's self-contained crt*.o and libc.a: zig cc adds its own crt1.o for a static musl link, with `-nostdlib` too, so each way, rustc's default
    // among them (it takes the self-contained objects for a musl triple), links two C runtimes, and lld refuses the second _start.
    const others = [_][]const []const u8{
        &.{ "-C", "link-self-contained=yes", "-C", "link-arg=-nostdlib" },
        &.{ "-C", "link-self-contained=yes" },
        &.{},
    };
    for (others) |args| {
        std.fs.cwd().deleteFile(w.out) catch {};
        const r = try compileMusl(a, w, args);
        if (r.code == 0 or std.mem.indexOf(u8, r.err, "duplicate symbol: _start") == null) {
            std.debug.print("{d} arguments: exit {d}, without two C runtimes in the link:\n{s}\n", .{ args.len, r.code, r.err });
            return error.TestUnexpectedResult;
        }
    }
}
