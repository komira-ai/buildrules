//! Strings: `%` formatting, f-strings and `str.format`, and the string and list methods this layer has (methods.zig); each with its
//! errors.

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
    try kit.expectError("'%d' % (1e400 - 1e400)", "cannot convert float nan to integer");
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
    );
    try kit.expectError("'{'.format()", "Unmatched '{' in format string `{`");
    try kit.expectError("'}'.format()", "Standalone '}' in format string `}`");
    try kit.expectError("'a}b'.format()", "Standalone '}' in format string `a}b`");
    try kit.expectError("'{}'.format()", "Not enough parameters in format string");
    try kit.expectError("'{1}'.format(0)", "Not enough parameters in format string");
    try kit.expectError("'{x}'.format(0)", "Invalid format string field `x`");
    try kit.expectError("'{!q}'.format(0)", "Invalid format string specifier `!q`");
    try kit.expectError("'{!rr}'.format(0)", "Invalid format string specifier `!rr`");
    try kit.expectError("'{}'.format(x = 1)", "format: unexpected keyword argument \"x\"");
}

test "str.count, str.elems, str.upper and str.splitlines" {
    try kit.expectRuns(
        \\assert_eq("banana".count("an"), 2)
        \\assert_eq("aaaa".count("aa"), 2)
        \\assert_eq("héllo".count(""), 6)
        \\assert_eq("abc".count("x"), 0)
        \\assert_eq("hé".elems(), ("h", "é"))
        \\assert_eq("".elems(), ())
        \\assert_eq("abc-é".upper(), "ABC-é")
        \\assert_eq("a\nb\r\nc\rd".splitlines(), ["a", "b", "c", "d"])
        \\assert_eq("a\nb\r\n".splitlines(True), ["a\n", "b\r\n"])
        \\assert_eq("a\n\nb".splitlines(keepends = False), ["a", "", "b"])
        \\assert_eq("x\r".splitlines(keepends = True), ["x\r"])
        \\assert_eq("".splitlines(), [])
    );
    try kit.expectError("'a'.count(1)", "count: for parameter sub: got int, want string");
    try kit.expectError("'a'.count()", "count: missing argument");
    try kit.expectError("'a'.elems(1)", "elems: got 1 arguments, want at most 0");
    try kit.expectError("'a'.upper(1)", "upper: got 1 arguments, want at most 0");
    try kit.expectError("'a'.splitlines(1)", "splitlines: for parameter keepends: got int, want bool");
    try kit.expectError("'a'.splitlines(True, False)", "splitlines: got 2 arguments, want at most 1");
    try kit.expectError("'a'.splitlines(other = True)", "splitlines: unexpected keyword argument \"other\"");
    try kit.expectError("'a'.splitlines(True, keepends = True)", "splitlines: unexpected keyword argument \"keepends\"");
}

test "list.append, list.clear and list.extend" {
    try kit.expectRuns(
        \\x = []
        \\x.append(1)
        \\x.extend((2, 3))
        \\x.extend(range(2))
        \\assert_eq(x, [1, 2, 3, 0, 1])
        \\assert_eq(x.append(4), None)
        \\x.clear()
        \\assert_eq(x, [])
        \\x.extend(x)
        \\assert_eq(x, [])
    );
    try kit.expectError("[].append()", "append: missing argument");
    try kit.expectError("[].clear(1)", "clear: got 1 arguments, want at most 0");
    try kit.expectError("[].extend(1)", "extend: got int, want iterable");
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
