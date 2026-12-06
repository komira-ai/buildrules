// SPDX-License-Identifier: Apache-2.0
//! code.zig: every code is lower-case words joined by `-`, and the codes are in byte order with none twice.

const std = @import("std");
const Code = @import("code.zig").Code;
const t = std.testing;

test "codes_are_kebab_case_and_in_byte_order" {
    const names = comptime std.meta.fieldNames(Code);
    for (names, 0..) |name, i| {
        try t.expect(name.len > 0);
        try t.expect(name[0] != '-' and name[name.len - 1] != '-');
        try t.expect(std.mem.indexOf(u8, name, "--") == null);
        for (name) |c| try t.expect((c >= 'a' and c <= 'z') or c == '-');
        if (i > 0) try t.expect(std.mem.lessThan(u8, names[i - 1], name));
    }
}
