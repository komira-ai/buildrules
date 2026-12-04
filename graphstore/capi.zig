//! The C ABI of the graph reader and writer (docs/capi.md; the declarations are graphstore.h): a program in another language, such as Mojo,
//! opens a store, opens a reader at the head or at a manifest digest, and makes point reads and range scans over the layered tables; and it
//! builds tables from rows in key order, writes each as a layer, and commits a manifest that lists them with a compare-and-set on the head
//! (writer.zig). All through this library, so there is one implementation of the format. Built as the shared library
//! `//graphstore:libgraphstore`.
//!
//! What crosses the boundary:
//! - Objects are named by handles (handles.zig), 64-bit numbers, never by pointers: a closed or wrong handle is `GS_E_INVALID_HANDLE`.
//! - Every function returns an `int32_t` code (`Code`, numbers fixed; `GS_OK` is 0). The name of the error behind the last failing call of
//!   the calling thread is `gs_last_error()`.
//! - Bytes the caller passes (a path, a key, a name) are `pointer, length` pairs, read during the call only: the library keeps a copy of what
//!   it needs later. A pointer may be NULL only with length 0.
//! - Bytes the library returns (a value, a key) are views into memory the handle owns, valid until the next call on that handle or its
//!   close (each function's rule is in docs/capi.md). No allocation is handed to the caller, and the caller frees nothing but handles.
//! - A builder's handle is closed by its last step: `gs_table_finish` and `gs_manifest_commit` close it when they return `GS_OK`. A builder
//!   closed before that step writes nothing; a refused call leaves the builder and the head as they were, and writes
//!   nothing but, for a commit that fails after writing its manifest, that manifest object.
//! - Both store opens first compare the caller's `GRAPHSTORE_ABI_VERSION` with the library's (`abi_version`): another is refused with
//!   `GS_E_ABI_VERSION` before anything else is read. Every other object is opened from a store.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const os = @import("object_store.zig");
const hs = @import("http_store.zig");
const mf = @import("manifest.zig");
const rd = @import("reader.zig");
const hn = @import("handles.zig");
const wr = @import("writer.zig");

/// The version of the ABI: of the signatures, the code numbers and the ownership rules. It changes only when one of those changes in a way
/// an existing caller would misread; adding a function or a code does not change it. graphstore.h's `GRAPHSTORE_ABI_VERSION` is the same.
pub const abi_version: u32 = 1;

/// What every function returns. 0..9 are answers, 10 and above failures. The numbers never change; a new code takes a new number.
pub const Code = enum(i32) {
    ok = 0,
    /// `gs_get`: no table of the manifest has the key, or the newest one that has it holds a tombstone.
    no_row = 1,
    /// `gs_scan_next`: the scan has no more rows.
    end = 2,

    /// A handle that is not open (never opened, closed) or is of another kind than the function takes.
    invalid_handle = 10,
    /// The caller was built against another ABI version.
    abi_version = 11,
    /// A NULL pointer with a length above 0, or a NULL out pointer.
    bad_argument = 12,
    /// A close of a store that has open readers, or of a reader that has open scans.
    in_use = 13,
    /// Every handle slot is taken.
    too_many_handles = 14,
    out_of_memory = 15,

    /// The store has no object under the key (`NotFound`): no head for the space, or no manifest of that digest.
    not_found = 20,
    /// A space name outside the key rules (`BadKey`).
    bad_key = 21,
    /// A range read past the end of an object (`ShortRead`).
    short_read = 22,
    /// An operation the store does not do (`Unsupported`): an HTTP store does not replace a head.
    unsupported = 23,

    /// A table name the manifest's schema does not list (`UnknownTable`).
    unknown_table = 30,
    /// A manifest whose bytes do not hash to its key (`ManifestDigest`).
    manifest_digest = 31,
    /// A manifest or head of another format version (`UnknownVersion`).
    unknown_version = 32,
    /// A manifest table of an unknown kind (`UnknownTableKind`).
    unknown_table_kind = 33,
    /// A manifest or head that breaks its rules (`BadManifest`).
    bad_manifest = 34,

    /// The table format's refusals (docs/table-format.md): `ShortFile`, `BadMagic`, `BlockCrc`, `UnknownCompression`, `BadHandle`,
    /// `BadBlock`.
    short_file = 40,
    bad_magic = 41,
    block_crc = 42,
    unknown_compression = 43,
    bad_block_handle = 44,
    bad_block = 45,

    /// The HTTP store's refusals (http_store.zig): `BadEndpoint`, `BadCredentials`, `RangeIgnored`, `UnexpectedStatus`, `TruncatedBody`.
    bad_endpoint = 50,
    bad_credentials = 51,
    range_ignored = 52,
    unexpected_status = 53,
    truncated_body = 54,

    /// The writer's refusals (writer.zig): a key below the one put before it (`KeyOrder`), the same key again (`DuplicateKey`), a table with
    /// no row (`EmptyTable`), a parent the head no longer names (`StaleParent`), a layer whose bytes do not hash to its digest (`LayerDigest`).
    key_order = 60,
    duplicate_key = 61,
    empty_table = 62,
    stale_parent = 63,
    layer_digest = 64,

    /// Any other error (a file system or network error): `gs_last_error()` names it.
    other = 99,
};

/// The code of a library error. An error with no code of its own is `other`.
pub fn codeOf(e: anyerror) Code {
    return switch (e) {
        error.InvalidHandle => .invalid_handle,
        error.AbiVersion => .abi_version,
        error.BadArgument => .bad_argument,
        error.InUse => .in_use,
        error.TooManyHandles => .too_many_handles,
        error.OutOfMemory => .out_of_memory,
        error.NotFound => .not_found,
        error.BadKey => .bad_key,
        error.ShortRead => .short_read,
        error.Unsupported => .unsupported,
        error.UnknownTable => .unknown_table,
        error.ManifestDigest => .manifest_digest,
        error.UnknownVersion => .unknown_version,
        error.UnknownTableKind => .unknown_table_kind,
        error.BadManifest => .bad_manifest,
        error.ShortFile => .short_file,
        error.BadMagic => .bad_magic,
        error.BlockCrc => .block_crc,
        error.UnknownCompression => .unknown_compression,
        error.BadHandle => .bad_block_handle,
        error.BadBlock => .bad_block,
        error.BadEndpoint => .bad_endpoint,
        error.BadCredentials => .bad_credentials,
        error.RangeIgnored => .range_ignored,
        error.UnexpectedStatus => .unexpected_status,
        error.TruncatedBody => .truncated_body,
        error.KeyOrder => .key_order,
        error.DuplicateKey => .duplicate_key,
        error.EmptyTable => .empty_table,
        error.StaleParent => .stale_parent,
        error.LayerDigest => .layer_digest,
        else => .other,
    };
}

/// The kinds of layer `gs_manifest_push_layer` takes (graphstore.h `GS_LAYER_BASE`, `GS_LAYER_DELTA`).
pub const layer_base: u32 = 1;
pub const layer_delta: u32 = 2;

/// The name of the error behind the last failing call of this thread ("" before any): a string of the library, valid while it is loaded.
threadlocal var last_error: [:0]const u8 = "";

/// The code a call returns: its answer, or the code of its error (whose name it keeps for `gs_last_error`).
pub fn status(r: anyerror!Code) i32 {
    const c = r catch |e| {
        last_error = @errorName(e);
        return @intFromEnum(codeOf(e));
    };
    return @intFromEnum(c);
}

pub fn lastError() [*:0]const u8 {
    return last_error.ptr;
}

/// The bytes `p[0..len]`; a NULL `p` is the empty string when `len` is 0 and refused otherwise.
fn bytes(p: ?[*]const u8, len: usize) error{BadArgument}![]const u8 {
    if (len == 0) return "";
    const q = p orelse return error.BadArgument;
    return q[0..len];
}

/// `bytes`, except that a NULL `p` (with `len` 0) is no bytes at all: null.
fn optionalBytes(p: ?[*]const u8, len: usize) error{BadArgument}!?[]const u8 {
    if (p == null and len == 0) return null;
    return try bytes(p, len);
}

fn out(comptime T: type, p: ?*T) error{BadArgument}!*T {
    return p orelse error.BadArgument;
}

fn checkAbi(caller: u32) error{AbiVersion}!void {
    if (caller != abi_version) return error.AbiVersion;
}

/// An open store: a directory store or an HTTP store, and the copies of the strings an HTTP store borrows.
const Store = struct {
    impl: union(enum) { dir: os.DirStore, http: hs.HttpStore },
    strings: []u8 = &.{},
    /// Open readers and builders over this store: while there is one, the store is not closed.
    children: usize = 0,

    fn objectStore(s: *Store) os.ObjectStore {
        return switch (s.impl) {
            .dir => |*d| d.store(),
            .http => |*h| h.store(),
        };
    }

    fn destroy(s: *Store, gpa: Allocator) void {
        switch (s.impl) {
            .dir => |*d| d.root.close(),
            .http => |*h| h.deinit(),
        }
        gpa.free(s.strings);
        gpa.destroy(s);
    }
};

const Reader = struct {
    graph: rd.GraphReader,
    store: *Store,
    /// Open scans of this reader: while there is one, the reader is not closed.
    scans: usize = 0,
};

const Scan = struct {
    rows: rd.Scan,
    reader: *Reader,
    /// The copy of the scan's end key (the table iterators compare against it until the scan is closed); null with no end.
    end: ?[]u8,
};

const TableBuilder = struct {
    rows: wr.TableBuilder,
    store: *Store,
};

const ManifestBuilder = struct {
    m: wr.ManifestBuilder,
    store: *Store,
};

/// The library's state: its allocator and its handles. The exported functions use one per process (`global`); a test makes its own.
pub const Api = struct {
    gpa: Allocator,
    handles: hn.Handles = .{},

    /// Frees the handle table. Objects whose handles are still open are leaked: close every handle first.
    pub fn deinit(a: *Api) void {
        a.handles.deinit(a.gpa);
    }

    fn handleOf(a: *Api, h: u64, comptime T: type, kind: hn.Kind) error{InvalidHandle}!*T {
        return @ptrCast(@alignCast(try a.handles.get(h, kind)));
    }

    pub fn storeOpenDir(a: *Api, abi: u32, path: ?[*]const u8, path_len: usize, store: ?*u64) i32 {
        return status(a.openDir(abi, path, path_len, store));
    }

    fn openDir(a: *Api, abi: u32, path: ?[*]const u8, path_len: usize, store: ?*u64) anyerror!Code {
        try checkAbi(abi);
        const o = try out(u64, store);
        var dir = try std.fs.cwd().openDir(try bytes(path, path_len), .{});
        errdefer dir.close();
        const s = try a.gpa.create(Store);
        errdefer a.gpa.destroy(s);
        s.* = .{ .impl = .{ .dir = os.DirStore.init(a.gpa, dir) } };
        o.* = try a.handles.add(a.gpa, .store, s);
        return .ok;
    }

    pub fn storeOpenHttp(a: *Api, abi: u32, args: [5]?[*]const u8, lens: [5]usize, store: ?*u64) i32 {
        return status(a.openHttp(abi, args, lens, store));
    }

    fn openHttp(a: *Api, abi: u32, args: [5]?[*]const u8, lens: [5]usize, store: ?*u64) anyerror!Code {
        try checkAbi(abi);
        const o = try out(u64, store);
        var parts: [5][]const u8 = undefined;
        var total: usize = 0;
        for (&parts, args, lens) |*p, ptr, len| {
            p.* = try bytes(ptr, len);
            total += len;
        }
        // Credentials are a key id and a secret, both or neither; a region without them would sign nothing.
        const signed = parts[2].len != 0;
        if (signed != (parts[3].len != 0) or (!signed and parts[4].len != 0)) return error.BadCredentials;
        const buf = try a.gpa.alloc(u8, total);
        errdefer a.gpa.free(buf);
        var at: usize = 0;
        for (&parts) |*p| {
            @memcpy(buf[at..][0..p.len], p.*);
            p.* = buf[at..][0..p.len];
            at += p.len;
        }
        var creds = hs.Credentials{ .access_key_id = parts[2], .secret_access_key = parts[3] };
        if (parts[4].len != 0) creds.region = parts[4];
        var http = try hs.HttpStore.init(a.gpa, .{ .endpoint = parts[0], .bucket = parts[1], .credentials = if (signed) creds else null });
        errdefer http.deinit();
        const s = try a.gpa.create(Store);
        errdefer a.gpa.destroy(s);
        s.* = .{ .impl = .{ .http = http }, .strings = buf };
        o.* = try a.handles.add(a.gpa, .store, s);
        return .ok;
    }

    pub fn openHead(a: *Api, store: u64, space: ?[*]const u8, space_len: usize, reader: ?*u64) i32 {
        return status(a.openReader(store, space, space_len, null, reader));
    }

    pub fn openAtDigest(a: *Api, store: u64, space: ?[*]const u8, space_len: usize, digest: ?*const [32]u8, reader: ?*u64) i32 {
        const d = digest orelse return status(error.BadArgument);
        return status(a.openReader(store, space, space_len, d, reader));
    }

    fn openReader(a: *Api, store: u64, space: ?[*]const u8, space_len: usize, digest: ?*const [32]u8, reader: ?*u64) anyerror!Code {
        const o = try out(u64, reader);
        const sp = try bytes(space, space_len);
        const s = try a.handleOf(store, Store, .store);
        const at: rd.At = if (digest) |d| .{ .manifest = d.* } else .head;
        var graph = try rd.GraphReader.open(a.gpa, s.objectStore(), sp, at);
        errdefer graph.deinit();
        const r = try a.gpa.create(Reader);
        errdefer a.gpa.destroy(r);
        r.* = .{ .graph = graph, .store = s };
        o.* = try a.handles.add(a.gpa, .reader, r);
        s.children += 1;
        return .ok;
    }

    pub fn readerDigest(a: *Api, reader: u64, digest: ?*[32]u8) i32 {
        return status(a.digestOf(reader, digest));
    }

    fn digestOf(a: *Api, reader: u64, digest: ?*[32]u8) anyerror!Code {
        const o = try out([32]u8, digest);
        o.* = (try a.handleOf(reader, Reader, .reader)).graph.digest;
        return .ok;
    }

    pub fn get(a: *Api, reader: u64, table: ?[*]const u8, table_len: usize, key: ?[*]const u8, key_len: usize, value: ?*?[*]const u8, value_len: ?*usize) i32 {
        return status(a.getRow(reader, table, table_len, key, key_len, value, value_len));
    }

    fn getRow(a: *Api, reader: u64, table: ?[*]const u8, table_len: usize, key: ?[*]const u8, key_len: usize, value: ?*?[*]const u8, value_len: ?*usize) anyerror!Code {
        const vp = try out(?[*]const u8, value);
        const lp = try out(usize, value_len);
        const name = try bytes(table, table_len);
        const k = try bytes(key, key_len);
        const r = try a.handleOf(reader, Reader, .reader);
        const v = (try r.graph.get(name, k)) orelse {
            vp.* = null;
            lp.* = 0;
            return .no_row;
        };
        vp.* = v.ptr;
        lp.* = v.len;
        return .ok;
    }

    pub fn scan(a: *Api, reader: u64, table: ?[*]const u8, table_len: usize, start: ?[*]const u8, start_len: usize, end: ?[*]const u8, end_len: usize, rows: ?*u64) i32 {
        return status(a.openScan(reader, table, table_len, start, start_len, end, end_len, rows));
    }

    fn openScan(a: *Api, reader: u64, table: ?[*]const u8, table_len: usize, start: ?[*]const u8, start_len: usize, end: ?[*]const u8, end_len: usize, rows: ?*u64) anyerror!Code {
        const o = try out(u64, rows);
        const name = try bytes(table, table_len);
        const from = try bytes(start, start_len);
        const to = try optionalBytes(end, end_len);
        const r = try a.handleOf(reader, Reader, .reader);
        const s = try a.gpa.create(Scan);
        errdefer a.gpa.destroy(s);
        const end_copy: ?[]u8 = if (to) |e| try a.gpa.dupe(u8, e) else null;
        errdefer if (end_copy) |e| a.gpa.free(e);
        s.* = .{ .rows = try r.graph.scan(name, from, end_copy), .reader = r, .end = end_copy };
        errdefer s.rows.deinit();
        o.* = try a.handles.add(a.gpa, .scan, s);
        r.scans += 1;
        return .ok;
    }

    pub fn scanNext(a: *Api, rows: u64, key: ?*?[*]const u8, key_len: ?*usize, value: ?*?[*]const u8, value_len: ?*usize) i32 {
        return status(a.nextRow(rows, key, key_len, value, value_len));
    }

    fn nextRow(a: *Api, rows: u64, key: ?*?[*]const u8, key_len: ?*usize, value: ?*?[*]const u8, value_len: ?*usize) anyerror!Code {
        const kp = try out(?[*]const u8, key);
        const klp = try out(usize, key_len);
        const vp = try out(?[*]const u8, value);
        const vlp = try out(usize, value_len);
        const s = try a.handleOf(rows, Scan, .scan);
        const e = (try s.rows.next()) orelse {
            kp.* = null;
            klp.* = 0;
            vp.* = null;
            vlp.* = 0;
            return .end;
        };
        kp.* = e.key.ptr;
        klp.* = e.key.len;
        vp.* = e.value.ptr;
        vlp.* = e.value.len;
        return .ok;
    }

    pub fn close(a: *Api, handle: u64) i32 {
        return status(a.closeHandle(handle));
    }

    fn closeHandle(a: *Api, handle: u64) anyerror!Code {
        const e = try a.handles.lookup(handle);
        switch (e.kind) {
            .store => {
                const s: *Store = @ptrCast(@alignCast(e.ptr));
                if (s.children != 0) return error.InUse;
                a.handles.remove(handle);
                s.destroy(a.gpa);
            },
            .reader => {
                const r: *Reader = @ptrCast(@alignCast(e.ptr));
                if (r.scans != 0) return error.InUse;
                a.handles.remove(handle);
                r.store.children -= 1;
                r.graph.deinit();
                a.gpa.destroy(r);
            },
            .scan => {
                const s: *Scan = @ptrCast(@alignCast(e.ptr));
                a.handles.remove(handle);
                s.reader.scans -= 1;
                s.rows.deinit();
                if (s.end) |x| a.gpa.free(x);
                a.gpa.destroy(s);
            },
            .table_builder => a.dropTable(handle, @ptrCast(@alignCast(e.ptr))),
            .manifest_builder => a.dropManifest(handle, @ptrCast(@alignCast(e.ptr))),
        }
        return .ok;
    }

    // Writing (writer.zig). A builder is a child of its store, as a reader is.

    pub fn tableBegin(a: *Api, store: u64, builder: ?*u64) i32 {
        return status(a.beginTable(store, builder));
    }

    fn beginTable(a: *Api, store: u64, builder: ?*u64) anyerror!Code {
        const o = try out(u64, builder);
        const s = try a.handleOf(store, Store, .store);
        const b = try a.gpa.create(TableBuilder);
        errdefer a.gpa.destroy(b);
        b.* = .{ .rows = wr.TableBuilder.init(a.gpa), .store = s };
        o.* = try a.handles.add(a.gpa, .table_builder, b);
        s.children += 1;
        return .ok;
    }

    pub fn tablePut(a: *Api, builder: u64, key: ?[*]const u8, key_len: usize, value: ?[*]const u8, value_len: usize) i32 {
        return status(a.putRow(builder, key, key_len, value, value_len));
    }

    fn putRow(a: *Api, builder: u64, key: ?[*]const u8, key_len: usize, value: ?[*]const u8, value_len: usize) anyerror!Code {
        const k = try bytes(key, key_len);
        const v = try bytes(value, value_len);
        const b = try a.handleOf(builder, TableBuilder, .table_builder);
        try b.rows.put(k, v);
        return .ok;
    }

    pub fn tableFinish(a: *Api, builder: u64, digest: ?*[32]u8) i32 {
        return status(a.finishTable(builder, digest));
    }

    fn finishTable(a: *Api, builder: u64, digest: ?*[32]u8) anyerror!Code {
        const o = try out([32]u8, digest);
        const b = try a.handleOf(builder, TableBuilder, .table_builder);
        o.* = try b.rows.finish(b.store.objectStore());
        a.dropTable(builder, b);
        return .ok;
    }

    /// Closes a table builder whose handle `lookup` has just found open.
    fn dropTable(a: *Api, handle: u64, b: *TableBuilder) void {
        a.handles.remove(handle);
        b.store.children -= 1;
        b.rows.deinit();
        a.gpa.destroy(b);
    }

    pub fn manifestBegin(a: *Api, store: u64, space: ?[*]const u8, space_len: usize, trunk: u64, builder: ?*u64) i32 {
        return status(a.beginManifest(store, space, space_len, .{ .trunk = trunk }, builder));
    }

    pub fn manifestBeginFrom(a: *Api, store: u64, space: ?[*]const u8, space_len: usize, parent: ?*const [32]u8, builder: ?*u64) i32 {
        const p = parent orelse return status(error.BadArgument);
        return status(a.beginManifest(store, space, space_len, .{ .parent = p.* }, builder));
    }

    const Start = union(enum) { trunk: u64, parent: mf.Digest };

    fn beginManifest(a: *Api, store: u64, space: ?[*]const u8, space_len: usize, start: Start, builder: ?*u64) anyerror!Code {
        const o = try out(u64, builder);
        const sp = try bytes(space, space_len);
        const s = try a.handleOf(store, Store, .store);
        var m = switch (start) {
            .trunk => |n| try wr.ManifestBuilder.first(a.gpa, sp, n),
            .parent => |d| try wr.ManifestBuilder.from(a.gpa, s.objectStore(), sp, d),
        };
        errdefer m.deinit();
        const b = try a.gpa.create(ManifestBuilder);
        errdefer a.gpa.destroy(b);
        b.* = .{ .m = m, .store = s };
        o.* = try a.handles.add(a.gpa, .manifest_builder, b);
        s.children += 1;
        return .ok;
    }

    pub fn manifestSetTable(a: *Api, builder: u64, name: ?[*]const u8, name_len: usize, version: u32) i32 {
        return status(a.setTable(builder, name, name_len, version));
    }

    fn setTable(a: *Api, builder: u64, name: ?[*]const u8, name_len: usize, version: u32) anyerror!Code {
        const n = try bytes(name, name_len);
        const b = try a.handleOf(builder, ManifestBuilder, .manifest_builder);
        try b.m.setTable(n, version);
        return .ok;
    }

    pub fn manifestPushLayer(a: *Api, builder: u64, name: ?[*]const u8, name_len: usize, digest: ?*const [32]u8, level: u32, kind: u32) i32 {
        return status(a.pushLayer(builder, name, name_len, digest, level, kind));
    }

    fn pushLayer(a: *Api, builder: u64, name: ?[*]const u8, name_len: usize, digest: ?*const [32]u8, level: u32, kind: u32) anyerror!Code {
        const n = try bytes(name, name_len);
        const d = digest orelse return error.BadArgument;
        const k: mf.TableKind = switch (kind) {
            layer_base => .base,
            layer_delta => .delta,
            else => return error.BadArgument,
        };
        const b = try a.handleOf(builder, ManifestBuilder, .manifest_builder);
        try b.m.pushLayer(b.store.objectStore(), n, d.*, level, k);
        return .ok;
    }

    pub fn manifestCommit(a: *Api, builder: u64, digest: ?*[32]u8) i32 {
        return status(a.commit(builder, digest));
    }

    fn commit(a: *Api, builder: u64, digest: ?*[32]u8) anyerror!Code {
        const o = try out([32]u8, digest);
        const b = try a.handleOf(builder, ManifestBuilder, .manifest_builder);
        o.* = try b.m.commit(b.store.objectStore());
        a.dropManifest(builder, b);
        return .ok;
    }

    /// Closes a manifest builder whose handle `lookup` has just found open.
    fn dropManifest(a: *Api, handle: u64, b: *ManifestBuilder) void {
        a.handles.remove(handle);
        b.store.children -= 1;
        b.m.deinit();
        a.gpa.destroy(b);
    }
};

/// The allocator of the shared library: libc's (the library links it). A test program has no libc.
const process_gpa = if (builtin.link_libc) std.heap.c_allocator else std.heap.page_allocator;

/// The state behind the exported functions: one per process.
var global: Api = .{ .gpa = process_gpa };

// The exported functions: graphstore.h declares each, and docs/capi.md gives each its ownership rule.

pub export fn gs_abi_version() u32 {
    return abi_version;
}

pub export fn gs_last_error() [*:0]const u8 {
    return lastError();
}

pub export fn gs_store_open_dir(abi: u32, path: ?[*]const u8, path_len: usize, store: ?*u64) i32 {
    return global.storeOpenDir(abi, path, path_len, store);
}

pub export fn gs_store_open_http(
    abi: u32,
    endpoint: ?[*]const u8,
    endpoint_len: usize,
    bucket: ?[*]const u8,
    bucket_len: usize,
    access_key_id: ?[*]const u8,
    access_key_id_len: usize,
    secret_access_key: ?[*]const u8,
    secret_access_key_len: usize,
    region: ?[*]const u8,
    region_len: usize,
    store: ?*u64,
) i32 {
    return global.storeOpenHttp(
        abi,
        .{ endpoint, bucket, access_key_id, secret_access_key, region },
        .{ endpoint_len, bucket_len, access_key_id_len, secret_access_key_len, region_len },
        store,
    );
}

pub export fn gs_open_head(store: u64, space: ?[*]const u8, space_len: usize, reader: ?*u64) i32 {
    return global.openHead(store, space, space_len, reader);
}

pub export fn gs_open_at_digest(store: u64, space: ?[*]const u8, space_len: usize, digest: ?*const [32]u8, reader: ?*u64) i32 {
    return global.openAtDigest(store, space, space_len, digest, reader);
}

pub export fn gs_reader_digest(reader: u64, digest: ?*[32]u8) i32 {
    return global.readerDigest(reader, digest);
}

pub export fn gs_get(reader: u64, table: ?[*]const u8, table_len: usize, key: ?[*]const u8, key_len: usize, value: ?*?[*]const u8, value_len: ?*usize) i32 {
    return global.get(reader, table, table_len, key, key_len, value, value_len);
}

pub export fn gs_scan(reader: u64, table: ?[*]const u8, table_len: usize, start: ?[*]const u8, start_len: usize, end: ?[*]const u8, end_len: usize, rows: ?*u64) i32 {
    return global.scan(reader, table, table_len, start, start_len, end, end_len, rows);
}

pub export fn gs_scan_next(rows: u64, key: ?*?[*]const u8, key_len: ?*usize, value: ?*?[*]const u8, value_len: ?*usize) i32 {
    return global.scanNext(rows, key, key_len, value, value_len);
}

pub export fn gs_table_begin(store: u64, builder: ?*u64) i32 {
    return global.tableBegin(store, builder);
}

pub export fn gs_table_put(builder: u64, key: ?[*]const u8, key_len: usize, value: ?[*]const u8, value_len: usize) i32 {
    return global.tablePut(builder, key, key_len, value, value_len);
}

pub export fn gs_table_finish(builder: u64, digest: ?*[32]u8) i32 {
    return global.tableFinish(builder, digest);
}

pub export fn gs_manifest_begin(store: u64, space: ?[*]const u8, space_len: usize, trunk: u64, builder: ?*u64) i32 {
    return global.manifestBegin(store, space, space_len, trunk, builder);
}

pub export fn gs_manifest_begin_from(store: u64, space: ?[*]const u8, space_len: usize, parent: ?*const [32]u8, builder: ?*u64) i32 {
    return global.manifestBeginFrom(store, space, space_len, parent, builder);
}

pub export fn gs_manifest_set_table(builder: u64, name: ?[*]const u8, name_len: usize, version: u32) i32 {
    return global.manifestSetTable(builder, name, name_len, version);
}

pub export fn gs_manifest_push_layer(builder: u64, name: ?[*]const u8, name_len: usize, digest: ?*const [32]u8, level: u32, kind: u32) i32 {
    return global.manifestPushLayer(builder, name, name_len, digest, level, kind);
}

pub export fn gs_manifest_commit(builder: u64, digest: ?*[32]u8) i32 {
    return global.manifestCommit(builder, digest);
}

pub export fn gs_close(handle: u64) i32 {
    return global.close(handle);
}
