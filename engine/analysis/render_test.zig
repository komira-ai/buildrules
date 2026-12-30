//! A command line rendered (render.zig): each option's effect on the argument list, how scopes nest, the environment, and the sorted
//! inputs, outputs and hidden inputs. Each Starlark test runs in the analysis of `//pkg:t` of artifact_test.zig's repository, as
//! cmd_args_test.zig's do: `src` is `pkg/a.c`, `dep.f` is at `out/b/o/out.txt` and `dep.p` at `out/b/o/out.txt/x`; a test that reads no
//! artifact runs in provider_test.zig's smaller repository instead (`expectShows`), whose analysis costs less each time it is repeated
//! with an allocation refused.

const std = @import("std");
const at = @import("artifact_test.zig");
const pt = @import("provider_test.zig");
const render = @import("render.zig");
const t = std.testing;

const head =
    \\    src = ctx.attrs.src
    \\    dep = ctx.attrs.d[FileInfo]
    \\
;

fn expect(comptime body: []const u8, comptime out: []const u8, comptime want: []const u8) !void {
    return at.expectOut(head ++ body, out, "//pkg:t", want, &.{});
}

fn fails(comptime body: []const u8, comptime message: []const u8) !void {
    return at.expectFails(head ++ body, "//pkg:t", message, &.{});
}

test "render: format applies to each element, every {} of it, the inner format first" {
    try expect("",
        \\[get_args(cmd_args("a", "b", src, cmd_args("c"), format = "--x={}")), get_args(cmd_args("a", format = "{}{}")), get_args(cmd_args("a", format = "x")), get_args(cmd_args(cmd_args("a", format = "<{}>"), format = "[{}]"))]
    ,
        \\[["--x=a", "--x=b", "--x=pkg/a.c", "--x=c"], ["aa"], ["x"], ["[<a>]"]]
    );
}

test "render: parent counts levels, added up across nested cmd_args, and changes only artifacts" {
    try expect("", "[get_args(cmd_args(dep.p, parent = n)) for n in [0, 1, 3, 4, 5]] + [get_args(cmd_args(cmd_args(dep.p, parent = 1), parent = 2)), get_args(cmd_args(\"s/t\", parent = 1))]",
        \\[["out/b/o/out.txt/x"], ["out/b/o/out.txt"], ["out/b"], ["./out"], ["."], ["out/b"], ["s/t"]]
    );
    try fails("    get_args(cmd_args(dep.p, parent = 6))\n", "Path `out/b/o/out.txt/x` does not have 6 parent(s)");
    try fails("    get_args(cmd_args(src, relative_to = (src, 3)))\n", "Path `pkg/a.c` does not have 3 parent(s)");
}

test "render: relative_to changes only artifacts and cell paths, the innermost one wins, after parent" {
    try expect(
        \\    out = ctx.actions.declare_output("d/e.txt")
        \\    xs = [
        \\        cmd_args("s", "out/b/o/z", src, dep.f, dep.p, ctx.label.path, relative_to = (dep.f, 1)),
        \\        cmd_args(dep.f, relative_to = dep.f),
        \\        cmd_args(dep.p, parent = 1, relative_to = (dep.f, 1)),
        \\        cmd_args(cmd_args(src, relative_to = (src, 1)), relative_to = (dep.f, 1)),
        \\        cmd_args(src, relative_to = (out.as_output(), 1)),
        \\    ]
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\
    , "[get_args(x) for x in xs]",
        \\[["s", "out/b/o/z", "../../../pkg/a.c", "./out.txt", "out.txt/x", "../../../pkg"], ["."], ["./out.txt"], ["./a.c"], ["../../../pkg/a.c"]]
    );
}

test "render: replace_regex takes a regex() value as its pattern, as the prelude's Xcode argsfiles give it (defect: a regex() pattern read as a string)" {
    try expect("",
        \\[get_args(x) for x in [
        \\        cmd_args("-filter-error=x", "-O2", replace_regex = [(regex("-filter-error=.+"), "-fcolor-diagnostics")]),
        \\        cmd_args("ab", replace_regex = [(regex("a"), "b"), ("b", "c")]),
        \\        cmd_args("ab", replace_regex = (regex("(a)(b)"), "$2$1")),
        \\    ]]
    ,
        \\[["-fcolor-diagnostics", "-O2"], ["cc"], ["ba"]]
    );
}

test "render: replace_regex applies before format within one cmd_args, after an inner cmd_args' format, each pair in order" {
    try expect("",
        \\[get_args(x) for x in [
        \\        cmd_args("abc", replace_regex = ("b", "B"), format = "b{}b"),
        \\        cmd_args(cmd_args("abc", format = "b{}b"), replace_regex = ("b", "B")),
        \\        cmd_args("a", replace_regex = [("a", "b"), ("b", "c")]),
        \\        cmd_args("abc", replace_regex = ("(a)(b)", "$2$1")),
        \\        cmd_args("ac", replace_regex = ("(?P<n>a)c", "[$n]")),
        \\        cmd_args("ab", replace_regex = ("x*", "-")),
        \\        cmd_args("a", replace_regex = ("a", "$$")),
        \\        cmd_args(src, replace_regex = ("/", "_")),
        \\        cmd_args("a b", replace_regex = ("b", "$$"), quote = "shell"),
        \\    ]]
    ,
        \\[["baBcb"], ["BaBcB"], ["c"], ["bac"], ["[a]"], ["-a-b-"], ["$"], ["pkg_a.c"], ["\"a \\$\""]]
    );
}

test "render: a replace_regex whose class follows Unicode's tables is refused on an argument that is not ASCII" {
    try pt.expectShowsRefused("", "get_args(cmd_args(\"\xc3\xa9\", replace_regex = (\"\\\\w\", \"x\")))", "replace_regex `\\w`: the regex uses a class or flag that follows Unicode's tables, and the argument `\xc3\xa9` is not ASCII");
}

test "render: hidden inputs appear in inputs and hidden and not in argv; one also written is not hidden" {
    try expect(
        \\    r = render_args(cmd_args("a", src, hidden = [dep.f, cmd_args(dep.p, format = "nope{}"), src]))
        \\
    , "[r.argv, r.inputs, r.requires, r.hidden, r.outputs, r.env]",
        \\[["a", "pkg/a.c"], ["out/b/o/out.txt", "out/b/o/out.txt/x", "pkg/a.c"], ["contents", "contents", "contents"], ["out/b/o/out.txt", "out/b/o/out.txt/x"], [], []]
    );
}

test "render: nested cmd_args flatten in order, each one's options applying to its own arguments only" {
    try pt.expectShows("",
        \\get_args(cmd_args("a", cmd_args("b", cmd_args("c", format = "<{}>"), "d", format = "[{}]"), RunInfo(cmd_args("e", prepend = "-p")), ["f", ["g"]], "h"))
    ,
        \\["a", "[b]", "[<c>]", "[d]", "-p", "e", "f", "g", "h"]
    );
}

test "render: delimiter joins a cmd_args' arguments into one, an empty one into an empty argument, and nests" {
    try expect("",
        \\[get_args(x) for x in [
        \\        cmd_args("a", "b", delimiter = ","),
        \\        cmd_args(cmd_args(["", "foo"], delimiter = ",", format = "format-{}-string"), cmd_args(["", "", "foo"], delimiter = ",")),
        \\        cmd_args(delimiter = ","),
        \\        cmd_args(cmd_args("a", "b", delimiter = ","), cmd_args("c", "d", delimiter = ","), delimiter = " "),
        \\        cmd_args("a b", "c", quote = "shell", delimiter = " "),
        \\        cmd_args(src, dep.f, delimiter = ":", format = "-{}"),
        \\    ]]
    ,
        \\[["a,b"], ["format--string,format-foo-string", ",,foo"], [""], ["a,b c,d"], ["\"a b\" c"], ["-pkg/a.c:-out/b/o/out.txt"]]
    );
}

test "render: prepend writes an argument before each one, or before each part joined by a delimiter, through the outer scopes only" {
    try pt.expectShows("",
        \\[get_args(x) for x in [
        \\        cmd_args("a", "b", prepend = "-I"),
        \\        cmd_args("a", "b", prepend = "-I", delimiter = ","),
        \\        cmd_args(cmd_args("a", prepend = "-I"), format = "[{}]"),
        \\        cmd_args("a", prepend = "-I", format = "<{}>"),
        \\        cmd_args("a b", prepend = "-I x", quote = "shell"),
        \\        cmd_args(cmd_args("a", prepend = "-I"), cmd_args("b", prepend = "-L"), delimiter = " "),
        \\        cmd_args(prepend = "-I"),
        \\    ]]
    ,
        \\[["-I", "a", "-I", "b"], ["-Ia,-Ib"], ["[-I]", "[a]"], ["-I", "<a>"], ["-I x", "\"a b\""], ["-I a -L b"], []]
    );
}

test "render: quote styles: shell quotes an argument with a byte a shell reads, before the outer scopes, and nothing else" {
    try pt.expectShows("",
        \\[get_args(cmd_args("$HELLO", "plain", "", quote = "shell")), get_args(cmd_args(cmd_args("a b", quote = "shell"), format = "{}!")), get_args(cmd_args("a b"))]
    ,
        \\[["\"\\$HELLO\"", "plain", "\"\""], ["\"a b\"!"], ["a b"]]
    );
}

test "render: absolute_prefix and absolute_suffix go around each artifact's path, written as Buck2 writes a path; the innermost wins" {
    try expect("",
        \\[get_args(x) for x in [
        \\        cmd_args("s", src, absolute_prefix = "$R/", absolute_suffix = "!"),
        \\        cmd_args(dep.f, parent = 3, absolute_prefix = "$R/"),
        \\        cmd_args(cmd_args(src, absolute_prefix = "i/"), absolute_prefix = "o/", absolute_suffix = "!"),
        \\    ]]
    ,
        \\[["s", "$R/pkg/a.c!"], ["$R/./out"], ["i/pkg/a.c!"]]
    );
}

test "render: each variable of the environment is its value written as one argument joined by spaces, sorted by name, its inputs inputs" {
    try expect(
        \\    r = render_args(cmd_args("a"), env = {"Z": cmd_args("x", "y"), "A": src, "M": cmd_args("p", "q", delimiter = ","), "E": cmd_args(), "F": cmd_args("f", format = "-{}")})
        \\
    , "[r.env, r.inputs]",
        \\[[("A", "pkg/a.c"), ("E", ""), ("F", "-f"), ("M", "p,q"), ("Z", "x y")], ["pkg/a.c"]]
    );
}

test "render: inputs and outputs are sorted by path, each once" {
    try expect(
        \\    z = ctx.actions.declare_output("z")
        \\    a = ctx.actions.declare_output("a")
        \\    ctx.actions.run(outputs = [z.as_output(), a.as_output()])
        \\    r = render_args(cmd_args(z.as_output(), a.as_output(), dep.o, z.as_output(), src, dep.p, dep.f, src))
        \\
    , "[r.argv, r.inputs, r.outputs]",
        \\[["out/t/z", "out/t/a", "out/b/o/out.txt", "out/t/z", "pkg/a.c", "out/b/o/out.txt/x", "out/b/o/out.txt", "pkg/a.c"], ["out/b/o/out.txt", "out/b/o/out.txt/x", "pkg/a.c"], ["out/b/o/out.txt", "out/t/a", "out/t/z"]]
    );
}

test "render: shellQuote leaves an argument without a byte a shell reads as it is, else double-quotes it, escaping $, `, \" and \\" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][2][]const u8{
        .{ "", "\"\"" },
        .{ "plain-_.,/:@+^!]", "plain-_.,/:@+^!]" },
        .{ "a b", "\"a b\"" },
        .{ "$x", "\"\\$x\"" },
        .{ "a`b", "\"a\\`b\"" },
        .{ "q\"", "\"q\\\"\"" },
        .{ "a\\b", "\"a\\\\b\"" },
        .{ "it's", "\"it's\"" },
    };
    for (cases) |c| {
        try t.expectEqualStrings(c[1], try render.shellQuote(a, c[0]));
    }
    for ("|&;<>()$`\\\"' \t\r\n*?[#~=%{}") |c| {
        const s = [_]u8{ 'a', c };
        const got = try render.shellQuote(a, &s);
        try t.expectEqual(@as(u8, '"'), got[0]);
        try t.expectEqual(@as(u8, '"'), got[got.len - 1]);
    }
}

test "render: relative walks up from the base past the parts the two share, then down" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const cases = [_][3][]const u8{
        .{ "a/b", "a/b/c", "c" },
        .{ "a/b", "a/b", "" },
        .{ "a/b", "a", ".." },
        .{ "a/b", "c/d", "../../c/d" },
        .{ "", "c/d", "c/d" },
        .{ "a/b", "", "../.." },
        .{ "a/bc", "a/b", "../b" },
    };
    for (cases) |c| try t.expectEqualStrings(c[2], try render.relative(a, c[0], c[1]));
}

test "render: formatPath writes the empty path as . and a path of one part with ./ before it" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(".", try render.formatPath(a, ""));
    try t.expectEqualStrings("./x", try render.formatPath(a, "x"));
    try t.expectEqualStrings("x/y", try render.formatPath(a, "x/y"));
}
