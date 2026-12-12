# The files of the repository root (README, LICENSE, .buckconfig, prelude.bzl, tools/buck2, docs/, ...), for the scrub (tools/scrub/README.md).
load("@buildrules//rules/docs:defs.bzl", "docs_site")
load("@buildrules//tools/scrub:defs.bzl", "scrub_files")

# The cells the build engine reads, Buck2's prelude among them (docs/prelude-pin.md): the tests of engine/rules_toml and engine/tree check
# the prelude's pin against the archive of its commit.
export_file(
    name = "RULES.toml",
    src = "RULES.toml",
    visibility = [
        "//engine/rules_toml:",
        "//engine/tree:",
    ],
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

# The documentation site of the repository (rules/docs/README.md, "docs_site"): README.md and docs/*.md, the pages docs/docs.toml lists, and
# the checks of each. docs/ has no BUCK file of its own, so that the root README.md and the pages under docs/ are files of one package, the
# package of the call. The docs tools are this commit's: every action runs the docblocks and docsite built from tools/docs here, not a
# release. The tool `buildrules` is the command line of this commit, on the PATH of every block; README.md runs it.
docs_site(
    name = "docs",
    manifest = "docs/docs.toml",
    tools = {"buildrules": "//cli:buildrules"},
    interpreters = {"sh": "buildrules//rules/pins:busybox"},
    pages = ["README.md"] + glob(["docs/*.md"]),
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
    visibility = ["//ci:", "//tools/buck2_contract:"],
)

scrub_files(extra = [
    ".buckconfig",
    ".buckconfig.local.example",
    ".gitignore",
    ".github/workflows/ci.yml",
    ".github/workflows/release.yml",
    ".github/workflows/beta.yml",
    ".github/workflows/blackbox.yml",
    ".github/workflows/farm-macos.yml",
    ".github/workflows/advisories.yml",
    ".github/workflows/lintian.yml",
    ".github/workflows/publish-unpack.yml",
    ".github/workflows/mopm-pin.yml",
])
