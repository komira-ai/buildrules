# Catches: json.decode that turns a big int into a float, loses its digits, takes a bad number or too deep nesting, or types 1e3 as an int
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/stdlib/json.rs, test_json_decode_int_exact.
load("asserts.star", "asserts")
asserts.eq(type(json.decode('18446744073709551616')), 'int')
asserts.eq(str(json.decode('18446744073709551616')), '18446744073709551616')
asserts.eq(str(json.decode('-9223372036854775809')), '-9223372036854775809')
asserts.eq(str(json.decode('123456789123456789123456789')), '123456789123456789123456789')
asserts.eq(str(json.decode('{"a": [123456789123456789123456789]}')), '{"a": [123456789123456789123456789]}')
asserts.eq(str(json.decode(' { "a" :\n\t[ 123456789123456789123456789 ] } ')), '{"a": [123456789123456789123456789]}')
asserts.eq(type(json.decode('1e3')), 'float')
asserts.eq(type(json.decode('1.0')), 'float')
asserts.eq(str(json.decode('1.8446744073709552e19')), '1.8446744073709552e+19')
asserts.eq(type(json.decode('0')), 'int')
asserts.eq(str(json.decode('-0')), '0')
asserts.eq(type(json.decode('9223372036854775807')), 'int')
asserts.eq(str(json.decode('[' * 50 + '0' + ']' * 50)), '[' * 50 + '0' + ']' * 50)
---
json.decode('1e999')  ### "number out of range"
---
json.decode('01')  ### "invalid number"
---
json.decode('[1,]')  ### "expected value"
---
json.decode('[' * 200 + ']' * 200)  ### "recursion limit"
---
json.decode('{"a":' * 200 + '0' + '}' * 200)  ### "recursion limit"
