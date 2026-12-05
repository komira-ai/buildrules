//! The shape of a workspace held against the tree it was made from (docs/design/cargo-units.md, section 3.3). The tests of cargo_shape
//! (cargo_shape_test.zig) and the end-to-end test over the example workspaces (rules/rust/tests:cargo_shape_tree) run it. `check`
//! writes one line per problem; none means the shape is what cargo reads of the tree:
//!   - every file of the shape is a file of the tree: the tree's bytes when cargo reads its bytes (the root's Cargo.toml, Cargo.lock,
//!     rust-toolchain file and cargo config, and each member's Cargo.toml), and empty otherwise;
//!   - every file of the tree cargo reads, and every name cargo's target discovery finds in a member by convention (build.rs, src/lib.rs,
//!     src/main.rs, and `D/x.rs` and `D/x/main.rs` for D in src/bin, tests, examples and benches), is in the shape.
//! It is written from cargo's conventions alone, not from cargo_shape.zig, so a mistake in one is not repeated in the other.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The files at the workspace root whose bytes cargo reads.
const root_read = [_][]const u8{ ".cargo/config", ".cargo/config.toml", "Cargo.lock", "Cargo.toml", "rust-toolchain", "rust-toolchain.toml" };

/// The directories whose entries cargo's target discovery lists, in a member.
const listed = [_][]const u8{ "benches", "examples", "src/bin", "tests" };

/// The files whose existence cargo's target discovery checks, in a member.
const probed = [_][]const u8{ "build.rs", "src/lib.rs", "src/main.rs" };

const max_bytes = 1 << 30;

/// The rest of `path` below the member directory `m`, or null when it is not below it.
fn below(path: []const u8, m: []const u8) ?[]const u8 {
    if (path.len <= m.len + 1 or !std.mem.startsWith(u8, path, m) or path[m.len] != '/') return null;
    return path[m.len + 1 ..];
}

fn among(x: []const u8, list: []const []const u8) bool {
    for (list) |y| {
        if (std.mem.eql(u8, x, y)) return true;
    }
    return false;
}

/// `rest` (a path in a member) is a name cargo's target discovery finds by convention.
fn isDiscovered(rest: []const u8) bool {
    if (among(rest, &probed)) return true;
    for (listed) |d| {
        const entry = below(rest, d) orelse continue;
        const slash = std.mem.indexOfScalar(u8, entry, '/') orelse return std.mem.endsWith(u8, entry, ".rs");
        return std.mem.eql(u8, entry[slash + 1 ..], "main.rs");
    }
    return false;
}

const Kind = enum { read, name, other };

/// Whether cargo reads the bytes of `path`, finds it by name in a member, or neither. One function, not inlined, so that each of its
/// branches is one block for the coverage of the tests whichever caller runs it.
noinline fn kindOf(path: []const u8, members: []const []const u8) Kind {
    if (among(path, &root_read)) return .read;
    for (members) |m| {
        const rest = below(path, m) orelse continue;
        if (std.mem.eql(u8, rest, "Cargo.toml")) return .read;
        if (isDiscovered(rest)) return .name;
    }
    return .other;
}

/// One line of `problems`: `path`, then `what`.
fn note(a: Allocator, problems: *std.ArrayList(u8), path: []const u8, what: []const u8) !void {
    try problems.appendSlice(a, try std.mem.concat(a, u8, &.{ path, ": ", what, "\n" }));
}

/// Appends to `problems` one line for each way `shape` is not the shape of `tree` with the member directories `members`.
pub fn check(a: Allocator, tree: std.fs.Dir, shape: std.fs.Dir, members: []const []const u8, problems: *std.ArrayList(u8)) !void {
    var ws = try shape.walk(a);
    defer ws.deinit();
    while (try ws.next()) |e| {
        if (e.kind == .directory) continue;
        const got = try shape.readFileAlloc(a, e.path, max_bytes);
        const want = tree.readFileAlloc(a, e.path, max_bytes) catch |err| {
            if (err == error.OutOfMemory) return error.OutOfMemory;
            try note(a, problems, e.path, "in the shape, not in the tree");
            continue;
        };
        if (kindOf(e.path, members) == .read) {
            if (!std.mem.eql(u8, got, want)) try note(a, problems, e.path, "not the tree's bytes");
        } else if (got.len != 0) {
            try note(a, problems, e.path, "holds bytes, where cargo reads only its name");
        }
    }
    var wt = try tree.walk(a);
    defer wt.deinit();
    while (try wt.next()) |e| {
        if (e.kind == .directory) continue;
        if (kindOf(e.path, members) == .other) continue;
        shape.access(e.path, .{}) catch try note(a, problems, e.path, "in the tree, not in the shape");
    }
}
