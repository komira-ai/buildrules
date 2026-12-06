//! The methods of strings, each with its arguments and its errors (str_methods.zig); the cases of starlark-rust's `methods.rs` tests are
//! among them.

const kit = @import("testkit.zig");

test "upper and lower map ASCII, Latin, Greek, Cyrillic, Armenian and fullwidth letters, and leave other characters as they are" {
    try kit.expectRuns(
        \\assert_eq("abc-é".upper(), "ABC-É")
        \\assert_eq("ABC-É".lower(), "abc-é")
        \\assert_eq("ÿ".upper(), "Ÿ")
        \\assert_eq("Ÿ".lower(), "ÿ")
        \\assert_eq("ĀĂ".lower(), "āă")
        \\assert_eq("ŹŻ".lower(), "źż")
        \\assert_eq("αβγ ςσ".upper(), "ΑΒΓ ΣΣ")
        \\assert_eq("ΆΈΌΏ".lower(), "άέόώ")
        \\assert_eq("привет ё".upper(), "ПРИВЕТ Ё")
        \\assert_eq("ПРИВЕТ Ё".lower(), "привет ё")
        \\assert_eq("աբգ".upper(), "ԱԲԳ")
        \\assert_eq("ａｂ".upper(), "ＡＢ")
        \\assert_eq("ḁẠ".lower(), "ḁạ")
        \\assert_eq("世界😀".upper(), "世界😀")
        \\assert_eq("世界😀".lower(), "世界😀")
        \\assert_eq("".upper(), "")
    );
}

test "upper and lower follow the special mappings: ß, µ, ſ, ı, the digraphs, the dotted capital I and the final sigma" {
    try kit.expectRuns(
        \\assert_eq("straße".upper(), "STRASSE")
        \\assert_eq("µ".upper(), "Μ")
        \\assert_eq("ſ".upper(), "S")
        \\assert_eq("ı".upper(), "I")
        \\assert_eq("ǆ".upper(), "Ǆ")
        \\assert_eq("ǅ".upper(), "Ǆ")
        \\assert_eq("ǅ".lower(), "ǆ")
        \\assert_eq("Ǆ".lower(), "ǆ")
        \\assert_eq("İ".lower(), "i" + chr(0x307))
        \\assert_eq("ΑΣ".lower(), "ας")
        \\assert_eq("ΑΣΑ".lower(), "ασα")
        \\assert_eq("Σ".lower(), "σ")
        \\assert_eq("ΣΑ".lower(), "σα")
        \\assert_eq("ΑΣ ".lower(), "ας ")
    );
}

test "capitalize and title change the case of the first letter of each word, as upstream does" {
    try kit.expectRuns(
        \\assert_eq("hello, world!".capitalize(), "Hello, world!")
        \\assert_eq("Hello, World!".capitalize(), "Hello, world!")
        \\assert_eq("".capitalize(), "")
        \\assert_eq("éCOLE".capitalize(), "École")
        \\assert_eq("ßa".capitalize(), "SSa")
        \\assert_eq("中a".title(), "中A")
        \\assert_eq("a中b".title(), "A中B")
        \\assert_eq("hello 世界world".title(), "Hello 世界World")
        \\assert_eq("they're 3rd_party".title(), "They'Re 3Rd_Party")
        \\assert_eq("".title(), "")
        \\assert_eq("hello 世界world".title().istitle(), True)
    );
}

test "isalpha, isalnum, isdigit and isspace need a character and accept letters, numbers and whitespace of any script" {
    try kit.expectRuns(
        \\assert_eq("abcÉ".isalpha(), True)
        \\assert_eq("中文カ한글שלוםبก".isalpha(), True)
        \\assert_eq("a1".isalpha(), False)
        \\assert_eq("".isalpha(), False)
        \\assert_eq("a1½".isalnum(), True)
        \\assert_eq("a!".isalnum(), False)
        \\assert_eq("".isalnum(), False)
        \\assert_eq("0123".isdigit(), True)
        \\assert_eq("²٣½".isdigit(), True)
        \\assert_eq("1a".isdigit(), False)
        \\assert_eq("".isdigit(), False)
        \\assert_eq(" \t\n".isspace(), True)
        \\assert_eq((chr(0x2003) + chr(0x3000)).isspace(), True)
        \\assert_eq(" a".isspace(), False)
        \\assert_eq("".isspace(), False)
    );
}

test "islower, isupper and istitle ignore uncased characters and need a cased one" {
    try kit.expectRuns(
        \\assert_eq("abc1 ".islower(), True)
        \\assert_eq("aBc".islower(), False)
        \\assert_eq("ß".islower(), True)
        \\assert_eq("a中".islower(), True)
        \\assert_eq("aǅ".islower(), False)
        \\assert_eq("中".islower(), False)
        \\assert_eq("".islower(), False)
        \\assert_eq("ABC1 ".isupper(), True)
        \\assert_eq("AbC".isupper(), False)
        \\assert_eq("İ".isupper(), True)
        \\assert_eq("A中".isupper(), True)
        \\assert_eq("Aǅ".isupper(), False)
        \\assert_eq("中".isupper(), False)
        \\assert_eq("".isupper(), False)
        \\assert_eq("Hello World".istitle(), True)
        \\assert_eq("Hello world".istitle(), False)
        \\assert_eq("hello".istitle(), False)
        \\assert_eq("HELLO".istitle(), False)
        \\assert_eq("中".istitle(), False)
        \\assert_eq("中A".istitle(), True)
        \\assert_eq("ǅa".istitle(), True)
        \\assert_eq("".istitle(), False)
    );
}

test "a method without parameters refuses an argument, by position or by name" {
    try kit.expectError("'a'.upper(1)", "upper: got 1 arguments, want at most 0");
    try kit.expectError("'a'.isalpha(1)", "isalpha: got 1 arguments, want at most 0");
    try kit.expectError("'a'.elems(1)", "elems: got 1 arguments, want at most 0");
    try kit.expectError("'a'.codepoints(1)", "codepoints: got 1 arguments, want at most 0");
    try kit.expectError("'a'.title(x = 1)", "title: unexpected keyword argument \"x\"");
}

test "each method made from a shared template refuses each wrong argument under its own name, and strips under its own sides" {
    inline for (.{ "capitalize", "isalnum", "isalpha", "isdigit", "islower", "isspace", "istitle", "isupper", "lower", "title", "upper" }) |name| {
        try kit.expectError("'a'." ++ name ++ "(1)", name ++ ": got 1 arguments, want at most 0");
    }
    inline for (.{ "find", "index", "rfind", "rindex" }) |name| {
        try kit.expectError("'a'." ++ name ++ "(1)", name ++ ": for parameter needle: got int, want string");
    }
    inline for (.{ .{ "startswith", "prefix" }, .{ "endswith", "suffix" } }) |c| {
        const name, const param = c;
        try kit.expectError("'a'." ++ name ++ "()", name ++ ": missing argument for " ++ param);
        try kit.expectError("'a'." ++ name ++ "(1)", name ++ ": for parameter " ++ param ++ ": got int, want string or tuple of string");
        try kit.expectError("'a'." ++ name ++ "(('a', 1))", name ++ ": for parameter " ++ param ++ ": got tuple, want string or tuple of string");
        try kit.expectError("'a'." ++ name ++ "('a', 'x')", name ++ ": for parameter start: got string, want int");
        try kit.expectError("'a'." ++ name ++ "('a', 0, 'x')", name ++ ": for parameter end: got string, want int");
    }
    inline for (.{ .{ "removeprefix", "prefix" }, .{ "removesuffix", "suffix" } }) |c| {
        const name, const param = c;
        try kit.expectError("'a'." ++ name ++ "()", name ++ ": missing argument for " ++ param);
        try kit.expectError("'a'." ++ name ++ "(1)", name ++ ": for parameter " ++ param ++ ": got int, want string");
    }
    inline for (.{ "rsplit", "split" }) |name| {
        try kit.expectError("'a'." ++ name ++ "(',', 1, 2)", name ++ ": got 3 arguments, want at most 2");
        try kit.expectError("'a'." ++ name ++ "(1)", name ++ ": for parameter sep: got int, want string");
        try kit.expectError("'a'." ++ name ++ "(',', 'x')", name ++ ": for parameter maxsplit: got string, want int");
    }
    inline for (.{ "lstrip", "rstrip", "strip" }) |name| {
        try kit.expectError("'a'." ++ name ++ "('a', 'b')", name ++ ": got 2 arguments, want at most 1");
        try kit.expectError("'a'." ++ name ++ "(1)", name ++ ": for parameter chars: got int, want string");
    }
    try kit.expectRuns(
        \\assert_eq(" a ".lstrip(), "a ")
        \\assert_eq(" a ".rstrip(), " a")
        \\assert_eq(" a ".strip(), "a")
        \\assert_eq("xax".lstrip("x"), "ax")
        \\assert_eq("xax".rstrip("x"), "xa")
        \\assert_eq("xax".strip("x"), "a")
    );
}

test "elems gives the characters and codepoints the code points, by character and not by byte" {
    try kit.expectRuns(
        \\assert_eq(list("Hello, 世界".elems()), ["H", "e", "l", "l", "o", ",", " ", "世", "界"])
        \\assert_eq(list("Hello, 世界".codepoints()), [72, 101, 108, 108, 111, 44, 32, 19990, 30028])
        \\assert_eq(list("é😀".codepoints()), [233, 128512])
        \\assert_eq(list("".elems()), [])
        \\assert_eq(list("".codepoints()), [])
    );
}

test "find, rfind, index and rindex give the character index of the first or last occurrence in the range" {
    try kit.expectRuns(
        \\assert_eq("bonbon".find("on"), 1)
        \\assert_eq("bonbon".find("on", 2), 4)
        \\assert_eq("bonbon".find("on", 2, 5), -1)
        \\assert_eq("bonbon".rfind("on"), 4)
        \\assert_eq("bonbon".rfind("on", 0, 5), 1)
        \\assert_eq("bonbon".index("on"), 1)
        \\assert_eq("bonbon".rindex("on"), 4)
        \\assert_eq("Троянская война окончена".find("война"), 10)
        \\assert_eq("héllo".find("l"), 2)
        \\assert_eq("héllo".rfind("l"), 3)
        \\assert_eq("héllo".find("o", -2), 4)
        \\assert_eq("hello".rfind("l", 0, 3), 2)
        \\assert_eq("hello".rfind("l", -3), 3)
        \\assert_eq("abc".find("c", 0, 10), 2)
        \\assert_eq("abc".find("c", None, 10), 2)
        \\assert_eq("abc".find("a", None, None), 0)
        \\assert_eq("abc".find("x"), -1)
        \\assert_eq("abc".rfind("x"), -1)
        \\assert_eq("abc".rfind("a", 5), -1)
    );
}

test "a range with a start past the end or past the string finds nothing, and one clamped from the left finds the empty needle" {
    try kit.expectRuns(
        \\assert_eq("abc".find("", 3), 3)
        \\assert_eq("abc".find("", 4), -1)
        \\assert_eq("abc".find("", 2, 1), -1)
        \\assert_eq("abc".find("", -4, -5), 0)
        \\assert_eq("abc".rfind("", -4, -5), 0)
        \\assert_eq("abc".index("", -3, -4), 0)
        \\assert_eq("abc".find("", -1, -2), -1)
        \\assert_eq("abc".find("c", -1, -2), -1)
        \\assert_eq("abc".find("a", 10, -1), -1)
        \\assert_eq("abc".find("c", -1), 2)
        \\assert_eq("abc".find("a", None, -1), 0)
    );
}

test "index and rindex fail with the needle and the string when there is no occurrence" {
    try kit.expectError("'bonbon'.index('on', 2, 5)", "Substring 'on' not found in 'bonbon'");
    try kit.expectError("'bonbon'.rindex('on', 2, 5)", "Substring 'on' not found in 'bonbon'");
    try kit.expectError("'abc'.index('x')", "Substring 'x' not found in 'abc'");
    try kit.expectError("'abc'.index('c', 5)", "Substring 'c' not found in 'abc'");
    try kit.expectError("'abc'.rindex('c', 5)", "Substring 'c' not found in 'abc'");
}

test "the search methods refuse a needle that is not a string, a range that is not an int and a bound past 32 bits" {
    try kit.expectError("'a'.find(1)", "find: for parameter needle: got int, want string");
    try kit.expectError("'a'.find()", "find: missing argument for needle");
    try kit.expectError("'a'.find('a', 'x')", "find: for parameter start: got string, want int");
    try kit.expectError("'a'.rfind('a', 0, 1.5)", "rfind: for parameter end: got float, want int");
    try kit.expectError("'a'.find('a', 1 << 40)", "Integer value is too big to fit in i32: 1099511627776");
    try kit.expectError("'a'.find('a', -(1 << 40))", "Integer value is too big to fit in i32: -1099511627776");
    try kit.expectError("'a'.find('a', 1 << 70)", "Integer value is too big to fit in i32: 1180591620717411303424");
    try kit.expectError("'a'.find('a', 0, 1, 2)", "find: got 4 arguments, want at most 3");
    try kit.expectError("'a'.find('a', start = 1)", "find: unexpected keyword argument \"start\"");
    try kit.expectError("'a'.index(1)", "index: for parameter needle: got int, want string");
}

test "count does not count overlaps, counts the empty needle at every boundary and takes a range" {
    try kit.expectRuns(
        \\assert_eq("banana".count("an"), 2)
        \\assert_eq("aaaa".count("aa"), 2)
        \\assert_eq("abababa".count("aba"), 2)
        \\assert_eq("héllo".count(""), 6)
        \\assert_eq("abc".count("x"), 0)
        \\assert_eq("hello, world!".count("o"), 2)
        \\assert_eq("hello, world!".count("o", 7, 12), 1)
        \\assert_eq("abc".count("a", None, None), 1)
        \\assert_eq("abc".count("c", None, 2), 0)
        \\assert_eq("abc".count("a", 10, -10), 0)
        \\assert_eq("abc".count("", -4, -5), 1)
        \\assert_eq("abc".count("", 5), 0)
    );
    try kit.expectError("'a'.count(1)", "count: for parameter needle: got int, want string");
    try kit.expectError("'a'.count()", "count: missing argument for needle");
}

test "startswith and endswith take a string or a tuple of strings and a range" {
    try kit.expectRuns(
        \\assert_eq("//foo".startswith("//", 0, 2), True)
        \\assert_eq("//foo".startswith("foo", 2), True)
        \\assert_eq("hello".startswith("ell", 1, 4), True)
        \\assert_eq("hello".startswith("ell", 2, 4), False)
        \\assert_eq("hello".startswith("hel", -5), True)
        \\assert_eq("hello".startswith(("he", "wo"), 0, 3), True)
        \\assert_eq("hello".startswith(("x", "y")), False)
        \\assert_eq("hello".startswith(()), False)
        \\assert_eq("abc".startswith("a", 5), False)
        \\assert_eq("abc".startswith("", -4, -5), True)
        \\assert_eq("filename.sky".endswith(".sky"), True)
        \\assert_eq("hello".endswith("ell", 0, 4), True)
        \\assert_eq("hello".endswith("lo", 3), True)
        \\assert_eq("hello".endswith("llo", 0, -1), False)
        \\assert_eq("hello".endswith(("lo", "la"), 3), True)
        \\assert_eq("abc".endswith("", -4, -5), True)
        \\assert_eq("abc".endswith("c", 5), False)
    );
    try kit.expectError("'a'.startswith(1)", "startswith: for parameter prefix: got int, want string or tuple of string");
    try kit.expectError("'a'.startswith(('a', 1))", "startswith: for parameter prefix: got tuple, want string or tuple of string");
    try kit.expectError("'a'.endswith(1)", "endswith: for parameter suffix: got int, want string or tuple of string");
    try kit.expectError("'a'.startswith()", "startswith: missing argument for prefix");
    try kit.expectError("'a'.startswith('a', 'x')", "startswith: for parameter start: got string, want int");
    try kit.expectError("'a'.endswith('a', 0, 'x')", "endswith: for parameter end: got string, want int");
}

test "join puts the string between the strings of an iterable" {
    try kit.expectRuns(
        \\assert_eq("-".join(["abcdef", "g", "", "hi"]), "abcdef-g--hi")
        \\assert_eq("-".join(["", "g", "abcdef"]), "-g-abcdef")
        \\assert_eq("-".join([]), "")
        \\assert_eq("-".join(["a"]), "a")
        \\assert_eq(",".join(("a", "b")), "a,b")
        \\assert_eq(",".join({"a": 1, "b": 2}), "a,b")
        \\assert_eq("".join(["x" * 1000, "", "y"]), "x" * 1000 + "y")
    );
    try kit.expectError("'-'.join(['a', 'b', 1])", "join: for parameter to_join: got int, want string");
    try kit.expectError("'-'.join(1)", "join: got int, want iterable");
    try kit.expectError("'-'.join('abc')", "join: got string, want iterable");
    try kit.expectError("'-'.join()", "join: missing argument for to_join");
    try kit.expectError("'-'.join(to_join = [])", "join: unexpected keyword argument \"to_join\"");
}

test "strip, lstrip and rstrip remove whitespace or the characters given, by character" {
    try kit.expectRuns(
        \\assert_eq("  ab\t\n".strip(), "ab")
        \\assert_eq("  ab ".lstrip(), "ab ")
        \\assert_eq("  ab ".rstrip(), "  ab")
        \\assert_eq("xxabxx".strip("x"), "ab")
        \\assert_eq("xxabxx".lstrip("x"), "abxx")
        \\assert_eq("xxabxx".rstrip("x"), "xxab")
        \\assert_eq("\x00\x7fab\x7f\x00".strip("\x7f\x00"), "ab")
        \\assert_eq("éaĩbéĩ".strip("ĩéĩé"), "aĩb")
        \\assert_eq("éaĩbéĩ".lstrip("ĩéĩé"), "aĩbéĩ")
        \\assert_eq("éaĩbéĩ".rstrip("ĩéĩé"), "éaĩb")
        \\assert_eq("x!éx".strip("é!x"), "")
        \\assert_eq("abc".strip(""), "abc")
        \\assert_eq("".strip("abc"), "")
        \\assert_eq("".strip(), "")
        \\assert_eq("   ".strip(), "")
        \\assert_eq("   ".rstrip(), "")
        \\assert_eq((chr(0x2003) + "a" + chr(0x2003)).strip(), "a")
        \\assert_eq(("é" * 5).strip("ĩ" * 3 + "é"), "")
    );
    try kit.expectError("'a'.strip(1)", "strip: for parameter chars: got int, want string");
    try kit.expectError("'a'.lstrip(None)", "lstrip: for parameter chars: got NoneType, want string");
    try kit.expectError("'a'.rstrip(chars = 'a')", "rstrip: unexpected keyword argument \"chars\"");
}

test "partition and rpartition cut at the first or last needle and refuse the empty one" {
    try kit.expectRuns(
        \\assert_eq("a,b,c".partition(","), ("a", ",", "b,c"))
        \\assert_eq("abc".partition(","), ("abc", "", ""))
        \\assert_eq("a,b,c".rpartition(","), ("a,b", ",", "c"))
        \\assert_eq("abc".rpartition(","), ("", "", "abc"))
        \\assert_eq("héllo".partition("é"), ("h", "é", "llo"))
    );
    try kit.expectError("'abc'.partition('')", "Empty separator cannot be used for partitioning");
    try kit.expectError("'abc'.rpartition('')", "Empty separator cannot be used for partitioning");
    try kit.expectError("'a'.partition(1)", "partition: for parameter needle: got int, want string");
    try kit.expectError("'a'.rpartition(1)", "rpartition: for parameter needle: got int, want string");
    try kit.expectError("'a'.partition()", "partition: missing argument for needle");
}

test "replace replaces the first count occurrences or all, and the empty string matches at each boundary" {
    try kit.expectRuns(
        \\assert_eq(("ababab"[2:]).replace("b", "c"), "acac")
        \\assert_eq("banana".replace("a", "o"), "bonono")
        \\assert_eq("banana".replace("a", "o", 2), "bonona")
        \\assert_eq("banana".replace("a", "o", 0), "banana")
        \\assert_eq("banana".replace("a", "o", -1), "bonono")
        \\assert_eq("ab".replace("", "-"), "-a-b-")
        \\assert_eq("héé".replace("", "-"), "-h-é-é-")
        \\assert_eq("ab".replace("", "-", 2), "-a-b")
        \\assert_eq("".replace("", "x"), "x")
        \\assert_eq("abc".replace("x", "y"), "abc")
        \\assert_eq("aaa".replace("aa", "b"), "ba")
        \\assert_eq("abc".replace("b", ""), "ac")
    );
    try kit.expectError("'a'.replace(1, 'b')", "replace: for parameter old: got int, want string");
    try kit.expectError("'a'.replace('a', 1)", "replace: for parameter new: got int, want string");
    try kit.expectError("'a'.replace('a', 'b', 'c')", "replace: for parameter count: got string, want int");
    try kit.expectError("'a'.replace('a', 'b', None)", "replace: for parameter count: got NoneType, want int");
    try kit.expectError("'a'.replace('a', 'b', 1 << 40)", "Integer value is too big to fit in i32: 1099511627776");
    try kit.expectError("'a'.replace('a')", "replace: missing argument for new");
}

test "split cuts at a separator, at most maxsplit times, and at runs of whitespace without one" {
    try kit.expectRuns(
        \\assert_eq("a,b,c".split(","), ["a", "b", "c"])
        \\assert_eq("a,b,c".split(",", 1), ["a", "b,c"])
        \\assert_eq("a,b,c".split(",", 0), ["a,b,c"])
        \\assert_eq("a,b,c".split(",", -1), ["a", "b", "c"])
        \\assert_eq("a,b,c".split(",", 2147483647), ["a", "b", "c"])
        \\assert_eq(",a,".split(","), ["", "a", ""])
        \\assert_eq("".split(","), [""])
        \\assert_eq("abXYcdXYef".split("XY"), ["ab", "cd", "ef"])
        \\assert_eq("aaa".split("aa"), ["", "a"])
        \\assert_eq("a b  c ".split(), ["a", "b", "c"])
        \\assert_eq(" ab  cd ".split(), ["ab", "cd"])
        \\assert_eq("a b c".split(None, 2147483647), ["a", "b", "c"])
        \\assert_eq("  ".split(), [])
        \\assert_eq("".split(), [])
        \\assert_eq("é é".split(), ["é", "é"])
        \\assert_eq(("a" + chr(0x2003) + "b").split(), ["a", "b"])
        \\assert_eq(" a  b c ".split(None, 1), ["a", "b c "])
        \\assert_eq(" a  b c ".split(None, 0), ["a  b c "])
        \\assert_eq(" a  b c ".split(None, 2), ["a", "b", "c "])
        \\assert_eq(" a  b c ".split(None, 5), ["a", "b", "c"])
        \\assert_eq(" a  b c ".split(None, -1), ["a", "b", "c"])
        \\assert_eq("a b".split(None, None), ["a", "b"])
    );
}

test "rsplit cuts from the right, so that maxsplit keeps the left part whole" {
    try kit.expectRuns(
        \\assert_eq("a,b,c".rsplit(","), ["a", "b", "c"])
        \\assert_eq("a,b,c".rsplit(",", 1), ["a,b", "c"])
        \\assert_eq("a,b,c".rsplit(",", 0), ["a,b,c"])
        \\assert_eq("a,b,c".rsplit(",", 2147483647), ["a", "b", "c"])
        \\assert_eq("aaa".rsplit("aa"), ["a", ""])
        \\assert_eq("".rsplit(","), [""])
        \\assert_eq("a b c ".rsplit(), ["a", "b", "c"])
        \\assert_eq(" ab  cd ".rsplit(), ["ab", "cd"])
        \\assert_eq("a b c".rsplit(None, 2147483647), ["a", "b", "c"])
        \\assert_eq("  ".rsplit(), [])
        \\assert_eq("é é".rsplit(), ["é", "é"])
        \\assert_eq(" a  b c ".rsplit(None, 1), [" a  b", "c"])
        \\assert_eq(" a  b c ".rsplit(None, 0), [" a  b c"])
        \\assert_eq(" a  b c ".rsplit(None, 2), [" a", "b", "c"])
        \\assert_eq(" a  b c ".rsplit(None, 5), ["a", "b", "c"])
        \\assert_eq(" a  b c ".rsplit(None, -1), ["a", "b", "c"])
        \\assert_eq("a,b,c".rsplit(",", -1), ["a", "b", "c"])
        \\assert_eq("a,b".rsplit(",", None), ["a", "b"])
    );
}

test "split and rsplit refuse the empty separator and arguments of the wrong type" {
    try kit.expectError("'abc'.split('')", "Empty separator cannot be used for splitting");
    try kit.expectError("'abc'.rsplit('')", "Empty separator cannot be used for splitting");
    try kit.expectError("'abc'.split('', 1)", "Empty separator cannot be used for splitting");
    try kit.expectError("'abc'.rsplit('', 1)", "Empty separator cannot be used for splitting");
    try kit.expectError("''.split('')", "Empty separator cannot be used for splitting");
    try kit.expectError("'a'.split(1)", "split: for parameter sep: got int, want string");
    try kit.expectError("'a'.split(',', 'x')", "split: for parameter maxsplit: got string, want int");
    try kit.expectError("'a'.rsplit(',', 1 << 40)", "Integer value is too big to fit in i32: 1099511627776");
    try kit.expectError("'a'.split(sep = ',')", "split: unexpected keyword argument \"sep\"");
}

test "splitlines splits at \\n, \\r\\n and \\r, and keeps the ends when asked with a bool" {
    try kit.expectRuns(
        \\assert_eq("a\nb\r\nc\rd".splitlines(), ["a", "b", "c", "d"])
        \\assert_eq("a\nb\r\n".splitlines(True), ["a\n", "b\r\n"])
        \\assert_eq("a\n\nb".splitlines(False), ["a", "", "b"])
        \\assert_eq("x\r".splitlines(True), ["x\r"])
        \\assert_eq("".splitlines(), [])
        \\assert_eq("ab".splitlines(), ["ab"])
    );
    try kit.expectError("'a'.splitlines(1)", "splitlines: for parameter keepends: got int, want bool");
    try kit.expectError("'a'.splitlines(True, False)", "splitlines: got 2 arguments, want at most 1");
    try kit.expectError("'a'.splitlines(keepends = True)", "splitlines: unexpected keyword argument \"keepends\"");
}

test "removeprefix and removesuffix remove a non-empty prefix or suffix that is there" {
    try kit.expectRuns(
        \\assert_eq("foobar".removeprefix("foo"), "bar")
        \\assert_eq("foobar".removeprefix("bar"), "foobar")
        \\assert_eq("foobar".removeprefix(""), "foobar")
        \\assert_eq("foobar".removesuffix("bar"), "foo")
        \\assert_eq("foobar".removesuffix("foo"), "foobar")
        \\assert_eq("foobar".removesuffix(""), "foobar")
        \\assert_eq("foo".removeprefix("foo"), "")
    );
    try kit.expectError("'a'.removeprefix(1)", "removeprefix: for parameter prefix: got int, want string");
    try kit.expectError("'a'.removesuffix(1)", "removesuffix: for parameter suffix: got int, want string");
    try kit.expectError("'a'.removeprefix()", "removeprefix: missing argument for prefix");
}
