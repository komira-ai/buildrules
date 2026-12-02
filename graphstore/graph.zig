//! The graph of a space in an object store (docs/manifest-and-head.md): the store interface and its directory and HTTP stores, the immutable
//! manifest of each trunk, the head pointer, and the reader that answers point reads and scans from the tables a manifest names. The table
//! format itself is `table` (docs/table-format.md), re-exported here so a user of this module has one copy of it.
pub const table = @import("table.zig");
pub const compact = @import("compact.zig");
pub const object_store = @import("object_store.zig");
pub const http_store = @import("http_store.zig");
pub const manifest = @import("manifest.zig");
pub const head = @import("head.zig");
pub const reader = @import("reader.zig");

pub const ObjectStore = object_store.ObjectStore;
pub const DirStore = object_store.DirStore;
pub const HttpStore = http_store.HttpStore;
pub const Manifest = manifest.Manifest;
pub const Digest = manifest.Digest;
pub const Head = head.Head;
pub const HeadCache = head.HeadCache;
pub const GraphReader = reader.GraphReader;
pub const At = reader.At;
