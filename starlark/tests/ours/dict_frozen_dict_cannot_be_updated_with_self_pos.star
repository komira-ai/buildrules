# Catches: update of a frozen dict with itself that is taken for a no-op instead of failing
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/dict/value.rs, test_frozen_dict_cannot_be_updated_with_self_pos.
load("asserts.star", "asserts")

load("d.star", "D")
D.update(D) ### "frozen"
---
# module d.star
D = {7: 8, 9: 0}
