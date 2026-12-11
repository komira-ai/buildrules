// SPDX-License-Identifier: Apache-2.0
//! What docblocks writes in its reports and runs, as one module (`:docblocks_codes` in the BUCK file): the code of each refusal of
//! `manifest` (schema.zig), of a docs.toml that does not read (toml.zig), of `links` (linkcheck.zig, and the code of its listed rows)
//! and of the fence reader (info.zig), the class of each row of `run` (results.zig), and the language runners (langs.zig).
//! tools/docs/fixture_gate holds the fixtures of docblocks to these lists. It holds no code of its own: each name is the enum or table
//! of the file it says, so a code added there is in the list with nothing else to change.

const linkcheck = @import("linkcheck.zig");

pub const manifest = @import("schema.zig").Code;
pub const toml = @import("toml.zig").Code;
pub const links = linkcheck.Code;
pub const listed = linkcheck.listed_code;
pub const fence = @import("info.zig").Code;
pub const class = @import("results.zig").Class;
pub const languages = &@import("langs.zig").table;
