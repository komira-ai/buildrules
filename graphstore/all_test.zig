//! Every test file of the package in one program, for the coverage figure: coverage keeps, for a source position compiled into several test
//! programs, the most blocks that ran in any one of them, so tests that each run some arms of one function count together only in one program.
//! Each file is also a test target of its own (BUCK), one per scenario, and those are what the libraries wait for: only `:coverage` builds this
//! program (docs/design/zig-coverage-merge.md says why the scenario programs cannot give the figure instead).
test {
    _ = @import("attrs_rows_test.zig");
    _ = @import("attrs_uquery_test.zig");
    _ = @import("block_crc_test.zig");
    _ = @import("buck2_graph_failures_test.zig");
    _ = @import("capi_abandoned_builder_test.zig");
    _ = @import("capi_abi_test.zig");
    _ = @import("capi_duplicate_key_test.zig");
    _ = @import("capi_errors_test.zig");
    _ = @import("capi_handles_test.zig");
    _ = @import("capi_key_order_test.zig");
    _ = @import("capi_layer_digest_test.zig");
    _ = @import("capi_scan_test.zig");
    _ = @import("capi_stale_parent_test.zig");
    _ = @import("compact_drops_shadowed_test.zig");
    _ = @import("compact_failure_paths_test.zig");
    _ = @import("compact_job_id_test.zig");
    _ = @import("compact_job_spec_test.zig");
    _ = @import("compact_keeps_retained_test.zig");
    _ = @import("compact_levels_test.zig");
    _ = @import("compact_plan_test.zig");
    _ = @import("compact_read_during_merge_test.zig");
    _ = @import("compact_tombstone_test.zig");
    _ = @import("compact_two_compactors_test.zig");
    _ = @import("configured_rows_test.zig");
    _ = @import("configured_write_test.zig");
    _ = @import("delta_layered_test.zig");
    _ = @import("dir_store_test.zig");
    _ = @import("directory_owner_test.zig");
    _ = @import("doc_example_test.zig");
    _ = @import("failure_paths_test.zig");
    _ = @import("fixture_roundtrip_test.zig");
    _ = @import("graph_cmd_test.zig");
    _ = @import("graph_compact_cmd_test.zig");
    _ = @import("graph_failure_paths_test.zig");
    _ = @import("graph_rows_test.zig");
    _ = @import("h64_vectors_test.zig");
    _ = @import("hash_collision_test.zig");
    _ = @import("head_advance_test.zig");
    _ = @import("head_cache_test.zig");
    _ = @import("http_store_test.zig");
    _ = @import("key_order_test.zig");
    _ = @import("malformed_test.zig");
    _ = @import("manifest_compat_test.zig");
    _ = @import("manifest_digest_test.zig");
    _ = @import("manifest_doc_example_test.zig");
    _ = @import("manifest_refusals_test.zig");
    _ = @import("merge_test.zig");
    _ = @import("point_read_costs_test.zig");
    _ = @import("producer_determinism_test.zig");
    _ = @import("reader_calls_test.zig");
    _ = @import("reader_layers_test.zig");
    _ = @import("removed_target_test.zig");
    _ = @import("sizes_and_seeks_test.zig");
    _ = @import("sources_test.zig");
    _ = @import("tombstone_test.zig");
    _ = @import("unknown_attribute_test.zig");
    _ = @import("unreferenced_block_test.zig");
    _ = @import("uquery_refusals_test.zig");
    _ = @import("verify_match_test.zig");
    _ = @import("writer_failure_paths_test.zig");
    _ = @import("writer_manifest_test.zig");
}
