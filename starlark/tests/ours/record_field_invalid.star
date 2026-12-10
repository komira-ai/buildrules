# Catches: a field whose default does not match its type, or whose type is not a type, being accepted
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/globals.rs, test_field_invalid.
load("asserts.star", "asserts")

field(str, None) ### "does not match the type annotation .str. for argument .default."
---
load("asserts.star", "asserts")

field(True) ### "Type .True. is not a valid type annotation"
