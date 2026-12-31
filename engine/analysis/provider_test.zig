//! `provider()`, `provider_field()`, the provider types they make and their instances (provider.zig), through the analysis of a target
//! of a rule in `pkg/defs.bzl` (kit `expectOutcome`, each also run with allocations refused).

const std = @import("std");
const config = @import("config");
const eval = @import("starlark_eval");
const analysis = @import("analysis.zig");
const kit = @import("kit_test.zig");
const t = std.testing;

/// The repr of the `DefaultInfo()` each rule returns.
pub const default_info = "DefaultInfo(sub_targets={}, default_outputs=[], other_outputs=[])";

/// `pkg/defs.bzl` holding `defs`, `pkg/RULES` holding `build`.
pub fn files(comptime defs: []const u8, comptime build: []const u8) [2][2][]const u8 {
    return .{ .{ "pkg/defs.bzl", defs }, .{ "pkg/RULES", build } };
}

/// A rule `r` whose implementation returns `DefaultInfo()` and `OutInfo(out = <expr>)`, `<expr>` read with `ctx` and the globals of
/// `defs` before it; one target `//pkg:t`.
pub fn shows(comptime defs: []const u8, comptime expr: []const u8) [2][2][]const u8 {
    return files(defs ++
        \\
        \\OutInfo = provider(fields = ["out"])
        \\def _shows(ctx):
        \\    return [DefaultInfo(), OutInfo(out =
    ++ " " ++ expr ++ ")]\n" ++
        \\r = rule(impl = _shows, attrs = {})
        \\
    ,
        \\load("//pkg:defs.bzl", "r")
        \\r(name = "t")
        \\
    );
}

/// Expects `expr` (`shows`) to be `want` (as `OutInfo` writes it) and the collection storable.
pub fn expectShows(comptime defs: []const u8, comptime expr: []const u8, comptime want: []const u8) !void {
    const fs = shows(defs, expr);
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ default_info ++ ", OutInfo(out=" ++ want ++ ")])");
}

/// Expects the analysis of `//pkg:t` (`shows`) to fail with `message`.
pub fn expectShowsRefused(comptime defs: []const u8, comptime expr: []const u8, message: []const u8) !void {
    const fs = shows(defs, expr);
    try kit.expectRefused(&fs, "//pkg:t", message);
}

const foo =
    \\FooInfo = provider(fields = {"a": provider_field(int, default = 3), "b": str})
    \\
;

test "provider: field default and type: a field left out takes its provider_field default, a value of another type is refused" {
    try expectShows(foo, "FooInfo(b = \"x\")", "FooInfo(a=3, b=\"x\")");
    try expectShows(foo, "FooInfo(a = 4, b = \"x\").a", "4");
    try expectShowsRefused(foo, "FooInfo(a = \"x\", b = \"y\")", "Value for parameter `a` mismatches type `int`: `\"x\"`");
    try expectShowsRefused(foo, "FooInfo(a = 1, b = 2)", "Value for parameter `b` mismatches type `str`: `2`");
}

test "provider: unknown field refused; a field with no default must be given, and every argument is named" {
    try expectShowsRefused(foo, "FooInfo(b = \"x\", c = 1)", "FooInfo: unexpected keyword argument \"c\"");
    try expectShowsRefused(foo, "FooInfo(a = 1)", "FooInfo: missing argument for b");
    try expectShowsRefused(foo, "FooInfo(1)", "FooInfo: got 1 arguments, want at most 0");
}

test "provider: the list and tuple forms give fields of any type defaulting to None" {
    const defs =
        \\ListInfo = provider(fields = ["a", "b"])
        \\TupleInfo = provider(doc = "two fields", fields = ("a", "b"))
        \\
    ;
    try expectShows(defs, "[ListInfo(), TupleInfo(b = [1])]", "[ListInfo(a=None, b=None), TupleInfo(a=None, b=[1])]");
    try expectShows(defs, "repr(ListInfo)", "\"provider[ListInfo](fields={\\\"a\\\": provider_field(typing.Any, default=None), \\\"b\\\": provider_field(typing.Any, default=None)})\"");
}

test "provider: a provider type, an unnamed one, a provider_field and an instance are written as Buck2 writes them" {
    try expectShows(foo, "repr(FooInfo)", "\"provider[FooInfo](fields={\\\"a\\\": provider_field(int, default=3), \\\"b\\\": provider_field(str)})\"");
    try expectShows(foo, "repr(provider(fields = [\"x\"]))", "\"provider(fields={\\\"x\\\": provider_field(typing.Any, default=None)})\"");
    try expectShows(foo, "[repr(provider_field(int)), repr(provider_field(str, default = \"d\"))]", "[\"ProviderField(int, required)\", \"ProviderField(str, default = \\\"d\\\")\"]");
    try expectShows(foo, "[type(FooInfo), type(FooInfo(b = \"\")), type(provider_field(int)), type(DefaultInfo), repr(DefaultInfo)]", "[\"ProviderCallable\", \"Provider\", \"ProviderField\", \"default_info_callable\", \"DefaultInfo\"]");
    try expectShows(foo, "str(FooInfo(b = \"x\"))", "\"FooInfo(a=3, b=\\\"x\\\")\"");
}

test "provider: the first global a provider type is assigned to names it; a builtin keeps its name" {
    const defs =
        \\FirstInfo = provider(fields = [])
        \\SecondInfo = FirstInfo
        \\Default = DefaultInfo
        \\
    ;
    try expectShows(defs, "[repr(SecondInfo()), repr(Default)]", "[\"FirstInfo()\", \"DefaultInfo\"]");
}

test "provider: a provider type no global named cannot be called" {
    try expectShowsRefused(foo, "provider(fields = [])()", "The result of `provider()` must be assigned to a top-level variable before it can be called");
}

test "provider: fields named twice, of no name, or of no type, and arguments of the wrong type, are refused with Buck2's words" {
    const want = "list[str] | tuple[str, ...] | dict[str, typing.Any]";
    try expectShowsRefused("", "provider(fields = [\"a\", \"b\", \"a\"])", "non-unique field names: [`a`, `b`, `a`]");
    try expectShowsRefused("", "provider(fields = [\"a\", 1])", "Type of parameter `fields` doesn't match, expected `" ++ want ++ "`, actual `list (repr: [\"a\", 1])`");
    try expectShowsRefused("", "provider(fields = 1)", "Type of parameter `fields` doesn't match, expected `" ++ want ++ "`, actual `int (repr: 1)`");
    try expectShowsRefused("", "provider(fields = {1: int})", "Type of parameter `fields` doesn't match, expected `" ++ want ++ "`, actual `dict (repr: {1: <built-in function int>})`");
    try expectShowsRefused("", "provider(doc = 1, fields = [])", "Type of parameter `doc` doesn't match, expected `str`, actual `int (repr: 1)`");
    try expectShowsRefused("", "provider()", "provider: missing argument for fields");
    try expectShowsRefused("", "provider(fields = (\"a\", 1))", "Type of parameter `fields` doesn't match, expected `" ++ want ++ "`, actual `tuple (repr: (\"a\", 1))`");
    try expectShowsRefused("", "provider_field()", "provider_field: missing argument for ty");
    try expectShowsRefused("", "provider(fields = {\"a\": 1})", "Field `a` type `1` is not created with `provider_field`, and cannot be evaluated as a type\n\nCaused by:\n    Type `1` is not a valid type annotation");
    try expectShowsRefused("", "provider_field(\"int\")", "String literals are not allowed in type expressions: `int`");
}

test "provider: a default must not change: frozen values, scalars and tuples, structs and instances of such, or an empty list or dict" {
    const defs =
        \\load("//pkg:lib.bzl", "frozen_list", "frozen_fn")
        \\R = record(a = int)
        \\InnerInfo = provider(fields = ["x"])
        \\DefaultsInfo = provider(fields = {
        \\    "s": provider_field(typing.Any, default = struct(a = (1, "x"), b = frozen_list)),
        \\    "l": provider_field(list[int], default = []),
        \\    "d": provider_field(dict[str, int], default = {}),
        \\    "f": provider_field(typing.Any, default = frozen_fn),
        \\    "i": provider_field(typing.Any, default = InnerInfo(x = 1)),
        \\    "r": provider_field(typing.Any, default = R(a = 1)),
        \\})
        \\
    ;
    const lib =
        \\frozen_list = [1]
        \\def frozen_fn():
        \\    return 1
        \\
    ;
    const fs = comptime shows(defs, "DefaultsInfo()") ++ [_][2][]const u8{.{ "pkg/lib.bzl", lib }};
    // Storable: `frozen_fn`, a def at the top level of lib.bzl that its global holds, is kept by reference (storable.zig).
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ default_info ++ ", OutInfo(out=DefaultsInfo(s=struct(a=(1, \"x\"), b=[1]), l=[], d={}, f=<function frozen_fn>, i=InnerInfo(x=1), r=record[R](a=1)))])");
    try expectShows("X = provider_field(typing.Any, default = DefaultInfo)\n", "repr(X)", "\"ProviderField(typing.Any, default = DefaultInfo)\"");
    // The empty list a field keeps is frozen: an instance cannot change what the next one gets.
    try expectShowsRefused("XInfo = provider(fields = {\"l\": provider_field(list, default = [])})\n", "XInfo().l.append(1)", "cannot append to frozen list");
}

test "provider: a default that can change, or of another type than its field, is refused" {
    const changes = "Field default value can be either frozen value or an empty list or dict";
    try expectShowsRefused("", "provider_field(list, default = [1])", changes);
    try expectShowsRefused("", "provider_field(dict, default = {\"a\": 1})", changes);
    try expectShowsRefused("", "provider_field(typing.Any, default = ([],))", changes);
    try expectShowsRefused("", "provider_field(typing.Any, default = set())", changes);
    try expectShowsRefused("", "provider_field(typing.Any, default = lambda: 1)", changes);
    try expectShowsRefused("I = provider(fields = [\"x\"])\n", "provider_field(typing.Any, default = I(x = [1]))", changes);
    try expectShowsRefused("", "provider_field(typing.Any, default = struct(a = [1]))", changes);
    try expectShowsRefused("R = record(a = typing.Any)\n", "provider_field(typing.Any, default = R(a = [1]))", changes);
    try expectShowsRefused("", "provider_field(int, default = \"x\")", "Default value `\"x\"` (type `string`) does not match field type `int`");
}

test "provider: a default nested past the interpreter's depth is taken to change" {
    const defs =
        \\def deep():
        \\    x = ()
        \\    for _ in range(1001):
        \\        x = (x,)
        \\    return x
        \\
    ;
    try expectShowsRefused(defs, "provider_field(typing.Any, default = deep())", "Field default value can be either frozen value or an empty list or dict");
}

test "provider: an instance cannot be changed; its fields are its attributes" {
    const set_a = foo ++
        \\def set_a(p):
        \\    p.a = 1
        \\
    ;
    try expectShowsRefused(set_a, "set_a(FooInfo(b = \"x\"))", "cannot set field a of a value of type Provider");
    try expectShows(foo, "[dir(FooInfo(b = \"x\")), hasattr(FooInfo(b = \"x\"), \"c\"), getattr(FooInfo(b = \"x\"), \"b\")]", "[[\"a\", \"b\"], False, \"x\"]");
}

test "provider: an instance equals one of the same provider with equal fields, and no other value" {
    const defs = "load(\"//pkg:other.bzl\", OtherFooInfo = \"FooInfo\")\n" ++ foo ++
        \\BarInfo = provider(fields = {"a": provider_field(int, default = 3), "b": str})
        \\
    ;
    const expr = "[FooInfo(b = \"x\") == FooInfo(b = \"x\"), FooInfo(b = \"x\") == FooInfo(b = \"y\"), FooInfo(b = \"x\") == BarInfo(b = \"x\"), FooInfo(b = \"x\") == OtherFooInfo(b = \"x\"), FooInfo(b = \"x\") == 1, [FooInfo(b = \"x\")] == [FooInfo(b = \"x\")]]";
    const fs = comptime shows(defs, expr) ++ [_][2][]const u8{.{ "pkg/other.bzl", foo }};
    try kit.expectOutcome(&fs, "//pkg:t", "storable true: Providers([" ++ default_info ++ ", OutInfo(out=[True, False, False, False, False, True])])");
}

test "provider: Buck2's type names are globals a type annotation writes: `Provider` any provider instance, the others their host values; called, each is refused (defect: `AnalysisContext` or `Provider` not a global)" {
    const defs =
        \\HoldsInfo = provider(fields = {"p": Provider, "c": AnalysisContext, "a": Artifact | None})
        \\def wrap(ctx: AnalysisContext, x: Provider, out: Artifact | None = None) -> list[Provider]:
        \\    return [x]
        \\def made(ctx: AnalysisContext, name: str) -> Artifact:
        \\    out = ctx.actions.declare_output(name)
        \\    ctx.actions.run(outputs = [out.as_output()])
        \\    return out
        \\
    ;
    try expectShows(defs, "len(wrap(ctx, HoldsInfo(p = DefaultInfo(), c = ctx, a = None)))", "1");
    // An artifact is made by an action: `ctx.actions` is the kit's `Acting`, whose `run` binds it.
    const with_artifact = "storable true: Providers([" ++ default_info ++ ", OutInfo(out=1)])";
    const held = shows(defs, "len(wrap(ctx, HoldsInfo(p = DefaultInfo(), c = ctx, a = made(ctx, \"h\"))))");
    try kit.expectOutcomeOf(&held, "//pkg:t", with_artifact, true);
    const passed = shows(defs, "len(wrap(ctx, OutInfo(out = 1), made(ctx, \"o\")))");
    try kit.expectOutcomeOf(&passed, "//pkg:t", with_artifact, true);
    try expectShowsRefused(defs, "HoldsInfo(p = 1, c = ctx, a = None)", "Value for parameter `p` mismatches type `Provider`: `1`");
    try expectShowsRefused(defs, "HoldsInfo(p = DefaultInfo(), c = 1, a = None)", "Value for parameter `c` mismatches type `AnalysisContext`: `1`");
    try expectShowsRefused(defs, "HoldsInfo(p = DefaultInfo(), c = ctx, a = 1)", "Value for parameter `a` mismatches type `Artifact | None`: `1`");
    // Every type name is refused by the one function, so one call is swept and each name analysed once.
    const not_callable = "Operation `call` not supported on type `type`";
    try expectShowsRefused(defs, "AnalysisContext()", not_callable);
    inline for (@import("typing.zig").type_names) |n| try refusedOnce(defs, n ++ "()", not_callable);
}

test "provider: a field of type ConfiguredProvidersLabel, Buck2's other name of the type Label, holds a target's label and refuses its raw target" {
    // As the prelude's `RustDependency(label = field(ConfiguredProvidersLabel))` holds a dependency's label.
    const defs =
        \\LabelInfo = provider(fields = {"l": ConfiguredProvidersLabel})
        \\
    ;
    try expectShows(defs, "LabelInfo(l = ctx.label).l == ctx.label", "True");
    try expectShowsRefused(defs, "LabelInfo(l = ctx.label.raw_target())", "Value for parameter `l` mismatches type `Label`: `root//pkg:t`");
}

test "provider: a field's type may be any type expression, a tuple type among them" {
    const defs =
        \\PairInfo = provider(fields = {"t": (int, str)})
        \\
    ;
    try expectShows(defs, "PairInfo(t = (1, \"x\")).t", "(1, \"x\")");
    try expectShowsRefused(defs, "PairInfo(t = 1)", "Value for parameter `t` mismatches type `tuple[int, str]`: `1`");
}

test "provider: comparing instances whose fields hold themselves is refused, not followed forever" {
    const defs =
        \\ListInfo = provider(fields = ["a"])
        \\def cyc():
        \\    l = []
        \\    l.append(l)
        \\    return ListInfo(a = l)
        \\
    ;
    try expectShowsRefused(defs, "cyc() == cyc()", "comparison exceeded maximum recursion depth");
}

test "provider: an instance is written to JSON as an object of its fields, and is not hashable" {
    try expectShows(foo, "json.encode(FooInfo(b = \"x\"))", "\"{\\\"a\\\":3,\\\"b\\\":\\\"x\\\"}\"");
    try expectShowsRefused(foo, "{FooInfo(b = \"x\"): 1}", "Value of type `Provider` is not hashable");
}

test "provider: the builtin providers are provider types, with their defaults" {
    try expectShows("", "ConfigurationInfo(constraints = {}, values = {})", "ConfigurationInfo(constraints={}, values={}, root_values={})");
    try expectShows("", "DefaultInfo(sub_targets = {}) == DefaultInfo(sub_targets = {})", "True");
}

test "provider: a named provider type is a provider attrs.dep can require; an unnamed one is not" {
    const named = files(foo ++
        \\def _impl(ctx):
        \\    return [DefaultInfo()]
        \\r = rule(impl = _impl, attrs = {"d": attrs.option(attrs.dep(providers = [FooInfo]), default = None)})
        \\
    ,
        \\load("//pkg:defs.bzl", "r")
        \\r(name = "t")
        \\
    );
    try kit.expectOutcome(&named, "//pkg:t", "storable true: Providers([" ++ default_info ++ "])");
    const unnamed = files(
        \\def _impl(ctx):
        \\    return [DefaultInfo()]
        \\r = rule(impl = _impl, attrs = {"d": attrs.option(attrs.dep(providers = [provider(fields = [])]), default = None)})
        \\
    ,
        \\load("//pkg:defs.bzl", "r")
        \\r(name = "t")
        \\
    );
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const got = try kit.outcome(arena.allocator(), &unnamed, "//pkg:t", false);
    try t.expect(std.mem.indexOf(u8, got, "Type of parameter `providers` doesn't match") != null);
}

const type_defs =
    \\MyInfo = provider(fields = ["x"])
    \\OtherInfo = provider(fields = ["y"])
    \\def pick(a: MyInfo, b: RunInfo | None = None, c: DefaultInfo | None = None) -> MyInfo:
    \\    return a
    \\def unnamed():
    \\    p = provider(fields = [])
    \\    return isinstance(1, p)
    \\
;

test "provider: a provider names the type of its instances in an annotation, a builtin's and one `provider()` made once a global names it (defect: `RunInfo` or `MyInfo` refused as a type)" {
    const defs = type_defs;
    try expectShows(defs, "pick(MyInfo(x = 1), RunInfo(), DefaultInfo()).x", "1");
    try expectShowsRefused(defs, "pick(MyInfo(x = 1), 1)", "Value `1` of type `int` does not match the type annotation `RunInfo | None` for argument `b`");
    try expectShowsRefused(defs, "pick(1)", "Value `1` of type `int` does not match the type annotation `MyInfo` for argument `a`");
}

test "provider: a provider type, a builtin's or one provider() made, is a typing.Callable, and a value that cannot be called is not (defect: the prelude's `ctor: typing.Callable` refusing CCompilerInfo)" {
    const defs = foo ++
        \\def take(ctor: typing.Callable):
        \\    return ctor
        \\
    ;
    try expectShows(defs, "[take(FooInfo)(b = \"x\"), take(RunInfo)(args = [\"a\"])]", "[FooInfo(a=3, b=\"x\"), RunInfo(args=cmd_args(\"a\"))]");
    try expectShowsRefused(defs, "take(1)", "Value `1` of type `int` does not match the type annotation `typing.Callable` for argument `ctor`");
}

test "provider: isinstance of a provider is whether the value is an instance of it, a builtin's or one `provider()` made" {
    try expectShows(type_defs, "[isinstance(MyInfo(x = 1), MyInfo), isinstance(OtherInfo(y = 1), MyInfo), isinstance(RunInfo(), RunInfo), isinstance(MyInfo(x = 1), RunInfo), isinstance(RunInfo(), MyInfo), isinstance(1, MyInfo), isinstance(1, RunInfo)]", "[True, False, True, False, False, False, False]");
}

test "provider: a provider no global names yet names no type" {
    try expectShowsRefused(type_defs, "unnamed()", "Type `provider(fields={})` is not a valid type annotation");
}

test "provider: cmd_args, CommandExecutorConfig, ValidationSpec and RequiredTestLocalResource name the type of the values they make (defect: refused as types)" {
    const defs =
        \\def takes(c: cmd_args | None = None, e: CommandExecutorConfig | None = None, v: ValidationSpec | None = None, r: RequiredTestLocalResource | None = None):
        \\    return 1
        \\
    ;
    try expectShows(defs, "takes(cmd_args(\"a\"))", "1");
    try expectShowsRefused(defs, "takes(c = 1)", "Value `1` of type `int` does not match the type annotation `cmd_args | None` for argument `c`");
    try refusedOnce(defs, "takes(e = 1)", "Value `1` of type `int` does not match the type annotation `CommandExecutorConfig | None` for argument `e`");
    try refusedOnce(defs, "takes(v = 1)", "Value `1` of type `int` does not match the type annotation `ValidationSpec | None` for argument `v`");
    try refusedOnce(defs, "takes(r = 1)", "Value `1` of type `int` does not match the type annotation `RequiredTestLocalResource | None` for argument `r`");
}

/// `expectShowsRefused`, analysed once: for a refusal whose code a swept one shares.
fn refusedOnce(comptime defs: []const u8, comptime expr: []const u8, comptime message: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const fs = shows(defs, expr);
    try t.expectEqualStrings("error: " ++ message, try kit.outcome(arena.allocator(), &fs, "//pkg:t", false));
}

test "provider: the type of a builtin provider admits an instance of that provider engine/config made, and no other value" {
    const platform = config.providers.named("PlatformInfo");
    const values = [_]eval.value.Value{ .none, .none };
    const made: config.providers.Instance = .{ .provider = platform, .fields = .{ .names = config.providers.fieldNames(platform), .values = &values } };
    const ty = analysis.provider.builtinType("PlatformInfo");
    try t.expect(ty.matches(made.toValue()));
    const other = analysis.provider.builtinType("ConfigurationInfo");
    try t.expect(!other.matches(made.toValue()));
    try t.expect(!ty.matches(.none));
}
