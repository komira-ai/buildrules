# zig: a syntax error

Zig parses the whole file before it compiles it, so the print before the error never runs. The file is
written so that line n of it is line n of the page: the error names line 11, column 15.

```zig
const std = @import("std");

pub fn main() void {
    std.fs.File.stdout().writeAll("never printed\n") catch {};
    const x = ;
}
```

```output
```
