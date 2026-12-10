# Catches: json.decode that cuts or rounds an int of 30001 digits, or a long int inside an array
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/stdlib/json.rs, test_json_decode_long_int.
load("asserts.star", "asserts")
digits = "1234567890" * 3000 + "7"
asserts.eq(digits, str(json.decode(digits)))
asserts.eq("-" + digits, str(json.decode("-" + digits)))
asserts.eq(int(digits), json.decode("[" + digits + "]")[0])
