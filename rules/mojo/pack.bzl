"""`mojo_conda`: a library as the `.conda` a registry serves (the publisher's side, for fixtures).

`mopm pack` writes one `.conda` per subdir holding `lib/mojo/<import name>.mojoc` and its metadata, named `mojo-<name>-<version>-mojo<Mojo>_0.conda`, where a full
name `<namespace>/<name>` (a package of mopm 0.0.113 and later) is spelled `<namespace>.<name>` (`conda_name`). The registry stand-ins of the
examples use it so that a consumer's lock can name a real package, its sha256 and its size. `mopm pack` is mopm's: this rule
only runs it on the `.mojoc` a `mojo_package` built. (Publishing, which uploads, is not a build action.)

A package that ships a static native library (`[native.<id>] kind = "static"` in its manifest) gives `natives = {"<id>": "<archive target>"}`:
the archive is packed as `lib<id>.a` beside the `.mojoc`, and the package's `.mopm.json` names it. The consumer's `mopm lock` pins the archive's
sha256; the consumer's `mojo_package` takes it out of the `.conda` (rules/mojo/tools/prebuilt_unpack.zig). A provided shared library (`[native.<id>] kind = "shared"`,
`provided = true`) is given the same way, by any target whose output is the shared library: it is packed as `lib<id>.so` for a Linux subdir and `lib<id>.dylib` for
`osx-arm64`, the one name mopm takes for it (`packed_native_name`).

A package that lists programs (`[targets] bins = [{ name = "run", path = "bins/run.mojo" }]`) gives `bins = {"bins/run.mojo": "bins/run.mojo"}`: `mopm pack` reads each
program's source and ships it, so the file is staged below the manifest's directory at the path the manifest writes. `mojo_package` fills it from the unit graph.

A package with generated sources (`[generated.<id>] inputs = ["protos/**/*.proto"]`) gives `generated_inputs = {"protos/a/v1/a.proto": "protos/a/v1/a.proto"}`, each file the
patterns match by its path from the package's directory: `mopm pack` puts each input that lies outside the library directory into the package's source digest
(`source_sha256` of its `.mopm.json`) and refuses one that matches no file, so each is staged below the manifest's directory at that path. `mojo_package` fills it
from the `srcs` of the package's generate units in the unit graph. The generated sources themselves are not staged: they are in the `.mojoc`.
"""

load("//rules/core:platform.bzl", "LINUX_X86_64")
load("//rules:platforms.bzl", "linux_arm64_gate")
load(":exec.bzl", "unit_exec")
load("//rules/cxx:providers.bzl", "NativeArchiveInfo")
load("//rules/native:link.bzl", "check_cxx_link")
load(":providers.bzl", "MojoLibInfo")

def _within(path):
    """`a/b/../c` -> `a/c`; None when the path leaves the directory it starts in."""
    out = []
    for p in path.split("/"):
        if p in ("", "."):
            continue
        if p == "..":
            if not out:
                return None
            out.pop()
        else:
            out.append(p)
    return "/".join(out)

def _own_file(kind, path, here, refuse):
    """The repository path of the file `path` of the package at `here` (a program, or an input of a `[generated.<id>]` table): `path` is normalized from the
    package's directory and may not leave it (a sibling's file is not this package's). None, after `refuse`, when it does or when it is not a path mopm opens
    as written: `bins/../run.mojo` goes through `bins/`, which only exists when something is staged in it, and `bins/run.mojo/` or `bins/run.mojo/.` names a
    directory. Each is refused rather than staged where a filesystem would not find it."""
    at = here or "."
    rel = None if path.startswith("/") else _within(path)
    if not rel:
        refuse("mojo_conda: the {} {} of the package at {} leaves the package directory".format(kind, path, at))
        return None
    if ".." in path.split("/"):
        refuse("mojo_conda: the {} {} of the package at {} goes through a directory with `..`: write the path without `..`".format(kind, path, at))
        return None
    last = path.split("/")[-1]
    if last in ("", "."):
        refuse("mojo_conda: the {} {} of the package at {} ends in `{}`, which names a directory".format(kind, path, at, "/" + last))
        return None
    return (here + "/" if here else "") + rel

def workspace_tree(dir, manifest, members, bins = {}, refuse = fail, generated_inputs = {}):
    """The files `mopm pack` reads, laid out as the repository has them: `{"<repository path>/<file>": <file>}`, and the repository path of the package's mopm.toml.

    `dir` is the package's directory from the repository root ("" for the root itself) and `members` maps each path dependency, as the package's mopm.toml
    writes it (`util`, or `../b` for a sibling), to that package's mopm.toml. mopm reads the manifest of a path dependency at
    `<dir of --manifest>/<path>/mopm.toml`, so the package and every member are put at their own repository paths and a sibling's `..` stays inside the
    tree. (A copied_dir refuses a key that is not normalized, which `../b/mopm.toml` is: keyed by the path as it is written, a sibling cannot be staged.)
    `bins` maps each program of `[targets] bins`, by the path the package's mopm.toml writes (`bins/run.mojo`), to its source: mopm reads that file at
    `<dir of --manifest>/<path>` and ships it, so it is staged at `<dir>/<path>`.
    `generated_inputs` maps each file the `inputs` of the package's `[generated.<id>]` tables name, by its path from the package's directory as mopm expands the
    patterns (`native_files.expand`: `protos/**/*.proto` is each file it matches), to that file: the package's source digest covers each input, and mopm
    reads it at `<dir of --manifest>/<path>`, so it is staged at `<dir>/<path>`. An input that lands on a file already staged (the manifest, a program) is
    that same file of the repository and is staged once. Nothing else of the package is staged: a program imports the package's library, which is the
    `.mojoc` given to `mopm pack`, and the generated sources are in the `.mojoc` too.
    `refuse(message)` is called for a package or member path that leaves the repository, for a program or input path that leaves the package's directory
    (absolute, or climbing out with `..`, or naming the directory itself), goes through a directory with `..` or ends in `/` or `/.`, and for two entries
    other than an input that land on one file (the entry is then left out); by default it fails."""
    tree = {}
    here = _within(dir)
    if here == None:
        refuse("mojo_conda: the package directory {} leaves the repository".format(dir))
        return tree, ""
    own = (here + "/" if here else "") + "mopm.toml"
    tree[own] = manifest
    for path, member in members.items():
        at = _within((here + "/" if here else "") + path)
        if at == None:
            refuse("mojo_conda: the member {} of the package at {} leaves the repository".format(path, here or "."))
            continue
        file = (at + "/" if at else "") + "mopm.toml"
        if file in tree:
            refuse("mojo_conda: the member {} of the package at {} is {}, which is already staged".format(path, here or ".", file))
            continue
        tree[file] = member
    for path, source in bins.items():
        file = _own_file("program", path, here, refuse)
        if file == None:
            continue
        if file in tree:
            refuse("mojo_conda: the program {} of the package at {} is {}, which is already staged".format(path, here or ".", file))
            continue
        tree[file] = source
    for path, source in generated_inputs.items():
        file = _own_file("generated input", path, here, refuse)
        if file != None and file not in tree:
            tree[file] = source
    return tree, own

def pack_workspace(dir, manifest, members = {}, bins = {}, refuse = fail, generated_inputs = {}):
    """What `mopm pack --manifest` is given: None for a package with no members, no programs and no inputs of generated sources, whose manifest is passed
    alone with no workspace (as before `bins` existed); otherwise `workspace_tree`'s `(tree, repository path of the package's mopm.toml)`."""
    if not members and not bins and not generated_inputs:
        return None
    return workspace_tree(dir, manifest, members, bins, refuse, generated_inputs)

def packed_native_name(native_id, subdir, soname = None, file_name = None):
    """The file name `mopm pack --native` is given for the native `native_id` of the subdir `subdir`. An archive is named by the soname its target says (`soname`, from
    `NativeArchiveInfo`), else `lib<id>.a`. A file whose name does not end in `.a` (`file_name`, the target's output) is a shared library, and mopm takes one only as
    `lib<id>.so` (linux-64, linux-aarch64) or `lib<id>.dylib` (osx-arm64)."""
    if soname:
        return soname
    if file_name != None and not file_name.endswith(".a"):
        return "lib{}.{}".format(native_id, "dylib" if subdir.startswith("osx-") else "so")
    return "lib{}.a".format(native_id)

def conda_name(package):
    """The conda package name `mopm pack` gives the package `package`: `mojo-<namespace>.<name>` for a full name `<namespace>/<name>` (mopm's spec/channel.md,
    "Package naming"), `mojo-<name>` for a name before namespaces."""
    return "mojo-" + package.replace("/", ".")

def _impl(ctx):
    lib = ctx.attrs.lib[MojoLibInfo]
    subdir = ctx.attrs.subdir
    out = ctx.actions.declare_output("channel", dir = True)
    manifest = ctx.attrs.manifest
    staged = pack_workspace(ctx.attrs.dir, manifest, ctx.attrs.members, ctx.attrs.bins, generated_inputs = ctx.attrs.generated_inputs)
    if staged != None:
        tree, own = staged
        workspace = ctx.actions.copied_dir("workspace", tree)
        manifest = cmd_args(workspace.project(own), hidden = workspace)
    cmd = cmd_args(
        ctx.attrs.mopm[RunInfo],
        "pack",
        "--compiler",
        ctx.attrs.mojo,
        "--mojoc",
        cmd_args(subdir + "=", lib.mojoc, delimiter = ""),
        "--manifest",
        manifest,
        "-o",
        out.as_output(),
    )
    # A published member whose archive has C++ sources must say `link = ["c++"]` (mopm writes it into the package's metadata, and a consumer's link adds `-lc++` from it): the
    # `link` of the member's library unit is the graph's statement of it. Refused here, where the archive that ships is known, and not in a consumer's link.
    check_cxx_link(str(ctx.label), any([(a.get(NativeArchiveInfo) != None and a[NativeArchiveInfo].cxx) for a in ctx.attrs.natives.values()]), ctx.attrs.link)
    for native_id, archive in ctx.attrs.natives.items():
        # The package's `[native.<id>]`: an archive is `lib<id>.a` in the `.conda` (mopm names the library by the file's name, which must be the soname of the unit: a
        # `native_archive` says its own), a provided shared library `lib<id>.so` or `lib<id>.dylib` by the subdir (`packed_native_name`).
        info = archive.get(NativeArchiveInfo)
        file = archive[DefaultInfo].default_outputs[0]
        named = ctx.actions.copy_file("natives/" + packed_native_name(native_id, subdir, info.soname if info else None, file.basename), file)
        cmd.add("--native", cmd_args("{}={}:".format(native_id, subdir), named, delimiter = ""))
    ctx.actions.run(cmd, category = "mopm_pack", identifier = conda_name(ctx.attrs.package))
    conda = out.project("{}/{}-{}-mojo{}_0.conda".format(subdir, conda_name(ctx.attrs.package), ctx.attrs.version, ctx.attrs.mojo))
    return [DefaultInfo(default_output = conda, sub_targets = {"channel": [DefaultInfo(default_output = out)]})]

_mojo_conda = rule(
    impl = _impl,
    attrs = {
        "lib": attrs.dep(providers = [MojoLibInfo]),
        "manifest": attrs.source(),
        # The package's directory from the repository root, which `members` are laid out around ("" when it is the root). A member's path may start with `..`
        # (a sibling directory): it is staged at its repository path, below the same workspace as the package.
        "dir": attrs.string(default = ""),
        # The manifests of the path dependencies (workspace members) the manifest names: `{"<path as the manifest writes it>": "<their mopm.toml>"}`.
        "members": attrs.dict(attrs.string(), attrs.source(), default = {}),
        # The programs of `[targets] bins`: `{"<path as the manifest writes it>": "<the source file>"}`. `mopm pack` ships each program's source, so it reads
        # the file at that path below the manifest's directory; each is staged there, in the workspace `members` is staged in (a package with a program, or with an input of a generated source, has one
        # even with no members).
        "bins": attrs.dict(attrs.string(), attrs.source(), default = {}),
        # The input files of the package's `[generated.<id>]` tables: `{"<path from the package's directory>": "<the file>"}`, each file a pattern of a table's
        # `inputs` matches, at the path mopm expands it to. `mopm pack` puts each input that lies outside the library directory into the package's source
        # digest and refuses one that is missing, so each is staged at that path, in the same workspace. It is an attribute because the files are inputs of
        # the action: `mojo_package` fills it from the `srcs` of the package's own generate units in the unit graph (mopm's expansion of the patterns, the
        # files the generator is run from), so a package lists nothing twice; a rule that runs `mojo_conda` itself gives them.
        "generated_inputs": attrs.dict(attrs.string(), attrs.source(), default = {}),
        # `[native.<id>]` of the manifest -> the static archive (a `cxx_library[static-pic]`) packed as `lib<id>.a`, or the provided shared library packed as `lib<id>.so` /
        # `lib<id>.dylib` (mopm pack --native).
        "natives": attrs.dict(attrs.string(), attrs.dep(), default = {}),
        # The `link` of the member's library unit in mopm's graph: the system libraries a consumer's final link adds (`[native.<id>] link = [...]` of the manifest).
        "link": attrs.list(attrs.string(), default = []),
        "mojo": attrs.string(),
        "mopm": attrs.exec_dep(),
        # The package's name as its graph says it (a full name `<namespace>/<name>` in a graph of format 6): what the `.conda`'s file name is made from.
        "package": attrs.string(),
        # The conda subdir of the target platform (`linux-64`, `linux-aarch64`, `osx-arm64`): the directory of the channel the `.conda` is in, and the
        # subdir `mopm pack` is told the `.mojoc` and every native archive are built for (rules/mojo/subdirs.bzl).
        "subdir": attrs.string(default = "linux-64"),
        "version": attrs.string(),
    },
)

def mojo_conda(**kwargs):
    # A `target_compatible_with` of the caller is added to the arm64 gate's.
    own = kwargs.pop("target_compatible_with", [])
    _mojo_conda(exec_compatible_with = unit_exec(), target_compatible_with = linux_arm64_gate() + own, **kwargs)

def _holds_impl(ctx):
    out = ctx.actions.declare_output(ctx.attrs.package + ".mojoc")
    natives = ctx.actions.declare_output("natives", dir = True)
    cmd = cmd_args(ctx.attrs.unpacker[DefaultInfo].default_outputs[0], ctx.attrs.conda[DefaultInfo].default_outputs[0], ctx.attrs.package, out.as_output(), "--natives", natives.as_output())
    for soname, archive in sorted(ctx.attrs.natives.items()):
        cmd.add("--native-from", cmd_args("{}=".format(soname), archive[DefaultInfo].default_outputs[0], delimiter = ""))
    for member, source in sorted(ctx.attrs.holds.items()):
        cmd.add("--holds", cmd_args("{}=".format(member), source, delimiter = ""))
    for path, source in sorted(ctx.attrs.source_digest.items()):
        cmd.add("--source-digest", cmd_args("{}=".format(path), source, delimiter = ""))
    if ctx.attrs.sole:
        cmd.add("--sole")
    if ctx.attrs.depends != None:
        if ctx.attrs.depends:
            for dep in ctx.attrs.depends:
                cmd.add("--depends", dep)
        else:
            cmd.add("--no-depends")
    ctx.actions.run(cmd, category = "mojo_conda_holds", identifier = ctx.label.name)
    return [DefaultInfo(default_output = out)]

_mojo_conda_holds = rule(
    impl = _holds_impl,
    attrs = {
        "conda": attrs.dep(),
        # `{"lib<id>.a": <the archive target>}`: the `.conda` must hold `lib/<soname>` with exactly the bytes of that target's file. A shared library is a member of `holds`
        # (`{"lib/lib<id>.so": <its target>}`).
        "natives": attrs.dict(attrs.string(), attrs.dep(), default = {}),
        # `{"<member of the package's payload>": <file>}`: the `.conda` must hold that member with exactly the file's bytes (the source of a program of `[targets] bins`,
        # which `mopm pack` ships at `lib/mojo/<import>.bins/<program name>.mojo`, named by the program, not by its path).
        "holds": attrs.dict(attrs.string(), attrs.source(), default = {}),
        # `{"<path from the package's directory>": <file>}`: the `source_sha256` the package's `.mopm.json` records must be mopm's digest of exactly these files (a
        # line `<sha256> <path>` per file, sorted by path: the manifest, each file below the library directory, each program and each input of a generated source
        # outside it, as `mopm pack` found them in the tree `mojo_conda` staged). Empty, the digest is not checked.
        "source_digest": attrs.dict(attrs.string(), attrs.source(), default = {}),
        # The package's import name (the name after the `/` of a full name): its `.mojoc` is `lib/mojo/<import name>.mojoc` in the `.conda`.
        "package": attrs.string(),
        # `sole`: the `.conda` holds nothing under `lib/mojo/` but the package's own `.mojoc`, `.mopm.json` and programs (`lib/mojo/<import>.bins/`) (a package packed from a workspace holds none of
        # its siblings).
        "sole": attrs.bool(default = False),
        # `depends`: the dependencies the `.conda` records after the compiler, exactly and in order, each as conda spells it (`"mojo-<name> <range>"`); `[]` is
        # none. Unset, they are not checked.
        "depends": attrs.option(attrs.list(attrs.string()), default = None),
        "unpacker": attrs.exec_dep(default = "buildrules//rules/mojo:prebuilt_unpack"),
    },
)

def mojo_conda_holds(**kwargs):
    """The `.conda` of `mojo_conda` holds each native library at `lib/<soname>` with the bytes the build made: unpacked by `prebuilt_unpack`, which refuses a
    member that is missing, empty, a link, or whose sha256 is not that of the file. `holds` does the same for any other member of the payload, such as the
    source of a program, and `source_digest` holds the package's recorded source digest to the files it names. Building it is the check. With `sole = True` it also refuses a `.conda`
    that holds a file of another package under `lib/mojo/`, and with `depends = [...]` one whose recorded dependencies are not those, exactly."""
    _mojo_conda_holds(exec_compatible_with = LINUX_X86_64, **kwargs)
