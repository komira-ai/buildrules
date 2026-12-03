//! The dialects: the values Buck2 gives each (facebook/buck2 app/buck2_interpreter/src/file_type.rs at commit
//! 1eceadf9783cbcce2b2e08f6a5e878e3f0cc30a1, starlark-rust's `Dialect::Standard` for the fields it leaves), the names `--dialect`
//! takes, and that the lexer takes no dialect: with `enable_f_strings` off an f-string is still lexed to f-string tokens, as in
//! starlark-rust, whose parser then refuses it ("Your Starlark dialect must enable f-strings to use them"; fstring_goldens_unit). The
//! parser's dialect gates are gates_unit's.

const std = @import("std");
const kit = @import("testkit.zig");
const syntax = @import("starlark_syntax");
const Dialect = syntax.dialect.Dialect;

test "bzl is file_type.rs's bzl_dialect (and bxl_dialect)" {
    try std.testing.expectEqualDeep(Dialect{
        .enable_def = true,
        .enable_lambda = true,
        .enable_load = true,
        .enable_keyword_only_arguments = true,
        .enable_positional_only_arguments = false,
        .enable_types = .enable,
        .enable_load_reexport = false,
        .enable_top_level_stmt = true,
        .enable_f_strings = true,
    }, Dialect.bzl);
}

test "buck is file_type.rs's buck_dialect (and package_dialect)" {
    try std.testing.expectEqualDeep(Dialect{
        .enable_def = false,
        .enable_lambda = true,
        .enable_load = true,
        .enable_keyword_only_arguments = false,
        .enable_positional_only_arguments = false,
        .enable_types = .disable,
        .enable_load_reexport = false,
        .enable_top_level_stmt = false,
        .enable_f_strings = true,
    }, Dialect.buck);
}

test "standard is starlark-rust's Dialect::Standard, f-strings off" {
    try std.testing.expectEqualDeep(Dialect{
        .enable_def = true,
        .enable_lambda = true,
        .enable_load = true,
        .enable_keyword_only_arguments = false,
        .enable_positional_only_arguments = false,
        .enable_types = .disable,
        .enable_load_reexport = true,
        .enable_top_level_stmt = false,
        .enable_f_strings = false,
    }, Dialect.standard);
}

test "all_options is starlark-rust's Dialect::AllOptionsInternal: every option on, types enable" {
    try std.testing.expectEqualDeep(Dialect{
        .enable_def = true,
        .enable_lambda = true,
        .enable_load = true,
        .enable_keyword_only_arguments = true,
        .enable_positional_only_arguments = true,
        .enable_types = .enable,
        .enable_load_reexport = true,
        .enable_top_level_stmt = true,
        .enable_f_strings = true,
    }, Dialect.all_options);
}

test "--dialect takes standard, bzl and buck, and no other name" {
    try std.testing.expectEqualDeep(Dialect.standard, Dialect.byName("standard").?);
    try std.testing.expectEqualDeep(Dialect.bzl, Dialect.byName("bzl").?);
    try std.testing.expectEqualDeep(Dialect.buck, Dialect.byName("buck").?);
    try std.testing.expectEqual(@as(?Dialect, null), Dialect.byName("bxl"));
    try std.testing.expectEqual(@as(?Dialect, null), Dialect.byName(""));
}

test "with f-strings off, an f-string is still lexed to f-string tokens" {
    try std.testing.expect(!Dialect.standard.enable_f_strings);
    // The lexer takes no dialect, as upstream's ignores the one it is given: the same tokens in every dialect.
    try kit.expectLexed("f'{foo}'",
        \\f-string start                 # f'
        \\f-string expression start '{'  # {
        \\identifier 'foo'               # foo
        \\f-string expression end '}'    # }
        \\f-string end                   # '
        \\new line                       #
        \\
    );
}
