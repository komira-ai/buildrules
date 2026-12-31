# blackbox

A black-box test as one `buck2 test` target: a base image, the packages put onto it (the service under test and every fake the test wants), and a
driver run in it once they are there. The target carries its own remote-execution properties and runs on the farm. A test whose service needs a
machine of its own books a VM in place of the base image (below, "A VM: `vm_image`").

```
load("@buildrules//rules/blackbox:defs.bzl", "blackbox_test")
```

This directory holds the rule (`defs.bzl`, `checks.bzl`), the runner `blackbox_run` (the Zig sources below, `BUCK`), the toy that proves it
(`toy/`, `tests/`) and its tests.

## A service repository's test

```
blackbox_test(
    name = "store_blackbox",
    # The base image, by digest (a tag is refused). Today, the farm's one base image (below).
    image = "docker://docker.io/library/ubuntu@sha256:<64 hex digits>",
    # The packages put onto the image, in this order: the service under test, then the fakes. Each is pinned, or built in the same build.
    packages = [
        {
            "url": "https://github.com/<owner>/<repo>/releases/download/v1.4.0/store_1.4.0_amd64.deb",
            "sha256": "<64 hex digits>",
            "size": 8812345,
            # A release passes the package it is about to publish by these keys (below).
            "candidate": "store",
        },
        "//tests/fakes:object_store_deb",
    ],
    # The program run once the packages are on the image; the test is its status.
    driver = "//tests/blackbox:store_driver",
    # The devices the job is asked for; none by default (below, "A FUSE mount").
    devices = [],
    # Where it runs: linux-x86_64 (the default) or macos-arm64 (below, "A Mac job").
    platform = "linux-x86_64",
    # What a selection finds it by: `blackbox-scheduled` runs it daily and in each release before it is archived (below).
    labels = ["blackbox-scheduled"],
)
```

| argument | what it is |
|---|---|
| `image` | `[docker://]<repository>@sha256:<64 lower-case hex>`. A tag, alone or beside the digest, a missing or malformed digest, and a missing repository are refused when the BUCK file loads. Required on `linux-x86_64` unless `vm_image` is given (not both), refused on `macos-arm64`. |
| `packages` | a non-empty list; no two may ship the same path. Each is a pin `{"url", "sha256", "size"}` (an https url, 64 lower-case hex digits, a positive length) with an optional `"candidate"`, or the label of a target whose output is the package, built in the same build. A Linux test's packages are `.deb`s, a Mac test's tar archives. The runner checks the size and sha256 of a pinned package again before it puts anything onto the image (a Mac test's root). |
| `driver` | a binary target. It is run with one argument, the root the packages were put onto (`/` on a farm), and the test passes when it exits 0. A test gives `driver` or `driver_in_package`, not both and not neither. |
| `driver_in_package` | in place of `driver`: the path of a program one of the packages ships, relative, as the package names it (`usr/bin/store-check`, `store-1.4.0-macos-arm64/store-check`); an absolute path or one with an empty, `.` or `..` part is refused when the BUCK file loads, and a path no package ships is refused by the runner before anything is written. It is run from the root the same way (below, "A driver a package ships"). |
| `devices` | the devices the job is asked for, each named once: `fuse` (below). An unknown name is refused when the BUCK file loads. Default: none. |
| `platform` | `linux-x86_64` (the default) or `macos-arm64` (below, "A Mac job"). `linux-arm64` is refused, saying what the farm needs first (below); any other value is refused. |
| `access` | what a Mac job is asked for beyond its loopback TCP and UDP, each named once: `loopback` and `mount` (below, "Loopback and a mount on a Mac"). An unknown name is refused when the BUCK file loads, and so is `access` on `linux-x86_64`. Default: none. |
| `labels` | strings a selection finds the target by (`attrfilter(labels, ...)`); `blackbox-scheduled` is the one this repository's schedule runs (below). Default: none. |
| `vm_image` | in place of `image`, on `linux-x86_64` alone: the label of a guest image, a target that returns `VmImageInfo` (`blackbox_vm_image` makes one). The test books a VM of its own that boots it (below, "A VM: `vm_image`"). Default: none. |
| `cpus`, `memory_gib` | the whole CPUs and GiB of memory the VM books (the guest's memory and the VM's own overhead together), each a whole number from 1 to 4294967295. Required with `vm_image`, refused without it. |

What a service is, its flags, which address each fake listens on, and starting and stopping them, are the driver's: the packages put the programs at
their paths, and the driver runs them.

A pin with `"candidate": "store"` is replaced, when they are given, by `-c blackbox.store_url=... -c blackbox.store_sha256=... -c blackbox.store_size=...`.
None given: the pin. All three given: they pin the package and are checked as the pin is. One or two given, or one given empty, is refused: a release
whose value went missing must not test the last release in its place. A release job, after it built the package and before it publishes it:

```
buck2 test //tests/blackbox:store_blackbox \
  -c blackbox.store_url=<where the job put the .deb> -c blackbox.store_sha256=<its sha256> -c blackbox.store_size=<its size>
```

The values change the target's inputs (the package is a pinned download of them), so a result is the result of those bytes. `ci/blackbox_candidate.bxl`
holds which package a test runs with and without the keys.

## Where it runs: the farm

The test's executor is its own: `ExternalRunnerTestInfo(default_executor = CommandExecutorConfig(local_enabled = False, remote_enabled = True,
remote_execution_properties = ...))`. Buck2 replaces the execution platform's executor with it and keeps nothing of the platform's property set, so the
rule starts from the workers' whole set (`[buildrules_re] linux_x86_64_properties`, every key: `OSFamily`, `ISA` and the rest) and sets
`container-image` to the test's image. The test's result is never cached. The runner checks that it is a farm job whose frontend received that image
(below) and prints the job's action digest. It runs nowhere else: in local mode the run fails, saying it is not a farm job, before it writes anything.
A VM test is the exception to the image and the check (below, "A VM: `vm_image`"): it sets no `container-image`, books a VM, and runs without
`--farm` in the guest; its executor is remote only, so it does not run on the machine either.

`buck2 build` of a `blackbox_test` runs nothing: a test target has no output (a VM test's one output is the check of its image, below). A check calls
`buck2 test` (on a farm, `local: 0`) and reads its result.

What a test can and cannot do today, as measured on the farm:

- The image is the farm's one base image (Ubuntu 24.04, the linux-amd64 manifest). The farm's frontend refuses an action that names another digest (its
  check of the base image: `the action's container-image ... is not the base environment this executor serves`), and the test is red with that message.
- The packages are unpacked, not installed: each package's files (its data member) are put over the job's root at the paths they name. There is no
  `dpkg -i`, no maintainer script, no systemd, and no root: the job is an ordinary user with no capabilities. The job's root is the image's, and the job
  may write it (it is the job's own copy), so a package's `/usr/bin/<name>` and `/etc/<name>` are where the package says.
- Linux x86-64 here; a Mac is the other platform (below, "A Mac job").
- Loopback works and there is no other network.

## A FUSE mount: `devices = ["fuse"]`

A test whose service mounts a FUSE file system asks for the FUSE device with `devices = ["fuse"]`. The rule adds the property `fuse-device=true` to the
test's executor: the job service's key for the FUSE device alone, which places the job only on a host that offers it and starts the job with
`/dev/fuse` and no capability. The rule never sends `fuse-jobs`, the job service's key for the device with a capability. A test without `devices`
has no `/dev/fuse`.

The job stays an ordinary user, and the test needs no capability of the job: the driver makes a user namespace and a mount namespace of its own
(`unshare(CLONE_NEWUSER | CLONE_NEWNS)`, its user and group mapped to 0 there), and the service it starts in them mounts with `mount(2)` and the `fd=`
option naming the descriptor it opened on `/dev/fuse`. Linux lets a user namespace mount `fuse` (since 4.18); the mount, and every process that reads
through it, live in those namespaces, and nothing outside sees it. Rules of that way:

- The service opens `/dev/fuse` inside the user namespace that mounts: the kernel refuses an `fd=` opened in another (fs/fuse/inode.c, the check of
  the `fd` option).
- The setuid `fusermount3` is no way in a job: the job service starts every job with `no_new_privs`, so a set-uid bit gives nothing.
- `user_id=` and `group_id=` name ids of the namespace (0 there). `allow_other` admits processes of that user namespace and of the ones below it.

`//rules/blackbox/tests:fuse` is that test: toy-fuse (toy/fusefs.zig, a one-file file system speaking the kernel's protocol) mounted by its driver
(toy/fuse_driver.zig), which reads the file through the mount, unmounts it and passes when toy-fuse exits 0.
`//ci/faulty:blackbox_test_without_the_fuse_device` is the same test without `devices`, red by design: toy-fuse says `cannot open /dev/fuse`.

What the farm gives today, as measured: the job makes its own namespaces and mounts in them (the driver's first step passes, as the job's ordinary
user with no capability), and has no `/dev/fuse`. Until the farm carries `fuse-device=true` from the executor to the job and a host offers the device,
`//rules/blackbox/tests:fuse` is red on the farm the way the test without `devices` is.

An unset `[buildrules_re] linux_x86_64_properties` fails the target when it is analysed (the package still loads, so a query of it works).

## A VM: `vm_image`

A service that needs a machine of its own (root, the whole id range, a cgroup root of its own, systemd as PID 1) is tested in a VM: the test names a
guest image in place of `image`, and the size of the VM it books.

```
blackbox_test(
    name = "agent_blackbox",
    # The guest image, a target that returns `VmImageInfo` (below); in place of `image`.
    vm_image = "//images/vm-guest:blackbox_vm",
    cpus = 4,
    memory_gib = 8,
    packages = ["//packaging:agent_deb"],
    driver = ":agent_driver",
)
```

The rule turns them into the properties of the test's executor: the workers' set as it is (`container-image` is not set to anything of the test's, so
the base's stays), and the properties of `[buildrules_re] vm_properties` with the test's values filled in. Which properties ask the farm for a VM, and
by what names, is the farm's, so it is configured beside the workers' property sets (`.buckconfig.local`), as a Mac test's `access` is, and not
written here. The key holds `key=value` pairs, comma separated; a value is sent as it is, or is one of three fields the test fills in:

| field | the test's value |
|---|---|
| `{image}` | the guest image's reference, `<name>@sha256:<64 lower-case hex>`: the digest is the SHA-256 of the image's `manifest.json` |
| `{cpus}` | `cpus` |
| `{memory_gib}` | `memory_gib` |

A farm sets the key to its lease kind for a VM and its keys for the guest image and the booked CPUs and memory, the three fields as their values (the
job service places the job only on a host that holds an image of that digest, and books the VM in full). Each field must be a whole value and all
three must be given; a pair with no `=`, a brace that is not one of the three whole, or a missing field is refused naming the key. In remote mode a VM
test is incompatible while the key is unset (it requires `//rules/blackbox:waiting_on_vm_properties`, which no platform has), as a Mac test is on a
farm without Macs: a wildcard build skips it, `//ci:all` and `tests:all` name it only where `vm_booking_configured()` (defs.bzl), and a build that names
it alone fails naming that constraint. A key that is set and malformed fails the test when it is analysed. In local mode the test books what the key gives when it is set, and
nothing when it is not (it never runs there).

The image is the environment (the kernel, systemd); the code under test is not in it. The runner, the packages and the driver are the inputs of the
test's command, so they reach the guest as the action's inputs, and a change to them needs no new image. The image itself is not an input: the host
boots it by its digest. In the guest the run is `blackbox_run run --image <reference> --root /` (no `--farm`: the guest is no container job of the farm),
so the packages are unpacked over the guest's root, which the run may write, and the driver is run as the guest's root user.

`VmImageInfo` carries the reference and the manifest. The reference is known when the target is analysed, as an executor's properties must be; the
manifest is a file of the build. `blackbox_vm_image(name, reference, manifest)` makes one from the two, and refuses a reference that is not
`<name>@sha256:<64 lower-case hex>` with a name of 1 to 56 bytes of `[a-z0-9][a-z0-9._-]*` (the form the job service reads); a rule of an image may
return `VmImageInfo` itself. A VM test refuses such a reference too, when it is analysed.

`buck2 build` of a VM test runs one action: `check digest` (rules/check) holds the reference's digest to the SHA-256 of the manifest, and writes the
target's one output only when they are the same. The output is also a hidden input of the test's command, so `buck2 test` never books a VM for a
reference that is not its manifest's. `//ci/faulty:blackbox_vm_test_of_another_manifest` is red by design that way.

A VM test is remote only, in local mode too, where its executor's properties are the booking alone (none when the key is unset): it runs in a VM a
Linux host boots and never on the machine. `image`, `devices`, `access` and `platform = "macos-arm64"` are refused beside `vm_image` (a device is a container job's; a Mac job books
no VM), and so are `cpus` or `memory_gib` without it.

`//rules/blackbox/tests:toy_vm` is the toy as a VM test of the guest image the farm's Linux hosts hold: its manifest is a byte copy of the job
service's (jobscheduler's `crates/js-blackbox/guest/manifest.json`, the commit named beside it), so `check digest` makes a copy that drifts from the
reference a build error. It is built in every build and run by `buck2 test` on a farm whose `vm_properties` is set, by hand (it carries no
`blackbox-scheduled`); `tests:vm_test_books_the_vm_and_sends_its_code_as_inputs` reads back what it gives Buck2: the booking as this build configures it (each pair of
`vm_properties`, filled in; none in local mode without the key), a command
that names the runner, both packages and the driver and not the manifest, and its one output.

## A Mac job: `platform = "macos-arm64"`

```
blackbox_test(
    name = "store_macos_arm64",
    platform = "macos-arm64",
    packages = [{"url": ".../store-<V>-macos-arm64.tar.gz", "sha256": "<64 hex digits>", "size": 9123456, "candidate": "store_macos"}],
    driver = ":store_driver_macos_aarch64",
)
```

A Mac job runs no container image: the job runs on a farm's Mac as an account of its own, in a working directory of the job's. The runner checks the
part of that a test relies on: that the account is not root and that no earlier black-box run used it. So a Mac test names no `image` and no `devices` (both refused when the BUCK file loads), its
packages are what a release publishes for a Mac, a tar archive (`.tar`, `.tar.gz`, `.tar.xz`, told by its first bytes; a `.deb` is refused by the
runner), and its driver is a program built for macOS: a `zig_exe` with `target = "aarch64-macos"`, as the toy's and the release's drivers are, or a
program one of its packages ships (`driver_in_package`, below), as a driver in Rust is.

- The executor's properties are the Mac workers' set (`[buildrules_re] macos_aarch64_properties`, every key), with no `container-image`, and the
  properties of each of the test's `access` (below). While
  that key is not set, and in local mode, the target is incompatible (it requires `//tools/bootstrap:waiting_on_macos_workers`), so a wildcard build
  skips it: a Mac test runs on a farm's Mac and nowhere else.
- The runner is `blackbox_run_macos_aarch64`, the same source and unit tests built for aarch64-macos, run as `blackbox_run run --macos-job --root
  blackbox-root ...`. Before it reads a package it requires to run on macOS, as an account that is not root, whose home (`HOME`, absolute) holds no
  `.blackbox_run`; once every package is checked it makes that file (exclusively: two runs in one account cannot both pass as fresh) and makes the root,
  `blackbox-root` in the job's working directory, which must not exist. Each archive is unpacked onto that root by the same extractor as a Debian
  package's data member (step 3 below), each file at the path the archive names (`buildrules-cli-<V>-macos-arm64/buildrules`).
- What the runner does not show on a Mac: the job's action digest. It reads no job directory there (the farm check of a Linux job, step 1 below, is
  not made); the test's executor never runs it on the machine running buck2 (`local_enabled = False`), and the runner, built for aarch64-macos, runs
  on nothing else.

`//rules/blackbox/tests:toy_macos` is the toy as a Mac job: the toy service and its fake built for macOS as `.tar.gz` archives, and the toy driver built
for macOS. `//cli/blackbox:release_macos_arm64` is the release's command line: `//cli:buildrules_macos_arm64[ungated]` (the compile, without the unit tests `gate` runs) built in the same build and packed as
the tarball a release ships (`buildrules-cli-<V>-macos-arm64/buildrules`; V is `-c buildrules.release_version`, which the release passes, or `dev`), and
`cli/blackbox/release_driver.zig`, which runs, in the fresh account's home, `buildrules --version` (the version the directory is named for), `buildrules init` of a new repository (its files, the commit pinned), `init` again (nothing changes), `buildrules check` there (exit
1: no table yet) and `init` with a commit that is not 40 hex digits (exit 2), each step `PASS` or `FAIL`. `//cli/blackbox:release_linux_x86_64` is the same test
as a Linux job: `//cli:buildrules_linux_x86_64[ungated]` packed as a Debian package at `buildrules-cli-<V>-linux-x86_64/buildrules`, and the same driver built for
x86_64-linux-musl, which makes a home under the root's `tmp` when the job has no `HOME`.

## Loopback and a mount on a Mac: `access = ["loopback", "mount"]`

Every Mac job has TCP and UDP on the Mac's loopback (127.0.0.1), shared with every other job on that Mac, and nothing else of the network: the job
service runs it under a sandbox profile that refuses a Unix socket and every mount. A test whose service binds Unix sockets, or mounts its own file
system (an NFS export it serves on 127.0.0.1, a disk image), asks for them:

| `access` | the `[buildrules_re]` key whose properties are added to the test's executor | what the job may then also do |
|---|---|---|
| `loopback` | `macos_loopback_properties` | bind and connect Unix sockets below the job's own directory |
| `mount` | `macos_mount_properties` | mount a file system at a directory strictly below the job's own directory, as the job's account (`mount_nfs ... 127.0.0.1:/ <dir>`, `hdiutil attach -mountpoint <dir>`) |

A Mojo package asks for the same with `mojo_package(access = ["loopback"])`, which reads the same key for its macOS test runs (docs/contract.md, section 12.16).
Which platform property asks a farm for each is the farm's, so it is configured where the workers' property sets are (.buckconfig.local, beside
`macos_aarch64_properties`): each key holds `key=value` pairs, comma separated, as the workers' sets do. A Mac test whose `access` names a key that is
unset or holds a pair with no `=` fails when the target is analysed, naming the key; its package still loads. The farm's frontend maps the properties
to the job service's options of a Mac job (Unix sockets, local mounts), and the job service places the job only on a Mac whose agent reports it can
give them. Nothing else is opened: no Unix socket or mount outside the job's directory, no network beyond
loopback, no root. macOS mounts a file system of an account that is not root `nosuid` and `nodev`, only on a directory it owns. Whatever the job
leaves mounted below its directory is unmounted when the job ends. The root a Mac test's packages go onto (`blackbox-root`) is in the job's directory,
so a socket or a mount point below the root is below it. A Unix socket's path is at most 104 bytes on macOS: a driver binds one by a name relative to
its working directory, as the toy's does.

A Linux test takes no `access` (refused when the BUCK file loads): its job has loopback and Unix sockets in a network namespace of its own, and a FUSE
mount is `devices = ["fuse"]` (above).

`//rules/blackbox/tests:nfs_macos` is that test: toy-nfs (toy/nfs.zig, an NFS version 3 server of one read-only file, toy/nfs_proto.zig) listens on a
Unix socket below the root, its control socket, and serves NFS over TCP and UDP on 127.0.0.1; its driver (toy/nfs_driver.zig) reads the port from
that socket, mounts the export at `<root>/mnt` with `mount_nfs -o vers=3,tcp,port=P,mountport=P,...`, reads the file through the mount, unmounts it
and stops toy-nfs. `//ci/faulty:blackbox_test_without_loopback_and_mount` is the same test without `access`, red by design (toy-nfs says
`cannot listen on the Unix socket toy-nfs.sock`), and `//ci/faulty:blackbox_test_without_the_mount` the same with `loopback` alone, red by design
at the driver's `mount` step.

What the farm gives today, as measured: a Mac job without `access` is refused its Unix socket (the test without `access` is red as above, toy-nfs
saying `AccessDenied`). A job with `loopback` does not run yet: on one run the farm's Mac task tool, older than the loopback value, refused it before
the job started (`the task tool exited nonzero (exit code Some(11))`), and on a later one the job waited queued, no Mac reporting it can give Unix
sockets, until the command's timeout ended it. So `//rules/blackbox/tests:nfs_macos` and the test with `loopback` alone are not run by anything yet:
`nfs_macos` is not labelled `blackbox-scheduled`, and the mount through `mount_nfs` is measured on the farm once its Macs give both.

## A driver a package ships: `driver_in_package`

A test's `driver` is a binary target of the build, which is what the toy's and this repository's own drivers are. A Mac test's driver must be built
for macOS, and this repository's rules build a program for macOS from Linux only with zig (a `zig_exe` with `target = "aarch64-macos"`): they have no
Rust for aarch64-apple-darwin, no standard library of that triple, no way to link it against the macOS libraries, and no Mac execution platform. A
service whose driver is a Rust program already has what builds it: the service's own macOS build, which makes the service's binary with that
compiler, on a Mac. So the supported way is to ship the driver the way the service is shipped, and run it from
the root:

1. The service's macOS build also builds its driver (`cargo build --release -p store-blackbox --bin store-check` beside the service's own binary) and
   publishes it as a tar archive of its own, a release file beside the service's archive (`store-check-1.4.0-macos-arm64.tar.gz`, holding
   `store-check-1.4.0-macos-arm64/store-check`). It is not put into the service's archive: a user who installs the service does not get the test.
2. The test pins that archive as a package beside the service's, with a `candidate` of its own so a release tests the driver it is about to publish
   with the service it is about to publish, and names the driver by its path in the archive:

```
blackbox_test(
    name = "store_blackbox_macos",
    platform = "macos-arm64",
    packages = [
        {"url": "https://github.com/<owner>/<repo>/releases/download/v1.4.0/store-1.4.0-macos-arm64.tar.gz", "sha256": "<64 hex digits>", "size": 9123456, "candidate": "store_macos"},
        {"url": "https://github.com/<owner>/<repo>/releases/download/v1.4.0/store-check-1.4.0-macos-arm64.tar.gz", "sha256": "<64 hex digits>", "size": 2345678, "candidate": "store_check_macos"},
    ],
    driver_in_package = "store-check-1.4.0-macos-arm64/store-check",
    access = ["loopback", "mount"],
)
```

The runner puts every package onto the root, then runs `<root>/store-check-1.4.0-macos-arm64/store-check <root>`, as it runs a `driver` target: the
same one argument, environment and streams, and the test is its status. It checks before anything is written that one of the packages ships that path
(a file, not a directory), and refuses the run, naming the path, when none does. The driver is a pinned download, so a result is the result of those
bytes; with the candidate keys a release passes, of the bytes it is about to publish. A driver given by its path stays one program for every platform:
a Linux test of the same driver pins the Linux build's `.deb` of it and names the path that package ships it at (`driver_in_package = "usr/bin/store-check"`).

`//rules/blackbox/tests:toy_driver_in_package` and `:toy_driver_in_package_macos` are the toy with its driver shipped that way: the toy's driver,
built in this build, as a third package (`toy_driver_deb`, `toy_driver_macos_tar_gz`) at `usr/bin/toy-driver`, beside the service and the fake.

## linux arm64: what the farm needs first

`platform = "linux-arm64"` is refused today. A Linux arm64 black-box job needs, on the farm: linux arm64 workers that run container jobs, registered with
their property set (`[buildrules_re] linux_aarch64_properties`, with `linux_arm64_enabled`, rules/platforms.bzl), and a frontend that serves them an
arm64 manifest of the base image (it serves the linux-amd64 manifest of the one base image today and refuses any other digest). In this repository it
then takes `blackbox_run` built for aarch64-linux-musl and `linux-arm64` in `PLATFORMS` (checks.bzl), its executor the arm64 workers' set with the image.

## Daily and before each release: `blackbox-scheduled`

`buck2 build` runs no black-box test, so nothing in a build of this repository runs one. A `blackbox_test` labelled `blackbox-scheduled` is run by
`.github/workflows/blackbox.yml` every day, and in each release before it is archived, when `release.yml` calls it with the planned number and its `archive` job waits for the
result, so a red run is a release that is not made: `stage blackbox` (tools/stage/blackbox.zig) finds the
labelled targets with `attrfilter(labels, blackbox-scheduled, //...)`, runs `buck2 test` of them once on the farm, and is green only when buck2 exits 0,
says `local: 0` and counts every labelled target as passed. In a release `stage blackbox --release-version N` adds `-c buildrules.release_version=N` to that
command, so a test whose package is a target built in the same build (`toy_package` of `//cli:buildrules_linux_x86_64[ungated]` or `//cli:buildrules_macos_arm64[ungated]`,
`//cli/blackbox`) runs the command line the release is about to ship, with its version, and nothing published is needed. A farm that is not configured fails the
run; it never skips it. A test that is red on the farm by design or for something the farm does not give yet
(`tests:fuse`, `tests:nfs_macos`, `tests:toy_vm`) is not labelled, since a labelled test that is red stops the release.
RELEASING.md, "Black-box tests on a schedule and before each release", says when it runs and what it needs.

## The runner, `blackbox_run run`

```
blackbox_run run (--image REF [--farm] | --macos-job) --root DIR --package FILE [--sha256 HEX --size N] [--package FILE [--sha256 HEX --size N]]...
                 (--driver PROGRAM | --driver-in-package PATH)
```

The rule builds this argument list (a Linux test: `--image`, `--root /`, `--farm`; a VM test: `--image` with the guest image's reference, `--root /`,
no `--farm`; a Mac test: `--macos-job`, `--root blackbox-root`); nothing else needs to. In order:

1. `--farm`: require the job's directory (the one top-level `.<name>/` holding `action` and `command`, farm.zig), print the action digest and the
   property set, and require `container-image` to be the test's image. `--macos-job` (no `--image`, not with `--farm`): require macOS, an account that
   is not root, and a home with no `.blackbox_run` (above, "A Mac job").
2. Read every package; refuse one whose `--sha256` and `--size` (the pin of the `--package` before them) are not its own. Nothing is written before
   every package is checked.
3. Refuse two packages that ship the same path (a file or a link; directories are shared), naming the path and both packages. Unpack each package
   (deb.zig) over DIR, each file at the path its package ships it, replacing the image's own file there; without dpkg, which the image need
   not have and the job could not run. The `ar` archive's `data.tar`, `data.tar.gz` or `data.tar.xz` is read by the extractor of `unpack`
   (tools/bootstrap): an absolute name, a `..`, a link that climbs out and an entry written through a link are refused, set-uid, set-gid and sticky bits
   are dropped. `data.tar.zst` is refused by name. The control member (the maintainer scripts) is not read. With `--macos-job` each package is a tar
   archive (tarball.zig) read by the same extractor, and before it is unpacked the home is marked and DIR is made (it must not exist).
   With `--driver-in-package`, refuse a PATH that no package ships as a file, before anything is written.
4. Run PROGRAM (with `--driver-in-package`, DIR/PATH) with DIR, made absolute, as its one argument, with this process's environment and streams, and
   wait for it.

The status is the driver's when it failed, 1 when anything else failed (a package that is not the pinned one or cannot be unpacked, a driver that
cannot be started or that no package ships, a farm job that is not the test's, a Mac job that is not a fresh account's), 2 for a wrong command line, 0
for a pass.

## The toy, and what it proves

`farm_probe_test` (`tests:farm_probe`) is the first test of this repository that carries its own executor, with the workers' own property set. It
passes only as a farm job whose frontend received exactly that set: `blackbox_run probe --expect NAME=VALUE...` reads the job directory of a farm job's
root (the REAPI Action and Command; a root with two is refused), prints the action digest (the sha256 of the Action's bytes and their length, the
digest `buck2 log what-ran` prints for the run) and the Action's platform (the Command's when the Action has none, as Buck2 sends it), and fails unless
the Command's arguments are its own and the set is exactly the `--expect` pairs. A local run has no such files; writing them takes root on that machine
and the bytes of an Action whose Command is that run's own argument list. Every `blackbox_test` makes the same check for its image.

`tests:toy` is the toy (`toy/`) as a black-box test: two packages, the toy service at `usr/bin/toy-service` (a service with one outside call) and the
toy fake at `usr/bin/toy-fake`, and the toy driver (`toy/driver.zig`), which starts the fake and the service from the root, points the service at the
fake, and passes only when the service's answer went through the fake. `//ci/faulty:blackbox_test_whose_driver_fails` is the same test with a driver
that expects another answer, red by design.

## Tests

The unit tests (`*_test.zig`, one target per part and `all_unit`) run every part in-process on a scripted platform (`testkit.zig`: no process is
started); `macos_test.zig` runs a Mac job's run (`--macos-job`) and its archives there, the system and the user being values of the case;
`plat_test.zig` runs the real platform with a real program. `blackbox_exe_test` runs the built runner on the toy's two packages and its driver
on a root of its own: a pass, a driver that fails, a package that is not the pinned one, a driver that is not there, a driver a third package ships
(`--driver-in-package`) and a path no package ships. `toy/nfs_test.zig` (`toy:toy_nfs_unit`) answers every call toy-nfs serves, and every one it
refuses, byte for byte; `toy/nfs_exe_test.zig` (`toy:toy_nfs_exe_test`) runs toy-nfs on linux, over its control socket, TCP and UDP. `tests:all` holds every refusal of
the rule's checks (`rules/rust/refusal.bzl`), each beside its accepted form, and what a VM test and a container test give Buck2, read back from their
providers (`tests/command.bzl`). The coverage (`:coverage`) is held at `coverage_floor.txt`; `main.zig`
only forwards to `cli.zig` and is compiled into no unit test.
