// SPDX-License-Identifier: Apache-2.0
//! keycheck with a defect: it accepts every key, `bad` too (testdata/keycheck.zig). block_goes_red_when_tool_refuses binds it in place
//! of keycheck to show that a page which says the refusal goes red when the tool stops refusing.

const keycheck = @import("keycheck.zig");

pub fn main() u8 {
    return keycheck.check(false);
}
