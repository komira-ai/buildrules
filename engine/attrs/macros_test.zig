//! The value of `attrs.arg` (macros.zig): Buck2's parser, as Buck2's own tests of it (app/buck2_node/src/attrs/attr_type/arg/parser.rs)
//! and its corpus files `macros.good` and `macros.bad` have it, each line written here as a case; then the coercion of each macro, as
//! Buck2's tests of it (app/buck2_interpreter_for_build/src/attrs/coerce/attr_type/arg.rs) have it, with Buck2's refusals; and the value's
//! text, canonical text and equality.

const std = @import("std");
const kit = @import("kit_test.zig");
const macros = @import("macros.zig");
const t = std.testing;

fn lit(s: []const u8) macros.Item {
    return .{ .literal = s };
}

fn mac(name: []const u8, args: []const []const u8) macros.Item {
    return .{ .macro = .{ .write_to_file = false, .name = name, .args = args } };
}

fn toFile(name: []const u8, args: []const []const u8) macros.Item {
    return .{ .macro = .{ .write_to_file = true, .name = name, .args = args } };
}

/// Expects `input` to parse to `want`.
fn expectParsed(input: []const u8, want: []const macros.Item) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var why: []const u8 = "";
    const got = macros.parse(arena.allocator(), input, &why) catch |e| {
        std.debug.print("{s}: {s}\n", .{ input, why });
        return e;
    };
    errdefer std.debug.print("parsing `{s}`\n", .{input});
    try t.expectEqual(want.len, got.len);
    for (want, got) |w, g| {
        try t.expectEqual(std.meta.activeTag(w), std.meta.activeTag(g));
        switch (w) {
            .literal => |s| try t.expectEqualStrings(s, g.literal),
            .macro => |m| {
                try t.expectEqual(m.write_to_file, g.macro.write_to_file);
                try t.expectEqualStrings(m.name, g.macro.name);
                try t.expectEqual(m.args.len, g.macro.args.len);
                for (m.args, g.macro.args) |x, y| try t.expectEqualStrings(x, y);
            },
        }
    }
}

/// Expects `input` to be refused with Buck2's text `want`.
fn expectFault(input: []const u8, want: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var why: []const u8 = "";
    try t.expectError(error.Unparsed, macros.parse(arena.allocator(), input, &why));
    try t.expectEqualStrings(want, why);
}

test "macros: Buck2's cases of its parser: literals, escaped sections, macros with and without @, and their arguments" {
    try expectParsed("contains no macros", &.{lit("contains no macros")});
    try expectParsed("contains no \\$(macros)", &.{lit("contains no $(macros)")});
    try expectParsed("$(exe) and $(@location //some:target)", &.{ mac("exe", &.{}), lit(" and "), toFile("location", &.{"//some:target"}) });
    try expectParsed("$(exe)$(@location     //some:target)$(zzz  '\\1' yyy(abc def) \"\\\\\\\\\\\\\")", &.{
        mac("exe", &.{}),
        toFile("location", &.{"//some:target"}),
        mac("zzz", &.{ "1", "yyy(abc def)", "\\\\\\" }),
    });
    const sed = "$(echo -n \"$NEW\" | sed -e :a -e \"s|^.\\{1,$(expr \"$(echo -n \"$OLD\" | wc -c)\" - 1)\\}$|&/|;ta\")";
    try expectParsed("\\" ++ sed, &.{lit(sed)});
    // read_macro_arg: an unquoted argument runs to whitespace or a `)` while its parentheses balance; a quoted one to its quote.
    try expectParsed("$(m abcd )", &.{mac("m", &.{"abcd"})});
    try expectParsed("$(m abcd)", &.{mac("m", &.{"abcd"})});
    try expectParsed("$(m deps(//some:target))", &.{mac("m", &.{"deps(//some:target)"})});
    try expectParsed("$(m deps(//some:target, 3, first_order_deps()) )", &.{mac("m", &.{"deps(//some:target, 3, first_order_deps())"})});
    try expectParsed("$(m ' abcd )')", &.{mac("m", &.{" abcd )"})});
    try expectParsed("$(m ' ab%cd )')", &.{mac("m", &.{" ab%cd )"})});
    try expectParsed("$(m \" \\\"\\$\\\\ \")", &.{mac("m", &.{" \"$\\ "})});
    // read_macro_type: `[a-zA-Z0-9_-]`, ended by whitespace or `)`.
    try expectParsed("$(platform-name )", &.{mac("platform-name", &.{})});
    try expectParsed("$(name)", &.{mac("name", &.{})});
    try expectFault("$(platform%name )", "E:Invalid character in macro type, expected [a-zA-Z0-9_]\n    V:$(platform%name )\n    M:          ^^^^^^^\n");
    try expectFault("$(platform$name )", "E:Invalid character in macro type, expected [a-zA-Z0-9_]\n    V:$(platform$name )\n    M:          ^^^^^^^\n");
}

test "macros: each line of Buck2's macros.good parses, the `\\` before an escaped section dropped and every other kept" {
    try expectParsed("some string $(location //some:target)", &.{ lit("some string "), mac("location", &.{"//some:target"}) });
    try expectParsed("some string without \\$ macros", &.{lit("some string without \\$ macros")});
    try expectParsed("$(simple)", &.{mac("simple", &.{})});
    try expectParsed("$(simple )", &.{mac("simple", &.{})});
    try expectParsed("a few dollars $100", &.{lit("a few dollars $100")});
    try expectParsed("", &.{lit("")});
    try expectParsed("more $(complex with(some(function(calls))) and(more)) something $(exe)", &.{
        lit("more "),
        mac("complex", &.{ "with(some(function(calls)))", "and(more)" }),
        lit(" something "),
        mac("exe", &.{}),
    });
    try expectParsed(
        "nested \\$(echo $(location //some:target)) note this would be broken because location wouldn't be a runtime dep",
        &.{lit("nested $(echo $(location //some:target)) note this would be broken because location wouldn't be a runtime dep")},
    );
    try expectParsed("\\\\\\\\\\\\\\\\$(macro) should be a macro", &.{ lit("\\\\\\\\\\\\\\\\"), mac("macro", &.{}), lit(" should be a macro") });
    try expectParsed("\\\\\\\\\\\\\\$(macro) should not be a macro", &.{lit("\\\\\\\\\\\\$(macro) should not be a macro")});
    try expectParsed("this should have no backslash \\$()", &.{lit("this should have no backslash $()")});
    try expectParsed("this is a macro $$$$$$$(macro)", &.{ lit("this is a macro $$$$$$"), mac("macro", &.{}) });
    try expectParsed("this is not one $$$$$$\\(macro)", &.{lit("this is not one $$$$$$\\(macro)")});
    try expectParsed("this is not one $$$$$\\$(macro)", &.{lit("this is not one $$$$$$(macro)")});
    try expectParsed("\\$(macro) should not have a backslash", &.{lit("$(macro) should not have a backslash")});
    try expectParsed("$\\(macro) in v1 wouldn't have a backslash, we do", &.{lit("$\\(macro) in v1 wouldn't have a backslash, we do")});
    const query = "kind('^cxx_library$', deps(:fbandroid_exo-native)) - attrregexfilter(labels, '^(fb_xplat_cxx_library|fbcode_macros)$', kind('^cxx_library$', deps(:fbandroid_exo-native)))";
    try expectParsed("$(@query_targets \"" ++ query ++ "\")", &.{toFile("query_targets", &.{query})});
}

test "macros: each line of Buck2's macros.bad is refused with Buck2's text: the reason, the window, a caret under each byte from the fault" {
    try expectFault("unfinished $(macro", "E:Unfinished macro type, expected a ' ' or ')'\n    V:unfinished $(macro\n    M:             ^^^^^\n");
    try expectFault("bad name $()", "E:Macro type was missing\n    V:bad name $()\n    M:           ^\n");
    try expectFault("bad name $(xyz%;)", "E:Invalid character in macro type, expected [a-zA-Z0-9_]\n    V:bad name $(xyz%;)\n    M:              ^^^\n");
    try expectFault("bad args $(abc xyz", "E:Unfinished non-quoted arg\n    V:bad args $(abc xyz\n    M:               ^^^\n");
    try expectFault("args finished, macro not $(abc xyz ", "E:Unfinished macro invocation\n    V:hed, macro not $(abc xyz \n    M:               ^^^^^^^^^^\n");
    try expectFault("unfinished quoted arg $(abc \"xyz )", "E:Unfinished quoted arg, expected a `\"`\n    V:ted arg $(abc \"xyz )\n    M:               ^^^^^\n");
    try expectFault("$(abc 'xyz", "E:Unfinished quoted arg, expected a `'`\n    V:$(abc 'xyz\n    M:       ^^^\n");
}

test "macros: the window of a refusal is cut back to the start of a character, at either end (Buck2's two multibyte cases)" {
    // 15 bytes before the fault falls inside the `é` (2 bytes): the window starts at the `é`, and no caret is left past the input.
    try expectFault("\u{e9}aaaaaaaaaaaa$(", "E:Unfinished macro type, expected a ' ' or ')'\n    V:\u{e9}aaaaaaaaaaaa$(\n    M:                \n");
    // 60 bytes from the start falls inside the `é` at the end: the window stops before it.
    const a56 = "a" ** 56;
    try expectFault("a$(" ++ a56 ++ "\u{e9}", "E:Unfinished macro type, expected a ' ' or ')'\n    V:a$(" ++ a56 ++ "\n    M:   " ++ "^" ** 56 ++ "\n");
}

test "macros: Unicode whitespace ends a macro type, only ASCII whitespace separates arguments, and a `\\` escapes the byte after it" {
    // U+00A0 ends the type `abc`; it is not ASCII whitespace, so it starts the first argument.
    try expectParsed("$(abc\u{a0}x)", &.{mac("abc", &.{"\u{a0}x"})});
    try expectParsed("$(ab\u{3000})", &.{mac("ab", &.{"\u{3000}"})});
    // A character that is not whitespace, of more than one byte, is refused where it starts.
    try expectFault("$(a\u{e9})", "E:Invalid character in macro type, expected [a-zA-Z0-9_]\n    V:$(a\u{e9})\n    M:   ^^^\n");
    try expectParsed("$(m 'a\\'b' c\\ d \"\\\u{e9}\")", &.{mac("m", &.{ "a'b", "c d", "\u{e9}" })});
    try expectParsed("$(m\ta\nb\r)", &.{mac("m", &.{ "a", "b" })});
    try expectFault("$(m a\\)", "E:Unfinished non-quoted arg\n    V:$(m a\\)\n    M:    ^^^\n");
    // A control byte below the tab, a byte that starts a character the input ends inside, and one followed by no continuation byte: none
    // is whitespace, so each is in the type and refused there.
    try expectFault("$(a\x01)", "E:Invalid character in macro type, expected [a-zA-Z0-9_]\n    V:$(a\x01)\n    M:   ^^\n");
    try expectFault("$(a\xc3", "E:Unfinished macro type, expected a ' ' or ')'\n    V:$(a\xc3\n    M:  ^^\n");
    try expectFault("$(a\xc3x)", "E:Invalid character in macro type, expected [a-zA-Z0-9_]\n    V:$(a\xc3x)\n    M:   ^^^\n");
}

test "macros: parsing a string refuses each allocation as out of memory, and with all of them gives the items or the fault's text" {
    const inputs = [_][]const u8{ "a \\$(b) $(@m 'q\\'' u\\ v (w)) c", "$(abc", "x\\$(y" };
    for (inputs) |input| {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var why: []const u8 = "";
        const full = macros.parse(arena.allocator(), input, &why);
        var k: usize = 0;
        while (true) : (k += 1) {
            var failing = std.testing.FailingAllocator.init(arena.allocator(), .{ .fail_index = k });
            var got_why: []const u8 = "";
            const got = macros.parse(failing.allocator(), input, &got_why);
            if (failing.has_induced_failure) {
                try t.expectError(error.OutOfMemory, got);
                continue;
            }
            if (full) |items| try t.expectEqual(items.len, (try got).len) else |e| {
                try t.expectError(e, got);
                try t.expectEqualStrings(why, got_why);
            }
            break;
        }
    }
}

test "macros: a `$` starts a macro after an even number of `$` before it, and `$$` stays as written" {
    try expectParsed("$$(x)", &.{lit("$$(x)")});
    try expectParsed("$$$(x)", &.{ lit("$$"), mac("x", &.{}) });
    try expectParsed("echo $$HOME $", &.{lit("echo $$HOME $")});
    try expectParsed("a\\$(b(c)d)e$(f)", &.{ lit("a$(b(c)d)e"), mac("f", &.{}) });
    try expectParsed("\\$(a)\\$(b)", &.{lit("$(a)$(b)")});
    // A `\` after an escaped `$` escapes again: only the `\` before the `$(` that starts the section is dropped.
    try expectParsed("\\$\\$(x)", &.{lit("\\$$(x)")});
}

test "macros: each macro is read into its kind, its target a dependency of the kind Buck2 gives it" {
    try kit.expectRuns(
        \\a = attrs.arg()
        \\assert_eq(canonical(a, "$(location :a)"), 'arg(location(dep, "root//foo:a"))')
        \\assert_eq(canonical(a, "$(location-platform :a)"), 'arg(location(dep, "root//foo:a"))')
        \\assert_eq(canonical(a, "$(location :a[sub])"), 'arg(location(dep, "root//foo:a[sub]"))')
        \\assert_eq(canonical(a, "$(location_exec //x:a)"), 'arg(location(exec_dep, "root//x:a"))')
        \\assert_eq(canonical(a, "$(location_toolchain @o//x:a)"), 'arg(location(toolchain_dep, "other//x:a"))')
        \\assert_eq(canonical(a, "$(exe :a)"), 'arg(exe(exec_dep, "root//foo:a"))')
        \\assert_eq(canonical(a, "$(exe_target :a)"), 'arg(exe(dep, "root//foo:a"))')
        \\assert_eq(canonical(a, "$(source a.c)"), 'arg(source("root", "foo", "a.c"))')
        \\assert_eq(canonical(a, "$(source dir)"), 'arg(source("root", "foo", "dir"))')
        \\assert_eq(canonical(a, "$(query_targets deps(:a))"), 'arg(query(query_targets, None, "deps(root//foo:a)"))')
        \\assert_eq(canonical(a, "$(query_outputs , 'deps(:a)')"), 'arg(query(query_outputs, None, "deps(root//foo:a)"))')
        \\assert_eq(canonical(a, "$(query_targets_and_outputs ',' deps(:a))"), 'arg(query(query_targets_and_outputs, ",", "deps(root//foo:a)"))')
        \\assert_eq(canonical(a, "$(query_targets_and_outputs deps(:a))"), 'arg(query(query_targets_and_outputs, None, "deps(root//foo:a)"))')
        \\assert_eq(canonical(a, "$(cxx)"), 'arg(unkeyed("cxx"))')
        \\assert_eq(canonical(a, "$(cc) $(cflags) $(ldflags) $(exe_dep)"), 'arg(unkeyed("cc"), " ", unkeyed("cflags"), " ", unkeyed("ldflags"), " ", unkeyed("exe_dep"))')
        \\assert_eq(canonical(a, "$(exe_dep :a)"), 'arg(keyed("exe_dep", "root//foo:a", None))')
        \\assert_eq(canonical(a, "$(cxxppflags :a shared)"), 'arg(keyed("cxxppflags", "root//foo:a", "shared"))')
        \\assert_eq(canonical(a, "$(location :a b)"), 'arg(keyed("location", "root//foo:a", "b"))')
        \\assert_eq(canonical(a, "$(@location :a) x"), 'arg(write_to_file(location(dep, "root//foo:a")), " x")')
        \\assert_eq(canonical(a, "-c"), 'arg("-c")')
        \\assert_eq(canonical(a, ""), 'arg("")')
    );
}

test "macros: Buck2's text of a value: each label in full, `src` and the path for a source, `@` for a macro written to a file" {
    try kit.expectRuns(
        \\a = attrs.arg()
        \\assert_eq(coerced(a, "$(location :a) -c"), '"$(location root//foo:a) -c"')
        \\assert_eq(coerced(a, "$(location-platform :a[x])"), '"$(location root//foo:a[x])"')
        \\assert_eq(coerced(a, "$(location_exec //some:target)"), '"$(location_exec root//some:target)"')
        \\assert_eq(coerced(a, "$(location_toolchain //some:target)"), '"$(location_toolchain root//some:target)"')
        \\assert_eq(coerced(a, "$(exe //some:target)"), '"$(exe root//some:target)"')
        \\assert_eq(coerced(a, "$(exe_target //some:target)"), '"$(exe_target root//some:target)"')
        \\assert_eq(coerced(a, "$(source dir/x.c)"), '"$(src dir/x.c)"')
        \\assert_eq(coerced(a, "$(query_targets_and_outputs ';' deps(:a))"), "\"$(query_targets_and_outputs ';' deps(root//foo:a))\"")
        \\assert_eq(coerced(a, "$(query_outputs 'x' deps(:a))"), '"$(query_outputs deps(root//foo:a))"')
        \\assert_eq(coerced(a, "$(CXX)"), '"$(CXX)"')
        \\assert_eq(coerced(a, "$(cxxppflags //:foo)"), '"$(cxxppflags root//:foo)"')
        \\assert_eq(coerced(a, "$(cxxppflags //:foo shared)"), '"$(cxxppflags root//:foo shared)"')
        \\assert_eq(coerced(a, "$(@exe :t)"), '"$(@exe root//foo:t)"')
        \\assert_eq(coerced(a, "\\$(find . -name foo)"), '"$(find . -name foo)"')
        \\assert_eq(coerced(a, "$$(x)"), '"$$(x)"')
    );
}

test "macros: unknown macro names the macro and the attribute" {
    try kit.expectRuns(
        \\a = attrs.arg()
        \\def unrecognized(name, n):
        \\    return "Unrecognized macro `%s` (with %d args). If this is shell command substitution rather than a buck macro, escape it as `\\$(%s ...)`" % (name, n, name)
        \\def refused(value, why):
        \\    return "Error coercing attribute `x` of type `attrs.arg()`: Error coercing %r: %s" % (value, why)
        \\for value, name, n in [
        \\    ("$(output foo.yaml)", "output", 1),
        \\    ("$(@output foo.yaml)", "output", 1),
        \\    ("$(classpath_abi //:foo)", "classpath_abi", 1),
        \\    ("$(maven_coords //:foo)", "maven_coords", 1),
        \\    ("$(query_paths 'deps(//:foo)')", "query_paths", 1),
        \\    ("$(find . -name foo)", "find", 3),
        \\    ("a $(nope 1 2 3 4) b", "nope", 4),
        \\]:
        \\    assert_eq(each_refused(a, value), refused(value, unrecognized(name, n)))
    );
}

test "macros: a macro given the wrong number of arguments, a label or a path that does not read, and a string that does not parse, are refused with Buck2's texts" {
    try kit.expectRuns(
        \\a = attrs.arg()
        \\def refused(value, why):
        \\    return "Error coercing attribute `x` of type `attrs.arg()`: Error coercing %r: %s" % (value, why)
        \\assert_eq(each_refused(a, "$(exe :a :b)"), refused("$(exe :a :b)", "Expected a single target label argument. Got `[:a, :b]`"))
        \\assert_eq(each_refused(a, "$(location_exec)"), refused("$(location_exec)", "Expected a single target label argument. Got `[]`"))
        \\assert_eq(each_refused(a, "$(source a.c b.c)"), refused("$(source a.c b.c)", "Expected a single path argument. Got `a.c, b.c`"))
        \\assert_eq(each_refused(a, "$(query_targets)"), refused("$(query_targets)", "Incorrect number of args to macro `query_targets` (had 0 args)"))
        \\assert_eq(each_refused(a, "$(query_outputs a b c)"), refused("$(query_outputs a b c)", "Incorrect number of args to macro `query_outputs` (had 3 args)"))
        \\assert_eq(each_refused(a, "$(location nope//a:b)"), refused("$(location nope//a:b)", "Error parsing target pattern `nope//a:b`: unknown cell alias: `nope`. In cell `root`, known aliases are: `nested, o, other, root`"))
        \\assert_eq(each_refused(a, "$(flags nope//a:b x)"), refused("$(flags nope//a:b x)", "Error parsing target pattern `nope//a:b`: unknown cell alias: `nope`. In cell `root`, known aliases are: `nested, o, other, root`"))
        \\assert_eq(each_refused(a, "$(source missing.c)"), refused("$(source missing.c)", "Source file `missing.c` does not exist as a member of package `root//foo`."))
        \\assert_eq(each_refused(a, "$(abc"), refused("$(abc", "E:Unfinished macro type, expected a ' ' or ')'\n    V:$(abc\n    M:  ^^^\n"))
    );
}

test "macros: a value of every kind of macro, escaped sections and quoted and escaped arguments coerces whole or is refused as out of memory at each allocation" {
    try kit.expectRuns(
        \\a = attrs.arg()
        \\value = ("x \\$(echo (y)) $(location :a) $(location_exec :a)$(location_toolchain :a)$(exe :a)$(exe_target :a)$(@source a.c)" +
        \\    "$(query_targets 'deps(:a)')$(query_targets_and_outputs \"\\,\" deps(:a,\\ 1))$(cc)$(f :a)$(f :a x)")
        \\assert_eq(each_refused(a, value), ('"x $(echo (y)) $(location root//foo:a) $(location_exec root//foo:a)$(location_toolchain root//foo:a)' +
        \\    "$(exe root//foo:a)$(exe_target root//foo:a)$(@src a.c)$(query_targets deps(root//foo:a))$(query_targets_and_outputs ',' deps(root//foo:a, 1))" +
        \\    '$(cc)$(f root//foo:a)$(f root//foo:a x)"'))
    );
}

test "macros: values are equal when their parts are, a + keeps each part apart, and equal values hash alike" {
    try kit.expectRuns(
        \\a = attrs.arg()
        \\assert_eq(same(a, "$(location :a) x", a, "$(location //foo:a) x"), True)
        \\assert_eq(same(a, "$(location :a)", a, "$(location_exec :a)"), False)
        \\assert_eq(same(a, "$(exe :a)", a, "$(exe_target :a)"), False)
        \\assert_eq(same(a, "$(exe :a)", a, "$(@exe :a)"), False)
        \\assert_eq(same(a, "$(exe :a)", a, "$(location :a)"), False)
        \\assert_eq(same(a, "$(exe :a)", a, "$(exe :b)"), False)
        \\assert_eq(same(a, "$(source a.c)", a, "$(source a.c)"), True)
        \\assert_eq(same(a, "$(source a.c)", a, "$(source b.c)"), False)
        \\assert_eq(same(a, "$(source a.c)", a, "$(source dir/x.c)"), False)
        \\assert_eq(same(a, "$(query_targets :q)", a, "$(query_targets :q)"), True)
        \\assert_eq(same(a, "$(query_targets :q)", a, "$(query_outputs :q)"), False)
        \\assert_eq(same(a, "$(query_targets_and_outputs , :q)", a, "$(query_targets_and_outputs :q)"), False)
        \\assert_eq(same(a, "$(query_targets_and_outputs , :q)", a, "$(query_targets_and_outputs ; :q)"), False)
        \\assert_eq(same(a, "$(query_targets_and_outputs , :q)", a, "$(query_targets_and_outputs , :q)"), True)
        \\assert_eq(same(a, "$(query_targets :q)", a, "$(query_targets :r)"), False)
        \\assert_eq(same(a, "$(cc)", a, "$(cc)"), True)
        \\assert_eq(same(a, "$(cc)", a, "$(cxx)"), False)
        \\assert_eq(same(a, "$(f :a)", a, "$(f :a)"), True)
        \\assert_eq(same(a, "$(f :a)", a, "$(g :a)"), False)
        \\assert_eq(same(a, "$(f :a)", a, "$(f :b)"), False)
        \\assert_eq(same(a, "$(f :a x)", a, "$(f :a)"), False)
        \\assert_eq(same(a, "$(f :a)", a, "$(f :a x)"), False)
        \\assert_eq(same(a, "$(f :a x)", a, "$(f :a y)"), False)
        \\assert_eq(same(a, "x$(cc)", a, "$(cc)x"), False)
        \\assert_eq(same(a, "x$(cc)", a, "x$(cc)y"), False)
        \\assert_eq(same(a, "a", a, "b"), False)
        \\assert_eq(same(a, "a", a, "a"), True)
    );
}
