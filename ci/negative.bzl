"""The known defects of ci/negative must stay red (and the Mojo gate, `gate_problems`, below): what the check holds them to (ci/negative.bxl, and ci/completeness.bxl, which the public CI runs).

A wildcard build skips the fixture (it is compatible only with the platform it breaks on), so nothing else notices if it turns green. `negative_problems`
analyses it on that platform and reports every way it is not red for the reason it carries. The control (`v3_test_with_isa_property`: the same test run with
the one line the fixture leaves out) must analyse on the same platform, so the fixture is known to be red for that line and not for some other reason.
Make the fixture valid (give it `exec_compatible_with = test_exec_compatible_with()`) and the check reports "analysed"; break the control and it reports the
control's own error. ci/negative_check.zig holds the wiring of this file to the fixtures, in //ci:all.
"""

load("//examples/mojo/sys_app:buildrules.mojo.lock.bzl", SYS_APP_GRAPH = "GRAPH")
load("//examples/mojo/ws:buildrules.mojo.lock.bzl", WS_GRAPH = "GRAPH")
load("//rules/mopm:pins.bzl", "MOPM_DEFAULT", "vname")
load("//rules/blackbox:checks.bzl", "VM_PROPERTIES_KEY", "vm_compatible")
load("//rules/rust:pins.bzl", "RUST_DEFAULT", "RUST_OLDEST", rust_vname = "vname")
load(":native_library.bzl", "native_library_problems", "native_link_cfg_problems")
load(":native_macos.bzl", "native_macos_problems")
load(":system_libs.bzl", "system_libs_problems")
load(":build_setting.bzl", "setting_problems")
load(":cli_rows.bzl", "rows_of_part", "slow_labels")
load(":docs_site.bzl", "docs_site_problems")
load(":isa_default.bzl", "isa_default_problems")
load(":mojo_target_cpu.bzl", "target_cpu_problems")
load(":mojo_versions.bzl", "versions_problems")
load(":release_ungated.bzl", "release_ungated_problems")
load(":subdirs.bzl", "subdir_problems", UNSUPPORTED_SUBDIR_PLATFORM = "UNSUPPORTED", UNSUPPORTED_SUBDIR_PLATFORMS = "UNSUPPORTED_PLATFORMS")
load("//examples/mojo/member_native:buildrules.mojo.lock.bzl", MEMBER_NATIVE_GRAPH = "GRAPH")
load("//examples/mojo/member_native/cshim:buildrules.mojo.lock.bzl", CSHIM_GRAPH = "GRAPH")
load("//examples/mojo/shared_native:buildrules.mojo.lock.bzl", SHARED_NATIVE_GRAPH = "GRAPH")

PLATFORM = "buildrules//platforms:linux_x86_64_v3"
FIXTURE = "//ci/negative:v3_test_without_isa_property"
CONTROL = "//ci/negative:v3_test_with_isa_property"

# What the rule says when a test built for x86-64-v3 is given an execution platform that lacks it (rules/rust/test_run.bzl).
REASON = "built for ISA x86-64-v3 but its execution platform reports ISA="

# More fixtures that must stay red, each for the reason it carries: (label, platform it is analysed on, text the failure must hold). The ci/negative ones are
# compatible only with the platform they are analysed on (so a wildcard build skips them, and ci/all.bzl lists them in EXCLUDED); ci/negative_check.zig holds the names
# to ci/negative/BUCK and ci/all.bzl. The reasons are Buck2's own words for a dependency of the wrong kind, and the rules' for the rest (rules/zig/checks.bzl,
# rules/coverage/checks.bzl, rules/mojo/unit.bzl).
CASES = [
    ("//ci/negative:zig_exe_with_a_dep_of_the_wrong_kind", PLATFORM, "Attribute requires a dep that provides `ZigModuleInfo`"),
    ("//ci/negative:cxx_library_gated_by_the_wrong_kind", PLATFORM, "Attribute requires a dep that provides `ValidationInfo`"),
    ("//ci/negative:npm_tarball_with_a_dep_of_the_wrong_kind", PLATFORM, "Attribute requires a dep that provides `NpmPackageInfo`"),
    ("//ci/negative:zig_coverage_of_no_test", PLATFORM, "test_targets is empty: a package with no test has no coverage to measure"),
    ("//ci/negative:postgres_on_a_library_unit", PLATFORM, ":postgres_on_a_library_unit: postgres_url_env is for a unit in mode test (the run of a test), not mode build"),
    ("//ci/negative:cross_exe_with_other_tests", PLATFORM, "waits for the unit tests"),
    ("//ci/negative:mojo_instrumented_link_without_a_native_the_unit_links", PLATFORM, "the unit links the native library libbase_sys.a and the instrumented link of its branch coverage is not given it"),
    ("//ci/negative:mojo_instrumented_link_with_a_needed_archive_before_its_user", PLATFORM, "libbase_sys.a is linked before libprobe_sys.a, which needs it"),
    ("//ci/negative:native_library_stating_no_cxx_runtime_for_cxx_sources", PLATFORM, "cxx_runtime = False but the sources include C++"),
    # A link of an archive with C++ sources whose `link` (mopm's field) lacks `c++` is refused, in the unit of a test, in the instrumented link of its branch coverage and in the `:conda`
    # of the package that ships it (rules/native/link.bzl, `check_cxx_link`).
    ("//ci/negative:mojo_unit_linking_a_cxx_archive_without_cxx_in_its_link", PLATFORM, "links a native library with C++ sources, and the link of the unit is []: `c++` must be in it"),
    ("//ci/negative:mojo_instrumented_link_of_a_cxx_archive_without_cxx_in_its_link", PLATFORM, "links a native library with C++ sources, and the link of the unit is []: `c++` must be in it"),
    ("//ci/negative:mojo_conda_of_a_cxx_archive_without_cxx_in_its_link", PLATFORM, "links a native library with C++ sources, and the link of the unit is []: `c++` must be in it"),
    # The unit of a test given no CPU is refused: `mojo build` without `--target-cpu` compiles for the CPU of the worker (rules/mojo/unit.bzl, `check_target_cpu`).
    ("//ci/negative:mojo_unit_of_a_test_without_a_target_cpu", PLATFORM, "a test compile must name its CPU once, as `--target-cpu <cpu>`, and is given []"),
    # A program of `[targets] bins` whose path leaves the package's directory is refused by the `:conda` that would stage it (rules/mojo/pack.bzl, `workspace_tree`).
    ("//ci/negative:mojo_conda_of_a_program_leaving_the_package", PLATFORM, "mojo_conda: the program ../elsewhere/hello.mojo of the package at examples/mojo/registry/conda_bins leaves the package directory"),
    ("//ci/negative:mojo_test_run_with_a_zero_hang_limit", PLATFORM, "test_hang_limit_s 0 is not a positive whole number of seconds"),
    # A path written in a BUCK file that leaves the archive (absolute, or with a .. component) is refused at analysis, whatever it is (rules/cxx/checks.bzl).
    ("//ci/faulty:archive_files_of_a_dot_dot_file", "buildrules//platforms:linux_x86_64", "file sub/../ok.c is not a path inside the archive: a path may not be absolute or hold a .. component"),
    ("//ci/faulty:archive_files_of_an_absolute_file", "buildrules//platforms:linux_x86_64", "file /etc/hostname is not a path inside the archive: a path may not be absolute or hold a .. component"),
    ("//ci/faulty:archive_files_of_a_dot_dot_template_source", "buildrules//platforms:linux_x86_64", "template source sub/../ok.c is not a path inside the archive: a path may not be absolute or hold a .. component"),
    ("//ci/faulty:archive_files_of_a_dot_dot_strip_prefix", "buildrules//platforms:linux_x86_64", "strip_prefix sub/../pkg is not a path inside the archive: a path may not be absolute or hold a .. component"),
    # doc_examples (rules/docs/defs.bzl) lists files of the tree its run tests: a target with none, and one given a file a rule makes, are refused at analysis.
    ("//rules/docs/tests:doc_examples_with_no_srcs", "buildrules//platforms:linux_x86_64", "rules/docs/tests:doc_examples_with_no_srcs: srcs is empty: a doc_examples target lists the example files its run tests"),
    ("//rules/docs/tests:doc_examples_of_a_made_file", "buildrules//platforms:linux_x86_64", "is made by a rule, not a file of the tree: doc_examples lists the files of the tree its run tests"),
    # A package that lists sources in coverage_unmeasured.txt but makes no coverage (no test here): refused at analysis naming the file, never ignored (rules/mojo/unit.bzl).
    ("//examples/mojo/registry/cnative:coverage", "buildrules//platforms:linux_x86_64", "coverage_unmeasured.txt exists but this package has no library or no test"),
    ("//examples/mojo/registry/probe_sys:coverage", "buildrules//platforms:linux_x86_64", "this package has no test, so there is no coverage to measure"),
    ("//examples/mojo/registry/probe_sys/base_sys:coverage", "buildrules//platforms:linux_x86_64", "this package has no test, so there is no coverage to measure"),
    # A platform that asks for a Mojo version the table of a package has no graph for: refused by the package's :check, naming the package, the version and the fix
    # (rules/mojo/versions.bzl, `unsupported_mojo`). The package has the graph of 1.0.0 alone; on the platform without the constraint it builds as before (//ci:all).
    ("//examples/mojo/subdirs:lib_ungated", "buildrules//platforms:linux_x86_64_mojo_1_2_0", "examples/mojo/subdirs:check: the target platform asks for Mojo 1.2.0 and buildrules.mojo.lock.bzl holds unit graphs for Mojo 1.0.0 only. List 1.2.0 in `mojo = [...]` of the package's mopm.toml, run `mopm lock`, then `buildrules mojo sync`"),
    # A chain a -> b -> c of one version at 1.1.0: refused by the :check of whichever package of the chain is analysed first (a's, or b's or c's through a's
    # dependencies), so the text held is the part every one of them says.
    ("//examples/mojo/sibfake/chain/a:lib", "buildrules//platforms:linux_x86_64_mojo_1_1_0", ":check: the target platform asks for Mojo 1.1.0 and buildrules.mojo.lock.bzl holds unit graphs for Mojo 1.0.0 only"),
    # A sibling whose table names another version of the library than the one next to it is (rules/mojo/unit.bzl, `check_closure_ids`).
    ("//examples/mojo/sibfake/stale:lib_ungated", "buildrules//platforms:linux_x86_64", "the graph imports chain_c as chain_c@0.2.0#mojo1.0.0/lib but the dependency target provides chain_c@0.1.0#mojo1.0.0/lib"),
    # A package with a graph per subdir, built for a platform that matches none of them (macOS on Intel): refused at analysis, and the message names the graphs it has
    # (ci/subdirs.bzl holds the platforms that are built from the graph of their subdir).
    ("//examples/mojo/subdirs:lib", UNSUPPORTED_SUBDIR_PLATFORM, "has no unit graph for this target platform. It holds graphs for linux-64, linux-aarch64, osx-arm64"),
    ("//examples/mojo/subdirs:conda", UNSUPPORTED_SUBDIR_PLATFORM, "has no unit graph for this target platform"),
    # An archive is unpacked only with its checks (rules/core/unpack.bzl): a `sha256` that is not 64 lower-case hex digits and a `max_output` that is not positive are refused
    # at analysis, naming the target.
    ("//ci/faulty:zig_dist_of_a_short_sha256", "buildrules//platforms:linux_x86_64", "`sha256` must be the archive's 64 lower-case hex digits"),
    ("//ci/faulty:zig_dist_of_a_zero_max_output", "buildrules//platforms:linux_x86_64", "`max_output` must be a positive number of decompressed bytes"),
    # `build_script_files` is for the run of a build script alone (rules/rust/cargo_unit.bzl).
    ("//ci/faulty:build_script_files_of_a_test_unit", "buildrules//platforms:linux_x86_64", "build_script_files_of_a_test_unit__bin: build_script_files is for a unit in mode run-custom-build (the run of a build script), not mode test"),
    # A crate unit's extra source must be the file of the tree, at the path a `#[path]` or `include_str!` names, and not a copy (rules/rust/cargo_unit.bzl).
    ("//ci/faulty:build_script_run_with_a_rule_output_in_extra_srcs", "buildrules//platforms:linux_x86_64", "build_script_run_with_a_rule_output_in_extra_srcs: extra_srcs names hello_static, a copy made by a rule and not a file of the tree"),
    # `rust_binary(target_libc = "musl")` with a toolchain whose version pins no musl standard library (rules/rust/rust.bzl).
    ("//ci/faulty:musl_binary_with_a_toolchain_without_musl", "buildrules//platforms:linux_x86_64", "compiles for x86_64-unknown-linux-musl, and rustc " + RUST_DEFAULT + " has no musl standard library for x86_64: its row in rules/rust/pins.bzl has no `rust_std_musl` for x86_64"),
    ("//ci/faulty:rust_unit_with_a_copied_extra_source", "buildrules//platforms:linux_x86_64", "a copy made by a rule and not a file of the tree: a source or a build script reads it at its own path. Export it with `export_file("),
    # `:fmt` (rules/rust/fmt.bzl) refuses by name: a toolchain that pins no rustfmt, and a member or workspace whose rustfmt config it would not read as cargo fmt does.
    ("//ci/faulty:fmt_with_a_toolchain_without_rustfmt", "buildrules//platforms:linux_x86_64", "has no pinned rustfmt (a version pinned in buildrules-pins.toml pins none)"),
    ("//ci/faulty:fmt_refused_with_its_reason", "buildrules//platforms:linux_x86_64", "fmt_refused_with_its_reason: src/bin/rustfmt.toml is the rustfmt config of src/bin/tool.rs"),
    ("//ci/faulty:fmt_config_refused_with_its_reason", "buildrules//platforms:linux_x86_64", "fmt_config_refused_with_its_reason: crates/rustfmt.toml is the rustfmt config of the member crates/a"),
    # A crate unit in mode typecheck runs no clippy (rules/rust/cargo_unit.bzl): clippy's flags and `-D warnings` given to one are refused by name, not dropped.
    ("//ci/faulty:typecheck_given_clippy_settings", "buildrules//platforms:linux_x86_64", "typecheck_given_clippy_settings: lint_flags, deny_warnings, conf_dir configure clippy, which mode typecheck does not run; they are for mode lint"),
    # A member's `:coverage` on a platform that selects a Rust release without pinned llvm-tools (rules/rust/coverage.bzl): refused at analysis, naming that release.
    ("crates//crates/covdemo:coverage", "buildrules//platforms:linux_x86_64_rust_" + rust_vname(RUST_OLDEST), "coverage needs the llvm-tools component (llvm-profdata, llvm-cov) of the Rust release the member compiles with, and buildrules pins none for " + RUST_OLDEST + " (rules/rust/pins.bzl)"),
    # Coverage counters (rules/rust/cargo_unit.bzl, `coverage = True`) are for code a test runs on the target: a lint unit and a proc-macro given them are refused by name.
    ("//ci/faulty:coverage_of_a_lint", "buildrules//platforms:linux_x86_64", "coverage_of_a_lint: coverage is for a unit in mode build or test, not mode lint"),
    ("//ci/faulty:coverage_of_a_proc_macro", "buildrules//platforms:linux_x86_64", "coverage_of_a_proc_macro: coverage is for a unit that runs on the target; a build script or a proc-macro runs on the build host"),
] + [
    ("//examples/mojo/subdirs:lib", platform, "has no unit graph for this target platform. It holds graphs for linux-64, linux-aarch64, osx-arm64")
    for platform in UNSUPPORTED_SUBDIR_PLATFORMS
    if platform != UNSUPPORTED_SUBDIR_PLATFORM
]

def _analyse(ctx, label, platform = PLATFORM):
    node = ctx.configured_targets(label, target_platform = platform)
    return ctx.lazy.analysis(node).catch().resolve()

def negative_problems(ctx, part = "all"):
    """Every way the known defect is not red for its reason, or its control does not analyse: a list of strings, empty when all is as faulty. `part`
    is `all` or `without_cli`: the rows of FAULTY it holds (faulty_rows); the part `cli` is faulty_problems alone."""
    problems = []

    faulty = _analyse(ctx, FIXTURE)
    if faulty.is_ok():
        problems.append("{} analysed on {}: the known defect is no longer red".format(FIXTURE, PLATFORM))
    else:
        why = str(faulty.unwrap_err())
        if REASON not in why:
            problems.append("{} is red on {}, but not for the reason it carries (expected \"{}\"): {}".format(FIXTURE, PLATFORM, REASON, why))

    control = _analyse(ctx, CONTROL)
    if not control.is_ok():
        problems.append("{} (the control) does not analyse on {}: {}".format(CONTROL, PLATFORM, str(control.unwrap_err())))

    for label, platform, reason in CASES:
        got = _analyse(ctx, label, platform)
        if got.is_ok():
            problems.append("{} analysed on {}: the known defect is no longer red".format(label, platform))
        elif reason not in str(got.unwrap_err()):
            problems.append("{} is red on {}, but not for the reason it carries (expected \"{}\"): {}".format(label, platform, reason, str(got.unwrap_err())))
    problems += setting_problems(ctx)
    problems += target_cpu_problems(ctx)
    problems += isa_default_problems(ctx)
    problems += release_ungated_problems(ctx)
    return problems + subdir_problems(ctx) + versions_problems(ctx) + gate_problems(ctx) + faulty_problems(ctx, part) + coverage_red_problems(ctx) + coverage_floor_wiring_problems(ctx) + coverage_branch_wiring_problems(ctx) + native_link_problems(ctx) + native_macos_problems(ctx) + native_library_problems(ctx) + native_link_cfg_problems(ctx) + test_defines_problems(ctx) + hang_limit_problems(ctx) + system_libs_problems(ctx, GATE_PLATFORM) + unpack_problems(ctx) + docs_site_problems(ctx)

# Coverage fixtures that fail when their actions run, not at analysis (so CASES cannot hold them): built here, each must FAIL and say why. The partner
# that is green is //examples/mojo/reexport:coverage, built by //ci:mojo: the same package with a __init__.mojo that only re-exports.
COVERAGE_REDS = [
    ("//examples/mojo/reexport_unused:coverage", "is in no report: no test compiled it, or kcov could not open it"),
    ("//examples/mojo/coverage_floors:floor_above_the_coverage", "line coverage is 60.00% (3/5), below its floor 70.00%: coverage fell"),
    ("//examples/mojo/coverage_floors:branches_floor_above_the_coverage", "branch coverage is 50.00% (1/2), below its floor 60.00%: coverage fell"),
    ("//examples/mojo/coverage_floors:branches_floor_above_the_coverage", "examples/mojo/coverage_floors: branch not taken: examples/mojo/partial/src/partial/__init__.mojo:5:5: br 0/1 arm 0"),
    ("//examples/mojo/coverage_floors:floor_without_branches", "the tests record branches (1/2) and the floor file has no `branches` figure: add `branches 50.00`"),
    ("//examples/mojo/coverage_floors:branches_floor_on_no_decisions", "the floor file has a `branches` figure and the coverage has no branches to hold"),
    # A cargo member's coverage (rules/rust/coverage.bzl) under its floor. The figures are what llvm-cov reads of covdemo's tests: lines 18/21 and
    # branch arms 4/6 only when the integration test links the instrumented library and the binary it runs writes its profile. Its floor is the
    # 99% every package holds; the members held green at it are in //ci:crates.
    ("crates//crates/covdemo:coverage_floor", "line coverage is 85.71% (18/21), below its floor 99.00%: coverage fell"),
    ("crates//crates/covdemo:coverage_floor", "branch coverage is 66.66% (4/6), below its floor 99.00%: coverage fell"),
    ("crates//crates/covdemo:coverage_floor_without_branches", "the tests record branches (4/6) and the floor file has no `branches` figure: add `branches 66.66`"),
]

def coverage_red_problems(ctx):
    """Every way a coverage fixture is not red for its reason: a list of strings, empty when all is as faulty."""
    problems = []
    for label, reason in COVERAGE_REDS:
        built, failed = _built_with_why(ctx, label)
        if not failed:
            problems.append("{} built ({} artifact(s)): the known defect is no longer red".format(label, built))
        elif reason not in failed:
            problems.append("{} is red, but not for the reason it carries (expected \"{}\"): {}".format(label, reason, failed))
    return problems

# A package has a `:coverage_floor` exactly when it has a coverage_floor.txt beside its BUCK file (rules/mojo/defs.bzl): a package without one has the targets it
# had before floors existed. (package, whether it has a floor file)
COVERAGE_FLOOR_PACKAGES = [
    ("//examples/mojo/partial", True),
    ("//examples/mojo/reexport", True),
    ("//examples/mojo/testdata", True),
    ("//examples/mojo/test_defines", False),
    ("//examples/mojo/branch_shapes", True),
    ("//examples/mojo/reexport_unused", False),
    ("//examples/mojo/unmeasured", True),
    ("//examples/mojo/copy_of_base", False),
    ("//examples/mojo/sys_app", True),
    ("//examples/mojo/ws", False),
    ("//examples/mojo/ws/util", False),
    ("//examples/mojo/ws/util/base", False),
    # The cargo members (rules/rust/cargo.bzl): a floor file gives `:coverage_floor`, its absence none.
    ("crates//crates/covdemo", True),
    ("crates//crates/hook", True),
    ("crates//crates/linked", True),
    ("crates//crates/linkuser", True),
    ("crates//crates/macros", True),
    ("crates//crates/pgdemo", True),
    ("crates//crates/selfdev", True),
    ("crates//crates/stamped", True),
    ("crates//crates/zdemo", True),
    ("crates//crates/protos", False),
    ("gitcrates//crates/gdemo", True),
]

def coverage_floor_wiring_problems(ctx):
    """Every package that has (or lacks) a `:coverage_floor` against its coverage_floor.txt: a list of strings, empty when all agree."""
    problems = []
    q = ctx.uquery()
    for package, has_floor_file in COVERAGE_FLOOR_PACKAGES:
        names = [t.label.name for t in q.eval(package + ":")]
        if "coverage" not in names:
            problems.append("{} has no :coverage: the floor check has nothing to hold there".format(package))
        elif has_floor_file and "coverage_floor" not in names:
            problems.append("{} has a coverage_floor.txt and no :coverage_floor: its floor is read by nothing".format(package))
        elif not has_floor_file and "coverage_floor" in names:
            problems.append("{} has a :coverage_floor and no coverage_floor.txt: a package without a floor must be as it was".format(package))
    return problems

# A package whose tests run in the default layout has the five branch coverage actions of each test, and its `:coverage` waits for the last: also a package whose tests link native
# libraries (`ws`: a shared object; `sys_app`: two static archives; `member_native` and its `cshim`: an archive a member builds), because the instrumented link is given them as the ordinary link is (rules/mojo/defs.bzl,
# rules/coverage/branch/README.md). One whose tests run in the installed layout has them too (`installed`): its instrumented binary is run from the installed tree, so its `coverage.txt` has `branches` rows
# and its floor holds a `branches` figure. (package, the stem of its test, whether it is instrumented)
BRANCH_PACKAGES = [
    ("//examples/mojo/partial", "test_partial", True),
    ("//examples/mojo/reexport", "test_ops", True),
    ("//examples/mojo/copy_of_base", "test_base", True),
    ("//examples/mojo/ws/util", "test_util", True),
    ("//examples/mojo/ws/util/base", "test_base", True),
    ("//examples/mojo/testdata", "test_data_files", True),
    ("//examples/mojo/test_defines", "test_defines_on", True),
    ("//examples/mojo/branch_shapes", "test_branch_shapes", True),
    ("//examples/mojo/uncompiled", "test_doubled", True),
    ("//examples/mojo/uncompiled_lean", "test_doubled", True),
    ("//examples/mojo/uncompiled_gate", "test_entry", True),
    ("//examples/mojo/unmeasured", "test_unmeasured", True),
    ("//examples/mojo/sibfake/chain/a", "test_chain_a", True),
    ("//examples/mojo/sibfake/chain/b", "test_chain_b", True),
    ("//examples/mojo/sibfake/chain/c", "test_chain_c", True),
    ("//examples/mojo/generated/lib", "test_gen_lib", True),
    ("//examples/mojo/generated/user", "test_gen_user", True),
    ("//examples/mojo/sibfake/diamond/top", "test_dia_top", True),
    ("//examples/mojo/sibfake/diamond/left", "test_dia_left", True),
    ("//examples/mojo/sibfake/diamond/right", "test_dia_right", True),
    ("//examples/mojo/sibfake/diamond/bottom", "test_dia_bottom", True),
    ("//examples/mojo/ws", "test_app", True),
    ("//examples/mojo/sys_app", "test_sys_app", True),
    ("//examples/mojo/installed", "test_installed_layout", True),
    ("//examples/mojo/member_native", "test_cshim_user", True),
    ("//examples/mojo/member_native/cshim", "test_cshim", True),
    ("//examples/mojo/shared_native", "test_shared_native", True),
    ("//examples/mojo/load_native", "test_load_sqlite", True),
    ("//examples/mojo/load_native", "test_load_brotli", True),
]

# The packages whose tests link native libraries, with their committed graphs: what `__pgo` is held to (`native_link_problems`).
NATIVE_PACKAGES = [
    ("//examples/mojo/sys_app", "test_sys_app", SYS_APP_GRAPH),
    ("//examples/mojo/ws", "test_app", WS_GRAPH),
    ("//examples/mojo/member_native", "test_cshim_user", MEMBER_NATIVE_GRAPH),
    ("//examples/mojo/member_native/cshim", "test_cshim", CSHIM_GRAPH),
    # Two shared libraries the package provides: the test links `libsdk.so` and opens `libengine.so` itself, which is in `native_loads` and not on the link line.
    ("//examples/mojo/shared_native", "test_shared_native", SHARED_NATIVE_GRAPH),
]

def coverage_branch_wiring_problems(ctx):
    """Every example package against the branch coverage targets of its test: a list of strings, empty when all are there and `:coverage` waits for them."""
    problems = []
    q = ctx.uquery()
    for package, stem, instrumented in BRANCH_PACKAGES:
        names = [t.label.name for t in q.eval(package + ":")]
        mine = [stem + "__" + step for step in ["bc", "pgo", "profdata", "ir", "info"]]
        have = [n for n in mine if n in names]
        waits = (stem + "__info") in [t.label.name for t in q.eval("deps({}:coverage, 1)".format(package))]
        if instrumented and (len(have) != len(mine) or not waits):
            problems.append("{} has {} of the {} branch coverage targets of {} and its :coverage {} wait for {}__info: its branch figure is not made".format(package, len(have), len(mine), stem, "does" if waits else "does not", stem))
        elif not instrumented and (have or waits):
            problems.append("{} runs its tests in the installed layout and has branch coverage targets ({}): its tests are not instrumented, so it must have none".format(package, ", ".join(have) if have else stem + "__info is a dependency of :coverage"))
    return problems

def _test_natives(graph):
    """(soname list in the graph's order, soname -> what it needs, the sonames the test opens itself) of the test unit of a package's committed graph."""
    for u in graph["units"]:
        if u["kind"] == "test":
            return [n["soname"] for n in u["natives"]], {n["soname"]: n["needs"] for n in u["natives"] if n.get("needs")}, [n["soname"] for n in u["natives"] if n.get("mode") == "load"]
    return [], {}, []

def native_link_problems(ctx):
    """Every way the instrumented link of a package whose tests link native libraries is not given the graph's natives: a list of strings, empty when it is.
    `mojo_package` must hand `__pgo` the graph's list and each library's `needs` (the order check reads them), and the action must pass the libraries to
    `cov_branch link` as `--native` flags in the graph's order, which is the order of the ordinary link. A library the test opens itself (`"mode": "load"`) is in
    `native_loads` and is not passed: the ordinary link leaves it off too."""
    problems = []
    for package, stem, graph in NATIVE_PACKAGES:
        label = "{}:{}__pgo".format(package, stem)
        want, want_needs, want_loads = _test_natives(graph)
        node = ctx.configured_targets(label, target_platform = GATE_PLATFORM)
        attrs = node.attrs_eager()
        got = list(attrs.native_sonames.value())
        if got != want:
            problems.append("{}: native_sonames is {}, the graph's natives of the test are {}".format(label, got, want))
        got_needs = {k: list(v) for k, v in attrs.native_needs.value().items()}
        if got_needs != want_needs:
            problems.append("{}: native_needs is {}, the graph's `needs` are {}: the order check has nothing to hold".format(label, got_needs, want_needs))
        got_loads = list(attrs.native_loads.value())
        if got_loads != want_loads:
            problems.append("{}: native_loads is {}, the libraries the graph's test opens itself are {}".format(label, got_loads, want_loads))
        emitted = []
        for action in ctx.aquery().all_actions(node):
            # The command prints as `[arg, arg, ...]`; an action that runs no command has none.
            if not hasattr(action.attrs, "cmd"):
                continue
            cmd = str(action.attrs.cmd).lstrip("[").rstrip("]").split(", ")
            emitted += [cmd[i + 1].split("/")[-1] for i in range(len(cmd) - 1) if cmd[i] == "--native"]
        linked = [s for s in want if s not in want_loads]
        if emitted != linked:
            problems.append("{}: the link action passes --native {} in this order, the graph's linked libraries in its order are {}".format(label, emitted, linked))
        if not want:
            problems.append("{}: the graph's test links no native library, so there is nothing to hold here".format(label))
    return problems

# `mojo_package(test_defines = ...)` (rules/mojo/test_data.bzl, docs/contract.md section 12.9): the defines are compiler arguments of the three builds of each test (its run,
# its kcov run and the bitcode of its branch run, so all three are the program that passed) and of nothing else. examples/mojo/test_defines gives three; its tests assert
# they are on and that its library, built without them, does not see them. Held here: the arguments are on those three, in the order of the names, and are not on the library
# of the package or on the tests of a package that gave none.
TEST_DEFINES_PACKAGE = "//examples/mojo/test_defines"
TEST_DEFINES_STEM = "test_defines_on"
TEST_DEFINES_ARGS = ["-D", "BR_TEST_FLAG=true", "-D", "BR_TEST_LEVEL=3", "-D", "BR_TEST_NAME=probe"]
TEST_DEFINES_ABSENT = ["//examples/mojo/test_defines:lib_ungated", "//examples/mojo/partial:lib_ungated", "//examples/mojo/partial:test_partial__bin", "//examples/mojo/partial:test_partial__cov_bin", "//examples/mojo/partial:test_partial__bc", "//examples/mojo/ws:bin_app_main", "//examples/mojo/ws/util:lib_ungated", "//examples/mojo/ws/util/base:lib_ungated"]

# A package that gives defines and also has a binary and members it depends on (`ws`): its tests carry the defines, so the absences above are not vacuous there.
TEST_DEFINES_WS_TEST = "//examples/mojo/ws:test_app__bin"
TEST_DEFINES_WS_ARGS = ["-D", "BR_WS_FLAG=true"]

def _build_args(ctx, label):
    node = ctx.configured_targets(label, target_platform = GATE_PLATFORM)
    return list(node.attrs_eager().build_args.value())

def test_defines_problems(ctx):
    """Every way `test_defines` is not the arguments of the test builds and only of them: a list of strings, empty when it is."""
    problems = []
    n = len(TEST_DEFINES_ARGS)
    for step in ["__bin", "__cov_bin", "__bc"]:
        label = "{}:{}{}".format(TEST_DEFINES_PACKAGE, TEST_DEFINES_STEM, step)
        got = _build_args(ctx, label)
        if not [i for i in range(len(got) - n + 1) if got[i:i + n] == TEST_DEFINES_ARGS]:
            problems.append("{}: build_args is {}, it must hold {} in this order: the test is not built with the defines the package gives it".format(label, got, TEST_DEFINES_ARGS))
    got = _build_args(ctx, TEST_DEFINES_WS_TEST)
    k = len(TEST_DEFINES_WS_ARGS)
    if not [i for i in range(len(got) - k + 1) if got[i:i + k] == TEST_DEFINES_WS_ARGS]:
        problems.append("{}: build_args is {}, it must hold {}: the package's binary is checked for absence next to a test that has them".format(TEST_DEFINES_WS_TEST, got, TEST_DEFINES_WS_ARGS))
    for label in TEST_DEFINES_ABSENT:
        got = _build_args(ctx, label)
        if "-D" in got:
            problems.append("{}: build_args is {}: a define reached a build that is not a test of a package that gives some".format(label, got))
    return problems

# The hang limit of a welded test run (rules/core/hang_limit.bzl, docs/contract.md section 12.8): every `mojo_test_run_rule` of the example packages carries
# `--hang-limit-s 1800` and `--hang-label <its own label>` on the action that writes its marker, and a package that says another limit
# (`test_hang_limit_s = {...}` of examples/mojo/test_defines) has that one on its test and the default on nothing it did not name. The fixture of ci/faulty has its own
# (1 s). A test run without the options would run unbounded; one with another number would hide a test that is meant to be long or a limit that was lowered.
HANG_LIMIT_DEFAULT = "1800"
HANG_LIMIT_OVERRIDES = {
    "//examples/mojo/test_defines:test_defines_on": "2400",
}
HANG_LIMIT_FIXTURES = {
    "//ci/faulty:mojo_test_that_hangs": "1",
    # A run declared directly, with no limit said: the attribute's own default (rules/mojo/unit.bzl), which `mojo_package` does not pass through here.
    "//ci/faulty:mojo_test_that_fails": "1800",
}

def _cmd_tokens(action):
    """The words of an action's command, quotes taken off: `[a, "b", c]` is `["a", "b", "c"]`. An action that runs no command has none."""
    if not hasattr(action.attrs, "cmd"):
        return []
    return [w.strip("\"") for w in str(action.attrs.cmd).lstrip("[").rstrip("]").split(", ")]

def _marker_commands(ctx, label):
    """The commands of the `check marker` actions of the target `label` on GATE_PLATFORM, each as its words."""
    node = ctx.configured_targets(label, target_platform = GATE_PLATFORM)
    return [t for t in [_cmd_tokens(a) for a in ctx.aquery().all_actions(node)] if "marker" in t]

def hang_limit_problems(ctx):
    """Every way a welded Mojo test run does not carry its hang limit on the action that writes its marker: a list of strings, empty when every one does."""
    problems = []
    q = ctx.uquery()
    runs = {}
    for package in GATE_PACKAGES + ["//examples/mojo/test_defines"]:
        for t in q.eval("kind('mojo_test_run_rule', {}:)".format(package)):
            runs[str(t.label)] = True
    if len(runs) < 10:
        problems.append("only {} welded Mojo test runs were found in the example packages, which a hang limit check cannot be held to".format(len(runs)))
    for label in sorted(runs.keys()) + sorted(HANG_LIMIT_FIXTURES.keys()):
        short = label.removeprefix("buildrules")
        want = HANG_LIMIT_FIXTURES.get(short, HANG_LIMIT_OVERRIDES.get(short, HANG_LIMIT_DEFAULT))
        commands = _marker_commands(ctx, label)
        if len(commands) != 1:
            problems.append("{}: {} actions write its marker (`check marker`), not 1".format(label, len(commands)))
            continue
        cmd = commands[0]
        flags = {cmd[i]: cmd[i + 1] for i in range(len(cmd) - 1) if cmd[i] in ["--hang-limit-s", "--hang-label"]}
        if flags.get("--hang-limit-s") != want:
            problems.append("{}: the action that writes its marker has --hang-limit-s {}, it must carry {}".format(label, flags.get("--hang-limit-s"), want))
        if not flags.get("--hang-label", "").endswith(label[1:]):
            problems.append("{}: the action that writes its marker has --hang-label {}, the verdict must name the test's own label".format(label, flags.get("--hang-label")))
    return problems

def _built_with_why(ctx, label):
    """(artifacts built, the failures of building `label` on GATE_PLATFORM as one string, empty when none)."""
    built = 0
    why = ""
    for _, result in ctx.build(label, target_platform = GATE_PLATFORM).items():
        ok = result.artifacts()
        bad = result.failures()
        built += len(list(ok)) if ok else 0
        for failure in (list(bad) if bad else []):
            why += str(failure)
    return built, why

# The gate of a Mojo library (docs/contract.md, 12.8): a library's public `.mojoc` exists only if every test of its package passed. Two things are held.
#
#   behaviour  //ci/mojo_gate:consumer_of_red (and consumer_of_red_first, the failing test listed first) reads a library that waits for a failing test run, and must FAIL to build; the same library behind
#              a passing run, //ci/mojo_gate:consumer_of_green, must build. The two are one rule (`mojo_gated_lib_rule`) and one consumer; they differ
#              by the failing test, so the red is that test's. They use a stand-in for the compiler, so this needs no Mojo toolchain.
#   wiring     the real packages' `:lib` (made by `mojo_package`) has every test run of its package among its dependencies, so the rule above is
#              what guards a real library and not only the fixture.
GATE_PLATFORM = "buildrules//platforms:linux_x86_64"
GATE_GREEN = "//ci/mojo_gate:consumer_of_green"
GATE_REDS = ["//ci/mojo_gate:consumer_of_red", "//ci/mojo_gate:consumer_of_red_first"]  # the failing test last, and first (every marker must be an input)
# The cross-package edge: a package's `:lib_ungated` reads its dependencies' gated `:lib`, never their `:lib_ungated` (which would bypass their tests).
GATE_EDGES = [
    ("//examples/mojo/ws", "//examples/mojo/ws/util"),
    ("//examples/mojo/ws/util", "//examples/mojo/ws/util/base"),
    ("//examples/mojo/sibfake/chain/a", "//examples/mojo/sibfake/chain/b"),
    ("//examples/mojo/sibfake/chain/b", "//examples/mojo/sibfake/chain/c"),
    ("//examples/mojo/generated/user", "//examples/mojo/generated/lib"),
    ("//examples/mojo/sibfake/diamond/top", "//examples/mojo/sibfake/diamond/left"),
    ("//examples/mojo/sibfake/diamond/top", "//examples/mojo/sibfake/diamond/right"),
    ("//examples/mojo/sibfake/diamond/left", "//examples/mojo/sibfake/diamond/bottom"),
    ("//examples/mojo/sibfake/diamond/right", "//examples/mojo/sibfake/diamond/bottom"),
]
GATE_PACKAGES = [
    "//examples/mojo/copy_of_base",
    "//examples/mojo/sibfake/chain/a",
    "//examples/mojo/sibfake/chain/b",
    "//examples/mojo/sibfake/chain/c",
    "//examples/mojo/generated/lib",
    "//examples/mojo/generated/user",
    "//examples/mojo/sibfake/diamond/top",
    "//examples/mojo/sibfake/diamond/left",
    "//examples/mojo/sibfake/diamond/right",
    "//examples/mojo/sibfake/diamond/bottom",
    "//examples/mojo/ws",
    "//examples/mojo/ws/util",
    "//examples/mojo/ws/util/base",
    "//examples/mojo/sys_app",
]

def _built(ctx, label):
    """(artifacts built, artifacts that failed) of building `label` on GATE_PLATFORM."""
    built = 0
    failed = 0
    for _, result in ctx.build(label, target_platform = GATE_PLATFORM).items():
        ok = result.artifacts()
        bad = result.failures()
        built += len(list(ok)) if ok else 0
        failed += len(list(bad)) if bad else 0
    return built, failed

def gate_problems(ctx):
    """Every way the Mojo gate is not held: a list of strings, empty when all is as faulty."""
    problems = []
    built, failed = _built(ctx, GATE_GREEN)
    if failed or not built:
        problems.append("{} (the library behind a passing test) must build, and it built {} artifact(s) and failed {}".format(GATE_GREEN, built, failed))
    for red in GATE_REDS:
        built, failed = _built(ctx, red)
        if not failed:
            problems.append("{} built ({} artifact(s)): a library behind a failing test is usable, the gate is gone".format(red, built))

    q = ctx.uquery()
    for package in GATE_PACKAGES:
        want = sorted([str(t.label) for t in q.eval("kind('mojo_test_run_rule', {}:)".format(package))])
        if not want:
            problems.append("{} has no test run: the gate check has nothing to hold there".format(package))
            continue
        lib = package + ":lib"
        have = [str(t.label) for t in q.eval("deps({})".format(lib))]
        for test in want:
            if test not in have:
                problems.append("{} does not wait for {}: a failing test would not stop the library".format(lib, test))
        ungated = [str(x.label) for x in q.eval("deps({}:lib_ungated)".format(package))]
        if [t for t in want if t in ungated]:
            problems.append("{}:lib_ungated waits for a test: the tests import it, so that is a cycle in waiting".format(package))
    for user, dep in GATE_EDGES:
        direct = [str(x.label).split("//", 1)[-1] for x in q.eval("deps({}:lib_ungated, 1)".format(user))]
        dep = dep[2:]
        if dep + ":lib" not in direct:
            problems.append("{}:lib_ungated does not depend on {}:lib: a dependent must read the gated library".format(user, dep))
        if dep + ":lib_ungated" in direct:
            problems.append("{}:lib_ungated depends on {}:lib_ungated: that bypasses the tests of {}".format(user, dep, dep))
    return problems

# The checks and markers of the rules (ci/faulty/BUCK): each rule runs `check` (rules/check) to compare, hash, copy or run a test, and writes its output
# only when that passed. For each rule, a bad input the action must refuse (the build is red), and a control, the same rule on a good input, that must
# build (so the refusal is for the input and not for something else). The Mojo test run has no control here: its stand-in program cannot pass,
# and the real runs are built by //ci:mojo.
#
# Each row is (target that must be refused, control or None, the text its refusal must hold). The text is what `check` says when it ran the right command
# and the check failed, so a command line `check` itself refuses (a wrong option, a missing program) does not satisfy it. `check marker` says
# `TEST FAILED: ` only after it started the test, and that is what the Mojo test run (which has no control) is held to.
FAULTY = [
    ("//ci/faulty:run_check_of_other_stdout", "//examples/hello:hello_runs", "run_check: expected output equal to 'not what it prints' but"),
    ("//ci/faulty:setting_at_of_the_package_setting", "//ci:build_setting_programs", "setting_at: expected output equal to 'runs-on machine, host owned' but"),
    ("//ci/faulty:c_check_of_other_stdout", "//ci/faulty:c_check_of_its_stdout", "c_check: expected output equal to 'not what it prints' but"),
    ("//ci/faulty:mojo_same_of_other_bytes", "//ci/mojo_gate:consumer_of_green", "differ at byte 1"),
    ("//ci/faulty:table_of_other_bytes", "//ci/faulty:table_in_sync", "STALE ci/faulty/empty.txt"),
    ("//ci/faulty:table_of_other_bytes_says_stale_only", "//ci/faulty:table_in_sync", "check digest: STALE TABLE ONLY: the files above changed since `buildrules sync` wrote the table"),
    ("//ci/faulty:rust_toolchain_of_other_version", "toolchains//:rust", "rust_toolchain: expected output starting with 'rustc 0.0.0 (' but"),
    ("//ci/faulty:fails", "//examples/hello:hello_lib_test", "this test fails by design"),
    ("//ci/faulty:static_program_for_glibc", "//examples/musl:hello_static", "rustc_launch: a static link (-static-pie, which rustc passes for -C target-feature=+crt-static) for the glibc target x86_64-linux-gnu.2.34 is refused"),
    ("//ci/faulty:binary_with_crt_static", "//examples/hello:hello", "rustc_launch: a static link (-static-pie, which rustc passes for -C target-feature=+crt-static) for the glibc target x86_64-linux-gnu.2.34 is refused"),
    # The graph of a library (rules/graph): the driver refuses an indexer that read a file which is not a declared input of the action, and says which. The indexer of the fixture
    # (ci/faulty/undeclared_indexer.zig) prints that it read ci/faulty/undeclared_input.txt and writes otherwise valid outputs. The control is the same module with the default indexer.
    ("//ci/faulty:graph_reads_undeclared[graph]", "//ci/faulty:graph_reads_declared[graph]", "graph_index: the indexer read ci/faulty/undeclared_input.txt, which is not a declared input of this action"),
    ("//ci/faulty:host_run_of_a_failing_test", "//ci/faulty:host_run_of_a_passing_test", "FailsByDesign"),
    # A `zig_exe` is a copy, made behind its tests, of the file `[ungated]` names (rules/zig/zig.bzl): red when a test of its own, or of a module it imports, fails. The
    # control is the same target's `[ungated]`, which waits for neither.
    ("//ci/faulty:zig_exe_behind_a_failing_test", "//ci/faulty:zig_exe_behind_a_failing_test[ungated]", "FailsByDesign"),
    ("//ci/faulty:zig_exe_importing_a_module_with_a_failing_test", "//ci/faulty:zig_exe_importing_a_module_with_a_failing_test[ungated]", "FailsByDesign"),
    # A `zig_test` whose `shards` spread two cases over two actions, the second case failing; and one with more actions than cases. The control passes.
    ("//ci/faulty:zig_test_shard_with_a_failing_case", "//ci/faulty:zig_test_shards_that_pass", "FailsByDesign"),
    ("//ci/faulty:zig_test_shard_with_no_case", "//ci/faulty:zig_test_shards_that_pass", "shard 3/3 holds no case: the file has 2"),
    # A `zig_test` whose `split` names a file with a failing case, which its src does not import (rules/zig/zig.bzl): red with that case's failure. The control
    # splits a file that imports the failing one, whose cases are not its own: green.
    ("//ci/faulty:zig_test_split_with_a_failing_file", "//ci/faulty:zig_test_split_beside_a_failing_import", "FailsByDesign"),
    ("//ci/faulty:pgdemo_row_without_postgres", "crates//crates/pgdemo:pgdemo-0.1.0_9ff37c4d80", "PGDEMO_URL names no Postgres server"),
    ("//ci/faulty:lib_behind_a_failing_test", "//examples/hello:hello_lib", "this test fails by design"),
    ("//ci/faulty:mojo_test_that_fails", None, "check marker: TEST FAILED: "),
    # A test that blocks forever (ci/faulty/hang.zig) under a hang limit of one second (`test_hang_limit_s = 1`): red, with the hang-limit verdict (docs/contract.md, section 12.8)
    # and the label of the test, and not a pass or a wait for the executor's own timeout. Only the verdict is held here, never how long the run took.
    ("//ci/faulty:mojo_test_that_hangs", None, "hang limit: buildrules//ci/faulty:mojo_test_that_hangs did not finish within 1 s and was stopped; a test never waits on time, so this means it hung (an event that never came)"),
    ("//ci/faulty:native_with_an_undefined_symbol", "//ci/faulty:native_good", "undefined symbol: faulty_missing_helper"),
    ("//ci/faulty:native_newer_than_the_floor", "//ci/faulty:native_good", "undefined symbol: arc4random"),
    ("//ci/faulty:native_with_debug_info", "//ci/faulty:native_good", "member debug_info.c.pic.o has 1 debug section(s), first .debug_faulty"),
    # A renamed library (`prefix`): a symbol the renaming header cannot reach is defined without the prefix, and a call it cannot reach is left to resolve to another copy.
    ("//ci/faulty:native_prefix_leaks_a_symbol", "//ci/faulty:native_prefix_good", "1 defined symbol(s) without the prefix faultyp: faulty_prefixed_fixed"),
    ("//ci/faulty:native_prefix_misses_a_reference", "//ci/faulty:native_prefix_good", "undefined reference to faulty_prefixed_target, a name the prefix header renames"),
    # A dependent of a `native_library` sees what its dependency exports (rules/native/defs.bzl): its header only through `deps`, a header of the dependency's dependency only
    # through `exported_deps`, and the include directory of an upstream tree only when the dependency exports it. The compile is what fails.
    ("//ci/faulty:nl_user_without_the_dependency", "//ci/faulty:nl_user", "'nl/lib.h' file not found"),
    ("//ci/faulty:nl_top_over_plain_deps", "//ci/faulty:nl_user", "'nl/lib.h' file not found"),
    ("//ci/faulty:nl_zlib_user_without_the_export", "//ci/faulty:nl_zlib_user", "'zlib.h' file not found"),
    ("//ci/faulty:nl_priv_user_including_it", "//ci/faulty:nl_priv_user", "'p/priv.h' file not found"),
    ("//ci/faulty:nl_prefix_leaks_a_symbol", "//ci/faulty:nl_prefix_good", "1 defined symbol(s) without the prefix faultyp: faulty_prefixed_fixed"),
    # The namespace a renamed library keeps is named by `prefix_cxx_namespaces`; without it the mangled name is a symbol without the prefix.
    ("//ci/faulty:native_prefix_namespace_unnamed", "//ci/faulty:native_prefix_namespace_good", "1 defined symbol(s) without the prefix faultyp: _ZN6snappy3fooEv"),
    # The data and the variables of a Mojo test (ci/mojo_data/BUCK): the stand-in test reads what is staged and says which of its expectations failed.
    # The control of each is the run that stages everything the probe expects.
    ("//ci/mojo_data:run_red_content", "//ci/mojo_data:run_green", "data_probe: greeting.txt holds other data"),
    ("//ci/mojo_data:run_red_env", "//ci/mojo_data:run_green", "data_probe: PROBE_MODE is lax, not strict"),
    ("//ci/mojo_data:run_red_no_program", "//ci/mojo_data:run_green", "data_probe: cannot start bin/hello: FileNotFound"),
    ("//ci/mojo_data:run_red_not_executable", "//ci/mojo_data:run_green", "data_probe: cannot start bin/hello: AccessDenied"),
    # The installed layout (`test_layout = "installed"`): the control is the run in which the probe finds everything where the layout puts it.
    ("//ci/mojo_data:run_red_installed_probe_in_default_layout", "//ci/mojo_data:run_green_installed", "is not in a bin/ directory"),
    ("//ci/mojo_data:run_red_default_probe_in_installed_layout", "//ci/mojo_data:run_green", "is not BUILDRULES_TEST_DATA"),
    ("//ci/mojo_data:run_red_installed_no_greeting", "//ci/mojo_data:run_green_installed", "data_probe: cannot read share/greeting.txt: FileNotFound"),
    ("//ci/mojo_data:run_red_installed_content", "//ci/mojo_data:run_green_installed", "data_probe: share/greeting.txt holds other data"),
    # The system libraries a Mojo test is given (ci/mojo_syslibs/BUCK): the stand-in test looks for library files in the directories of its library path after the compiler's.
    ("//ci/mojo_syslibs:run_red_no_system_libs", "//ci/mojo_syslibs:run_green", "system_probe: no directory after the compiler's lib on LD_LIBRARY_PATH holds libsqlite3.so.0"),
    ("//ci/mojo_syslibs:run_red_one_missing", "//ci/mojo_syslibs:run_green", "system_probe: no directory after the compiler's lib on LD_LIBRARY_PATH holds libz.so.1"),
    # The directories a gated library exports for the label that adopts its package: a library that exports none leaves the run without them.
    ("//ci/mojo_syslibs:run_red_via_lib_without", "//ci/mojo_syslibs:run_green_via_lib", "system_probe: no directory after the compiler's lib on LD_LIBRARY_PATH holds libsqlite3.so.0"),
    # archive_files never follows a symbolic link of an archive (ci/faulty/BUCK): a listed file that is a link to a path of the machine that unpacks it, or out of the unpacked tree,
    # or that lies behind a link to a directory, is refused with the file named. The controls are the same rule over an archive whose listed files are not links.
    ("//ci/faulty:archive_files_of_a_link_to_an_absolute_path", "//ci/faulty:archive_files_of_files_without_links", "archive_files: link.c is not staged: pkg/link.c in "),
    ("//ci/faulty:archive_files_of_a_link_out_of_the_tree", "//ci/faulty:archive_files_of_separate_files_without_links", "archive_files: link.c is not staged: pkg/link.c in "),
    ("//ci/faulty:archive_files_of_a_file_behind_a_link_to_a_directory", "//ci/faulty:archive_files_of_files_without_links", "archive_files: etc/hostname is not staged: pkg/etc in "),
    # A member hard linked to a path of the machine that unpacks it: on the farm's workers the unpack itself refuses (the kernel or the file system does), and that is what is held
    # here. The staging script refuses a listed file with a name outside the unpacked tree too (archive_files: ... hard link to a file outside it), for a host that lets the link be made.
    ("//ci/faulty:archive_files_of_a_hard_link_to_a_file_outside", "//ci/faulty:archive_files_of_files_without_links", "tar: can't create hardlink 'pkg/hl.c' to '/etc/hostname'"),
    # A link as a component of strip_prefix, in the middle of a path, and as the source of a template; and a path written in a BUCK file that leaves the archive.
    ("//ci/faulty:archive_files_with_no_link_count", "//ci/faulty:archive_files_of_files_without_links", "archive_files: copy.c is not staged: the number of names of the file in "),
    ("//ci/faulty:archive_files_with_a_word_for_the_link_count", "//ci/faulty:archive_files_of_files_without_links", "(stat printed 'unknown', which is not a count of up to nine digits)"),
    ("//ci/faulty:archive_files_with_a_link_count_too_long_to_compare", "//ci/faulty:archive_files_of_files_without_links", "(stat printed '99999999999999999999'"),
    ("//ci/faulty:archive_files_of_a_link_as_the_strip_prefix", "//ci/faulty:archive_files_of_the_files_behind_no_link_of_the_prefix", "archive_files: hostname is not staged: top in "),
    ("//ci/faulty:archive_files_of_a_file_behind_a_link_in_the_middle_of_its_path", "//ci/faulty:archive_files_of_the_files_beside_a_link_in_the_middle", "archive_files: a/mid/hostname is not staged: pkg/a/mid in "),
    ("//ci/faulty:archive_files_of_a_template_that_is_a_link", "//ci/faulty:archive_files_of_a_template_of_the_same_archive", "archive_files: tmpl.in is not staged: pkg/tmpl.in in "),
    # The checks of unpacking (rules/core/unpack.bzl): `zig_dist` given an archive its `unpack` must refuse, each the pinned zig 0.12.0 distribution with one thing wrong.
    # The control is //rules/pins:zig, the same rule with the pin's own values.
    ("//ci/faulty:zig_dist_of_other_bytes", "//rules/pins:zig", "the archive's sha256 is not the one given with --sha256"),
    ("//ci/faulty:zig_dist_over_its_max_output", "//rules/pins:zig", "the archive holds more decompressed bytes than --max-output allows"),
    ("//ci/faulty:zig_dist_of_a_corrupt_archive", "//rules/pins:zig", "the compressed data is corrupt"),
    # The doc_examples rules (rules/docs/defs.bzl, rules/docs/tests/BUCK): a file under an example root that no target lists fails with example-untested
    # at its line 1; an example whose run fails (a key the run refuses, an expected file that is not there, a program that exits 1) builds no marker.
    ("//rules/docs/tests:untested_file_fails_with_example-untested", "//rules/docs/tests:listed_file_passes", "rules/docs/tests/examples/farewell.conf:1:example-untested: no doc_examples target lists this file"),
    ("//rules/docs/tests:bad_key_in_example_file_turns_examples_red", "//rules/docs/tests:greet", "example_check: rules/docs/tests/refused/bad_key.conf:2: unknown key `nmae`"),
    ("//rules/docs/tests:absent_expected_file_fails", "//rules/docs/tests:greet", "example_check: rules/docs/tests/refused/no_expected.conf.expected: cannot read: FileNotFound"),
    ("//rules/docs/tests:marker_absent_when_run_fails", "//rules/docs/tests:greet", "check marker: TEST FAILED: "),
    # docs_site (rules/docs/defs.bzl, rules/docs/tests/fixture_faulty/BUCK): a block whose output differs, a dead link, a page in no section, a runner naming no
    # binding, a binding the build gives that docs.toml does not declare, and one docs.toml declares that the build does not give, each red at its line with its code
    # (a block that fails: `output differs`). The control of each is the same check of the green fixture. wrong_flag: README.md's block that runs
    # `buildrules check --help`, with the flag misspelt, is red with the exit status buildrules gives a wrong flag; its controls are README.md's block
    # target and this repository's site. The site written behind the checks (`:<name>`, `docsite render`) does not exist while one is red: the rows
    # failing_block_means_no_dist and failing_link_means_no_dist, the control the green fixture's site. mcp_false_fails_mcp_off: the MCP server of
    # the green fixture, whose docs.toml declares none, is red with mcp-off (`docsite mcp-flags` reads the docs.toml of the tree the action is
    # given, so the path in its line is that tree's); the control is the fixture's site. The MCP server of the repository's own site (docs/docs.toml
    # declares none either) is red the same way, its control that site. mcp_without_protos_fails and instructions_over_4kib_refused: a docs.toml
    # that declares `[api.mcp]` with no proto in `[api]`, and one whose instructions page is 4097 bytes, are refused by the manifest, whose report
    # the flags of the server wait for; the control is the green fixture with an MCP server, //rules/docs/tests/fixture_mcp:docs_mcp.
    # The reproducibility check (`docs_repro`, `:<name>_repro`) given docsite's variant with one defect each, the rows
    # map_order_dependence_turns_red, absolute_path_turns_red and clock_turns_red: red with the file the two renders differ in; the control the
    # same check given the variant with no defect. The API: a method with no comment that no allow file lists is red with `undocumented-new`
    # (:undocumented_new_api, and the site behind it, :undocumented_new), an allow file that lists a method with a comment with
    # `allowlist-stale` (:allowlist_stale_api), the control of both the green fixture's API pages (:docs_api, whose allow file lists exactly
    # its method with none), and an `[api.excluded]` key no proto declares with `excluded-unused` (:excluded_unused_manifest).
    # cli_without_reference: docs.toml names `[api] cli` and the call gives no `cli`, red with `cli-reference-missing` in the manifest and
    # in the site behind it; the control the green fixture's manifest and site, whose call gives `cli`.
    ("//:docs_mcp", "//:docs", "docs_mcp.tree/docs.toml has no `[api.mcp]`: the site declares no MCP server"),
    ("//rules/docs/tests/fixture:docs_mcp", "//rules/docs/tests/fixture:docs", "docs_mcp.tree/docs.toml has no `[api.mcp]`: the site declares no MCP server"),
    ("//rules/docs/tests/fixture_faulty:allowlist_stale_api", "//rules/docs/tests/fixture:docs_api", "protodoc: allowlist-stale: fixture.v1.Greeter.Hello: listed in rules/docs/tests/fixture_faulty/allowlist_stale/api_undocumented.txt but is not shown without a comment"),
    ("//rules/docs/tests/fixture_faulty:mcp_without_protos_fails_mcp", "//rules/docs/tests/fixture_mcp:docs_mcp", "rules/docs/tests/fixture_faulty/mcp_without_protos_fails/docs.toml:25:mcp-needs-api: `[api.mcp]` is there; an MCP server is made from `[api]` `protos` and `cli`, and docs.toml has not both"),
    ("//rules/docs/tests/fixture_faulty:instructions_over_4kib_refused_mcp", "//rules/docs/tests/fixture_mcp:docs_mcp", "rules/docs/tests/fixture_faulty/instructions_over_4kib_refused/docs.toml:28:mcp-instructions-long: `api.mcp.instructions` `rules/docs/tests/fixture_faulty/instructions_over_4kib_refused/instructions.md` is 4097 bytes; an MCP server's instructions are at most 4096"),
    ("//rules/docs/tests/fixture_faulty:cli_without_reference", "//rules/docs/tests/fixture:docs", "rules/docs/tests/fixture_faulty/cli_without_reference/docs.toml:22:cli-reference-missing: `api.cli` names `demo-cli`, and the build writes no command reference of it (`--cli-reference demo-cli`; docs_site's `cli`)"),
    ("//rules/docs/tests/fixture_faulty:cli_without_reference_manifest", "//rules/docs/tests/fixture:docs_manifest", "rules/docs/tests/fixture_faulty/cli_without_reference/docs.toml:22:cli-reference-missing: `api.cli` names `demo-cli`, and the build writes no command reference of it (`--cli-reference demo-cli`; docs_site's `cli`)"),
    ("//rules/docs/tests/fixture_faulty:dead_link", "//rules/docs/tests/fixture:docs", "rules/docs/tests/fixture_faulty/dead_link/index.md:3:link-dead: "),
    ("//rules/docs/tests/fixture_faulty:dead_link_links", "//rules/docs/tests/fixture:docs_links", "rules/docs/tests/fixture_faulty/dead_link/index.md:3:link-dead: "),
    ("//rules/docs/tests/fixture_faulty:excluded_unused_manifest", "//rules/docs/tests/fixture:docs_manifest", "rules/docs/tests/fixture_faulty/excluded_unused/docs.toml:21:excluded-unused: `api.excluded` names `Greeter/Gone`"),
    ("//rules/docs/tests/fixture_faulty:failing_block", "//rules/docs/tests/fixture:docs", "rules/docs/tests/fixture_faulty/failing_block/index.md:5: output differs"),
    ("//rules/docs/tests/fixture_faulty:failing_block_blocks_failing_block_index", "//rules/docs/tests/fixture:docs_blocks_docs_guide", "rules/docs/tests/fixture_faulty/failing_block/index.md:5: output differs"),
    ("//rules/docs/tests/fixture_faulty:missing_binding_manifest", "//rules/docs/tests/fixture:docs_manifest", "rules/docs/tests/fixture_faulty/missing_binding/docs.toml:17:binding-missing: the binding `greet` is not given to docblocks"),
    ("//rules/docs/tests/fixture_faulty:repro_absolute_path_turns_red", "//rules/docs/tests/fixture_faulty:repro_without_fault", "docs_repro: index.html: the two renders differ at byte "),
    ("//rules/docs/tests/fixture_faulty:repro_clock_turns_red", "//rules/docs/tests/fixture_faulty:repro_without_fault", "docs_repro: sitemap.xml: the two renders differ at byte "),
    ("//rules/docs/tests/fixture_faulty:repro_map_order_turns_red", "//rules/docs/tests/fixture_faulty:repro_without_fault", "docs_repro: files.txt: the two renders differ at byte "),
    ("//rules/docs/tests/fixture_faulty:unbound_runner_manifest", "//rules/docs/tests/fixture:docs_manifest", "rules/docs/tests/fixture_faulty/unbound_runner/docs.toml:15:runner-unbound: the runner of `sql` is `fixture-sq`"),
    ("//rules/docs/tests/fixture_faulty:undocumented_new", "//rules/docs/tests/fixture:docs", "protodoc: undocumented-new: fixture.v1.Greeter.Wave: no comment in the proto"),
    ("//rules/docs/tests/fixture_faulty:undocumented_new_api", "//rules/docs/tests/fixture:docs_api", "protodoc: undocumented-new: fixture.v1.Greeter.Wave: no comment in the proto"),
    ("//rules/docs/tests/fixture_faulty:unlisted_page_manifest", "//rules/docs/tests/fixture:docs_manifest", "rules/docs/tests/fixture_faulty/unlisted_page/extra.md:1:page-unlisted: "),
    ("//rules/docs/tests/fixture_faulty:unused_binding_manifest", "//rules/docs/tests/fixture:docs_manifest", "rules/docs/tests/fixture_faulty/unused_binding/docs.toml:1:binding-unused: `--bind greet=command` names no [[binding]]"),
    ("//rules/docs/tests/fixture_faulty:wrong_flag", "//:docs", "rules/docs/tests/fixture_faulty/wrong_flag/index.md:5: exit 2, expected 0"),
    ("//rules/docs/tests/fixture_faulty:wrong_flag_blocks_wrong_flag_index", "//:docs_blocks_README", "rules/docs/tests/fixture_faulty/wrong_flag/index.md:5: exit 2, expected 0"),
    # A commit stamp is an input of the build script's run (cargo_package's stamp_env and stamp_rustc_env, examples/crates/crates/stamped/BUCK): the same
    # units run without it find no `git`, say `unknown`, and the library's test refuses that. The control is the package's test, given the stamp.
    ("crates//crates/stamped:test_without_the_stamps", "crates//crates/stamped:test", "the commit is not the stamp given as an input"),
    # `:fmt` (rules/rust/fmt.bzl): the pinned rustfmt finds a file it would change, as a root, as a module reached only through `mod`, and as a file under
    # the config it is given (and not under its defaults); rustfmt names the file and the line (`Diff in <path>:<line>:`). The control is the same rule over a
    # file it leaves as it is.
    ("//ci/faulty:fmt_of_a_badly_formatted_file", "//ci/faulty:fmt_of_a_well_formatted_file", "ci/faulty/fmt/bad.rs:1:"),
    ("//ci/faulty:fmt_of_a_badly_formatted_module", "//ci/faulty:fmt_of_a_well_formatted_file", "ci/faulty/fmt/module/inner.rs:1:"),
    ("//ci/faulty:fmt_against_its_config", "//ci/faulty:fmt_of_a_well_formatted_file", "ci/faulty/fmt/good.rs:2:"),
    # `:typecheck` (rules/rust/cargo_unit.bzl, mode typecheck): the pinned rustc is red on a type error, in a library and in code only its test target
    # compiles, with rustc's own error. Clippy under `-D warnings` is red on the file whose type check is the control: the type check passes a clippy warning.
    ("//ci/faulty:typecheck_of_a_type_error", "//ci/faulty:typecheck_of_a_clippy_warning", "error[E0308]: mismatched types"),
    ("//ci/faulty:typecheck_of_a_type_error_in_its_tests", "//ci/faulty:typecheck_of_the_library_beside_a_type_error_in_its_tests", "cannot add `&str` to `u32`"),
    ("//ci/faulty:lint_of_a_clippy_warning", "//ci/faulty:typecheck_of_a_clippy_warning", "unneeded `return` statement"),
    # The check that the TypeScript site is gone (ci/no_ts_site_check.zig) given a TypeScript file under site/: red, naming the file.
    ("//ci/faulty:no_typescript_site_files_remain_with_a_ts_file_under_site", "//ci:no_typescript_site_files_remain", "RED: site/tools/build.ts: a file of the TypeScript site under site/, which was deleted"),
]

# Defects of a VM black-box test (rules/blackbox): a VM test is compatible only where a VM can be booked (`vm_booking_here`, the answer of `vm_booking_configured`, rules/blackbox/defs.bzl): in
# local mode, and on a farm that sets `[buildrules_re] vm_properties`. On a farm that books no VM it is incompatible, as its control is (//ci:all names
# the control only there, ci/BUCK `blackbox_vm_tests`), so the rows are held like those of FAULTY only where a VM can be booked; elsewhere they are not
# built, and the check says so and why.
FAULTY_WITH_VM_BOOKING = [
    # A VM black-box test (rules/blackbox) whose guest image's reference names another digest than its manifest's: its `check digest` is red.
    ("//ci/faulty:blackbox_vm_test_of_another_manifest", "//rules/blackbox/tests:toy_vm", "is e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855; expected 2bbaeab740ac27ca4939a2a6feb25b5f599fed42c2097068dec1e9b479aa9273"),
]

# Defects only a farm shows. An action of local mode runs in the checkout (docs/contract.md, section 14), where a file a unit does not declare is there to
# read anyway; on a farm an action has only its declared inputs. So a unit with a declared input left out is red on a farm and may be green in local mode.
# The rows are held like those of FAULTY when the mode is remote (the default); in local mode they are not built, and the check says so and why.
FAULTY_ON_A_FARM = [
    # A `#[path]` module outside the crate's directory is an input only through cargo_package's extra_srcs (examples/crates/crates/stamped/BUCK): the build
    # script compiled without it cannot read it. The control is the package's debug build, which compiles that script with it.
    ("crates//crates/stamped:script_without_its_outside_source", "crates//crates/stamped:debug", "couldn't read `examples/crates/crates/stamped/../../shared/stamp.rs`"),
    # A directory outside the package that a build script reads at run time (protox's import path ../../shared/proto, extra_srcs of crates/protos): the run
    # without it finds no import. The control is the package's debug build, whose run has it.
    ("crates//crates/protos:script_run_without_the_shared_protos", "crates//crates/protos:debug", "import 'common/v1/labels.proto' not found"),
]

def on_a_farm():
    """True when the actions run on a farm (`[buildrules_re] mode`, remote by default, rules/platforms.bzl), where an action has only its declared inputs."""
    return read_root_config("buildrules_re", "mode", "remote").strip() == "remote"

def vm_booking_here():
    """Whether a VM test is compatible in this configuration (rules/blackbox/defs.bzl, `vm_booking_configured`): in local mode, or with `[buildrules_re]
    vm_properties` set. Read here and not through `vm_booking_configured`, whose read of the worker property set BXL refuses; which set it is does not
    matter to the answer, only whether the mode has one."""
    return vm_compatible({} if on_a_farm() else None, read_root_config("buildrules_re", VM_PROPERTIES_KEY, None))

def farm_only_note():
    """What the check did not build, and why: the rows of FAULTY_ON_A_FARM in local mode, and those of FAULTY_WITH_VM_BOOKING where no VM can be booked;
    empty when it built every row."""
    note = "" if on_a_farm() else "; not built in local mode, which runs actions in the checkout where an undeclared file is readable: {}".format(", ".join([r[0] for r in FAULTY_ON_A_FARM]))
    if not vm_booking_here():
        note += "; not built on a farm that books no VM (`[buildrules_re] vm_properties` is unset), where a VM test is incompatible: {}".format(", ".join([r[0] for r in FAULTY_WITH_VM_BOOKING]))
    return note

# Every action that unpacks an archive is the pinned `unpack` given the archive's sha256 and size, its format and a limit on its decompressed bytes
# (rules/core/unpack.bzl). The rules are found by kind in the closure of what CI builds, their actions are read, and each must run the program pinned for the
# execution platform (rules/pins:unpack, a download: no rule builds it) with all four checks and a well formed value for each. The targets that must be among them
# are named, so a rule that stops unpacking this way (or stops being built) does not leave an empty list that passes.
UNPACK_KINDS = "zig_dist_rule|_mopm|rustfmt_dist"
UNPACK_CATEGORIES = ["zig_unpack", "mopm_unpack", "rustfmt_unpack"]
UNPACK_TARGETS = ["buildrules//rules/pins:zig", "buildrules//rules/pins:zig_next", "toolchains//:mopm_" + vname(MOPM_DEFAULT), "toolchains//:mojo_1_0_0_zig", "toolchains//:rustfmt_" + rust_vname(RUST_DEFAULT)]

# The pin `//rules/pins:unpack` resolves to on each platform that has one, and a platform that has none (macOS on Intel), which is refused with the platform named.
UNPACK_PLATFORMS = [
    ("buildrules//platforms:linux_x86_64", "bootstrap_unpack_linux_x86_64"),
    ("buildrules//platforms:linux_aarch64", "bootstrap_unpack_linux_aarch64"),
    ("buildrules//platforms:macos_aarch64", "bootstrap_unpack_macos_aarch64"),
]
UNPACK_REFUSED_PLATFORM = "buildrules//platforms:macos_x86_64"

def _flag_value(cmd, flag):
    for i in range(len(cmd) - 1):
        if cmd[i] == flag:
            return cmd[i + 1]
    return None

def unpack_problems(ctx):
    """Every way an unpacking action runs without the program pinned for its platform or without a check: a list of strings, empty when all hold."""
    problems = []
    nodes = ctx.cquery().eval("kind('{}', deps(//ci:all) + deps(//ci:mojo))".format(UNPACK_KINDS))
    found = {}
    for node in nodes:
        label = str(node.label).split(" ")[0]
        for act in ctx.aquery().all_actions([node]):
            if str(act.attrs.category) not in UNPACK_CATEGORIES:
                continue
            found[label] = True
            # The command is an opaque attribute that prints as `[arg, arg, ...]`.
            cmd = str(act.attrs.cmd).lstrip("[").rstrip("]").split(", ")
            if "bootstrap_unpack_" not in cmd[0]:
                problems.append("{}: the unpacking action runs {}, not the pinned download of `unpack` (rules/pins/bootstrap.bzl)".format(label, cmd[0]))
            sha = _flag_value(cmd, "--sha256")
            if sha == None or len(sha) != 64 or any([c not in "0123456789abcdef" for c in sha.elems()]):
                problems.append("{}: the unpacking action has no well formed --sha256: {}".format(label, sha))
            for flag in ["--size", "--max-output"]:
                value = _flag_value(cmd, flag)
                if value == None or not value.isdigit() or int(value) <= 0:
                    problems.append("{}: the unpacking action has no positive {}: {}".format(label, flag, value))
            if _flag_value(cmd, "--format") not in ["tar", "tar.gz", "tar.xz", "zip"]:
                problems.append("{}: the unpacking action states no --format: {}".format(label, _flag_value(cmd, "--format")))
    for want in UNPACK_TARGETS:
        if want not in found:
            problems.append("{}: no unpacking action was found for it ({} node(s) of kind {}, found: {})".format(want, len(nodes), UNPACK_KINDS, sorted(found.keys())))
    return problems + unpack_platform_problems(ctx)

def unpack_platform_problems(ctx):
    """`//rules/pins:unpack` is the pin of the execution platform's host, and a platform with no pin is refused naming it, never given another program."""
    if "unpack" not in [t.label.name for t in ctx.uquery().eval("//rules/pins:")]:
        return ["//rules/pins:unpack does not exist: no rule can take the pinned `unpack` for its execution platform"]
    problems = []
    for platform, pin in UNPACK_PLATFORMS:
        node = ctx.configured_targets("//rules/pins:unpack", target_platform = platform)
        got = [d.label.name for d in node.deps()]
        if got != [pin]:
            problems.append("//rules/pins:unpack on {} resolves to {}, not to [{}]".format(platform, got, pin))
    refused = ctx.lazy.analysis(ctx.configured_targets("//rules/pins:unpack", target_platform = UNPACK_REFUSED_PLATFORM)).catch().resolve()
    if refused.is_ok():
        problems.append("//rules/pins:unpack analyses on {}, which has no pinned `unpack`: it must be refused".format(UNPACK_REFUSED_PLATFORM))
    else:
        why = str(refused.unwrap_err())
        if "no `unpack` is pinned for the execution platform" not in why or "macos_x86_64" not in why:
            problems.append("//rules/pins:unpack on {} is refused, but not naming the platform (expected \"no `unpack` is pinned for the execution platform\" and macos_x86_64): {}".format(UNPACK_REFUSED_PLATFORM, why))
    return problems

def _failures(ctx, label):
    """The text of what failed when building `label` on GATE_PLATFORM."""
    text = ""
    for _, result in ctx.build(label, target_platform = GATE_PLATFORM).items():
        bad = result.failures()
        for f in (list(bad) if bad else []):
            text += str(f) + "\n"
    return text

def faulty_rows(ctx, part = "all"):
    """The rows of FAULTY (and of FAULTY_ON_A_FARM on a farm, and of FAULTY_WITH_VM_BOOKING where a VM can be booked) that the part `part` of the check
    holds (ci/cli_rows.bzl)."""
    rows = FAULTY + (FAULTY_ON_A_FARM if on_a_farm() else []) + (FAULTY_WITH_VM_BOOKING if vm_booking_here() else [])
    return rows if part == "all" else rows_of_part(rows, slow_labels(ctx, rows), part)

def faulty_problems(ctx, part = "all"):
    """Every way a check or marker of the rows of `part` (faulty_rows) does not refuse its bad input for its reason, or its control is not green, and,
    but in the part `cli`, every way the command `buck2 test` runs is not as written: a list of strings, empty when all hold."""
    rows = faulty_rows(ctx, part)
    problems = [] if rows else ["the part {} of the check holds no row of FAULTY: a part that builds nothing is green with nothing held (ci/cli_rows.bzl)".format(part)]
    for faulty, control, reason in rows:
        built, failed = _built(ctx, faulty)
        if not failed:
            problems.append("{} built ({} artifact(s)): the check it carries is gone, a failure leaves the target green".format(faulty, built))
        elif reason not in _failures(ctx, faulty):
            problems.append("{} is red, but not for the reason it carries (expected \"{}\"): {}".format(faulty, reason, _failures(ctx, faulty)))
        if control:
            built, failed = _built(ctx, control)
            if failed or not built:
                problems.append("{} (the control of {}) must build, and it built {} artifact(s) and failed {}".format(control, faulty, built, failed))
    return problems + ([] if part == "cli" else test_command_problems(ctx))

# The command `buck2 test` runs for a test (its ExternalRunnerTestInfo): `check run`, the start options, then `--` and the program. No build action of CI runs it,
# so a command that lost its options is green everywhere but under `buck2 test`; this holds the text of the command of one cargo test (the working directory, the
# absolute directories and the one that is made) and of one Mojo test run (the compiler's lib on the library path), and that the program is the test's binary.
# It also holds the rest of what `buck2 test` is given: the environment (the keys a test reads: CARGO_MANIFEST_DIR, the package's CARGO_PKG_*, CARGO, the nonce, and
# CARGO_TARGET_TMPDIR for an integration test only), the labels, and the inputs the run reads (`hidden`). The three kinds of cargo test are here: a library
# test (examples/p4ws), a binary's test and an integration test (ci/cargo_run). Each row: label, text of the command, keys the environment has, keys it has not,
# labels, text of the command's `hidden`.
_CARGO_START = "\"run\", \"--tmpdir-link-in\", \"/tmp\", \"--abs\", \"CARGO_MANIFEST_DIR\", \"--cwd-env\", \"CARGO_MANIFEST_DIR\", \"--abs\", \"CARGO\", "
_CARGO_ENV = ["CARGO_MANIFEST_DIR", "CARGO_PKG_NAME", "CARGO_PKG_VERSION", "CARGO", "BUILDRULES_NONCE"]
TEST_COMMANDS = [
    ("//ci/cargo_run:env_test", [
        _CARGO_START + "\"--abs\", \"CARGO_TARGET_TMPDIR\", \"--mkdir-env\", \"CARGO_TARGET_TMPDIR\", \"--\", <build artifact env_test__bin_bin/env",
    ], _CARGO_ENV + ["CARGO_TARGET_TMPDIR"], [], ["test", "cargo_run"], ["hidden=[", "ci/cargo_run/tests/env.rs"]),
    ("//ci/cargo_run:bin_test", [
        _CARGO_START + "\"--\", <build artifact bin_test__bin_bin/cargo_run",
    ], _CARGO_ENV, ["CARGO_TARGET_TMPDIR"], ["test", "cargo_run"], ["hidden=[", "ci/cargo_run/src/main.rs"]),
    # A test of a package with the Postgres fixture: the `check run` of the start above, under `pg_run`, given the pinned tree and the variable the package names.
    ("crates//crates/pgdemo:pgdemo-0.1.0_9ff37c4d80", [
        "\"--url-env\", \"PGDEMO_URL\", \"--\", RunInfo(args=cmd_args(cmd_args(<build artifact check",
        "\"--prefix\", <build artifact prefix",
        _CARGO_START + "\"--abs\", \"CARGO_TARGET_TMPDIR\", \"--mkdir-env\", \"CARGO_TARGET_TMPDIR\", \"--\", <build artifact",
    ], _CARGO_ENV + ["CARGO_TARGET_TMPDIR"], ["PGDEMO_URL"], ["test"], ["hidden=[", "tests/row.rs"]),
    ("//examples/p4ws/crates/probe_ok:probe_ok-0.1.0_2662e7548e", [
        _CARGO_START + "\"--\", <build artifact",
    ], _CARGO_ENV, ["CARGO_TARGET_TMPDIR"], ["test"], ["hidden=[", "src/lib.rs"]),
    ("//ci/faulty:mojo_test_that_fails", [
        "\"run\", \"--ld-library-path\", cmd_args(<build artifact check",
        "\"/lib\", delimiter=\"\"), \"--private-scratch\", \"--\", <build artifact check",
    ], [], [], ["test", "mojo"], ["hidden=[<build artifact check"]),
    # A Mojo test with data and variables: the private scratch (always), the data directory as the working directory and named by BUILDRULES_TEST_DATA, made
    # absolute (the command starts in the execution root), and the variable is given; the directory is an input of the command.
    ("//ci/mojo_data:run_green", [
        "\"--private-scratch\", \"--env\"",
        "\"--abs\", \"BUILDRULES_TEST_DATA\", \"--cwd-env\", \"BUILDRULES_TEST_DATA\"",
        "\"PROBE_MODE=strict\"",
        "cmd_args(\"BUILDRULES_TEST_DATA=\"",
    ], [], [], ["test", "mojo"], ["hidden=["]),
    # The installed layout: the private scratch, `--installed` (the fresh root, the binary at `<root>/bin/`), the data directory copied to `<root>/share` and named by
    # BUILDRULES_TEST_DATA; the default layout's working-directory options are not in it.
    ("//ci/mojo_data:run_green_installed", [
        "\"--private-scratch\", \"--installed\", \"--install-share\", <build artifact",
        "\"--share-env\", \"BUILDRULES_TEST_DATA\"",
        "\"PROBE_LAYOUT=installed\"",
    ], [], [], ["test", "mojo"], ["hidden=["]),
    # A Mojo test given system libraries: one `--lib-dir <directory>` each, in the order of the list (libsqlite, then libzlib), after the private scratch's option and
    # before the `--` that starts the program; each directory is an input of the command.
    ("//ci/mojo_syslibs:run_green", [
        "\"--private-scratch\", \"--env\", \"PROBE_NEEDS=libsqlite3.so.0,libsqlite3.so,libz.so.1\", \"--lib-dir\", <build artifact lib bound to buildrules//ci/mojo_syslibs:libsqlite (",
        ">, \"--lib-dir\", <build artifact lib bound to buildrules//ci/mojo_syslibs:libzlib (",
    ], [], [], ["test", "mojo"], ["hidden=["]),
    # The probe of tools/farm_probe (`farm_probe_run`), given the stand-in that writes back its arguments: `buck2 test` runs the program with `test` and the
    # target's `--egress` and `--run`, in that order; a target without them gets `test` alone (the command ends there). tools/farm_probe:rule_check holds the
    # build action's command.
    ("//tools/farm_probe:rule_check_subject", [
        "<build artifact stand_in bound to buildrules//tools/farm_probe:stand_in",
        "))), \"test\", \"--egress\", \"192.0.2.1:443\", \"--run\", \"r1\")",
    ], [], [], ["farm-probe"], []),
    ("//tools/farm_probe:rule_check_bare", [
        "<build artifact stand_in bound to buildrules//tools/farm_probe:stand_in",
        "))), \"test\")",
    ], [], [], ["farm-probe"], []),
]

def test_command_problems(ctx):
    """Every way what `buck2 test` is given for the tests in TEST_COMMANDS is not what the rule builds: a list of strings, empty when all is as expected."""
    problems = []
    for label, wants, env_has, env_hasnt, labels, hidden in TEST_COMMANDS:
        node = ctx.configured_targets(label, target_platform = GATE_PLATFORM)
        info = ctx.analysis(node).providers()[ExternalRunnerTestInfo]
        if len(info.command) != 1:
            problems.append("{}: the `buck2 test` command is {} argument lists, not 1".format(label, len(info.command)))
            continue
        text = str(info.command[0])
        for want in wants + hidden:
            if want not in text:
                problems.append("{}: the `buck2 test` command lacks `{}`: {}".format(label, want, text))
        env = info.env or {}
        for key in env_has:
            if key not in env:
                problems.append("{}: the environment `buck2 test` gives lacks {}: {}".format(label, key, sorted(env.keys())))
        for key in env_hasnt:
            if key in env:
                problems.append("{}: the environment `buck2 test` gives has {}, which this kind of test does not get".format(label, key))
        for want in labels:
            if want not in (info.labels or []):
                problems.append("{}: the labels `buck2 test` is given lack `{}`: {}".format(label, want, info.labels))
    return problems
