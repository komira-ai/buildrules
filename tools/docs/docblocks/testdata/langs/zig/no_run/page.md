# zig: no_run parses a block and compiles none of it

`zig ast-check` parses a block and lowers it; what only the compiler finds, such as this `@compileError`, passes.

```zig no_run
pub fn main() void {
    @compileError("not compiled");
}
```

A block Zig cannot parse fails when it is only checked.

```zig no_run
const x = ;
```

A block written to a file is checked too, and not run.

```zig file=helper.zig
pub fn twice(x: i32) i32 {
    return x * 2;
}
```
