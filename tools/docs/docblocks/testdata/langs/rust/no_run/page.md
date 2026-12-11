# rust: no_run compiles a block and runs none of it

A block that would fail if it ran passes when it is only compiled.

```rust no_run
std::process::exit(9);
```

A block whose types do not hold fails when it is only compiled.

```rust no_run
let n: i32 = "text";
```

A block written to a file is compiled too, as a module with no main, and not run.

```rust file=my-helper.rs
pub fn twice(x: i32) -> i32 {
    x * 2
}
```
