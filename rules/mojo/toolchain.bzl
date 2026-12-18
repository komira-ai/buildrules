"""The Mojo toolchains, made from mopm's unit graphs (docs/contract.md, section 12).

buildrules has no Mojo pin of its own. The compiler, its two C++ runtime packages and the zig that links for it are whatever
mopm's unit graph says (`toolchain` of `mopm plan --unit-graph`); `buildrules mojo sync` copies that section into
toolchains/mojo_pins.bzl and `mojo_toolchains()` (one call of toolchains/BUCK) declares, for each Mojo version in it:

    pinned_file x4     the compiler package, libgcc, libstdcxx, the zig archive (URL, sha256, size from the graph)
    mojo_<v>_compiler  the compiler closure: conda_unpack of the three packages
    mojo_<v>_zig       the zig distribution unpacked
    mojo_<v>_cov_link  the zig directory of the coverage builds (rules/coverage)
    mojo_<v>           the toolchain: MojoToolchainInfo, naming the closure hash mopm computed

`v` is the version with `_` for `.`. The unit action assembles the directory `mopm unit build --toolchain` wants (rules/mojo/unit.bzl).
"""

load("//rules/core:pinned_file.bzl", "pinned_file")
load("//rules/core:platform.bzl", "LINUX_X86_64", "TOOL_EXEC", "exec_for_target")
load("//rules/core:url_map.bzl", "mapped_url")
load("//rules/coverage:defs.bzl", "cov_link")
load("//rules/coverage/branch:llvm_branch.bzl", "RAW_PROFILE_VERSION", "cov_branch_toolchain", "llvm_branch_check", "llvm_branch_unpack")
load("//rules/pins:pins.bzl", "PINS")
load("//rules/zig:zig.bzl", "zig_dist")
load(":mojo.bzl", "mojo_closure_rule")
load(":providers.bzl", "MojoToolchainInfo")
load(":subdirs.bzl", "subdir_suffix")

# The members of the two runtime packages the compiler needs next to it (a worker supplies glibc and nothing else).
_RUNTIME_MEMBERS = {
    "libgcc": "lib/libgcc_s.so.1",
    "libstdcxx": "lib/libstdc++.so.6",
}

def _vname(version):
    return version.replace(".", "_")

# The shared LLVM libraries the `bin/lld` of the mojo-compiler package loads from `$ORIGIN/../lib`, from Mojo 1.3.0 on. The `lld` of 1.0.0, 1.1.0
# and 1.2.0 has LLVM linked in; the `lld` of 1.3.0 needs these two, which the package ships in `lib/`.
_LLD_LLVM_LIBS = ["libLLVM.so", "libLLVMSupport.so"]

def _lld_loads_llvm(version):
    major, minor = [int(p) for p in version.split(".")[:2]]
    return major > 1 or (major == 1 and minor >= 3)

def lld_check_want(version):
    """What `lld24_check` requires of the unpack of a Mojo version's lld: LLD 24, and, from Mojo 1.3.0 on, the LLVM libraries it loads among its files."""
    want = {"lld": "24"}
    if _lld_loads_llvm(version):
        want["llvm_libs"] = ",".join(_LLD_LLVM_LIBS)
    return want

def lld_members(version):
    """The members of the unpack of a Mojo version's lld (`llvm_branch_unpack`: destination -> `<package>/<member>`): `bin/lld` of the compiler
    package and the C++ runtime it loads, and, from Mojo 1.3.0 on, the LLVM libraries it loads from the compiler package's `lib/`."""
    members = {
        "bin/lld": "mojo/bin/lld",
        "lib/libgcc_s.so.1": "libgcc/lib/libgcc_s.so.1",
        "lib/libstdc++.so.6": "libstdcxx/lib/libstdc++.so.6",
    }
    if _lld_loads_llvm(version):
        for lib in _LLD_LLVM_LIBS:
            members["lib/" + lib] = "mojo/lib/" + lib
    return members

def _impl(ctx):
    return [
        DefaultInfo(),
        MojoToolchainInfo(
            version = ctx.attrs.version,
            closure_sha256 = ctx.attrs.closure_sha256,
            closures = ctx.attrs.closures or [ctx.attrs.closure_sha256],
            cc_target = ctx.attrs.cc_target,
            facts = ctx.attrs.facts,
            compiler = ctx.attrs.compiler[DefaultInfo].default_outputs[0],
            zig = ctx.attrs.zig[DefaultInfo].default_outputs[0],
        ),
    ]

mojo_toolchain = rule(
    impl = _impl,
    attrs = {
        "cc_target": attrs.string(),
        "closure_sha256": attrs.string(),
        "closures": attrs.list(attrs.string(), default = []),
        "compiler": attrs.dep(),
        "facts": attrs.dict(attrs.string(), attrs.any()),
        "version": attrs.string(),
        "zig": attrs.dep(),
    },
)

def _mojo_zig(v, archive, zig_url, zig_row):
    """`mojo_<v>_zig`: the zig distribution of a toolchain, unpacked from its pinned archive (`zig_row`: the graph's `zig` row, whose sha256 and size are the archive's)."""
    zig_dist(
        name = "mojo_{}_zig".format(v),
        archive = archive,
        # The zig of a graph is any release the graph names, so its limit is not set per archive: 512 MiB, above the limit of the largest zig buildrules pins itself
        # (448 MiB, rules/pins/tool_zig.bzl).
        max_output = 512 * 1024 * 1024,
        sha256 = zig_row["sha256"],
        size_bytes = zig_row["size"],
        strip_prefix = zig_url.split("/")[-1][:-len(".tar.xz")],
        exec_compatible_with = TOOL_EXEC,
    )

def split_toolchain_table(table):
    """`(linux-64 rows, {subdir: {version: row}})` of `MOJO_TOOLCHAINS`: the key of a linux-64 row is the Mojo version, the key of another subdir's `<version>@<subdir>`."""
    base = {}
    others = {}
    for key, row in table.items():
        version, at, subdir = key.partition("@")
        if not at:
            base[key] = row
        else:
            others.setdefault(subdir, {})[version] = row
    return base, others

def mojo_toolchains(table = {}):
    """Declares the toolchain of every Mojo version of `table` (toolchains/mojo_pins.bzl: MOJO_TOOLCHAINS), and, for a key `<version>@<subdir>`, that of the subdir."""
    table, others = split_toolchain_table(table)
    mojo_subdir_toolchains(others)
    for version, row in sorted(table.items()):
        v = _vname(version)
        compiler = None
        libs = {}
        for c in row["components"]:
            fname = "mojo-{}-{}.conda".format(version, c["name"])
            pinned_file(name = fname, url = mapped_url(c["url"]), sha256 = c["sha256"], size_bytes = c["size"])
            if c["name"] == "mojo-compiler":
                compiler = ":" + fname
            elif c["name"] in _RUNTIME_MEMBERS:
                libs[_RUNTIME_MEMBERS[c["name"]]] = ":" + fname
            else:
                fail("mojo {}: the graph names a toolchain component {}, which buildrules does not know how to place".format(version, repr(c["name"])))
        if compiler == None or len(libs) != len(_RUNTIME_MEMBERS):
            fail("mojo {}: the graph's toolchain must hold mojo-compiler, libgcc and libstdcxx".format(version))
        zig_url = row["zig"]["url"]
        if not zig_url.endswith(".tar.xz"):
            fail("mojo {}: the graph's zig is {}, not a .tar.xz".format(version, zig_url))
        pinned_file(name = "mojo-{}-zig.tar.xz".format(version), url = mapped_url(zig_url), sha256 = row["zig"]["sha256"], size_bytes = row["zig"]["size"])
        mojo_closure_rule(
            name = "mojo_{}_compiler".format(v),
            libs = libs,
            package = compiler,
            unpacker = "buildrules//rules/mojo:conda_unpack",
            exec_compatible_with = LINUX_X86_64,
        )
        _mojo_zig(v, ":mojo-{}-zig.tar.xz".format(version), zig_url, row["zig"])
        # The link directory of this version's coverage builds: cov_zig and debug_relocate in front of this zig.
        cov_link(
            name = "mojo_{}_cov_link".format(v),
            zig = ":mojo_{}_zig".format(v),
            exec_compatible_with = LINUX_X86_64,
            visibility = ["PUBLIC"],
        )
        # The LLVM pieces of this version's branch coverage (rules/coverage/branch/README.md): its own lld (LLD 24, the LLVM the compiler is
        # built on: only it reads and writes the compiler's bitcode), unpacked from the pinned compiler package with the libraries it loads, next to the LLVM 23
        # llvm-profdata and profile runtime every version shares, and the checks that the pair agrees on the raw profile format.
        llvm_branch_unpack(
            name = "mojo_{}_lld24".format(v),
            exec_compatible_with = LINUX_X86_64,
            members = lld_members(version),
            packages = {
                "libgcc": "buildrules//rules/pins:" + PINS["libgcc"]["name"],
                "libstdcxx": "buildrules//rules/pins:" + PINS["libstdcxx"]["name"],
                "mojo": compiler,
            },
        )
        llvm_branch_check(
            name = "mojo_{}_lld24_check".format(v),
            exec_compatible_with = LINUX_X86_64,
            lld = ":mojo_{}_lld24".format(v),
            mode = "lld",
            want = lld_check_want(version),
        )
        llvm_branch_check(
            name = "mojo_{}_raw_version_check".format(v),
            exec_compatible_with = LINUX_X86_64,
            fixtures = ["buildrules//rules/coverage/branch:profile_fixture.c"],
            lld = ":mojo_{}_lld24".format(v),
            mode = "raw_version",
            tools = "buildrules//rules/coverage/branch:llvm23",
            want = {
                "counts": "classify:2,3",
                "functions": "3",
                "raw": str(RAW_PROFILE_VERSION),
                "triple": row["cc_target"],
            },
        )
        cov_branch_toolchain(
            name = "mojo_{}_cov_branch".format(v),
            exec_compatible_with = LINUX_X86_64,
            checks = [
                ":mojo_{}_lld24_check".format(v),
                ":mojo_{}_raw_version_check".format(v),
                "buildrules//rules/coverage/branch:llvm23_check",
            ],
            lld = ":mojo_{}_lld24".format(v),
            tools = "buildrules//rules/coverage/branch:llvm23",
            visibility = ["PUBLIC"],
        )
        mojo_toolchain(
            name = "mojo_" + v,
            cc_target = row["cc_target"],
            closure_sha256 = row["closure_sha256"],
            closures = row.get("closures", []),
            compiler = ":mojo_{}_compiler".format(v),
            facts = row,
            version = version,
            zig = ":mojo_{}_zig".format(v),
            visibility = ["PUBLIC"],
        )

def mojo_subdir_toolchains(by_subdir = {}):
    """Declares the toolchain of every Mojo version for the subdirs other than linux-64 (the `<version>@<subdir>` rows of toolchains/mojo_pins.bzl: MOJO_TOOLCHAINS, as `{subdir: {version: row}}`).

    The same four pins and the same `mojo_<v>_<subdir>_compiler`, `mojo_<v>_<subdir>_zig` and `mojo_<v>_<subdir>` as the linux-64 toolchain (`_` for `-` in the
    subdir), made from the graph of that subdir: a package built for linux aarch64 or macOS arm64 is compiled and linked with the compiler and the zig mopm pinned
    for it (rules/mojo/subdirs.bzl). The coverage targets of a version (`_cov_link`, `_cov_branch`) exist for linux-64 only: coverage runs there.
    """
    for subdir, table in sorted(by_subdir.items()):
        for version, row in sorted(table.items()):
            v = "{}_{}".format(_vname(version), subdir_suffix(subdir))
            compiler = None
            libs = {}
            for c in row["components"]:
                fname = "mojo-{}-{}-{}.conda".format(version, subdir, c["name"])
                pinned_file(name = fname, url = mapped_url(c["url"]), sha256 = c["sha256"], size_bytes = c["size"])
                if c["name"] == "mojo-compiler":
                    compiler = ":" + fname
                elif c["name"] in _RUNTIME_MEMBERS:
                    libs[_RUNTIME_MEMBERS[c["name"]]] = ":" + fname
                else:
                    fail("mojo {} ({}): the graph names a toolchain component {}, which buildrules does not know how to place".format(version, subdir, repr(c["name"])))
            if compiler == None:
                fail("mojo {} ({}): the graph's toolchain must hold mojo-compiler".format(version, subdir))
            zig_url = row["zig"]["url"]
            if not zig_url.endswith(".tar.xz"):
                fail("mojo {} ({}): the graph's zig is {}, not a .tar.xz".format(version, subdir, zig_url))
            pinned_file(name = "mojo-{}-{}-zig.tar.xz".format(version, subdir), url = mapped_url(zig_url), sha256 = row["zig"]["sha256"], size_bytes = row["zig"]["size"])
            mojo_closure_rule(
                name = "mojo_{}_compiler".format(v),
                libs = libs,
                package = compiler,
                unpacker = "buildrules//rules/mojo:conda_unpack",
                exec_compatible_with = exec_for_target(),
            )
            _mojo_zig(v, ":mojo-{}-{}-zig.tar.xz".format(version, subdir), zig_url, row["zig"])
            mojo_toolchain(
                name = "mojo_" + v,
                cc_target = row["cc_target"],
                closure_sha256 = row["closure_sha256"],
                closures = row.get("closures", []),
                compiler = ":mojo_{}_compiler".format(v),
                facts = row,
                version = version,
                zig = ":mojo_{}_zig".format(v),
                visibility = ["PUBLIC"],
            )
