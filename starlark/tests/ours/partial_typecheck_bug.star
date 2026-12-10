# Catches: a partial that a typing.Callable annotation refuses, when the partial is passed where it is annotated
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/stdlib/partial.rs, test_typecheck_bug.
def accept_callable(f: typing.Callable): pass

def test():
    accept_callable(partial(list, []))

test()
