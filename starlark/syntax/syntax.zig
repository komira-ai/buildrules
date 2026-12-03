//! starlark_syntax: the syntax of the Zig port of Buck2's Starlark interpreter (starlark/README.md): the dialects, the lexer, the token
//! listing of the lexer goldens, the parser and its tree, and errors rendered with their source line as starlark-rust renders them.

pub const dialect = @import("dialect.zig");
pub const token = @import("token.zig");
pub const lexer = @import("lexer.zig");
pub const listing = @import("listing.zig");
pub const diagnostic = @import("diagnostic.zig");
pub const ast = @import("ast.zig");
pub const parser = @import("parser.zig");
pub const validate = @import("validate.zig");
