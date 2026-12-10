# Catches: index or rindex that finds a needle outside the searched range, or fails without saying the substring was not found
# SPDX-License-Identifier: Apache-2.0
# Follows starlark-rust starlark/src/values/types/string/methods.rs, test_error_codes.
load("asserts.star", "asserts")

asserts.fails(lambda: "bonbon".index("on", 2, 5), "not found in")
asserts.fails(lambda: "bonbon".rindex("on", 2, 5), "not found in")
