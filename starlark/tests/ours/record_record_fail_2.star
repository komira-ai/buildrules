# Catches: a record call that accepts a named argument that is not a field, or an error that does not name it
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/globals.rs, test_record_fail_2.
load("asserts.star", "asserts")

rec_type = record(host=str, port=int)
rec_type(host="localhost", port=80, mask=255) ### "Found .mask. extra named parameter"
