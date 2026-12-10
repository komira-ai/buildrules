# Catches: json.encode that writes an int past 64 bits as a float, in a list or a dict, or with lost digits
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/stdlib/json.rs, test_json_encode_int_beyond_64bit_exact.
load("asserts.star", "asserts")
asserts.eq(json.encode(18446744073709551616), '18446744073709551616')
asserts.eq(json.encode(-9223372036854775809), '-9223372036854775809')
asserts.eq(json.encode(340282366920938463463374607431768211455), '340282366920938463463374607431768211455')
asserts.eq(json.encode([(1 << 256) + 1]), '[115792089237316195423570985008687907853269984665640564039457584007913129639937]')
asserts.eq(json.encode({'k': -(1 << 100) - 1}), '{"k":-1267650600228229401496703205377}')
