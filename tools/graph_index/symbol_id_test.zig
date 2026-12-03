//! symbol ids (symbol_id.zig): how an id is written (package, namespaces from the source's name, the name escaped, the suffix of each kind) and which
//! lines are accepted as ids, each fault named.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const symbol_id = @import("symbol_id.zig");
const Kind = symbol_id.Kind;

fn built(c: *kit.Case, package: []const u8, source: []const u8, kind: Kind, name: []const u8) ![]const u8 {
    return symbol_id.build(c.a(), package, source, kind, name);
}

test "an id is scheme, manager, package, version and the descriptors of the source's path and the definition" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("buildrules . //graphstore:table . graphstore/table/init().", try built(&c, "//graphstore:table", "graphstore/table.zig", .function, "init"));
    try t.expectEqualStrings("buildrules . p . a/T#", try built(&c, "p", "a.rs", .type, "T"));
    try t.expectEqualStrings("buildrules . p . a/m/", try built(&c, "p", "a.rs", .module, "m"));
    try t.expectEqualStrings("buildrules . p . a/LIMIT.", try built(&c, "p", "a.rs", .term, "LIMIT"));
    try t.expectEqualStrings("buildrules . p . a/MAX!", try built(&c, "p", "a.h", .macro, "MAX"));
}

test "a space in the package is written twice and an empty package is a dot" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("buildrules . a  b  c . x/f().", try built(&c, "a b c", "x.zig", .function, "f"));
    try t.expectEqualStrings("buildrules . . . x/f().", try built(&c, "", "x.zig", .function, "f"));
}

test "a name is bare when it is letters, digits and _ + - $, and otherwise in backticks with a backtick doubled" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("buildrules . p . x/a+b-c$_9().", try built(&c, "p", "x.zig", .function, "a+b-c$_9"));
    try t.expectEqualStrings("buildrules . p . x/`with space`().", try built(&c, "p", "x.zig", .function, "with space"));
    try t.expectEqualStrings("buildrules . p . x/`a``b`().", try built(&c, "p", "x.zig", .function, "a`b"));
    try t.expectEqualStrings("buildrules . p . x/``().", try built(&c, "p", "x.zig", .function, ""));
    try t.expectEqualStrings("buildrules . p . x/`\xc3\xa9`().", try built(&c, "p", "x.zig", .function, "\xc3\xa9"));
}

test "only the extension of the last segment is dropped, and a dot that starts the name is kept" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("buildrules . p . `a.b`/`c.d`/f().", try built(&c, "p", "a.b/c.d.zig", .function, "f"));
    try t.expectEqualStrings("buildrules . p . `a.b`/Makefile/f().", try built(&c, "p", "a.b/Makefile", .function, "f"));
    try t.expectEqualStrings("buildrules . p . `.hidden`/f().", try built(&c, "p", ".hidden", .function, "f"));
    try t.expectEqualStrings("buildrules . p . d/`.hidden`/f().", try built(&c, "p", "d/.hidden", .function, "f"));
    try t.expectEqualStrings("buildrules . p . d/e/f().", try built(&c, "p", "d/e", .function, "f"));
}

test "every id the indexer writes is accepted" {
    var c = kit.Case.init();
    defer c.deinit();
    const kinds = [_]Kind{ .function, .type, .module, .term, .macro };
    const names = [_][]const u8{ "f", "with space", "a`b", "", "\xc3\xa9", "a+b" };
    const packages = [_][]const u8{ "p", "a b", "", "//x:y", "crates//a:b" };
    for (kinds) |kind| {
        for (names) |name| {
            for (packages) |package| {
                const id = try built(&c, package, "dir/file.ext", kind, name);
                try t.expectEqual(@as(?symbol_id.Fault, null), symbol_id.check(id));
            }
        }
    }
}

fn fault(text: []const u8) ?symbol_id.Fault {
    return symbol_id.check(text);
}

test "an id with another descriptor form is accepted" {
    try t.expectEqual(@as(?symbol_id.Fault, null), fault("scip-zig . pkg v1 a/B#c().d:e.f!"));
    try t.expectEqual(@as(?symbol_id.Fault, null), fault("s m a  b v x(y1).z(w).")); // a package with an escaped space
    try t.expectEqual(@as(?symbol_id.Fault, null), fault("s m p v `a``b`/"));
}

test "a line that is not an id says which part is wrong" {
    try t.expectEqual(symbol_id.Fault.scheme, fault("").?);
    try t.expectEqual(symbol_id.Fault.scheme, fault("buildrules").?);
    try t.expectEqual(symbol_id.Fault.scheme, fault(" . p . a/").?);
    try t.expectEqual(symbol_id.Fault.manager, fault("buildrules .").?);
    try t.expectEqual(symbol_id.Fault.manager, fault("buildrules  . p . a/").?);
    try t.expectEqual(symbol_id.Fault.package, fault("buildrules . ").?);
    try t.expectEqual(symbol_id.Fault.package, fault("buildrules . p").?);
    try t.expectEqual(symbol_id.Fault.package, fault("buildrules .  . a/").?);
    try t.expectEqual(symbol_id.Fault.version, fault("buildrules . p ").?);
    try t.expectEqual(symbol_id.Fault.version, fault("buildrules . p .").?);
    try t.expectEqual(symbol_id.Fault.descriptors, fault("buildrules . p . ").?);
    try t.expectEqual(symbol_id.Fault.descriptor_name, fault("buildrules . p . `abc").?);
    try t.expectEqual(symbol_id.Fault.descriptor_name, fault("buildrules . p . `a``").?);
    try t.expectEqual(symbol_id.Fault.descriptor_name, fault("buildrules . p . /").?);
    try t.expectEqual(symbol_id.Fault.descriptor_name, fault("buildrules . p . a/?").?);
    try t.expectEqual(symbol_id.Fault.descriptor_suffix, fault("buildrules . p . abc").?);
    try t.expectEqual(symbol_id.Fault.descriptor_suffix, fault("buildrules . p . `abc`").?);
    try t.expectEqual(symbol_id.Fault.descriptor_suffix, fault("buildrules . p . abc?").?);
    try t.expectEqual(symbol_id.Fault.descriptor_suffix, fault("buildrules . p . f(").?);
    try t.expectEqual(symbol_id.Fault.descriptor_suffix, fault("buildrules . p . f(x").?);
    try t.expectEqual(symbol_id.Fault.descriptor_suffix, fault("buildrules . p . f(x)").?);
    try t.expectEqual(symbol_id.Fault.descriptor_suffix, fault("buildrules . p . f(x)!").?);
    try t.expectEqual(symbol_id.Fault.descriptor_suffix, fault("buildrules . p . f(x?).").?);
}
