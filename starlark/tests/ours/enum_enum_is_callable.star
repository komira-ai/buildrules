# Catches: an enum type that is refused where typing.Callable is annotated, or an annotation that cannot be read
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/enumeration/enum_type.rs, test_enum_is_callable.
Color = enum("RED", "GREEN", "BLUE")

def foo(x: typing.Callable):
    pass

def bar():
    foo(Color)

bar()
