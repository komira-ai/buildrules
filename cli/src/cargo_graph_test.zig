//! `buildrules cargo graph` (cargo_graph.zig): one member's unit graph for one verb, made in a copy of the workspace's shape against the
//! packages of Cargo.lock in a directory of files, with no network. cargo is a fake behind the exec seam that prints a graph naming the
//! directory it ran in, as real cargo does; what it was run with, and what it found in that directory, is recorded and held here.

const std = @import("std");
const cargo_graph = @import("cargo_graph.zig");
const ctxm = @import("ctx.zig");
const git_archive = @import("git_archive.zig");
const kit = @import("testkit.zig");
const t = std.testing;

const fx = struct {
    const root_cargo = @embedFile("fixture/root.Cargo.toml");
    const hello_cargo = @embedFile("fixture/hello.Cargo.toml");
    const toolchain = @embedFile("fixture/rust-toolchain.toml");
};

const crates_io = "registry+https://github.com/rust-lang/crates.io-index";
const rev = "0123456789abcdef0123456789abcdef01234567";
const git_src = "git+https://github.com/o/r?rev=" ++ rev ++ "#" ++ rev;
const vendored_itoa = "buck-out/buildrules/vendor/registry/src/crates-io/itoa-1.0.15";

/// What cargo prints, with `@ROOT@` for the directory it runs in: a member's unit and a crates.io unit unpacked from the sources.
const graph_text = "{\"version\":1,\"units\":[" ++
    "{\"pkg_id\":\"path+file://@ROOT@/crates/greeter#hello@0.1.0\",\"target\":{\"src_path\":\"@ROOT@/crates/greeter/src/main.rs\"}}," ++
    "{\"pkg_id\":\"registry+https://github.com/rust-lang/crates.io-index#itoa@1.0.15\",\"target\":{\"src_path\":\"@ROOT@/" ++ vendored_itoa ++ "/src/lib.rs\"}}" ++
    "],\"roots\":[0]}\n";

fn itoaCrate(a: std.mem.Allocator) ![]u8 {
    return kit.tarGz(a, &.{
        .{ .path = "itoa-1.0.15/" },
        .{ .path = "itoa-1.0.15/Cargo.toml", .data = "[package]\nname = \"itoa\"\nversion = \"1.0.15\"\n" },
        .{ .path = "itoa-1.0.15/src/lib.rs", .data = "pub fn itoa() {}\n" },
    }, 0);
}

fn rArchive(a: std.mem.Allocator) ![]u8 {
    return kit.tarGz(a, &.{
        .{ .path = "r-" ++ rev ++ "/" },
        .{ .path = "r-" ++ rev ++ "/Cargo.toml", .data = "[package]\nname = \"r\"\nversion = \"0.1.0\"\n" },
        .{ .path = "r-" ++ rev ++ "/src/lib.rs", .data = "pub fn r() {}\n" },
    }, 0);
}

fn lockOf(a: std.mem.Allocator, itoa_sum: []const u8, with_git: bool) ![]const u8 {
    var o = std.ArrayList(u8).empty;
    try o.appendSlice(a, "version = 4\n\n[[package]]\nname = \"hello\"\nversion = \"0.1.0\"\ndependencies = [\n \"itoa\",\n]\n\n");
    try o.print(a, "[[package]]\nname = \"itoa\"\nversion = \"1.0.15\"\nsource = \"" ++ crates_io ++ "\"\nchecksum = \"{s}\"\n", .{itoa_sum});
    if (with_git) try o.appendSlice(a, "\n[[package]]\nname = \"r\"\nversion = \"0.1.0\"\nsource = \"" ++ git_src ++ "\"\n");
    return o.items;
}

// ---- the fake cargo ------------------------------------------------------------------------------------------------

/// What the fake records outlives a run's allocator (a replay's fails): it is kept in memory of its own, freed by `resetFake`.
var fake_mem = std.heap.ArenaAllocator.init(std.heap.page_allocator);
var calls: std.ArrayList([]const u8) = .empty;
/// What the fake saw in the directory it ran in: its path, cargo's offline config, the crate laid out, the copied shape, the record.
var seen_root: []const u8 = "";
var seen_config = false;
var seen_itoa = false;
var seen_shape = false;
var seen_record = false;
var cargo_exit: u8 = 0;
var cargo_error: ?anyerror = null;

fn fakeExec(ctx: *ctxm.Ctx, spec: ctxm.Exec) anyerror!ctxm.ExecResult {
    if (cargo_error) |e| return e;
    const root = try ctx.dir.realpathAlloc(ctx.a, ".");
    if (!kit.replaying) {
        const m = fake_mem.allocator();
        var line = std.ArrayList(u8).empty;
        for (spec.env) |kv| try line.print(m, "{s}={s} ", .{ kv[0], kv[1] });
        try line.appendSlice(m, try std.mem.join(m, " ", spec.argv));
        try calls.append(m, line.items);
        seen_root = try m.dupe(u8, root);
        seen_config = ctx.exists("buck-out/buildrules/cargo-home/config.toml");
        seen_itoa = ctx.exists(vendored_itoa ++ "/src/lib.rs");
        seen_shape = ctx.exists("crates/greeter/Cargo.toml") and ctx.exists("rust-toolchain.toml");
        seen_record = ctx.exists("third_party/buildrules/git_archives.tsv");
    }
    if (!spec.capture) return .{ .code = 0 };
    return .{ .code = cargo_exit, .stdout = try std.mem.replaceOwned(u8, ctx.a, graph_text, "@ROOT@", root) };
}

fn resetFake() void {
    calls = .empty;
    _ = fake_mem.reset(.free_all);
    seen_root = "";
    cargo_exit = 0;
    cargo_error = null;
}

/// A workspace's shape (member crates/greeter, whose package is hello, depending on itoa), the file of itoa in sources/, and the tools.
fn setup(h: *kit.Harness, with_git: bool) !void {
    const a = h.a();
    const crate = try itoaCrate(a);
    try h.put("shape/Cargo.toml", fx.root_cargo);
    try h.put("shape/Cargo.lock", try lockOf(a, try ctxm.sha256Hex(a, crate), with_git));
    try h.put("shape/crates/greeter/Cargo.toml", fx.hello_cargo);
    try h.put("shape/crates/greeter/src/main.rs", "");
    try h.put("shape/rust-toolchain.toml", fx.toolchain);
    try h.put("sources/itoa-1.0.15.crate", crate);
    try h.put("tools/cargo", "");
    try h.put("tools/rustc", "");
    try h.tmp.dir.makePath("work");
    h.ctx.execer = &fakeExec;
    resetFake();
}

fn argsOf(a: std.mem.Allocator, verb: []const u8, extra: []const []const u8) ![]const []const u8 {
    return std.mem.concat(a, []const u8, &.{ &.{ "cargo", "graph", "--shape", "shape", "--sources", "sources", "--cargo", "tools/cargo", "--rustc", "tools/rustc", "--member", "crates/greeter", "--verb", verb, "--work", "work", "--out", "out" }, extra });
}

fn isEmptyDir(h: *kit.Harness, path: []const u8) !bool {
    var d = try h.tmp.dir.openDir(path, .{ .iterate = true });
    defer d.close();
    var it = d.iterate();
    return (try it.next()) == null;
}

test "graph: the pinned cargo prints the member's graph for each verb in a copy of the shape with Cargo.lock's packages laid out, offline; the copy's path is the root token in what is written, and --work is left empty" {
    const h = try kit.Harness.create();
    defer h.destroy();
    defer resetFake();
    try setup(h, false);
    const a = h.a();
    const tools = try h.tmp.dir.realpathAlloc(a, "tools");
    const verbs = [_][2][]const u8{ .{ "build", "build" }, .{ "test", "test" }, .{ "release", "build --release" } };
    for (verbs) |v| {
        resetFake();
        const r = h.run(try argsOf(a, v[0], &.{}));
        try t.expectEqualStrings("", r.err);
        try t.expectEqual(@as(u8, 0), r.code);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "wrote   out/hello.{s}.json\n", .{v[0]}), r.out);
        // one cargo run, with the pinned rustc, a home of its own in the copy and the unstable flag allowed; the package is the manifest's name
        try t.expectEqual(@as(usize, 1), calls.items.len);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "RUSTC={s}/rustc CARGO_HOME={s}/buck-out/buildrules/cargo-home RUSTC_BOOTSTRAP=1 {s}/cargo {s} -p hello --locked --offline --target x86_64-unknown-linux-gnu -Z unstable-options --unit-graph", .{ tools, seen_root, tools, v[1] }), calls.items[0]);
        // it ran in the copy of --work, which held the shape, cargo's offline config and the crate unpacked from sources/
        try t.expectEqualStrings(try h.tmp.dir.realpathAlloc(a, "work"), seen_root);
        try t.expect(seen_config and seen_itoa and seen_shape and !seen_record);
        // the graph, with no path of the machine in it; the copy is gone
        const want = try std.mem.replaceOwned(u8, a, graph_text, "@ROOT@", cargo_graph.root_token);
        try t.expectEqualStrings(want, h.read(try std.fmt.allocPrint(a, "out/hello.{s}.json", .{v[0]})));
        try t.expect(try isEmptyDir(h, "work"));
    }
    // --work need not exist; a file of an earlier run in it is gone too
    try h.tmp.dir.deleteTree("work");
    try t.expectEqual(@as(u8, 0), h.run(try argsOf(a, "build", &.{})).code);
    try h.put("work/stale", "x");
    try t.expectEqual(@as(u8, 0), h.run(try argsOf(a, "build", &.{})).code);
    try t.expect(try isEmptyDir(h, "work"));
}

test "graph: --target is the triple cargo makes the graph for, one graph per release platform; without it the target is x86_64-unknown-linux-gnu" {
    const h = try kit.Harness.create();
    defer h.destroy();
    defer resetFake();
    try setup(h, false);
    const a = h.a();
    const tools = try h.tmp.dir.realpathAlloc(a, "tools");
    for ([_][]const u8{ "aarch64-unknown-linux-gnu", "aarch64-apple-darwin", "x86_64-unknown-linux-gnu" }) |triple| {
        resetFake();
        const r = h.run(try argsOf(a, "test", &.{ "--target", triple }));
        try t.expectEqualStrings("", r.err);
        try t.expectEqual(@as(u8, 0), r.code);
        try t.expectEqual(@as(usize, 1), calls.items.len);
        try t.expectEqualStrings(try std.fmt.allocPrint(a, "RUSTC={s}/rustc CARGO_HOME={s}/buck-out/buildrules/cargo-home RUSTC_BOOTSTRAP=1 {s}/cargo test -p hello --locked --offline --target {s} -Z unstable-options --unit-graph", .{ tools, seen_root, tools, triple }), calls.items[0]);
    }
    // a --target with no value is a usage error, and cargo is not run
    resetFake();
    const r = h.run(try argsOf(a, "build", &.{"--target"}));
    try t.expectEqual(@as(u8, 2), r.code);
    try t.expectEqualStrings("buildrules: cargo graph: --target needs a value\n", r.err);
    try t.expectEqual(@as(usize, 0), calls.items.len);
}

test "graph: --third-party is put at third_party/buildrules of the copy, so a git commit of Cargo.lock is laid out by the record's row; without it the commit is refused by name" {
    const h = try kit.Harness.create();
    defer h.destroy();
    defer resetFake();
    try setup(h, true);
    const a = h.a();
    const archive = try rArchive(a);
    try h.put("sources/o_r_" ++ rev ++ ".tar.gz", archive);
    try h.put("tp/git_archives.tsv", try std.fmt.allocPrint(a, git_archive.header ++ "github.com/o/r " ++ rev ++ " {s} {d} r-" ++ rev ++ "\n", .{ try ctxm.sha256Hex(a, archive), archive.len }));
    const r = h.run(try argsOf(a, "build", &.{ "--third-party", "tp" }));
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(seen_record and seen_config);
    resetFake();
    const r2 = h.run(try argsOf(a, "build", &.{}));
    try t.expectEqual(@as(u8, 1), r2.code);
    try t.expectEqualStrings("buildrules: cargo graph: r 0.1.0: github.com/o/r at " ++ rev ++ " has no row in third_party/buildrules/git_archives.tsv, and a sync without the network cannot measure a new archive. A sync with the network records it when a unit of the table comes from the commit (then commit the record); a git package only another platform uses is never recorded, so such a workspace cannot be synced without the network\n", r2.err);
    try t.expectEqual(@as(usize, 0), calls.items.len);
}

test "graph: a missing flag, an unknown argument, a flag without its value and a verb that is not build, test or release are usage errors (exit 2)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    defer resetFake();
    try setup(h, false);
    const a = h.a();
    const needs = "buildrules: cargo graph: --shape, --sources, --cargo, --rustc, --member, --verb, --work and --out are required\n";
    const full = try argsOf(a, "build", &.{});
    const cases = [_]struct { argv: []const []const u8, err: []const u8 }{
        .{ .argv = &.{ "cargo", "graph" }, .err = needs },
        .{ .argv = full[0 .. full.len - 2], .err = needs },
        .{ .argv = &.{ "cargo", "graph", "--bogus" }, .err = "buildrules: cargo graph: unknown argument --bogus\n" },
        .{ .argv = &.{ "cargo", "graph", "--member" }, .err = "buildrules: cargo graph: --member needs a value\n" },
        .{ .argv = try argsOf(a, "bench", &.{}), .err = "buildrules: cargo graph: --verb bench: the verb is one of build, test, release\n" },
    };
    for (cases) |c| {
        const r = h.run(c.argv);
        try t.expectEqual(@as(u8, 2), r.code);
        try t.expect(std.mem.startsWith(u8, r.err, c.err));
        try t.expect(!h.has("out"));
    }
    // every flag except --third-party is required, each one alone
    for (0..8) |k| {
        var argv = std.ArrayList([]const u8).empty;
        for (full[2..], 0..) |x, j| if (j / 2 != k) try argv.append(a, x);
        const r = h.run(try std.mem.concat(a, []const u8, &.{ &.{ "cargo", "graph" }, argv.items }));
        try t.expectEqual(@as(u8, 2), r.code);
        try t.expect(std.mem.startsWith(u8, r.err, needs));
    }
    try t.expectEqual(@as(usize, 0), calls.items.len);
}

test "graph: a tool, a member manifest, a shape, a lock or a source that is not there, and a cargo that fails or cannot run, are exit 1 naming it, with no graph written" {
    const h = try kit.Harness.create();
    defer h.destroy();
    defer resetFake();
    try setup(h, false);
    const a = h.a();
    const Case = struct { extra: []const []const u8, err: []const u8 };
    const replace = struct {
        fn args(al: std.mem.Allocator, flag: []const u8, value: []const u8) ![]const []const u8 {
            const base = try argsOf(al, "build", &.{});
            const out = try al.dupe([]const u8, base);
            for (out, 0..) |x, i| if (std.mem.eql(u8, x, flag)) {
                out[i + 1] = value;
            };
            return out;
        }
    };
    const cases = [_]Case{
        .{ .extra = try replace.args(a, "--cargo", "tools/nocargo"), .err = "buildrules: cargo graph: cannot find --cargo tools/nocargo: FileNotFound\n" },
        .{ .extra = try replace.args(a, "--rustc", "tools/norustc"), .err = "buildrules: cargo graph: cannot find --rustc tools/norustc: FileNotFound\n" },
        .{ .extra = try replace.args(a, "--member", "crates/nobody"), .err = "buildrules: cargo graph: --member crates/nobody: cannot read crates/nobody/Cargo.toml of --shape: FileNotFound\n" },
        .{ .extra = try replace.args(a, "--shape", "noshape"), .err = "buildrules: cargo graph: cannot open --shape noshape: FileNotFound\n" },
        .{ .extra = try replace.args(a, "--sources", "nosources"), .err = "buildrules: cargo graph: cannot open --sources nosources: FileNotFound\n" },
        .{ .extra = try std.mem.concat(a, []const u8, &.{ try argsOf(a, "build", &.{}), &.{ "--third-party", "notp" } }), .err = "buildrules: cargo graph: cannot open --third-party notp: FileNotFound\n" },
    };
    for (cases) |c| {
        const r = h.run(c.extra);
        try t.expectEqualStrings(c.err, r.err);
        try t.expectEqual(@as(u8, 1), r.code);
        try t.expect(!h.has("out"));
    }

    // the member's manifest has no package name, or is not TOML
    try h.put("shape/crates/greeter/Cargo.toml", "[workspace]\n");
    var r = h.run(try argsOf(a, "build", &.{}));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: cargo graph: --member crates/greeter: crates/greeter/Cargo.toml has no [package] name\n", r.err);
    try h.put("shape/crates/greeter/Cargo.toml", "[package\n");
    r = h.run(try argsOf(a, "build", &.{}));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: cargo graph: crates/greeter/Cargo.toml:1: "));
    try h.put("shape/crates/greeter/Cargo.toml", fx.hello_cargo);

    // the shape has no Cargo.lock, or one that does not parse
    const lock = h.read("shape/Cargo.lock");
    try h.tmp.dir.deleteFile("shape/Cargo.lock");
    r = h.run(try argsOf(a, "build", &.{}));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: cargo graph: --shape shape has no Cargo.lock: the unit graphs are made with --locked\n", r.err);
    try h.put("shape/Cargo.lock", "[[package]\n");
    r = h.run(try argsOf(a, "build", &.{}));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expect(std.mem.startsWith(u8, r.err, "buildrules: cargo graph: Cargo.lock"));
    try h.put("shape/Cargo.lock", lock);

    // a record that does not parse
    try h.put("tp/git_archives.tsv", "not a row\n");
    r = h.run(try argsOf(a, "build", &.{ "--third-party", "tp" }));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: cargo graph: git: third_party/buildrules/git_archives.tsv:1: not `repository commit sha256 bytes top-directory`\n", r.err);

    // the crate's file is not the bytes Cargo.lock pins
    const crate = h.read("sources/itoa-1.0.15.crate");
    try h.put("sources/itoa-1.0.15.crate", "not the crate");
    r = h.run(try argsOf(a, "build", &.{}));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expect(kit.contains(r.err, "itoa 1.0.15"));
    try h.put("sources/itoa-1.0.15.crate", crate);
    try t.expectEqual(@as(usize, 0), calls.items.len);

    // cargo exits non-zero (a lock out of date with a manifest): its own message is on standard error, and this names the run
    cargo_exit = 101;
    r = h.run(try argsOf(a, "test", &.{}));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings("buildrules: cargo graph: cargo test -p hello --unit-graph exited 101\n", r.err);
    cargo_exit = 0;
    cargo_error = error.FileNotFound;
    r = h.run(try argsOf(a, "release", &.{}));
    try t.expectEqual(@as(u8, 1), r.code);
    try t.expectEqualStrings(try std.fmt.allocPrint(a, "buildrules: cargo graph: cargo build -p hello --unit-graph: cannot run {s}/cargo: FileNotFound\n", .{try h.tmp.dir.realpathAlloc(a, "tools")}), r.err);
    try t.expect(!h.has("out"));
}

test "graph: a symbolic link in the shape is copied as the file it names" {
    const h = try kit.Harness.create();
    defer h.destroy();
    defer resetFake();
    try setup(h, false);
    const a = h.a();
    try h.put("elsewhere/rust-toolchain.toml", fx.toolchain);
    try h.tmp.dir.deleteFile("shape/rust-toolchain.toml");
    try h.tmp.dir.symLink(try h.tmp.dir.realpathAlloc(a, "elsewhere/rust-toolchain.toml"), "shape/rust-toolchain.toml", .{});
    const r = h.run(try argsOf(a, "build", &.{}));
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expect(seen_shape);
}
