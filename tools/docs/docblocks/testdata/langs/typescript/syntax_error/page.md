# typescript: a syntax error

tsc reads the whole file before node runs it, so the print before the error never runs. The file is
written so that line n of it is line n of the page: tsc names line 8, column 11.

```typescript
console.log("never printed");
const x = ;
```

```output
```
