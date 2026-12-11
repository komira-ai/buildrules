# typescript: a block that passes

tsc checks the block's types, and node runs it with its types stripped.

```typescript
const words: string[] = ["a", "b"];
function joined(parts: readonly string[]): string {
    return parts.join(",");
}
console.log(joined(words));
```

```output
a,b
```
