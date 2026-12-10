# Catches: a record type that is not assigned to a global being called, and making a record that cannot be named
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/record_type.rs, test_anon_record.
load("asserts.star", "asserts")

record(a = field(int))(a = 1) ### "Record instance cannot be created if record type is not assigned to a global variable"
