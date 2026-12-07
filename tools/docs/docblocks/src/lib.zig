// SPDX-License-Identifier: Apache-2.0
//! The parts of docblocks another docs tool reads a repository's documents with, as one module (`:docblocks_lib` in the BUCK file): the
//! reader of docs.toml (toml.zig) and its schema (schema.zig), the headings and links of a page (scan.zig), the inline Markdown of a
//! destination (inline.zig), how a relative link resolves (linkcheck.zig) and the refusal report (report.zig). It holds no code of its own.

pub const toml = @import("toml.zig");
pub const schema = @import("schema.zig");
pub const scan = @import("scan.zig");
pub const markdown = @import("inline.zig");
pub const linkcheck = @import("linkcheck.zig");
pub const report = @import("report.zig");
