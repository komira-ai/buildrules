# Catches: a variant shown without its type name, or an unnamed enum type shown with a name
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/enumeration/globals.rs, test_enum_repr.
load("asserts.star", "asserts")
enum_type = enum("option1", "option2")
asserts.eq("enum_type(\"option1\")", repr(enum_type("option1")))
asserts.eq("enum()(\"option1\")", repr(enum("option1", "option2")("option1")))
