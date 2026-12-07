//! Strings: `%` formatting, f-strings and `str.format` with their errors; the string methods are str_methods_test.zig's.

const kit = @import("testkit.zig");

test "% formats %s, %r, %d, %i, %x, %X, %o and %%, from a tuple or one value" {
    try kit.expectRuns(
        \\assert_eq("%s-%r" % ("a", "a"), "a-\"a\"")
        \\assert_eq("%d %i" % (3, -4), "3 -4")
        \\assert_eq("%d" % 3.9, "3")
        \\assert_eq("%d" % -3.9, "-3")
        \\assert_eq("%x %X %o" % (255, 255, 8), "ff FF 10")
        \\assert_eq("100%%" % (), "100%")
        \\assert_eq("%s" % [1], "[1]")
        \\assert_eq("%s" % ((1, 2),), "(1, 2)")
        \\assert_eq("no args" % (), "no args")
    );
    try kit.expectError("'%s %s' % (1,)", "not enough arguments for format string");
    try kit.expectError("'%s' % (1, 2)", "not all arguments converted during string formatting");
    try kit.expectError("'%' % ()", "incomplete format");
    try kit.expectError("'%q' % 1", "unsupported format character 'q'");
    try kit.expectError("'%d' % 'a'", "%d format requires integer: string");
    try kit.expectError("'%x' % None", "%x format requires integer: NoneType");
    try kit.expectError("'%d' % (1e400 - 1e400)", "cannot convert float NaN to integer");
}

test "% of an int conversion refuses NaN and an infinity, each with its own text" {
    try kit.expectError("'%d' % (1e400 - 1e400)", "cannot convert float NaN to integer");
    try kit.expectError("'%i' % (1e400 - 1e400)", "cannot convert float NaN to integer");
    try kit.expectError("'%x' % (1e400 - 1e400)", "cannot convert float NaN to integer");
    try kit.expectError("'%d' % 1e400", "cannot convert float infinity to integer");
    try kit.expectError("'%o' % -1e400", "cannot convert float infinity to integer");
}

test "f-strings and str.format: {} in order, {N} by position, !r and !s, doubled braces" {
    try kit.expectRuns(
        \\x = "a"
        \\y = [1]
        \\assert_eq(f"{x}-{y}", "a-[1]")
        \\assert_eq(f"{x!r}", "\"a\"")
        \\assert_eq(f"{x!s}", "a")
        \\assert_eq(f"{{}}{x}", "{}a")
        \\assert_eq(f"{1 + 2}", "3")
        \\assert_eq("{} {}".format(1, "b"), "1 b")
        \\assert_eq("{1}{0}{1}".format("a", "b"), "bab")
        \\assert_eq("{0!r}".format("q"), "\"q\"")
        \\assert_eq("{{{}}}".format(5), "{5}")
        \\assert_eq("plain".format(), "plain")
        \\assert_eq("}}{{".format(), "}{")
        \\assert_eq("{!s}{!r}".format("a", "b"), "a\"b\"")
        \\assert_eq("unused".format(1, 2, x = 3), "unused")
    );
}

test "str.format takes named fields from the keyword arguments" {
    try kit.expectRuns(
        \\assert_eq("a{x}b{y}c{}".format(1, x = 2, y = 3), "a2b3c1")
        \\assert_eq("a{x}b{{y}}c{}".format(1, x = 2), "a2b{y}c1")
        \\assert_eq("{x!r} {x}".format(x = "s"), "\"s\" s")
        \\assert_eq("{x}{x}".format(x = [1]), "[1][1]")
        \\assert_eq("{0}{x}{1}".format("a", "b", x = "n"), "anb")
    );
}

test "str.format refuses a format string it cannot read, with upstream's text" {
    try kit.expectError("'{'.format()", "Unmatched '{' in format string `{`");
    try kit.expectError("'a{b'.format()", "Unmatched '{' in format string `a{b`");
    try kit.expectError("'{a{'.format()", "Unmatched '{' in format string `{a{`");
    try kit.expectError("'{a!r'.format()", "Unmatched '{' in format string `{a!r`");
    try kit.expectError("'{a!rx}'.format()", "Unmatched '{' in format string `{a!rx}`");
    try kit.expectError("'}'.format()", "Standalone '}' in format string `}`");
    try kit.expectError("'a}b'.format()", "Standalone '}' in format string `a}b`");
    try kit.expectError("'{!}'.format()", "Missing conversion character in format string `{!}`");
    try kit.expectError("'{!q}'.format(0)", "Invalid conversion in format string `{!q}`");
    try kit.expectError("'{!'.format(0)", "Invalid conversion in format string `{!`");
}

test "str.format refuses a field it cannot fill, with upstream's text" {
    try kit.expectError("'{}'.format()", "Not enough parameters in format string");
    try kit.expectError("'{}{}'.format(1)", "Not enough parameters in format string");
    try kit.expectError("'{1}'.format(0)", "Index `1` is out of bound");
    try kit.expectError("'{x}'.format(0)", "Key `x` was not found");
    try kit.expectError("'{0x}'.format(0)", "Key `0x` was not found");
    try kit.expectError("'{}'.format(x = 1)", "Not enough parameters in format string");
    try kit.expectError("'{a.b}'.format(a = 1)", "Invalid character '.' inside replacement field");
    try kit.expectError("'{a[0]}'.format(a = 1)", "Invalid character '[' inside replacement field");
    try kit.expectError("'{a,b}'.format(a = 1)", "Invalid character ',' inside replacement field");
    try kit.expectError("'{a]}'.format(a = 1)", "Invalid character ']' inside replacement field");
    try kit.expectError(
        "'{99999999999999999999999999}'.format(1)",
        "Error parsing `99999999999999999999999999` as a format string index: number too large to fit in target type",
    );
}

test "str.format refuses to mix automatic and numbered fields, in either order" {
    const mixed = "Cannot mix manual field specification and automatic field numbering in format string";
    try kit.expectError("'{}{0}'.format(1)", mixed);
    try kit.expectError("'{0}{}'.format(1)", mixed);
    try kit.expectRuns(
        \\assert_eq("{0}{0}".format(1), "11")
        \\assert_eq("{}{x}".format(1, x = 2), "12")
    );
}

test "a format whose first output is `%%`, `%r`, a `%d` of a big float or `}}` runs, and stops with out of memory when that first write is refused" {
    // The sweep refuses each allocation in turn; here the first is the write that grows the empty output.
    try kit.expectRuns(
        \\assert_eq("%%" % (), "%")
        \\assert_eq("%r" % "a", "\"a\"")
        \\assert_eq("%d" % 1e30, "1000000000000000019884624838656")
        \\assert_eq("}}".format(), "}")
    );
}
