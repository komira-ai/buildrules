# Catches: an annotation naming one enum type that accepts a variant of another enum type, or an error that does not show the value, its type and the annotation
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/enumeration/enum_type.rs, test_enum_type_fail_runtime.
Color = enum("RED", "GREEN", "BLUE")
Season = enum("SPRING", "SUMMER", "AUTUMN", "WINTER")

def f(x: Color):
    pass

def g(x):
    f(x)

g(Season[0])  ### "Value .Season.*SPRING.* of type .enum. does not match the type annotation .Color. for argument .x."
