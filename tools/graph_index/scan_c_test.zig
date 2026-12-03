//! The C and C++ scanner (scan_c.zig): which statements at the top level of a file are definitions, what is public in a header and nothing
//! in a source file, how `extern "C"`, `namespace` and function bodies end a statement, and what is not a definition.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const scan = @import("scan.zig");

fn found(c: *kit.Case, name: []const u8, text: []const u8, positions: bool) ![]const u8 {
    return kit.showDefs(c, try scan.scan(c.a(), .c, name, text), positions);
}

const unit =
    \\#ifndef X_H
    \\#define X_H
    \\#define MAX(a, b) ((a) > (b) ? (a) : (b))
    \\#define VERSION 3
    \\#include <stdio.h>
    \\extern "C" {
    \\typedef struct point { int x; int y; } point_t;
    \\typedef int (*callback_t)(int);
    \\typedef void fn_t(int);
    \\typedef unsigned long ulong_t;
    \\typedef struct { int a; } anon_t;
    \\struct node { struct node *next; };
    \\struct fwd;
    \\union u { int a; float b; };
    \\enum color { RED, GREEN };
    \\enum class Mode : int { A };
    \\class Widget : public Base { int x; };
    \\int add(int a, int b);
    \\static int helper(int a) { return a; }
    \\static inline int inl(int a) { return a; }
    \\int mul(int a, int b) { return a * b; }
    \\extern int counter;
    \\int global = foo(1);
    \\struct node *make(void);
    \\int (*fp)(int);
    \\DECLARE(x);
    \\int use(void) __attribute__((unused));
    \\const char *name(void);
    \\unsigned long (*pick)(int);
    \\int *(x);
    \\}
    \\namespace ns { int hidden(int); }
    \\int after_ns(int);
    \\void tail(void)
;

test "a header: what it declares is public unless it says static" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings(
        \\X_H macro pub
        \\MAX macro pub
        \\VERSION macro pub
        \\point_t type pub
        \\callback_t type pub
        \\fn_t type pub
        \\ulong_t type pub
        \\anon_t type pub
        \\node type pub
        \\fwd type pub
        \\u type pub
        \\color type pub
        \\Mode type pub
        \\Widget type pub
        \\add fn pub
        \\helper fn priv
        \\inl fn priv
        \\mul fn pub
        \\make fn pub
        \\use fn pub
        \\name fn pub
        \\after_ns fn pub
        \\tail fn pub
        \\
    , try found(&c, "inc/x.h", unit, false));
    // the other header extensions
    for ([_][]const u8{ "a.hh", "a.hpp", "a.hxx" }) |name| {
        const got = try found(&c, name, "int f(void);", false);
        try t.expectEqualStrings("f fn pub\n", got);
    }
}

test "a source file defines the same names and none of them is public" {
    var c = kit.Case.init();
    defer c.deinit();
    const got = try found(&c, "src/x.c", unit, false);
    try t.expect(std.mem.indexOf(u8, got, " pub\n") == null);
    try t.expectEqual(@as(usize, 23), std.mem.count(u8, got, "\n"));
    for ([_][]const u8{ "a.cc", "a.cpp", "a.cxx", "noext" }) |name| {
        try t.expectEqualStrings("f fn priv\n", try found(&c, name, "int f(void);", false));
    }
}

test "the position of a name is its line and byte column" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("M macro pub 0:8\nadd fn pub 1:4\nT type pub 2:12\n", try found(&c, "a.h", "#define M 1\nint add(int a);\ntypedef int T;", true));
}

test "extern \"C\" without braces is a linkage and the declaration after it is the statement" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("cfun fn pub\n", try found(&c, "a.h", "extern \"C\" int cfun(void);", false));
    try t.expectEqualStrings("t type pub\nf fn pub\n", try found(&c, "a.h", "extern \"C++\" {\ntypedef int t;\nint f(void);\n}", false));
    try t.expectEqualStrings("x fn pub\n", try found(&c, "a.h", "extern int x(void);", false));
}

test "a block that starts a statement does not end it" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("y fn pub\n", try found(&c, "a.h", "{ int x; } int y(void);", false));
}

test "a statement that is not a definition" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("", try found(&c, "a.h", "", false));
    try t.expectEqualStrings("", try found(&c, "a.h", ";", false));
    try t.expectEqualStrings("", try found(&c, "a.h", "int x;", false));
    try t.expectEqualStrings("", try found(&c, "a.h", "int x = f(1);", false));
    try t.expectEqualStrings("", try found(&c, "a.h", "struct;", false));
    try t.expectEqualStrings("", try found(&c, "a.h", "struct x", false));
    try t.expectEqualStrings("", try found(&c, "a.h", "enum { A, B };", false));
    try t.expectEqualStrings("", try found(&c, "a.h", "typedef;", false));
    try t.expectEqualStrings("", try found(&c, "a.h", "typedef (*)(int);", false));
    try t.expectEqualStrings("", try found(&c, "a.h", "typedef (", false));
    try t.expectEqualStrings("", try found(&c, "a.h", "int *(x);", false));
    try t.expectEqualStrings("", try found(&c, "a.h", "F(x);", false));
    try t.expectEqualStrings("", try found(&c, "a.h", "int (*fp)(int);", false));
    try t.expectEqualStrings("", try found(&c, "a.h", "unsigned long (*f)(int);", false));
    try t.expectEqualStrings("int type pub\n", try found(&c, "a.h", "typedef int;", false));
    try t.expectEqualStrings("p type pub\n", try found(&c, "a.h", "typedef void (*p)(void) __attribute__((x));", false));
    try t.expectEqualStrings("g fn pub\n", try found(&c, "a.h", "extern int g(void);\nint v = 3;", false));
}

test "a body inside a body, and a macro inside a function, are not seen" {
    var c = kit.Case.init();
    defer c.deinit();
    const text =
        \\int f(void) {
        \\#define LOCAL 1
        \\    struct inner { int a; };
        \\    if (x) { return 1; }
        \\    char c = '}';
        \\    const char *s = "}";
        \\    return 0;
        \\}
        \\int g(void);
    ;
    try t.expectEqualStrings("f fn pub\ng fn pub\n", try found(&c, "a.h", text, false));
}

test "a failed allocation ends the scan as out of memory" {
    var c = kit.Case.init();
    defer c.deinit();
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = index, .resize_fail_index = 0 });
        if (scan.scan(failing.allocator(), .c, "a.h", "#define M 1\nint f(void);\nstruct s { int a; };")) |defs| {
            try t.expect(!failing.has_induced_failure);
            try t.expectEqual(@as(usize, 3), defs.len);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
        if (index > 200) return error.NeverSucceeded;
    }
    try t.expect(index > 0);
}

test "no text, or only a storage word or a type keyword at the end of the text, is no definition" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("", try found(&c, "x.h", "", false));
    try t.expectEqualStrings("", try found(&c, "x.h", "static", false));
    try t.expectEqualStrings("", try found(&c, "x.h", "struct", false));
}
