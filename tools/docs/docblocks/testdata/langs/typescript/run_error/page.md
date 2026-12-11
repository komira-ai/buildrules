# typescript: a run error

The types hold, and the block throws when node runs it: an uncaught error exits 1.

```typescript
const items: number[] = [];
console.log("before");
if (items.length === 0) {
    throw new Error("no items");
}
```

```output
before
```
