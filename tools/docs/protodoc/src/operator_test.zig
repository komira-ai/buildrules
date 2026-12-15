// SPDX-License-Identifier: Apache-2.0
//! //tools/docs/protodoc:operator_set: a descriptor set in the shape of hostkeeper's `hostkeeper.operator.v1`, written in code, through
//! `check` and `pages` (cli.zig) with every flag at its default. The set has what makes that API's reference large: many services and
//! methods, a request and a response for each, shared messages and enums they reach, a message with a nested message, a nested enum and a
//! map, and a type of another package (`google.protobuf.Timestamp`), 99 types a method page reaches in all. Its tests:
//!
//! - operator_set_passes_check_with_the_default_cap: `check` with the default cap of 1,200 lines refuses nothing;
//! - operator_set_writes_a_page_per_type: `pages` writes `<package>/<Type>.md` for each type a method page reaches (a nested type as
//!   `<Outer>.<Inner>.md`, no page for a map entry), every page at most 1,200 lines;
//! - operator_package_page_lists_types_without_sections: the package page lists each type as a link to its page with the first sentence
//!   of its comment, and holds no section or table of a type;
//! - operator_links_resolve: every relative link of every page written resolves to a page written (and an anchor, when a link has one,
//!   to a heading of that page); the checker itself names a link to a page that is not there and an anchor no heading has.

const std = @import("std");
const cli = @import("cli.zig");
const render_md = @import("render_md.zig");
const E = @import("encode_test.zig");
const S = @import("set_test.zig");
const R = @import("render_md_test.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

const pkg = "hostkeeper.operator.v1";
const opt = S.optional_label;
const rep = S.repeated_label;
const int64_type = 3;
const bool_type = 8;

const services = [_][]const u8{ "Hosts", "Releases", "Enrollment", "Audit", "Maintenance", "Accounts" };
const methods = [_][]const u8{ "List", "Get", "Set", "Drain", "Forget", "Watch" };
/// The shared messages `Detail0` .. `Detail11` and enums `Kind0` .. `Kind7` the requests and responses reach.
const details = 12;
const kinds = 8;

/// The messages of the file, in declaration order: Host, Convergence, the details, then a request and a response for each method.
fn messageName(a: Allocator, s: usize, m: usize, request: bool) ![]const u8 {
    return std.fmt.allocPrint(a, "{s}{s}{s}", .{ services[s], methods[m], if (request) "Request" else "Response" });
}

/// The index of the detail and of the kind the method `m` of service `s` reaches: every one of each is reached.
fn detailOf(s: usize, m: usize) usize {
    return (s * methods.len + m) % details;
}

fn kindOf(s: usize, m: usize) usize {
    return (s + m) % kinds;
}

fn typeName(a: Allocator, comptime prefix: []const u8, k: usize) ![]const u8 {
    return std.fmt.allocPrint(a, "." ++ pkg ++ "." ++ prefix ++ "{d}", .{k});
}

/// A map entry message nested in a message: `map_entry` set (MessageOptions field 7), a string key and a string value.
fn labelsEntry(a: Allocator) ![]u8 {
    return R.nested(a, "LabelsEntry", &.{
        try R.field(a, "key", 1, opt, S.string_type, "", &.{}),
        try R.field(a, "value", 2, opt, S.string_type, "", &.{}),
        try E.msg(a, 7, &.{try E.int(a, 7, 1)}),
    });
}

/// The file hostkeeper/operator/v1/operator.proto of the set, with a comment on every element but some fields and values.
fn operator(a: Allocator) ![]u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    var docs: std.ArrayList([]const u8) = .empty;
    try docs.append(a, try R.doc(a, &.{12}, " hostkeeper.operator.v1: what an operator, and CI, ask of the coordinator.\n"));
    // Message 0: Host, with a map, a nested message and a nested enum.
    try parts.append(a, try R.message(a, "Host", &.{
        try R.field(a, "node_id", 1, opt, S.string_type, "", &.{}),
        try R.field(a, "host_group", 2, opt, S.string_type, "", &.{}),
        try R.field(a, "state", 3, opt, S.enum_type, "." ++ pkg ++ ".HostState", &.{}),
        try R.field(a, "labels", 4, rep, S.message_type, "." ++ pkg ++ ".Host.LabelsEntry", &.{}),
        try R.field(a, "seen", 5, opt, S.message_type, ".google.protobuf.Timestamp", &.{}),
        try R.field(a, "roles", 6, rep, S.message_type, "." ++ pkg ++ ".Host.Role", &.{}),
        try R.field(a, "health", 7, opt, S.enum_type, "." ++ pkg ++ ".Host.Health", &.{}),
        try labelsEntry(a),
        try R.nested(a, "Role", &.{
            try R.field(a, "name", 1, opt, S.string_type, "", &.{}),
            try R.field(a, "minimum", 2, opt, S.int32_type, "", &.{}),
        }),
        try R.enumOf(a, 4, "Health", &.{ "HEALTH_UNSPECIFIED", "HEALTH_OK", "HEALTH_DEGRADED" }),
    }));
    try docs.appendSlice(a, &.{
        try R.doc(a, &.{ 4, 0 }, " A host the coordinator knows. Its node id is its name\n everywhere: in the audit log and on the command line.\n"),
        try R.doc(a, &.{ 4, 0, 2, 0 }, " The node id.\n"),
        try R.doc(a, &.{ 4, 0, 2, 3 }, " The labels of the host, by name.\n"),
        try R.doc(a, &.{ 4, 0, 3, 1 }, " A role the host runs. A role has a minimum of hosts up.\n"),
        try R.doc(a, &.{ 4, 0, 4, 0 }, " How the host's daemon says it is.\n"),
    });
    // Message 1: Convergence.
    try parts.append(a, try R.message(a, "Convergence", &.{
        try R.field(a, "desired", 1, opt, S.string_type, "", &.{}),
        try R.field(a, "quiet", 2, opt, bool_type, "", &.{}),
        try R.field(a, "state", 3, opt, S.enum_type, "." ++ pkg ++ ".ConvergenceState", &.{}),
        try R.field(a, "hosts", 4, rep, S.message_type, "." ++ pkg ++ ".Host", &.{}),
    }));
    try docs.append(a, try R.doc(a, &.{ 4, 1 }, " How far a service's hosts are from its desired version.\n"));
    // Messages 2 .. 13: the details, each with a link to the next and to a kind.
    for (0..details) |k| {
        try parts.append(a, try R.message(a, try std.fmt.allocPrint(a, "Detail{d}", .{k}), &.{
            try R.field(a, "id", 1, opt, S.string_type, "", &.{}),
            try R.field(a, "count", 2, opt, int64_type, "", &.{}),
            try R.field(a, "kind", 3, opt, S.enum_type, try typeName(a, "Kind", k % kinds), &.{}),
            try R.field(a, "next", 4, opt, S.message_type, try typeName(a, "Detail", (k + 1) % details), &.{}),
            try R.field(a, "note", 5, opt, S.string_type, "", &.{}),
            try R.field(a, "at", 6, opt, S.message_type, ".google.protobuf.Timestamp", &.{}),
        }));
        try docs.append(a, try R.doc(a, &.{ 4, @intCast(2 + k) }, try std.fmt.allocPrint(a, " Detail number {d}. Shared by the methods that reach it.\n", .{k})));
    }
    // Then a request and a response for each method of each service.
    var index: i32 = 2 + details;
    for (services, 0..) |_, s| {
        for (methods, 0..) |_, m| {
            try parts.append(a, try R.message(a, try messageName(a, s, m, true), &.{
                try R.field(a, "node_id", 1, opt, S.string_type, "", &.{}),
                try R.field(a, "host_group", 2, opt, S.string_type, "", &.{}),
                try R.field(a, "page_size", 3, opt, S.int32_type, "", &.{}),
                try R.field(a, "page_token", 4, opt, S.string_type, "", &.{}),
                try R.field(a, "host", 5, opt, S.message_type, "." ++ pkg ++ ".Host", &.{}),
                try R.field(a, "detail", 6, opt, S.message_type, try typeName(a, "Detail", detailOf(s, m)), &.{}),
                try R.field(a, "kind", 7, opt, S.enum_type, try typeName(a, "Kind", kindOf(s, m)), &.{}),
                try R.field(a, "since", 8, opt, S.message_type, ".google.protobuf.Timestamp", &.{}),
                try R.field(a, "dry_run", 9, opt, bool_type, "", &.{}),
                try R.field(a, "hosts", 10, rep, S.message_type, "." ++ pkg ++ ".Host", &.{}),
            }));
            try docs.appendSlice(a, &.{
                try R.doc(a, &.{ 4, index }, try std.fmt.allocPrint(a, " What {s}.{s} takes. Every field may be left out.\n", .{ services[s], methods[m] })),
                try R.doc(a, &.{ 4, index, 2, 0 }, " The node id of the host.\n"),
                try R.doc(a, &.{ 4, index, 2, 1 }, " The host group; empty for every group.\n"),
            });
            index += 1;
            try parts.append(a, try R.message(a, try messageName(a, s, m, false), &.{
                try R.field(a, "hosts", 1, rep, S.message_type, "." ++ pkg ++ ".Host", &.{}),
                try R.field(a, "next_page_token", 2, opt, S.string_type, "", &.{}),
                try R.field(a, "convergence", 3, opt, S.message_type, "." ++ pkg ++ ".Convergence", &.{}),
                try R.field(a, "count", 4, opt, int64_type, "", &.{}),
                try R.field(a, "detail", 5, opt, S.message_type, try typeName(a, "Detail", (detailOf(s, m) + 5) % details), &.{}),
                try R.field(a, "state", 6, opt, S.enum_type, "." ++ pkg ++ ".HostState", &.{}),
            }));
            try docs.append(a, try R.doc(a, &.{ 4, index }, try std.fmt.allocPrint(a, " What {s}.{s} answers.\n", .{ services[s], methods[m] })));
            index += 1;
        }
    }
    // Enums 0 and 1, then the kinds.
    try parts.append(a, try R.enumOf(a, 5, "HostState", &.{ "HOST_STATE_UNSPECIFIED", "HOST_STATE_LIVE", "HOST_STATE_DRAINED", "HOST_STATE_GONE" }));
    try docs.append(a, try R.doc(a, &.{ 5, 0 }, " Where a host is in its life. Set by the coordinator only.\n"));
    try parts.append(a, try R.enumOf(a, 5, "ConvergenceState", &.{ "CONVERGENCE_STATE_UNSPECIFIED", "CONVERGENCE_STATE_CONVERGED", "CONVERGENCE_STATE_BLOCKED" }));
    try docs.append(a, try R.doc(a, &.{ 5, 1, 2, 1 }, " Every live host runs the desired version.\n"));
    for (0..kinds) |k| {
        const name = try std.fmt.allocPrint(a, "Kind{d}", .{k});
        try parts.append(a, try R.enumOf(a, 5, name, &.{
            try std.fmt.allocPrint(a, "KIND{d}_UNSPECIFIED", .{k}),
            try std.fmt.allocPrint(a, "KIND{d}_ONE", .{k}),
            try std.fmt.allocPrint(a, "KIND{d}_TWO", .{k}),
        }));
        try docs.append(a, try R.doc(a, &.{ 5, @intCast(2 + k) }, try std.fmt.allocPrint(a, " Kind number {d}.\n", .{k})));
    }
    // The services, each with its methods and a comment on each.
    for (services, 0..) |svc, s| {
        var rpcs: std.ArrayList([]const u8) = .empty;
        for (methods, 0..) |method, m| {
            const in = try std.mem.concat(a, u8, &.{ ".", pkg, ".", try messageName(a, s, m, true) });
            const out = try std.mem.concat(a, u8, &.{ ".", pkg, ".", try messageName(a, s, m, false) });
            try rpcs.append(a, try R.rpc(a, method, in, out, &.{try E.msg(a, 4, &.{try E.int(a, 50300, 1)})}));
            try docs.append(a, try R.doc(a, &.{ 6, @intCast(s), 2, @intCast(m) }, try std.fmt.allocPrint(a, " {s} of {s}. Changes nothing.\n", .{ method, svc })));
        }
        try parts.append(a, try R.service(a, svc, rpcs.items));
        try docs.append(a, try R.doc(a, &.{ 6, @intCast(s) }, try std.fmt.allocPrint(a, " The {s} of the coordinator.\n", .{svc})));
    }
    try parts.append(a, try E.msg(a, 9, docs.items));
    return R.file(a, "hostkeeper/operator/v1/operator.proto", pkg, parts.items);
}

/// The bytes of the set: google/protobuf/timestamp.proto, then hostkeeper/operator/v1/operator.proto.
pub fn bytes(a: Allocator) ![]u8 {
    return E.cat(a, &.{
        try R.file(a, "google/protobuf/timestamp.proto", "google.protobuf", &.{
            try R.message(a, "Timestamp", &.{
                try R.field(a, "seconds", 1, opt, int64_type, "", &.{}),
                try R.field(a, "nanos", 2, opt, S.int32_type, "", &.{}),
            }),
            try E.msg(a, 9, &.{try R.doc(a, &.{ 4, 0 }, " A point in time. Seconds and nanoseconds since the epoch.\n")}),
        }),
        try operator(a),
    });
}

/// The types a method page reaches, by their page under --out: those of the operator package, then Timestamp. No map entry.
fn typePages(a: Allocator) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    const fixed = [_][]const u8{ "Host", "Host.Role", "Host.Health", "Convergence", "HostState", "ConvergenceState" };
    for (fixed) |name| try out.append(a, try std.mem.concat(a, u8, &.{ pkg, "/", name, ".md" }));
    for (0..details) |k| try out.append(a, try std.fmt.allocPrint(a, pkg ++ "/Detail{d}.md", .{k}));
    for (0..kinds) |k| try out.append(a, try std.fmt.allocPrint(a, pkg ++ "/Kind{d}.md", .{k}));
    for (services, 0..) |_, s| {
        for (methods, 0..) |_, m| {
            try out.append(a, try std.mem.concat(a, u8, &.{ pkg, "/", try messageName(a, s, m, true), ".md" }));
            try out.append(a, try std.mem.concat(a, u8, &.{ pkg, "/", try messageName(a, s, m, false), ".md" }));
        }
    }
    try out.append(a, "google.protobuf/Timestamp.md");
    return out.items;
}

/// A scratch directory of its own with the set written in it as `set.binpb`, and an arena.
const Scratch = struct {
    arena: std.heap.ArenaAllocator,
    tmp: std.testing.TmpDir,

    fn init() !Scratch {
        var s: Scratch = .{ .arena = std.heap.ArenaAllocator.init(t.allocator), .tmp = t.tmpDir(.{}) };
        try s.tmp.dir.writeFile(.{ .sub_path = "set.binpb", .data = try bytes(s.arena.allocator()) });
        return s;
    }

    fn deinit(self: *Scratch) void {
        self.tmp.cleanup();
        self.arena.deinit();
    }

    fn run(self: *Scratch, args: []const []const u8) !cli.Outcome {
        const argv = try std.mem.concat(self.arena.allocator(), []const u8, &.{ &.{"protodoc"}, args });
        return cli.run(self.arena.allocator(), self.tmp.dir, argv);
    }

    /// `pages` into `out`: every flag but the set and the directory at its default.
    fn pages(self: *Scratch) !void {
        const got = try self.run(&.{ "pages", "--descriptors", "set.binpb", "--out", "out" });
        try t.expectEqualStrings("protodoc: wrote 143 pages\n", got.stdout);
        try t.expectEqual(@as(u8, 0), got.code);
    }
};

/// A page written under a directory: its path from that directory and its text.
const Written = struct { path: []const u8, text: []const u8 };

fn lessWritten(_: void, x: Written, y: Written) bool {
    return std.mem.lessThan(u8, x.path, y.path);
}

/// Every file under `dir`, by path.
fn walk(a: Allocator, dir: std.fs.Dir) ![]const Written {
    var walker = try dir.walk(a);
    var out: std.ArrayList(Written) = .empty;
    while (try walker.next()) |entry| {
        if (entry.kind != .file) continue;
        try out.append(a, .{ .path = try a.dupe(u8, entry.path), .text = try dir.readFileAlloc(a, entry.path, 1 << 20) });
    }
    std.mem.sort(Written, out.items, {}, lessWritten);
    return out.items;
}

fn find(pages: []const Written, path: []const u8) ?Written {
    for (pages) |p| {
        if (std.mem.eql(u8, p.path, path)) return p;
    }
    return null;
}

/// Whether a heading of `text` (a line of `#`s, a space and its title) has the anchor `want`.
fn hasAnchor(a: Allocator, text: []const u8, want: []const u8) !bool {
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |line| {
        const hashes = std.mem.indexOfNone(u8, line, "#") orelse continue;
        if (hashes == 0 or line[hashes] != ' ') continue;
        if (std.mem.eql(u8, try render_md.anchor(a, line[hashes + 1 ..]), want)) return true;
    }
    return false;
}

/// The links of `pages` that do not resolve, each `<page>: <target>`: a relative link (`[text](target)`, the target up to its `)`) whose
/// path, from the page's directory, is no page of `pages`, or whose anchor (after `#`) no heading of that page has. Also how many links it
/// followed.
fn brokenLinks(a: Allocator, pages: []const Written) !struct { broken: []const []const u8, followed: usize } {
    var broken: std.ArrayList([]const u8) = .empty;
    var followed: usize = 0;
    for (pages) |page| {
        const dir = std.fs.path.dirnamePosix(page.path) orelse "";
        var rest = page.text;
        while (std.mem.indexOf(u8, rest, "](")) |open| {
            rest = rest[open + 2 ..];
            const close = std.mem.indexOfScalar(u8, rest, ')') orelse break;
            const target = rest[0..close];
            rest = rest[close + 1 ..];
            followed += 1;
            const hash = std.mem.indexOfScalar(u8, target, '#');
            const file = if (hash) |h| target[0..h] else target;
            const fragment = if (hash) |h| target[h + 1 ..] else "";
            // A link with no path is to the page itself.
            const path = if (file.len == 0) page.path else try std.fs.path.resolvePosix(a, &.{ dir, file });
            const to = find(pages, path);
            const ok = if (to) |p| fragment.len == 0 or try hasAnchor(a, p.text, fragment) else false;
            if (!ok) try broken.append(a, try std.mem.concat(a, u8, &.{ page.path, ": ", target }));
        }
    }
    return .{ .broken = broken.items, .followed = followed };
}

test "operator_set_passes_check_with_the_default_cap" {
    var s = try Scratch.init();
    defer s.deinit();
    // 6 service pages, 36 method pages, 2 package pages and a page for each of the 99 types.
    const got = try s.run(&.{ "check", "--descriptors", "set.binpb" });
    try t.expectEqualStrings("protodoc: 143 pages, nothing refused\n", got.stdout);
    try t.expectEqual(@as(u8, 0), got.code);
}

test "operator_set_writes_a_page_per_type" {
    var s = try Scratch.init();
    defer s.deinit();
    const a = s.arena.allocator();
    try s.pages();
    var out = try s.tmp.dir.openDir("out", .{ .iterate = true });
    defer out.close();
    const pages = try walk(a, out);
    try t.expectEqual(@as(usize, 143), pages.len);
    const types = try typePages(a);
    try t.expectEqual(@as(usize, 99), types.len);
    for (types) |path| {
        const page = find(pages, path) orelse {
            std.debug.print("no page {s}\n", .{path});
            return error.TestUnexpectedResult;
        };
        // A type page starts with the type's name, then its full name and what it is.
        const package = std.fs.path.dirnamePosix(path).?;
        const name = path[package.len + 1 .. path.len - ".md".len];
        try t.expect(std.mem.startsWith(u8, page.text, try std.mem.concat(a, u8, &.{ "# ", name, "\n\n`", package, ".", name, "` · " })));
    }
    // Every page under the operator package's directory, or Timestamp's, is a type page of the list; a map entry has none.
    var under: usize = 0;
    for (pages) |page| {
        if (std.mem.indexOfScalar(u8, page.path, '/') == null) continue;
        if (std.mem.startsWith(u8, page.path, pkg ++ "/") or std.mem.startsWith(u8, page.path, "google.protobuf/")) under += 1;
    }
    try t.expectEqual(@as(usize, 99), under);
    try t.expect(find(pages, pkg ++ "/Host.LabelsEntry.md") == null);
    // Every page is within the default cap.
    for (pages) |page| {
        const lines = std.mem.count(u8, page.text, "\n");
        t.expect(lines <= render_md.default_max_page_lines) catch |e| {
            std.debug.print("{s}: {d} lines\n", .{ page.path, lines });
            return e;
        };
    }
}

test "operator_package_page_lists_types_without_sections" {
    var s = try Scratch.init();
    defer s.deinit();
    const a = s.arena.allocator();
    try s.pages();
    const page = try s.tmp.dir.readFileAlloc(a, "out/" ++ pkg ++ ".md", 1 << 20);
    // No section of a type, and no table: the fields and values are on the type pages.
    try t.expect(std.mem.indexOf(u8, page, "\n### ") == null);
    try t.expect(std.mem.indexOf(u8, page, "| field |") == null);
    try t.expect(std.mem.indexOf(u8, page, "| value |") == null);
    // Each type of the package is a line: a link to its page, what it is, and the first sentence of its comment.
    const lines = [_][]const u8{
        "\n- [Host](" ++ pkg ++ "/Host.md) · message · A host the coordinator knows.\n",
        "\n- [Host.Role](" ++ pkg ++ "/Host.Role.md) · message · A role the host runs.\n",
        "\n- [Convergence](" ++ pkg ++ "/Convergence.md) · message · How far a service's hosts are from its desired version.\n",
        "\n- [HostsListRequest](" ++ pkg ++ "/HostsListRequest.md) · message · What Hosts.List takes.\n",
        "\n- [Host.Health](" ++ pkg ++ "/Host.Health.md) · enum · How the host's daemon says it is.\n",
        "\n- [ConvergenceState](" ++ pkg ++ "/ConvergenceState.md) · enum · _No comment in the proto._\n",
    };
    for (lines) |line| {
        t.expect(std.mem.indexOf(u8, page, line) != null) catch |e| {
            std.debug.print("no line {s} in\n{s}\n", .{ line, page });
            return e;
        };
    }
    // One line for each type of the package: all of them but Timestamp.
    try t.expectEqual(@as(usize, 98), std.mem.count(u8, page, "\n- [") - services.len);
}

test "operator_links_resolve" {
    var s = try Scratch.init();
    defer s.deinit();
    const a = s.arena.allocator();
    try s.pages();
    var out = try s.tmp.dir.openDir("out", .{ .iterate = true });
    defer out.close();
    const pages = try walk(a, out);
    const links = try brokenLinks(a, pages);
    for (links.broken) |b| std.debug.print("broken link {s}\n", .{b});
    try t.expectEqual(@as(usize, 0), links.broken.len);
    // Each service page links its package and its methods, each package page its services and types; the type links of a method or
    // type page are more.
    try t.expect(links.followed > 6 * (1 + methods.len) + 99);
    // The links of a method page and a type page: a type of the package by its name, one of another package by its full name.
    const host = find(pages, pkg ++ "/Host.md").?.text;
    try t.expect(std.mem.indexOf(u8, host, "| `seen` | `seen` | [google.protobuf.Timestamp](../google.protobuf/Timestamp.md) | 5 |") != null);
    try t.expect(std.mem.indexOf(u8, host, "| `roles` | `roles` | repeated [Host.Role](../" ++ pkg ++ "/Host.Role.md) | 6 |") != null);
    try t.expect(std.mem.indexOf(u8, host, "| `labels` | `labels` | map<string, string> | 4 |") != null);
    const list = find(pages, "Hosts/List.md").?.text;
    try t.expect(std.mem.indexOf(u8, list, "| `host` | `host` | [Host](../" ++ pkg ++ "/Host.md) | 5 |") != null);
}

test "operator_links_resolve: the checker names a link to no page and an anchor no heading has" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pages = [_]Written{
        .{ .path = "a.md", .text = "# A\n\n## Part one\n\n[ok](p/b.md) [self](#part-one) [gone](p/c.md) [no](#part-two) [up](../x.md)\n" },
        .{ .path = "p/b.md", .text = "# B\n\n[back](../a.md#part-one) [miss](../a.md#a-b) [bare](../a.md)\nNo closing ](x" },
    };
    const links = try brokenLinks(a, &pages);
    try t.expectEqual(@as(usize, 8), links.followed);
    try t.expectEqualStrings("a.md: p/c.md\na.md: #part-two\na.md: ../x.md\np/b.md: ../a.md#a-b", try std.mem.join(a, "\n", links.broken));
}
