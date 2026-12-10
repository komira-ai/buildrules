# Catches: a record call that omits a required field without an error, or an error that does not name the field
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/globals.rs, test_record_fail_1.
load("asserts.star", "asserts")

rec_type = record(host=str, port=int)
rec_type(port=80) ### "Missing named-only parameter .host."
