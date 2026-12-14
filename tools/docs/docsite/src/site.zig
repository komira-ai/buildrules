// SPDX-License-Identifier: Apache-2.0
//! The site docs.toml describes: its name, summary, domain and language, its pages and the URL of each, the sections the navigation and
//! llms.txt list them in, and the example roots a page may link into. docs.toml is read with the TOML parser of engine/toml and decoded by
//! docblocks' schema (tools/docs/docblocks/src/schema.zig), the same reading `docblocks manifest` holds it to; a docs.toml the schema
//! refuses is not rendered, and `docblocks manifest` names every refusal. Pure: no I/O.
//!
//! The pages are the home page, then every page each `[[section]]` lists, in the order of docs.toml, each once (the home page is usually
//! in a section too), less every page `[pages] exclude` names (the page itself, or a directory it is under): the site does not publish
//! an excluded page, so no section lists it, a section all of whose pages are excluded is left out, and a link to one leaves the site
//! (links.zig). A home page that is excluded is refused, `home-excluded`: the site would have no page at `/`. The URL of a page:
//!
//! | page | URL | written to |
//! |---|---|---|
//! | `home` | `/` | `index.html` |
//! | `<dir>/index.md` or `<dir>/README.md` | `/<dir>/` (a directory's page, as GitHub shows a directory's README) | `<dir>/index.html` |
//! | `<path>.md` | `/<path>/` | `<path>/index.html` |
//!
//! and its raw twin, the Markdown an agent reads, is at the URL without its trailing `/` and with `.md` (`/index.md` for the home page);
//! each page links to it. Two pages at one URL (`docs/x.md` and `docs/x/index.md`, or `index.md` beside a home page elsewhere) are
//! refused, `page-url-twice`: one would overwrite the other in dist. So is a page at `/404.html/`, `/robots.txt/` or `/sitemap.xml/`,
//! `page-url-reserved`: dist writes a file of that name where the page's directory would be.
//!
//! The raw twins, llms.txt, llms-full.txt, sitemap.xml and robots.txt name the site by `domain`, `https://<domain>/`: a docs.toml without
//! one is refused, `domain-missing`.
//!
//! `withReference` adds the reference pages the build generates, which are no file of the tree: the command reference of `[api] cli`
//! (cli_reference) at the path `reference/cli.md`, and each API page protodoc writes from the descriptor set, `<p>` of its output, at
//! `reference/api/<p>` (`<Service>/<Method>.md`, `<Service>.md`, `<package>/<Type>.md`, `<package>.md`), so the URLs are
//! `/reference/cli/` and `/reference/api/<Service>/<Method>/`, and a link between two API pages (`../acme.v1/Req.md`) resolves as it
//! does in protodoc's output directory. The navigation's Reference section lists the command reference and each API page directly under
//! `reference/api/` (the services and packages, which link to the methods and the types); llms.txt's `## Reference` lists every
//! reference page. A page of docs.toml at a reference page's path is refused, `page-url-twice`.
//!
//! The skill of `[skill]`, when docs.toml has one, is its `name` and its `use_when`: dist.zig publishes the bundle `skillbundle assemble`
//! wrote for it under `skills/<name>/` and lists it in llms.txt by them.
//!
//! `mcpOn` reads the same docs.toml for one thing: whether it declares the MCP server of the site, `[api.mcp]`. One that does not is
//! `mcp-off`. `mcpFlags` reads it for what the server is made from: the flags of `protodoc catalog` (the descriptor set, the server's
//! name, the instructions page and the methods left out), as the text of a flags file with one `--name=value` a line.

const std = @import("std");
const toml = @import("toml");
const schema = @import("docs_schema");
const links = @import("links.zig");
const Allocator = std.mem.Allocator;

/// A section of the navigation and of llms.txt: its name, its pages (as indices into `Site.links.pages`), its `note` and whether it is
/// `optional`.
pub const Section = struct { name: []const u8, pages: []const usize, note: ?[]const u8 = null, optional: bool = false };

/// The skill of a site (`[skill]` of docs.toml): its name and when to use it, which llms.txt lists it by.
pub const Skill = struct { name: []const u8, use_when: []const u8 };

pub const Site = struct {
    /// `name` of docs.toml.
    name: []const u8,
    /// `summary` of docs.toml.
    summary: []const u8,
    /// `domain` of docs.toml: the site is `https://<domain>/`.
    domain: []const u8,
    /// `lang` of docs.toml.
    lang: []const u8,
    /// The pages, home first (see the file comment), and the example roots.
    links: links.Site,
    sections: []const Section,
    /// Whether docs.toml names `[api] protos`: the site then carries the API pages (`withReference`).
    api: bool = false,
    /// `[api] cli` of docs.toml, the binding whose command reference the site carries, or null.
    cli: ?[]const u8 = null,
    /// The reference pages (indices into `links.pages`): the command reference, then the API pages in the order of their paths.
    reference: []const usize = &.{},
    /// The reference pages the navigation lists: the command reference and the API pages directly under `reference/api/`.
    reference_nav: []const usize = &.{},
    /// The bytes of the pages that are no file of the tree: the reference pages, by their path.
    generated: []const Source = &.{},
    /// `[skill]` of docs.toml, when it has one.
    skill: ?Skill = null,
};

/// A page that is no file of the tree: its path on the site's tree and its bytes.
pub const Source = struct { path: []const u8, bytes: []const u8 };

/// The path of the command reference page.
pub const cli_page = "reference/cli.md";

/// The directory of the API pages.
pub const api_dir = "reference/api/";

/// What `load` makes of a docs.toml.
pub const Loaded = union(enum) {
    site: Site,
    /// It is not TOML, or its schema refuses it: the first fault, for exit 2.
    unusable: []const u8,
    /// Its pages cannot all be written: one line per refusal, for exit 1.
    refused: []const []const u8,
};

/// A docs.toml read: its tree and what the schema makes of it, or why it is unusable.
const Decoded = union(enum) {
    manifest: struct { root: *toml.Table, m: schema.Manifest },
    /// It is not TOML, or its schema refuses it: the first fault, for exit 2.
    unusable: []const u8,
};

/// The docs.toml `docs` (its name, for messages), whose bytes are `src`, parsed and decoded by the schema.
fn decode(alloc: Allocator, docs: []const u8, src: []const u8) Allocator.Error!Decoded {
    var parsed: toml.Report = .{};
    const root = toml.parse(alloc, src, .{}, &parsed) catch |e| switch (e) {
        error.OutOfMemory => |oom| return oom,
        error.InvalidToml => {
            const f = parsed.failure.?;
            return .{ .unusable = try std.fmt.allocPrint(alloc, "{s}:{d}: not TOML: {s}", .{ docs, f.line, f.class.message() }) };
        },
    };
    var found: schema.Found = .{ .arena = alloc };
    const m = try schema.decode(&found, docs, root);
    if (found.list.items.len > 0) {
        const r = found.list.items[0];
        return .{ .unusable = try std.fmt.allocPrint(alloc, "{s}:{d}: {s}: {s} (docblocks manifest names every refusal)", .{ r.file, r.line, r.code, r.message }) };
    }
    return .{ .manifest = .{ .root = root, .m = m } };
}

/// What `mcpOn` makes of a docs.toml.
pub const Mcp = union(enum) {
    /// It declares `[api.mcp]`: the site has an MCP server.
    on,
    /// It does not: the refusal, `mcp-off: ...`, for exit 1.
    off: []const u8,
    /// It is not TOML, or its schema refuses it: the first fault, for exit 2.
    unusable: []const u8,
};

/// The refusal `mcp-off` for the docs.toml `docs`, which declares no `[api.mcp]`.
fn offLine(alloc: Allocator, docs: []const u8) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(alloc, "mcp-off: {s} has no `[api.mcp]`: the site declares no MCP server", .{docs});
}

/// Whether the docs.toml `docs` (its name, for messages), whose bytes are `src`, declares the MCP server of the site: `[api.mcp]`, the
/// table that names it. `skill.mcp` alone does not: it says the skill points to a server, and `[api.mcp]` is what declares one.
pub fn mcpOn(alloc: Allocator, docs: []const u8, src: []const u8) Allocator.Error!Mcp {
    const m = switch (try decode(alloc, docs, src)) {
        .manifest => |d| d.m,
        .unusable => |why| return .{ .unusable = why },
    };
    if (m.api) |api| {
        if (api.mcp != null) return .on;
    }
    return .{ .off = try offLine(alloc, docs) };
}

/// What `mcpFlags` makes of a docs.toml.
pub const McpFlags = union(enum) {
    /// The flags file: one `--name=value` line each, in the order `mcpFlags` names.
    flags: []const u8,
    /// A refusal, `<code>: ...`, for exit 1: `mcp-off`, `mcp-needs-api` or `mcp-descriptors-missing`.
    refused: []const u8,
    /// It is not TOML, or its schema refuses it, or a value of the flags holds a newline: the first fault, for exit 2.
    unusable: []const u8,
};

/// One flag of the flags file.
const Item = struct { name: []const u8, value: []const u8 };

fn valueLess(_: void, a: Item, b: Item) bool {
    return std.mem.lessThan(u8, a.value, b.value);
}

/// The flags of `protodoc catalog` for the MCP server of the docs.toml `docs` (its path, for messages, and the directory its own paths
/// are relative to), whose bytes are `src`, and `descriptors`, the path of the FileDescriptorSet of `[api] protos` as the build gives it
/// (null when it gives none). In order, one line each and each ending in a newline: `--descriptors=<descriptors>`;
/// `--server=<[api.mcp] server_name, else the site's name>`; `--instructions=<the directory of docs>/<[api.mcp] instructions>` when
/// instructions are declared (the path alone when `docs` has no directory part); and `--exclude=<Service/Method>` for each key of
/// `[api.excluded]`, in byte order. Refused, in this order: no `[api.mcp]` (`mcp-off`), `[api.mcp]` without `[api]` `protos` and `cli`
/// (`mcp-needs-api`), and no `descriptors` (`mcp-descriptors-missing`). A value that holds a newline cannot be one line and is
/// unusable.
pub fn mcpFlags(alloc: Allocator, docs: []const u8, src: []const u8, descriptors: ?[]const u8) Allocator.Error!McpFlags {
    const m = switch (try decode(alloc, docs, src)) {
        .manifest => |d| d.m,
        .unusable => |why| return .{ .unusable = why },
    };
    const api = m.api orelse return .{ .refused = try offLine(alloc, docs) };
    const mcp = api.mcp orelse return .{ .refused = try offLine(alloc, docs) };
    if (api.protos.len == 0 or api.cli == null) return .{ .refused = try std.fmt.allocPrint(alloc, "mcp-needs-api: {s}: an MCP server is made " ++
        "from `[api]` `protos` and `cli`, and docs.toml has not both", .{docs}) };
    const set = descriptors orelse return .{ .refused = try std.fmt.allocPrint(alloc, "mcp-descriptors-missing: {s} declares `[api.mcp]` and " ++
        "the build gives no --descriptors (the FileDescriptorSet of `[api] protos`)", .{docs}) };
    const fixed: usize = if (mcp.instructions != null) 3 else 2;
    const items = try alloc.alloc(Item, fixed + api.excluded.len);
    items[0] = .{ .name = "descriptors", .value = set };
    items[1] = .{ .name = "server", .value = if (mcp.server_name) |n| n.text else m.name.?.text };
    if (mcp.instructions) |i| {
        const at = if (std.fs.path.dirname(docs)) |dir| try std.fs.path.join(alloc, &.{ dir, i.text }) else i.text;
        items[2] = .{ .name = "instructions", .value = at };
    }
    for (api.excluded, items[fixed..]) |e, *it| it.* = .{ .name = "exclude", .value = e.key };
    std.mem.sort(Item, items[fixed..], {}, valueLess);
    var out = std.ArrayList(u8).empty;
    for (items) |it| {
        if (std.mem.indexOfScalar(u8, it.value, '\n') != null) return .{ .unusable = try std.fmt.allocPrint(alloc, "--{s} holds a newline: " ++
            "the flags file holds one flag on each line", .{it.name}) };
        try out.print(alloc, "--{s}={s}\n", .{ it.name, it.value });
    }
    return .{ .flags = out.items };
}

/// The site of the docs.toml `docs` (its name, for messages), whose bytes are `src`.
pub fn load(alloc: Allocator, docs: []const u8, src: []const u8) Allocator.Error!Loaded {
    const decoded = switch (try decode(alloc, docs, src)) {
        .manifest => |d| d,
        .unusable => |why| return .{ .unusable = why },
    };
    const root = decoded.root;
    const m = decoded.m;
    const home = m.home.?.text;
    var pages = std.ArrayList(links.Page).empty;
    var refused = std.ArrayList([]const u8).empty;
    const domain = if (root.get("domain")) |d| d.string else blk: {
        try refused.append(alloc, try std.fmt.allocPrint(alloc, "domain-missing: {s} has no `domain`: the raw twins, llms.txt, " ++
            "llms-full.txt, sitemap.xml and robots.txt name the site by it", .{docs}));
        break :blk "";
    };
    if (excludedBy(m, home)) |e| try refused.append(alloc, try std.fmt.allocPrint(alloc, "home-excluded: {s} is the home page and " ++
        "`pages.exclude` names `{s}`: the site would have no page at /", .{ home, e }));
    _ = try add(alloc, &pages, &refused, home, home);
    var sections = std.ArrayList(Section).empty;
    for (m.sections) |s| {
        var at = std.ArrayList(usize).empty;
        for (s.pages) |p| {
            if (excludedBy(m, p.text) == null) try at.append(alloc, try add(alloc, &pages, &refused, home, p.text));
        }
        if (at.items.len == 0) continue;
        try sections.append(alloc, .{ .name = s.name.text, .pages = at.items, .note = if (s.note) |n| n.text else null, .optional = s.optional });
    }
    if (refused.items.len > 0) return .{ .refused = refused.items };
    const examples = try alloc.alloc([]const u8, m.examples.len);
    for (m.examples, examples) |e, *out| out.* = e.text;
    return .{ .site = .{
        .name = root.get("name").?.string,
        .summary = m.summary.?.text,
        .domain = domain,
        .lang = root.get("lang").?.string,
        .links = .{ .pages = pages.items, .examples = examples },
        .sections = sections.items,
        .api = if (m.api) |a| a.protos.len > 0 else false,
        .cli = if (m.api) |a| (if (a.cli) |c| c.text else null) else null,
        // The schema refuses a `[skill]` without `name` or `use_when` (skill-name-bad, skill-use-when-bad), so a decoded one has both.
        .skill = if (m.skill) |k| .{ .name = k.name.?.text, .use_when = k.use_when.?.text } else null,
    } };
}

/// What `withReference` makes of a site.
pub const Referenced = union(enum) {
    site: Site,
    /// A reference page is at the path or URL of another page: one line per refusal, for exit 1.
    refused: []const []const u8,
};

/// `s` with the reference pages: the command reference `cli` (its bytes) when there is one, then each API page of `api` (paths
/// relative to protodoc's output directory, sorted by the caller). Each is refused, `page-url-twice`, when a page of docs.toml has
/// its path or its URL, and `page-url-reserved` as any page.
pub fn withReference(alloc: Allocator, s: Site, api: []const Source, cli: ?[]const u8) Allocator.Error!Referenced {
    var pages = std.ArrayList(links.Page).empty;
    try pages.appendSlice(alloc, s.links.pages);
    var refused = std.ArrayList([]const u8).empty;
    var generated = std.ArrayList(Source).empty;
    var reference = std.ArrayList(usize).empty;
    var nav = std.ArrayList(usize).empty;
    const home = s.links.pages[0].path;
    if (cli) |bytes| try generated.append(alloc, .{ .path = cli_page, .bytes = bytes });
    for (api) |a| try generated.append(alloc, .{ .path = try std.mem.concat(alloc, u8, &.{ api_dir, a.path }), .bytes = a.bytes });
    for (generated.items) |g| {
        for (s.links.pages) |p| {
            if (std.mem.eql(u8, p.path, g.path)) try refused.append(alloc, try std.fmt.allocPrint(alloc, "page-url-twice: {s} is a page of " ++
                "docs.toml and the path of a reference page the build writes", .{g.path}));
        }
        const i = try add(alloc, &pages, &refused, home, g.path);
        try reference.append(alloc, i);
        const is_cli = std.mem.eql(u8, g.path, cli_page);
        if (is_cli or std.mem.indexOfScalar(u8, g.path[api_dir.len..], '/') == null) try nav.append(alloc, i);
    }
    if (refused.items.len > 0) return .{ .refused = refused.items };
    var out = s;
    out.links.pages = pages.items;
    out.reference = reference.items;
    out.reference_nav = nav.items;
    out.generated = generated.items;
    return .{ .site = out };
}

/// The URLs no page may be at: a file dist writes at the root of the site has the name of each (see the file comment).
const reserved = [_][]const u8{ "/404.html/", "/robots.txt/", "/sitemap.xml/" };

/// The entry of `[pages] exclude` that names `path` (the path itself, or a directory it is under), or null.
fn excludedBy(m: schema.Manifest, path: []const u8) ?[]const u8 {
    for (m.exclude) |e| {
        const dir = e.text;
        if (std.mem.startsWith(u8, path, dir) and (path.len == dir.len or path[dir.len] == '/')) return dir;
    }
    return null;
}

/// The index of `path` in `pages`, added with its URL when it is not there yet; a refusal in `refused` when another page has its URL.
fn add(alloc: Allocator, pages: *std.ArrayList(links.Page), refused: *std.ArrayList([]const u8), home: []const u8, path: []const u8) Allocator.Error!usize {
    for (pages.items, 0..) |p, i| {
        if (std.mem.eql(u8, p.path, path)) return i;
    }
    const url = try urlOf(alloc, home, path);
    for (reserved) |r| {
        if (std.mem.eql(u8, url, r)) try refused.append(alloc, try std.fmt.allocPrint(alloc, "page-url-reserved: {s} would be at {s}, " ++
            "where dist writes the file {s}", .{ path, url, r[1 .. r.len - 1] }));
    }
    for (pages.items) |p| {
        if (std.mem.eql(u8, p.url, url)) try refused.append(alloc, try std.fmt.allocPrint(alloc, "page-url-twice: {s} and {s} are both at {s}", .{ p.path, path, url }));
    }
    try pages.append(alloc, .{ .path = path, .url = url });
    return pages.items.len - 1;
}

/// The URL of the page `path` of a site whose home page is `home` (see the file comment).
pub fn urlOf(alloc: Allocator, home: []const u8, path: []const u8) Allocator.Error![]const u8 {
    if (std.mem.eql(u8, path, home)) return "/";
    const base = std.fs.path.basename(path);
    if (std.mem.eql(u8, base, "index.md") or std.mem.eql(u8, base, "README.md")) {
        const dir = path[0 .. path.len - base.len];
        return std.mem.concat(alloc, u8, &.{ "/", dir });
    }
    const stem = if (std.mem.endsWith(u8, path, ".md")) path[0 .. path.len - 3] else path;
    return std.mem.concat(alloc, u8, &.{ "/", stem, "/" });
}

/// The URL of the raw twin of the page at `url`: `/index.md` for `/`, else `url` without its trailing `/` and with `.md`.
pub fn rawUrlOf(alloc: Allocator, url: []const u8) Allocator.Error![]const u8 {
    if (url.len == 1) return "/index.md";
    return std.mem.concat(alloc, u8, &.{ url[0 .. url.len - 1], ".md" });
}

/// The file of dist the page at `url` is written to: `index.html` under the URL's directory.
pub fn fileOf(alloc: Allocator, url: []const u8) Allocator.Error![]const u8 {
    return std.mem.concat(alloc, u8, &.{ url[1..], "index.html" });
}
