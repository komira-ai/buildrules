# typescript: a type error

The block would run, but its types do not hold, so tsc refuses it and node never runs it.

```typescript
const count: number = "three";
console.log(count);
```

```output
```

TypeScript that node cannot strip, such as an `enum`, is refused as well (`--erasableSyntaxOnly`).

```typescript
enum Color { Red }
console.log(Color.Red);
```
