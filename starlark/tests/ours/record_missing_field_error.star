# Catches: an error for a missing field that does not name the field and the record type that was called
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/record_type.rs, test_missing_field_error.
load("asserts.star", "asserts")

RecFail = record(a = field(int), b = field(int))

_x = RecFail(a = 1) ### "Missing named-only parameter .b. for call to .RecFail."
