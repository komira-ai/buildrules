# Catches: a struct that holds a list that holds the struct, encoded as JSON, that never ends or fails with another message
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/structs/value.rs, test_to_json_cycle.
load("asserts.star", "asserts")

l = []
s = struct(f=l)
l.append(s)
json.encode(s) ### "Cycle detected when serializing value of type .struct. to JSON"
