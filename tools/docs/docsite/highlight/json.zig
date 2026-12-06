// SPDX-License-Identifier: Apache-2.0
//! JSON: a string is a `key` when a `:` follows it, else a `string`; numbers (a `-` before the digits is part of one); `true`, `false`
//! and `null`. A string stops at the end of its line when it is not closed, as a JSON string holds no line ending.

const std = @import("std");
const scan = @import("scan.zig");

const words = scan.Words{ .literals = &.{ "false", "null", "true" } };

pub fn tokenize(s: *scan.Scanner) void {
    while (!s.done()) {
        const start = s.pos;
        const c = s.src[s.pos];
        if (c == '"') {
            s.string('"', false, true);
            s.emit(start, if (s.nextSolid() == ':') .key else .string);
        } else if (std.ascii.isDigit(c) or (c == '-' and std.ascii.isDigit(s.at(1)))) {
            if (c == '-') s.pos += 1;
            s.number();
            s.emit(start, .number);
        } else if (scan.isWordStart(c)) {
            s.known(words);
        } else {
            s.pos += 1;
        }
    }
}
