//! Which package the `blackbox_test` //ci/blackbox_candidate:released_package runs, in each state of the configuration: with no
//! `[blackbox] released_*` keys (`absent`) the package its BUCK file pins, with the keys of ci/blackbox_candidate.buckconfig (`given`) the
//! candidate they name. The same question as ci/blackbox_candidate.bxl, read off the unconfigured graph instead of the analysis:
//!
//!   buildrules uquery 'set(//ci/blackbox_candidate:released_package //ci/blackbox_candidate:released_package.package0)' \
//!       STORE --cell buildrules --space STATE --json --output-attribute '^(pins|url)$'
//!
//! The package is chosen when the build file loads (rules/blackbox/defs.bzl, `blackbox_package`), so the graph of a state is the graph Buck2
//! loads with that state's keys. The test's `pins` (`<sha256>:<size>`, one a package) are what its command checks the package against: the
//! command is made of them and nothing else (defs.bzl, `_impl`), so where the script reads `--sha256 X --size N` in the command this reads
//! `X:N` in `pins`. The download's `url` is the one it reads. The pins of the two states are those of ci/blackbox_candidate.bzl, `_PINS`.

const std = @import("std");
const Allocator = std.mem.Allocator;
const nodes = @import("nodes.zig");

pub const test_label = "buildrules//ci/blackbox_candidate:released_package";
pub const download_label = "buildrules//ci/blackbox_candidate:released_package.package0";

pub const State = enum { absent, given };

const Pin = struct { url: []const u8, sha256: []const u8, size: []const u8 };

/// The package each state must run (ci/blackbox_candidate.bzl, `_PINS`).
fn pinOf(state: State) Pin {
    return switch (state) {
        // The pin of the BUCK file.
        .absent => .{
            .url = "https://github.com/komira-ai/buildrules/releases/download/v0.0.85/buildrules_0.0.85_amd64.deb",
            .sha256 = "ad6f920216588ed6f4cc58c9c684d77683a18c7f669ae2cf7d0dd79d6018f2f7",
            .size = "995196",
        },
        // The candidate of ci/blackbox_candidate.buckconfig.
        .given => .{
            .url = "https://github.com/komira-ai/buildrules/releases/download/v0.0.86/buildrules_0.0.86_amd64.deb",
            .sha256 = "fa0da6e10aa6ffc0a9424942c909d8eb0d3d28aa60d5971e29710a5aa7f7a7d1",
            .size = "995192",
        },
    };
}

/// The line the check prints when the state's package is the one the test runs: the line of ci/blackbox_candidate.bxl.
pub fn okLine(a: Allocator, state: State) Allocator.Error![]const u8 {
    return std.fmt.allocPrint(a, "ok ({s}): //ci/blackbox_candidate:released_package runs the package that state names\n", .{@tagName(state)});
}

/// Every way the test of `n` does not run the package of `state`: empty when it does.
pub fn problems(a: Allocator, n: nodes.Nodes, state: State) Allocator.Error![]const []const u8 {
    var out = nodes.Problems{ .a = a };
    const want = pinOf(state);
    const other = pinOf(if (state == .absent) .given else .absent);

    if (n.attrs(test_label)) |t| {
        if (try nodes.strings(a, t.get("pins"))) |pins| {
            const wanted = try std.fmt.allocPrint(a, "{s}:{s}", .{ want.sha256, want.size });
            var checks = false;
            var names_other = false;
            for (pins) |p| {
                if (std.mem.eql(u8, p, wanted)) checks = true;
                if (std.mem.indexOf(u8, p, other.sha256) != null) names_other = true;
            }
            if (!checks) try out.add("the test does not check the {s} package (sha256 {s}, {s} bytes): its pins are {s}", .{ @tagName(state), want.sha256, want.size, try nodes.show(a, t.get("pins").?) });
            if (names_other) try out.add("the test's pins name the sha256 of the other package, {s}", .{other.sha256});
        } else try out.add("{s} has no attribute `pins` that is a list of strings", .{test_label});
    } else try out.add("the query output has no {s}", .{test_label});

    if (n.attrs(download_label)) |d| {
        if (nodes.string(d.get("url"))) |url| {
            if (!std.mem.eql(u8, url, want.url)) try out.add("the package is downloaded from {s}, not {s}", .{ url, want.url });
        } else try out.add("{s} has no attribute `url` that is a string", .{download_label});
    } else try out.add("the query output has no {s}", .{download_label});

    return out.items();
}
