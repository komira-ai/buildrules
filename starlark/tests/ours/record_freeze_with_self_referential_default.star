# Catches: freezing a module that holds a record type, its default and an instance of it in a cycle, that loops or changes a value it loads
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/instance.rs, test_freeze_with_self_referential_default.
load("asserts.star", "asserts")
load("freeze_node.star", "Node", "root", "other")

def check(cond, what):
    if not cond:
        fail("unexpected value for " + what)

check(root.label == "root", "root.label")
check(len(root.children) == 1, "len(root.children)")
check(root.children[0].label == "leaf", "root.children[0].label")
check(root.children[0].children == [], "root.children[0].children")
check(other.children[0] == root, "other.children[0]")
check(other.children[0].children[0] == root.children[0], "other.children[0].children[0]")
---
# module freeze_node.star
_shared = []
Node = record(children = field(list, _shared), label = field(str, "root"))
_shared.append(Node(children = [], label = "leaf"))
root = Node()
other = Node(children = [root], label = "other")
