//! The C ABI of the graph reader (docs/capi.md; the declarations are graphstore.h): a program in another language, such as Mojo, opens a
//! store, opens a reader at the head or at a manifest digest, and makes point reads and range scans over the layered tables through this
//! library, so there is one implementation of the format. Built as the shared library `//graphstore:libgraphstore`.
//!
//! What crosses the boundary:
//! - Objects are named by handles (handles.zig), 64-bit numbers, never by pointers: a closed or wrong handle is `GS_E_INVALID_HANDLE`.
//! - Every function returns an `int32_t` code (`Code`, numbers fixed; `GS_OK` is 0). The name of the error behind the last failing call of
//!   the calling thread is `gs_last_error()`.
//! - Bytes the caller passes (a path, a key, a name) are `pointer, length` pairs, read during the call only: the library keeps a copy of what
//!   it needs later. A pointer may be NULL only with length 0.
//! - Bytes the library returns (a value, a key) are views into memory the handle owns, valid until the next call on that handle or its
//!   close (each function's rule is in docs/capi.md). No allocation is handed to the caller, and the caller frees nothing but handles.
//! - Both store opens first compare the caller's `GRAPHSTORE_ABI_VERSION` with the library's (`abi_version`): another is refused with
//!   `GS_E_ABI_VERSION` before anything else is read. Every other object is opened from a store.
const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const hn = @import("handles.zig");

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
        else => .other,
    };
}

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





/// The library's state: its allocator and its handles. The exported functions use one per process (`global`); a test makes its own.
/// Not implemented yet: every call answers `GS_E_OTHER` (`Unimplemented`).
pub const Api = struct {
    gpa: Allocator,
    handles: hn.Handles = .{},

    pub fn deinit(a: *Api) void {
        a.handles.deinit(a.gpa);
    }

    pub fn storeOpenDir(a: *Api, abi: u32, path: ?[*]const u8, path_len: usize, store: ?*u64) i32 {
        _ = .{ a, abi, path, path_len, store };
        return status(error.Unimplemented);
    }

    pub fn storeOpenHttp(a: *Api, abi: u32, args: [5]?[*]const u8, lens: [5]usize, store: ?*u64) i32 {
        _ = .{ a, abi, args, lens, store };
        return status(error.Unimplemented);
    }

    pub fn openHead(a: *Api, store: u64, space: ?[*]const u8, space_len: usize, reader: ?*u64) i32 {
        _ = .{ a, store, space, space_len, reader };
        return status(error.Unimplemented);
    }

    pub fn openAtDigest(a: *Api, store: u64, space: ?[*]const u8, space_len: usize, digest: ?*const [32]u8, reader: ?*u64) i32 {
        _ = .{ a, store, space, space_len, digest, reader };
        return status(error.Unimplemented);
    }

    pub fn readerDigest(a: *Api, reader: u64, digest: ?*[32]u8) i32 {
        _ = .{ a, reader, digest };
        return status(error.Unimplemented);
    }

    pub fn get(a: *Api, reader: u64, table: ?[*]const u8, table_len: usize, key: ?[*]const u8, key_len: usize, value: ?*?[*]const u8, value_len: ?*usize) i32 {
        _ = .{ a, reader, table, table_len, key, key_len, value, value_len };
        return status(error.Unimplemented);
    }

    pub fn scan(a: *Api, reader: u64, table: ?[*]const u8, table_len: usize, start: ?[*]const u8, start_len: usize, end: ?[*]const u8, end_len: usize, rows: ?*u64) i32 {
        _ = .{ a, reader, table, table_len, start, start_len, end, end_len, rows };
        return status(error.Unimplemented);
    }

    pub fn scanNext(a: *Api, rows: u64, key: ?*?[*]const u8, key_len: ?*usize, value: ?*?[*]const u8, value_len: ?*usize) i32 {
        _ = .{ a, rows, key, key_len, value, value_len };
        return status(error.Unimplemented);
    }

    pub fn close(a: *Api, handle: u64) i32 {
        _ = .{ a, handle };
        return status(error.Unimplemented);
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

pub export fn gs_close(handle: u64) i32 {
    return global.close(handle);
}
