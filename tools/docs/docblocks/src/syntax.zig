// SPDX-License-Identifier: Apache-2.0
//! The syntax checks `docblocks run` does itself, with no process (run.zig, `Runner.syntax`): a ```toml block is parsed by the one TOML
//! parser of this repository (engine/toml, the module `toml`, with its default limits) and a ```json block by Zig's JSON scanner
//! (std.json), each whole, as one document. Nothing is run and nothing is written. They are the runners of toml and json when docs.toml
//! binds none (bound.zig): a runner bound to the language replaces its check.
//!
//! A fault is where the parser stopped: its line in the text (from 1; one past the last line when the text ends too soon), its column
//! (TOML: characters; JSON: bytes, from 1) and what is wrong. The TOML parser names its class (`toml.Class.message`); the JSON scanner
//! tells only that the text is not JSON there, or that it ended inside a value.

const std = @import("std");
const toml = @import("toml");
const run = @import("run.zig");
const Allocator = std.mem.Allocator;

/// Where `text` is not TOML, or null. Allocates the tree with `alloc`, an arena.
pub fn tomlCheck(alloc: Allocator, text: []const u8) Allocator.Error!?run.Fault {
    var parsed: toml.Report = .{};
    _ = toml.parse(alloc, text, .{}, &parsed) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        // The parser fills the failure of every InvalidToml.
        error.InvalidToml => {
            const f = parsed.failure.?;
            return .{ .line = f.line, .column = f.column, .message = f.class.message() };
        },
    };
    return null;
}

/// Where `text` is not one JSON value, or null.
pub fn jsonCheck(alloc: Allocator, text: []const u8) Allocator.Error!?run.Fault {
    var scanner = std.json.Scanner.initCompleteInput(alloc, text);
    defer scanner.deinit();
    var diagnostics: std.json.Diagnostics = .{};
    scanner.enableDiagnostics(&diagnostics);
    while (true) {
        const token = scanner.next() catch |e| {
            const message = switch (e) {
                error.OutOfMemory => |oom| return oom,
                error.SyntaxError => "not JSON here",
                // A scanner of the complete input reports the end of it as UnexpectedEndOfInput, never BufferUnderrun.
                error.UnexpectedEndOfInput, error.BufferUnderrun => "the text ends inside a JSON value",
            };
            return .{ .line = @intCast(diagnostics.getLine()), .column = @intCast(diagnostics.getColumn()), .message = message };
        };
        if (token == .end_of_document) return null;
    }
}

/// The rows of the runner table for the languages docblocks checks itself, sorted by language.
pub const table = [_]run.Runner{
    .{ .lang = "json", .syntax = jsonCheck },
    .{ .lang = "toml", .syntax = tomlCheck },
};
