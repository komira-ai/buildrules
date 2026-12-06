// SPDX-License-Identifier: Apache-2.0
//! Protocol Buffers (a `.proto` file): `//` and `/* */` comments; strings in either quote on one line, a backslash escaping; numbers;
//! the keywords of proto2, proto3 and editions, `true` and `false`, the scalar types and capitalised names (messages and enums).

const std = @import("std");
const scan = @import("scan.zig");

const words = scan.Words{
    .keywords = &.{
        "edition",  "enum",     "extend",  "extensions", "group",   "import",  "map",      "max",
        "message",  "oneof",    "option",  "optional",   "package", "public",  "repeated", "required",
        "reserved", "returns",  "rpc",     "service",    "stream",  "syntax",  "to",       "weak",
    },
    .literals = &.{ "false", "true" },
    .types = &.{
        "bool",     "bytes",    "double", "fixed32", "fixed64", "float",  "int32", "int64",
        "sfixed32", "sfixed64", "sint32", "sint64",  "string",  "uint32", "uint64",
    },
    .camel_types = true,
};

pub fn tokenize(s: *scan.Scanner) void {
    while (!s.done()) {
        const start = s.pos;
        const c = s.src[s.pos];
        if (s.startsWith("//")) {
            s.lineEnd();
            s.emit(start, .comment);
        } else if (s.startsWith("/*")) {
            s.pos += 2;
            s.through("*/", .{ .escapes = false, .multiline = true });
            s.emit(start, .comment);
        } else if (c == '"' or c == '\'') {
            s.string(c, false, true);
            s.emit(start, .string);
        } else if (std.ascii.isDigit(c)) {
            s.number();
            s.emit(start, .number);
        } else if (scan.isWordStart(c)) {
            s.known(words);
        } else {
            s.pos += 1;
        }
    }
}
