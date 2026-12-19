//! signatures.zig: the table of function signatures and the argument types it names.

const std = @import("std");
const signatures = @import("signatures.zig");
const t = std.testing;

test "signatures: Buck2's text of each argument type" {
    try t.expectEqualStrings("*string*", signatures.ArgType.string.text());
    try t.expectEqualStrings("*integer*", signatures.ArgType.integer.text());
    try t.expectEqualStrings("*target expression*", signatures.ArgType.targets.text());
    try t.expectEqualStrings("*file expression*", signatures.ArgType.files.text());
    try t.expectEqualStrings("*target or file expression*", signatures.ArgType.set.text());
    try t.expectEqualStrings("*query expression*", signatures.ArgType.query.text());
}

test "signatures: only the target set and the target-or-file set types take target literals" {
    try t.expect(signatures.ArgType.targets.takesTargets());
    try t.expect(signatures.ArgType.set.takesTargets());
    try t.expect(!signatures.ArgType.string.takesTargets());
    try t.expect(!signatures.ArgType.integer.takesTargets());
    try t.expect(!signatures.ArgType.files.takesTargets());
    try t.expect(!signatures.ArgType.query.takesTargets());
}

test "signatures: find answers the signature of a name, and null for a name no function has" {
    const deps = signatures.find("deps").?;
    try t.expectEqualStrings("deps", deps.name);
    try t.expectEqual(@as(usize, 3), deps.args.len);
    try t.expectEqualStrings("targets", deps.args[0].name);
    try t.expectEqual(signatures.ArgType.targets, deps.args[0].type);
    try t.expect(!deps.args[0].optional);
    try t.expectEqualStrings("depth", deps.args[1].name);
    try t.expect(deps.args[1].optional);
    try t.expectEqual(signatures.ArgType.query, deps.args[2].type);
    try t.expectEqual(@as(usize, 0), signatures.find("first_order_deps").?.args.len);
    try t.expectEqual(@as(?*const signatures.Signature, null), signatures.find("classpath"));
    try t.expectEqual(@as(?*const signatures.Signature, null), signatures.find(""));
}

test "signatures: the table lists each name once, in order, and an optional argument is never followed by a required one" {
    for (signatures.table[1..], 0..) |s, i| {
        try t.expect(std.mem.lessThan(u8, signatures.table[i].name, s.name));
    }
    for (signatures.table) |s| {
        var optional = false;
        for (s.args) |arg| {
            if (optional) try t.expect(arg.optional);
            optional = arg.optional;
        }
    }
}
