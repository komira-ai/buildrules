//! cov_branch_classify's cases on fixtures/kept.ll and k.mojo (README.md#tests,
//! "A raising call's result kept"), numbered 16 to 16b: the select Mojo 1.2.0
//! writes at a call returned from an arm of an `if`/`elif` chain, when the
//! callee is an inlined raising function that calls a raising function.
//! kept.ll is one function of the IR Mojo 1.2.0 made of k.mojo (the harness
//! says what was renamed). Each runs the shipped executable
//! (cov_branch_classify_harness.zig) and says the defect it catches.

const std = @import("std");
const h = @import("cov_branch_classify_harness.zig");

/// kept.ll names the standard library in Mojo 1.1's and 1.2's layout.
const FLAGS = h.IO ++ h.MAP ++ [_][]const u8{ "--stdlib", "Mojo/stdlib/", "--exclude", "Mojo/stdlib/", "--exclude-file", "<unknown>" };

const SUMMARY = "1 measured file(s): 2 source decision(s) (if 1, elif 1, while 0, and 0, or 0, for-in 0, try 0; 0 right operand(s) derived, 0 and/or result(s) no test reads, 0 a second test of one decision), 5 compiler-made (String lifetime 0, + 0, call( 5, [ 0, // 0, % 0) not written; 0 branch(es) outside the measured sources";

/// The two selects, at `return _C2.read()` (65:20) and `return _C1.read()`
/// (64:24), and the one-value phis carrying the call's error flag to them.
const sel65 = "  %47 = select i1 %45, i64 %29, i64 %46, !dbg !26212, !prof !28230";
const phi65 = "  %45 = phi i1 [ %32, %42 ], !dbg !26212";

const refusal65 = "src/pkg/k.mojo:65:20: a select at 'read(' that is not on a raising call's error flag";

fn classify(c: *h.Case, ir: []const u8) !h.Run {
    try c.write("v.ll", ir);
    return c.exec(&FLAGS);
}

/// kept.ll with each line equal to `old` replaced by `new`.
fn variant(c: *h.Case, old: []const u8, new: []const u8) ![]const u8 {
    var e = try h.Ir.of(c.a(), h.kept_ll);
    try e.subExact(old, new);
    return e.text();
}

fn refused(c: *h.Case, name: []const u8, ir: []const u8) !void {
    c.name = name;
    const r = try classify(c, ir);
    try r.exits(1);
    try r.says(refusal65);
    try r.nothing_written();
}

// 16. The IR Mojo 1.2.0 made of `values` (k.mojo 60-65): the golden output,
// byte for byte. Each arm returns `CellN.read()`, an `@always_inline`
// raising method whose `_Global.get_or_create_ptr()` call raises. The result
// of an arm reached through the `elif` test arrives as `phi i64 [ undef ]`,
// and Mojo keeps it when the call raised: `select i1 %flag, i64 <result
// before the call>, i64 <the value read>` at the `(` of `read(` (64:24,
// 65:20), `%flag` a `phi i1` forwarding field 0 of the `{ i1, ptr }` that
// get_or_create_ptr, inlined at that `(`, returns. The first arm has no
// result before it, so no select (62:24). The selects are the call's error
// handling, not decisions: the records are the `if` (61,5) and the `elif`
// (63,5) alone, and the calls' error checks (three br at 33:43) are
// compiler-made. Catches: the selects refused as "not on a raising call's
// error flag" (the classifier before this rule, which failed the coverage
// of a library built with Mojo 1.2.0); a select recorded as a decision
// (BRDA at 64,24 or 65,20).
test "16 kept golden: kept.ll gives kept.golden.info byte for byte" {
    var c = try h.Case.init("kept golden");
    defer c.deinit();
    const r = try classify(&c, h.kept_ll);
    try r.exits(0);
    try r.golden(h.kept_golden, "the output differs from fixtures/kept.golden.info");
    try r.says(SUMMARY);
    try r.lacks("BRDA:64,", "the select at 64,24 was recorded as a decision");
    try r.lacks("BRDA:65,", "the select at 65,20 was recorded as a decision");
}

// 16a. The flag reaching the select by another way: directly (no phi), and
// through two one-value phis, gives the same output. Catches: a phi
// required (a flag used as it is refused), or only one phi followed.
test "16a the flag with no phi, or through two phis: the same output" {
    var c = try h.Case.init("flag directly");
    defer c.deinit();
    var r = try classify(&c, try variant(&c, sel65, "  %47 = select i1 %32, i64 %29, i64 %46, !dbg !26212, !prof !28230"));
    try r.exits(0);
    try r.golden(h.kept_golden, "a select on the call's flag itself changed the output");
    c.name = "two phis";
    var e = try h.Ir.of(c.a(), h.kept_ll);
    try e.subExact(phi65, "  %900 = phi i1 [ %32, %42 ], !dbg !26212");
    try e.insertAfter("  %900 = phi i1 [ %32, %42 ], !dbg !26212", &.{"  %45 = phi i1 [ %900, %42 ], !dbg !26212"});
    r = try classify(&c, try e.text());
    try r.exits(0);
    try r.golden(h.kept_golden, "a flag carried through two phis changed the output");
}

// 16b. Anything else the select at 65:20 could test is refused as before:
// a phi joining the flag with another value (which arm keeps the result is
// then not known), a phi of a constant, a phi that forwards itself (no call
// is ever reached), a phi of a value the function never defines, a
// comparison (the `if`'s own `icmp`, no call's flag), the flag of the call
// inlined at the other arm's `(` (64:24, not at 65:20), and field 1 of the
// call's result. Catches: the rule widened past
// its evidence (any select at a call, any phi, a call inlined elsewhere, any
// field), or a phi cycle followed for ever.
test "16b other conditions of the select: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    try refused(&c, "a phi of two values", try variant(&c, phi65, "  %45 = phi i1 [ %32, %42 ], [ false, %2 ], !dbg !26212"));
    try refused(&c, "a phi of a constant", try variant(&c, phi65, "  %45 = phi i1 [ true, %42 ], !dbg !26212"));
    try refused(&c, "a phi of itself", try variant(&c, phi65, "  %45 = phi i1 [ %45, %42 ], !dbg !26212"));
    try refused(&c, "a phi of an undefined value", try variant(&c, phi65, "  %45 = phi i1 [ %999, %42 ], !dbg !26212"));
    try refused(&c, "a comparison", try variant(&c, phi65, "  %45 = phi i1 [ %9, %42 ], !dbg !26212"));
    try refused(&c, "the other arm's call", try variant(&c, phi65, "  %45 = phi i1 [ %54, %42 ], !dbg !26212"));
    try refused(&c, "field 1", try variant(&c, "  %32 = extractvalue { i1, ptr } %31, 0, !dbg !26230", "  %32 = extractvalue { i1, ptr } %31, 1, !dbg !26230"));
}
