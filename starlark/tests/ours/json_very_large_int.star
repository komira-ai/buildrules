# Catches: json that writes or reads the ints at the edges of 64 bits as floats or with lost digits
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/stdlib/json.rs, test_json_very_large_int.
load("asserts.star", "asserts")
asserts.eq(json.encode(18446744073709551615), '18446744073709551615')
asserts.eq(json.decode(json.encode(18446744073709551615)), 18446744073709551615)
asserts.eq(json.encode(-9223372036854775808), '-9223372036854775808')
asserts.eq(json.decode(json.encode(-9223372036854775808)), -9223372036854775808)
asserts.eq(json.decode('18446744073709551616'), 18446744073709551616)
asserts.eq(json.decode('-9223372036854775809'), -9223372036854775809)
