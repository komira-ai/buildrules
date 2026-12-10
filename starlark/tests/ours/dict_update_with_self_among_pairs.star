# Catches: update with a pair that is the dict itself that succeeds or crashes instead of failing
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/dict/value.rs, test_update_with_self_among_pairs.
load("asserts.star", "asserts")

d = {'a': 1, 'b': 2}
d.update([d]) ### "mutates an iterable"
---
d = {'a': 1}
d.update([('k', 'v'), d]) ### "mutates an iterable"
