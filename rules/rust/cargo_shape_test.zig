//! cargo_shape.zig: the shape of a workspace, run as the command is run, on workspaces written into a scratch directory, and held
//! against the tree each was made from (cargo_shape_check.zig). That cargo, given the shape, prints the unit graph it prints for the
//! whole tree is the farm's to show, with the pinned cargo (docs/design/cargo-units.md, section 3.3).
const std = @import("std");
const C = @import("cargo_shape.zig");
const check = @import("cargo_shape_check.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;
const Arena = std.heap.ArenaAllocator;
const File = struct { []const u8, []const u8 };

const app_manifest =
    \\[package]
    \\name = "app"
    \\version = "0.1.0"
    \\edition = "2024"
    \\
    \\# A program kept with the tests that run it: not found by discovery, named by its path.
    \\[[bin]]
    \\name = "tool"
    \\path = "tests/bin/tool.rs"
    \\
    \\# No path: cargo looks for src/bin/legacy.rs, src/bin/legacy/main.rs and src/legacy.rs.
    \\[[bin]]
    \\name = "legacy"
    \\
;

const core_manifest =
    \\[package]
    \\name = "core-lib"
    \\version = "0.1.0"
    \\edition = "2015"
    \\build = "gen/build.rs"
    \\
    \\# No path and no src/lib.rs: cargo (edition 2015) takes src/core_lib.rs.
    \\[lib]
    \\
    \\[[test]]
    \\name = "shared"
    \\path = "../app/tests/bin/tool.rs"
    \\
    \\[[example]]
    \\name = "ex"
    \\path = "./ex//ex.rs"
    \\
    \\# A path that is not there: cargo says so itself, from the shape as from the tree.
    \\[[bench]]
    \\name = "gone"
    \\path = "missing/gone.rs"
    \\
;

/// The workspace every test starts from: a member with every kind of name cargo's target discovery finds and files it does not look
/// at, and a member whose targets are named by explicit paths, one of them in the other member.
const root_manifest = "[workspace]\nresolver = \"3\"\nmembers = [\"crates/app\", \"crates/core\"]\n";

const base = [_]File{
    .{ "Cargo.toml", root_manifest },
    .{ "Cargo.lock", "version = 4\n" },
    .{ "rust-toolchain.toml", "[toolchain]\nchannel = \"1.95.0\"\n" },
    .{ "BUCK", "cargo_workspace()\n" },
    .{ "crates/app/Cargo.toml", app_manifest },
    .{ "crates/app/BUCK", "cargo_package()\n" },
    .{ "crates/app/coverage_floor.txt", "lines 99.00\n" },
    .{ "crates/app/build.rs", "fn main() {}\n" },
    .{ "crates/app/src/lib.rs", "pub mod util;\n" },
    .{ "crates/app/src/main.rs", "fn main() {}\n" },
    .{ "crates/app/src/util.rs", "pub fn f() {}\n" },
    .{ "crates/app/src/legacy.rs", "fn main() {}\n" },
    .{ "crates/app/src/bin/extra.rs", "fn main() {}\n" },
    .{ "crates/app/src/bin/multi/main.rs", "mod helper;\nfn main() {}\n" },
    .{ "crates/app/src/bin/multi/helper.rs", "\n" },
    .{ "crates/app/src/bin/nomain/helper.rs", "\n" },
    .{ "crates/app/src/bin/notes.txt", "not a target\n" },
    .{ "crates/app/tests/it.rs", "#[test]\nfn t() {}\n" },
    .{ "crates/app/tests/suite/main.rs", "mod case;\n" },
    .{ "crates/app/tests/suite/case.rs", "#[test]\nfn c() {}\n" },
    .{ "crates/app/tests/fixtures/data.txt", "data\n" },
    .{ "crates/app/tests/bin/tool.rs", "fn main() {}\n" },
    .{ "crates/app/tests_data.txt", "beside tests/, not in it\n" },
    .{ "crates/app/examples/demo.rs", "fn main() {}\n" },
    .{ "crates/app/benches/speed.rs", "fn main() {}\n" },
    .{ "crates/core/Cargo.toml", core_manifest },
    .{ "crates/core/src/core_lib.rs", "pub fn g() {}\n" },
    .{ "crates/core/gen/build.rs", "fn main() {}\n" },
    .{ "crates/core/ex/ex.rs", "fn main() {}\n" },
};

const members = [_][]const u8{ "crates/app", "crates/core" };

fn write(dir: std.fs.Dir, path: []const u8, data: []const u8) !void {
    if (std.fs.path.dirname(path)) |p| try dir.makePath(p);
    try dir.writeFile(.{ .sub_path = path, .data = data });
}

/// A scratch directory holding the base workspace in `ws/`.
fn workspace() !std.testing.TmpDir {
    var tmp = t.tmpDir(.{ .iterate = true });
    errdefer tmp.cleanup();
    var buf: [256]u8 = undefined;
    for (base) |f| try write(tmp.dir, try std.fmt.bufPrint(&buf, "ws/{s}", .{f[0]}), f[1]);
    return tmp;
}

/// The argv the rule gives for the workspace in `ws/` (its root files cargo reads, each member's directory), writing into `out`.
fn argvFor(a: Allocator, dir: std.fs.Dir, out: []const u8) ![]const []const u8 {
    var argv = std.ArrayList([]const u8).empty;
    try argv.appendSlice(a, &.{ "--out", out });
    for (C.root_files) |f| {
        const src = try std.fmt.allocPrint(a, "ws/{s}", .{f});
        dir.access(src, .{}) catch continue;
        try argv.appendSlice(a, &.{ "--file", f, src });
    }
    for (members) |m| try argv.appendSlice(a, &.{ "--member", m, try std.fmt.allocPrint(a, "ws/{s}", .{m}) });
    return argv.items;
}

/// Every file below `dir`, sorted, one per line: its path, then ` (empty)` for an empty file, or else ` = ` and its bytes (`bytes`).
fn listing(a: Allocator, dir: std.fs.Dir, bytes: bool) ![]const u8 {
    var lines = std.ArrayList([]const u8).empty;
    var w = try dir.walk(a);
    defer w.deinit();
    while (try w.next()) |e| {
        if (e.kind == .directory) continue;
        const data = try dir.readFileAlloc(a, e.path, 1 << 20);
        const tail = if (data.len == 0) " (empty)" else if (bytes) try std.mem.concat(a, u8, &.{ " = ", data }) else "";
        const line = try std.fmt.allocPrint(a, "{s}{s}\n", .{ e.path, tail });
        try lines.append(a, line);
    }
    std.mem.sort([]const u8, lines.items, {}, struct {
        fn lt(_: void, x: []const u8, y: []const u8) bool {
            return std.mem.order(u8, x, y) == .lt;
        }
    }.lt);
    return std.mem.concat(a, u8, lines.items);
}

/// Runs the command on the workspace in `ws/` into `name`, requires it to succeed, holds the result against the tree, and gives its listing
/// with bytes.
fn shapeOf(a: Allocator, dir: std.fs.Dir, name: []const u8) ![]const u8 {
    var err = std.ArrayList(u8).empty;
    const code = try C.run(a, dir, try argvFor(a, dir, name), &err);
    if (code != 0) {
        std.debug.print("cargo_shape exited {d}:\n{s}", .{ code, err.items });
        return error.ShapeFailed;
    }
    try t.expectEqualStrings("", err.items);
    var tree = try dir.openDir("ws", .{ .iterate = true });
    defer tree.close();
    var out = try dir.openDir(name, .{ .iterate = true });
    defer out.close();
    var problems = std.ArrayList(u8).empty;
    try check.check(a, tree, out, &members, &problems);
    try t.expectEqualStrings("", problems.items);
    return listing(a, out, true);
}

/// The listing with bytes of the shape before and after `edit` of the workspace.
fn beforeAfter(a: Allocator, edit: []const File, remove: []const []const u8) ![2][]const u8 {
    var tmp = try workspace();
    defer tmp.cleanup();
    const before = try shapeOf(a, tmp.dir, "before");
    for (edit) |f| try write(tmp.dir, try std.fmt.allocPrint(a, "ws/{s}", .{f[0]}), f[1]);
    for (remove) |p| try tmp.dir.deleteFile(try std.fmt.allocPrint(a, "ws/{s}", .{p}));
    return .{ before, try shapeOf(a, tmp.dir, "after") };
}

fn contains(hay: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, hay, needle) != null;
}

test "the shape: the root's manifest, lock and toolchain file and each member's manifest copied, an empty file for each name cargo's target discovery looks at, and nothing else" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = try workspace();
    defer tmp.cleanup();
    _ = try shapeOf(a, tmp.dir, "out");
    var out = try tmp.dir.openDir("out", .{ .iterate = true });
    defer out.close();
    try t.expectEqualStrings(
        \\Cargo.lock
        \\Cargo.toml
        \\crates/app/Cargo.toml
        \\crates/app/benches/speed.rs (empty)
        \\crates/app/build.rs (empty)
        \\crates/app/examples/demo.rs (empty)
        \\crates/app/src/bin/extra.rs (empty)
        \\crates/app/src/bin/multi/main.rs (empty)
        \\crates/app/src/legacy.rs (empty)
        \\crates/app/src/lib.rs (empty)
        \\crates/app/src/main.rs (empty)
        \\crates/app/tests/bin/tool.rs (empty)
        \\crates/app/tests/it.rs (empty)
        \\crates/app/tests/suite/main.rs (empty)
        \\crates/core/Cargo.toml
        \\crates/core/ex/ex.rs (empty)
        \\crates/core/gen/build.rs (empty)
        \\crates/core/src/core_lib.rs (empty)
        \\rust-toolchain.toml
        \\
    , try listing(a, out, false));
    try t.expectEqualStrings(app_manifest, try out.readFileAlloc(a, "crates/app/Cargo.toml", 1 << 16));
}

test "a code edit gives the same bytes: a changed source, a new module, a changed build script, test or fixture, and files cargo does not look at" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try beforeAfter(a, &.{
        .{ "crates/app/src/lib.rs", "pub mod util;\npub mod more;\n" },
        .{ "crates/app/src/more.rs", "pub fn h() {}\n" },
        .{ "crates/app/src/main.rs", "fn main() { println!(\"edited\"); }\n" },
        .{ "crates/app/build.rs", "fn main() { println!(\"cargo:rerun-if-changed=build.rs\"); }\n" },
        .{ "crates/app/tests/it.rs", "#[test]\nfn t2() {}\n" },
        .{ "crates/app/tests/suite/more.rs", "\n" },
        .{ "crates/app/tests/fixtures/more.txt", "more\n" },
        .{ "crates/app/src/bin/nomain/other.rs", "\n" },
        .{ "crates/app/BUCK", "cargo_package(extra_srcs = [])\n" },
        .{ "crates/app/coverage_floor.txt", "lines 100.00\n" },
        .{ "crates/app/README.md", "# app\n" },
        .{ "crates/core/src/core_lib.rs", "pub fn g2() {}\n" },
        .{ "BUCK", "cargo_workspace()\n# edited\n" },
    }, &.{"crates/app/src/util.rs"});
    try t.expectEqualStrings(r[0], r[1]);
}

test "a new tests/x.rs changes the bytes, as does each new name cargo's target discovery finds" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    for ([_][]const u8{
        "crates/app/tests/x.rs",
        "crates/app/tests/y/main.rs",
        "crates/app/src/bin/z.rs",
        "crates/app/examples/e.rs",
        "crates/app/benches/b/main.rs",
        "crates/core/build.rs",
        "crates/core/src/main.rs",
        "crates/core/src/lib.rs",
    }) |path| {
        const r = try beforeAfter(a, &.{.{ path, "fn main() {}\n" }}, &.{});
        const line = try std.fmt.allocPrint(a, "{s} (empty)\n", .{path});
        try t.expect(!contains(r[0], line));
        try t.expect(contains(r[1], line));
    }
}

test "a removed name changes the bytes: the shape holds no name the tree does not" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try beforeAfter(a, &.{}, &.{"crates/app/tests/it.rs"});
    try t.expect(contains(r[0], "crates/app/tests/it.rs (empty)\n"));
    try t.expect(!contains(r[1], "crates/app/tests/it.rs"));
}

test "a manifest edit changes the bytes: a member's, a member's that adds a target by path, and the root's" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const member = try beforeAfter(a, &.{.{ "crates/app/Cargo.toml", app_manifest ++ "# a comment\n" }}, &.{});
    try t.expect(!std.mem.eql(u8, member[0], member[1]));
    // a path that names a file the tree already has (a fixture): it joins the shape, empty
    const by_path = try beforeAfter(a, &.{.{ "crates/app/Cargo.toml", app_manifest ++ "[[test]]\nname = \"data\"\npath = \"tests/fixtures/data.txt\"\n" }}, &.{});
    try t.expect(!contains(by_path[0], "crates/app/tests/fixtures/data.txt"));
    try t.expect(contains(by_path[1], "crates/app/tests/fixtures/data.txt (empty)\n"));
    const root = try beforeAfter(a, &.{.{ "Cargo.toml", root_manifest ++ "\n[profile.dev]\nincremental = false\n" }}, &.{});
    try t.expect(!std.mem.eql(u8, root[0], root[1]));
}

test "a lock edit changes the bytes" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const r = try beforeAfter(a, &.{.{ "Cargo.lock", "version = 4\n\n[[package]]\nname = \"app\"\nversion = \"0.1.0\"\n" }}, &.{});
    try t.expect(!std.mem.eql(u8, r[0], r[1]));
}

test "a .cargo/config.toml edit changes the bytes, as do a new one, the older .cargo/config and a rust-toolchain.toml edit" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const added = try beforeAfter(a, &.{.{ ".cargo/config.toml", "[build]\nrustflags = []\n" }}, &.{});
    try t.expect(!contains(added[0], ".cargo/config.toml"));
    try t.expect(contains(added[1], ".cargo/config.toml = "));
    var tmp = try workspace();
    defer tmp.cleanup();
    try write(tmp.dir, "ws/.cargo/config.toml", "[build]\nrustflags = []\n");
    const before = try shapeOf(a, tmp.dir, "before");
    try write(tmp.dir, "ws/.cargo/config.toml", "[build]\nrustflags = [\"-Dwarnings\"]\n");
    try t.expect(!std.mem.eql(u8, before, try shapeOf(a, tmp.dir, "after")));
    const old = try beforeAfter(a, &.{.{ ".cargo/config", "[net]\noffline = true\n" }}, &.{});
    try t.expect(contains(old[1], ".cargo/config = "));
    const toolchain = try beforeAfter(a, &.{.{ "rust-toolchain.toml", "[toolchain]\nchannel = \"1.96.0\"\n" }}, &.{});
    try t.expect(!std.mem.eql(u8, toolchain[0], toolchain[1]));
}

// ---- the check against the full tree, and its refusals ----------------------------------------------------------------------------

fn problemsOf(a: Allocator, dir: std.fs.Dir) ![]const u8 {
    var tree = try dir.openDir("ws", .{ .iterate = true });
    defer tree.close();
    var out = try dir.openDir("out", .{ .iterate = true });
    defer out.close();
    var problems = std.ArrayList(u8).empty;
    try check.check(a, tree, out, &members, &problems);
    return problems.items;
}

test "the check against the full tree finds a file the tree lacks, other bytes, bytes in a name, and a name or a manifest left out" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = try workspace();
    defer tmp.cleanup();
    _ = try shapeOf(a, tmp.dir, "out");
    try t.expectEqualStrings("", try problemsOf(a, tmp.dir));
    try write(tmp.dir, "out/crates/app/tests/extra.rs", "");
    try write(tmp.dir, "out/Cargo.lock", "version = 3\n");
    try write(tmp.dir, "out/crates/app/src/lib.rs", "pub mod util;\n");
    try tmp.dir.deleteFile("out/crates/app/tests/suite/main.rs");
    try tmp.dir.deleteFile("out/crates/core/Cargo.toml");
    try tmp.dir.deleteFile("out/rust-toolchain.toml");
    const got = try problemsOf(a, tmp.dir);
    for ([_][]const u8{
        "crates/app/tests/extra.rs: in the shape, not in the tree\n",
        "Cargo.lock: not the tree's bytes\n",
        "crates/app/src/lib.rs: holds bytes, where cargo reads only its name\n",
        "crates/app/tests/suite/main.rs: in the tree, not in the shape\n",
        "crates/core/Cargo.toml: in the tree, not in the shape\n",
        "rust-toolchain.toml: in the tree, not in the shape\n",
    }) |line| {
        if (!contains(got, line)) {
            std.debug.print("missing: {s}in:\n{s}", .{ line, got });
            return error.TestUnexpectedResult;
        }
    }
    try t.expectEqual(@as(usize, 6), std.mem.count(u8, got, "\n"));
}

// ---- refusals -------------------------------------------------------------------------------------------------------------------

/// Runs the command with `argv` in the base workspace's scratch directory with `edit` applied, and requires its status and message. The
/// same run is then made with each of its allocations failing in turn (runUnder, below): the refusal's message is built with the
/// allocator too, and each failure is an out-of-memory error, never another refusal or status.
fn expectRefused(a: Allocator, edit: []const File, argv: []const []const u8, code: u8, message: []const u8) !void {
    var tmp = try workspace();
    defer tmp.cleanup();
    for (edit) |f| try write(tmp.dir, try std.fmt.allocPrint(a, "ws/{s}", .{f[0]}), f[1]);
    var err = std.ArrayList(u8).empty;
    const got = try C.run(a, tmp.dir, argv, &err);
    try t.expectEqualStrings(message, err.items);
    try t.expectEqual(code, got);
    try t.checkAllAllocationFailures(t.allocator, runUnder, .{ tmp.dir, argv });
}

test "flags: --out is required, each --file and --member takes two values, anything else is refused with the usage" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try expectRefused(a, &.{}, &.{}, 2, "cargo_shape: --out is required\n" ++ C.usage);
    try expectRefused(a, &.{}, &.{ "--out", "o", "--nope" }, 2, "cargo_shape: unknown flag --nope\n" ++ C.usage);
    try expectRefused(a, &.{}, &.{"--out"}, 2, "cargo_shape: --out needs a directory\n" ++ C.usage);
    try expectRefused(a, &.{}, &.{ "--out", "o", "--file", "Cargo.toml" }, 2, "cargo_shape: --file needs a path and a file\n" ++ C.usage);
    try expectRefused(a, &.{}, &.{ "--out", "o", "--member", "crates/app" }, 2, "cargo_shape: --member needs a path and a directory\n" ++ C.usage);
}

test "the root: a file cargo does not read, no Cargo.toml, a root that is a package, and a root file that cannot be read are refused by name" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    try expectRefused(a, &.{}, &.{ "--out", "o", "--file", "Cargo.toml", "ws/Cargo.toml", "--file", "BUCK", "ws/BUCK" }, 1,
        "cargo_shape: BUCK: not a file cargo reads at the workspace root (.cargo/config, .cargo/config.toml, Cargo.lock, Cargo.toml, rust-toolchain, rust-toolchain.toml)\n");
    try expectRefused(a, &.{}, &.{ "--out", "o", "--file", "Cargo.lock", "ws/Cargo.lock" }, 1, "cargo_shape: no Cargo.toml at the workspace root (--file Cargo.toml FILE)\n");
    try expectRefused(a, &.{.{ "Cargo.toml", "[package]\nname = \"root\"\n" }}, &.{ "--out", "o", "--file", "Cargo.toml", "ws/Cargo.toml" }, 1,
        "cargo_shape: Cargo.toml: the workspace root has a [package], which v0 refuses (docs/contract.md section 9)\n");
    try expectRefused(a, &.{.{ "Cargo.toml", "[workspace\n" }}, &.{ "--out", "o", "--file", "Cargo.toml", "ws/Cargo.toml" }, 1,
        "cargo_shape: Cargo.toml:1: `]` was expected after a table name\n");
    try expectRefused(a, &.{}, &.{ "--out", "o", "--file", "Cargo.toml", "ws/nothing" }, 1, "cargo_shape: Cargo.toml: cannot be read (FileNotFound)\n");
}

test "a member: a path that is not plain segments below the root, a missing directory or manifest, and a manifest that does not parse are refused by name" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    for ([_][]const u8{ "", ".", "..", "../x", "/abs", "a//b", "a/./b", "a/" }) |m| {
        try expectRefused(a, &.{}, &.{ "--out", "o", "--file", "Cargo.toml", "ws/Cargo.toml", "--member", m, "ws/crates/app" }, 1,
            try std.fmt.allocPrint(a, "cargo_shape: --member {s}: not a relative path of plain segments below the workspace root\n", .{m}));
    }
    try expectRefused(a, &.{}, &.{ "--out", "o", "--file", "Cargo.toml", "ws/Cargo.toml", "--member", "crates/gone", "ws/crates/gone" }, 1,
        "cargo_shape: crates/gone: cannot be opened (FileNotFound)\n");
    try expectRefused(a, &.{.{ "crates/bare/src/lib.rs", "\n" }}, &.{ "--out", "o", "--file", "Cargo.toml", "ws/Cargo.toml", "--member", "crates/bare", "ws/crates/bare" }, 1,
        "cargo_shape: crates/bare/Cargo.toml: cannot be read (FileNotFound)\n");
    try expectRefused(a, &.{.{ "crates/app/Cargo.toml", "[package]\nname = \"app\"\nname = \"twice\"\n" }}, &.{ "--out", "o", "--file", "Cargo.toml", "ws/Cargo.toml", "--member", "crates/app", "ws/crates/app" }, 1,
        "cargo_shape: crates/app/Cargo.toml:3: the key `name` is defined twice\n");
}

test "an explicit path: one above the workspace root, an absolute one, the root itself, and one in no member's directory are refused by name" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const argv: []const []const u8 = &.{ "--out", "o", "--file", "Cargo.toml", "ws/Cargo.toml", "--member", "crates/app", "ws/crates/app" };
    const pkg = "[package]\nname = \"app\"\n";
    try expectRefused(a, &.{.{ "crates/app/Cargo.toml", pkg ++ "[lib]\npath = \"../../../x.rs\"\n" }}, argv, 1,
        "cargo_shape: crates/app/Cargo.toml: lib.path ../../../x.rs is not a path below the workspace root\n");
    try expectRefused(a, &.{.{ "crates/app/Cargo.toml", pkg ++ "[[example]]\nname = \"e\"\npath = \"/abs/e.rs\"\n" }}, argv, 1,
        "cargo_shape: crates/app/Cargo.toml: example.path /abs/e.rs is not a path below the workspace root\n");
    try expectRefused(a, &.{.{ "crates/app/Cargo.toml", "[package]\nname = \"app\"\nbuild = \"../..\"\n" }}, argv, 1,
        "cargo_shape: crates/app/Cargo.toml: package.build ../.. is not a path below the workspace root\n");
    try expectRefused(a, &.{.{ "crates/app/Cargo.toml", pkg ++ "[[bench]]\nname = \"b\"\npath = \"../../shared/b.rs\"\n" }}, argv, 1,
        "cargo_shape: crates/app/Cargo.toml: bench.path ../../shared/b.rs is shared/b.rs, in no member's directory, so the shape cannot say whether it exists\n");
    // a directory whose name starts with the member's, and a path shorter than the member's
    try expectRefused(a, &.{.{ "crates/app/Cargo.toml", pkg ++ "[[bench]]\nname = \"b\"\npath = \"../apple/b.rs\"\n" }}, argv, 1,
        "cargo_shape: crates/app/Cargo.toml: bench.path ../apple/b.rs is crates/apple/b.rs, in no member's directory, so the shape cannot say whether it exists\n");
    try expectRefused(a, &.{.{ "crates/app/Cargo.toml", pkg ++ "[[bench]]\nname = \"b\"\npath = \"../../a.rs\"\n" }}, argv, 1,
        "cargo_shape: crates/app/Cargo.toml: bench.path ../../a.rs is a.rs, in no member's directory, so the shape cannot say whether it exists\n");
}

test "what is not a name: build = false, a bin name with a slash, a bin with no name in a package with none, a table where a list belongs and the other way round, a target key that is not a table, and a path that is not a string add nothing" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = try workspace();
    defer tmp.cleanup();
    try write(tmp.dir, "ws/crates/app/Cargo.toml", app_manifest ++ "\n[[lib]]\nname = \"x\"\n");
    try write(tmp.dir, "ws/crates/core/Cargo.toml",
        \\bench = "nope"
        \\
        \\[package]
        \\build = false
        \\
        \\[lib]
        \\name = "core_alt"
        \\path = 3
        \\
        \\[[bin]]
        \\name = "a/b"
        \\
        \\[[bin]]
        \\path = 5
        \\
        \\[test]
        \\path = "ex/ex.rs"
        \\
    );
    try write(tmp.dir, "ws/crates/core/src/a/b.rs", "\n");
    try write(tmp.dir, "ws/crates/core/build.rs", "\n");
    _ = try shapeOf(a, tmp.dir, "out");
    var out = try tmp.dir.openDir("out", .{ .iterate = true });
    defer out.close();
    // build.rs is a discovery name whatever `build` says; src/core_alt.rs is not there, so the lib adds nothing; src/a/b.rs and ex/ex.rs
    // are named by nothing cargo reads.
    try t.expectEqualStrings("crates/core/Cargo.toml\ncrates/core/build.rs (empty)\n", try linesUnder(a, try listing(a, out, false), "crates/core/"));
}

/// The lines of `text` that start with `prefix`.
fn linesUnder(a: Allocator, text: []const u8, prefix: []const u8) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var it = std.mem.splitScalar(u8, text, '\n');
    while (it.next()) |l| {
        if (std.mem.startsWith(u8, l, prefix)) {
            try out.appendSlice(a, l);
            try out.append(a, '\n');
        }
    }
    return out.items;
}

test "a member's directory is read as cargo reads it: a symbolic link named x.rs is a name, and a directory without main.rs is not" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = try workspace();
    defer tmp.cleanup();
    try tmp.dir.symLink("it.rs", "ws/crates/app/tests/linked.rs", .{});
    _ = try shapeOf(a, tmp.dir, "out");
    var out = try tmp.dir.openDir("out", .{ .iterate = true });
    defer out.close();
    try t.expectEqualStrings("", try out.readFileAlloc(a, "crates/app/tests/linked.rs", 16));
    try t.expectError(error.FileNotFound, out.access("crates/app/src/bin/nomain", .{}));
}

test "the output: a directory that cannot be made is an error of the command, and so is a file that cannot be written" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = try workspace();
    defer tmp.cleanup();
    try write(tmp.dir, "taken", "a file\n");
    var err = std.ArrayList(u8).empty;
    try t.expectError(error.NotDir, C.run(a, tmp.dir, try argvFor(a, tmp.dir, "taken"), &err));
    try tmp.dir.makePath("o/d");
    var o = try tmp.dir.openDir("o", .{});
    defer o.close();
    try t.expectError(error.IsDir, C.put(o, "d", ""));
    try t.expectError(error.NotDir, C.put(o, "../taken/x", ""));
    // a directory where a copied file goes, and one where an empty name goes
    try tmp.dir.makePath("copy/Cargo.lock");
    try t.expectError(error.IsDir, C.run(a, tmp.dir, try argvFor(a, tmp.dir, "copy"), &err));
    try tmp.dir.makePath("name/crates/app/build.rs");
    try t.expectError(error.IsDir, C.run(a, tmp.dir, try argvFor(a, tmp.dir, "name"), &err));
    try t.expectEqualStrings("", err.items);
}

/// Hands each allocation to `child` one by one, so that each can be made to fail, and frees what is left at the end, as the command's
/// arena does: the code under test frees nothing itself, and the allocation-failure check counts what is not freed as a leak.
const Owning = struct {
    child: Allocator,
    held: std.ArrayList(Held) = .empty,

    const Held = struct { ptr: [*]u8, len: usize, alignment: std.mem.Alignment };

    fn allocator(s: *Owning) Allocator {
        return .{ .ptr = s, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn of(ctx: *anyopaque) *Owning {
        return @ptrCast(@alignCast(ctx));
    }

    fn alloc(ctx: *anyopaque, len: usize, alignment: std.mem.Alignment, ra: usize) ?[*]u8 {
        const s = of(ctx);
        const p = s.child.rawAlloc(len, alignment, ra) orelse return null;
        s.held.append(std.heap.page_allocator, .{ .ptr = p, .len = len, .alignment = alignment }) catch @panic("out of memory for the record");
        return p;
    }

    fn resize(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, new_len: usize, ra: usize) bool {
        const s = of(ctx);
        if (!s.child.rawResize(memory, alignment, new_len, ra)) return false;
        for (s.held.items) |*h| {
            if (h.ptr == memory.ptr) h.len = new_len;
        }
        return true;
    }

    fn remap(_: *anyopaque, _: []u8, _: std.mem.Alignment, _: usize, _: usize) ?[*]u8 {
        return null;
    }

    fn free(ctx: *anyopaque, memory: []u8, alignment: std.mem.Alignment, ra: usize) void {
        const s = of(ctx);
        for (s.held.items, 0..) |h, i| {
            if (h.ptr == memory.ptr) {
                s.child.rawFree(memory, alignment, ra);
                _ = s.held.swapRemove(i);
                return;
            }
        }
    }

    fn deinit(s: *Owning) void {
        for (s.held.items) |h| s.child.rawFree(h.ptr[0..h.len], h.alignment, @returnAddress());
        s.held.deinit(std.heap.page_allocator);
    }
};

fn runUnder(gpa: Allocator, dir: std.fs.Dir, argv: []const []const u8) !void {
    var owning = Owning{ .child = gpa };
    defer owning.deinit();
    var err = std.ArrayList(u8).empty;
    _ = try C.run(owning.allocator(), dir, argv, &err);
}

fn checkUnder(gpa: Allocator, dir: std.fs.Dir) !void {
    var owning = Owning{ .child = gpa };
    defer owning.deinit();
    _ = try problemsOf(owning.allocator(), dir);
}

test "every allocation that fails is an out-of-memory error, never a different shape, status or message: of a shape, a wrong flag, a refusal and the check" {
    var ar = Arena.init(t.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    var tmp = try workspace();
    defer tmp.cleanup();
    try t.checkAllAllocationFailures(t.allocator, runUnder, .{ tmp.dir, try argvFor(a, tmp.dir, "oom") });
    try t.checkAllAllocationFailures(t.allocator, runUnder, .{ tmp.dir, @as([]const []const u8, &.{ "--out", "o", "--nope" }) });
    try t.checkAllAllocationFailures(t.allocator, runUnder, .{ tmp.dir, @as([]const []const u8, &.{ "--out", "o", "--file", "BUCK", "ws/BUCK" }) });
    // the check of a shape with a problem of each kind (the shape as the test of the check leaves it)
    _ = try shapeOf(a, tmp.dir, "out");
    try write(tmp.dir, "out/crates/app/tests/extra.rs", "");
    try write(tmp.dir, "out/Cargo.lock", "version = 3\n");
    try write(tmp.dir, "out/crates/app/src/lib.rs", "pub mod util;\n");
    try tmp.dir.deleteFile("out/rust-toolchain.toml");
    try t.checkAllAllocationFailures(t.allocator, checkUnder, .{tmp.dir});
}
