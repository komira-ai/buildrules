# rust: blocks that pass

A block of statements runs in `fn main()`, which docblocks writes around it.

```rust
let words = vec!["a", "b"];
println!("{}", words.join(","));
```

```output
a,b
```

A block that declares its main is the whole program; std is all it uses.

```rust
use std::collections::BTreeMap;

fn main() {
    let mut counts = BTreeMap::new();
    *counts.entry("k").or_insert(0) += 2;
    println!("{:?}", counts);
}
```

```output
{"k": 2}
```

A block that says `module` is the whole program too.

```rust module
fn twice(x: i32) -> i32 {
    x * 2
}

fn main() {
    println!("{}", twice(21));
}
```

```output
42
```
