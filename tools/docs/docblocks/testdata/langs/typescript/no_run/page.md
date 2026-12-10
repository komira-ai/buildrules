# typescript: no_run type-checks a block and runs none of it

A block that would fail if it ran passes when it is only checked.

```typescript no_run
throw new Error("never run");
```

A block whose types do not hold fails when it is only checked.

```typescript no_run
const count: number = "three";
```

A block written to a file is checked too, and not run.

```typescript file=helper.ts
export function twice(x: number): number {
    return x * 2;
}
```
