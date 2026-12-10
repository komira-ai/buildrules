# Catches: json.encode that spaces its output, or writes a small or 64-bit int other than as its digits
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/stdlib/json.rs, test_json_encode.
load("asserts.star", "asserts")
asserts.eq(json.encode([10]), '[10]')
asserts.eq(json.encode(1), '1')
asserts.eq(json.encode(9223372036854775807), '9223372036854775807')
