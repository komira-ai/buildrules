# SPDX-License-Identifier: Apache-2.0
#
# asserts.star: the module every conformance script loads (`load("asserts.star", "asserts")`). It is not part of the vendored data: starlark-rust's
# Rust test harness provides it natively (`asserts_star` in starlark/src/assert/assert.rs), and the original it stands for is starlark-go's
# starlarktest/assert.star, whose functions these follow, message for message. Written here, by hand, for the conformance runner (README.md).
#
# The interpreter under test predeclares, for this module only, what starlark-go's test harness predeclares for its assert.star:
#
#   catch(f)             calls f() and returns the message of the error it failed with, or None when it did not fail
#   matches(pattern, s)  whether the regular expression `pattern` matches the string `s` somewhere
#   _freeze(x)           the built-in freeze
#
# and `struct` and `fail`, as everywhere. One difference from starlark-go: there, a failed assertion is reported and the chunk goes on; here it
# is `fail` and the chunk stops. Either way the chunk fails.
#
# Exactly two names are exported: `asserts` and `freeze`. Every other global starts with an underscore, so `load` cannot reach it.
# `:asserts_unit` holds that set, and holds the fields of `asserts` to the functions the scripts call. misc.star also loads `assert` (beside
# `matches`, which it expects not to be found), but `assert` is a reserved word of starlark-rust's lexer: no Starlark file can assign it, so
# this one cannot export it.

def _fail(msg):
    fail(msg)

def _eq(x, y):
    if x != y:
        fail("%r != %r" % (x, y))

def _ne(x, y):
    if x == y:
        fail("%r == %r" % (x, y))

def _true(cond, msg = "assertion failed"):
    if not cond:
        fail(msg)

def _lt(x, y):
    if not (x < y):
        fail("%s is not less than %s" % (x, y))

def _contains(x, y):
    if y not in x:
        fail("%s does not contain %s" % (x, y))

def _fails(f, pattern):
    msg = catch(f)
    if msg == None:
        fail("evaluation succeeded unexpectedly (want error matching %r)" % pattern)
    elif not matches(pattern, msg):
        fail("regular expression (%s) did not match error (%s)" % (pattern, msg))

freeze = _freeze

asserts = struct(
    contains = _contains,
    eq = _eq,
    fail = _fail,
    fails = _fails,
    lt = _lt,
    ne = _ne,
    true = _true,
)
