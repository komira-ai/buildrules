# examples/mojo

    ws/                    app -> util -> base: three workspace members, each a package of its own (mopm.toml, mopm.lock, BUCK)
      util/base/           the leaf; util/ imports it; ws/ (app) imports util and the registry package cnative
    registry/cnative/      the publisher's side of cnative: a Mojo package over a C library
    registry/conda_bins/   a package with two `[targets] bins` programs (mopm 0.0.101): its `:conda` is `mopm pack`, which reads each program's source, so `mojo_conda` stages them (`bins`, rules/mojo/pack.bzl) from the unit graph; `:conda_holds` requires each in the `.conda` under the program's name (below)
    registry/probe_sys/    the publisher's side of probe_sys: a `-sys` package (an empty Mojo module over a static C library) that needs base_sys's
      base_sys/            the other `-sys` package, a workspace member of probe_sys
    namespaced/            two packages of mopm 0.0.113 (`example/nsuser` over the member `example/nsshim`, which builds a C shim): unit graph format 6, full names, import names
    nsreg/                 imports `example/nsshim` from the registry stand-in (the `.conda` of namespaced/nsshim:conda): a prebuilt unit of format 6, `:prebuilt_nsshim`
    sys_app/               imports probe_sys from the registry stand-in: both static archives come out of the `.conda` files, with no `natives` in its BUCK file; its test takes both arms of a decision in the library, so the package has branch records of its own through the native link and a `coverage_floor.txt` of `lines 100.00` and `branches 100.00`
    generated/             user -> lib: `lib` is a package whose library is committed generator output at `generated/gen_lib` (`[targets] lib = { path = "generated/gen_lib" }`), not at `src/gen_lib`; `user` imports it as a sibling (`{ path = "../lib" }`). The target of its library is named from the directory of its own `mopm.toml`, which `user`'s table records; `:conda` of each is `mopm pack` of that layout. `user` carries `:sync_check` for both tables
    generated_root/        `example/greeting_user` over the member `greeting_proto/`, a library that is wholly a generator's output (`[targets] lib` and `[generated.greeting_proto]`'s `out` both `generated/greeting_proto`, nothing committed below it, as a protobuf package is): its library has no source of its own, `:greeting` runs `generator/`'s `greeting_gen` into the directory its compile stages as the library's root, its test compares the compiled greeting with `greeting.txt`, and its `:coverage` counts nothing (`:coverage_counts_nothing`). The user's table holds the member's generate unit by identity only, without its input and key. `greeting_proto:conda` is `mopm pack` with the input `greeting.txt` staged (`generated_inputs`, rules/mojo/pack.bzl), and `:conda_holds` requires its source digest to be that of the manifest and `greeting.txt`
      edited_input/        `greeting_proto` packed with other bytes for `greeting.txt`: its `:conda_holds` requires the digest of those bytes, so the recorded digest follows the input
    generator/             a package whose library has a submodule a generator writes in the build and nothing commits (`[generated.greeting]`; docs/contract.md, section 12.15): its unit graph is format 8 with a generate unit whose input is `greeting.txt`; `:greeting` runs `greeting_gen` (Zig, `gen.bzl`) into the directory `mojo_package(generated = {...})` gives the library's compile as `--generated`, and the test compares the compiled greeting with `greeting.txt` staged as its data
    sibfake/chain/         a -> b -> c: every dependency is a sibling directory (`{ path = "../b" }`), not a directory below its user. `a` names only `b`; its `mopm.lock` records `c` too, and its table holds `b` and `c` by identity
    sibfake/diamond/       top -> (left, right) -> bottom: `bottom` is one unit of `top`'s graph with two dependents, and names two `[native-dependencies]` with `mode = "load"` (lz4, zlib): its `.conda` records them as `libzlib` and `lz4-c >=1.9.3` (`:conda_holds`, mopm 0.0.43 and later)
                           Every package of both has a `:conda` (`mojo_package(conda = True)`: `mopm pack` with the sibling manifests staged at their repository paths) and a `:conda_holds`, which requires the `.conda` to hold the package alone and to record each sibling as a versioned dependency (`{ path = "../b", version = "0.1" }` in the manifest)
                           Each table is mopm's own output for `plan --unit-graph --locked --workspace-root <the repository root>` (`"workspace_root": True`; the paths of the graph start at the repository root, and a
                           test unit's id names its file from there), held to it by `:table`, which is in //ci:mojo_tables. The path dependencies are held by identity only; a leaf's table also holds the `key` of its units
    sibfake/stale/         RED BY DESIGN: `chain_stale` synced when `chain/c` was 0.2.0; its library is built from 0.1.0, so analysis of `:lib_ungated` must stay red (ci/negative.bzl, CASES)
    load_native/           a package whose two tests open shared libraries by their bare names (`mode = "load"`: SQLite, Brotli): its unit graph is written by hand in format 3 (`system_libs`: the conda-forge files for linux-64 and osx-arm64, each with the libraries it needs; `loads` on each test), so the runs are given the pinned libraries on their library path and pass on a worker that has none (docs/contract.md, section 12.11). Its `:table` is not held (ci/all.bzl: the pinned mopm prints no format 3 yet); `ci/mojo_syslibs` proves the same wiring without a Mojo compiler
    copy_of_base/          base's sources at another path; `:same_bytes` fails unless the two `.mojoc` files are equal
    loopback/              `subdirs` (the same manifest and sources) with `mojo_package(access = ["loopback"])`: built for macOS its test runs and `:lib` go to the Mac platform whose jobs may bind Unix sockets, the rest as `subdirs` (docs/contract.md, section 12.16; held by ci/tool_exec.bzl and ci/exec_select.bzl). Not in a macOS leg
    member_native/         cshim_user -> cshim: two members; cshim has a C shim of its own (`[native.shim]`), built by `mojo_package` (`:native_shim`), linked into both members' tests and packed into `cshim:conda`
    member_native_macos/   `member_native` at mopm 0.0.73, whose lock has a graph per conda subdir: built for macOS arm64 the shim is compiled for `aarch64-macos` by the pinned zig and linked into the tests of both members on the macOS worker (ci/native_macos.bzl holds the compile's target and CPU for macOS arm64 and linux x86_64); `mojo_sync` writes its tables
    rooted/native/         a package below the repository root with a C library of its own (`[native.shim]`) and a rooted graph: the unit's sources and headers are named `examples/mojo/rooted/native/native/rshim.c`, and `:native_shim` is built from the files below the package
    shared_native/         a package with two shared libraries of its own that rules of the build make (`[native.<id>] kind = "shared"`, `provided = true`, mopm 0.0.151): `natives` supplies each by its linux-64 name; the test links `libsdk.so` and opens `libengine.so` by its bare name, both found in `lib/` beside the binary, and the instrumented binary of branch coverage links only the first; `:conda_holds` requires the `.conda` to hold both as `lib/lib<id>.so`. Linux x86_64 (the libraries are glibc ones)
    rooted/data/           a package below the repository root with a rooted graph whose `test_data` names its test as the package does (`tests/test_rooted_data.mojo`); its test reads the staged file
    copy_of_cshim/         cshim's C at another path; `:same_bytes` fails unless the two archives are equal
    installed/             a package whose tests run in the installed layout (`test_layout = "installed"`; docs/contract.md, section 12.9): each test from a fresh root, its binary at `<root>/bin/<exe>`, its data under `<root>/share`, `<root>` as the working directory, and a private `TMPDIR`, `TEST_TMPDIR` and `HOME`; the library finds its own files from `/proc/self/exe`; in `:ci` and `:coverage`, with branch records like any package (its instrumented binary is run from the installed tree too) and a `coverage_floor.txt` of `lines` and `branches`
    reexport/              a package whose `__init__.mojo` only re-exports (a docstring and `from .ops import ...`): the Mojo coverage report omits it and `:coverage` lists it `0/0`, and so it does `aliases.mojo`, a file of `comptime` aliases only; `ops.mojo` has two decisions (an `if` and a `for`, 4 of 4 branch arms), so its `coverage_floor.txt` has a `branches` figure
    branch_shapes/         three valid constructs the branch classifier once refused (a Bool converted to an Int, a per-lane `if` in an unrolled `comptime for` in two widths, an `and` of target queries), one test each; every line and branch arm is covered, so its `coverage_floor.txt` is `lines 100.00` and `branches 100.00` (rules/coverage/branch/README.md, "Bool to Int", "Unrolled loops", "Folded conditions")
    build_setting/         a package that says where its programs run (`[build] runs-on = "machine"`, `host = "owned"`, mopm 0.0.159; docs/contract.md, section 12.14): its unit graph is format 7 and the profile of its program and its test says the setting, which `mopm unit build` writes as `-D MOPM_RUNS_ON` and `-D MOPM_HOST` (the test asserts the place is defined, and a host exactly on a machine); a target platform with `runs_on_<place>` or `host_<host>` gives the program and the test `--runs-on`, `--host`, each a configured target with its own output (ci/build_setting.bzl; `//ci:build_setting_programs` builds and runs the program here and for two places, each held to its line)
    mojo13/                a package whose default Mojo is 1.3.0 (mopm 0.0.168): it builds and tests with `toolchains//:mojo_1_3_0`, the toolchain its sync writes to toolchains/mojo_pins.bzl, and its library calls `String.find`, which returns an `Optional[Int]`, and `pow` with a modulus, both only in Mojo 1.3.0, so no older compiler builds it
    partial/               a package whose test runs one arm of a function (60.00% of its lines, one of the two arms of its `if`: 50.00% of its branches), with a `coverage_floor.txt` of exactly that: its `:coverage_floor` is green
    uncompiled/            a library with a function no test calls (`never_called`) and a source marked `@generated` that nothing imports: `:coverage` counts the function's lines and decision words as found and not hit (`rules/coverage/tools/mojo_src.zig`) and leaves the generated source out; no floor file
    uncompiled_gate/       a library whose `entry` calls an inlined function and has a `comptime if False` arm that is the only use of another: `:coverage` leaves the gated function out and lists it (`:coverage[excluded_uncompiled]`), counts the inlined function nobody calls and the function nobody uses, and keeps the compiler's record of the inlined one a test reaches (`uncompiled_gate_test.zig`)
    unmeasured/            a library with a source kcov records no line of (`fast.mojo`: every function is `@always_inline("nodebug")`) and a `coverage_unmeasured.txt` that lists it with its reason: `:coverage` accepts it, prints `unmeasured: <path>: <reason>` and counts it in no total and no floor (`rules/coverage/tools/cov_unmeasured.zig`, `unmeasured_test.zig`, `:unmeasured`)
    uncompiled_lean/       `uncompiled` with the test of `clamped` deleted: the same lines and branch arms are found (the lines of `clamped` the source has but the compiler gave no record for are found as well), fewer are hit, so both percentages are lower (`uncompiled_test.zig`, `:uncompiled`)
    testdata/              a package whose tests read files and variables the build gives them (`test_data`, `test_env`; docs/contract.md, section 12.9): a golden file, a third-party `.thrift`, a library source, and a program another target built, staged with its executable bit; in `:ci` and `:coverage`, and its branch run is given the same files and variables. No decision in its code, so no branches figure: its `coverage_floor.txt` is `lines 100.00` alone
    test_defines/          a package whose tests are built with compile-time defines (`test_defines = {"BR_TEST_FLAG": True, "BR_TEST_LEVEL": 3, "BR_TEST_NAME": "probe"}`; docs/contract.md, section 12.9): `-D NAME=value` on the test build, the kcov build and the branch run's bitcode, and on nothing else. Its tests assert that each define is on, that a name nobody gave is not, and that the library's code (a module-level `comptime` gate, a function, a generic function) reads the define of the test build that imports it, though the library's own `.mojoc` is built without any; in `:ci` and `:coverage`
    coverage_floors/       the same `:coverage` held to a line floor and a branch floor above it (each fails, "coverage fell"), to a floor with no `branches` figure, and `testdata`'s to a floor with a `branches` line it has nothing to hold (each fails, saying why; ci/negative.bzl, COVERAGE_REDS), and to a line floor and a branch floor below it (each passes, with a hint that the floor may be raised; built by //ci:mojo). That every example is instrumented for branches (`ws` and `sys_app` link native libraries, which the instrumented link is given) is held there too (`BRANCH_PACKAGES`)
    coverage_records_test.zig  `:coverage`, `:coverage[reports]` and `:coverage[branches]` of `reexport` and `partial` held to each other, file by file, and the branch records and rows of `testdata`, `sys_app` and `ws` (`:coverage_records`)
    reexport_unused/       KNOWN DEFECT: the same plus a function nothing calls; `:coverage` must stay red with "is in no report" (ci/negative.bzl, COVERAGE_REDS)
    mopm-toolchain.toml    the versions every package here is built with (found by walking up)

    buildrules mojo sync               # after a change to a mopm.toml, mopm.lock, mopm-toolchain.toml or any source
    buck2 build //examples/mojo/ws:ci //examples/mojo/ws:coverage
    buildrules mojo check              # offline

`build_setting/`'s library has one function, `place_line`, the line its program `where` prints for the place and host its compile was given
(`tests/test_build_setting.mojo` holds these two lines):

    from build_setting import place_line

    place_line("machine", "owned")    # "runs-on machine, host owned": the package's own setting
    place_line("aws-lambda", "")      # "runs-on aws-lambda": a place that is not a machine has no host

`//ci:build_setting_programs` (ci/build_setting.bzl) runs `where` as the target platform builds it and as it is built for AWS Lambda and for Cloud Run, and
holds each to its line (`runs-on machine, host owned`, `runs-on aws-lambda`, `runs-on cloud-run`).

On a machine that may not run a built binary, `mojo_sync` (rules/mojo/sync.bzl, docs/contract.md section 12.10) is the same sync as a farm action. `sibfake/chain/a` and `sibfake/diamond/top` carry it:
`buck2 build //examples/mojo/sibfake/chain/a:sync_check` is red unless the committed `buildrules.mojo.lock.bzl` and `buildrules.mojo.bzl` are what a sync writes now, and
`buck2 run //examples/mojo/sibfake/chain/a:sync` (from the repository root) writes them into the tree.

`member_native/` and `member_native/cshim/` hold graphs (`buildrules.mojo.lock.bzl`) in the shape of unit graph format 2 (a `native:<package>/<id>` unit and `built` entries,
spec/unit-graph.md of mopm), which the pinned mopm prints (`:table` holds each to its output). Their tests, coverage and `cshim:conda_holds` are built by `//ci:mojo`.

`mopm.lock` files are written by hand here: `mopm lock` needs a registry even for path dependencies, and the lock of `ws/` names a registry package.
`ws/mopm.lock` records the `cnative` package as it would come from a registry: the URL, sha256 and size of the `.conda` that
`buck2 build //examples/mojo/registry/cnative:conda` makes with `mopm pack`, and the sha256 of `libcnative.so.1` (`:libcnative`, built by rules/cxx).
When `cnative`'s sources change, rebuild both, put the new sha256 and size in `ws/mopm.lock` and run `buildrules mojo sync`.

`sys_app/mopm.lock` records `base_sys` and `probe_sys` the same way, and also what `mopm lock` writes for a package with a static native library: the sha256 of the archive
(`lib/libbase_sys.a` and `lib/libprobe_sys.a` of the `.conda`, which are the archives `:native_base_sys` and `:native_probe_sys` that `mojo_package` builds from each package's `[native.<id>]`), its `kind`, and probe_sys's `needs`.
Build the two `:conda` targets (`registry/probe_sys:conda`, `registry/probe_sys/base_sys:conda`) and the two archives, put the four sha256 and the two sizes in the lock, and run `buildrules mojo sync`:
a lock that disagrees with a `.conda` fails the download's check, and one that disagrees with an archive fails `prebuilt_unpack` (a hash that differs) before anything is linked.

`nsreg/mopm.lock` (lock_version 3) records `example/nsshim` the same way: the sha256 and size of `namespaced/nsshim:conda`, `mojo-example.nsshim-0.1.0-mojo1.0.0_0.conda` under the
channel of the namespace (`https://conda.mopm.dev/example/`), and the sha256 of `lib/libnsshim.a`. When nsshim's sources change, rebuild both and update the lock.

The URL in the lock is a placeholder channel; a machine that has the file points the download at it in the `.buckconfig.local` of the cell that declares it, for example
`[buildrules] url_map = https://conda.mopm.dev/=http://mirror.invalid/channel/` in the root `.buckconfig.local` (the sha256 is still checked). The mopm tarball
(`rules/mopm/pins.bzl`, the published mopm 0.0.48) is a download of the `toolchains` cell from its release URL and needs no mirror.

`registry/conda_bins` is a library with two programs that use it. The library (`src/conda_bins/__init__.mojo`) is one function, and its test holds `add_one(41) == 42`:

    from conda_bins import add_one

    def main():
        print("hello", add_one(41))   # bins/hello.mojo, the program `hello`: prints "hello 42"

`mopm.toml` lists `bins = [{ name = "hello", path = "bins/hello.mojo" }, { name = "greet", path = "bins/tools/say.mojo" }]`. `buck2 build //examples/mojo/registry/conda_bins:conda_holds`
packs the package and requires `lib/mojo/conda_bins.bins/hello.mojo` and `lib/mojo/conda_bins.bins/greet.mojo` in the `.conda`, each the bytes of its source.

`generator` is a library one of whose submodules is written in the build. `[generated.greeting]` in its `mopm.toml` names the generator, its input `greeting.txt`
and its `out`, `src/generator/greeting`; nothing below `out` is committed. The BUCK file runs the generator and gives its directory to the library's compile:

    # gen.bzl: greeting_gen writes __init__.mojo and text.mojo; it runs on Linux x86_64, whatever the target platform.
    greeting_dir(name = "greeting", input = "greeting.txt", tool = ":greeting_gen", exec_compatible_with = LINUX_X86_64)
    mojo_package(
        path = ".",
        generated = {"generate:example/generator/greeting": ":greeting"},
        test_data = {"*": {"greeting.txt": "greeting.txt"}},
    )

A user imports the generated function and the hand-written one alike:

    from generator import exclaimed, greeting

    def main():
        print(greeting())    # "hello from greeting.txt", the line of greeting.txt
        print(exclaimed())   # "hello from greeting.txt!", from src/generator/__init__.mojo

Edit `greeting.txt` and the next build runs `greeting_gen` again and compiles the library from its new output. `buck2 run //examples/mojo/generator:sync` writes only the
new digest of `greeting.txt` into the table: the sync runs no generator.
