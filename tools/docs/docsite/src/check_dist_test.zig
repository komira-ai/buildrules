//! check_dist.zig: check_dist_every_code_has_a_fixture, each fixture site of testdata/check_dist (README.md there) refused with exactly
//! the refusals of its expect.json and the clean one not at all, read from memory and from disk; budget_default_values_table; the kinds
//! of file; the refusals of a page and their messages; each budget at its edge; the order of the refusals and a repeat given once; a
//! dist that cannot be read; every allocation failing; and the browser scripts of tools/docs/browser, as tsc compiles them, in the
//! clean site: refused nothing, and refused script-api, at its line, once an eval or a fetch call is added to one of them.
//!
//! check_dist_fails_on_unlinked_skill_file, and the kinds of file under skills/. A fixture holds no tarball: the test writes the tarball
//! of each skill tree of a fixture site from that tree (skill_tgz_test.zig), or from the tree of `pass` when its expect.json says
//! `stale_tarball`.
//!
//! The fixtures are given as `check_dist/` of the directory BUILDRULES_TEST_WORK, which the build rule hands a test its data in
//! (rules/zig/zig.bzl), and the compiled scripts as `browser/` of it; docsite itself reads no environment variable.

const std = @import("std");
const cd = @import("check_dist.zig");
const llms_lint = @import("llms_lint.zig");
const tgz = @import("skill_tgz_test.zig");
const t = std.testing;
const Allocator = std.mem.Allocator;

const Want = struct { code: []const u8, file: []const u8, line: u32 };
/// `stale_tarball`: the tarball of each skill is written from the tree of `pass`, not from the fixture's own.
const Expect = struct { remove: []const []const u8 = &.{}, stale_tarball: bool = false, refusals: []const Want };

/// The directory of the fixture sites.
fn fixtures(a: Allocator) !std.fs.Dir {
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    return std.fs.cwd().openDir(try std.fs.path.join(a, &.{ work, "check_dist" }), .{ .iterate = true });
}

/// The names of the directories of `root`, sorted.
fn names(a: Allocator, root: std.fs.Dir) ![]const []const u8 {
    var list: std.ArrayList([]const u8) = .empty;
    var it = root.iterate();
    while (try it.next()) |e| {
        if (!std.mem.eql(u8, e.name, "README.md")) try list.append(a, try a.dupe(u8, e.name));
    }
    std.mem.sort([]const u8, list.items, {}, lessThan);
    return list.items;
}

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// The files of the fixture directory `name`, without its expect.json.
fn filesOf(a: Allocator, root: std.fs.Dir, name: []const u8) ![]const cd.File {
    var d = try root.openDir(name, .{ .iterate = true });
    defer d.close();
    const read = switch (try llms_lint.read(a, d)) {
        .files => |f| f,
        .failed => return error.FixtureUnreadable,
    };
    var out: std.ArrayList(cd.File) = .empty;
    for (read) |f| {
        if (!std.mem.eql(u8, f.path, "expect.json")) try out.append(a, f);
    }
    return out.items;
}

fn expectOf(a: Allocator, root: std.fs.Dir, name: []const u8) !Expect {
    const bytes = try root.readFileAlloc(a, try std.fs.path.join(a, &.{ name, "expect.json" }), 1 << 20);
    return std.json.parseFromSliceLeaky(Expect, a, bytes, .{});
}

/// The site of the fixture `name`: the files of `pass`, less those its expect.json removes (each a file of `pass`), each replaced by
/// or added to from its own.
fn siteOf(a: Allocator, root: std.fs.Dir, name: []const u8, expect: Expect) ![]const cd.File {
    const base = try filesOf(a, root, "pass");
    if (std.mem.eql(u8, name, "pass")) return withTarballs(a, base, base);
    for (expect.remove) |r| try t.expect(findFile(base, r) != null);
    const own = try filesOf(a, root, name);
    var out: std.ArrayList(cd.File) = .empty;
    for (base) |f| {
        if (contains(expect.remove, f.path) or findFile(own, f.path) != null) continue;
        try out.append(a, f);
    }
    try out.appendSlice(a, own);
    return withTarballs(a, out.items, if (expect.stale_tarball) base else out.items);
}

/// `files`, and the tarball `skills/<name>.tar.gz` of each skill tree `skills/<name>/` of `trees`, written from that tree.
fn withTarballs(a: Allocator, files: []const cd.File, trees: []const cd.File) ![]const cd.File {
    var out: std.ArrayList(cd.File) = .empty;
    try out.appendSlice(a, files);
    var skill_names: std.ArrayList([]const u8) = .empty;
    for (trees) |f| {
        if (!std.mem.startsWith(u8, f.path, "skills/")) continue;
        const rest = f.path["skills/".len..];
        const slash = std.mem.indexOfScalar(u8, rest, '/') orelse continue;
        if (!contains(skill_names.items, rest[0..slash])) try skill_names.append(a, rest[0..slash]);
    }
    for (skill_names.items) |name| {
        try out.append(a, .{ .path = try std.fmt.allocPrint(a, "skills/{s}.tar.gz", .{name}), .bytes = try tgz.ofDist(a, name, trees) });
    }
    return out.items;
}

fn contains(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

fn findFile(files: []const cd.File, path: []const u8) ?cd.File {
    for (files) |f| if (std.mem.eql(u8, f.path, path)) return f;
    return null;
}

/// `check` on every allocation failing in turn: each failure is `error.OutOfMemory`, and the first run that fails none completes.
fn everyAllocationFails(files: []const cd.File) !void {
    var n: usize = 0;
    while (true) : (n += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        betweenRuns();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = n });
        if (cd.check(failing.allocator(), files)) |_| {
            try t.expect(!failing.has_induced_failure);
            return;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

/// Writes `files` under `dir`.
fn writeTree(dir: std.fs.Dir, files: []const cd.File) !void {
    for (files) |f| {
        if (std.fs.path.dirname(f.path)) |d| try dir.makePath(d);
        try dir.writeFile(.{ .sub_path = f.path, .data = f.bytes });
    }
}

test "check_dist_every_code_has_a_fixture" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try fixtures(a);
    defer root.close();
    const dirs = try names(a, root);
    inline for (@typeInfo(cd.Code).@"enum".fields) |f| {
        if (!contains(dirs, f.name)) {
            std.debug.print("the code {s} has no fixture directory\n", .{f.name});
            return error.CodeWithoutFixture;
        }
    }
    for (dirs) |d| {
        if (!std.mem.eql(u8, d, "pass") and std.meta.stringToEnum(cd.Code, d) == null) {
            std.debug.print("the fixture directory {s} is of no code\n", .{d});
            return error.FixtureOfNoCode;
        }
    }
    try t.expect(contains(dirs, "pass"));
}

test "each fixture site is refused with exactly the refusals of its expect.json, of its own code alone; pass with none" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try fixtures(a);
    defer root.close();
    for (try names(a, root)) |name| {
        errdefer std.debug.print("in the fixture {s}\n", .{name});
        const expect = try expectOf(a, root, name);
        const files = try siteOf(a, root, name, expect);
        const got = try cd.check(a, files);
        errdefer for (got) |g| std.debug.print("{s} gave: {s}\n", .{ name, cd.format(a, g) catch "" });
        try t.expectEqual(expect.refusals.len, got.len);
        for (expect.refusals, got) |w, g| {
            try t.expectEqualStrings(w.code, @tagName(g.code));
            try t.expectEqualStrings(w.file, g.file);
            try t.expectEqual(w.line, g.line);
            try t.expect(g.message.len > 0);
            try t.expectEqualStrings(name, w.code);
        }
        try t.expect(std.mem.eql(u8, name, "pass") or expect.refusals.len > 0);
        // The same site written to disk and read by `lint` gives the same refusals.
        var tmp = t.tmpDir(.{ .iterate = true });
        defer tmp.cleanup();
        try writeTree(tmp.dir, files);
        const disk = (try cd.lint(a, tmp.dir)).refusals;
        try t.expectEqual(got.len, disk.len);
        for (got, disk) |x, y| try t.expectEqualStrings(try cd.format(a, x), try cd.format(a, y));
        try everyAllocationFails(files);
    }
}

test "budget_default_values_table" {
    // Written by hand: each budget and its bytes.
    const want = [_]struct { []const u8, usize }{
        .{ "page", 524288 },
        .{ "script", 65536 },
        .{ "page_scripts", 131072 },
        .{ "sheet", 24576 },
        .{ "page_sheets", 40960 },
    };
    const decls = @typeInfo(cd.budgets).@"struct".decls;
    try t.expectEqual(want.len, decls.len);
    inline for (decls, 0..) |d, k| {
        try t.expectEqualStrings(want[k][0], d.name);
        try t.expectEqual(want[k][1], @field(cd.budgets, d.name));
    }
}

/// Every refusal of `files`, each `code file:line: message`.
fn lines(a: Allocator, files: []const cd.File) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (try cd.check(a, files)) |r| try out.append(a, try std.fmt.allocPrint(a, "{s} {s}:{d}: {s}", .{ @tagName(r.code), r.file, r.line, r.message }));
    return out.items;
}

/// The refusals of `files` of the codes `codes`, as `lines` writes them, are exactly `want`; and every allocation fails cleanly.
fn expectCodes(files: []const cd.File, codes: []const cd.Code, want: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var got: std.ArrayList([]const u8) = .empty;
    for (try lines(a, files)) |l| {
        for (codes) |c| {
            if (std.mem.startsWith(u8, l, @tagName(c)) and l[@tagName(c).len] == ' ') try got.append(a, l);
        }
    }
    for (want, 0..) |w, k| {
        if (k < got.items.len) try t.expectEqualStrings(w, got.items[k]);
    }
    try t.expectEqual(want.len, got.items.len);
    try everyAllocationFails(files);
}

test "file-kind: what dist publishes outside examples/ and skills/, its four files at the root alone, style sheets and scripts under assets/ alone, and no HTML under examples/ or skills/" {
    const files = [_]cd.File{
        .{ .path = "a.txt", .bytes = "" },
        .{ .path = "x.css", .bytes = "" },
        .{ .path = "x.js", .bytes = "" },
        .{ .path = "docs/page.htm", .bytes = "" },
        .{ .path = "docs/llms.txt", .bytes = "" },
        .{ .path = "examples/p.html", .bytes = "" },
        .{ .path = "examples/x.bin", .bytes = "\x00" },
        .{ .path = "examples/x.css", .bytes = "" },
        .{ .path = "skills/s/SKILL.md", .bytes = "[a](a.html) [x](examples/x.css) [b](examples/x.bin)" },
        .{ .path = "skills/s/a.html", .bytes = "" },
        .{ .path = "skills/s/examples/x.bin", .bytes = "\x00" },
        .{ .path = "skills/s/examples/x.css", .bytes = "" },
        .{ .path = "assets/h/s.css", .bytes = "" },
        .{ .path = "assets/h/m.js", .bytes = "" },
        .{ .path = "llms.txt", .bytes = "" },
        .{ .path = "robots.txt", .bytes = "" },
        .{ .path = "sitemap.xml", .bytes = "" },
        .{ .path = "docs/robots.txt", .bytes = "" },
        .{ .path = "docs/x.md", .bytes = "" },
    };
    const other = "a file dist does not publish: outside examples/ and skills/ it holds .html, .md, .css and .js files, and at its root llms.txt, llms-full.txt, robots.txt and sitemap.xml";
    try expectCodes(&files, &.{ .@"file-kind", .required }, &.{
        "file-kind a.txt:0: " ++ other,
        "file-kind docs/llms.txt:0: " ++ other,
        "file-kind docs/page.htm:0: " ++ other,
        "file-kind docs/robots.txt:0: " ++ other,
        "file-kind examples/p.html:0: an HTML file under examples/, which would be served as a page no check reads",
        "required index.html:0: dist has no index.html, which every site holds",
        "required llms-full.txt:0: dist has no llms-full.txt, which every site holds",
        "file-kind skills/s/a.html:0: an HTML file under skills/, which would be served as a page no check reads",
        "file-kind x.css:0: a style sheet outside assets/",
        "file-kind x.js:0: a script outside assets/",
    });
}

test "check_dist_fails_on_unlinked_skill_file" {
    // The clean site with one file added to its skill that nothing links, and the tarball written from the tree it is in, so the two
    // agree: the file alone is refused, skill-tree, by its path, and nothing else is.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var root = try fixtures(a);
    defer root.close();
    const pass = try filesOf(a, root, "pass");
    try t.expectEqual(@as(usize, 0), (try lines(a, try withTarballs(a, pass, pass))).len);
    const site = try std.mem.concat(a, cd.File, &.{ pass, &[_]cd.File{.{ .path = "skills/demo/examples/unlinked.toml", .bytes = "x = 1\n" }} });
    const got = try lines(a, try withTarballs(a, site, site));
    try t.expectEqual(@as(usize, 1), got.len);
    try t.expectEqualStrings("skill-tree skills/demo/examples/unlinked.toml:0: no chain of links from skills/demo/SKILL.md reaches the file: " ++
        "each file of a skill is linked from SKILL.md or from a page it links", got[0]);
}

const page =
    \\<!DOCTYPE html>
    \\<title>P</title><title>Q</title>
    \\<script src="/assets/h/m.js" src="/assets/h/m.js"></script>
    \\<script src="/x.js"></script>
    \\<script></script>
    \\<script src="/assets/h/m.js">x</script>
    \\<style>p{}</style>
    \\<p style="x" onload="y" on="z" class="c">
    \\<a href="javascript:x">j</a><img src="https://e.example/i.png"><a href="https://e.example/">ok</a>
    \\<form action="/f"></form>
    \\<link rel="stylesheet" href="https://e.example/s.css">
    \\<a href="&nbsp;">u</a>
    \\<p>1 < 2</p>
;

test "the refusals of a page, each with its line and message" {
    const files = [_]cd.File{
        .{ .path = "page.html", .bytes = page },
        .{ .path = "assets/h/m.js", .bytes = "" },
        .{ .path = "notitle.html", .bytes = "<p>no title</p>" },
    };
    try expectCodes(&files, &.{ .@"html-scan", .title, .@"script-inline", .@"style-inline", .@"handler-attr", .@"url-scheme", .origin, .csp }, &.{
        "title notitle.html:0: 0 <title> elements; a page has one",
        "title page.html:2: 2 <title> elements; a page has one",
        "script-inline page.html:3: a <script> without one src under /assets/",
        "script-inline page.html:4: a <script> without one src under /assets/",
        "script-inline page.html:5: a <script> without one src under /assets/",
        "script-inline page.html:6: an inline <script>: the policy runs no script written into a page",
        "style-inline page.html:7: a <style> element",
        "style-inline page.html:8: a style attribute on <p>",
        "handler-attr page.html:8: an event-handler attribute onload on <p>",
        "url-scheme page.html:9: href=`javascript:x` on <a> runs script or holds a document, or cannot be decoded",
        "origin page.html:9: src=`https://e.example/i.png` on <img> names another origin; only a link may leave the site",
        "csp page.html:10: a <form>, governed by form-action 'none', which does not allow the site itself",
        "origin page.html:11: href=`https://e.example/s.css` on <link> names another origin; only a link may leave the site",
        "url-scheme page.html:12: href=`&nbsp;` on <a> runs script or holds a document, or cannot be decoded",
        "html-scan page.html:13: the `<` of `< 2</p>` starts no tag, comment or doctype; a browser reads it as text or as a comment",
    });
}

test "each budget at its edge: a file one byte over, and what one page loads" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const fill = struct {
        fn f(al: Allocator, head: []const u8, size: usize) ![]const u8 {
            const b = try al.alloc(u8, size);
            @memset(b, 'x');
            @memcpy(b[0..head.len], head);
            return b;
        }
    }.f;
    const big_page = "<title>t</title><!-- ";
    const head =
        \\<title>t</title>
        \\<link rel="stylesheet" href="/assets/h/a.css">
        \\<link rel="Alternate Stylesheet" href="/assets/h/b.css">
        \\<link rel="stylesheet">
        \\<link href="/assets/h/a.css">
        \\<link rel="stylesheet" href="https://e.example/c.css">
        \\<link rel="stylesheet" href="/assets/h/none.css">
        \\<script src="/assets/h/m.js"></script>
        \\<script src="/assets/h/none.js"></script>
        \\<script src="/assets/../../x.js"></script>
    ;
    const files = [_]cd.File{
        .{ .path = "big.html", .bytes = try std.mem.concat(a, u8, &.{ try fill(a, big_page, cd.budgets.page + 1 - 4), " -->" }) },
        .{ .path = "edge.html", .bytes = try std.mem.concat(a, u8, &.{ try fill(a, big_page, cd.budgets.page - 4), " -->" }) },
        .{ .path = "loads.html", .bytes = head },
        .{ .path = "assets/h/a.css", .bytes = try fill(a, "/* ", cd.budgets.sheet + 1) },
        .{ .path = "assets/h/b.css", .bytes = try fill(a, "/* ", cd.budgets.page_sheets - cd.budgets.sheet) },
        .{ .path = "assets/h/m.js", .bytes = try fill(a, "import './n.js';\n//", cd.budgets.script + 1) },
        .{ .path = "assets/h/n.js", .bytes = try fill(a, "import './m.js'; import './o.js';\n//", 40000) },
        .{ .path = "assets/h/o.js", .bytes = try fill(a, "import './p1.js'; import './p2.js'; import './p3.js'; import './p4.js'; import './p5.js'; import './p6.js'; import './p7.js'; import './p8.js'; import './p9.js';\n//", 30000) },
    };
    try expectCodes(&files, &.{.budget}, &.{
        "budget assets/h/a.css:0: a style sheet of 24577 bytes; the budget is 24576",
        "budget assets/h/m.js:0: a script of 65537 bytes; the budget is 65536",
        "budget big.html:0: a page of 524289 bytes; the budget is 524288",
        "budget loads.html:0: the page links 40961 bytes of style sheets; the budget is 40960",
        "budget loads.html:0: the page loads 135537 bytes of scripts; the budget is 131072",
    });
}

test "a repeat is given once, and the refusals are in the order of file, line, code and message" {
    try expectCodes(&.{
        .{ .path = "assets/h/s.css", .bytes = "body { background: #fff; }\na { color: var(--nope); }\n" },
        .{ .path = "assets/h/m.js", .bytes = "eval(x); fetch(y);\nimport '../../../up.js';\nimport './gone.js';" },
    }, &.{ .contrast, .@"script-api", .@"link-dead" }, &.{
        "link-dead assets/h/m.js:0: the script imports `../up.js`, which dist does not hold",
        "link-dead assets/h/m.js:0: the script imports `assets/h/gone.js`, which dist does not hold",
        "script-api assets/h/m.js:1: the script uses eval, which the policy or the rule of no markup from a string refuses",
        "script-api assets/h/m.js:1: the script uses fetch, which the policy or the rule of no markup from a string refuses",
        "contrast assets/h/s.css:2: the colour var(--nope) of `a` names --nope, which no :root declares, so its contrast cannot be known",
    });
}

test "format: with its line, and without one for a whole file" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("twin: a.html:3: m", try cd.format(a, .{ .code = .twin, .file = "a.html", .line = 3, .message = "m" }));
    try t.expectEqualStrings("orphan: a.html: m", try cd.format(a, .{ .code = .orphan, .file = "a.html", .line = 0, .message = "m" }));
}

test "lint: a dist with a file that cannot be read fails, by the file's name" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var tmp = t.tmpDir(.{ .iterate = true });
    defer tmp.cleanup();
    try tmp.dir.symLink("nowhere.html", "gone.html", .{});
    try t.expectEqualStrings("cannot read `gone.html` of dist: FileNotFound", (try cd.lint(arena.allocator(), tmp.dir)).failed);
    var n: usize = 0;
    while (true) : (n += 1) {
        var inner = std.heap.ArenaAllocator.init(t.allocator);
        defer inner.deinit();
        betweenRuns();
        var failing = t.FailingAllocator.init(inner.allocator(), .{ .fail_index = n });
        if (cd.lint(failing.allocator(), tmp.dir)) |_| {
            try t.expect(!failing.has_induced_failure);
            break;
        } else |err| try t.expectEqual(error.OutOfMemory, err);
    }
}

/// The clean fixture site with the browser scripts of tools/docs/browser beside its own, as tsc compiles them (`browser/` of the
/// work directory, //tools/docs/browser:scripts), the one named `changed` with `tail` added at its end.
fn withBrowserScripts(a: Allocator, changed: []const u8, tail: []const u8) ![]const cd.File {
    var root = try fixtures(a);
    defer root.close();
    const work = try std.process.getEnvVarOwned(a, "BUILDRULES_TEST_WORK");
    var out: std.ArrayList(cd.File) = .empty;
    try out.appendSlice(a, try siteOf(a, root, "pass", .{ .refusals = &.{} }));
    for ([_][]const u8{ "copy.js", "docs-menu.js" }) |name| {
        var bytes = try std.fs.cwd().readFileAlloc(a, try std.fs.path.join(a, &.{ work, "browser", name }), 1 << 20);
        if (std.mem.eql(u8, name, changed)) bytes = try std.mem.concat(a, u8, &.{ bytes, tail });
        try out.append(a, .{ .path = try std.fmt.allocPrint(a, "assets/fedcba9876543210/{s}", .{name}), .bytes = bytes });
    }
    return out.items;
}

/// The line `tail` starts on when it is added to the end of `name` in `files`.
fn lineAfter(files: []const cd.File, name: []const u8) usize {
    const f = findFile(files, name).?;
    return std.mem.count(u8, f.bytes, "\n") + 1;
}

test "compiled_browser_scripts_pass_check_dist" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try withBrowserScripts(a, "", "");
    try t.expectEqual(@as(usize, 0), (try lines(a, files)).len);
}

test "eval_in_script_fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try withBrowserScripts(a, "copy.js", "eval('1');\n");
    const line = lineAfter(try withBrowserScripts(a, "", ""), "assets/fedcba9876543210/copy.js");
    const want = try std.fmt.allocPrint(a, "script-api assets/fedcba9876543210/copy.js:{d}: the script uses eval, which the policy or the rule of no markup from a string refuses", .{line});
    const got = try lines(a, files);
    try t.expectEqual(@as(usize, 1), got.len);
    try t.expectEqualStrings(want, got[0]);
}

test "fetch_in_script_fails" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const files = try withBrowserScripts(a, "docs-menu.js", "fetch('/x');\n");
    const line = lineAfter(try withBrowserScripts(a, "", ""), "assets/fedcba9876543210/docs-menu.js");
    const want = try std.fmt.allocPrint(a, "script-api assets/fedcba9876543210/docs-menu.js:{d}: the script uses fetch, which the policy or the rule of no markup from a string refuses", .{line});
    const got = try lines(a, files);
    try t.expectEqual(@as(usize, 1), got.len);
    try t.expectEqualStrings(want, got[0]);
}

/// The coverage runner's step between runs (rules/coverage/README.md, `saturateCounters`): a block that runs once in each of the many
/// runs of a sweep must not count round to zero. Nothing under zig's own test runner.
fn betweenRuns() void {
    const root = @import("root");
    if (@hasDecl(root, "saturateCounters")) root.saturateCounters();
}
