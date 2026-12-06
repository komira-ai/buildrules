// SPDX-License-Identifier: Apache-2.0
//! The Markdown reference pages of a pool (pool.zig): one page for each method of the services it is given, one index for each of those
//! services, and one conventions page for each package they or their types are in. Paths are relative to the output directory:
//!
//!     <Service>/<Method>.md   the method: its header line, its comment, its request and response tables
//!     <Service>.md            the service: its comment and a table of its methods
//!     <package>.md            the package: the conventions text of its files, its services, and each message and enum a page reaches
//!                             (the page of a file with no package is `_no_package.md`)
//!
//! A method page starts with its name, `Releases.Converge`, then one line:
//!
//!     `hostkeeper.operator.v1.Releases/Converge` · access: read-only · CLI: `hk releases converge` · gateway: `POST /hostkeeper.operator.v1.Releases/Converge`
//!
//! The access is the custom method option `access_option` (read-only, write or hidden; unclassified when it is absent or holds another
//! value). The CLI path is `hk <service> <method>` in kebab case (`--cli-style hk`), `js call <full service>/<method>` (`call`), or left
//! out (`none`). The gateway route is the method's gRPC path.
//!
//! A table of fields has a row for each field, in declaration order: the field name, its JSON name, its type, its number and its comment.
//! The JSON name is canonical proto3 JSON's: the descriptor's json_name, which a compiler writes for every field, else the field name in
//! lower camel case (each `_` dropped and the letter after it upper-cased). Where the JSON value differs from the type's plain reading, the
//! type cell says so: a 64-bit integer is a decimal string, bytes are base64, an enum is the value's name as declared (`WAIT_OUTCOME_CONVERGED`).
//! A message or enum type is a link to its section of its package page; its text is its name in the package of the page (the service's
//! package on a method page), or its full name when it is in another package. A map is `map<K, V>`; a repeated field `repeated T`, a
//! proto3 optional one `optional T`, a field of a oneof `T (oneof `name`)`.
//!
//! An element with no comment shows `_No comment in the proto._`, and its full name is in `Rendered.undocumented`.
//!
//! Order: services and types by file name, then in declaration order; methods and fields in declaration order; the pages by path. Nothing
//! depends on the machine or the run: no time, no path of the machine, no map walked (the pool's index is only looked up).
//!
//! Refused, with a `Diagnostic` naming the page:
//! - a page of more than `Options.max_page_lines` lines (`error.PageTooLong`);
//! - two pages for one path (`error.DuplicatePath`): two services of one name in different packages, or a service named as a package;
//! - two headings of one page with the same anchor (`error.DuplicateAnchor`): `A.B` and `AB` are both `#ab`, and a type named
//!   `Conventions`, `Services` or `Types` has the anchor of the package page's heading of that name;
//! - a service, method or package name that is not a protobuf identifier (letters, digits and `_`, not starting with a digit; a package
//!   is such names joined by `.`), as a page path is made of them: `../x` would name a file outside the output directory
//!   (`error.BadName`).
//!
//! Not covered: the JSON forms protobuf gives the well-known types (a `google.protobuf.Timestamp` is an RFC 3339 string, a `Duration`
//! `"1.5s"`, a wrapper its bare value) and the `"NaN"` and `"Infinity"` of a float; such a field is shown as its link or type alone.
//!
//! Everything is allocated from `alloc` and never freed one by one: give it an arena.

const std = @import("std");
const pool = @import("pool.zig");
const comments = @import("comments.zig");
const descriptor = @import("descriptor.zig");
const wire = @import("wire.zig");
const Allocator = std.mem.Allocator;
const Pool = pool.Pool;

/// The text of an element that has no comment.
pub const no_comment = "_No comment in the proto._";
/// The number of the method option that says what a method may do (extension of MethodOptions).
pub const access_option: u32 = 50300;
/// The most lines a page may have, unless `--max-page-lines` says otherwise.
pub const default_max_page_lines: usize = 1200;
/// The page of the elements of a file with no package.
pub const no_package_page = "_no_package.md";

pub const CliStyle = enum { hk, call, none };

pub const Options = struct {
    cli_style: CliStyle = .hk,
    max_page_lines: usize = default_max_page_lines,
};

pub const Page = struct {
    /// Relative to the output directory, `/` between directories.
    path: []const u8,
    text: []const u8,
};

pub const Rendered = struct {
    /// Sorted by path.
    pages: []const Page,
    /// The full name of every element a page shows with no comment, sorted, each once.
    undocumented: []const []const u8,
};

pub const Error = Allocator.Error || error{ PageTooLong, DuplicatePath, DuplicateAnchor, BadName };

/// The pages of the services `selected` marks (one flag for each of `p.services`); on a refusal, `diag.message` says what was refused.
pub fn render(alloc: Allocator, p: *const Pool, selected: []const bool, opts: Options, diag: *pool.Diagnostic) Error!Rendered {
    var r = try Renderer.init(alloc, p, selected, opts, diag);
    return r.run();
}

/// The JSON name protobuf gives a field without a json_name: `_` dropped, the character after it upper-cased.
pub fn jsonName(alloc: Allocator, name: []const u8) Allocator.Error![]u8 {
    const out = try alloc.alloc(u8, name.len);
    var n: usize = 0;
    var upper = false;
    for (name) |c| {
        if (c == '_') {
            upper = true;
            continue;
        }
        out[n] = if (upper) std.ascii.toUpper(c) else c;
        n += 1;
        upper = false;
    }
    return out[0..n];
}

/// `name` in kebab case, as a CLI writes a service or method: `SetDesired` is `set-desired`, `MDMStatus` is `mdm-status`.
pub fn kebab(alloc: Allocator, name: []const u8) Allocator.Error![]u8 {
    return separated(alloc, name, '-');
}

/// `name` in snake case, as a tool name writes a service or method: `SetDesired` is `set_desired`, `MDMStatus` is `mdm_status`.
pub fn snake(alloc: Allocator, name: []const u8) Allocator.Error![]u8 {
    return separated(alloc, name, '_');
}

/// `name` lower-cased with `sep` where a word starts: before an upper-case letter that follows a lower-case letter or a digit, and
/// before the last of a run of upper-case letters when a lower-case one follows it.
fn separated(alloc: Allocator, name: []const u8, sep: u8) Allocator.Error![]u8 {
    // At most one separator before each letter.
    const out = try alloc.alloc(u8, 2 * name.len);
    var n: usize = 0;
    for (name, 0..) |c, i| {
        if (std.ascii.isUpper(c) and i > 0) {
            const prev = name[i - 1];
            const next_lower = i + 1 < name.len and std.ascii.isLower(name[i + 1]);
            if (std.ascii.isLower(prev) or std.ascii.isDigit(prev) or (std.ascii.isUpper(prev) and next_lower)) {
                out[n] = sep;
                n += 1;
            }
        }
        out[n] = std.ascii.toLower(c);
        n += 1;
    }
    return out[0..n];
}

/// The anchor of a heading, as GitHub makes it: letters and digits lower-cased, `-` and `_` kept, a space as `-`, everything else dropped.
pub fn anchor(alloc: Allocator, heading: []const u8) Allocator.Error![]u8 {
    const out = try alloc.alloc(u8, heading.len);
    var n: usize = 0;
    for (heading) |c| {
        const keep = if (std.ascii.isAlphanumeric(c) or c == '-' or c == '_') std.ascii.toLower(c) else if (c == ' ') '-' else continue;
        out[n] = keep;
        n += 1;
    }
    return out[0..n];
}

/// The page of package `pkg`.
pub fn packagePath(alloc: Allocator, pkg: []const u8) Allocator.Error![]const u8 {
    if (pkg.len == 0) return no_package_page;
    return std.mem.concat(alloc, u8, &.{ pkg, ".md" });
}

/// What the access option of a method says.
pub fn access(m: *const descriptor.Method) []const u8 {
    const f = m.options.get(access_option) orelse return "unclassified";
    const v = switch (f.value) {
        .varint => |v| v,
        else => return "unclassified",
    };
    return switch (v) {
        1 => "read-only",
        2 => "write",
        3 => "hidden",
        else => "unclassified",
    };
}

/// A scalar type's name, and what its JSON value is when that is not the plain reading of the name.
const Scalar = struct { name: []const u8, json: []const u8 = "" };

fn scalar(field_type: i32) Scalar {
    return switch (field_type) {
        1 => .{ .name = "double" },
        2 => .{ .name = "float" },
        3 => .{ .name = "int64", .json = json_int64 },
        4 => .{ .name = "uint64", .json = json_int64 },
        5 => .{ .name = "int32" },
        6 => .{ .name = "fixed64", .json = json_int64 },
        7 => .{ .name = "fixed32" },
        8 => .{ .name = "bool" },
        9 => .{ .name = "string" },
        12 => .{ .name = "bytes", .json = " (JSON: base64 string)" },
        13 => .{ .name = "uint32" },
        15 => .{ .name = "sfixed32" },
        16 => .{ .name = "sfixed64", .json = json_int64 },
        17 => .{ .name = "sint32" },
        18 => .{ .name = "sint64", .json = json_int64 },
        else => .{ .name = "unknown type" },
    };
}

const json_int64 = " (JSON: decimal string)";
const json_enum = " (JSON: the value's name as a string)";

/// The last field `number` of `fields` (a descriptor's raw fields) if it is a varint.
fn rawInt(fields: []const wire.Field, number: u32) ?u64 {
    var i = fields.len;
    while (i > 0) {
        i -= 1;
        if (fields[i].number != number) continue;
        return switch (fields[i].value) {
            .varint => |v| v,
            else => null,
        };
    }
    return null;
}

/// The last field `number` of `fields` if it is length-delimited.
fn rawBytes(fields: []const wire.Field, number: u32) ?[]const u8 {
    var i = fields.len;
    while (i > 0) {
        i -= 1;
        if (fields[i].number != number) continue;
        return switch (fields[i].value) {
            .len => |b| b,
            else => null,
        };
    }
    return null;
}

/// The name of oneof `index` of message `m` (DescriptorProto.oneof_decl, field 8, which the decoder keeps raw), or null when the
/// message has no such oneof or its declaration does not read.
fn oneofName(m: *const descriptor.Message, index: u64) ?[]const u8 {
    var k: u64 = 0;
    for (m.unknown) |u| {
        if (u.number != 8) continue;
        if (k != index) {
            k += 1;
            continue;
        }
        const bytes = switch (u.value) {
            .len => |b| b,
            else => return null,
        };
        var r = wire.Reader.init(bytes);
        var name: ?[]const u8 = null;
        while (r.next() catch return null) |f| {
            if (f.number == 1) name = switch (f.value) {
                .len => |b| b,
                else => null,
            };
        }
        return name;
    }
    return null;
}

/// Whether `name` is letters, digits and `_` not starting with a digit; with `dotted`, such words joined by `.`, or empty.
fn isName(name: []const u8, dotted: bool) bool {
    if (name.len == 0) return dotted;
    var start = true;
    for (name) |c| {
        if (dotted and c == '.' and !start) {
            start = true;
            continue;
        }
        const ok = std.ascii.isAlphabetic(c) or c == '_' or (!start and std.ascii.isDigit(c));
        if (!ok) return false;
        start = false;
    }
    return !start;
}

fn isMapEntry(m: *const descriptor.Message) bool {
    return (rawInt(m.options.fields, 7) orelse 0) != 0;
}

/// Where a page is, for its links: the path from it to the output directory, the package its names are relative to, and the package
/// whose page it is (a link into it is only an anchor).
const Ctx = struct {
    up: []const u8,
    pkg: []const u8,
    page_pkg: ?[]const u8 = null,
};

/// One page being written: its text and the anchors of its headings. A failed allocation is kept (`failed`) and returned once, by
/// `Renderer.finish`, so the page is written as straight-line code.
const Writer = struct {
    alloc: Allocator,
    path: []const u8,
    out: std.ArrayList(u8) = .empty,
    anchors: std.ArrayList([]const u8) = .empty,
    failed: bool = false,

    fn text(self: *Writer, parts: []const []const u8) void {
        for (parts) |part| self.out.appendSlice(self.alloc, part) catch {
            self.failed = true;
        };
    }

    fn heading(self: *Writer, hashes: []const u8, title: []const u8) void {
        self.text(&.{ hashes, " ", title, "\n\n" });
        const a = anchor(self.alloc, title) catch {
            self.failed = true;
            return;
        };
        self.anchors.append(self.alloc, a) catch {
            self.failed = true;
        };
    }
};

fn lessString(_: void, a: []const u8, b: []const u8) bool {
    return std.mem.lessThan(u8, a, b);
}

fn lessPage(_: void, a: Page, b: Page) bool {
    return std.mem.lessThan(u8, a.path, b.path);
}

const Renderer = struct {
    alloc: Allocator,
    p: *const Pool,
    selected: []const bool,
    opts: Options,
    diag: *pool.Diagnostic,
    /// The place of each file in the order of file names.
    rank: []u32,
    /// The first field of each message in `p.fields` (its fields follow it, in order).
    field_start: []usize,
    reached_messages: []bool,
    reached_enums: []bool,
    /// Whether an element's missing comment is already in `undocumented`, by kind.
    seen_services: []bool,
    seen_methods: []bool,
    seen_messages: []bool,
    seen_fields: []bool,
    seen_enums: []bool,
    seen_values: []bool,
    /// Each holds its most at `init`, so adding to them never allocates.
    undocumented: std.ArrayList([]const u8),
    pages: std.ArrayList(Page),

    fn init(alloc: Allocator, p: *const Pool, selected: []const bool, opts: Options, diag: *pool.Diagnostic) Allocator.Error!Renderer {
        const files = p.set.files;
        const order = try alloc.alloc(u32, files.len);
        for (order, 0..) |*o, i| o.* = @intCast(i);
        std.mem.sort(u32, order, p, lessFile);
        const rank = try alloc.alloc(u32, files.len);
        for (order, 0..) |f, k| rank[f] = @intCast(k);
        // The pool adds a message and then its fields before what is nested in it, so the fields of message i start after those of
        // the messages before it.
        const field_start = try alloc.alloc(usize, p.messages.len);
        var start: usize = 0;
        for (p.messages, field_start) |m, *s| {
            s.* = start;
            start += m.desc.fields.len;
        }
        var undocumented: std.ArrayList([]const u8) = .empty;
        try undocumented.ensureTotalCapacity(alloc, p.services.len + p.methods.len + p.messages.len + p.fields.len + p.enums.len + p.enum_values.len);
        // A page for each service and method, and at most one for each package of a service, message or enum.
        var pages: std.ArrayList(Page) = .empty;
        try pages.ensureTotalCapacity(alloc, 2 * p.services.len + p.methods.len + p.messages.len + p.enums.len);
        return .{
            .alloc = alloc,
            .p = p,
            .undocumented = undocumented,
            .pages = pages,
            .selected = selected,
            .opts = opts,
            .diag = diag,
            .rank = rank,
            .field_start = field_start,
            .reached_messages = try flags(alloc, p.messages.len),
            .reached_enums = try flags(alloc, p.enums.len),
            .seen_services = try flags(alloc, p.services.len),
            .seen_methods = try flags(alloc, p.methods.len),
            .seen_messages = try flags(alloc, p.messages.len),
            .seen_fields = try flags(alloc, p.fields.len),
            .seen_enums = try flags(alloc, p.enums.len),
            .seen_values = try flags(alloc, p.enum_values.len),
        };
    }

    fn flags(alloc: Allocator, n: usize) Allocator.Error![]bool {
        const out = try alloc.alloc(bool, n);
        @memset(out, false);
        return out;
    }

    fn lessFile(p: *const Pool, a: u32, b: u32) bool {
        const na = p.set.files[a].name;
        const nb = p.set.files[b].name;
        if (std.mem.eql(u8, na, nb)) return a < b;
        return std.mem.lessThan(u8, na, nb);
    }

    /// The fields of message `i`.
    fn fieldsOf(self: *const Renderer, i: u32) []const pool.Field {
        const start = self.field_start[i];
        return self.p.fields[start..][0..self.p.messages[i].desc.fields.len];
    }

    fn pkgOf(self: *const Renderer, file: u32) []const u8 {
        return self.p.set.files[file].package;
    }

    fn run(self: *Renderer) Error!Rendered {
        const p = self.p;
        // Each message and enum a selected method reaches, through the fields of the messages it reaches.
        // Each method adds two, each field of a message reached at most one (a message is reached once).
        var work: std.ArrayList(u32) = .empty;
        try work.ensureTotalCapacity(self.alloc, 2 * p.methods.len + p.fields.len);
        for (p.methods) |m| {
            if (!self.selected[m.service]) continue;
            work.appendAssumeCapacity(m.input);
            work.appendAssumeCapacity(m.output);
        }
        while (work.pop()) |i| {
            if (self.reached_messages[i]) continue;
            self.reached_messages[i] = true;
            for (self.fieldsOf(i)) |f| {
                const sym = f.type_ref orelse continue;
                if (sym.kind == .message) {
                    work.appendAssumeCapacity(sym.index);
                } else {
                    self.reached_enums[sym.index] = true;
                }
            }
        }
        const services = try self.inFileOrder(.service);
        var packages: std.ArrayList([]const u8) = .empty;
        try packages.ensureTotalCapacity(self.alloc, p.services.len + p.messages.len + p.enums.len);
        for (services) |s| {
            try self.servicePages(s);
            packages.appendAssumeCapacity(self.pkgOf(p.services[s].at.file));
        }
        for (try self.inFileOrder(.message)) |i| packages.appendAssumeCapacity(self.pkgOf(p.messages[i].at.file));
        for (try self.inFileOrder(.@"enum")) |i| packages.appendAssumeCapacity(self.pkgOf(p.enums[i].at.file));
        std.mem.sort([]const u8, packages.items, {}, lessString);
        for (packages.items, 0..) |pkg, k| {
            if (k > 0 and std.mem.eql(u8, pkg, packages.items[k - 1])) continue;
            try self.writePackagePage(pkg, services);
        }
        std.mem.sort(Page, self.pages.items, {}, lessPage);
        for (self.pages.items, 0..) |page, k| {
            if (k > 0 and std.mem.eql(u8, page.path, self.pages.items[k - 1].path)) {
                return self.fail(error.DuplicatePath, &.{ page.path, ": two pages would be written to this path (two services of one name, or a service named as a package)" });
            }
        }
        std.mem.sort([]const u8, self.undocumented.items, {}, lessString);
        return .{ .pages = self.pages.items, .undocumented = self.undocumented.items };
    }

    /// Refuses `name` (the `what` of `owner`) unless it is a protobuf identifier, or (`dotted`) identifiers joined by `.`, or empty.
    fn checkName(self: *Renderer, owner: []const u8, what: []const u8, name: []const u8, dotted: bool) Error!void {
        if (isName(name, dotted)) return;
        return self.fail(error.BadName, &.{ owner, ": ", what, " name \"", name, "\" is not a protobuf identifier, and a page path is made of it" });
    }

    fn fail(self: *Renderer, err: Error, parts: []const []const u8) Error {
        self.diag.message = try std.mem.concat(self.alloc, u8, parts);
        return err;
    }

    const Which = enum { service, message, @"enum" };

    /// The selected services, or the reached messages (map entries left out) or enums, by file name and then declaration order.
    fn inFileOrder(self: *Renderer, which: Which) Allocator.Error![]u32 {
        const p = self.p;
        var list: std.ArrayList(u32) = .empty;
        try list.ensureTotalCapacity(self.alloc, @max(p.services.len, p.messages.len, p.enums.len));
        switch (which) {
            .service => for (self.selected, 0..) |on, i| {
                if (on) list.appendAssumeCapacity(@intCast(i));
            },
            .message => for (self.reached_messages, 0..) |on, i| {
                if (on and !isMapEntry(p.messages[i].desc)) list.appendAssumeCapacity(@intCast(i));
            },
            .@"enum" => for (self.reached_enums, 0..) |on, i| {
                if (on) list.appendAssumeCapacity(@intCast(i));
            },
        }
        const Order = struct {
            r: *Renderer,
            which: Which,
            fn fileOf(o: @This(), i: u32) u32 {
                return switch (o.which) {
                    .service => o.r.p.services[i].at.file,
                    .message => o.r.p.messages[i].at.file,
                    .@"enum" => o.r.p.enums[i].at.file,
                };
            }
            fn less(o: @This(), a: u32, b: u32) bool {
                const ra = o.r.rank[o.fileOf(a)];
                const rb = o.r.rank[o.fileOf(b)];
                if (ra != rb) return ra < rb;
                return a < b;
            }
        };
        std.mem.sort(u32, list.items, Order{ .r = self, .which = which }, Order.less);
        return list.items;
    }

    /// The comment of an element as a page writes it (`cell`: as a table cell), or `no_comment`, with the element's full name added to
    /// `undocumented` the first time (`seen` marks it).
    fn comment(self: *Renderer, full_name: []const u8, at: pool.Place, seen: *bool, cell: bool) Allocator.Error![]const u8 {
        const text = try self.p.doc(self.alloc, at) orelse {
            if (!seen.*) self.undocumented.appendAssumeCapacity(full_name);
            seen.* = true;
            return no_comment;
        };
        if (cell) return comments.tableCell(self.alloc, text);
        return text;
    }

    /// The name of a type `full_name` of package `pkg` on a page whose names are relative to `ctx.pkg`.
    fn typeName(full_name: []const u8, pkg: []const u8, ctx: Ctx) []const u8 {
        if (!std.mem.eql(u8, pkg, ctx.pkg) or pkg.len == 0) return full_name;
        return full_name[pkg.len + 1 ..];
    }

    /// The name of a type relative to its own package: its heading on the package page.
    fn localName(full_name: []const u8, pkg: []const u8) []const u8 {
        if (pkg.len == 0) return full_name;
        return full_name[pkg.len + 1 ..];
    }

    /// A link to the section of the message or enum `sym` on its package page.
    fn typeLink(self: *Renderer, sym: pool.Symbol, ctx: Ctx) Allocator.Error![]const u8 {
        const is_message = sym.kind == .message;
        const full_name = if (is_message) self.p.messages[sym.index].full_name else self.p.enums[sym.index].full_name;
        const file = if (is_message) self.p.messages[sym.index].at.file else self.p.enums[sym.index].at.file;
        const pkg = self.pkgOf(file);
        const hash = try anchor(self.alloc, localName(full_name, pkg));
        const here = if (ctx.page_pkg) |pp| std.mem.eql(u8, pp, pkg) else false;
        const target = if (here) "" else try std.mem.concat(self.alloc, u8, &.{ ctx.up, try packagePath(self.alloc, pkg) });
        const link = try std.mem.concat(self.alloc, u8, &.{ "[", typeName(full_name, pkg, ctx), "](", target, "#", hash, ")" });
        if (is_message) return link;
        return std.mem.concat(self.alloc, u8, &.{ link, json_enum });
    }

    /// A field's type without its label: a scalar with its JSON note, or a link.
    fn baseType(self: *Renderer, f: *const pool.Field, ctx: Ctx) Allocator.Error![]const u8 {
        if (f.type_ref) |sym| return self.typeLink(sym, ctx);
        const s = scalar(f.desc.field_type);
        return std.mem.concat(self.alloc, u8, &.{ s.name, s.json });
    }

    /// The type cell of field `f` of message `parent`.
    fn typeCell(self: *Renderer, f: *const pool.Field, parent: u32, ctx: Ctx) Allocator.Error![]const u8 {
        const d = f.desc;
        if (d.label == 3) {
            if (f.type_ref) |sym| {
                if (sym.kind == .message and isMapEntry(self.p.messages[sym.index].desc)) {
                    const entry = self.fieldsOf(sym.index);
                    if (entry.len == 2) {
                        const key = scalar(entry[0].desc.field_type).name;
                        return std.mem.concat(self.alloc, u8, &.{ "map<", key, ", ", try self.baseType(&entry[1], ctx), ">" });
                    }
                }
            }
        }
        const label = switch (d.label) {
            2 => "required ",
            3 => "repeated ",
            else => if ((rawInt(d.unknown, 17) orelse 0) != 0) "optional " else "",
        };
        const base = try self.baseType(f, ctx);
        if (label.len == 0) {
            if (rawInt(d.unknown, 9)) |index| {
                const name = oneofName(self.p.messages[parent].desc, index) orelse "?";
                return std.mem.concat(self.alloc, u8, &.{ base, " (oneof `", name, "`)" });
            }
        }
        return std.mem.concat(self.alloc, u8, &.{ label, base });
    }

    /// The table of the fields of message `i`, or `No fields.`.
    fn fieldTable(self: *Renderer, w: *Writer, i: u32, ctx: Ctx) Allocator.Error!void {
        const fields = self.fieldsOf(i);
        if (fields.len == 0) return w.text(&.{"No fields.\n\n"});
        w.text(&.{ "| field | JSON name | type | no. | comment |\n", "|---|---|---|---|---|\n" });
        const first = self.field_start[i];
        for (fields, 0..) |*f, k| {
            // An empty json_name is no json_name.
            const given = rawBytes(f.desc.unknown, 10) orelse "";
            const json = if (given.len != 0) given else try jsonName(self.alloc, f.desc.name);
            const number = try std.fmt.allocPrint(self.alloc, "{d}", .{f.desc.number});
            const text = try self.comment(f.full_name, f.at, &self.seen_fields[first + k], true);
            w.text(&.{ "| `", f.desc.name, "` | `", json, "` | ", try self.typeCell(f, i, ctx), " | ", number, " | ", text, " |\n" });
        }
        w.text(&.{"\n"});
    }

    /// Adds the page `w` holds (`trim`: without the last of the two newlines it ends with), refusing it when it is over the line cap or
    /// two of its headings have one anchor.
    fn finish(self: *Renderer, w: *Writer, trim: bool) Error!void {
        if (w.failed) return error.OutOfMemory;
        if (trim) w.out.items.len -= 1;
        const lines = std.mem.count(u8, w.out.items, "\n");
        if (lines > self.opts.max_page_lines) {
            const why = try std.fmt.allocPrint(self.alloc, ": {d} lines, over the cap of {d} (--max-page-lines)", .{ lines, self.opts.max_page_lines });
            return self.fail(error.PageTooLong, &.{ w.path, why });
        }
        std.mem.sort([]const u8, w.anchors.items, {}, lessString);
        for (w.anchors.items, 0..) |a, k| {
            if (k > 0 and std.mem.eql(u8, a, w.anchors.items[k - 1])) return self.fail(error.DuplicateAnchor, &.{ w.path, ": two headings have the anchor #", a });
        }
        self.pages.appendAssumeCapacity(.{ .path = w.path, .text = w.out.items });
    }

    /// The index page of service `s` and the page of each of its methods.
    fn servicePages(self: *Renderer, s: u32) Error!void {
        const p = self.p;
        const svc = p.services[s];
        const name = svc.desc.name;
        const pkg = self.pkgOf(svc.at.file);
        try self.checkName(svc.full_name, "service", name, false);
        try self.checkName(svc.full_name, "package", pkg, true);
        for (svc.desc.methods) |m| try self.checkName(svc.full_name, "method", m.name, false);
        const pkg_page = try packagePath(self.alloc, pkg);
        var w: Writer = .{ .alloc = self.alloc, .path = try std.mem.concat(self.alloc, u8, &.{ name, ".md" }) };
        w.heading("#", name);
        w.text(&.{ "`", svc.full_name, "` · package: [", if (pkg.len == 0) "(no package)" else pkg, "](", pkg_page, ")\n\n" });
        w.text(&.{ try self.comment(svc.full_name, svc.at, &self.seen_services[s], false), "\n\n" });
        if (svc.desc.methods.len == 0) {
            w.text(&.{"No methods.\n"});
        } else {
            w.text(&.{ "| method | access | comment |\n", "|---|---|---|\n" });
        }
        for (p.methods, 0..) |*m, k| {
            if (m.service != s) continue;
            const text = try self.comment(m.full_name, m.at, &self.seen_methods[k], true);
            w.text(&.{ "| [", m.desc.name, "](", name, "/", m.desc.name, ".md) | ", access(m.desc), " | ", text, " |\n" });
            try self.methodPage(m, k, name, pkg);
        }
        try self.finish(&w, false);
    }

    fn methodPage(self: *Renderer, m: *const pool.Method, k: usize, service: []const u8, pkg: []const u8) Error!void {
        const p = self.p;
        const svc_full = p.services[m.service].full_name;
        const method = m.desc.name;
        var w: Writer = .{ .alloc = self.alloc, .path = try std.mem.concat(self.alloc, u8, &.{ service, "/", method, ".md" }) };
        w.heading("#", try std.mem.concat(self.alloc, u8, &.{ service, ".", method }));
        w.text(&.{ "`", svc_full, "/", method, "` · access: ", access(m.desc) });
        switch (self.opts.cli_style) {
            .hk => w.text(&.{ " · CLI: `hk ", try kebab(self.alloc, service), " ", try kebab(self.alloc, method), "`" }),
            .call => w.text(&.{ " · CLI: `js call ", svc_full, "/", method, "`" }),
            .none => {},
        }
        w.text(&.{ " · gateway: `POST /", svc_full, "/", method, "`\n\n" });
        w.text(&.{ try self.comment(m.full_name, m.at, &self.seen_methods[k], false), "\n\n" });
        const ctx: Ctx = .{ .up = "../", .pkg = pkg };
        const sides = [_]struct { title: []const u8, msg: u32, stream: bool }{
            .{ .title = "Request: ", .msg = m.input, .stream = m.desc.client_streaming },
            .{ .title = "Response: ", .msg = m.output, .stream = m.desc.server_streaming },
        };
        for (sides) |side| {
            const msg = p.messages[side.msg];
            const name = typeName(msg.full_name, self.pkgOf(msg.at.file), ctx);
            w.heading("##", try std.mem.concat(self.alloc, u8, &.{ side.title, if (side.stream) "stream of " else "", name }));
            try self.fieldTable(&w, side.msg, ctx);
        }
        try self.finish(&w, true);
    }

    /// The conventions page of package `pkg`: the conventions text of each of its files, its selected services, and its reached types.
    fn writePackagePage(self: *Renderer, pkg: []const u8, services: []const u32) Error!void {
        const p = self.p;
        try self.checkName(pkg, "package", pkg, true);
        var w: Writer = .{ .alloc = self.alloc, .path = try packagePath(self.alloc, pkg) };
        w.heading("#", if (pkg.len == 0) "(no package)" else pkg);
        w.heading("##", "Conventions");
        var any = false;
        const order = try self.alloc.alloc(u32, p.set.files.len);
        for (self.rank, 0..) |r, f| order[r] = @intCast(f);
        for (order) |f| {
            if (!std.mem.eql(u8, p.set.files[f].package, pkg)) continue;
            const text = try p.conventions(self.alloc, f) orelse continue;
            w.text(&.{ "From `", p.set.files[f].name, "`:\n\n", text, "\n\n" });
            any = true;
        }
        if (!any) w.text(&.{ no_comment, "\n\n" });
        var first_service = true;
        for (services) |s| {
            const svc = p.services[s];
            if (!std.mem.eql(u8, self.pkgOf(svc.at.file), pkg)) continue;
            if (first_service) w.heading("##", "Services");
            first_service = false;
            w.text(&.{ "- [", svc.desc.name, "](", svc.desc.name, ".md)\n" });
        }
        if (!first_service) w.text(&.{"\n"});
        w.heading("##", "Types");
        const ctx: Ctx = .{ .up = "", .pkg = pkg, .page_pkg = pkg };
        const before = w.out.items.len;
        for (try self.inFileOrder(.message)) |i| {
            const msg = p.messages[i];
            if (!std.mem.eql(u8, self.pkgOf(msg.at.file), pkg)) continue;
            w.heading("###", localName(msg.full_name, pkg));
            w.text(&.{ "`", msg.full_name, "` · message\n\n" });
            w.text(&.{ try self.comment(msg.full_name, msg.at, &self.seen_messages[i], false), "\n\n" });
            try self.fieldTable(&w, i, ctx);
        }
        for (try self.inFileOrder(.@"enum")) |i| {
            const e = p.enums[i];
            if (!std.mem.eql(u8, self.pkgOf(e.at.file), pkg)) continue;
            w.heading("###", localName(e.full_name, pkg));
            w.text(&.{ "`", e.full_name, "` · enum; in JSON, the value's name as a string\n\n" });
            w.text(&.{ try self.comment(e.full_name, e.at, &self.seen_enums[i], false), "\n\n" });
            w.text(&.{ "| value | no. | comment |\n", "|---|---|---|\n" });
            for (p.enum_values, 0..) |*v, k| {
                if (v.parent != i) continue;
                const number = try std.fmt.allocPrint(self.alloc, "{d}", .{v.desc.number});
                const text = try self.comment(v.full_name, v.at, &self.seen_values[k], true);
                w.text(&.{ "| `", v.desc.name, "` | ", number, " | ", text, " |\n" });
            }
            w.text(&.{"\n"});
        }
        if (w.out.items.len == before) w.text(&.{"No types.\n\n"});
        try self.finish(&w, true);
    }
};
