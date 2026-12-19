//! The tests of the `query_syntax` module, one file each for the grammar, the failure types, the signatures and the target literals. This
//! file tests the names query_syntax.zig re-exports.

const std = @import("std");
const query_syntax = @import("query_syntax.zig");
const t = std.testing;

test "query_syntax: the module names itself as modules.bzl lists it" {
    try t.expectEqualStrings("query_syntax", query_syntax.name());
}

test "query_syntax: the failure types are the ones failure.zig defines" {
    try t.expect(query_syntax.Failure == query_syntax.failure.Failure);
    try t.expect(query_syntax.Class == query_syntax.failure.Class);
    try t.expect(query_syntax.Span == query_syntax.failure.Span);
    try t.expect(query_syntax.Error == query_syntax.failure.Error);
    try t.expect(@TypeOf(query_syntax.syntax.parse) == @TypeOf(@import("syntax.zig").parse));
    try t.expect(@TypeOf(query_syntax.signatures.find) == @TypeOf(@import("signatures.zig").find));
    try t.expect(@TypeOf(query_syntax.literals.visit) == @TypeOf(@import("literals.zig").visit));
}

test {
    _ = @import("failure_test.zig");
    _ = @import("literals_test.zig");
    _ = @import("signatures_test.zig");
    _ = @import("syntax_test.zig");
}
