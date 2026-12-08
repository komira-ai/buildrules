// SPDX-License-Identifier: Apache-2.0
//! The codes `skillbundle validate` refuses a bundle with: one for each rule of the Agent Skills specification and of the design that the
//! validator holds a bundle to (tools/docs/README.md, "skillbundle validate", says what each refuses). Each code has a fixture directory in
//! testdata/validate/refused/<code>/ and validate_test.zig fails when a code has none or a directory is no code.

/// A code, spelled as the report spells it (`@tagName`). Kept in byte order; code_test.zig holds it so.
pub const Code = enum {
    @"body-long",
    @"compatibility-bad",
    @"description-bad",
    @"front-matter-bad",
    @"link-dead",
    @"link-outside",
    @"name-bad",
    @"name-dir-mismatch",
    @"skill-md-missing",
    @"tarball-nondeterministic",
    @"tarball-tree",
    @"use-when-copy",
};
