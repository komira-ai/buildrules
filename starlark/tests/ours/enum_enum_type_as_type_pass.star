# Catches: an enum type used as a parameter annotation that rejects its own variants, or one that does not pass them on to another function annotated the same
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/enumeration/enum_type.rs, test_enum_type_as_type_pass.
Color = enum("RED", "GREEN", "BLUE")

def f_pass(x: Color):
    pass

def g_pass(x: Color):
    f_pass(x)

g_pass(Color("RED"))
g_pass(Color.BLUE)
