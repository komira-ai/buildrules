// SPDX-License-Identifier: Apache-2.0
//! The descriptor set of hostkeeper's `Releases.Converge`, written in code with the encoder (encode_test.zig) as a compiler describes the
//! real hostkeeper/operator/v1/operator.proto: the same file name, package, names, numbers, json names and comments, with the access
//! option the reference design gives the method. The file is cut to what the Converge page shows and what its types reach: the service
//! holds only Converge, and Convergence only the fields below (the real message has more, of types this set does not hold).
//!
//!     // hostkeeper.operator.v1: what an operator, and CI, ask of the coordinator: the hosts it knows,
//!     // the releases it rolls, the services each host runs, the hosts waiting to enroll, the audit
//!     // log of every change, and the conditions that need a person.
//!     syntax = "proto3";
//!
//!     package hostkeeper.operator.v1;
//!
//!     // The desired version of each service, how far the hosts are, and the operator's overrides.
//!     service Releases {
//!       // How far a service's hosts are from its desired version. Changes nothing. Takes CI's OIDC
//!       // token or the operator token.
//!       rpc Converge(ConvergeRequest) returns (ConvergeResponse) {
//!         option (buildrules.mcp.access) = ACCESS_READ;   // extension 50300 of MethodOptions, value 1
//!       }
//!     }
//!     message ConvergeRequest {
//!       string service = 1;
//!       // The host group. From a coordinator that holds host groups: empty for every group that lists
//!       // the service and has a desired version of it, converged when all are.
//!       string host_group = 2;
//!     }
//!     message ConvergeResponse {
//!       Convergence convergence = 1;
//!     }
//!     message Convergence {
//!       // The desired version; absent when none was ever set.
//!       optional string desired = 1;
//!       // The coordinator is within its quiet start after a restart, and orders nothing.
//!       bool quiet = 2;
//!       ConvergenceState state = 3;
//!       // The build of the coordinator that answers: 12 hex digits, or `unknown`.
//!       string coordinator_commit = 7;
//!       // The hosts that run the service with an installer the desired version's list has no entry
//!       // of, or that their daemon no longer lists (`GATE_REASON_INSTALLER_DROPPED`), by node id.
//!       repeated string installer_dropped = 10;
//!     }
//!     enum ConvergenceState {
//!       CONVERGENCE_STATE_UNSPECIFIED = 0;
//!       // Every live host runs the desired version, is settled, and every role has its minimum up.
//!       CONVERGENCE_STATE_CONVERGED = 1;
//!       // A host failed the desired version.
//!       CONVERGENCE_STATE_BLOCKED = 2;
//!     }
//!
//! `optional string desired` is what a compiler writes for a proto3 optional field: proto3_optional (field 17) set, in the synthetic
//! oneof `_desired` (oneof_index, field 9, and the message's oneof_decl, field 8).

const std = @import("std");
const E = @import("encode_test.zig");
const S = @import("set_test.zig");
const descriptor = @import("descriptor.zig");
const pool = @import("pool.zig");
const Allocator = std.mem.Allocator;
const t = std.testing;

const bool_type = 8;

/// A FieldDescriptorProto's body as a compiler writes it, its json_name included; `extra` holds fields such as proto3_optional.
pub fn field(a: Allocator, name: []const u8, json: []const u8, number: i32, label: i32, ty: i32, type_name: []const u8, extra: []const []const u8) ![]u8 {
    return E.cat(a, &.{
        try E.str(a, 1, name),
        try E.int32(a, 3, number),
        try E.int32(a, 4, label),
        try E.int32(a, 5, ty),
        if (type_name.len != 0) try E.str(a, 6, type_name) else "",
        try E.str(a, 10, json),
        try E.cat(a, extra),
    });
}

fn comment(a: Allocator, path: []const i32, text: []const u8) ![]u8 {
    return E.msg(a, 1, &.{try S.location(a, path, true, &.{try E.str(a, 3, text)})});
}

fn operator(a: Allocator) ![]u8 {
    const opt = S.optional_label;
    const request = try E.cat(a, &.{
        try E.str(a, 1, "ConvergeRequest"),
        try E.msg(a, 2, &.{try field(a, "service", "service", 1, opt, S.string_type, "", &.{})}),
        try E.msg(a, 2, &.{try field(a, "host_group", "hostGroup", 2, opt, S.string_type, "", &.{})}),
    });
    const response = try E.cat(a, &.{
        try E.str(a, 1, "ConvergeResponse"),
        try E.msg(a, 2, &.{try field(a, "convergence", "convergence", 1, opt, S.message_type, ".hostkeeper.operator.v1.Convergence", &.{})}),
    });
    const in_desired = [_][]const u8{ try E.int32(a, 9, 0), try E.int(a, 17, 1) };
    const convergence = try E.cat(a, &.{
        try E.str(a, 1, "Convergence"),
        try E.msg(a, 2, &.{try field(a, "desired", "desired", 1, opt, S.string_type, "", &in_desired)}),
        try E.msg(a, 2, &.{try field(a, "quiet", "quiet", 2, opt, bool_type, "", &.{})}),
        try E.msg(a, 2, &.{try field(a, "state", "state", 3, opt, S.enum_type, ".hostkeeper.operator.v1.ConvergenceState", &.{})}),
        try E.msg(a, 2, &.{try field(a, "coordinator_commit", "coordinatorCommit", 7, opt, S.string_type, "", &.{})}),
        try E.msg(a, 2, &.{try field(a, "installer_dropped", "installerDropped", 10, S.repeated_label, S.string_type, "", &.{})}),
        try E.msg(a, 8, &.{try E.str(a, 1, "_desired")}),
    });
    const state = try E.cat(a, &.{
        try E.str(a, 1, "ConvergenceState"),
        try E.msg(a, 2, &.{ try E.str(a, 1, "CONVERGENCE_STATE_UNSPECIFIED"), try E.int32(a, 2, 0) }),
        try E.msg(a, 2, &.{ try E.str(a, 1, "CONVERGENCE_STATE_CONVERGED"), try E.int32(a, 2, 1) }),
        try E.msg(a, 2, &.{ try E.str(a, 1, "CONVERGENCE_STATE_BLOCKED"), try E.int32(a, 2, 2) }),
    });
    const converge = try E.cat(a, &.{
        try E.str(a, 1, "Converge"),
        try E.str(a, 2, ".hostkeeper.operator.v1.ConvergeRequest"),
        try E.str(a, 3, ".hostkeeper.operator.v1.ConvergeResponse"),
        try E.msg(a, 4, &.{try E.int(a, 50300, 1)}),
    });
    const releases = try E.cat(a, &.{ try E.str(a, 1, "Releases"), try E.msg(a, 2, &.{converge}) });
    const info = try E.cat(a, &.{
        try comment(a, &.{12}, " hostkeeper.operator.v1: what an operator, and CI, ask of the coordinator: the hosts it knows,\n" ++
            " the releases it rolls, the services each host runs, the hosts waiting to enroll, the audit\n" ++
            " log of every change, and the conditions that need a person.\n"),
        try comment(a, &.{ 6, 0 }, " The desired version of each service, how far the hosts are, and the operator's overrides.\n"),
        try comment(a, &.{ 6, 0, 2, 0 }, " How far a service's hosts are from its desired version. Changes nothing. Takes CI's OIDC\n" ++
            " token or the operator token.\n"),
        try comment(a, &.{ 4, 0, 2, 1 }, " The host group. From a coordinator that holds host groups: empty for every group that lists\n" ++
            " the service and has a desired version of it, converged when all are.\n"),
        try comment(a, &.{ 4, 2, 2, 0 }, " The desired version; absent when none was ever set.\n"),
        try comment(a, &.{ 4, 2, 2, 1 }, " The coordinator is within its quiet start after a restart, and orders nothing.\n"),
        try comment(a, &.{ 4, 2, 2, 3 }, " The build of the coordinator that answers: 12 hex digits, or `unknown`.\n"),
        try comment(a, &.{ 4, 2, 2, 4 }, " The hosts that run the service with an installer the desired version's list has no entry\n" ++
            " of, or that their daemon no longer lists (`GATE_REASON_INSTALLER_DROPPED`), by node id.\n"),
        try comment(a, &.{ 5, 0, 2, 1 }, " Every live host runs the desired version, is settled, and every role has its minimum up.\n"),
        try comment(a, &.{ 5, 0, 2, 2 }, " A host failed the desired version.\n"),
    });
    return E.cat(a, &.{
        try E.str(a, 1, "hostkeeper/operator/v1/operator.proto"),
        try E.str(a, 2, "hostkeeper.operator.v1"),
        try E.msg(a, 4, &.{request}),
        try E.msg(a, 4, &.{response}),
        try E.msg(a, 4, &.{convergence}),
        try E.msg(a, 5, &.{state}),
        try E.msg(a, 6, &.{releases}),
        try E.msg(a, 9, &.{info}),
        try E.str(a, 12, "proto3"),
    });
}

/// The bytes of the set: FileDescriptorSet { file: hostkeeper/operator/v1/operator.proto }.
pub fn bytes(a: Allocator) ![]u8 {
    return E.msg(a, 1, &.{try operator(a)});
}

/// The pool of the set.
pub fn built(a: Allocator) !pool.Pool {
    var diag: pool.Diagnostic = .{};
    return pool.build(a, try descriptor.decodeSet(a, try bytes(a)), &diag);
}

test "converge set: the counts of the file above, by hand" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const p = try built(arena.allocator());
    try t.expectEqual(pool.Counts{
        .files = 1,
        .messages = 3,
        .fields = 8,
        .extensions = 0,
        .enums = 1,
        .enum_values = 3,
        .services = 1,
        .methods = 1,
    }, p.counts());
}
