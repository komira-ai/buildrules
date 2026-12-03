// SPDX-License-Identifier: Apache-2.0
//! The pool of a decoded FileDescriptorSet (descriptor.zig): every element by its full name, every type a field, extension or method
//! names resolved to the element it means, and the comments of each element (comments.zig). The root of the `protodoc` module, which
//! also gives its parts: `wire`, `descriptor`, `comments` and `schema` (the JSON Schema of a message, schema.zig).
//!
//! Full names are protobuf's, without the leading dot: `pkg.Message`, `pkg.Message.Nested`, `pkg.Message.field`, `pkg.Service`,
//! `pkg.Service.Method`, `pkg.Enum`; an enum value is a sibling of its enum, as in protobuf (`pkg.VALUE` for a value of `pkg.Enum`,
//! `pkg.Message.VALUE` for one of an enum nested in `pkg.Message`). Each dotted prefix of a package is a package name.
//!
//! `build` refuses, with a `Diagnostic` whose message names the element and the field:
//! - a full name defined twice, unless both are packages (`error.DuplicateName`);
//! - a type name without its leading dot (`error.UnqualifiedName`): a compiler writes every reference fully qualified, so a relative
//!   name is not resolved;
//! - a type name that resolves to nothing (`error.UnresolvedName`);
//! - a type name that resolves to the wrong kind of element: a method's input or output, an extension's extendee, or a field of type
//!   message or group that is not a message; a field of type enum that is not an enum; a field with no type that is neither
//!   (`error.WrongKind`).
//!
//! The lists are in the order of the set: file by file, each element before what is nested in it, declarations in order. The index is a
//! hash map, used only to look names up, never walked, so nothing the pool gives depends on its order. Everything is allocated from
//! `alloc` and never freed one by one: give it an arena.

const std = @import("std");
pub const wire = @import("wire.zig");
pub const descriptor = @import("descriptor.zig");
pub const comments = @import("comments.zig");
pub const schema = @import("schema.zig");
const Allocator = std.mem.Allocator;

pub const Error = Allocator.Error || error{ DuplicateName, UnqualifiedName, UnresolvedName, WrongKind };

/// What `build` refused, for a person to read. Allocated from the allocator given to `build`.
pub const Diagnostic = struct {
    message: []const u8 = "",
};

pub const Kind = enum {
    package,
    message,
    @"enum",
    enum_value,
    service,
    method,
    field,
    extension,

    /// The kind with its article, as a sentence says it.
    pub fn word(self: Kind) []const u8 {
        return switch (self) {
            .package => "a package",
            .message => "a message",
            .@"enum" => "an enum",
            .enum_value => "an enum value",
            .service => "a service",
            .method => "a method",
            .field => "a field",
            .extension => "an extension",
        };
    }
};

/// What a full name is: its kind, its position in the pool's list of that kind (for a package, 0), and the file it is defined in
/// (for a package, the first file that declares it).
pub const Symbol = struct {
    kind: Kind,
    index: u32,
    file: u32,
};

/// Where an element is: its file in the set and its path in that file's source code info.
pub const Place = struct {
    file: u32,
    path: []const i32,
};

pub const Message = struct { full_name: []const u8, at: Place, desc: *const descriptor.Message };
pub const Enum = struct { full_name: []const u8, at: Place, desc: *const descriptor.Enum };
pub const EnumValue = struct { full_name: []const u8, at: Place, desc: *const descriptor.EnumValue, parent: u32 };
pub const Service = struct { full_name: []const u8, at: Place, desc: *const descriptor.Service };
pub const Method = struct {
    full_name: []const u8,
    at: Place,
    desc: *const descriptor.Method,
    /// The service, in `Pool.services`.
    service: u32,
    /// The input and output messages, in `Pool.messages`.
    input: u32,
    output: u32,
};
/// A field of a message, or an extension.
pub const Field = struct {
    full_name: []const u8,
    at: Place,
    desc: *const descriptor.Field,
    /// The message the field is declared in (for an extension, the one it is declared in, if any), in `Pool.messages`.
    parent: ?u32,
    /// The message or enum `type_name` names, or null for a scalar.
    type_ref: ?Symbol = null,
    /// For an extension, the message it extends, in `Pool.messages`.
    extendee: ?u32 = null,
};

/// How many of each element the pool holds.
pub const Counts = struct {
    files: usize,
    messages: usize,
    fields: usize,
    extensions: usize,
    enums: usize,
    enum_values: usize,
    services: usize,
    methods: usize,
};

pub const Pool = struct {
    set: descriptor.Set,
    messages: []const Message,
    fields: []const Field,
    extensions: []const Field,
    enums: []const Enum,
    enum_values: []const EnumValue,
    services: []const Service,
    methods: []const Method,
    names: std.StringHashMapUnmanaged(Symbol),

    /// The element of `full_name` (no leading dot), or null.
    pub fn lookup(self: *const Pool, full_name: []const u8) ?Symbol {
        return self.names.get(full_name);
    }

    pub fn counts(self: *const Pool) Counts {
        return .{
            .files = self.set.files.len,
            .messages = self.messages.len,
            .fields = self.fields.len,
            .extensions = self.extensions.len,
            .enums = self.enums.len,
            .enum_values = self.enum_values.len,
            .services = self.services.len,
            .methods = self.methods.len,
        };
    }

    /// The documentation of the element at `at` (comments.doc), or null when its file has no comment for it.
    pub fn doc(self: *const Pool, alloc: Allocator, at: Place) Allocator.Error!?[]u8 {
        const loc = comments.find(self.set.files[at.file].locations, at.path) orelse return null;
        return comments.doc(alloc, loc);
    }

    /// The package conventions text of file `file` (comments.conventions).
    pub fn conventions(self: *const Pool, alloc: Allocator, file: u32) Allocator.Error!?[]u8 {
        return comments.conventions(alloc, self.set.files[file].locations);
    }
};

/// The pool of `set`, whose slices it points into; on a refusal, `diag.message` says what was refused.
pub fn build(alloc: Allocator, set: descriptor.Set, diag: *Diagnostic) Error!Pool {
    var b: Builder = .{ .alloc = alloc, .diag = diag, .set = set };
    for (set.files, 0..) |*file, i| try b.addFile(file, @intCast(i));
    for (b.fields.items) |*f| try b.resolveField(f, false);
    for (b.extensions.items) |*f| try b.resolveField(f, true);
    for (b.methods.items) |*m| {
        m.input = (try b.resolve(m.full_name, "input_type", m.desc.input_type, .message)).index;
        m.output = (try b.resolve(m.full_name, "output_type", m.desc.output_type, .message)).index;
    }
    return .{
        .set = set,
        .messages = b.messages.items,
        .fields = b.fields.items,
        .extensions = b.extensions.items,
        .enums = b.enums.items,
        .enum_values = b.enum_values.items,
        .services = b.services.items,
        .methods = b.methods.items,
        .names = b.names,
    };
}

/// What a type name must resolve to.
const Want = enum { message, @"enum", message_or_enum };

const Builder = struct {
    alloc: Allocator,
    diag: *Diagnostic,
    set: descriptor.Set,
    messages: std.ArrayList(Message) = .empty,
    fields: std.ArrayList(Field) = .empty,
    extensions: std.ArrayList(Field) = .empty,
    enums: std.ArrayList(Enum) = .empty,
    enum_values: std.ArrayList(EnumValue) = .empty,
    services: std.ArrayList(Service) = .empty,
    methods: std.ArrayList(Method) = .empty,
    names: std.StringHashMapUnmanaged(Symbol) = .empty,

    /// Sets the diagnostic to the concatenation of `parts` and returns `err` (or the failure to allocate the message).
    fn fail(self: *Builder, err: Error, parts: []const []const u8) Error {
        self.diag.message = std.mem.concat(self.alloc, u8, parts) catch |e| return e;
        return err;
    }

    fn join(self: *Builder, scope: []const u8, name: []const u8) Allocator.Error![]const u8 {
        if (scope.len == 0) return name;
        return std.mem.concat(self.alloc, u8, &.{ scope, ".", name });
    }

    fn path(self: *Builder, parent: []const i32, field: i32, index: usize) Allocator.Error![]const i32 {
        return std.mem.concat(self.alloc, i32, &.{ parent, &.{ field, @intCast(index) } });
    }

    fn define(self: *Builder, full_name: []const u8, sym: Symbol) Error!void {
        const slot = try self.names.getOrPut(self.alloc, full_name);
        if (slot.found_existing) {
            const was = slot.value_ptr.*;
            if (was.kind == .package and sym.kind == .package) return;
            const first = self.set.files[was.file].name;
            const second = self.set.files[sym.file].name;
            return self.fail(error.DuplicateName, &.{ full_name, " is defined twice: as ", was.kind.word(), " in ", first, " and as ", sym.kind.word(), " in ", second });
        }
        slot.value_ptr.* = sym;
    }

    fn addFile(self: *Builder, file: *const descriptor.File, i: u32) Error!void {
        const pkg = file.package;
        // Each dotted prefix of the package: `a`, then `a.b`, for package `a.b`.
        var end: usize = 0;
        while (end < pkg.len) {
            end = std.mem.indexOfScalarPos(u8, pkg, end + 1, '.') orelse pkg.len;
            try self.define(pkg[0..end], .{ .kind = .package, .index = 0, .file = i });
        }
        for (file.messages, 0..) |*m, k| try self.addMessage(m, pkg, .{ .file = i, .path = try self.path(&.{}, 4, k) });
        for (file.enums, 0..) |*e, k| try self.addEnum(e, pkg, .{ .file = i, .path = try self.path(&.{}, 5, k) });
        for (file.extensions, 0..) |*f, k| try self.addField(f, pkg, null, .{ .file = i, .path = try self.path(&.{}, 7, k) }, .extension);
        for (file.services, 0..) |*s, k| {
            const at: Place = .{ .file = i, .path = try self.path(&.{}, 6, k) };
            const full = try self.join(pkg, s.name);
            const index: u32 = @intCast(self.services.items.len);
            try self.define(full, .{ .kind = .service, .index = index, .file = i });
            try self.services.append(self.alloc, .{ .full_name = full, .at = at, .desc = s });
            for (s.methods, 0..) |*m, j| {
                const mfull = try self.join(full, m.name);
                try self.define(mfull, .{ .kind = .method, .index = @intCast(self.methods.items.len), .file = i });
                try self.methods.append(self.alloc, .{
                    .full_name = mfull,
                    .at = .{ .file = i, .path = try self.path(at.path, 2, j) },
                    .desc = m,
                    .service = index,
                    .input = 0,
                    .output = 0,
                });
            }
        }
    }

    fn addMessage(self: *Builder, m: *const descriptor.Message, scope: []const u8, at: Place) Error!void {
        const full = try self.join(scope, m.name);
        const index: u32 = @intCast(self.messages.items.len);
        try self.define(full, .{ .kind = .message, .index = index, .file = at.file });
        try self.messages.append(self.alloc, .{ .full_name = full, .at = at, .desc = m });
        for (m.fields, 0..) |*f, k| try self.addField(f, full, index, .{ .file = at.file, .path = try self.path(at.path, 2, k) }, .field);
        for (m.nested, 0..) |*n, k| try self.addMessage(n, full, .{ .file = at.file, .path = try self.path(at.path, 3, k) });
        for (m.enums, 0..) |*e, k| try self.addEnum(e, full, .{ .file = at.file, .path = try self.path(at.path, 4, k) });
        for (m.extensions, 0..) |*f, k| try self.addField(f, full, index, .{ .file = at.file, .path = try self.path(at.path, 6, k) }, .extension);
    }

    fn addEnum(self: *Builder, e: *const descriptor.Enum, scope: []const u8, at: Place) Error!void {
        const full = try self.join(scope, e.name);
        const index: u32 = @intCast(self.enums.items.len);
        try self.define(full, .{ .kind = .@"enum", .index = index, .file = at.file });
        try self.enums.append(self.alloc, .{ .full_name = full, .at = at, .desc = e });
        for (e.values, 0..) |*v, k| {
            const vfull = try self.join(scope, v.name);
            try self.define(vfull, .{ .kind = .enum_value, .index = @intCast(self.enum_values.items.len), .file = at.file });
            try self.enum_values.append(self.alloc, .{
                .full_name = vfull,
                .at = .{ .file = at.file, .path = try self.path(at.path, 2, k) },
                .desc = v,
                .parent = index,
            });
        }
    }

    fn addField(self: *Builder, f: *const descriptor.Field, scope: []const u8, parent: ?u32, at: Place, kind: Kind) Error!void {
        const full = try self.join(scope, f.name);
        const list = if (kind == .field) &self.fields else &self.extensions;
        try self.define(full, .{ .kind = kind, .index = @intCast(list.items.len), .file = at.file });
        try list.append(self.alloc, .{ .full_name = full, .at = at, .desc = f, .parent = parent });
    }

    /// Resolves the type of `f`, a field or (`extension`) an extension, and the extendee of an extension.
    fn resolveField(self: *Builder, f: *Field, extension: bool) Error!void {
        const d = f.desc;
        const want: ?Want = switch (d.field_type) {
            10, 11 => .message,
            14 => .@"enum",
            else => if (d.type_name.len != 0) .message_or_enum else null,
        };
        if (want) |w| f.type_ref = try self.resolve(f.full_name, "type_name", d.type_name, w);
        if (extension) f.extendee = (try self.resolve(f.full_name, "extendee", d.extendee, .message)).index;
    }

    /// What `name` (attribute `attr` of `owner`) names, which must be what `want` says.
    fn resolve(self: *Builder, owner: []const u8, attr: []const u8, name: []const u8, want: Want) Error!Symbol {
        if (name.len == 0 or name[0] != '.') {
            return self.fail(error.UnqualifiedName, &.{ owner, ": ", attr, " \"", name, "\" is not a full name (it has no leading dot)" });
        }
        const sym = self.names.get(name[1..]) orelse
            return self.fail(error.UnresolvedName, &.{ owner, ": ", attr, " \"", name, "\" resolves to nothing" });
        const ok = switch (want) {
            .message => sym.kind == .message,
            .@"enum" => sym.kind == .@"enum",
            .message_or_enum => sym.kind == .message or sym.kind == .@"enum",
        };
        if (!ok) {
            const wanted = switch (want) {
                .message => "a message",
                .@"enum" => "an enum",
                .message_or_enum => "a message or an enum",
            };
            return self.fail(error.WrongKind, &.{ owner, ": ", attr, " \"", name, "\" is ", sym.kind.word(), ", not ", wanted });
        }
        return sym;
    }
};
