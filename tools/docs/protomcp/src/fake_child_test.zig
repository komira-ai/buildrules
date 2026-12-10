// SPDX-License-Identifier: Apache-2.0
//! fake_child.zig: what `echo` prints (its words, its stdin and its environment sorted, as one JSON object on one line) and the file
//! descriptor a word names, so the tests that run it stand on a fake whose answers are themselves held.

const std = @import("std");
const fake = @import("fake_child.zig");
const t = std.testing;

test "fake_child: echo prints its words, its stdin and its environment sorted, as one JSON object on one line" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var env = std.process.EnvMap.init(a);
    try env.put("TOKEN", "t");
    try env.put("HOME", "h");
    try t.expectEqualStrings(
        "{\"argv\":[\"releases\",\"--request\",\"-\"],\"stdin\":\"{\\\"a\\\":1}\\n\",\"env\":[\"HOME=h\",\"TOKEN=t\"]}\n",
        try fake.said(a, &.{ "releases", "--request", "-" }, "{\"a\":1}\n", &env),
    );
    const empty = std.process.EnvMap.init(a);
    try t.expectEqualStrings("{\"argv\":[],\"stdin\":\"\",\"env\":[]}\n", try fake.said(a, &.{}, "", &empty));
}

test "fake_child: a word names a file descriptor only when it is a whole number" {
    try t.expectEqual(@as(?std.posix.fd_t, 7), fake.fd("7"));
    try t.expectEqual(@as(?std.posix.fd_t, null), fake.fd("seven"));
    try t.expectEqual(@as(?std.posix.fd_t, null), fake.fd(""));
}
