// SPDX-License-Identifier: Apache-2.0
//! A JSON Schema validator (the dialect of https://json-schema.org/draft/2020-12/schema) that the tests use to check the schemas protodoc
//! writes, and the pinned meta-schemas the schemas are checked against. It implements exactly the keywords those documents use: type,
//! enum, const, pattern, minimum, maximum, exclusiveMinimum, exclusiveMaximum, minLength, maxLength, minItems, maxItems, uniqueItems, required, properties, additionalProperties,
//! propertyNames, items, allOf, anyOf, oneOf, not, $ref, $dynamicRef with $dynamicAnchor, $defs, $id and $anchor. The annotation keywords
//! ($schema, $vocabulary, $comment, title, description, default, deprecated, readOnly, writeOnly, examples, format, contentEncoding,
//! contentMediaType) are ignored on purpose, as the draft makes format an annotation by default. Every other keyword makes the check stop
//! with error.UnsupportedKeyword and the keyword in `diagnostic`, so a schema is never passed by a validator that skipped part of it;
//! a keyword of a schema that no instance reaches (a property the instance does not have) is not looked at. A $ref nothing answers to
//! is error.UnresolvedRef, a keyword with a value of the wrong shape is error.InvalidSchema, and a reference loop is error.TooDeep.
//! References resolve as RFC 3986 says for the cases used here: an absolute URI, a path that replaces the last segment of the base, a
//! "#" alone, "#" and a JSON pointer (~0 and ~1 undone), or "#name" for an anchor; dot segments and percent escapes are not handled.
//! A $dynamicRef resolves like a $ref, and when it lands on a $dynamicAnchor it takes the outermost resource of the dynamic scope (the
//! resources entered on the way to this schema) that has a $dynamicAnchor of the same name. Numbers compare by value (1 equals 1.0;
//! an integer beyond i64 compares as an f64, so two such integers that differ past its precision compare equal), "integer" takes a
//! float with no fraction, and string lengths count code points. Memory is never freed one piece at a time: pass an arena allocator, and
//! free the arena when the test ends.
//! The tests here check the sha256 of each embedded meta-schema file against its pinned value, that each meta-schema validates against the
//! meta-schema, that the meta-schema refuses defective schemas (including one that only $dynamicRef recursion reaches) and accepts good
//! ones, one accepted and one refused instance of each keyword, the three kinds of reference, the dynamic-scope rule, and each error.

const std = @import("std");
const regex = @import("regex_test.zig");
const Allocator = std.mem.Allocator;
const Value = std.json.Value;
const t = std.testing;

pub const meta_uri = "https://json-schema.org/draft/2020-12/schema";

pub const Error = error{
    OutOfMemory,
    UnsupportedKeyword,
    UnsupportedPattern,
    UnresolvedRef,
    InvalidSchema,
    TooDeep,
    DuplicateResource,
};

/// The first keyword that failed and where: `instance_path` is a JSON pointer into the instance ("" for the instance itself).
pub const Failure = struct { instance_path: []const u8, keyword: []const u8 };

/// One embedded meta-schema document: where it is served, its text, and the sha256 (lowercase hex) it is pinned to.
pub const MetaFile = struct { uri: []const u8, bytes: []const u8, sha256: []const u8 };

pub const meta_files = [_]MetaFile{
    .{ .uri = meta_uri, .bytes = @embedFile("testdata/metaschema/schema.json"), .sha256 = "41da76f5afb7ce062d248f762463a92f7ca47e4e0f905b224ba6afeef91ded0f" },
    .{ .uri = "https://json-schema.org/draft/2020-12/meta/core", .bytes = @embedFile("testdata/metaschema/meta/core.json"), .sha256 = "21f79d143fab1f180245c331e5657057045b36794d41fe151e6e4fed65035299" },
    .{ .uri = "https://json-schema.org/draft/2020-12/meta/applicator", .bytes = @embedFile("testdata/metaschema/meta/applicator.json"), .sha256 = "bf273b26f9f735b93ece78f2b61b36676e1d122ce78ab37ad5a2e45dfa1ca2b1" },
    .{ .uri = "https://json-schema.org/draft/2020-12/meta/unevaluated", .bytes = @embedFile("testdata/metaschema/meta/unevaluated.json"), .sha256 = "fc99f32188da41689a9382af174dd42e8b255e4374965c157b8286556b4ab2bc" },
    .{ .uri = "https://json-schema.org/draft/2020-12/meta/validation", .bytes = @embedFile("testdata/metaschema/meta/validation.json"), .sha256 = "e921c5b79264d3689af01c1af1ffdf692e09f1c45df90a0f08eb7288c9acdeab" },
    .{ .uri = "https://json-schema.org/draft/2020-12/meta/meta-data", .bytes = @embedFile("testdata/metaschema/meta/meta-data.json"), .sha256 = "c664d438a84d58889c8edecd248ce2f945a4bc0e3b087323b11303dc136abfbe" },
    .{ .uri = "https://json-schema.org/draft/2020-12/meta/format-annotation", .bytes = @embedFile("testdata/metaschema/meta/format-annotation.json"), .sha256 = "5c79404f831dd905c0f40fefac7c6f3e51bf3729b4a876a5c2020178d97f3bcc" },
    .{ .uri = "https://json-schema.org/draft/2020-12/meta/content", .bytes = @embedFile("testdata/metaschema/meta/content.json"), .sha256 = "a10456605b2b5bb12a1b4dcfc0300f02f54d3e8bb3646bed7724583866627682" },
};

/// Parses JSON text. Strings may point into `bytes`, so `bytes` must outlive the value.
pub fn parse(alloc: Allocator, bytes: []const u8) !Value {
    return std.json.parseFromSliceLeaky(Value, alloc, bytes, .{});
}

const Anchor = struct { schema: Value, root: bool };

/// A schema resource: a document, or a subschema with its own $id.
const Resource = struct {
    uri: []const u8,
    root: Value,
    anchors: std.StringHashMapUnmanaged(Anchor) = .empty,
    dynamic: std.StringHashMapUnmanaged(Anchor) = .empty,
};

/// The dynamic scope: the resources entered on the way to the schema being evaluated, innermost first.
const Frame = struct { res: *Resource, parent: ?*const Frame };

const Target = struct { res: *Resource, schema: Value, root: bool };

const Ctx = struct {
    res: *Resource,
    frame: *const Frame,
    obj: std.json.ObjectMap,
    inst: Value,
    path: []const u8,
};

const Keyword = enum {
    @"type",
    @"enum",
    @"const",
    pattern,
    minimum,
    maximum,
    exclusiveMinimum,
    exclusiveMaximum,
    minLength,
    maxLength,
    minItems,
    maxItems,
    uniqueItems,
    required,
    properties,
    additionalProperties,
    propertyNames,
    items,
    allOf,
    anyOf,
    oneOf,
    not,
    @"$ref",
    @"$dynamicRef",
    @"$defs",
    @"$id",
    @"$anchor",
    @"$dynamicAnchor",
};

const ignored = std.StaticStringMap(void).initComptime(.{
    .{ "$schema", {} },
    .{ "$vocabulary", {} },
    .{ "$comment", {} },
    .{ "title", {} },
    .{ "description", {} },
    .{ "default", {} },
    .{ "deprecated", {} },
    .{ "readOnly", {} },
    .{ "writeOnly", {} },
    .{ "examples", {} },
    .{ "format", {} },
    .{ "contentEncoding", {} },
    .{ "contentMediaType", {} },
});

const JsonType = enum { @"null", boolean, object, array, string, number, integer };

const max_depth = 400;

fn stripFragment(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfScalar(u8, s, '#') orelse s.len];
}

/// `ref` resolved against `base`; the result is allocated.
pub fn resolveUri(alloc: Allocator, base: []const u8, ref: []const u8) Allocator.Error![]u8 {
    const hash = std.mem.indexOfScalar(u8, ref, '#');
    const path = ref[0 .. hash orelse ref.len];
    const frag = if (hash) |h| ref[h..] else "";
    const base_path = stripFragment(base);
    if (path.len == 0) return std.mem.concat(alloc, u8, &.{ base_path, frag });
    const colon = std.mem.indexOfScalar(u8, path, ':');
    const slash = std.mem.indexOfScalar(u8, path, '/');
    if (colon != null and (slash == null or colon.? < slash.?)) return std.mem.concat(alloc, u8, &.{ path, frag });
    if (path[0] == '/') {
        var origin: []const u8 = "";
        if (std.mem.indexOf(u8, base_path, "://")) |i| {
            const rest = base_path[i + 3 ..];
            origin = base_path[0 .. i + 3 + (std.mem.indexOfScalar(u8, rest, '/') orelse rest.len)];
        }
        return std.mem.concat(alloc, u8, &.{ origin, path, frag });
    }
    const prefix = if (std.mem.lastIndexOfScalar(u8, base_path, '/')) |i| base_path[0 .. i + 1] else "";
    return std.mem.concat(alloc, u8, &.{ prefix, path, frag });
}

fn unescapeToken(alloc: Allocator, raw: []const u8) Allocator.Error![]const u8 {
    if (std.mem.indexOfScalar(u8, raw, '~') == null) return raw;
    const one = try std.mem.replaceOwned(u8, alloc, raw, "~1", "/");
    return std.mem.replaceOwned(u8, alloc, one, "~0", "~");
}

fn numberOf(v: Value) ?f64 {
    return switch (v) {
        .integer => |i| @as(f64, @floatFromInt(i)),
        .float => |f| f,
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

fn isInteger(v: Value) bool {
    return switch (v) {
        .integer, .number_string => true,
        .float => |f| std.math.isFinite(f) and f == @floor(f),
        else => false,
    };
}

/// JSON equality: numbers by value (an integer beyond i64 as an f64), arrays in order, objects without regard to key order.
pub fn jsonEql(a: Value, b: Value) bool {
    if (numberOf(a)) |x| {
        const y = numberOf(b) orelse return false;
        if (a == .integer and b == .integer) return a.integer == b.integer;
        return x == y;
    }
    switch (a) {
        .null => return b == .null,
        .bool => |x| return b == .bool and b.bool == x,
        .string => |s| return b == .string and std.mem.eql(u8, s, b.string),
        .array => |arr| {
            if (b != .array or arr.items.len != b.array.items.len) return false;
            for (arr.items, b.array.items) |x, y| if (!jsonEql(x, y)) return false;
            return true;
        },
        .object => |o| {
            if (b != .object or o.count() != b.object.count()) return false;
            var it = o.iterator();
            while (it.next()) |e| {
                const other = b.object.get(e.key_ptr.*) orelse return false;
                if (!jsonEql(e.value_ptr.*, other)) return false;
            }
            return true;
        },
        .integer, .float, .number_string => return false,
    }
}

pub const Validator = struct {
    alloc: Allocator,
    resources: std.StringHashMapUnmanaged(*Resource) = .empty,
    /// The keyword, reference or pattern behind the last error.
    diagnostic: []const u8 = "",
    failure: ?Failure = null,
    depth: usize = 0,

    pub fn init(alloc: Allocator) Validator {
        return .{ .alloc = alloc };
    }

    /// Registers a schema document under `base_uri` (and under its own $id, resolved against `base_uri`, when it has one) together with
    /// every subschema that has an $id and every anchor. A uri registered twice is error.DuplicateResource.
    pub fn addDocument(self: *Validator, base_uri: []const u8, doc: Value) Error!void {
        var uri = stripFragment(base_uri);
        if (doc == .object) {
            if (doc.object.get("$id")) |id| {
                if (id == .string) uri = stripFragment(try resolveUri(self.alloc, base_uri, id.string));
            }
        }
        const res = try self.register(uri, doc);
        const alias = stripFragment(base_uri);
        if (!std.mem.eql(u8, alias, uri)) {
            const gop = try self.resources.getOrPut(self.alloc, try self.alloc.dupe(u8, alias));
            if (gop.found_existing) return error.DuplicateResource;
            gop.value_ptr.* = res;
        }
        try self.walk(res, doc, true);
    }

    /// Checks `instance` against the schema at `uri` (a registered uri, with an optional fragment). Null when it is valid, else the
    /// first failing keyword.
    pub fn validate(self: *Validator, uri: []const u8, instance: Value) Error!?Failure {
        self.failure = null;
        self.depth = 0;
        const tg = try self.resolveTarget("", uri);
        const frame = Frame{ .res = tg.res, .parent = null };
        if (try self.eval(tg.schema, tg.res, &frame, tg.root, instance, "")) return null;
        return self.failure orelse Failure{ .instance_path = "", .keyword = "" };
    }

    fn register(self: *Validator, uri: []const u8, doc: Value) Error!*Resource {
        const gop = try self.resources.getOrPut(self.alloc, try self.alloc.dupe(u8, uri));
        if (gop.found_existing) return error.DuplicateResource;
        const res = try self.alloc.create(Resource);
        res.* = .{ .uri = gop.key_ptr.*, .root = doc };
        gop.value_ptr.* = res;
        return res;
    }

    fn invalid(self: *Validator, name: []const u8) Error {
        self.diagnostic = name;
        return error.InvalidSchema;
    }

    fn unresolved(self: *Validator, ref: []const u8) Error {
        self.diagnostic = ref;
        return error.UnresolvedRef;
    }

    /// Registers the resources and anchors inside `v`, a schema in resource `res`. Only the places a subschema can sit are searched, so a
    /// property named "$id" is not taken for one.
    fn walk(self: *Validator, res: *Resource, v: Value, is_root: bool) Error!void {
        if (v != .object) return;
        const o = v.object;
        var cur = res;
        var at_root = is_root;
        if (!is_root) {
            if (o.get("$id")) |id| {
                if (id == .string) {
                    cur = try self.register(stripFragment(try resolveUri(self.alloc, res.uri, id.string)), v);
                    at_root = true;
                }
            }
        }
        if (o.get("$anchor")) |a| {
            if (a == .string) try cur.anchors.put(self.alloc, a.string, .{ .schema = v, .root = at_root });
        }
        if (o.get("$dynamicAnchor")) |a| {
            if (a == .string) {
                try cur.anchors.put(self.alloc, a.string, .{ .schema = v, .root = at_root });
                try cur.dynamic.put(self.alloc, a.string, .{ .schema = v, .root = at_root });
            }
        }
        for ([_][]const u8{ "$defs", "properties" }) |key| {
            if (o.get(key)) |m| try self.walkMap(cur, m);
        }
        for ([_][]const u8{ "additionalProperties", "propertyNames", "items", "not" }) |key| {
            if (o.get(key)) |s| try self.walk(cur, s, false);
        }
        for ([_][]const u8{ "allOf", "anyOf", "oneOf" }) |key| {
            if (o.get(key)) |l| {
                if (l == .array) for (l.array.items) |s| try self.walk(cur, s, false);
            }
        }
    }

    fn walkMap(self: *Validator, res: *Resource, m: Value) Error!void {
        if (m != .object) return;
        var it = m.object.iterator();
        while (it.next()) |e| try self.walk(res, e.value_ptr.*, false);
    }

    fn resolveTarget(self: *Validator, base: []const u8, ref: []const u8) Error!Target {
        const full = try resolveUri(self.alloc, base, ref);
        const hash = std.mem.indexOfScalar(u8, full, '#');
        const res = self.resources.get(full[0 .. hash orelse full.len]) orelse return self.unresolved(ref);
        const frag = if (hash) |h| full[h + 1 ..] else "";
        if (frag.len == 0) return .{ .res = res, .schema = res.root, .root = true };
        if (frag[0] != '/') {
            const an = res.anchors.get(frag) orelse return self.unresolved(ref);
            return .{ .res = res, .schema = an.schema, .root = an.root };
        }
        var cur = res.root;
        var it = std.mem.splitScalar(u8, frag[1..], '/');
        while (it.next()) |raw| {
            const tok = try unescapeToken(self.alloc, raw);
            switch (cur) {
                .object => |o| cur = o.get(tok) orelse return self.unresolved(ref),
                .array => |arr| {
                    const i = std.fmt.parseInt(usize, tok, 10) catch return self.unresolved(ref);
                    if (i >= arr.items.len) return self.unresolved(ref);
                    cur = arr.items[i];
                },
                else => return self.unresolved(ref),
            }
        }
        return .{ .res = res, .schema = cur, .root = false };
    }

    fn childPath(self: *Validator, path: []const u8, token: []const u8) Error![]const u8 {
        var l: std.ArrayList(u8) = .empty;
        try l.appendSlice(self.alloc, path);
        try l.append(self.alloc, '/');
        for (token) |ch| {
            switch (ch) {
                '~' => try l.appendSlice(self.alloc, "~0"),
                '/' => try l.appendSlice(self.alloc, "~1"),
                else => try l.append(self.alloc, ch),
            }
        }
        return l.items;
    }

    fn indexPath(self: *Validator, path: []const u8, i: usize) Error![]const u8 {
        return std.fmt.allocPrint(self.alloc, "{s}/{d}", .{ path, i });
    }

    fn check(self: *Validator, ok: bool, path: []const u8, kw: Keyword) bool {
        if (!ok) self.failure = .{ .instance_path = path, .keyword = @tagName(kw) };
        return ok;
    }

    fn eval(self: *Validator, schema: Value, res0: *Resource, frame0: *const Frame, root: bool, inst: Value, path: []const u8) Error!bool {
        switch (schema) {
            .bool => |b| {
                if (!b) self.failure = .{ .instance_path = path, .keyword = "false schema" };
                return b;
            },
            .object => {},
            else => return self.invalid("schema"),
        }
        const o = schema.object;
        if (self.depth >= max_depth) return error.TooDeep;
        self.depth += 1;
        defer self.depth -= 1;
        var res = res0;
        var entered: Frame = undefined;
        var frame = frame0;
        if (!root) {
            if (o.get("$id")) |idv| {
                if (idv != .string) return self.invalid("$id");
                const uri = stripFragment(try resolveUri(self.alloc, res.uri, idv.string));
                const nr = self.resources.get(uri) orelse return self.unresolved(idv.string);
                if (nr != res) {
                    entered = .{ .res = nr, .parent = frame0 };
                    frame = &entered;
                    res = nr;
                }
            }
        }
        const c = Ctx{ .res = res, .frame = frame, .obj = o, .inst = inst, .path = path };
        var ok = true;
        var it = o.iterator();
        while (it.next()) |e| {
            const kw = std.meta.stringToEnum(Keyword, e.key_ptr.*) orelse {
                if (ignored.has(e.key_ptr.*)) continue;
                self.diagnostic = e.key_ptr.*;
                return error.UnsupportedKeyword;
            };
            if (!try self.keyword(kw, e.value_ptr.*, c)) ok = false;
        }
        return ok;
    }

    fn typeIs(self: *Validator, name: []const u8, inst: Value) Error!bool {
        const ty = std.meta.stringToEnum(JsonType, name) orelse return self.invalid("type");
        return switch (ty) {
            .@"null" => inst == .null,
            .boolean => inst == .bool,
            .object => inst == .object,
            .array => inst == .array,
            .string => inst == .string,
            .number => numberOf(inst) != null,
            .integer => isInteger(inst),
        };
    }

    fn count(self: *Validator, val: Value, kw: Keyword) Error!usize {
        switch (val) {
            .integer => |i| {
                if (i < 0) return self.invalid(@tagName(kw));
                return @intCast(i);
            },
            .float => |f| {
                if (!(f >= 0 and f == @floor(f) and f < 1e15)) return self.invalid(@tagName(kw));
                return @intFromFloat(f);
            },
            else => return self.invalid(@tagName(kw)),
        }
    }

    fn enter(self: *Validator, tg: Target, c: Ctx) Error!bool {
        const pushed = Frame{ .res = tg.res, .parent = c.frame };
        const frame: *const Frame = if (tg.res == c.res) c.frame else &pushed;
        return self.eval(tg.schema, tg.res, frame, tg.root, c.inst, c.path);
    }

    fn keyword(self: *Validator, kw: Keyword, val: Value, c: Ctx) Error!bool {
        switch (kw) {
            .@"$defs", .@"$id", .@"$anchor", .@"$dynamicAnchor" => return true,
            .@"type" => {
                const ok = switch (val) {
                    .string => |s| try self.typeIs(s, c.inst),
                    .array => |arr| blk: {
                        var any = false;
                        for (arr.items) |e| {
                            if (e != .string) return self.invalid("type");
                            if (try self.typeIs(e.string, c.inst)) any = true;
                        }
                        break :blk any;
                    },
                    else => return self.invalid("type"),
                };
                return self.check(ok, c.path, kw);
            },
            .@"enum" => {
                if (val != .array) return self.invalid("enum");
                for (val.array.items) |e| if (jsonEql(e, c.inst)) return true;
                return self.check(false, c.path, kw);
            },
            .@"const" => return self.check(jsonEql(val, c.inst), c.path, kw),
            .pattern => {
                if (val != .string) return self.invalid("pattern");
                if (c.inst != .string) return true;
                const m = regex.matches(self.alloc, val.string, c.inst.string) catch |e| {
                    if (e == error.UnsupportedPattern) self.diagnostic = val.string;
                    return e;
                };
                return self.check(m, c.path, kw);
            },
            .minimum, .maximum, .exclusiveMinimum, .exclusiveMaximum => {
                const bound = numberOf(val) orelse return self.invalid(@tagName(kw));
                const x = numberOf(c.inst) orelse return true;
                const ok = switch (kw) {
                    .minimum => x >= bound,
                    .maximum => x <= bound,
                    .exclusiveMinimum => x > bound,
                    else => x < bound,
                };
                return self.check(ok, c.path, kw);
            },
            .minLength, .maxLength => {
                const n = try self.count(val, kw);
                if (c.inst != .string) return true;
                const len = std.unicode.utf8CountCodepoints(c.inst.string) catch c.inst.string.len;
                return self.check(if (kw == .minLength) len >= n else len <= n, c.path, kw);
            },
            .minItems, .maxItems => {
                const n = try self.count(val, kw);
                if (c.inst != .array) return true;
                const len = c.inst.array.items.len;
                return self.check(if (kw == .minItems) len >= n else len <= n, c.path, kw);
            },
            .uniqueItems => {
                if (val != .bool) return self.invalid("uniqueItems");
                if (!val.bool or c.inst != .array) return true;
                const items = c.inst.array.items;
                for (items, 0..) |x, i| {
                    for (items[i + 1 ..]) |y| if (jsonEql(x, y)) return self.check(false, c.path, kw);
                }
                return true;
            },
            .required => {
                if (val != .array) return self.invalid("required");
                var ok = true;
                for (val.array.items) |e| {
                    if (e != .string) return self.invalid("required");
                    if (c.inst == .object and !c.inst.object.contains(e.string)) ok = false;
                }
                return self.check(ok, c.path, kw);
            },
            .properties => {
                if (val != .object) return self.invalid("properties");
                if (c.inst != .object) return true;
                var it = val.object.iterator();
                while (it.next()) |e| {
                    const child = c.inst.object.get(e.key_ptr.*) orelse continue;
                    const p = try self.childPath(c.path, e.key_ptr.*);
                    if (!try self.eval(e.value_ptr.*, c.res, c.frame, false, child, p)) return false;
                }
                return true;
            },
            .additionalProperties => {
                if (c.inst != .object) return true;
                const props = c.obj.get("properties");
                var it = c.inst.object.iterator();
                while (it.next()) |e| {
                    if (props) |ps| {
                        if (ps == .object and ps.object.contains(e.key_ptr.*)) continue;
                    }
                    const p = try self.childPath(c.path, e.key_ptr.*);
                    if (!try self.eval(val, c.res, c.frame, false, e.value_ptr.*, p)) return false;
                }
                return true;
            },
            .propertyNames => {
                if (c.inst != .object) return true;
                var it = c.inst.object.iterator();
                while (it.next()) |e| {
                    if (!try self.eval(val, c.res, c.frame, false, .{ .string = e.key_ptr.* }, c.path)) return false;
                }
                return true;
            },
            .items => {
                if (c.inst != .array) return true;
                for (c.inst.array.items, 0..) |item, i| {
                    const p = try self.indexPath(c.path, i);
                    if (!try self.eval(val, c.res, c.frame, false, item, p)) return false;
                }
                return true;
            },
            .allOf, .anyOf, .oneOf => {
                if (val != .array or val.array.items.len == 0) return self.invalid(@tagName(kw));
                // anyOf and oneOf judge their subschemas: a subschema that fails inside one that passes is no failure of the instance.
                const before = self.failure;
                var passed: usize = 0;
                for (val.array.items) |sub| {
                    if (try self.eval(sub, c.res, c.frame, false, c.inst, c.path)) {
                        passed += 1;
                    } else if (kw == .allOf) {
                        return false;
                    }
                }
                if (kw != .allOf) self.failure = before;
                return switch (kw) {
                    .allOf => true,
                    .anyOf => self.check(passed > 0, c.path, kw),
                    else => self.check(passed == 1, c.path, kw),
                };
            },
            .not => {
                const before = self.failure;
                const passed = try self.eval(val, c.res, c.frame, false, c.inst, c.path);
                self.failure = before;
                return self.check(!passed, c.path, kw);
            },
            .@"$ref" => {
                if (val != .string) return self.invalid("$ref");
                return self.enter(try self.resolveTarget(c.res.uri, val.string), c);
            },
            .@"$dynamicRef" => {
                if (val != .string) return self.invalid("$dynamicRef");
                var chosen = try self.resolveTarget(c.res.uri, val.string);
                if (std.mem.indexOfScalar(u8, val.string, '#')) |h| {
                    const name = val.string[h + 1 ..];
                    if (name.len > 0 and name[0] != '/' and chosen.res.dynamic.contains(name)) {
                        var f: ?*const Frame = c.frame;
                        while (f) |fr| : (f = fr.parent) {
                            if (fr.res.dynamic.get(name)) |an| chosen = .{ .res = fr.res, .schema = an.schema, .root = an.root };
                        }
                    }
                }
                return self.enter(chosen, c);
            },
        }
    }
};

/// A validator holding the eight pinned meta-schema documents. Use an arena allocator.
pub fn metaValidator(alloc: Allocator) !Validator {
    var v = Validator.init(alloc);
    for (meta_files) |f| try v.addDocument(f.uri, try parse(alloc, f.bytes));
    return v;
}

// ---- tests ----

pub const test_uri = "https://t.test/s";

/// JSON text with ' for ", so the tests need no escapes.
pub fn q(a: Allocator, s: []const u8) ![]u8 {
    const out = try a.dupe(u8, s);
    for (out) |*ch| {
        if (ch.* == '\'') ch.* = '"';
    }
    return out;
}

pub fn j(a: Allocator, s: []const u8) !Value {
    return parse(a, try q(a, s));
}

pub fn build(a: Allocator, schema: []const u8) !Validator {
    var v = Validator.init(a);
    try v.addDocument(test_uri, try j(a, schema));
    return v;
}

pub fn run(a: Allocator, schema: []const u8, inst: []const u8) !?Failure {
    var v = try build(a, schema);
    return v.validate(test_uri, try j(a, inst));
}

pub fn accept(a: Allocator, schema: []const u8, inst: []const u8) !void {
    if (try run(a, schema, inst)) |f| {
        std.debug.print("unexpected failure of {s} at '{s}' for {s}\n", .{ f.keyword, f.instance_path, inst });
        return error.TestUnexpectedResult;
    }
}

pub fn refuse(a: Allocator, schema: []const u8, inst: []const u8, keyword: []const u8, path: []const u8) !void {
    const f = (try run(a, schema, inst)) orelse {
        std.debug.print("instance {s} was accepted by {s}\n", .{ inst, schema });
        return error.TestUnexpectedResult;
    };
    try t.expectEqualStrings(keyword, f.keyword);
    try t.expectEqualStrings(path, f.instance_path);
}

test "meta-schema files: each embedded file has its pinned sha256" {
    for (meta_files) |f| {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(f.bytes, &digest, .{});
        const hex = std.fmt.bytesToHex(digest, .lower);
        try t.expectEqualStrings(f.sha256, &hex);
    }
}

test "meta-schema: each of the eight documents validates against the meta-schema" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v = try metaValidator(a);
    try t.expectEqual(@as(usize, 8), meta_files.len);
    for (meta_files) |f| {
        const failure = try v.validate(meta_uri, try parse(a, f.bytes));
        try t.expect(failure == null);
    }
}

fn metaRefuses(a: Allocator, v: *Validator, schema: []const u8) !void {
    if ((try v.validate(meta_uri, try j(a, schema))) == null) {
        std.debug.print("the meta-schema accepted {s}\n", .{schema});
        return error.TestUnexpectedResult;
    }
}

test "meta-schema: it refuses each defective schema" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v = try metaValidator(a);
    const defective = [_][]const u8{
        "{'type':'objekt'}",
        "{'type':[]}",
        "{'type':['string','string']}",
        "{'properties':{'a':5}}",
        "{'properties':[]}",
        "{'required':['a','a']}",
        "{'required':[1]}",
        "{'minItems':-1}",
        "{'minItems':1.5}",
        "{'$defs':{'x':'y'}}",
        "{'anyOf':[]}",
        "{'enum':5}",
        "{'additionalProperties':'no'}",
        "{'items':{'type':'nope'}}",
        "{'pattern':5}",
        "{'$anchor':'1bad'}",
        "{'$id':'a#frag'}",
        "{'not':{'properties':{'p':{'minimum':'0'}}}}",
        "5",
        "'text'",
        "[]",
    };
    for (defective) |s| try metaRefuses(a, &v, s);
}

test "meta-schema: the failing keyword and place of two refusals" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v = try metaValidator(a);
    const f1 = (try v.validate(meta_uri, try j(a, "{'type':'objekt'}"))).?;
    try t.expectEqualStrings("anyOf", f1.keyword);
    try t.expectEqualStrings("/type", f1.instance_path);
    // The $dynamicRef of "not" and then of "properties" and of the property leads back to the whole meta-schema, which reaches "minimum".
    const f2 = (try v.validate(meta_uri, try j(a, "{'not':{'properties':{'p':{'minimum':'0'}}}}"))).?;
    try t.expectEqualStrings("type", f2.keyword);
    try t.expectEqualStrings("/not/properties/p/minimum", f2.instance_path);
}

test "meta-schema: it accepts the boolean schemas, the empty schema and a schema using every implemented keyword" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var v = try metaValidator(a);
    const good = [_][]const u8{
        "true",
        "false",
        "{}",
        "{'$id':'https://t.test/x#'}",
        "{'$anchor':'a_b-c.d'}",
        "{'type':'string'}",
        "{'type':['string','null']}",
        "{'$defs':{'n':{'type':'integer'}},'$ref':'#/$defs/n'}",
        "{'$id':'https://t.test/full','$schema':'https://json-schema.org/draft/2020-12/schema','$comment':'c','$anchor':'top'," ++
            "'$dynamicAnchor':'dyn','$dynamicRef':'#dyn','$ref':'#/$defs/n'," ++
            "'$defs':{'n':{'type':'integer','minimum':0,'maximum':9,'exclusiveMinimum':-1,'exclusiveMaximum':10}}," ++
            "'type':['object','null'],'enum':[{}],'const':{},'required':['a'],'minItems':0,'maxItems':3,'uniqueItems':true," ++
            "'properties':{'a':{'type':'string','pattern':'^a','minLength':1,'maxLength':5,'format':'date-time'," ++
            "'contentEncoding':'base64','contentMediaType':'text/plain'}}," ++
            "'additionalProperties':false,'propertyNames':{'pattern':'^[a-z]+$'},'items':{'$ref':'#/$defs/n'}," ++
            "'allOf':[true],'anyOf':[{}],'oneOf':[{}],'not':false," ++
            "'title':'t','description':'d','default':{},'deprecated':false,'readOnly':true,'writeOnly':false,'examples':[1]}",
    };
    for (good) |s| {
        const f = try v.validate(meta_uri, try j(a, s));
        if (f) |x| {
            std.debug.print("the meta-schema refused {s} at {s} ({s})\n", .{ s, x.instance_path, x.keyword });
            return error.TestUnexpectedResult;
        }
    }
}
