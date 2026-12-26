"""The rules the tests of this module (its cargo_*_test.zig) and of its package examples load, as data of a test."""

# rules/rust/cargo_unit.bzl, rules/rust/derived.bzl and the files they load, at their paths in a cell `buildrules`.
CARGO_RULES = {
    "buildrules/rules/graph/graph.bzl": "//rules/graph:graph.bzl",
    "buildrules/rules/isa.bzl": "//rules:isa.bzl",
    "buildrules/rules/rust/cargo_unit.bzl": "//rules/rust:cargo_unit.bzl",
    "buildrules/rules/rust/derived.bzl": "//rules/rust:derived.bzl",
    "buildrules/rules/rust/fmt.bzl": "//rules/rust:fmt.bzl",
    "buildrules/rules/rust/pins.bzl": "//rules/rust:pins.bzl",
    "buildrules/rules/rust/providers.bzl": "//rules/rust:providers.bzl",
    "buildrules/rules/rust/refusal.bzl": "//rules/rust:refusal.bzl",
    "buildrules/rules/rust/select.bzl": "//rules/rust:select.bzl",
    "buildrules/rules/rust/test_run.bzl": "//rules/rust:test_run.bzl",
    "buildrules/rules/rust/unit_attrs.bzl": "//rules/rust:unit_attrs.bzl",
}
