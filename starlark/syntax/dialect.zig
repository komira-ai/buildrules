//! The Starlark dialects Buck2 reads, as one struct with the field names of starlark-rust's `Dialect`
//! (starlark_syntax/src/dialect.rs) and the values Buck2 gives them.
//!
//! The values are read from facebook/buck2 app/buck2_interpreter/src/file_type.rs at commit
//! 1eceadf9783cbcce2b2e08f6a5e878e3f0cc30a1 (`StarlarkFileType::dialect`): `.bzl` and `.bxl` files get `bzl`, BUCK and PACKAGE files
//! get `buck`, JSON and TOML files get `standard` (`Dialect::Standard`). Fields that file sets nothing for keep `Dialect::Standard`'s value
//! (`..Dialect::Standard`). `enable_f_strings` is `buck2_core::is_open_source()` there, true in the open-source Buck2 this port follows.
//! `enable_types` of `bzl` is `enable` (`parse_only` when Buck2 runs with Starlark types disabled, a mode this port does not have).
//!
//! The lexer reads no field: starlark-rust's lexer takes the dialect and ignores it (`_dialect` in `Lexer::new`), and the parser
//! (parser.zig, validate.zig) is what refuses a construct a dialect leaves out (an f-string with `enable_f_strings` false is lexed, then
//! refused by the parser). `enable_load_reexport` is read by neither: it is the resolver's.

const std = @import("std");

/// How type annotations are treated (starlark-rust's `DialectTypes`).
pub const DialectTypes = enum {
    /// Type annotations are a parse error.
    disable,
    /// Type annotations are parsed and not checked.
    parse_only,
    /// Type annotations are parsed and checked at run time.
    enable,
};

pub const Dialect = struct {
    enable_def: bool,
    enable_lambda: bool,
    enable_load: bool,
    enable_keyword_only_arguments: bool,
    enable_positional_only_arguments: bool,
    enable_types: DialectTypes,
    enable_load_reexport: bool,
    enable_top_level_stmt: bool,
    enable_f_strings: bool,

    /// starlark-rust's `Dialect::Standard`: JSON and TOML files in Buck2.
    pub const standard: Dialect = .{
        .enable_def = true,
        .enable_lambda = true,
        .enable_load = true,
        .enable_keyword_only_arguments = false,
        .enable_positional_only_arguments = false,
        .enable_types = .disable,
        .enable_load_reexport = true,
        .enable_top_level_stmt = false,
        .enable_f_strings = false,
    };

    /// `.bzl` and `.bxl` files.
    pub const bzl: Dialect = .{
        .enable_def = true,
        .enable_lambda = true,
        .enable_load = true,
        .enable_keyword_only_arguments = true,
        .enable_positional_only_arguments = false,
        .enable_types = .enable,
        .enable_load_reexport = false,
        .enable_top_level_stmt = true,
        .enable_f_strings = true,
    };

    /// BUCK files (this repository's RULES files) and PACKAGE files.
    pub const buck: Dialect = .{
        .enable_def = false,
        .enable_lambda = true,
        .enable_load = true,
        .enable_keyword_only_arguments = false,
        .enable_positional_only_arguments = false,
        .enable_types = .disable,
        .enable_load_reexport = false,
        .enable_top_level_stmt = false,
        .enable_f_strings = true,
    };

    /// starlark-rust's `Dialect::AllOptionsInternal`: every option on, types `enable`. Not a dialect of Buck2's: the dialect of
    /// starlark-rust's grammar, def and f-string tests, so of their goldens here.
    pub const all_options: Dialect = .{
        .enable_def = true,
        .enable_lambda = true,
        .enable_load = true,
        .enable_keyword_only_arguments = true,
        .enable_positional_only_arguments = true,
        .enable_types = .enable,
        .enable_load_reexport = true,
        .enable_top_level_stmt = true,
        .enable_f_strings = true,
    };

    /// The dialect of a `--dialect` argument: `standard`, `bzl` or `buck`; null for any other name.
    pub fn byName(name: []const u8) ?Dialect {
        if (std.mem.eql(u8, name, "standard")) return standard;
        if (std.mem.eql(u8, name, "bzl")) return bzl;
        if (std.mem.eql(u8, name, "buck")) return buck;
        return null;
    }
};
