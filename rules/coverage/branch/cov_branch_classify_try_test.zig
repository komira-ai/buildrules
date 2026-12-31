//! cov_branch_classify's `try:` cases on fixtures/try.ll and t.mojo, on
//! fixtures/g.ll and g.mojo, and on fixtures/w.ll and w.mojo and u.ll and
//! u.mojo (README.md#tests, "try"), numbered 12 to 12j.
//! Each runs the shipped executable (cov_branch_classify_harness.zig) and
//! says the defect it catches.

const std = @import("std");
const h = @import("cov_branch_classify_harness.zig");

/// try.ll with `add` after each line `at`.
fn tinsert(c: *h.Case, at: []const u8, add: []const []const u8) !h.Ir {
    var e = try h.Ir.of(c.a(), h.try_ll);
    try e.insertAfter(at, add);
    return e;
}

/// try.ll with the prefix `old` of a line replaced (sed 's/^old/new/').
fn tvariant(c: *h.Case, old: []const u8, new: []const u8) !h.Ir {
    var e = try h.Ir.of(c.a(), h.try_ll);
    try e.subStart(old, new);
    return e;
}

/// The lines starting with `prefix` moved to the end (sed '/^prefix/d'
/// then the line appended): metadata inserted mid-function by tinsert.
fn metaLast(e: *h.Ir, prefix: []const u8, line: []const u8) ![]const u8 {
    try e.drop(prefix, .prefix);
    try e.append(&.{line});
    return e.text();
}

// 12. A `try:` body (README.md, "try"), on try.ll and t.mojo: the golden
// output, byte for byte. Each raising call's error check in a `try:` body
// of its function is a decision of two arms, arm 0 the call returned
// (LLVM's false), arm 1 it raised into the handler (true): a call's `i1`
// (6,14), the field 0 of its `{ i1, ... }` (5,14), a Dict subscript's `[`
// (7,15), an inlined raising callee's flag, a phi of its `if`'s condition
// (8,17), a phi of a call's flag (9,17), a call in a nested `try:` (11,19),
// one in the `except` body of a `try` inside another's body (13,19), a
// one-line `try: return f(x)` (35,18), one that never ran (28,22: `-`), and
// the raising right operand of an `and` (49,23), whose error check tests a
// phi of the and's result shape: the `if` (49,9) is the and's test, not the
// `try` decision (as rules.ll's 74,12, in a `try:` body), and a callee
// inlined from another file whose flag is a phi of `true` and `false`
// arriving from its raise path and its return (56,30, as a Parquet reader's
// ULEB128 decoder inlined). A String's destructor and a select at
// 5,14 stay compiler-made, so does the error check of a call in an
// `except` (17), an `else` (19) or after the `try` (22), in a `def` nested
// in a `try:` body (27), in a `with` body (33), and after a triple-quoted
// string holding `try:` (41). Catches, named below: the rule removed (no
// `try` record); the scope ignored (a call outside a `try:` body recorded);
// the arms in LLVM's order (5,14 is 5,2); the clause rule (an
// `except`/`else` body read as the `try`'s); the `def` boundary; the
// triple-quoted lines, or a signature's continuation lines (64: `) raises
// -> Int:` has the `def`'s indentation), read as statements; a `try`
// decision taken as an and/or's test (49,16's right operand derived from
// 49,23).
test "12 try golden: try.ll gives try.golden.info byte for byte" {
    var c = try h.Case.init("try golden");
    defer c.deinit();
    const r = try c.run(h.try_ll);
    try r.exits(0);
    try r.golden(h.try_golden, "the output differs from fixtures/try.golden.info");
    try r.says("1 measured file(s): 16 source decision(s) (if 3, elif 0, while 0, and 1, or 0, for-in 0, try 12; 1 right operand(s) derived, 0 and/or result(s) no test reads, 0 a second test of one decision), 9 compiler-made (String lifetime 1, + 0, call( 8, [ 0, // 0, % 0) not written; 1 branch(es) outside the measured sources");
    try std.testing.expectEqual(@as(usize, 24), h.count(try r.output(), ":try:", .contains)); // not twelve try decisions of two arms (the rule removed, or the scope ignored)
    try r.has("BRDA:49,16:rhs:0/1,0,1", "try and and: 49,16's right operand is not 1 true (derived from the call's try decision, not the if)");
    try r.has("BRDA:5,14:try:0/1,0,5", "try arms: 5,14 arm 0 (the call returned) is not 5 (arms in LLVM's order)");
    try r.has("BRDA:13,19:try:0/1,1,0", "nested try: 13,19 (an inner except body, in the outer try body) is not a try decision");
    for ([_][]const u8{ "BRDA:17,", "BRDA:19,", "BRDA:22,", "BRDA:27,", "BRDA:33,", "BRDA:41,", "BRDA:64," }) |p| {
        try r.lacks(p, "try scope: a call outside a try body (except, else, after, nested def, with, after a quoted try:, a nested def whose signature runs over lines) was recorded");
    }
}

// 12a. In a `try:` body a br at a call, `[` or `+` that is not a raising
// call's error flag is refused (whether it is the call's error check is not
// known); so is a phi whose value is not inlined at the call, or whose
// constants arrive from no block of a callee inlined there (catches: such a
// phi accepted without that evidence), or say `true` from a block that is
// not the callee's raise path; `try` and `with` keep no branch of their
// own. Catches: the refusal dropped (any br at a call in a try body dropped
// or taken); the inlined-at check of the phi dropped; `try` or `with` taken
// as a token.
test "12a a br at a call in a try body not on its flag: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    const e = try tinsert(&c, "  %6 = extractvalue { i1, i64 } %5, 0, !dbg !410", &.{ "  %900 = icmp slt i64 %0, 0, !dbg !410", "  br i1 %900, label %9, label %14, !dbg !410, !prof !480" });
    _ = try c.refused("try, a call's br not on its flag", "src/pkg/t.mojo:5:14: a br at 'f(' in a try body that is not a raising call's error flag", try e.text());
}

test "12a a br at '+' in a try body: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    const loc = "!439 = !DILocation(line: 11, column: 22, scope: !403)";
    var e = try tinsert(&c, "  %32 = extractvalue { i1, i64 } %31, 0, !dbg !418", &.{ "  %900 = icmp slt i64 %0, 0, !dbg !439", "  br i1 %900, label %33, label %36, !dbg !439, !prof !480", loc });
    _ = try c.refused("try, a br at '+'", "src/pkg/t.mojo:11:22: a br at '+' in a try body that is not a raising call's error flag", try metaLast(&e, "!439 = ", loc));
}

test "12a a phi of code inlined elsewhere: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    const e = try tvariant(&c, "!414 = !DILocation(line: 44, column: 10, scope: !409, inlinedAt: !413)", "!414 = !DILocation(line: 44, column: 10, scope: !409, inlinedAt: !421)");
    _ = try c.refused("try, a phi of code inlined elsewhere", "src/pkg/t.mojo:8:17: a br at 'inl(' in a try body that is not a raising call's error flag", try e.text());
}

test "12a constants from no block of the inlined callee: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    var e = try tvariant(&c, "!455 = !DILocation(line: 283, column: 17, scope: !459, inlinedAt: !452)", "!455 = !DILocation(line: 57, column: 5, scope: !451)");
    try e.subStart("!456 = !DILocation(line: 292, column: 9, scope: !459, inlinedAt: !452)", "!456 = !DILocation(line: 56, column: 9, scope: !451)");
    _ = try e.find(0, e.lines.items.len, "!455 = !DILocation(line: 57, column: 5, scope: !451)");
    _ = try e.find(0, e.lines.items.len, "!456 = !DILocation(line: 56, column: 9, scope: !451)");
    _ = try c.refused("try, constants from no callee block", "src/pkg/t.mojo:56:30: a br at 'read_uleb128(' in a try body that is not a raising call's error flag", try e.text());
}

// The constants swapped: `true` arrives from the callee's return, `false`
// from its raise path (the block calling the raise hook). Read as a flag,
// its arms would swap; it is refused. Catches: the polarity check dropped.
test "12a constants of the wrong polarity: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    var e = try h.Ir.of(c.a(), h.try_ll);
    try e.subExact("  %7 = phi i1 [ false, %5 ], [ true, %4 ], !dbg !452", "  %7 = phi i1 [ true, %5 ], [ false, %4 ], !dbg !452");
    _ = try c.refused("try, constants of the wrong polarity", "src/pkg/t.mojo:56:30: a br at 'read_uleb128(' in a try body that is not a raising call's error flag", try e.text());
}

// Both constants `true`, one from the raise path and one from the return:
// the raise block's `true` is there, but the return's says raised too.
// Catches: the polarity check dropped alone (the `true` from the raise block
// still required).
test "12a true from the return too: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    var e = try h.Ir.of(c.a(), h.try_ll);
    try e.subExact("  %7 = phi i1 [ false, %5 ], [ true, %4 ], !dbg !452", "  %7 = phi i1 [ true, %5 ], [ true, %4 ], !dbg !452");
    _ = try c.refused("try, true from the return too", "src/pkg/t.mojo:56:30: a br at 'read_uleb128(' in a try body that is not a raising call's error flag", try e.text());
}

// 12b. Brackets that do not balance in a measured file: which lines are
// continuations cannot be told, so whether a call is in a `try:` body
// cannot either; refused once, naming the file and the line. Catches: the
// refusal removed (every later line skipped, inTry false: the calls in
// `try:` bodies read as the compiler's, silently).
test "12b brackets never closed: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    try c.source("t", h.t_src ++ "    v = f(\n");
    _ = try c.refused("unbalanced, never closed", "src/pkg/t.mojo: the brackets of the file do not balance (a bracket line 68 opens is never closed)", h.try_ll);
}

test "12b a bracket closed twice: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    try c.source("t", h.t_src ++ "    )\n");
    _ = try c.refused("unbalanced, closed twice", "src/pkg/t.mojo: the brackets of the file do not balance (line 68 closes a bracket no line opened)", h.try_ll);
}

test "12b a br at 'try': refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    const loc = "!440 = !DILocation(line: 4, column: 5, scope: !403)";
    var e = try tinsert(&c, "  %15 = call i1 @\"pkg::t::touch\"(i64 %0, ptr %3), !dbg !411", &.{ "  br i1 %15, label %90, label %16, !dbg !440, !prof !482", loc });
    _ = try c.refused("try keyword", "src/pkg/t.mojo:4:5: a br at 'try' is neither", try metaLast(&e, "!440 = ", loc));
}

test "12b a br at 'with': refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    const e = try tvariant(&c, "  br i1 %4, label %5, label %5, !dbg !432, !prof !489", "  br i1 %4, label %5, label %5, !dbg !433, !prof !489");
    _ = try c.refused("with keyword", "src/pkg/t.mojo:32:5: a br at 'with' is neither", try e.text());
}

// 12c. A `try` decision is no test of an and/or's result (README.md,
// "try"), even one that ran as many times as the left operand: in `ands`
// (49,16) the call's error check tests the flag phi beside the result, here
// given the counts of a br after the join (7, as the left operand's 4 + 3),
// and the `if` (49,9) is the test. Catches: a `try` decision taken as a test
// (the right operand derived from the error check: 0 true, 4 false).
test "12c a try decision is no test of an and's result" {
    var c = try h.Case.init("try, no test");
    defer c.deinit();
    var e = try h.Ir.of(c.a(), h.try_ll);
    try e.subLine("!492 = ", "!492 = !{!\"branch_weights\", i32 0, i32 7}");
    const r = try c.run(try e.text());
    try r.exits(0);
    try r.has("BRDA:49,16:rhs:0/1,0,1", "try, no test: 49,16's right operand is not the if's 1 true (derived from the try's error check)");
    try r.has("BRDA:49,16:rhs:0/1,1,3", "try, no test: 49,16's right operand is not 4-1 false");
}

// ---- g.ll: Mojo 1.3.0's IR of a raising callee inlined in a `try:` body --

/// g.ll names the standard library in the layout Mojo has since 1.1, and its
/// test file, which is not measured.
const G_FLAGS = h.IO ++ h.MAP ++ [_][]const u8{ "--stdlib", "Mojo/stdlib/", "--exclude", "Mojo/stdlib/", "--exclude-file", "<unknown>", "--exclude-file", "tests/test_g.mojo" };

const G_SUMMARY = "1 measured file(s): 4 source decision(s) (if 1, elif 0, while 0, and 0, or 1, for-in 0, try 2; 1 right operand(s) derived, 0 and/or result(s) no test reads, 0 a second test of one decision), 11 compiler-made (String lifetime 8, + 0, call( 3, [ 0, // 0, % 0) not written; 4 branch(es) outside the measured sources";

const g_refusal = "src/pkg/g.mojo:116:21: a br at 'add(' in a try body that is not a raising call's error flag";

/// In the first copy of `try_add` (from `try_incr`, 185:24): the call of
/// `get_or_create_ptr` in the inlined `add` (94:43, inlined at 116:21), its
/// error flag, and the br at 116:21 on that flag.
const g_call = "  %47 = call { i1, ptr } @\"std::ffi::__init__::_Global::get_or_create_ptr()\"(ptr %21), !dbg !45608";
const g_flag = "  %48 = extractvalue { i1, ptr } %47, 0, !dbg !45608";
const g_br = "  br i1 %48, label %56, label %97, !dbg !45573, !prof !67896";

fn gClassify(c: *h.Case, ir: []const u8) !h.Run {
    try c.write("v.ll", ir);
    return c.exec(&G_FLAGS);
}

/// g.ll with each line equal to `old` replaced by `new`.
fn gVariant(c: *h.Case, old: []const u8, new: []const u8) !h.Ir {
    var e = try h.Ir.of(c.a(), h.g_ll);
    try e.subExact(old, new);
    return e;
}

fn gRefused(c: *h.Case, ir: []const u8) !void {
    const r = try gClassify(c, ir);
    try r.exits(1);
    try r.says(g_refusal);
    try r.nothing_written();
}

// 12d. `_entry_hammer` holds two copies of `try_add`'s `try:` body (116:21),
// each with `add` inlined. In the first, `try_incr`'s (slot 0), `add`'s
// bounds check is folded away, and the br at 116:21 tests field 0 of the
// `{ i1, ptr }` `get_or_create_ptr` returns, a call at 94:43 in `add`'s code
// inlined there, not at 116:21: the call raised. In the second the flag is a
// phi of that call's flag and `true` from the bounds check's raise (the phi
// rule of 12). Both are the `try` decision of 116:21, one decision per copy, so
// one record `try:0/1` holding both copies' counts (2 x 400000 returned,
// none raised); the String destructors at 116:21 stay compiler-made. Catches:
// the flag of a call in an inlined callee refused (as a br in a try body
// that is no error flag, at 116:21), or taken as a decision of its own.
test "12d a raising callee's call flag at the try call: g.ll gives g.golden.info byte for byte" {
    var c = try h.Case.init("inlined call flag golden");
    defer c.deinit();
    const r = try gClassify(&c, h.g_ll);
    try r.exits(0);
    try r.golden(h.g_golden, "the output differs from fixtures/g.golden.info");
    try r.says(G_SUMMARY);
    try r.has("BRDA:116,21:try:0/1,0,800000", "116,21's arm 0 (returned) does not hold both copies' counts");
    try r.has("BRDA:116,21:try:0/1,1,0", "116,21's arm 1 (raised) is not 0");
    try r.counts("BRDA:116,", 2, "116 does not hold the try's two arms alone");
}

// 12e. The br at 116:21 on anything else than the flag of a call whose
// location is inlined at it stays refused: the call at the location 116:21
// is itself inlined at (185:24, the other direction), the call at a
// location of the other copy's inlined `add` (94:43 inlined at 116:21 from
// 173:18), field 1 of the call's result, field 0 of a value no call returns
// (a load), and the flag negated (`xor ..., true`: true when the call
// returned, arms swapped). Catches: the inlined-at check dropped or
// widened to any location of the function, the field or the call not
// checked, or a value computed from the flag taken as the flag.
test "12e a br at the try call on no inlined call's flag: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    for ([_][]const u8{ "!45570", "!45645" }) |loc| {
        c.name = loc;
        const e = try gVariant(&c, g_call, try std.fmt.allocPrint(c.a(), "  %47 = call {{ i1, ptr }} @\"std::ffi::__init__::_Global::get_or_create_ptr()\"(ptr %21), !dbg {s}", .{loc}));
        try gRefused(&c, try e.text());
    }
    c.name = "field 1";
    const f1 = try gVariant(&c, g_flag, "  %48 = extractvalue { i1, ptr } %47, 1, !dbg !45608");
    try gRefused(&c, try f1.text());
    c.name = "no call";
    const ld = try gVariant(&c, g_call, "  %47 = load { i1, ptr }, ptr %21, align 8, !dbg !45608");
    try gRefused(&c, try ld.text());
    c.name = "negated";
    var x = try gVariant(&c, g_br, "  br i1 %900, label %56, label %97, !dbg !45573, !prof !67896");
    try x.insertAfter(g_flag, &.{"  %900 = xor i1 %48, true, !dbg !45608"});
    try gRefused(&c, try x.text());
}

// ---- w.ll and u.ll: two more shapes of Mojo 1.3.0's error check at a call --

/// u.ll and w.ll name the standard library in the layout Mojo has since 1.1.
const M13_FLAGS = h.IO ++ h.MAP ++ [_][]const u8{ "--stdlib", "Mojo/stdlib/", "--exclude", "Mojo/stdlib/", "--exclude-file", "<unknown>" };

fn m13Classify(c: *h.Case, ir: []const u8) !h.Run {
    try c.write("v.ll", ir);
    return c.exec(&M13_FLAGS);
}

/// Refused at `where` (each br there once at least), nothing written.
fn m13Refused(c: *h.Case, ir: []const u8, where: []const u8) !void {
    const r = try m13Classify(c, ir);
    try r.exits(1);
    try r.says(where);
    try r.nothing_written();
}

/// `fixture` with each line equal to `old` replaced by `new`.
fn m13Variant(c: *h.Case, fixture: []const u8, old: []const u8, new: []const u8) !h.Ir {
    var e = try h.Ir.of(c.a(), fixture);
    try e.subExact(old, new);
    return e;
}

const w_refusal = "src/pkg/w.mojo:55:26: a br at 'fire(' in a try body that is not a raising call's error flag";

/// In w.ll: `ErasedHook.fire` (w.src 34, inlined at 55:26) calls the
/// function pointer it loads; the br at 55:26 tests the `i1` that indirect
/// call returns.
const w_call = "  %178 = call i1 %176(ptr %177, i16 %169, ptr %21), !dbg !49350";
const w_br = "  br i1 %178, label %180, label %185, !dbg !49193";

// 12f. `_fire_idle_hook`'s `try:` body is `slot.fire(wid)` (55:26), and
// `fire` is `@always_inline`: its call of the hook's function pointer, an
// indirect `call i1 %f(...)` at 34:21 inlined at 55:26, returns the error
// flag the br at 55:26 tests. That br is the `try` decision of 55:26, which
// never ran in the test this IR is of (`-`); the `if` (48) and the `while`
// (53) stay decisions, the String destructors at 59 compiler-made. Catches:
// the indirect call's flag refused (as a br in a try body that is no error
// flag), or taken as a decision of another kind.
test "12f an inlined indirect call's i1 at the try call: w.ll gives w.golden.info byte for byte" {
    var c = try h.Case.init("inlined indirect call golden");
    defer c.deinit();
    const r = try m13Classify(&c, h.w_ll);
    try r.exits(0);
    try r.golden(h.w_golden, "the output differs from fixtures/w.golden.info");
    try r.says("1 measured file(s): 3 source decision(s) (if 1, elif 0, while 1, and 0, or 0, for-in 0, try 1; 0 right operand(s) derived, 0 and/or result(s) no test reads, 0 a second test of one decision), 12 compiler-made (String lifetime 12, + 0, call( 0, [ 0, // 0, % 0) not written; 4 branch(es) outside the measured sources");
}

// 12g. The br at 55:26 given counts, 3 taken (LLVM's true: the hook raised)
// and 5 not: arm 0, returned, is 5, arm 1, raised, is 3, the call written
// `call` or `tail call`. Catches: the arms in LLVM's order (the flag read as
// true when the call returned), a `tail call` refused.
test "12g an inlined indirect call's i1: the arms are returned, then raised" {
    var c = try h.Case.init("inlined indirect call arms");
    defer c.deinit();
    var e = try m13Variant(&c, h.w_ll, w_br, "  br i1 %178, label %180, label %185, !dbg !49193, !prof !900000");
    try e.append(&.{"!900000 = !{!\"branch_weights\", i32 3, i32 5}"});
    const r = try m13Classify(&c, try e.text());
    try r.exits(0);
    try r.has("BRDA:55,26:try:0/1,0,5", "55,26's arm 0 (returned) is not 5");
    try r.has("BRDA:55,26:try:0/1,1,3", "55,26's arm 1 (raised) is not 3");
    // The same call marked `tail`: the same flag.
    c.name = "inlined indirect tail call arms";
    try e.subExact(w_call, "  %178 = tail call i1 %176(ptr %177, i16 %169, ptr %21), !dbg !49350");
    const t = try m13Classify(&c, try e.text());
    try t.exits(0);
    try t.has("BRDA:55,26:try:0/1,0,5", "a tail call: 55,26's arm 0 (returned) is not 5");
    try t.has("BRDA:55,26:try:0/1,1,3", "a tail call: 55,26's arm 1 (raised) is not 3");
}

// 12h. The br at 55:26 on an `i1` that is not the indirect call's own
// result, or of a call not in code inlined there, stays refused: the `i1` a
// direct call returns (a function returning a user `Bool`, inlined there:
// `ready()`), a user `Bool` loaded from memory (a struct's field), the
// indirect call at the br's own location (no callee inlined there) or at a
// location of the `while` (53:9, not inlined at 55:26), and the flag negated
// (`xor ..., true`: true when the call returned, arms swapped). Catches: any
// `i1` call inlined at the br taken, the inlined-at check dropped or widened,
// or a value computed from the flag taken as the flag.
test "12h a br at the try call on no inlined indirect call's i1: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    c.name = "a direct call's Bool";
    const direct = try m13Variant(&c, h.w_ll, w_call, "  %178 = call i1 @\"pkg::w::ready()\"(ptr %177, i16 %169), !dbg !49350");
    try m13Refused(&c, try direct.text(), w_refusal);
    c.name = "a loaded Bool";
    const loaded = try m13Variant(&c, h.w_ll, w_call, "  %178 = load i1, ptr %177, align 1, !dbg !49350");
    try m13Refused(&c, try loaded.text(), w_refusal);
    for ([_][]const u8{ "!49193", "!49345" }) |loc| {
        c.name = loc;
        const e = try m13Variant(&c, h.w_ll, w_call, try std.fmt.allocPrint(c.a(), "  %178 = call i1 %176(ptr %177, i16 %169, ptr %21), !dbg {s}", .{loc}));
        try m13Refused(&c, try e.text(), w_refusal);
    }
    c.name = "negated";
    var x = try m13Variant(&c, h.w_ll, w_br, "  br i1 %900, label %180, label %185, !dbg !49193");
    try x.insertAfter(w_call, &.{"  %900 = xor i1 %178, true, !dbg !49350"});
    try m13Refused(&c, try x.text(), w_refusal);
}

const u_refusal = "src/pkg/u.mojo:14:34: a br at 'StringSlice(' in a try body that is not a raising call's error flag";

/// In u.ll: `StringSlice(from_utf8=...)` (14:34) raises a typed error. Its
/// result is `{ { i64, i64 }, i8 }`, the value or the error and an i8 that
/// is 0 when it raised; both brs at 14:34 test that i8 against 0.
const u_call = "  %314 = call { { i64, i64 }, i8 } @\"std::collections::string::string_span::StringSpan::__init__()\"({ ptr, i64 } %313), !dbg !59761";
const u_field = "  %315 = extractvalue { { i64, i64 }, i8 } %314, 1, !dbg !59761";
const u_test = "  %316 = icmp eq i8 %315, 0, !dbg !59761";

// 12i. `hpack_octets_to_string`'s `try:` body returns
// `String(StringSlice(from_utf8=Span(octets)))`: the br at 14:34 tests
// `icmp eq i8 (extractvalue { { i64, i64 }, i8 } %c, 1), 0`, `%c` the
// constructor's call at 14:34, true when it raised (the handler's path).
// It is the `try` decision of 14:34, its arms returned 63 and raised 4
// (LLVM's weights 4 true, 63 false); the second br on the same test after
// the join is a second test of that decision, not another; the handler's
// `for` (17:23) stays a decision. Catches: the typed raise's flag refused
// (as a br in a try body that is no error flag), the arms in LLVM's order,
// or the second br counted as a decision of its own.
test "12i a typed raise's i8 tested at the try call: u.ll gives u.golden.info byte for byte" {
    var c = try h.Case.init("typed raise golden");
    defer c.deinit();
    const r = try m13Classify(&c, h.u_ll);
    try r.exits(0);
    try r.golden(h.u_golden, "the output differs from fixtures/u.golden.info");
    try r.says("1 measured file(s): 4 source decision(s) (if 0, elif 0, while 0, and 0, or 0, for-in 2, try 2; 0 right operand(s) derived, 0 and/or result(s) no test reads, 2 a second test of one decision), 4 compiler-made (String lifetime 4, + 0, call( 0, [ 0, // 0, % 0) not written; 31 branch(es) outside the measured sources");
    try r.has("BRDA:14,34:try:0/1,0,63", "14,34's arm 0 (returned) is not 63 (arms in LLVM's order)");
    try r.has("BRDA:14,34:try:0/1,1,4", "14,34's arm 1 (raised) is not 4");
    try r.counts("BRDA:14,", 2, "14 does not hold the try's two arms alone");
}

// 12j. The br at 14:34 on an i8 that is not a typed raise's flag stays
// refused: the i8 field of a user struct `{ i64, i8 }` a call returns (its
// first field no aggregate), or of a struct of three fields (more than the
// payload and the flag: `{ { i64, i64 }, i8, i8 }`, and
// `{ { { i64 }, i64 }, { i64 }, i8 }`, an i8 last after two aggregates), field 1 of a value no call returns (a load of such
// a struct), the call at another location (14:22, `String(`), the i8
// compared `ne` 0 (true when the call returned: arms swapped) or `eq` 1.
// Catches: any i8 field of a call's result taken, the type, the call, its
// location, the comparison or the constant not checked.
test "12j a br at the try call on no typed raise's i8: refused" {
    var c = try h.Case.init("");
    defer c.deinit();
    const Edit = struct { name: []const u8, old: []const u8, new: []const u8, also_old: ?[]const u8 = null, also_new: ?[]const u8 = null };
    const edits = [_]Edit{
        .{ .name = "a user struct { i64, i8 }", .old = u_call, .new = "  %314 = call { i64, i8 } @\"pkg::u::pair()\"({ ptr, i64 } %313), !dbg !59761", .also_old = u_field, .also_new = "  %315 = extractvalue { i64, i8 } %314, 1, !dbg !59761" },
        .{ .name = "three fields, the i8 second", .old = u_call, .new = "  %314 = call { { i64, i64 }, i8, i8 } @\"pkg::u::triple()\"({ ptr, i64 } %313), !dbg !59761", .also_old = u_field, .also_new = "  %315 = extractvalue { { i64, i64 }, i8, i8 } %314, 1, !dbg !59761" },
        .{ .name = "three fields, the i8 last", .old = u_call, .new = "  %314 = call { { { i64 }, i64 }, { i64 }, i8 } @\"pkg::u::triple()\"({ ptr, i64 } %313), !dbg !59761", .also_old = u_field, .also_new = "  %315 = extractvalue { { { i64 }, i64 }, { i64 }, i8 } %314, 1, !dbg !59761" },
        .{ .name = "no call", .old = u_call, .new = "  %314 = load { { i64, i64 }, i8 }, ptr %272, align 8, !dbg !59761" },
        .{ .name = "another location", .old = u_call, .new = "  %314 = call { { i64, i64 }, i8 } @\"std::collections::string::string_span::StringSpan::__init__()\"({ ptr, i64 } %313), !dbg !59769" },
        .{ .name = "ne 0", .old = u_test, .new = "  %316 = icmp ne i8 %315, 0, !dbg !59761" },
        .{ .name = "eq 1", .old = u_test, .new = "  %316 = icmp eq i8 %315, 1, !dbg !59761" },
    };
    for (edits) |ed| {
        c.name = ed.name;
        var e = try m13Variant(&c, h.u_ll, ed.old, ed.new);
        if (ed.also_old) |o| try e.subExact(o, ed.also_new.?);
        try m13Refused(&c, try e.text(), u_refusal);
    }
}
