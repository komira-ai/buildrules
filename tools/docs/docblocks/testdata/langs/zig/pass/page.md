# zig: blocks that pass

A block that declares `pub fn main` runs with `zig run`; std is all it uses.

```zig
const std = @import("std");

pub fn main() !void {
    const words = [_][]const u8{ "a", "b" };
    const line = try std.mem.join(std.heap.page_allocator, ",", &words);
    try std.fs.File.stdout().writeAll(line);
    try std.fs.File.stdout().writeAll("\n");
}
```

```output
a,b
```

A block with no main is a file of tests, and runs with `zig test`.

```zig
const std = @import("std");

test "two and two" {
    try std.testing.expectEqual(4, 2 + 2);
}
```
