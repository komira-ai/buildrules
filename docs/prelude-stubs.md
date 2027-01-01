# The natives of Buck2's prelude the engine does not implement yet

The build engine loads every `.bzl` file of Buck2's prelude (`buildrules check-load --cell prelude`, engine/check_load). A file can name a
native of Buck2 the engine does not implement yet. The engine gives each such native to every file as a stub, so the file loads. A call of
the stub fails with this error:

```text
`<name>()` is not implemented by the build engine yet (docs/prelude-stubs.md)
```

The table lists each stub with the work that implements it. When that work replaces a stub, it removes the stub's row from this table and
the stub's name from `engine/rule/stubs.zig` in the same change. The test `check_load: the table of docs/prelude-stubs.md lists each stub
of the code, and no other` (engine/check_load/stubs_test.zig) fails when the two lists differ.

| stub | what Buck2 does | the work that implements it |
|---|---|---|

The engine has no stub now: it implements every native of Buck2 that the prelude names. The table stays, empty, for the next one.

The prelude reads each of these only in a function that a rule or a macro calls, never when a file loads.
