//! Errors as the session renders them (module.zig, `render`): starlark-rust's form, `error: <message>`, the file, line and column, the
//! source line and carets under the innermost expression or statement that failed; a failure with no location is its message alone.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const eval = kit.eval;

test "an error points at the innermost expression that failed, in the file it is in" {
    try kit.expectRendered("x = 1\ny = [x, 2 // 0]",
        \\error: floored division by zero
        \\ --> main.star:2:9
        \\  |
        \\2 | y = [x, 2 // 0]
        \\  |         ^^^^^^
        \\
    );
}

test "an error inside a call points into the function, not at the call" {
    try kit.expectRendered("def f():\n    return {}[1]\nf()",
        \\error: Key `1` was not found
        \\ --> main.star:2:12
        \\  |
        \\2 |     return {}[1]
        \\  |            ^^^^^
        \\
    );
}

test "a resolution error shows the name, with the suggestion" {
    try kit.expectRendered("f'foo {bar}'",
        \\error: Variable `bar` not found, did you mean `chr`?
        \\ --> main.star:1:8
        \\  |
        \\1 | f'foo {bar}'
        \\  |        ^^^
        \\
    );
}

test "a parse error is rendered as the parser's" {
    try kit.expectRendered("x = (",
        \\error: Parse error: unexpected new line, expected expression
        \\ --> main.star:1:6
        \\  |
        \\1 | x = (
        \\  |      ^
        \\
    );
}

test "a failure with no location, and the limits and the machine's memory, render as a message alone" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var s: eval.module.Session = undefined;
    s.init(t.allocator, .{ .dialect = kit.Dialect.bzl, .limits = .{ .max_steps = 7, .max_bytes = 9 } });
    defer s.deinit();
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    s.ev.failure = .{ .message = "no place" };
    try s.render(&out.writer, error.Starlark);
    try s.render(&out.writer, error.StepLimit);
    try s.render(&out.writer, error.MemoryLimit);
    try s.render(&out.writer, error.OutOfMemory);
    try t.expectEqualStrings(
        \\error: no place
        \\error: evaluation stopped: the step limit (7) was exceeded
        \\error: evaluation stopped: the memory limit (9 bytes) was exceeded
        \\error: out of memory
        \\
    , out.written());
}

test "rendering an error with a location stops with out of memory when its scratch allocation is refused" {
    var session: eval.module.Session = undefined;
    session.init(t.allocator, .{ .dialect = kit.Dialect.bzl });
    defer session.deinit();
    const err = if (session.run(.{ .path = "main.star", .text = "x = 1 // 0", .predeclared = eval.builtins.universe })) |_| unreachable else |e| e;
    var buf: [256]u8 = undefined;
    var w = std.Io.Writer.fixed(&buf);
    // Only the render's scratch arena allocates from the backing allocator now; the module's arena keeps its own.
    var failing = std.testing.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    const backing = session.backing;
    session.backing = failing.allocator();
    defer session.backing = backing;
    try t.expectError(error.OutOfMemory, session.render(&w, err));
    try t.expect(failing.has_induced_failure);
}
