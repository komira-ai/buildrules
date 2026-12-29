# tools/testkit

What the tests of several packages share.

- `outside_scratch` (`outside_scratch.zig`): the scratch directory of a test that makes a file name that is not UTF-8, a symbolic link
  loop, or a path its owner may not read or search. `tmpDir()` gives a directory with a random name in the system's directory for
  temporary files, as `std.testing.tmpDir` gives one.
  A local buck2 build runs a zig test in the project root, where `std.testing.tmpDir`, the launcher's TMPDIR and BUILDRULES_TEST_WORK all
  land, and buck2's file watcher fails the next command once a name below the root is not UTF-8 or a link below it loops. The name or link
  is still made and read on a real file system, only not where buck2 watches.

  `lock(dir, sub_path, mode)` gives a path a mode, and refuses with `error.InsideWorkingDirectory`, changing nothing, a path whose real
  path is the working directory's or below it. A test that takes the owner's read or search away (`locked`, mode `0o000`; read alone,
  `0o400`) gives the mode with `lock`, to a path in `tmpDir()`: buck2's file watcher fails the next command when, while it adds its
  watches, it meets a directory below the root that it may not list, or whose entries it may not stat. The test gives the mode back
  before its `cleanup`, as with `std.testing.tmpDir`.

  A test imports it by adding `//tools/testkit:outside_scratch` to its `deps` and `@import("outside_scratch")`.

- `locks` (`locks_check.zig`): the check that no test gives such a mode itself, `//ci:tests_lock_outside_checkout`. It reads every
  test source of the tree (a `.zig` file whose name ends in `_test.zig` or holds `kit`) as Zig tokens, and is red for a call that gives
  a mode, written as a number, whose owner bits give no read or read alone: `chmod`, `fchmod`, `fchmodat`, `mkdir`, `mkdirat`, or a
  function of a test source whose parameter is the mode of such a call, followed into the tests that call it. A directory is gone by the
  end of its test, so nothing left after a run would show it. Not read: a mode that is not a number at the call, the mode a file is
  made with, and read and write with no search (`0o6xx`), which is what a file is given. A file given read alone (`0o4xx`) is red as a
  directory is: the check cannot tell them apart.
