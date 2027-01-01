"""Every download buildrules makes: URL, sha256, size in bytes. linux-x86_64 only.

Rust: `RUST_VERSIONS` maps an exact release to the sha256 and size of its component tarballs. They are fetched from the
versioned URLs (https://static.rust-lang.org/dist/rustc-<version>-<triple>.tar.gz, and the same for the other components),
which carry no date; each tarball was downloaded and its sha256 and size computed independently (docs/pins.md). The toolchain
checks `rustc --version` and `cargo --version` against the prefix `rustc <version> (` and `cargo <version> (` only.
`RUST_DEFAULT` is the version `toolchains//:rust` is; `RUST_OLDEST`
is the oldest buildrules supports. The dict is pure literals: `buildrules sync` (cli/src/unitgen.zig) reads it as a literal.
The release tarballs are the `.tar.gz` variants: the pinned busybox unpacks gzip with no
dictionary limit (the 1.99 `.tar.xz` of rustc has a 128 MiB xz dictionary it cannot read).

A version not in this table is refused unless the user supplies its hashes in `buildrules-pins.toml`
(docs/contract.md, section 6); `buildrules sync` copies them into `toolchains/rust_pins.bzl`, which has the same shape as one
value of this table, and `rust_toolchains()` declares one toolchain for each.
"""

RUST_TRIPLE = "x86_64-unknown-linux-gnu"
RUST_DEFAULT = "1.95.0"
RUST_OLDEST = "1.85.0"

RUST_VERSIONS = {
    "1.95.0": {
        "rustc": {"sha256": "fef749c4abb4b4bde5ebf773bec550003ce5b4410579cecd69a365e5c0c5106a", "size": 135179262},
        "rust_std": {"sha256": "edbd20f8fc0a617f85ffb79fa6c22aa6def0e570de3f94be1a6e5ab1f77f763c", "size": 49435219},
        "cargo": {"sha256": "47ebc468721a6ff3fb27dff33e632a4cb6246d0ea061814bcd4fe601d18c69a8", "size": 15405121},
        # clippy-driver (the `clippy-preview` component): lints run through it, linked against the sysroot's libraries.
        "clippy": {"sha256": "5230c92fb0ae1346ee30a1b4e01413cc3e1ead8ded20391fb2826619775f1ccb", "size": 7042718},
        # Optional (the `llvm-tools-preview` component): llvm-objdump for rules/rust/isa_audit.bzl. A version without it has no `:llvm_tools_<v>`.
        "llvm_tools": {"sha256": "55b57b2aff59cff2acffa1319513e7c74b0a09ef5a58e1d5f4beba4c8d911f7a", "size": 66089964},
        # Optional (the `rustfmt-preview` component): `rustfmt --check` for a member's `:fmt` (rules/rust/fmt.bzl), linked against the sysroot's libraries.
        # A version without it has no `:rustfmt_<v>`, and a `:fmt` built with it is refused by name.
        "rustfmt": {"sha256": "6d3e64adc505ad4bef6935f6e6f5e4c6956d9782607fb8394df3a5d2b30d2733", "size": 3028435},
        # Optional, for code intelligence (rules/rust/rust_analyzer.bzl): the standard library's sources (`rust-src`, one tarball for every
        # triple, so its file name carries none) and the `rust-analyzer-preview` component. rust-analyzer's proc-macro server is part of rustc
        # (libexec/rust-analyzer-proc-macro-srv in the sysroot), so it is the same release as the compiler that built the proc-macros it loads.
        # A version without these has no `:rust_src_<v>` / `:rust_analyzer_<v>`.
        "rust_src": {"sha256": "98548815569318eb60afe7189ace6bca4ba6e4ae59a54f111d276ab78d6ddd10", "size": 5823939},
        "rust_analyzer": {"sha256": "7809a7f622bda16abe6e18cbaf94bd98d5c496ec25b8c5ec93e4bdfb80ca5f54", "size": 14476394},
        # Optional (the `rust-std` component of `<arch>-unknown-linux-musl`, per arch of MUSL_ARCHES): the standard library a
        # `rust_binary(target_libc = "musl")` links statically (rules/rust/rust.bzl). A version without it, or without an arch, has no musl target
        # for that arch, and such a binary is refused by name.
        "rust_std_musl": {
            "aarch64": {"sha256": "03fd4be4c4a504cc7d14482b1f1563807b08dfb037f776526d58be7f5dca4b59", "size": 42065644},
            "x86_64": {"sha256": "ff2564c0a8d85ae355ee9aa4b3e0378e19f82e2407ed3c19480dab7714842364", "size": 66755625},
        },
    },
    # The oldest supported: edition 2024 needs 1.85.
    "1.85.0": {
        "rustc": {"sha256": "bddacba2c4008d27d6beb486dc701f8e39d7ce073053749c4d2c56013b6d2999", "size": 118068031},
        "rust_std": {"sha256": "b3ad21966023d24fac039385201dc4109a2f25e6f7a0a5b2a0910eccfdc0c4a9", "size": 49657114},
        "cargo": {"sha256": "e27ffcafa0c7a8eee305085155530974ba62edf5278548ba6de4e0674f55c372", "size": 12817517},
        "clippy": {"sha256": "fe8fd47014b7c240e84d658057d1296c75f75717e00c58990871bb0fa8c1122c", "size": 4573789},
        "rustfmt": {"sha256": "a90de11ca6d86290fd7dddd6e27685ca1a7c4aa7d8e5fb622827902ef54f1b25", "size": 3665005},
        "rust_std_musl": {
            "aarch64": {"sha256": "fcc4bbdd9bdc326dc5fd7fc573acbf5e4f9d5915d343c177188abe9098b4db8b", "size": 43047695},
            "x86_64": {"sha256": "7f42d43feaf78ec253cc6bc82c4ab3f69f260db2b3bf987395e543a4d36004af", "size": 67331775},
        },
    },
}

_COMPONENT_DIR = {
    "rustc": "rustc",
    "rust_std": "rust-std",
    "cargo": "cargo",
    "clippy": "clippy",
    "llvm_tools": "llvm-tools",
    "rustfmt": "rustfmt",
    "rust_src": "rust-src",
    "rust_analyzer": "rust-analyzer",
}

# The components whose tarball is the same for every triple: the file is `<component>-<version>.tar.gz`.
_NO_TRIPLE = ["rust_src"]

def vname(version):
    """The suffix of a version's targets: `1.85.0` -> `1_85_0`."""
    return version.replace(".", "_")

# The arches a version row may pin the musl standard library of (`rust_std_musl`), as the first part of the triple `<arch>-unknown-linux-musl`.
MUSL_ARCHES = ["aarch64", "x86_64"]

def musl_triple(arch):
    """The Rust triple of the musl target of `arch` (one of MUSL_ARCHES): `x86_64` -> `x86_64-unknown-linux-musl`."""
    return arch + "-unknown-linux-musl"

def zig_musl_target(arch):
    """The zig target a musl link of `arch` is for (the launcher's cc target): `x86_64` -> `x86_64-linux-musl`. It names no `-gnu`, so the
    launcher's refusal of a static glibc link (rules/rust/rustc_launch.zig) does not apply to it."""
    return arch + "-linux-musl"

def musl_component(version, row, arch):
    """The musl standard library of `arch` in a version row as the `pinned_file` arguments: name, url, sha256, size."""
    f = "rust-std-{}-{}.tar.gz".format(version, musl_triple(arch))
    pin = row["rust_std_musl"][arch]
    return {
        "name": f,
        "url": "https://static.rust-lang.org/dist/{}".format(f),
        "sha256": pin["sha256"],
        "size": pin["size"],
    }

def component(version, row, role):
    """One component of a version row as the `pinned_file` arguments: name, url, sha256, size."""
    if role in _NO_TRIPLE:
        f = "{}-{}.tar.gz".format(_COMPONENT_DIR[role], version)
    else:
        f = "{}-{}-{}.tar.gz".format(_COMPONENT_DIR[role], version, RUST_TRIPLE)
    return {
        "name": f,
        "url": "https://static.rust-lang.org/dist/{}".format(f),
        "sha256": row[role]["sha256"],
        "size": row[role]["size"],
    }

PINS = {
    # zig 0.15.2: the C compiler and linker (`zig cc`).
    "zig": {
        "name": "zig_0.15.2_linux_x86_64.tar.xz",
        "url": "https://ziglang.org/download/0.15.2/zig-x86_64-linux-0.15.2.tar.xz",
        "sha256": "02aa270f183da276e5b5920b1dac44a63f1a49e55050ebde3aecc9eb82f93239",
        "size": 53733924,
    },
    # busybox 1.35.0, static musl: `sh` and the file utilities every unpack action uses.
    "busybox": {
        "name": "busybox",
        # The upstream file is https://busybox.net/downloads/binaries/1.35.0-x86_64-linux-musl/busybox (static, musl); buck2 `download_file` takes one URL and has no fallback, so the pin
        # fetches the byte-identical copy held as an asset of the release `mirror-busybox-1.35.0` of this repository (tools/held/mirror-busybox.sh
        # downloads the upstream file, checks the sha256 and size below, and uploads it). The beta stage maps the prefix back to the upstream on a retry (docs/pins.md).
        "url": "https://github.com/komira-ai/buildrules/releases/download/mirror-busybox-1.35.0/busybox",
        "sha256": "6e123e7f3202a8c1e9b1f94d8941580a25135382b99e8d3e34fb858bba311348",
        "size": 1131168,
    },
}

# What the link steps target: glibc 2.34 or newer on the worker is all a built binary needs.
ZIG_CC_TARGET = "x86_64-linux-gnu.2.34"
ZIG_STRIP_PREFIX = "zig-x86_64-linux-0.15.2"
