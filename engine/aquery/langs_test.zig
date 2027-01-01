//! The prelude's other rules analysed by the engine over the fixture project testdata/project, and their actions compared with those the
//! pinned Buck2 release lists for the same project in this build (`:buck2_langs_actions`), as android_test.zig compares the Android rules
//! (upstream_kit_test.zig): the rules of the prelude's csharp/, erlang/, haskell/, julia/, lua/, matlab/, ocaml/ and js/ directories (js/'s
//! js_library, js_bundle and js_bundle_genrule over testdata/apple_project, `:buck2_js_actions`: the defaults of their attributes select on
//! settings of `config//` and `fbsource//` that the prelude does not hold and that project's own cells declare), those
//! of user/ and toolchains/, and those of the directories no language owns (configurations/, git/, platforms/, os_lookup/, cfg/,
//! target_stats/, transitions/, utils/ and the prelude's root). The prelude's runtime/, dist/, debugging/, build_mode/, unix/, windows/,
//! xplugins/ and graphql/ define no rule.
//!
//! A rule that needs a language installation reads a toolchain over fake tools (the project's toolchains/BUCK.fixture): the prelude's own
//! system_ocaml_toolchain, system_erlang_binary, erlang_erts and erlang_toolchain over the words of their tools, and the fixture's own
//! rules for the toolchains the prelude has no usable rule for (C#, Julia, MATLAB, Conan) and for Haskell, whose prelude rule
//! (system_haskell_toolchain, compared as toolchains//:haskell_system) leaves unset the GHCi fields haskell_ghci reads. Nothing is compiled, and
//! no compiler is installed.
//!
//! Each rule matches when, for each target platform of the project, its target's actions match Buck2's. The rules that do not match yet
//! are listed in testdata/langs_excluded.txt, each with its reason: a rule listed there that matches fails the comparison, as does a rule
//! not listed that does not.

const std = @import("std");
const Allocator = std.mem.Allocator;
const listing = @import("listing.zig");
const kit = @import("upstream_kit_test.zig");
const t = std.testing;
const Upstream = kit.Upstream;
const linux = kit.linux;
const macos = kit.macos;

/// The rules of the prelude's csharp/ directory.
const csharp_rules = [_]kit.Rule{
    .{ "csharp_library", "root//csharp_library:l" },
    .{ "prebuilt_dotnet_library", "root//prebuilt_dotnet_library:p" },
};

/// The rules of the prelude's erlang/ directory, and the system_erlang_binary of its toolchains/: the rules a BUCK file calls, the toolchain
/// rules of the group, and the two targets of the macro erlang_application.
const erlang_rules = [_]kit.Rule{
    .{ "erlang_app", "root//erlang_app:a" },
    .{ "erlang_app_includes", "root//erlang_app_includes:i" },
    .{ "erlang_application (erlang_app)", "root//erlang_application:a" },
    .{ "erlang_application (erlang_app_includes)", "root//erlang_application:a_includes_only" },
    .{ "erlang_erts", "toolchains//:erlang-default-erts" },
    .{ "erlang_escript", "root//erlang_escript:e" },
    .{ "erlang_headers", "root//erlang_headers:h" },
    .{ "erlang_otp_binaries", "root//erlang_otp_binaries:b" },
    .{ "erlang_parse_transform", "root//erlang_parse_transform:t" },
    .{ "erlang_release", "root//erlang_release:r" },
    .{ "erlang_test", "root//erlang_test:fx_SUITE" },
    .{ "erlang_toolchain", "toolchains//:erlang-default" },
    .{ "file_mapping", "root//file_mapping:m" },
    .{ "system_erlang_binary", "toolchains//:erlang-default-binaries" },
    .{ "toolchain_utilities", "root//toolchain_utilities:u" },
};

/// The rules of the prelude's haskell/ directory, and the system_haskell_toolchain of its toolchains/.
const haskell_rules = [_]kit.Rule{
    .{ "haskell_binary", "root//haskell_binary:b" },
    .{ "haskell_ghci", "root//haskell_ghci:g" },
    .{ "haskell_haddock", "root//haskell_haddock:h" },
    .{ "haskell_ide", "root//haskell_ide:i" },
    .{ "haskell_library", "root//haskell_library:l" },
    .{ "haskell_prebuilt_library", "root//haskell_prebuilt_library:p" },
    .{ "system_haskell_toolchain", "toolchains//:haskell_system" },
};

/// The rules of the prelude's julia/, lua/ and matlab/ directories, and the worker_tool of its js/.
const julia_lua_matlab_js_rules = [_]kit.Rule{
    .{ "cxx_lua_extension", "root//cxx_lua_extension:e" },
    .{ "julia_binary", "root//julia_binary:b" },
    .{ "julia_jll_library", "root//julia_jll_library:j" },
    .{ "julia_library", "root//julia_library:l" },
    .{ "julia_test", "root//julia_test:t" },
    .{ "lua_binary", "root//lua_binary:b" },
    .{ "lua_library", "root//lua_library:l" },
    .{ "matlab_program", "root//matlab_program:m" },
    .{ "worker_tool", "root//worker_tool:w" },
};

/// The rules of the prelude's js/ directory that read the settings of `config//` and `fbsource//` the defaults of their attributes select
/// on, over the Apple project (testdata/apple_project), whose cells `config` and `fbsource` hold them.
const js_rules = [_]kit.Rule{
    .{ "js_bundle", "root//js_bundle:b" },
    .{ "js_bundle_genrule", "root//js_bundle_genrule:g" },
    .{ "js_library", "root//js_library:l" },
};

/// The rules of the prelude's ocaml/ directory, and the system_ocaml_toolchain of its toolchains/.
const ocaml_rules = [_]kit.Rule{
    .{ "ocaml_binary", "root//ocaml_binary:b" },
    .{ "ocaml_library", "root//ocaml_library:l" },
    .{ "ocaml_object", "root//ocaml_object:o" },
    .{ "ocaml_shared", "root//ocaml_shared:s" },
    .{ "prebuilt_ocaml_library", "root//prebuilt_ocaml_library:p" },
    .{ "system_ocaml_toolchain", "toolchains//:ocaml" },
};

/// The rules of the prelude's user/ directory (user/all.bzl).
const user_rules = [_]kit.Rule{
    .{ "android_emulators", "root//android_emulators:e" },
    .{ "cxx_headers_bundle", "root//cxx_headers_bundle:b" },
    .{ "cxx_toolchain_override", "root//cxx_toolchain_override:t" },
    .{ "extract_archive", "root//extract_archive:e" },
    .{ "link_group_map", "root//link_group_map:m" },
    .{ "write_file", "root//write_file:w" },
    .{ "xcode_files", "root//xcode_files:x" },
};

/// The rules of the prelude's toolchains/ directory that no other group's fixture calls.
const toolchains_rules = [_]kit.Rule{
    .{ "android_hack_alias", "root//android_hack_alias:t" },
    .{ "conan_generate", "root//conan_generate:g" },
    .{ "conan_init", "root//conan_init:i" },
    .{ "conan_lock", "root//conan_lock:l" },
    .{ "conan_package", "root//conan_package:p" },
    .{ "conan_profile", "root//conan_profile:p" },
    .{ "conan_update", "root//conan_update:u" },
    .{ "cxx_tools_info_toolchain", "root//cxx_tools_info_toolchain:t" },
    .{ "cxx_zig_toolchain", "root//cxx_zig_toolchain:t" },
    .{ "find_msvc_tools", "root//find_msvc_tools:t" },
    .{ "lock_generate", "root//lock_generate:g" },
    .{ "no_toolchain", "root//no_toolchain:t" },
    .{ "path_clang_tools", "root//path_clang_tools:t" },
    .{ "remote_worker", "root//remote_worker:w" },
    .{ "system_conan_toolchain", "toolchains//:conan_system" },
    .{ "system_cxx_toolchain", "root//system_cxx_toolchain:t" },
    .{ "system_java_lib", "root//system_java_lib:l" },
    .{ "system_java_tool", "root//system_java_tool:t" },
    .{ "system_python_bootstrap_toolchain", "root//system_python_bootstrap_toolchain:t" },
    .{ "system_python_wheel_toolchain", "root//system_python_wheel_toolchain:t" },
    .{ "worker", "root//worker:w" },
    .{ "zig_distribution", "root//zig_distribution:d" },
};

/// The rules of the prelude's directories no language owns: configurations/, git/, platforms/, os_lookup/, cfg/, target_stats/,
/// transitions/, utils/, and the files at the prelude's root.
const other_rules = [_]kit.Rule{
    .{ "buckconfig_backed_modifiers", "root//buckconfig_backed_modifiers:b" },
    .{ "conditional_modifier", "root//conditional_modifier:m" },
    .{ "config_setting", "root//config_setting:s" },
    .{ "configuration_alias", "root//configuration_alias:a" },
    .{ "configured_alias", "root//configured_alias:a" },
    .{ "constraint", "root//constraint:c" },
    .{ "constraint_setting", "root//constraint_setting:s" },
    .{ "constraint_value", "root//constraint_value:v" },
    .{ "exec_platform_marker_constraint", "root//exec_platform_marker_constraint:m" },
    .{ "execution_platform", "root//execution_platform:e" },
    .{ "export_exe", "root//export_exe:e" },
    .{ "git_fetch", "root//git_fetch:g" },
    .{ "git_fetch (an OS-selected git)", "root//git_fetch_os:g" },
    .{ "modify_constraints_transition", "root//modify_constraints_transition:t" },
    .{ "none_rule", "root//none_rule:n" },
    .{ "os_lookup", "root//os_lookup:o" },
    .{ "platform", "root//platform:p" },
    .{ "source_listing", "root//source_listing:source_listing" },
    .{ "target_stats_tools", "root//target_stats_tools:t" },
    .{ "toolchain_alias", "root//toolchain_alias:a" },
};

/// Every rule the exclusions file is for.
const all_rules = csharp_rules ++ erlang_rules ++ haskell_rules ++ js_rules ++ julia_lua_matlab_js_rules ++ ocaml_rules ++ user_rules ++ toolchains_rules ++ other_rules;

/// The comparison of `rules` (some of `all_rules`), with the project and Buck2's listing of it.
fn compareGroup(rules: []const kit.Rule) !void {
    try compareGroupIn(rules, "project", "buck2_langs_actions.txt");
}

/// The comparison of `rules` (some of `all_rules`), with the project `dir` and Buck2's listing of it, `listed`.
fn compareGroupIn(rules: []const kit.Rule, dir: []const u8, listed: []const u8) !void {
    // One project for the group: each target is analysed once for each platform, a dependency shared by two rules once. The log names each
    // rule, MATCH, excluded or DIFFERS, then `matching N/M`.
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.initProject(a, dir, listed);
    defer u.deinit();
    try t.expectEqual(@as(usize, 0), try kit.compareRules(a, &u, rules, &all_rules, "langs_excluded.txt"));
}

test "aquery: each C# rule of the fixture gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try compareGroup(&csharp_rules);
}

test "aquery: each Erlang rule of the fixture gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try compareGroup(&erlang_rules);
}

test "aquery: each Haskell rule of the fixture gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try compareGroup(&haskell_rules);
}

test "aquery: each JavaScript rule of the Apple fixture project gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try compareGroupIn(&js_rules, "apple_project", "buck2_js_actions.txt");
}

test "aquery: each Julia, Lua, MATLAB and JavaScript rule of the fixture gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try compareGroup(&julia_lua_matlab_js_rules);
}

test "aquery: each OCaml rule of the fixture gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try compareGroup(&ocaml_rules);
}

test "aquery: each rule of the prelude's user/ directory gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try compareGroup(&user_rules);
}

test "aquery: each rule of the prelude's toolchains/ directory gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try compareGroup(&toolchains_rules);
}

test "aquery: each rule of the prelude's configurations/, git/, platforms/ and other directories gives the actions Buck2 gives it, for linux x86_64 and macos arm64, unless excluded with its reason" {
    try compareGroup(&other_rules);
}

test "aquery: a rule of each group called without a required attribute fails its package with Buck2's text" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.initProject(a, "project", "buck2_langs_actions.txt");
    defer u.deinit();
    // The package, and the line Buck2 prints for it.
    const cases = [_][2][]const u8{
        .{ "conan_missing", "Missing named-only parameter `conanfile` for call to `conan_lock`" },
        .{ "constraint_missing", "Missing named-only parameter `values` for call to `constraint`" },
        .{ "csharp_missing", "Missing named-only parameter `framework_ver` for call to `csharp_library`" },
        .{ "erlang_missing", "Missing named-only parameter `deps` for call to `erlang_escript`" },
        .{ "haskell_missing", "Missing named-only parameter `db` for call to `haskell_prebuilt_library`" },
        .{ "lua_missing", "Missing named-only parameter `name` for call to `lua_library`" },
        .{ "ocaml_missing", "Missing named-only parameter `name` for call to `ocaml_binary`" },
        .{ "user_missing", "Missing named-only parameter `out` for call to `write_file`" },
    };
    for (cases) |c| {
        const pattern = try std.mem.concat(a, u8, &.{ "root//", c[0], ":" });
        const want = kit.missingLine(u.buck2.failure(pattern) orelse return error.NoBuck2Failure) orelse return error.NoMissingLine;
        const message = (try u.p.packageFailure(c[0])) orelse return error.PackageLoaded;
        std.debug.print("\nBuck2: {s}\nengine: {s}\n", .{ want, message });
        try t.expectEqualStrings(c[1], want);
        try t.expectEqualStrings(want, kit.missingLine(message) orelse return error.NoMissingLine);
    }
}

/// The actions of `target` for `platform` in the engine, or the test fails with the analysis's message printed.
fn engineActions(a: Allocator, u: *Upstream, target: []const u8, platform: []const u8) !kit.Engine {
    var failed: []const u8 = "";
    return (try u.engine(a, target, platform, &failed)) orelse {
        std.debug.print("{s}\n", .{failed});
        return error.AnalysisFailed;
    };
}

test "aquery: the C#, Erlang, Haskell, OCaml, worker tool, C/C++ toolchain override, Conan and git_fetch targets analysed for linux x86_64 and for macos arm64 take the flag each platform selects, as Buck2's do" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.initProject(a, "project", "buck2_langs_actions.txt");
    defer u.deinit();
    // The target, the flag its linux x86_64 actions hold, the flag its macos arm64 actions hold.
    const targets = [_][3][]const u8{
        .{ "root//conan_init:i", "--conan-linux", "--conan-macos" },
        .{ "root//csharp_library:l", "--csharp-linux", "--csharp-macos" },
        .{ "root//cxx_toolchain_override:t", "--user-linux", "--user-macos" },
        .{ "root//erlang_escript:e", "--erlang-linux", "--erlang-macos" },
        .{ "root//git_fetch_os:g", "--git-linux", "--git-macos" },
        .{ "root//haskell_library:l", "--haskell-linux", "--haskell-macos" },
        .{ "root//ocaml_library:l", "--ocaml-linux", "--ocaml-macos" },
        .{ "root//worker_tool:w", "--worker-linux", "--worker-macos" },
    };
    for (targets) |c| {
        for ([_][3][]const u8{ .{ linux, c[1], c[2] }, .{ macos, c[2], c[1] } }) |p| {
            const got = try engineActions(a, &u, c[0], p[0]);
            const engine_text = try kit.allValues(a, got.actions);
            const buck2_text = try kit.allValues(a, (u.buck2.find(c[0], p[0]) orelse return error.NoBuck2Target).actions);
            for ([_][]const u8{ engine_text, buck2_text }) |text| {
                try t.expect(std.mem.indexOf(u8, text, p[1]) != null);
                try t.expect(std.mem.indexOf(u8, text, p[2]) == null);
            }
        }
    }
}

test "aquery: the engine's Haskell, OCaml, C#, Erlang and Conan actions with two of their flags in the other order no longer match Buck2's, and each difference names the action" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var u: Upstream = undefined;
    try u.initProject(a, "project", "buck2_langs_actions.txt");
    defer u.deinit();
    for ([_][]const u8{ "root//haskell_library:l", "root//ocaml_library:l", "root//csharp_library:l", "root//erlang_escript:e", "root//conan_init:i" }) |target| {
        const want = u.buck2.find(target, linux) orelse return error.NoBuck2Target;
        const want_dir = (try listing.targetDir(a, want.label, .buck2)).?;
        const got = try engineActions(a, &u, target, linux);
        // The defect: `--second-flag` before `--first-flag`, in every value that holds them.
        const changed = try a.alloc(listing.Action, got.actions.len);
        var touched: usize = 0;
        for (got.actions, changed) |x, *y| {
            const attrs = try a.alloc(listing.Attr, x.attrs.len);
            for (x.attrs, attrs) |at, *b| {
                b.* = .{ .name = at.name, .value = try kit.swapped(a, at.value, "--first-flag", "--second-flag") };
                touched += @intFromBool(b.value.ptr != at.value.ptr);
            }
            y.* = .{ .attrs = attrs, .outputs = x.outputs };
        }
        try t.expect(touched != 0);
        const before = try listing.compare(a, want.actions, want_dir, got.actions, got.dir);
        try t.expectEqual(@as(usize, 0), before.len);
        const after = try listing.compare(a, want.actions, want_dir, changed, got.dir);
        std.debug.print("\n{s}:\n", .{target});
        for (after) |l| std.debug.print("{s}\n", .{l});
        // Each value the defect changed is one more difference, and each names its action and holds the flags in the changed order.
        try t.expectEqual(before.len + touched, after.len);
        var named: usize = 0;
        for (after) |l| named += @intFromBool(std.mem.startsWith(u8, l, "action ") and holdsInOrder(l, "--second-flag", "--first-flag"));
        try t.expectEqual(touched, named);
    }
}

/// Whether `text` holds `x`, and `y` after it.
fn holdsInOrder(text: []const u8, x: []const u8, y: []const u8) bool {
    const i = std.mem.indexOf(u8, text, x) orelse return false;
    return std.mem.indexOfPos(u8, text, i + x.len, y) != null;
}
