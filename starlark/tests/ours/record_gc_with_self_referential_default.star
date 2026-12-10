# Catches: a record type whose mutable default holds an instance of the type, that loops, loses the instance or changes the labels or children
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/instance.rs, test_gc_with_self_referential_default.
load("asserts.star", "asserts")

# starlark-rust calls garbage_collect() before the checks; this interpreter has no collector, so the call is left out.
_shared = []
Node = record(children = field(list, _shared), label = field(str, "root"))
_shared.append(Node(children = [], label = "leaf"))
root = Node()
other = Node(children = [root], label = "other")

def check(cond, what):
    if not cond:
        fail("unexpected value for " + what)

check(root.label == "root", "root.label")
check(len(root.children) == 1, "len(root.children)")
check(root.children[0].label == "leaf", "root.children[0].label")
check(root.children[0].children == [], "root.children[0].children")
check(other.children[0] == root, "other.children[0]")
check(other.children[0].children[0] == root.children[0], "other.children[0].children[0]")
