//! `TransitionInfo` (transition_info.zig) as an implementation makes it (provider_test `expectShows`, each also run with allocations
//! refused): its fields, its types and the check of its `impl`'s signature, with Buck2's words.

const std = @import("std");
const pt = @import("provider_test.zig");
const kit = @import("kit_test.zig");
const expectShows = pt.expectShows;
const expectShowsRefused = pt.expectShowsRefused;

/// Top-level functions an `impl` may be: one with no annotation, one annotated as Buck2's signature has it, one that takes other
/// parameters (Buck2 takes it too), and one with `**kwargs`.
const defs =
    \\def _plain(platform):
    \\    return platform
    \\def _typed(platform: PlatformInfo, attrs: struct) -> PlatformInfo:
    \\    return platform
    \\def _other(takes, three, args):
    \\    return takes
    \\def _any(**kwargs) -> PlatformInfo | None:
    \\    return None
    \\
;

/// The type of `impl`, as Buck2 writes it.
const impl_type = "typing.Callable[\"*, platform: PlatformInfo, attrs: struct(..) = ...\", PlatformInfo]";

const mismatch = "Error unpacking value for parameter `impl` of type `" ++ impl_type ++ "\n\nCaused by:\n    Callable of type `function` does not match the expected signature `" ++ impl_type ++ "`";

test "transition info: impl is required and kept, attrs defaults to None; both fields are read back, the instance written in their order" {
    try expectShows(defs, "TransitionInfo(impl = _plain)", "TransitionInfo(impl=<function _plain>, attrs=None)");
    try expectShows(defs, "TransitionInfo(impl = _typed, attrs = [\"a\", \"b\"])", "TransitionInfo(impl=<function _typed>, attrs=[\"a\", \"b\"])");
    try expectShows(defs, "TransitionInfo(impl = _typed, attrs = (\"a\",)).attrs", "(\"a\",)");
    try expectShows(defs, "TransitionInfo(impl = _plain).impl == _plain", "True");
    try expectShows(defs, "TransitionInfo(impl = _other, attrs = None).attrs", "None");
    try expectShows(defs, "[type(TransitionInfo), type(TransitionInfo(impl = _plain)), repr(TransitionInfo)]", "[\"transition_info_callable\", \"TransitionInfo\", \"TransitionInfo\"]");
}

test "transition info: a builtin, a function that takes kwargs and one whose return annotation admits a PlatformInfo are each an impl" {
    const fs = pt.shows(defs, "TransitionInfo(impl = len)");
    try kit.expectOutcome(&fs, "//pkg:t", "storable false: Providers([" ++ pt.default_info ++ ", OutInfo(out=TransitionInfo(impl=<built-in function len>, attrs=None))])");
    try expectShows(defs, "TransitionInfo(impl = _any).attrs", "None");
}

test "transition info: a lambda impl, a closure, is kept and makes the collection one a store cannot keep" {
    const fs = pt.shows(defs, "TransitionInfo(impl = lambda platform: platform)");
    try kit.expectOutcome(&fs, "//pkg:t", "storable false: Providers([" ++ pt.default_info ++ ", OutInfo(out=TransitionInfo(impl=<function lambda>, attrs=None))])");
}

test "transition info: an impl that is no callable, attrs that are no list or tuple of str, and a missing impl are refused with Buck2's words" {
    try expectShowsRefused(defs, "TransitionInfo(impl = 1)", "Type of parameter `impl` doesn't match, expected `" ++ impl_type ++ "`, actual `int (repr: 1)`");
    try expectShowsRefused(defs, "TransitionInfo(impl = _plain, attrs = \"a\")", "Type of parameter `attrs` doesn't match, expected `None | list[str] | tuple[str, ...]`, actual `string (repr: \"a\")`");
    try expectShowsRefused(defs, "TransitionInfo(impl = _plain, attrs = [1])", "Type of parameter `attrs` doesn't match, expected `None | list[str] | tuple[str, ...]`, actual `list (repr: [1])`");
    try expectShowsRefused(defs, "TransitionInfo()", "TransitionInfo: missing argument for impl");
    try expectShowsRefused(defs, "TransitionInfo(_plain)", "TransitionInfo: got 1 arguments, want at most 0");
    try expectShowsRefused(defs, "TransitionInfo(impl = _plain, refs = {})", "TransitionInfo: unexpected keyword argument \"refs\"");
}

test "transition info: a function whose return annotation, or whose platform or attrs annotation, cannot be Buck2's signature is refused" {
    try expectShowsRefused("def _f(platform, attrs) -> str:\n    return \"\"\n", "TransitionInfo(impl = _f)", mismatch);
    try expectShowsRefused("def _f(platform: str):\n    return platform\n", "TransitionInfo(impl = _f)", mismatch);
    try expectShowsRefused("def _f(platform, attrs: int):\n    return platform\n", "TransitionInfo(impl = _f)", mismatch);
}

test "transition info: a function's *args and **kwargs are not its platform or attrs, whatever their annotation" {
    try expectShows("def _f(*platform, **attrs):\n    return platform\n", "TransitionInfo(impl = _f).attrs", "None");
}
