//! T20, at the build level: every kind of library rule that carries a graph hands out a `[graph]` that holds a well formed key, the `KGFI` file of each source the
//! key names and the library's public symbols (ci/graph/BUCK). One library of each kind is read: a Zig module, a Rust library, a crate unit of the `crates` cell and
//! two C libraries. The files are the `[graph]`, `[graph][key]` and `[graph][public.syms]` outputs of those targets, staged by the test's `data`.

const std = @import("std");
const kit = @import("kit.zig");
const t = std.testing;

test "a zig_module has the public functions and types of its sources, and no private one" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const symbols = try kit.expectGraph(arena.allocator(), "zig_module");
    try kit.expectSymbolEnding(symbols, "ci/graph/real/answer().");
    try kit.expectSymbolEnding(symbols, "ci/graph/real/Counter#");
    try kit.expectNoSymbolHolding(symbols, "helper");
}

test "a rust_library has the public items of its crate" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const symbols = try kit.expectGraph(arena.allocator(), "rust_library");
    try kit.expectSymbolEnding(symbols, "greeting().");
    try kit.expectNoSymbolHolding(symbols, "greets_by_name");
}

test "a cargo_unit library of the crates cell has the public items of its crate" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const symbols = try kit.expectGraph(arena.allocator(), "cargo_unit");
    try kit.expectSymbolEnding(symbols, "LINKS.");
}

test "a native_library has the functions its exported headers declare" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const symbols = try kit.expectGraph(arena.allocator(), "native_library");
    try kit.expectSymbolEnding(symbols, "mid_value().");
    try kit.expectNoSymbolHolding(symbols, "base_value");
}

test "a native_library with no header has a graph and no public symbol" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const symbols = try kit.expectGraph(arena.allocator(), "native_library_without_a_header");
    try t.expectEqual(@as(usize, 0), symbols.len);
}
