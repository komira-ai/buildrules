// SPDX-License-Identifier: Apache-2.0
//! What the gate holds docblocks to (README.md): its families of codes, each with the directory of its fixtures and the verb that runs
//! them, the language runners and the fixtures each must have, and the command line that runs one fixture. Pure: no I/O.
//!
//! The codes are docblocks' own enums, read when the gate is compiled (`docblocks_codes`, tools/docs/docblocks/src/codes.zig), so a code
//! added to docblocks is a code the gate asks a fixture of with nothing else to change.

const std = @import("std");
const codes = @import("docblocks_codes");
const Allocator = std.mem.Allocator;

/// The verb of docblocks that runs the fixtures of a family.
pub const Verb = enum { manifest, links, run };

/// Where a report names what a fixture is of: a refusal's `code` (the `refusals` and `listed` arrays), or a row's `class` (`rows`).
pub const Key = enum { code, class };

/// A family of codes: each has a fixture under `root` (a directory of the fixture tree) whose expect.json names it.
pub const Family = struct {
    /// What the codes are, as a fault names them.
    name: []const u8,
    root: []const u8,
    verb: Verb,
    key: Key,
    codes: []const []const u8,
};

/// The tags of the enum `E`, in its order.
pub fn names(comptime E: type) [@typeInfo(E).@"enum".fields.len][]const u8 {
    var out: [@typeInfo(E).@"enum".fields.len][]const u8 = undefined;
    inline for (@typeInfo(E).@"enum".fields, &out) |f, *n| n.* = f.name;
    return out;
}

/// The families of docblocks.
pub const families = [_]Family{
    .{ .name = "manifest", .root = "manifest/refused", .verb = .manifest, .key = .code, .codes = &names(codes.manifest) },
    .{ .name = "toml", .root = "toml/refused", .verb = .manifest, .key = .code, .codes = &names(codes.toml) },
    .{ .name = "links", .root = "links", .verb = .links, .key = .code, .codes = &(names(codes.links) ++ [_][]const u8{codes.listed}) },
    .{ .name = "fence", .root = "fence", .verb = .run, .key = .code, .codes = &names(codes.fence) },
    .{ .name = "run class", .root = "classes", .verb = .run, .key = .class, .codes = &names(codes.class) },
};

/// The languages of docblocks' runner table, in its order.
pub const languages = blk: {
    var list: [codes.languages.len][]const u8 = undefined;
    for (codes.languages, &list) |l, *n| n.* = l.name;
    const out = list;
    break :blk &out;
};

/// The directory of the language fixtures in the fixture tree: `<langs>/<language>/<case>/`, each with `page.md` and `expect.txt`.
pub const langs = "langs";

/// The fixtures every language must have: a page that passes, one with a syntax error and one whose block fails when it runs.
pub const cases = [_][]const u8{ "pass", "syntax_error", "run_error" };

/// The files of a language fixture: the page, and the rows it gives, written by hand.
pub const case_files = [_][]const u8{ "page.md", "expect.txt" };

/// What a fixture directory holds, as the gate found it: its files (paths relative to it, `/` between parts, sorted), the lines of
/// its `bind.txt` (the bindings the build gives a manifest fixture, `NAME=KIND` a line), and the first line of its `cli.txt` (the
/// program whose command reference the build writes for a manifest fixture), when it has one.
pub const Listing = struct {
    files: []const []const u8,
    binds: []const []const u8 = &.{},
    cli_reference: ?[]const u8 = null,
};

/// The programs and paths of one run of docblocks on a fixture: docblocks itself, the fixture runner (the language `fixture` of a
/// `run` fixture, and its Mojo compiler, which never runs: a page that holds a mojo block is refused before a block runs), and where the
/// report and the work directory go. Absolute paths: the run's working directory is the fixture.
pub const Paths = struct {
    docblocks: []const u8,
    runner: []const u8,
    report: []const u8,
    work: []const u8,
};

/// A page of a manifest fixture: every Markdown file, as the build passes every Markdown file under the roots.
fn manifestPage(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".md");
}

/// A page of a links fixture: the Markdown files under `docs/`, and `README.md`.
fn linksPage(path: []const u8) bool {
    return std.mem.endsWith(u8, path, ".md") and (std.mem.startsWith(u8, path, "docs/") or std.mem.eql(u8, path, "README.md"));
}

/// Whether a links fixture has the example root `examples`: a file under it.
fn hasExamples(files: []const []const u8) bool {
    for (files) |f| {
        if (std.mem.startsWith(u8, f, "examples/")) return true;
    }
    return false;
}

/// The command line of docblocks on a fixture of `verb` that holds `listing`, run in the fixture's directory:
///
///     manifest --docs docs.toml --report REPORT [--page <every .md>] [--bind <each line of bind.txt>] [--cli-reference <cli.txt>]
///     links --docs docs.toml --report REPORT [--page <docs/**.md, README.md>] [--example-root examples]
///     run --docs docs.toml --page page.md --work WORK --report REPORT --runner fixture=RUNNER --runner absent=no-such-runner --mojo RUNNER
///
/// `absent` is a runner that is not there, for the class `refused`.
pub fn argv(alloc: Allocator, verb: Verb, listing: Listing, p: Paths) Allocator.Error![]const []const u8 {
    // The words are allocated once, as many as they can be (the fixed words of `run` are the most, 16, and a manifest fixture's
    // `--cli-reference` and its name two more), so the one branch on a failed
    // allocation is here.
    const runner = try std.fmt.allocPrint(alloc, "fixture={s}", .{p.runner});
    var out = try std.ArrayList([]const u8).initCapacity(alloc, 18 + listing.files.len + listing.binds.len);
    out.appendSliceAssumeCapacity(&.{ p.docblocks, @tagName(verb), "--docs", "docs.toml", "--report", p.report });
    switch (verb) {
        .run => out.appendSliceAssumeCapacity(&.{ "--page", "page.md", "--work", p.work, "--runner", runner, "--runner", "absent=no-such-runner", "--mojo", p.runner }),
        .manifest, .links => {
            const page = if (verb == .manifest) &manifestPage else &linksPage;
            var pages: usize = 0;
            for (listing.files) |f| {
                if (!page(f)) continue;
                if (pages == 0) out.appendAssumeCapacity("--page");
                out.appendAssumeCapacity(f);
                pages += 1;
            }
            if (verb == .manifest and listing.binds.len > 0) {
                out.appendAssumeCapacity("--bind");
                out.appendSliceAssumeCapacity(listing.binds);
            }
            if (verb == .manifest) {
                if (listing.cli_reference) |name| out.appendSliceAssumeCapacity(&.{ "--cli-reference", name });
            }
            if (verb == .links and hasExamples(listing.files)) out.appendSliceAssumeCapacity(&.{ "--example-root", "examples" });
        },
    }
    return out.items;
}
