# zig: run errors

A main that returns an error exits 1, and Zig names the error.

```zig
const std = @import("std");

pub fn main() !void {
    try std.fs.File.stdout().writeAll("before\n");
    return error.NoItems;
}
```

```output
before
```

A test that fails is a run error of a block with no main.

```zig
const std = @import("std");

test "two and two" {
    try std.testing.expectEqual(5, 2 + 2);
}
```
