# Catches: a record type that stays unnamed, and so cannot be called or used as an annotation, when only a global assigned from a list element names it
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/globals.rs, test_record_fail_4.
load("asserts.star", "asserts")

def noop(x):
    return x

v = [record(host=str, port=int)]
v_0 = v[0]

def foo(y: v_0) -> v_0:
    return noop(y)

foo(v[0](host="localhost", port=80))
