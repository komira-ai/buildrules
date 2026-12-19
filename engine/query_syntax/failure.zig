//! What a query fails with: the `Failure` a parse, a check or an evaluation fills, with the `Class` a caller matches on and the `Span` of
//! the expression it is about. Buck2's error chain is kept as the strings the messages are.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// The span of a query a failure points at: byte offsets, `end` excluded.
pub const Span = struct { start: usize, end: usize };

/// What a query failed on. A caller matches on the class, never on the text.
pub const Class = enum {
    /// The query is not of the grammar (syntax.zig).
    syntax,
    /// A function no table names (Buck2's `UnknownFunction`).
    unknown_function,
    /// Too many or too few arguments, or None where an argument does not take it.
    arguments,
    /// A value of another type than the function, the operator or the result takes.
    type,
    /// A package or target the graph does not hold (`targets_in_buildfile` skips a file whose package is missing).
    missing,
    /// A function Buck2 does not implement (`labels`), or one that needs what a `GraphView` does not give (the load graph of
    /// `allbuildfiles` and `rbuildfiles`), or a filter function outside the expression of `deps`, `rdeps`, `allpaths` or `somepath`.
    unsupported,
    /// A target pattern or a file literal that does not parse.
    literal,
    /// A regular expression that does not parse, uses a form engine/regex does not match, or meets text it cannot match the way Rust does.
    regex,
    /// The graph refused: what an implementation of `GraphView` fails on.
    graph,
    /// An attribute value an output format cannot write (a dict with a key that is not a string, in JSON).
    output,
};

/// A failure: its class and Buck2's error chain, the outermost context first and the cause last, each as Buck2 writes it. The chain of
/// a query error ends `<message>:` and the two lines that point at the expression it is about; each expression around it adds an
/// `Error evaluating expression:` with its own two lines.
pub const Failure = struct {
    class: Class = .graph,
    chain: []const []const u8 = &.{},
    /// The span of the expression the cause is about, when it is about one.
    span: ?Span = null,
};

pub const Error = error{ OutOfMemory, QueryFailed };

/// Fills `failure` with `class` and the one message `parts` concatenate, and answers `error.QueryFailed`. The evaluator adds the
/// expressions around it.
pub fn fail(a: Allocator, failure: *Failure, class: Class, parts: []const []const u8) Error {
    const message = std.mem.concat(a, u8, parts) catch return error.OutOfMemory;
    const chain = a.alloc([]const u8, 1) catch return error.OutOfMemory;
    chain[0] = message;
    failure.* = .{ .class = class, .chain = chain };
    return error.QueryFailed;
}
