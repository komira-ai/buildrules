# rust: a run error

The block builds, and its program panics: a panic exits 101.

```rust
let items: Vec<i32> = Vec::new();
println!("before");
let first = items[3];
println!("{}", first);
```

```output
before
```
