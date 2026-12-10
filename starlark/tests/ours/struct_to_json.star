# Catches: a struct encoded as JSON with a wrong escape of a string, a value, a field order or a separator
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/structs/value.rs, test_to_json.
load("asserts.star", "asserts")

asserts.true(json.encode(struct(key = None)) == '{"key":null}')
asserts.true(json.encode(struct(key = True)) == '{"key":true}')
asserts.true(json.encode(struct(key = False)) == '{"key":false}')
asserts.true(json.encode(struct(key = 42)) == '{"key":42}')
asserts.true(json.encode(struct(key = 'value')) == '{"key":"value"}')
asserts.true(json.encode(struct(key = 'value"')) == '{"key":"value\\\""}')
asserts.true(json.encode(struct(key = 'value\\')) == '{"key":"value\\\\"}')
asserts.true(json.encode(struct(key = 'value/')) == '{"key":"value/"}')
asserts.true(json.encode(struct(key = 'value\u0008')) == '{"key":"value\\b"}')
asserts.true(json.encode(struct(key = 'value\u000C')) == '{"key":"value\\f"}')
asserts.true(json.encode(struct(key = 'value\n')) == '{"key":"value\\n"}')
asserts.true(json.encode(struct(key = 'value\r')) == '{"key":"value\\r"}')
asserts.true(json.encode(struct(key = 'value\t')) == '{"key":"value\\t"}')
asserts.true(json.encode(struct(foo = 42, bar = "some")) == '{"foo":42,"bar":"some"}')
asserts.true(json.encode(struct(foo = struct(bar = "some"))) == '{"foo":{"bar":"some"}}')
asserts.true(json.encode(struct(foo = ["bar/", "some"])) == '{"foo":["bar/","some"]}')
asserts.true(json.encode(struct(foo = [struct(bar = "some")])) == '{"foo":[{"bar":"some"}]}')
