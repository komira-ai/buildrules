"""The hermetic Rust toolchain: pinned downloads, unpacked and assembled by actions.

`rust_toolchains()` is the one call a consumer's toolchains/BUCK makes. It declares, in the
calling package: busybox, zig (+ its archive) and, for EVERY Rust version in `RUST_VERSIONS` (pins.bzl) plus the
user's `extra` versions (the generated `rust_pins.bzl`, from `buildrules-pins.toml`): the rustc, rust-std, cargo and
clippy pins, `sysroot_<v>`, `cargo_<v>`, `clippy_<v>` and `rust_<v>` (`v` = the version with `_` for `.`: `rust_1_85_0`), `rustfmt_<v>` for a
version whose row pins rustfmt (every version of `RUST_VERSIONS`; none of the user's), and `llvm_tools_<v>`, `rust_src_<v>` and
`rust_analyzer_<v>` for a version whose row pins them. A version whose row pins musl standard libraries (`rust_std_musl`) has the pin of each,
`rust_std_musl_<arch>_pin_<v>`, and its sysroot the sub-target `[musl]` (`sysroot_<v>[musl]`, `:sysroot[musl]` for the default), the sysroot of a musl compile.
`:rust`, `:sysroot`, `:cargo`, `:clippy` and `:rustfmt` (and `:llvm_tools`, `:rust_src`, `:rust_analyzer` when the default pins them) are
aliases of the default version's (`RUST_DEFAULT`); the Rust rules take `:rust` unless a platform or the table selects another (cargo.bzl).

Every tool an action runs is one of its inputs; nothing is searched on the worker's PATH.
The worker supplies glibc, libgcc_s.so.1 and libz.so.1 (rustc's own dependencies), a Linux
kernel, and nothing else; no host rustc, cargo or cc is read.
"""

load("//rules/core:pinned_file.bzl", "pinned_file")
load("//rules/core:unpack.bzl", "UNPACK", "unpack_cmd")
load(":pins.bzl", "MUSL_ARCHES", "PINS", "RUST_DEFAULT", "RUST_TRIPLE", "RUST_VERSIONS", "ZIG_CC_TARGET", "ZIG_STRIP_PREFIX", "component", "musl_component", "musl_triple", "vname")
load(":providers.bzl", "RustToolchainInfo")

# Perturbs every toolchain action key without changing any output (`-c buildrules.nonce=N`): a
# determinism probe that re-executes the unpacks and compiles on the farm, cache enabled.
_NONCE = read_config("buildrules", "nonce", "")
_ENV = {"BUILDRULES_NONCE": _NONCE}

def _file(dep):
    return dep[DefaultInfo].default_outputs[0]

# ---- zig -----------------------------------------------------------------------

def _zig_dist_impl(ctx):
    bb = _file(ctx.attrs.busybox)
    # The archive unpacks into a directory named `strip_prefix`: busybox tar extracts into
    # the parent of an output declared with that name; the toolchain is that directory.
    raw = ctx.actions.declare_output(ctx.attrs.strip_prefix, dir = True)
    ctx.actions.run(
        cmd_args(bb, "tar", "-xJf", _file(ctx.attrs.archive), "-C", cmd_args(raw.as_output(), parent = 1)),
        category = "zig_unpack",
        env = _ENV,
    )
    return [DefaultInfo(default_output = ctx.actions.copy_dir("zig", raw))]

zig_dist = rule(
    impl = _zig_dist_impl,
    attrs = {
        "archive": attrs.dep(),
        "busybox": attrs.dep(),
        "strip_prefix": attrs.string(),
    },
)

_ZIG_EXE = """set -eu
BB="$1"; ZIG="$2"; SRC="$3"; OUT="$4"
case "$BUCK_SCRATCH_PATH" in
    /*) S="$BUCK_SCRATCH_PATH/br" ;;
    *) S="$PWD/$BUCK_SCRATCH_PATH/br" ;;
esac
"$BB" mkdir -p "$S/g" "$S/l"
export ZIG_GLOBAL_CACHE_DIR="$S/g" ZIG_LOCAL_CACHE_DIR="$S/l" HOME="$S"
exec "$ZIG/zig" build-exe "$SRC" -O ReleaseSafe -fstrip -target x86_64-linux-musl -femit-bin="$OUT" --name rustc_launch
"""

def _zig_exe_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name)
    bb = _file(ctx.attrs.busybox)
    ctx.actions.run(
        cmd_args(bb, "sh", "-c", _ZIG_EXE, "sh", bb, _file(ctx.attrs.zig), ctx.attrs.src, out.as_output()),
        category = "zig_exe",
        env = _ENV,
    )
    return [DefaultInfo(default_output = out), RunInfo(args = cmd_args(out))]

zig_exe = rule(
    impl = _zig_exe_impl,
    attrs = {
        "busybox": attrs.exec_dep(),
        "src": attrs.source(),
        "zig": attrs.exec_dep(),
    },
)

# ---- rustc, rust-std, cargo ------------------------------------------------------

_SYSROOT = """set -eu
BB="$1"; RUSTC="$2"; STD="$3"; OUT="$4"; TRIPLE="$5"; VER="$6"
shift 6
T="$BUCK_SCRATCH_PATH/x"
"$BB" mkdir -p "$T" "$OUT"
"$BB" tar -xzf "$RUSTC" -C "$T"
"$BB" tar -xzf "$STD" -C "$T"
# bin/rustc, lib/*.so (rustc's own libraries), lib/rustlib/...
"$BB" cp -a "$T/rustc-$VER-$TRIPLE/rustc/." "$OUT/"
# the standard library for the host triple
"$BB" cp -a "$T/rust-std-$VER-$TRIPLE/rust-std-$TRIPLE/lib/." "$OUT/lib/"
# then each other triple's, given as `<triple> <tarball>` pairs, beside it under lib/rustlib/<triple>/
while [ "$#" -ge 2 ]; do
    "$BB" tar -xzf "$2" -C "$T"
    "$BB" cp -a "$T/rust-std-$VER-$1/rust-std-$1/lib/." "$OUT/lib/"
    shift 2
done
"$BB" rm -rf "$OUT/share" "$OUT/etc" "$T"
# rustc_launch reads the version from here (which options this rustc knows).
echo "$VER" > "$OUT/.rustc_version"
"""

def _rust_sysroot_impl(ctx):
    bb = _file(ctx.attrs.busybox)

    # The sysroot of the host triple, and for a version that pins musl standard libraries a second one, `[musl]`: the same compiler and host standard
    # library with each musl triple's beside them under lib/rustlib/<triple>/. The first is the same directory, byte for byte, as before there were
    # musl libraries (its action re-runs once for the script's new loop), so a glibc compile keeps its inputs and its action key.
    sysroots = [("sysroot", [])] + ([("sysroot_musl", sorted(ctx.attrs.musl_std))] if ctx.attrs.musl_std else [])
    outs = {}
    for name, arches in sysroots:
        out = ctx.actions.declare_output(name, dir = True)
        pairs = []
        for arch in arches:
            pairs += [musl_triple(arch), _file(ctx.attrs.musl_std[arch])]
        ctx.actions.run(
            cmd_args(bb, "sh", "-c", _SYSROOT, "sh", bb, _file(ctx.attrs.rustc), _file(ctx.attrs.rust_std), out.as_output(), ctx.attrs.triple, ctx.attrs.version, pairs),
            category = "rust_sysroot",
            identifier = name,
            env = _ENV,
        )
        outs[name] = out
    sub_targets = {"musl": [DefaultInfo(default_output = outs["sysroot_musl"])]} if ctx.attrs.musl_std else {}
    return [DefaultInfo(default_output = outs["sysroot"], sub_targets = sub_targets)]

rust_sysroot = rule(
    impl = _rust_sysroot_impl,
    attrs = {
        "busybox": attrs.dep(),
        # arch (one of MUSL_ARCHES) -> the pinned musl standard library of that arch (`rust-std-<version>-<arch>-unknown-linux-musl.tar.gz`): unpacked into
        # the sub-target `[musl]`, the sysroot of a musl compile.
        "musl_std": attrs.dict(attrs.string(), attrs.dep(), default = {}),
        "rust_std": attrs.dep(),
        "rustc": attrs.dep(),
        "triple": attrs.string(),
        "version": attrs.string(),
    },
)

_CARGO = """set -eu
BB="$1"; TGZ="$2"; OUT="$3"; TRIPLE="$4"; VER="$5"; WANT="$6"
T="$BUCK_SCRATCH_PATH/x"
"$BB" mkdir -p "$T" "$OUT"
"$BB" tar -xzf "$TGZ" -C "$T"
"$BB" cp -a "$T/cargo-$VER-$TRIPLE/cargo/." "$OUT/"
"$BB" rm -rf "$OUT/share" "$OUT/etc" "$T"
GOT=$("$OUT/bin/cargo" --version)
case "$GOT" in
    "$WANT"*) ;;
    *)
        echo "cargo_dist: pinned '$WANT' but cargo prints '$GOT'" >&2
        exit 1
        ;;
esac
"""

def _cargo_dist_impl(ctx):
    out = ctx.actions.declare_output("cargo", dir = True)
    bb = _file(ctx.attrs.busybox)
    ctx.actions.run(
        cmd_args(bb, "sh", "-c", _CARGO, "sh", bb, _file(ctx.attrs.archive), out.as_output(), ctx.attrs.triple, ctx.attrs.version, ctx.attrs.version_line),
        category = "cargo_unpack",
        env = _ENV,
    )
    return [DefaultInfo(default_output = out)]

cargo_dist = rule(
    impl = _cargo_dist_impl,
    attrs = {
        "archive": attrs.dep(),
        "busybox": attrs.dep(),
        "triple": attrs.string(),
        "version": attrs.string(),
        "version_line": attrs.string(),
    },
)

_CLIPPY = """set -eu
BB="$1"; TGZ="$2"; OUT="$3"; TRIPLE="$4"; VER="$5"
T="$BUCK_SCRATCH_PATH/x"
"$BB" mkdir -p "$T" "$OUT"
"$BB" tar -xzf "$TGZ" -C "$T"
"$BB" cp -a "$T/clippy-$VER-$TRIPLE/clippy-preview/." "$OUT/"
"$BB" rm -rf "$OUT/share" "$T"
"""

def _clippy_dist_impl(ctx):
    out = ctx.actions.declare_output("clippy", dir = True)
    bb = _file(ctx.attrs.busybox)
    ctx.actions.run(
        cmd_args(bb, "sh", "-c", _CLIPPY, "sh", bb, _file(ctx.attrs.archive), out.as_output(), ctx.attrs.triple, ctx.attrs.version),
        category = "clippy_unpack",
        env = _ENV,
    )
    return [DefaultInfo(default_output = out)]

clippy_dist = rule(
    impl = _clippy_dist_impl,
    attrs = {
        "archive": attrs.dep(),
        "busybox": attrs.dep(),
        "triple": attrs.string(),
        "version": attrs.string(),
    },
)

_LLVM_TOOLS = """set -eu
BB="$1"; TGZ="$2"; OUT="$3"; TRIPLE="$4"; VER="$5"
T="$BUCK_SCRATCH_PATH/x"
"$BB" mkdir -p "$T" "$OUT"
"$BB" tar -xzf "$TGZ" -C "$T"
# lib/rustlib/<triple>/bin/llvm-objdump (and the rest) and the lib/libLLVM they load through $ORIGIN/../lib
"$BB" cp -a "$T/llvm-tools-$VER-$TRIPLE/llvm-tools-preview/." "$OUT/"
"$BB" rm -rf "$T"
"""

def _llvm_tools_impl(ctx):
    out = ctx.actions.declare_output("llvm_tools", dir = True)
    bb = _file(ctx.attrs.busybox)
    ctx.actions.run(
        cmd_args(bb, "sh", "-c", _LLVM_TOOLS, "sh", bb, _file(ctx.attrs.archive), out.as_output(), ctx.attrs.triple, ctx.attrs.version),
        category = "llvm_tools_unpack",
        env = _ENV,
    )
    return [DefaultInfo(default_output = out)]

llvm_tools_dist = rule(
    impl = _llvm_tools_impl,
    attrs = {
        "archive": attrs.dep(),
        "busybox": attrs.dep(),
        "triple": attrs.string(),
        "version": attrs.string(),
    },
)

# The most decompressed bytes (the tar stream, headers and padding included) a rustfmt archive may hold: 16 MiB. The 1.95.0 archive decompresses to
# 9112576 bytes and the 1.85.0 one to 11510272 (`gzip -dc | wc -c`), so the limit leaves about 45% to spare over the larger.
_RUSTFMT_MAX_OUTPUT = 16 * 1024 * 1024

def _rustfmt_dist_impl(ctx):
    out = ctx.actions.declare_output("rustfmt", dir = True)

    # The archive holds `rustfmt-<version>-<triple>/rustfmt-preview/{bin,share}`: two components are dropped, so `bin/rustfmt` is at the top of the output
    # (and the installer's own files beside `rustfmt-preview`, which have two components or fewer, are left out).
    ctx.actions.run(
        unpack_cmd(
            ctx.label,
            ctx.attrs.unpack,
            _file(ctx.attrs.archive),
            out,
            ctx.attrs.sha256,
            ctx.attrs.size_bytes,
            _RUSTFMT_MAX_OUTPUT,
            2,
            "tar.gz",
        ),
        category = "rustfmt_unpack",
        env = _ENV,
    )
    return [DefaultInfo(default_output = out)]

# The rustfmt of one version (the `rustfmt-preview` component), unpacked by the pinned `unpack` with the pin's sha256 and size: `bin/rustfmt`, which loads
# rustc's own libraries from the sysroot of the same version.
rustfmt_dist = rule(
    impl = _rustfmt_dist_impl,
    attrs = {
        "archive": attrs.dep(),
        "sha256": attrs.string(),
        "size_bytes": attrs.int(),
        "unpack": attrs.exec_dep(default = UNPACK, providers = [RunInfo]),
    },
)

# ---- code intelligence: rust-src and rust-analyzer --------------------------------

# The most decompressed bytes (the tar stream, headers and padding included) a rust-src or rust-analyzer archive may hold: 64 MiB. The 1.95.0 archives
# decompress to 49426944 bytes (rust-src) and 44780544 (rust-analyzer) (`gzip -dc | wc -c`), so the limit leaves about 30% to spare over the larger.
_COMPONENT_MAX_OUTPUT = 64 * 1024 * 1024

def _component_dist_impl(ctx):
    out = ctx.actions.declare_output(ctx.label.name, dir = True)

    # The archive holds `<component>-<version>[-<triple>]/<component dir>/...`: two components are dropped, as for rustfmt (rust-src: `lib/rustlib/src/rust/library`;
    # rust-analyzer: `bin/rust-analyzer`), and the installer's own files beside the component directory are left out.
    ctx.actions.run(
        unpack_cmd(
            ctx.label,
            ctx.attrs.unpack,
            _file(ctx.attrs.archive),
            out,
            ctx.attrs.sha256,
            ctx.attrs.size_bytes,
            _COMPONENT_MAX_OUTPUT,
            2,
            "tar.gz",
        ),
        category = "rust_component_unpack",
        env = _ENV,
    )
    return [DefaultInfo(default_output = out)]

# An unpacked component (`rust_src_<v>`: `lib/rustlib/src/rust/library`; `rust_analyzer_<v>`: `bin/rust-analyzer`), unpacked by the pinned `unpack` with the
# pin's sha256 and size, for rules/rust/rust_analyzer.bzl.
rust_component_dist = rule(
    impl = _component_dist_impl,
    attrs = {
        "archive": attrs.dep(),
        "sha256": attrs.string(),
        "size_bytes": attrs.int(),
        "unpack": attrs.exec_dep(default = UNPACK, providers = [RunInfo]),
    },
)

# ---- the toolchain ---------------------------------------------------------------

def _rust_toolchain_impl(ctx):
    bb = _file(ctx.attrs.busybox)
    sysroot = _file(ctx.attrs.sysroot)
    ok = ctx.actions.declare_output("rustc_version_ok")

    # `check expect --prefix` (rules/check): `rustc --version` starts with `version_line` (the full pinned line for a version of RUST_VERSIONS and
    # `rustc <version> (` for one the user pinned); then, and only then, `ok` holds what it printed.
    ctx.actions.run(
        cmd_args(
            ctx.attrs._check_exe[RunInfo],
            "expect",
            "--prefix",
            "--name",
            "rust_toolchain",
            "--want",
            ctx.attrs.version_line,
            "--out",
            ok.as_output(),
            "--",
            cmd_args(sysroot, "/bin/rustc", delimiter = ""),
            "--version",
        ),
        category = "rustc_version",
        env = _ENV,
    )
    return [
        DefaultInfo(default_output = ok),
        RustToolchainInfo(
            busybox = bb,
            sysroot = sysroot,
            zig = _file(ctx.attrs.zig),
            cc_target = ctx.attrs.cc_target,
            launcher = _file(ctx.attrs.launcher),
            bs_runner = _file(ctx.attrs.bs_runner),
            cargo = _file(ctx.attrs.cargo),
            version_ok = ok,
            version = ctx.attrs.version,
            clippy = _file(ctx.attrs.clippy),
            rustfmt = _file(ctx.attrs.rustfmt) if ctx.attrs.rustfmt else None,
            musl_sysroot = _file(ctx.attrs.musl_sysroot) if ctx.attrs.musl_sysroot else None,
            musl_arches = sorted(ctx.attrs.musl_arches),
        ),
    ]

rust_toolchain = rule(
    impl = _rust_toolchain_impl,
    attrs = {
        "bs_runner": attrs.exec_dep(default = "buildrules//rules/rust:bs_runner"),
        "busybox": attrs.exec_dep(),
        # The pinned cargo of the same version (`cargo_dist`): `CARGO` of every unit and test run.
        "cargo": attrs.exec_dep(),
        "cc_target": attrs.string(),
        "clippy": attrs.exec_dep(),
        "launcher": attrs.exec_dep(default = "buildrules//rules/rust:rustc_launch"),
        # The arches `musl_sysroot` holds the standard library of (empty when it is None).
        "musl_arches": attrs.list(attrs.string(), default = []),
        # None for a version that pins no musl standard library: a `rust_binary(target_libc = "musl")` built with it is refused by name (rules/rust/rust.bzl).
        "musl_sysroot": attrs.option(attrs.exec_dep(), default = None),
        # None for a version that pins no rustfmt: its `:fmt` is refused by name (rules/rust/fmt.bzl).
        "rustfmt": attrs.option(attrs.exec_dep(), default = None),
        "sysroot": attrs.exec_dep(),
        "version": attrs.string(),
        "version_line": attrs.string(),
        "zig": attrs.exec_dep(),
        "_check_exe": attrs.exec_dep(default = "buildrules//rules/check:check", providers = [RunInfo]),
    },
)

def rust_toolchains(extra = {}):
    """Declares the pinned downloads and the toolchains in the calling package (the `toolchains` cell).

    Args:
        extra: version -> row, the user's own pins (the `EXTRA_RUST_VERSIONS` of the generated `rust_pins.bzl`): `date` and,
            per component `rustc`, `rust_std`, `cargo`, `clippy`, `{"sha256", "size"}`. A version already in `RUST_VERSIONS` is
            refused: the table's hashes are the reviewed ones.

    The generated `rust_pins.bzl` of the package is also a target of that name, a file the workspace's `:sync_patch` stages at
    `toolchains/rust_pins.bzl` (cargo.bzl): the sync rewrites that file, so its copy must be the repository's.
    """
    if native.glob(["rust_pins.bzl"]):
        native.export_file(name = "rust_pins.bzl", src = "rust_pins.bzl", visibility = ["PUBLIC"])
    for role in ["busybox", "zig"]:
        p = PINS[role]
        pinned_file(
            name = role + "_pin",
            out = p["name"],
            url = p["url"],
            sha256 = p["sha256"],
            size_bytes = p["size"],
            executable = (role == "busybox"),
            visibility = ["PUBLIC"],
        )
    zig_dist(
        name = "zig",
        archive = ":zig_pin",
        busybox = ":busybox_pin",
        strip_prefix = ZIG_STRIP_PREFIX,
        visibility = ["PUBLIC"],
    )
    versions = dict(RUST_VERSIONS)
    for v, row in extra.items():
        if v in RUST_VERSIONS:
            fail("buildrules-pins.toml pins rust {}, which buildrules already pins (rules/rust/pins.bzl): remove it".format(v))
        for k in ["rustc", "rust_std", "cargo", "clippy"]:
            if k not in row:
                fail("rust_pins.bzl: version {} has no `{}`; run `buildrules sync`".format(v, k))
        versions[v] = row
    for v, row in versions.items():
        n = vname(v)
        for role in ["rustc", "rust_std", "cargo", "clippy"]:
            p = component(v, row, role)
            pinned_file(
                name = "{}_pin_{}".format(role, n),
                out = p["name"],
                url = p["url"],
                sha256 = p["sha256"],
                size_bytes = p["size"],
                visibility = ["PUBLIC"],
            )
        for arch in row.get("rust_std_musl", {}):
            if arch not in MUSL_ARCHES:
                fail("rules/rust/pins.bzl: rust {} pins the musl standard library of {}, which is not one of {}".format(v, arch, ", ".join(MUSL_ARCHES)))
        musl = sorted(row.get("rust_std_musl", {}))
        for arch in musl:
            p = musl_component(v, row, arch)
            pinned_file(
                name = "rust_std_musl_{}_pin_{}".format(arch, n),
                out = p["name"],
                url = p["url"],
                sha256 = p["sha256"],
                size_bytes = p["size"],
                visibility = ["PUBLIC"],
            )
        rust_sysroot(
            name = "sysroot_" + n,
            busybox = ":busybox_pin",
            musl_std = {arch: ":rust_std_musl_{}_pin_{}".format(arch, n) for arch in musl},
            rustc = ":rustc_pin_" + n,
            rust_std = ":rust_std_pin_" + n,
            triple = RUST_TRIPLE,
            version = v,
            visibility = ["PUBLIC"],
        )
        cargo_dist(
            name = "cargo_" + n,
            archive = ":cargo_pin_" + n,
            busybox = ":busybox_pin",
            triple = RUST_TRIPLE,
            version = v,
            version_line = "cargo {} (".format(v),
            visibility = ["PUBLIC"],
        )
        clippy_dist(
            name = "clippy_" + n,
            archive = ":clippy_pin_" + n,
            busybox = ":busybox_pin",
            triple = RUST_TRIPLE,
            version = v,
            visibility = ["PUBLIC"],
        )
        if "llvm_tools" in row:
            p = component(v, row, "llvm_tools")
            pinned_file(
                name = "llvm_tools_pin_" + n,
                out = p["name"],
                url = p["url"],
                sha256 = p["sha256"],
                size_bytes = p["size"],
                visibility = ["PUBLIC"],
            )
            llvm_tools_dist(
                name = "llvm_tools_" + n,
                archive = ":llvm_tools_pin_" + n,
                busybox = ":busybox_pin",
                triple = RUST_TRIPLE,
                version = v,
                visibility = ["PUBLIC"],
            )
        if "rustfmt" in row:
            p = component(v, row, "rustfmt")
            pinned_file(
                name = "rustfmt_pin_" + n,
                out = p["name"],
                url = p["url"],
                sha256 = p["sha256"],
                size_bytes = p["size"],
                visibility = ["PUBLIC"],
            )
            rustfmt_dist(
                name = "rustfmt_" + n,
                archive = ":rustfmt_pin_" + n,
                sha256 = p["sha256"],
                size_bytes = p["size"],
                visibility = ["PUBLIC"],
            )
        for role in ["rust_src", "rust_analyzer"]:
            if role not in row:
                continue
            p = component(v, row, role)
            pinned_file(
                name = "{}_pin_{}".format(role, n),
                out = p["name"],
                url = p["url"],
                sha256 = p["sha256"],
                size_bytes = p["size"],
                visibility = ["PUBLIC"],
            )
            rust_component_dist(
                name = "{}_{}".format(role, n),
                archive = ":{}_pin_{}".format(role, n),
                sha256 = p["sha256"],
                size_bytes = p["size"],
                visibility = ["PUBLIC"],
            )
        rust_toolchain(
            name = "rust_" + n,
            cargo = ":cargo_" + n,
            clippy = ":clippy_" + n,
            musl_arches = musl,
            musl_sysroot = (":sysroot_{}[musl]".format(n)) if musl else None,
            rustfmt = (":rustfmt_" + n) if "rustfmt" in row else None,
            busybox = ":busybox_pin",
            sysroot = ":sysroot_" + n,
            zig = ":zig",
            cc_target = ZIG_CC_TARGET,
            version = v,
            version_line = "rustc {} (".format(v),
            visibility = ["PUBLIC"],
        )
    d = vname(RUST_DEFAULT)
    optional = [r for r in ["llvm_tools", "rustfmt", "rust_src", "rust_analyzer"] if r in versions[RUST_DEFAULT]]
    for name in ["rust", "sysroot", "cargo", "clippy"] + optional:
        native.alias(name = name, actual = ":{}_{}".format(name, d), visibility = ["PUBLIC"])
