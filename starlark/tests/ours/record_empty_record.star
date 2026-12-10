# Catches: an empty record type whose instance lists a field, differs from another instance, or prints other than record[Empty]()
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/record/instance.rs, test_empty_record.
load("asserts.star", "asserts")

# starlark-rust calls garbage_collect() here; this interpreter has no collector, so the call is left out.
Empty = record()
e = Empty()
asserts.eq(dir(e), [])
asserts.eq(e, Empty())
asserts.eq(str(e), "record[Empty]()")
