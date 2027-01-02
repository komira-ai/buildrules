# The files of the repository root (README, LICENSE, .buckconfig, prelude.bzl, tools/buck2, docs/, ...), for the scrub (tools/scrub/README.md).
load("@buildrules//rules/core:platform.bzl", "LINUX_X86_64")
load("@buildrules//rules/docs:defs.bzl", "doc_examples", "docs_site")
load("@buildrules//rules/zig:zig.bzl", "zig_test")
load("@buildrules//tools/scrub:defs.bzl", "scrub_files")

# The cells the build engine reads, Buck2's prelude among them (docs/prelude-pin.md): the tests of engine/rules_toml and engine/tree check
# the prelude's pin against the archive of its commit, and those of engine/check_load load every .bzl file of it; those of cli/convert_config
# hold the conversion of .buckconfig to it.
export_file(
    name = "RULES.toml",
    src = "RULES.toml",
    visibility = [
        "//ci:",
        "//cli/convert_config:",
        "//engine/check_load:",
        "//engine/rules_toml:",
        "//engine/tree:",
        "//tools/buck2_cases:",
    ],
)

# The differences between Buck2's actions and the engine's that are listed with a reason: the program `audit-actions --listed` reads it,
# and engine/audit_actions's tests read it as the program does.
export_file(
    name = "action-differences.md",
    src = "docs/action-differences.md",
    visibility = ["//engine/audit_actions:"],
)

# The differences between Buck2's targets and the engine's that are listed with a question: `buildrules check-corpus --listed` reads it, and
# engine/check_corpus's tests read it as the command does.
export_file(
    name = "corpus-differences.md",
    src = "docs/corpus-differences.md",
    visibility = ["//engine/check_corpus:"],
)

# The differences between Buck2's graph tables and the engine's that are listed with their cause: `buildrules graph diff --listed` reads
# it, and engine/graph_use's tests read it as the command does.
export_file(
    name = "graph-differences.md",
    src = "docs/graph-differences.md",
    visibility = ["//engine/graph_use:"],
)

# The natives the engine gives Buck2's prelude as stubs: engine/check_load's tests hold the table to engine/rule/stubs.zig.
export_file(
    name = "prelude-stubs.md",
    src = "docs/prelude-stubs.md",
    visibility = ["//engine/check_load:"],
)

# Read by the CI workflow check (ci/BUCK).
export_file(
    name = "ci.yml",
    src = ".github/workflows/ci.yml",
    visibility = ["//ci:"],
)

export_file(
    name = "release.yml",
    src = ".github/workflows/release.yml",
    visibility = ["//ci:", "//tools/channels:"],
)

export_file(
    name = "beta.yml",
    src = ".github/workflows/beta.yml",
    visibility = ["//ci:"],
)

export_file(
    name = "farm-macos.yml",
    src = ".github/workflows/farm-macos.yml",
    visibility = ["//ci:"],
)

# Read by the compare-nodes workflow check (ci/BUCK).
export_file(
    name = "compare-nodes.yml",
    src = ".github/workflows/compare-nodes.yml",
    visibility = ["//ci:"],
)

# Read by the blackbox workflow check (ci/BUCK).
export_file(
    name = "blackbox.yml",
    src = ".github/workflows/blackbox.yml",
    visibility = ["//ci:"],
)

# Read by the advisory workflow check (ci/BUCK).
export_file(
    name = "advisories.yml",
    src = ".github/workflows/advisories.yml",
    visibility = ["//ci:"],
)

# Read by the keyring-rotation workflow check (ci/BUCK).
export_file(
    name = "apt-rotation.yml",
    src = ".github/workflows/apt-rotation.yml",
    visibility = ["//ci:"],
)

# Read by the mopm-pin workflow check (ci/BUCK).
export_file(
    name = "mopm-pin.yml",
    src = ".github/workflows/mopm-pin.yml",
    visibility = ["//ci:"],
)

# Read by the lintian workflow check (ci/BUCK).
export_file(
    name = "lintian.yml",
    src = ".github/workflows/lintian.yml",
    visibility = ["//ci:"],
)

# Read by the publish-unpack workflow check (ci/BUCK).
export_file(
    name = "publish-unpack.yml",
    src = ".github/workflows/publish-unpack.yml",
    visibility = ["//ci:"],
)

# Read by the publish-unpack workflow check (ci/BUCK), which holds the entries a build leaves in the checkout.
export_file(
    name = "gitignore",
    src = ".gitignore",
    visibility = ["//ci:"],
)

# Read by the command line (cli/BUCK): the version it reports and the tests of its release binaries.
export_file(
    name = "VERSION",
    src = "VERSION",
    visibility = ["//cli:"],
)

# Read by the AGENTS.md check (ci/BUCK, `agents_check`): the shared core against its copy, and CLAUDE.md's import of AGENTS.md.
export_file(
    name = "AGENTS.md",
    src = "AGENTS.md",
    visibility = ["//ci:"],
)

export_file(
    name = "CLAUDE.md",
    src = "CLAUDE.md",
    visibility = ["//ci:"],
)

# Read by the docs check (ci/BUCK, `docs_check`): the documents of engine/, held to the tree.
export_file(
    name = "docs.toml",
    src = "docs.toml",
    visibility = ["//ci:"],
)

# The documentation site of the repository (rules/docs/README.md, "docs_site"): README.md, docs/*.md and docs/measurements/*.md, the pages
# docs/docs.toml lists, and the checks of each. docs/ has no BUCK file of its own, so that the root README.md and the pages under docs/ are
# files of one package, the package of the call. The docs tools are this commit's: every action runs the docblocks and docsite built from
# tools/docs here, not a release. The tool `buildrules` is the command line of this commit, on the PATH of every block; README.md runs it.
#
# The skill (docs/docs.toml `[skill]`): its text, skills/buildrules/skill.md, is a page of the call like the others (its blocks run, its links
# resolve), and `:docs_skill` assembles it with the example files it links and the command reference into the bundle the site serves under
# skills/. `cli` is `[api] cli`: `:docs_cli` writes the command reference of `buildrules` from the `--help` of each command below (its top
# help is no clap `Commands:` block, so they are named); the site serves it at /reference/cli/ and the bundle carries it as references/cli.md.
docs_site(
    name = "docs",
    manifest = "docs/docs.toml",
    tools = {"buildrules": "//cli:buildrules"},
    interpreters = {"sh": "buildrules//rules/pins:busybox"},
    pages = ["README.md", "skills/buildrules/skill.md"] + glob(["docs/*.md", "docs/measurements/*.md"]),
    examples = [":skill_example"],
    example_roots = ["skills/buildrules/examples"],
    skill = True,
    cli = "buildrules",
    cli_commands = [
        "",
        "init",
        "cargo",
        "sync",
        "npm",
        "check",
        "graph",
        "deps",
        "rdeps",
        "owners",
        "targets",
        "uquery",
        "affected",
        "mojo",
        "autopin",
        "autopin compute",
        "autopin commit-check",
        "autopin commit-push",
        "autopin verify-pins",
        "rust-project",
    ],
    visibility = ["//ci:"],
)

# The example the skill links (skills/buildrules/examples): the docs.toml and the two pages of a small repository's site. Its run renders that
# site with the docsite of this commit, so the example is a docs.toml the docs tools take; what it renders is held to the hand-written
# expected-llms.txt, byte for byte, by :skill_output. The render goes under buck-out/ of the action's directory, never into the tree.
doc_examples(
    name = "skill_example",
    srcs = [
        "skills/buildrules/examples/README.md",
        "skills/buildrules/examples/docs.toml",
        "skills/buildrules/examples/docs/start.md",
        "skills/buildrules/examples/expected-llms.txt",
    ],
    run = "//tools/docs/docsite:docsite",
    args = ["render", "--docs", "skills/buildrules/examples/docs.toml", "--out", "buck-out/skill_example_dist"],
)

# The skill as the build writes it, read back (skills/buildrules/skill_test.zig): bundle_equals_dist_skill_md, skill_links_resolve,
# cli_reference_holds_the_help_of_check, skill_example_renders_to_expected_llms_txt and skill_example_one_byte_edit_fails.
zig_test(
    name = "skill_output",
    exec_compatible_with = LINUX_X86_64,
    src = "skills/buildrules/skill_test.zig",
    data = {
        "dist": ":docs",
        "example/README.md": "skills/buildrules/examples/README.md",
        "example/docs.toml": "skills/buildrules/examples/docs.toml",
        "example/docs/start.md": "skills/buildrules/examples/docs/start.md",
        "expected-llms.txt": "skills/buildrules/examples/expected-llms.txt",
        "skill": ":docs_skill",
    },
    exec_tools = {"DOCSITE": "//tools/docs/docsite:docsite"},
    zig = "buildrules//rules/pins:zig_next",
    visibility = ["//ci:"],
)

# The schema of RULES.toml: the tests of engine/rules_toml load each `toml` block of it.
export_file(
    name = "docs/rules-toml.md",
    src = "docs/rules-toml.md",
    visibility = ["//engine/rules_toml:"],
)

export_file(
    name = "buck2.pin",
    src = "tools/buck2",
    visibility = ["//ci:", "//tools/buck2_cases:", "//tools/buck2_contract:"],
)

scrub_files(extra = [
    ".buckconfig",
    ".buckconfig.local.example",
    ".gitignore",
    ".github/workflows/ci.yml",
    ".github/workflows/release.yml",
    ".github/workflows/beta.yml",
    ".github/workflows/blackbox.yml",
    ".github/workflows/compare-nodes.yml",
    ".github/workflows/farm-macos.yml",
    ".github/workflows/advisories.yml",
    ".github/workflows/lintian.yml",
    ".github/workflows/publish-unpack.yml",
    ".github/workflows/mopm-pin.yml",
])
