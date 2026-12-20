//! The graph the tests of tools/guards read, as `buck2 uquery 'deps(//... + crates//...)' --output-all-attributes --json` prints it (the
//! attributes a check reads), and helpers that change it into a graph with one defect.
//!
//! The tree: `//ci:all` builds the data target, `//lib:a`, `crates//c:c` and the two lists, which read the `scrub_files` of every package;
//! `//ci:mojo` builds `//lib:m`; `//lib:red` is excluded and built by nothing; `//lib:setting` is a constraint, covered by its kind. Every
//! check holds on it.

const std = @import("std");
const query = @import("query");
const Allocator = std.mem.Allocator;

pub const green =
    \\{
    \\  "buildrules//ci:all": {"buck.type": "_group", "buck.deps": [ALL "buildrules//ci:completeness_data", "buildrules//lib:a", "crates//c:c", "buildrules//ci:no_shell", "buildrules//tools/scrub:scrub"]},
    \\  "buildrules//ci:mojo": {"buck.type": "_group", "buck.deps": ["buildrules//lib:m"]},
    \\  "buildrules//ci:completeness_data": {"buck.type": "guard_data", "buck.deps": [], "values": {
    \\    "aggregate": ["//ci:all"],
    \\    "excluded": ["//lib:red"EXCLUDED],
    \\    "mirror_only": ["//ci:mojo"],
    \\    "no_shell_excluded": [NO_SHELL_EXCLUDED],
    \\    "not_built_kinds": ["constraint_setting|constraint_value"],
    \\    "package_list_owners": ["ci/BUCK", "tools/scrub/BUCK"],
    \\    "package_lists": ["//ci:no_shell", "//tools/scrub:scrub"],
    \\    "package_tree": ["//... + crates//..."],
    \\    "tree": ["(//... + crates//...)"]
    \\  }},
    \\  "buildrules//ci:no_shell": {"buck.type": "no_shell", "buck.deps": ["buildrules//ci:scrub_files", "buildrules//lib:scrub_files", "buildrules//tools/scrub:scrub_files"NO_SHELL_CRATES]},
    \\  "buildrules//ci:scrub_files": {"buck.type": "_files", "buck.deps": []},
    \\  "buildrules//tools/scrub:scrub": {"buck.type": "scrub_rule", "buck.deps": ["buildrules//ci:scrub_files", "buildrules//lib:scrub_files", "buildrules//tools/scrub:scrub_files", "crates//c:scrub_files"]},
    \\  "buildrules//tools/scrub:scrub_files": {"buck.type": "_files", "buck.deps": []},
    \\  "buildrules//lib:a": {"buck.type": "zig_module", "buck.deps": []},
    \\  "buildrules//lib:m": {"buck.type": "mojo_library", "buck.deps": []},
    \\  "buildrules//lib:red": {"buck.type": "zig_test", "buck.deps": []},
    \\  "buildrules//lib:setting": {"buck.type": "constraint_setting", "buck.deps": []},
    \\  "buildrules//lib:scrub_files": {"buck.type": "_files", "buck.deps": []},
    \\  "crates//c:c": {"buck.type": "rust_library", "buck.deps": []},
    \\  "crates//c:scrub_files": {"buck.type": "_files", "buck.deps": []}
    \\}
;

/// The places of `green` a defect fills in, and what each holds in the green graph.
pub const Holes = struct {
    all: []const u8 = "",
    excluded: []const u8 = "",
    no_shell_excluded: []const u8 = "",
    no_shell_crates: []const u8 = ", \"crates//c:scrub_files\"",
};

/// `green` with its places filled as `h` says.
pub fn graphWith(a: Allocator, h: Holes) Allocator.Error![]const u8 {
    var s: []const u8 = green;
    // The longest name first: NO_SHELL_EXCLUDED and NO_SHELL_CRATES before EXCLUDED, which is part of the first.
    s = try std.mem.replaceOwned(u8, a, s, "NO_SHELL_EXCLUDED", h.no_shell_excluded);
    s = try std.mem.replaceOwned(u8, a, s, "NO_SHELL_CRATES", h.no_shell_crates);
    s = try std.mem.replaceOwned(u8, a, s, "EXCLUDED", h.excluded);
    s = try std.mem.replaceOwned(u8, a, s, "ALL ", h.all);
    return s;
}

/// The graph of `json`, which must load.
pub fn load(a: Allocator, json: []const u8) !query.json_graph.Loaded {
    var f: query.Failure = .{};
    return query.json_graph.load(a, json, "buildrules", &f);
}
