# highlight/testdata

The hand-written sample of sh for `hl_sh_sample` and the spans expected in it:

| file | what |
|---|---|
| `shell_sample.txt` | the block, as `samples_test.zig` holds the other languages' |
| `shell_sample_marked.txt` | the same block with each span marked `«kind:text»` (marks_test.zig), written by hand |

They are data files, not a string in `samples_test.zig` like the other samples, because the repository's no-shell lint
(`//ci:no_shell`, `ci/no_shell_check.zig`) refuses a shell script held as a string in a Zig file, and a sample of sh is one. The lint
reads the first line of every file for a shebang, so neither file starts with one. No tool writes or updates either file.
