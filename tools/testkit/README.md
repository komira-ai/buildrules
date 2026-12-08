# tools/testkit

What the tests of several packages share.

- `outside_scratch` (`outside_scratch.zig`): the scratch directory of a test that makes a file name that is not UTF-8. `tmpDir()` gives a
  directory with a random name in the system's directory for temporary files, as `std.testing.tmpDir` gives one. A local buck2 build runs
  a zig test in the project root, where `std.testing.tmpDir` and the launcher's TMPDIR both land, and buck2's file watcher fails the next
  command once a name below the root is not UTF-8. The name is still made and read on a real file system, only not where buck2 watches.

  A test imports it by adding `//tools/testkit:outside_scratch` to its `deps` and `@import("outside_scratch")`.
