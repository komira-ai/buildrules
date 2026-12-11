# rust: a syntax error

rustc reads the whole file before it builds it, so the print before the error never runs. The file is
written so that line n of it is line n of the page: the error names line 8, column 9.

```rust
println!("never printed");
let x = ;
```

```output
```
