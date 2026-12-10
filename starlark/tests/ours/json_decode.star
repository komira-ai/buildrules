# Catches: json.decode that gives the wrong value for null, bool, a nested object, a float or an int past 64 bits
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/stdlib/json.rs, test_json_decode.
load("asserts.star", "asserts")
asserts.eq(json.decode('[10, null, false, {"k": "v"}]'), [10, None, False, {'k': 'v'}])
asserts.eq(json.decode('3.142'), 3.142)
asserts.eq(json.decode('123456789123456789123456789'), 123456789123456789123456789)
