"""`native_library`: a C, C++ and assembly static library, from the package's files and a pinned upstream archive, built by the pinned zig for the target platform.

    native_library(
        name = "zlib",
        upstream = {"url": "https://zlib.net/fossils/zlib-1.3.1.tar.gz", "sha256": "...", "size": 1512791, "strip": "zlib-1.3.1", "files": ZLIB_FILES},
        srcs = ZLIB_SRCS,
        includes = ["."],
        exported_includes = ["."],
        cflags = ["-O3", "-DZ_HAVE_UNISTD_H"],
    )

builds, in the calling package:

    :zlib_upstream_download<ext>, :zlib_upstream   the pinned download, and the files of `upstream.files` as one tree (an input of every compile)
    :zlib_cxx                                      the `cxx_library` of the sources
    :zlib_archive                                  its `native_archive`: `libzlib.a`, behind the checks of rules/cxx/archive
    :zlib_unprefixed_cxx, :zlib_unprefixed, :zlib_prefix   only with `prefix`: the library as it is, and the renaming header made from its archive
    :zlib                                          the archive with `NativeLibraryInfo` (rules/cxx/providers.bzl)

and the default output of `:zlib` is the one static archive `libzlib.a`. `:zlib[graph]` is the index of the library's C and C++ sources and headers (`srcs`, `hdrs` and
`exported_headers`; assembly is left out) and its `public.syms`, which follows the `public.syms` of its `deps` and `exported_deps` (rules/graph/README.md).

What each argument is, and what may differ per platform:

    upstream           a pinned tarball: `url` (https), `sha256`, `size` (bytes), `strip` (the directory every file is below), `files` (the explicit list staged; nothing else is). The download is keyed by its content digest (sha256 and size), not by the url: another url for the same bytes re-runs nothing, a wrong url is noticed only when the blob is not in the cache.
    srcs               sources: a file of `upstream.files` (a path in the tree) or a file of the package. `.c`, `.cc .cpp .cxx .c++` (C++) and `.S .s` (assembly, assembled
                       by the pinned zig).
    hdrs               headers of the package the sources include (private): a list, or a dict `{"<include name>": "<file>"}` (a header of an SDK is included as `<CommonCrypto/CommonRandom.h>`).
    exported_headers   headers of the package a dependent includes: a list, or a dict `{"<include name>": "<file>"}`.
    includes           directories of the upstream tree given to this library's compiles as -I (`.` is the tree).
    exported_includes  directories of the upstream tree given to a dependent's compiles as -I, and to those of its dependents that re-export (`exported_deps`).
    cflags, cxxflags, asm_flags   flags of the C, the C++ and the assembly compiles, after the defaults (-O2), so a later -O3 wins.
    deps               other `native_library` targets: this library's compiles see their exported headers and includes, and a program that links this library links their archives too: they end its link line, after the archives of its unit graph and before the C++ runtime, a library before the libraries it calls into, each once, a shared one after its last user (rules/native/link.bzl, rules/mojo/unit.bzl).
    exported_deps      like `deps`, and a dependent of this library sees their exported headers too.
    cxx_runtime        optional statement of what the sources are: true when any source is C++ (a program that links the library must name `c++` in the `link` of its unit (a field of the mopm unit graph), and then links the C++ runtime once); a statement that
                       is not what the sources are is refused. The value is derived from the sources whether it is stated or not.
    soname             the archive's file name (default `lib<name>.a`).
    asm_split          paths of `.S` sources (a directory ending in `/`, or one file ending in `.S`; a pattern that stops inside a name is refused) whose preprocessed text has its `;` turned into line breaks before it is assembled. Mach-O arm64 assembly reads `;` as a
                       comment, so a macro of `;`-joined instructions (s2n-bignum's) keeps only its first instruction: it assembles and computes the wrong result. The toolchain's compiler runs
                       the library's flags with `-E` (rules/native/asm_split.bzl), the text is split (rules/cxx/asm_split.zig) and assembled as assembly; it runs on every platform for the named sources, so a `;` that is not a statement separator there (inside a `.ascii` string, or a `#` comment on x86) breaks the assemble, loudly. A `.S` that includes a header the library ships as its own `exported_headers` (or a dependency does) fails with "file not found": only `hdrs`, the upstream `includes` and the dependencies' `exported_includes` are on its include path. A pattern that begins no source is refused. A named source must be a `.S` file.
    prefix             `{"name": "p", "min": N}` (and `"strip"`): every global symbol the library defines is renamed to start with `p` (aws-lc's style `p_name`, or the strip style),
                       C and assembly, ELF and Mach-O alike, and the archive check holds that nothing defined lacks the prefix and nothing refers to a replaced name. The library is
                       built as it is (`:<name>_unprefixed`), the names its archive defines are written as a header (`:<name>_prefix`: `#define name p_name`, and for the underscored
                       names the assembly of a Mach-O library carries `#define _name _p_name`), and it is built again with the header included. `min` is the least number of
                       symbols it defines. `cxx_namespaces` (identifiers that do not start with a digit, never `std`) names C++ namespaces whose mangled names the library may define without the prefix, because a header of macros cannot rename them (archive_check --cxx-namespace). `extra_symbols` names the symbols the library refers to and does not define (a weak hook a program defines: aws-lc's `OPENSSL_memory_*`),
                       which the prefix renames too; derived names cover only what the archive defines. The compiler-rt builtins the library defines (`__umodti3` and its kin, an exact list in archive_check) are not renamed and are not held to the prefix; `allow` names symbols that may stay UNDEFINED, never one that may lack the prefix.
    validate           False makes the archive check an output of the target and not a validation: for tests that need the failure to be one failed action (ci/faulty). Leave it True.
    target_compatible_with   as for any target, on every target the macro makes.
    allow              symbols the archive check may find undefined (something it cannot see provides them).

`srcs`, `hdrs`, `exported_headers`, `includes`, `exported_includes`, `cflags`, `cxxflags` and `asm_flags` may each be a `select()` (or a list plus one) on the target platform's OS and CPU:
`buildrules//platforms:linux`, `:macos`, `:x86_64`, `:aarch64` are separate constraint values, and `:is_linux_x86_64`, `:is_macos_aarch64`, ... select a pair (platforms/BUCK).
Every arm is checked.

For macOS arm64 the pinned zig, on the linux execution platform, compiles for `aarch64-macos` at its generic arm64 CPU (rules/cxx/toolchain.bzl); the C++ runtime a program then links is the host's libc++.
"""

load("//rules:isa.bzl", "ISA_LEVELS", "ZIG_X86_64_BASELINE", "isa_select")
load("//rules/core:pinned_file.bzl", "pinned_file")
load("//rules/core:platform.bzl", "LINUX_X86_64", "by_os_cpu")
load("//rules/cxx:archive.bzl", "archive_files")
load("//rules/cxx:defs.bzl", "prefix_header")
load("//rules/cxx:native.bzl", "native_archive")
load(":asm_split.bzl", "asm_split_rule", "split_name")
load(":checks.bzl", "archive_extension", "check_asm_split", "check_asm_split_matched", "check_has_sources", "check_prefix", "check_sources", "check_upstream", "cxx_label", "is_split")
load(":library.bzl", "native_library_rule")

def _baseline():
    """The CPU flag of the platform's baseline (as rules/cxx/native.bzl): a library other people link must run on any machine of the family."""
    return by_os_cpu({
        "macos_aarch64": ["-mcpu=generic"],
        "DEFAULT": isa_select(lambda l: [ZIG_X86_64_BASELINE] if ISA_LEVELS[l]["family"] == "x86_64" else ["-mcpu=generic"], [ZIG_X86_64_BASELINE]),
    })

def _each(x, f):
    """`f` over the list or dict `x`, or over every arm of the `select()` it is (or is part of)."""
    if type(x) in ("selector", "Select", "select"):
        return select_map(x, f)
    return f(x)

def native_library(
        name,
        srcs = [],
        hdrs = [],
        exported_headers = [],
        includes = [],
        exported_includes = [],
        cflags = [],
        cxxflags = [],
        asm_flags = [],
        asm_split = [],
        upstream = None,
        prefix = None,
        deps = [],
        exported_deps = [],
        cxx_runtime = None,
        soname = None,
        target_compatible_with = None,
        allow = [],
        validate = True,
        file_prefix = None,
        visibility = ["PUBLIC"]):
    who = "{}:{}".format(native.package_name(), name)
    files = []
    tree = None
    if upstream != None:
        check_upstream(who, upstream)
        files = list(upstream["files"])
        ext = archive_extension(upstream["url"])
        pinned_file(
            name = name + "_upstream_download" + ext,
            url = upstream["url"],
            sha256 = upstream["sha256"],
            size_bytes = upstream["size"],
        )
        archive_files(
            name = name + "_upstream",
            exec_compatible_with = LINUX_X86_64,
            archive = ":" + name + "_upstream_download" + ext,
            files = files,
            one_tree = True,
            strip_prefix = upstream.get("strip", ""),
            visibility = visibility,
        )
        tree = ":" + name + "_upstream"

    # Every arm of every list is checked, against the upstream files and the list's own kind.
    def checked(kind, value):
        def f(v):
            check_sources(who, files, kind, v)
            return v

        return _each(value, f)

    src_parts = []
    check_asm_split(who, asm_split, [])

    def record(v):
        check_asm_split(who, asm_split, v)
        src_parts.append(v)
        return v

    _each(srcs, record)
    check_has_sources(who, src_parts)
    check_asm_split_matched(who, asm_split, src_parts)
    srcs = checked("srcs", srcs)
    hdrs = checked("hdrs", hdrs)
    exported_headers = checked("exported_headers", exported_headers)
    includes = checked("includes", includes)
    exported_includes = checked("exported_includes", exported_includes)

    def source_label(s):
        return "{}[{}]".format(tree, s) if s in files else s

    def plain(l):
        return [source_label(s) for s in sorted(l) if not is_split(asm_split, s)]

    def split(l):
        return [source_label(s) for s in sorted(l) if is_split(asm_split, s)]

    def split_names(l):
        return [split_name(s) for s in sorted(l) if is_split(asm_split, s)]

    def tree_flags(dirs):
        return ["-I$(location {}){}".format(tree, "" if d == "." else "/" + d) for d in dirs]

    if file_prefix == None:
        file_prefix = native.package_name()

    # The compiler records the paths it was given (__FILE__, assert); the package and the tree are mapped to fixed names so a copy of the library built at another
    # path gives the same bytes.
    ffile = ["-ffile-prefix-map={}=.".format(file_prefix)] if file_prefix else []
    if tree:
        ffile.append("-ffile-prefix-map=$(location {})=upstream".format(tree))

    # Flags of a language come before the target's `compiler_flags`, which the prelude puts last, so the defaults are the first of each language's own.
    base = _baseline()
    c_flags = ["-O2", "-fno-sanitize=undefined"] + base + cflags
    cxx_flags = ["-O2", "-fno-sanitize=undefined", "-std=c++17"] + base + cxxflags
    asm_all = base + asm_flags

    compat = {"target_compatible_with": target_compatible_with} if target_compatible_with else {}
    soname = soname or "lib{}.a".format(name)
    if prefix != None:
        check_prefix(who, prefix)

    def library(lib_name, header = None):
        # The sources `asm_split` names are preprocessed and split by a rule of their own (rules/native/asm_split.bzl) and compiled as the `.s` files it makes.
        split_target = lib_name + "_asmsplit"
        if asm_split:
            asm_split_rule(
                name = split_target,
                srcs = _each(srcs, split),
                names = _each(srcs, split_names),
                hdrs = _each(hdrs, lambda l: l if type(l) == "dict" else {h: h for h in l}),
                flags = base + asm_flags + (["-include", "$(location {})".format(header)] if header else []) + _each(includes, tree_flags),
                deps = deps + exported_deps,
                visibility = visibility,
                **compat
            )
        native.cxx_library(
            name = lib_name,
            srcs = _each(srcs, lambda l: plain(l) + [":{}[{}]".format(split_target, n) for n in split_names(l)]),
            headers = _each(hdrs, lambda l: l if type(l) == "dict" else sorted(l)),
            exported_headers = exported_headers,
            # A header is included by the name it is given (`exported_headers = {"zlib.h": ...}`); the prelude otherwise puts the package path in front.
            header_namespace = "",
            deps = [cxx_label(d) for d in deps],
            exported_deps = [cxx_label(d) for d in exported_deps],
            preprocessor_flags = ffile + (["-include", "$(location {})".format(header)] if header else []) + _each(includes, tree_flags),
            exported_preprocessor_flags = _each(exported_includes, tree_flags),
            lang_compiler_flags = {
                "assembler": asm_all,
                "c_cpp_output": c_flags,
                "cxx_cpp_output": cxx_flags,
            },
            preferred_linkage = "static",
            visibility = visibility,
            **compat
        )

    # What the `[graph]` of the archive indexes: the sources (an upstream file by its label in the tree) and the headers of the package, which are files or the files of a dict.
    def graph_files(l):
        return [source_label(s) for s in sorted(l)]

    def graph_headers(l):
        return sorted(l.values()) if type(l) == "dict" else sorted(l)

    graph_srcs = _each(srcs, graph_files) + _each(hdrs, graph_headers) + _each(exported_headers, graph_headers)

    def archive(archive_name, lib, archive_soname, **more):
        native_archive(
            name = archive_name,
            graph_srcs = graph_srcs,
            lib = ":" + lib + "[static-pic]",
            soname = archive_soname,
            sources = srcs,
            needs = deps + exported_deps,
            allow = allow,
            # The prelude archives the objects in the order of `srcs`, and a `select()` of lists cannot be sorted by the name of the object each makes.
            members_any = True,
            visibility = visibility,
            **dict(compat, **more)
        )

    if prefix == None:
        library(name + "_cxx")
        archive(name + "_archive", name + "_cxx", soname, validate = validate)
    else:
        # The library with its own names, which nothing links: the symbols its archive defines are the names the header renames. Its check is the action that lists
        # them. The header renames the C names and, for a Mach-O library, the underscored names its assembly carries (`macho_asm`); the library built again with the
        # header included is the one checked to define nothing without the prefix (and to refer to no replaced name).
        library(name + "_unprefixed_cxx")
        archive(name + "_unprefixed", name + "_unprefixed_cxx", soname.removesuffix(".a") + ".unprefixed.a", validate = False)
        prefix_header(
            name = name + "_prefix",
            defined = ":" + name + "_unprefixed[symbols]",
            header = name + "_prefix_symbols.h",
            min_symbols = prefix["min"],
            prefix = prefix["name"],
            strip = prefix.get("strip", ""),
            extra_symbols = prefix.get("extra_symbols", []),
            style = "strip" if prefix.get("strip") else "boringssl",
            macho_asm = True,
            exec_compatible_with = LINUX_X86_64,
            visibility = visibility,
            **compat
        )
        library(name + "_cxx", ":" + name + "_prefix")
        archive(
            name + "_archive",
            name + "_cxx",
            soname,
            validate = validate,
            prefix = prefix["name"],
            min_prefixed = prefix["min"],
            original_names = [":" + name + "_prefix[symbols]"],
            cxx_namespaces = prefix.get("cxx_namespaces", []),
        )
    native_library_rule(
        name = name,
        archive = ":" + name + "_archive",
        deps = deps,
        exported_deps = exported_deps,
        exported_includes = exported_includes,
        include_tree = tree,
        cxx_runtime = cxx_runtime,
        visibility = visibility,
        **compat
    )
