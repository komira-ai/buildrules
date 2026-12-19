//! The `query_syntax` module of the build engine (engine/README.md): the grammar of Buck2's query language, the signatures of its
//! functions and the target literals of a query, which the modules that coerce a query (attrs), configure it (config) and evaluate it
//! (query) all read.
//!
//! - failure.zig: `Failure`, its `Class` and `Span`, and `fail`, which a parse, a check and an evaluation fill.
//! - syntax.zig: the grammar, read into an `Expr` with the span of every expression.
//! - signatures.zig: each function's name and the name and type of each argument.
//! - literals.zig: the target literals of a parsed query with their byte ranges, as `buck2 cquery` and `attrs.query()` read them.
//!
//! Upstream: the grammar, the signatures and the literal visit are those of facebook/buck2 at the commit engine/query/query.zig names
//! (app/buck2_query_parser, app/buck2_query).

pub const failure = @import("failure.zig");
pub const syntax = @import("syntax.zig");
pub const signatures = @import("signatures.zig");
pub const literals = @import("literals.zig");

pub const Failure = failure.Failure;
pub const Class = failure.Class;
pub const Span = failure.Span;
pub const Error = failure.Error;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "query_syntax";
}
