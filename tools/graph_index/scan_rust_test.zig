//! The Rust scanner (scan_rust.zig): which items at the top level of a file are definitions, their kind, whether they are exactly `pub`, how
//! `#[macro_export]` makes a macro public, and the cases of a name that is not one.

const std = @import("std");
const t = std.testing;
const kit = @import("testkit.zig");
const scan = @import("scan.zig");

fn found(c: *kit.Case, text: []const u8, positions: bool) ![]const u8 {
    return kit.showDefs(c, try scan.scan(c.a(), .rust, "src/lib.rs", text), positions);
}

test "the items of a library file" {
    var c = kit.Case.init();
    defer c.deinit();
    const text =
        \\//! crate doc
        \\use std::fmt;
        \\pub fn top() {}
        \\fn private() {}
        \\pub(crate) fn restricted() {}
        \\pub(in crate::a) struct R;
        \\pub const fn cf() {}
        \\pub async fn af() {}
        \\pub unsafe fn uf() {}
        \\pub const unsafe fn cuf() {}
        \\pub extern "C" fn ef() {}
        \\pub unsafe extern "C" fn uef() {}
        \\extern "C" fn pe() {}
        \\extern crate alloc;
        \\pub struct S { x: u8 }
        \\pub enum E { A, B }
        \\pub trait T { fn m(&self); }
        \\pub union U { a: u8 }
        \\pub type Alias = u8;
        \\type Hidden = u8;
        \\pub const MAX: u8 = 1;
        \\pub static COUNT: u8 = 0;
        \\static mut MUT: u8 = 0;
        \\pub static mut PM: u8 = 0;
        \\const _: () = ();
        \\pub mod inner { pub fn nested() {} }
        \\mod hidden {}
        \\#[macro_export]
        \\macro_rules! exported { () => {} }
        \\macro_rules! local { () => {} }
        \\#[derive(Debug)]
        \\pub struct Derived;
        \\impl S { pub fn method(&self) {} }
        \\#[cfg(test)] mod tests {}
        \\pub fn lt<'a>(x: &'a str, c: char) -> char { '{' }
        \\const C: &str = "}";
        \\/* } */ const D: &str = r#"}"#;
    ;
    try t.expectEqualStrings(
        \\top fn pub
        \\private fn priv
        \\restricted fn priv
        \\R type priv
        \\cf fn pub
        \\af fn pub
        \\uf fn pub
        \\cuf fn pub
        \\ef fn pub
        \\uef fn pub
        \\pe fn priv
        \\S type pub
        \\E type pub
        \\T type pub
        \\U type pub
        \\Alias type pub
        \\Hidden type priv
        \\MAX term pub
        \\COUNT term pub
        \\MUT term priv
        \\PM term pub
        \\inner mod pub
        \\hidden mod priv
        \\exported macro pub
        \\local macro priv
        \\Derived type pub
        \\tests mod priv
        \\lt fn pub
        \\C term priv
        \\D term priv
        \\
    , try found(&c, text, false));
}

test "the attribute #[macro_export] belongs to the next item only" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("a macro pub\nb macro priv\n", try found(&c, "#[macro_export]\nmacro_rules! a { () => {} }\nmacro_rules! b { () => {} }", false));
    try t.expectEqualStrings("s type pub\nb macro priv\n", try found(&c, "#[macro_export]\npub struct s;\nmacro_rules! b { () => {} }", false));
    try t.expectEqualStrings("a macro pub\n", try found(&c, "#[doc = \"x\"]\n#[macro_export]\n#[allow(unused)]\nmacro_rules! a { () => {} }", false));
}

test "the position of a name is its line and byte column" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("f fn pub 0:7\nM term priv 1:6\nm macro priv 2:13\n", try found(&c, "pub fn f() {}\nconst M: u8 = 1;\nmacro_rules! m { () => {} }", true));
}

test "tokens that do not make an item are not definitions" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("", try found(&c, "", false));
    try t.expectEqualStrings("", try found(&c, "pub", false));
    try t.expectEqualStrings("", try found(&c, "pub unsafe", false));
    try t.expectEqualStrings("", try found(&c, "pub(crate", false));
    try t.expectEqualStrings("", try found(&c, "pub(crate)", false));
    try t.expectEqualStrings("", try found(&c, "fn", false));
    try t.expectEqualStrings("", try found(&c, "fn 1", false));
    try t.expectEqualStrings("", try found(&c, "macro_rules!", false));
    try t.expectEqualStrings("", try found(&c, "macro_rules ! 1", false));
    try t.expectEqualStrings("", try found(&c, "macro_rules foo", false));
    try t.expectEqualStrings("", try found(&c, "static mut", false));
    try t.expectEqualStrings("", try found(&c, "const", false));
    try t.expectEqualStrings("", try found(&c, "impl S { fn m() {} }", false));
    try t.expectEqualStrings("", try found(&c, "x = fn f() {};", false));
    try t.expectEqualStrings("", try found(&c, "extern crate x;", false));
}

test "a failed allocation ends the scan as out of memory" {
    var c = kit.Case.init();
    defer c.deinit();
    var index: usize = 0;
    while (true) : (index += 1) {
        var failing = t.FailingAllocator.init(c.a(), .{ .fail_index = index, .resize_fail_index = 0 });
        if (scan.scan(failing.allocator(), .rust, "f.rs", "pub fn a() {}\nconst b: u8 = 1;")) |defs| {
            try t.expect(!failing.has_induced_failure);
            try t.expectEqual(@as(usize, 2), defs.len);
            break;
        } else |e| try t.expectEqual(error.OutOfMemory, e);
        if (index > 100) return error.NeverSucceeded;
    }
    try t.expect(index > 0);
}

test "a visibility with parentheses inside parentheses ends at its own closing one and makes the item private" {
    var c = kit.Case.init();
    defer c.deinit();
    try t.expectEqualStrings("n fn priv\n", try found(&c, "pub(in a(b)) fn n() {}\n", false));
}
