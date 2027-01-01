# Pins (linux-x86_64; the other hosts are the last section)

`rules/rust/pins.bzl` `RUST_VERSIONS` holds one row per Rust version; the table below is the default, 1.95.0. The oldest
supported, 1.85.0: rustc 118068031 `bddacba2...2999`, rust-std 49657114 `b3ad2196...c4a9`, cargo 12817517 `e27ffcaf...c372`, clippy 4573789
`fe8fd470...122c`, every tarball downloaded from its versioned URL and sha256/size computed independently; `rustc --version` must start with
`rustc 1.85.0 (` and `cargo --version` with `cargo 1.85.0 (`. llvm-tools-preview 1.95.0 (for `isa_audit`):
66089964 bytes, `55b57b2a...1f7a`. rustfmt-preview (for `:fmt`, rules/rust/fmt.bzl): 1.95.0 3028435 bytes
`6d3e64adc505ad4bef6935f6e6f5e4c6956d9782607fb8394df3a5d2b30d2733`, 1.85.0 3665005 bytes `a90de11ca6d86290fd7dddd6e27685ca1a7c4aa7d8e5fb622827902ef54f1b25`
(`rustfmt-<version>-x86_64-unknown-linux-gnu.tar.gz`, each downloaded, `sha256sum`/`stat` computed and the sha256 compared with the `.sha256` file beside it);
they decompress to 9112576 and 11510272 bytes, under the 16 MiB `max_output` the pinned `unpack` is given (rules/rust/toolchain.bzl).

Rust 1.95.0. The URLs are the versioned ones, `https://static.rust-lang.org/dist/<component>-1.95.0-x86_64-unknown-linux-gnu.tar.gz`, which carry no date; every tarball was downloaded and
`sha256sum`/`stat` computed independently. buck2 re-checks the
sha256 of every pin on download (a wrong hash fails: `Invalid sha256 digest. Expected ..., got ...`).

| pin | file | size (bytes) | sha256 |
|---|---|---|---|
| rustc | rustc-1.95.0-x86_64-unknown-linux-gnu.tar.gz | 135179262 | fef749c4abb4b4bde5ebf773bec550003ce5b4410579cecd69a365e5c0c5106a |
| rust-std | rust-std-1.95.0-x86_64-unknown-linux-gnu.tar.gz | 49435219 | edbd20f8fc0a617f85ffb79fa6c22aa6def0e570de3f94be1a6e5ab1f77f763c |
| cargo | cargo-1.95.0-x86_64-unknown-linux-gnu.tar.gz | 15405121 | 47ebc468721a6ff3fb27dff33e632a4cb6246d0ea061814bcd4fe601d18c69a8 |
| rust-src | rust-src-1.95.0.tar.gz | 5823939 | 98548815569318eb60afe7189ace6bca4ba6e4ae59a54f111d276ab78d6ddd10 |
| rust-analyzer | rust-analyzer-1.95.0-x86_64-unknown-linux-gnu.tar.gz | 14476394 | 7809a7f622bda16abe6e18cbaf94bd98d5c496ec25b8c5ec93e4bdfb80ca5f54 |
| zig 0.15.2 | zig-x86_64-linux-0.15.2.tar.xz | 53733924 | 02aa270f183da276e5b5920b1dac44a63f1a49e55050ebde3aecc9eb82f93239 |
| busybox 1.35.0 | busybox (static musl) | 1131168 | 6e123e7f3202a8c1e9b1f94d8941580a25135382b99e8d3e34fb858bba311348 |

xz variants (not used): rustc 80351960 / 8426a3d1...dfc15; rust-std 29573972 / 047ea709...aa382; cargo 10984780 / e74edd2c...07425.
`rustc --version` must start with `rustc 1.95.0 (` and `cargo --version` with `cargo 1.95.0 (`; an action refuses the toolchain otherwise.
rust-src and rust-analyzer are the inputs of code intelligence (`rules/rust/rust_analyzer.bzl`), not of a compile; both digests are also the ones the release's
channel manifest (`channel-rust-1.95.0.toml`) lists. rust-src is one tarball for every triple, so its file name carries none. rust-analyzer's proc-macro server is
not a pin of its own: it is `libexec/rust-analyzer-proc-macro-srv` of the rustc tarball, so it is the release that compiled the proc-macros it loads.
Host floor: a Linux x86_64 kernel, glibc >= 2.34, and `libgcc_s.so.1` (rustc's driver needs it; it is not pinned yet).

The musl standard library (`rust_std_musl` of a row, for `rust_binary(target_libc = "musl")`, docs/contract.md section 6): `rust-std-<version>-<arch>-unknown-linux-musl.tar.gz`
from the same versioned URLs, each downloaded, `sha256sum`/`stat` computed and the sha256 compared with the `.sha256` file beside it:

| version | arch | size (bytes) | sha256 | musl of its `libc.a` |
|---|---|---|---|---|
| 1.95.0 | x86_64 | 66755625 | ff2564c0a8d85ae355ee9aa4b3e0378e19f82e2407ed3c19480dab7714842364 | 1.2.5 |
| 1.95.0 | aarch64 | 42065644 | 03fd4be4c4a504cc7d14482b1f1563807b08dfb037f776526d58be7f5dca4b59 | 1.2.5 |
| 1.85.0 | x86_64 | 67331775 | 7f42d43feaf78ec253cc6bc82c4ab3f69f260db2b3bf987395e543a4d36004af | 1.2.3 |
| 1.85.0 | aarch64 | 43047695 | fcc4bbdd9bdc326dc5fd7fc573acbf5e4f9d5915d343c177188abe9098b4db8b | 1.2.3 |

The musl version is the string musl's `libc.a` carries (`lib/rustlib/<triple>/lib/self-contained/libc.a`, `strings | grep -E '^1\.[0-9]\.[0-9]+$'`);
a musl link does not take that `libc.a` and its `crt*.o`: its C runtime is the pinned zig's musl (docs/contract.md section 6). They decompress to 228121088, 140639232, 218567680 and 134992384 bytes.

## mopm 0.0.48

mopm 0.0.48 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.48, pinned in `rules/mopm/pins.bzl`. Its linux-x86_64 asset
`mopm-0.0.48-linux-x86_64.tar.gz` is 1193212 bytes with sha256 `fac4cb0156bb649f7149cb94962adb81470d9a92bcc4ab3b45e2943c3f11c2b4`, the digest in the release's
`SHA256SUMS` (downloaded and compared, 2026-10-25; the sigstore bundle of the tarball carries the same digest); it unpacks into `mopm-0.0.48-linux-x86_64/` holding `mopm` and `LICENSE`.

The digest is also checked against its signer on every pull request, and not by hand: the workflow `.github/workflows/mopm-pin.yml` (the check `mopm-pin / verify`) builds `//ci:mopm_pin`,
which reads every row of `MOPM_VERSIONS` in `rules/mopm/pins.bzl` and every host tarball of `rules/mopm/hosts.bzl` (a row must be the file of its own version and host, its version must be pinned in `pins.bzl`, and every pinned version but 0.0.48, which `ci/exec_select.bzl` keeps linux-x86_64 only, must have a row for both hosts), downloads the row's tarball and its `.sigstore.json` bundle, requires the pinned size and sha256, and runs
`cosign verify-blob` with the identity of mopm's `release.yml` on `refs/heads/main` and the GitHub Actions issuer (the cosign and the installer that `release.yml` pins).
A pin whose digest was changed to a build mopm's release did not sign, or whose release was never signed by that workflow, fails the job. `ci/mopm_pin_workflow_check.zig` holds the
workflow to being a check that cannot be removed or softened. The branch-protection rule that requires `mopm-pin / verify` is the repository owner's setting; the workflow is the part this tree can hold.

## mopm 0.0.73

mopm 0.0.73 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.73, pinned in `rules/mopm/pins.bzl` beside the default: its linux-x86_64 asset's size and digest are that row's, the
ones in the release's `SHA256SUMS` (downloaded and compared, 2026-10-26), and the same workflow verifies its signature as it does the default's. It is the first release whose `plan --unit-graph --subdir`
prints the graph of linux-aarch64 and osx-arm64 as well as linux-64, and whose `mopm lock` records the toolchain closure of all three, so the packages that commit a graph per subdir (`examples/mojo/subdirs`)
name it in their own `mopm-toolchain.toml`. `MOPM_DEFAULT` stays 0.0.48: the packages that name it are synced with it, and `mopm pack` of 0.0.73 writes other bytes, so moving them
means regenerating the locks of every package that consumes a packed library.

## mopm 0.0.81

mopm 0.0.81 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.81, pinned for all three hosts: its linux-x86_64 asset in `MOPM_VERSIONS` (`rules/mopm/pins.bzl`) and its linux-aarch64 and
macos-arm64 assets in `MOPM_HOST_ASSETS` (`rules/mopm/hosts.bzl`). Each size and digest is the asset's and the one in the release's `SHA256SUMS` (downloaded and compared, 2026-10-27), and
`mopm-pin / verify` checks each tarball's signature as it does 0.0.73's. Nothing names it yet: `MOPM_DEFAULT` stays 0.0.48 and the packages that name 0.0.73 keep it, so a repository that
moves to 0.0.81 does so in its own `mopm-toolchain.toml` and regenerates its lock. Since 0.0.73 the unit graph, `mopm plan`, `mopm lock` and `mopm pack` of a package that declares no programs
are unchanged (the changelog says a package with no `bins` packs to the same bytes); a package that lists programs in `[targets] bins` now carries their source in its package.

## mopm 0.0.83

mopm 0.0.83 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.83, pinned for all three hosts beside 0.0.81 in the same two tables, with the sizes and digests of its assets
as in the release's `SHA256SUMS` (downloaded and `sha256sum -c` checked, 2026-10-27). Nothing names it yet. It differs from 0.0.81 for a consumer: `mopm lock` pins the system libraries a package loads
and the unit graph it prints is format 3 (`system_libs`, `loads`), and a package can say `publish = false`. This tree reads format 3 only from the change that teaches `rules/mojo` the format, so a
repository that names 0.0.83 in its `mopm-toolchain.toml` needs a buildrules release that contains it; until then a row is all this tree has of 0.0.83, and no target reads it.

## mopm 0.0.85

mopm 0.0.85 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.85, pinned for all three hosts beside 0.0.83 in the same two tables, with the sizes and digests of its assets
as in the release's `SHA256SUMS` (downloaded and `sha256sum -c` checked, 2026-10-27). Nothing names it yet. Since 0.0.83 the one change a consumer sees is in `mopm run`: what follows `--` reaches the program
verbatim and `--opt-level <0-3>` is new (v0.0.84 changed tests only). The unit graph, `mopm plan`, `mopm lock` and `mopm pack` are as in 0.0.83, so this tree reads nothing differently.

## mopm 0.0.86

mopm 0.0.86 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.86, pinned for all three hosts beside 0.0.85 in the same two tables, with the sizes and digests of its assets
as in the release's `SHA256SUMS` (downloaded and `sha256sum -c` checked, 2026-10-28). Nothing names it yet. Since 0.0.85 one thing changed that this tree reads: a native dependency named `lzma`, `xz`
or `liblzma` is the conda package `liblzma` (the runtime library, `liblzma.so.5`), and the pinned native catalog pins `liblzma` instead of `xz`, dropping `xz`, `xz-tools`, `xz-gpl-tools` and
`liblzma-devel`, none of which holds the library a program loads. A lock written by 0.0.86 for a package that declares `lzma` pins `liblzma` alone in `system_libs`; the nine packages of each subdir's
catalog all unpack with `conda_unpack --all-libs` (`rules/mojo/system_libs.bzl`), checked on the farm with the files of the catalog.

## mopm 0.0.101

mopm 0.0.101 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.101, pinned for all three hosts beside 0.0.86 in the same two tables, with the sizes and digests of its assets
as in the release's `SHA256SUMS` (downloaded and `sha256sum -c` checked, 2026-10-30; nothing was run). Since 0.0.86 two things changed that this tree reads: a `[native.<id>]` can say `provided = true`
(the archive is the product of a rule of the build system, not compiled from `srcs`: unit graph format 4), and `link = ["c++"]` (the system libraries the final link of every consumer adds, from the
closed list `c++`, `dl`, `m`, `pthread`: unit graph format 5, a `link` on each unit that links archives). `rules/mojo` read formats 1 to 5 then (1 to 6 since 0.0.113, below; docs/contract.md, section 12.4); the packages
`examples/mojo/native_library`, `native_library_cuser` and `native_library_deps` name 0.0.101 in their `mopm-toolchain.toml` and are the committed graphs of formats 5, 5 and 4.

## mopm 0.0.113

mopm 0.0.113 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.113, pinned for all three hosts beside 0.0.101 in the same two tables, with the sizes and digests of its assets
as in the release's `SHA256SUMS` (downloaded and `sha256sum -c` checked, and each tarball's Sigstore bundle checked with `cosign verify-blob` against the signer `mopm-pin / verify` requires, 2026-11-16).
It is the first release with namespaces: a package's name is its full name, `<namespace>/<name>`, in `mopm.toml`, the lock and the unit graph. Its `mopm plan --unit-graph`
prints unit graph format 6 (unit ids and `package` carry the full name, and each unit has `import`, the import name) and its `mopm lock` writes `lock_version` 3. `rules/mojo` and
`buildrules mojo sync` read formats 1 to 6 (docs/contract.md, section 12.13); `examples/mojo/namespaced` and its member `nsshim` name 0.0.113 in their `mopm-toolchain.toml` and are the
committed graphs of format 6.

## mopm 0.0.135

mopm 0.0.135 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.135, pinned for all three hosts beside 0.0.113 in the same two tables, with the sizes and digests of its assets
as in the release's `SHA256SUMS` (downloaded and `sha256sum -c` checked, 2026-11-21). It is the first release that pins the Mojo 1.1.0 and 1.2.0 toolchains beside 1.0.0 on linux-64,
linux-aarch64 and osx-arm64: `[package] mojo` may list them, `mopm lock` records a toolchain closure for each, and `mopm plan --unit-graph` prints that version's `toolchain` section. Its
unit graph format, `lock_version` and `mopm stage` are those of 0.0.113, so `rules/mojo` and `buildrules mojo sync` read it unchanged. Its standard library list adds `hash`, `net` and `simd`,
which mopm refuses as import names; buildrules keeps no such list of its own. No example names it yet.

## mopm 0.0.138

mopm 0.0.138 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.138, pinned for all three hosts beside 0.0.135 in the same two tables, with the sizes and digests of its assets
as in the release's `SHA256SUMS` (downloaded and `sha256sum -c` checked, and each tarball's Sigstore bundle checked with `cosign verify-blob` against the signer `mopm-pin / verify` requires, 2026-11-24).
It repeats a request whose TLS handshake or TLS read fails, as it repeated one whose connection broke (the uploads and polls of `mopm publish --staged` among them), and names a
rejected server certificate instead of `TlsInitializationFailed`. It also lets one package version carry a build per Mojo compiler (`mopm stage --artifacts <mojo>=<dir>`).
Its unit graph format, `lock_version` and `plan.json` version are those of 0.0.135, so `rules/mojo` and `buildrules mojo sync` read it unchanged. No example names it yet.

## mopm 0.0.151

mopm 0.0.151 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.151, pinned for all three hosts beside 0.0.138 in the same two tables, with the sizes and digests of its assets
as in the release's `SHA256SUMS` (downloaded and `sha256sum -c` checked; `mopm-pin / verify` checks each tarball's Sigstore bundle). A member's `[native.<id>] kind = "shared"`, `provided = true`
is a native unit of its `plan --unit-graph` (`lib<id>.so` on Linux, `lib<id>.dylib` for osx-arm64), listed as `built` by the units that link it, with `"mode": "load"` when the package opens it
itself; `mopm unit build` links a linked one and copies both kinds beside a test or program, and `mopm pack` takes one as `lib<id>.so` or `lib<id>.dylib`. The unit graph stays format 6
(`mode` is a new optional key), so `rules/mojo` and `buildrules mojo sync` read the graphs of older releases unchanged. `examples/mojo/shared_native` names it in its `mopm-toolchain.toml`.

## mopm 0.0.159

mopm 0.0.159 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.159, pinned for all three hosts beside 0.0.151 in the same two tables, with the sizes and digests of its assets
as in the release's `SHA256SUMS` (downloaded and `sha256sum -c` checked; `mopm-pin / verify` checks each tarball's Sigstore bundle). It reads `[build]` in the `mopm.toml` of a package with programs
(`runs-on`, `host`): its `plan --unit-graph` writes the setting into the profile of each `bin` and `test` unit and prints such a graph as format 7, and its `mopm unit build` writes `-D MOPM_RUNS_ON`
and `-D MOPM_HOST` from it and takes `--runs-on` and `--host` to replace it for one build. A package without `[build]` keeps format 6, byte for byte. `rules/mojo` and `buildrules mojo sync` read
format 7 (docs/contract.md, section 12.14); `examples/mojo/build_setting` names it in its `mopm-toolchain.toml`.

## mopm 0.0.168

mopm 0.0.168 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.168, pinned for all three hosts beside 0.0.159 in the same two tables, with the sizes and digests of its assets
as in the release's `SHA256SUMS` (downloaded and `sha256sum -c` checked; `mopm-pin / verify` checks each tarball's Sigstore bundle). It is the first release that pins the Mojo 1.3.0 toolchain, on
linux-64, linux-aarch64 and osx-arm64, beside 1.0.0, 1.1.0 and 1.2.0: `[package] mojo` may list it, `mopm lock` records its closure for each, and `plan --unit-graph` prints its `toolchain` section
(mojo-compiler 1.3.0, the same Zig 0.12.0). Its `mopm unit test` reads the lowercase `pass`, `fail` and `skip` of Mojo 1.3.0's `TestSuite`, and it refuses `experimental`, a module of 1.3.0's
standard library, as an import name. The unit graph format, `lock_version` and `plan.json` version are those of 0.0.159, so `rules/mojo` and `buildrules mojo sync` read it unchanged.
`examples/mojo/mojo13` names it in its `mopm-toolchain.toml`, with Mojo 1.3.0 as its default.

## mopm 0.0.173

mopm 0.0.173 is the published release, https://github.com/komira-ai/mopm/releases/tag/v0.0.173, pinned for all three hosts beside 0.0.168 in the same two tables, with the sizes and digests of its assets
as in the release's `SHA256SUMS` (downloaded and `sha256sum -c` checked; `mopm-pin / verify` checks each tarball's Sigstore bundle). It reads `[generated.<id>]` in a `mopm.toml`: a library source
a generator writes, which is not committed. Its `plan --unit-graph` prints such a package as format 8, with a `generate` unit per table (the generator, `out`, and the inputs with their digests) and
`generated` on the library that compiles it; it runs no generator. Its `mopm unit build` takes `--generated <id>=<dir>` for a library and stages the `.mojo` files of `<dir>` at `out`. A package
without `[generated]` keeps its format. `rules/mojo` and `buildrules mojo sync` read format 8 (docs/contract.md, section 12.15); `examples/mojo/generator` names it in its `mopm-toolchain.toml`.

## Postgres 17.12 (the fixture of the Rust tests)

`rules/postgres/pins.bzl` `POSTGRES_PACKAGES`: conda-forge's `postgresql 17.12` for linux-64 (`hfefc96f_0`) and every package of its run closure but one, one build per name, 27 packages and 41267099 bytes.
The closure was read from conda-forge's package index (the `depends` of each build, followed until nothing new was named; `__glibc` is the host's). The sha256 and size
are the index's; `postgresql`'s was also downloaded and hashed independently (`6567686133ba8a59...d10b3b`, 5673711 bytes). buck2 checks every one on download.
Left out: `libedit` (only krb5's `bin/ktutil` and `bin/kadmin` link it, read from every ELF file's `NEEDED` entries; the fixture runs neither, and its versions are dates).
17 is the major the hosted lanes of the Rust repositories run (their CI uses the 17.9 image; one uses 16). Only linux-x86_64: the Rust tests run there only.

| package | version | build | size (bytes) | sha256 |
|---|---|---|---|---|
| _openmp_mutex | 4.5 | 20_gnu | 28948 | 1dd3fffd892081df9726d7eb7e0dea6198962ba775bd88842135a4ddb4deb3c9 |
| ca-certificates | 2026.10.23 | hbd8a1cb_0 | 130057 | 95619b9c1184be7175392eeb0ee7eeb5ccf25d280951f4225f2d62e725790be3 |
| cyrus-sasl | 2.1.28 | hac629b4_1 | 210103 | 7684da83306bb69686c0506fb09aa7074e1a55ade50c3a879e4e5df6eebb1009 |
| icu | 78.3 | h54a6638_2 | 14455340 | d7c260b7e1cf22ce04d6ba8a86eabf4e6c50bc96a5c27fe2ecb32298af3e88eb |
| keyutils | 1.6.3 | h7cc23a3_1 | 135295 | dd053c96dcb0dcfd59422aefea9d2fe937a190167f34fba7893ec1e10a7e8963 |
| krb5 | 1.22.2 | hbc21106_2 | 1394333 | 2a5c38c85e63df84c4e69ee71439841ce570d259ae3060627bb9a49a938d66f4 |
| libgcc | 16.2.0 | ha9f2e26_7 | 1058444 | e031634c3a928f9594eba868bc46ef5230d6571a364a0c63215b06c4563bfcea |
| libgomp | 16.2.0 | he0feb66_7 | 640566 | 92a0bb350c7be6a4eedcb4e111c60aefd176018e6b1c009a6e025dbe9bbcd758 |
| libiconv | 1.18 | h0cb94f2_3 | 789471 | f943117edb9cd4d9c61cc972eee5a34291dc55ea7a6e9e38da104995841cbcb6 |
| liblzma | 5.8.3 | hb03c661_1 | 112995 | 9787df8c22a59c9a70d3e5a10db9ad663485e75e9ccc3f09bd092cb7b95e0dab |
| libntlm | 1.8 | hb9d3cd8_0 | 33418 | 3b3f19ced060013c2dd99d9d46403be6d319d4601814c772a3472fe2955612b0 |
| libpq | 17.12 | h9d76c99_0 | 2686425 | f17e367a493174b96fbf8b0fcecc52eaa933a21e2f2ee1b219ae75b6d54af0a7 |
| libstdcxx | 16.2.0 | h934c35e_7 | 6615436 | fa7018298629fc429971fffd6ecba3d27a7b02e4e890d6a93ea01ffebe8cb745 |
| libxcrypt | 4.4.38 | h280c20c_0 | 101957 | f7e9292dd219a6435bbb1223da9586c3e70d66d169c5a92f08db3f2127df04e9 |
| libxml2 | 2.15.4 | h7df9aa5_1 | 46570 | 8c32be9e8720bc413d2b4267517459d7d71fad4a5f398a2aa8319b6d7b8a00e6 |
| libxml2-16 | 2.15.4 | hf3af7cc_1 | 569062 | d1906463070c21f3215cd5de93164f31c44d5bac6ae9b5d8f5adf42b1e304039 |
| libxslt | 1.1.45 | h8e12856_1 | 250314 | 3beb51b5ce8d2e0690b8517d3d955972d502cfbe2899279cbb9cbb6ff134d360 |
| libzlib | 1.3.2 | h25fd6f3_3 | 63713 | eb8a0db0aa570124f7d2a93d7c7f596e3390df5e047818d873baad32985fc736 |
| lz4-c | 1.11.1 | hee9eb32_0 | 237352 | e66dc54f3f3547f1988dc3ef606f2790d7fde24037ffd0a19b4f58e2895f4183 |
| ncurses | 6.6 | hdb14827_1 | 911196 | 5d46557214ed184381dafe835b7c94a474a1c3b307a08a250b1ea4779b44ffb3 |
| openldap | 2.6.13 | hbde042b_0 | 786149 | 21c4f6c7f41dc9bec2ea2f9c80440d9a4d45a6f2ac13243e658f10dcf1044146 |
| openssl | 3.6.5 | h781a0a9_0 | 3195299 | 9c1533f1cf784f0e250919c0c9762d0b0e6bc727a79290ffb7cea1ceca1d038c |
| postgresql | 17.12 | hfefc96f_0 | 5673711 | 6567686133ba8a59277c4e7016a53bbac5cd276be5d6280125a3bb5c49d10b3b |
| readline | 8.3 | hd6e31c0_1 | 348899 | 01b3fe073a66e321970d09e04b388708f8cbdca5cdfbfcb7c9eeb470ad10383d |
| tzcode | 2026f | hebe6cf0_0 | 71537 | 6e17f0f65ee110f1dbb4375021901daf3ef9d908e9c07a3e9fcbdb3d723a848a |
| tzdata | 2026e | h5d301ff_0 | 119208 | 2b7ca858879f183ce2dcc65b300f48a0133d5430550f35b23d80d405a0788dbf |
| zstd | 1.5.7 | hb78ec9c_7 | 601301 | 47d682b9f6d6ec9eb1a6e6c3e75ea6273e899e78fb7fc59f81d39745009fbc60 |

## CPython 3.12.8 (the interpreter of the tests of docblocks' python runner)

`rules/pins/pins.bzl` row `python` pins the conda-forge package `python-3.12.8-h9e4cc4f_1_cpython.conda` (linux-64): 31565686 bytes, sha256
`3f0e0518c992d8ccfe62b189125721309836fe48a010dc424240583e157f9ff0`, the size and digest of the anaconda.org listing of the file; it was downloaded
and `sha256sum`/`stat` computed independently, and the copy at the mirror prefix below (`repo.prefix.dev`) has the same bytes. It is the only Python
the farm pins, and its one user is `//tools/docs/docblocks:langs_integration`: `tools/docs/docblocks/python.bzl` writes the package's payload
(`pkg-*.tar.zst`) as a tar with `conda_payload` and unpacks that with the pinned `unpack`, which requires the tar's size and sha256
(`_PAYLOAD_SIZE` and `_PAYLOAD_SHA256` in that file: 116357120 bytes, the member decompressed with zstd and hashed). Its `bin/python3.12` links
libpython statically and needs only glibc (its other dependencies are libraries of extension modules those tests do not import). A
repository's own python blocks run with the interpreter its `--python` names; nothing binds this one by default.

## bash 5.3 (the shell of the tests of docsite's publish script)

`rules/pins/pins.bzl` row `bash` pins the conda-forge package `bash-5.3-hc8f965d_0.conda` (linux-64): 2051620 bytes, sha256
`b47d73162d8b008c9984e8fbe207dfe96e9986f943cd158ed29adcec5493eed5`, the size and digest of the anaconda.org listing of the file; it was
downloaded and `sha256sum`/`stat` computed independently, and the copy at the mirror prefix below (`repo.prefix.dev`) has the same bytes.
Its `bin/bash` links `libreadline.so.8` and `libtinfo.so.6`, which the readline and ncurses packages the Postgres fixture already pins
hold (`rules/postgres/pins.bzl`, the same files), and glibc. Its one user is `//tools/docs/docsite:publish_integration`, which runs the
held script `docsite publish-script` writes: `tools/docs/docsite/conda.bzl` writes each of the three packages' payload (`pkg-*.tar.zst`)
as a tar with `conda_payload` and unpacks it with the pinned `unpack`, which requires the tar's size and sha256 (the `conda_prefix`
targets in `tools/docs/docsite/BUCK`: 11069952 bytes for bash, 1996800 for readline and 9861120 for ncurses, each member decompressed
with zstd and hashed). The links of the three tars are all relative and inside them. The test puts the two `lib/` directories on the
`LD_LIBRARY_PATH` of bash alone.

## Starlark conformance data

`starlark/conformance/data/PINS.tsv` pins the vendored evaluation scripts of starlark-rust (commit `e275d8a166e664018e99ac8a1adaa2e7b2c51794`),
their README, the two licence notices and the harness `go.rs` they are read with, one row per file with its sha256 and size.
`//starlark/conformance:pins_unit` recomputes them; `starlark/README.md` says how to re-pin.

## Mirrors

`buildrules.url_map` (rules/core/url_map.bzl) replaces the leading part of a download's URL and nothing else: the sha256 and size are still checked, so a mirror
cannot change the bytes. buck2's `http_file` and `download_file` take one URL and have no fallback, so a mirror is not a second URL on a pin; it is a map a machine
(or the beta stage's retry, `mirror_map` in tools/stage/beta.zig) sets when the primary host fails. Each row below was downloaded from both hosts and the sha256 compared
with the pin's (2026-10-20):

| primary prefix | mirror prefix | pins | identical |
|---|---|---|---|
| `https://github.com/komira-ai/buildrules/releases/download/mirror-busybox-1.35.0/` | `https://busybox.net/downloads/binaries/1.35.0-x86_64-linux-musl/` | busybox 1.35.0 (the pin is the release asset; the map points back at the upstream) | held script checks it: 1131168 bytes, `6e123e7f...1348` |
| `https://ziglang.org/download/` | `https://zig.linus.dev/zig/` (listed in ziglang.org's community-mirrors.txt) | zig 0.12.0, zig 0.15.2 | yes, both |
| `https://conda.anaconda.org/conda-forge/` | `https://repo.prefix.dev/conda-forge/` | libgcc, libstdcxx, python and bash (each compared when it was pinned) | yes, all four |
| `https://nodejs.org/dist/` | `https://registry.npmmirror.com/-/binary/node/` | node 24 | yes |

The conda-forge pins of `rules/coverage/pins.bzl` (kcov's static libraries and the LLVM 23 pieces of the branch coverage of Mojo, `LLVM_BRANCH_PINS`, about 120 MB) are on the
primary host only: they have not been compared with the mirror.

busybox.net is a single origin and has timed out for hours, so busybox 1.35.0 is pinned to a copy: the asset `busybox` of the release `mirror-busybox-1.35.0` of this repository
(`rules/pins/pins.bzl` and `rules/rust/pins.bzl`; the same sha256 and size as before). The upstream URL stays in a comment on the row, and the beta stage's retry maps the asset's prefix
back to busybox.net (first row above). buck2's `download_file` takes one URL, so the fallback is that map and not a second URL on the pin. The asset is uploaded by
`tools/held/mirror-busybox.sh` (dry run by default; `--apply` is the repository owner's go): it downloads the upstream file, checks sha256 and size against `pins.bzl`, creates the
release, uploads, downloads the asset again and checks it. **Run it with `--apply` before this change is merged**: until the asset exists, a download of this pin that the remote cache
does not hold fails with a 404.

Every other pin's host is a single origin too. `ci/pin_mirrors_check.zig` holds the rule for the pin tables: a host other than github.com is listed there with its reason (zig,
node, conda-forge and the Rust distribution servers have mirrors only as the prefix map above, or none; `registry.npmjs.org` rows carry an integrity hash). No mirror was
found or checked for `static.rust-lang.org` (CloudFront) or `registry.npmjs.org`. Moving one of them to a release asset of its own is the same three steps as busybox: a held
upload script, the pin's URL, and the allow-list line removed.

## unpack (the program that unpacks the rest)

Every action that unpacks an archive needs a program that can do it before anything else has been unpacked, and Buck2 has none of its own (`download_file` does not extract; the prelude's
unarchive shells out to the host's `tar`). `tools/bootstrap` is that program: tar, tar.gz, tar.xz and zip, `--strip-components`, the archive's sha256 and size checked before anything is
read, symbolic links and permission bits kept, and every entry that would leave the destination refused (`tools/bootstrap/README.md` lists the rules and the test that holds each).
It is built by the pinned zig 0.15.2 for the three hosts and published as the assets `unpack-linux-x86_64`, `unpack-linux-aarch64` and `unpack-macos-aarch64` of a release of this
repository whose tag is `UNPACK_TAG` in `rules/pins/bootstrap.bzl`; the rows there pin each asset by sha256 and size, as every other download here is.

The rows are the bytes the source makes. The build is reproducible, so `//tools/bootstrap:pin_check_unit` (in `//ci:all`) builds the program for each host from the tree and requires
the sha256 and size of the row to be its: a source change without new rows is red, and the red text names the values to write. A release asset is never replaced; the new programs go under
the next tag (`unpack-2`, ...) and `UNPACK_TAG` and the rows change together. `tools/held/publish_unpack.zig` builds the three, checks them against the rows, and uploads them: a dry run
unless `--apply --work DIR`. The tag ruleset lets only the release bot create a tag, so it runs as the dispatch workflow `.github/workflows/publish-unpack.yml`
(`tools/bootstrap/README.md`, "Publishing"), by hand and from `main` only, and the bot's token is minted in its apply step alone.

**Which rules run it.** `zig_dist` (the zig 0.12.0 and 0.15.2 distributions and the zig of each Mojo toolchain) and the mopm toolchain unpack with it; the Rust, Node and C archives still run
under busybox until their own changes. A rule takes it as an `exec_dep` on `//rules/pins:unpack`, which is the pinned download of the execution platform (`//rules/pins:bootstrap_unpack_<host>`):
no rule builds the program (the zig that builds everything is unpacked by it), and an execution platform with no pin is refused at analysis with the platform named, never given another way to
unpack. `rules/core/unpack.bzl` writes the command, and refuses a rule that does not state all four checks of an archive: its `sha256` and `size_bytes` (the pin's), its format, and `max_output`,
the most decompressed bytes it may hold (`unpack --max-output`: a bomb stops at the limit). The limits are 400 MiB for zig 0.12.0, 448 MiB for zig 0.15.2, 512 MiB for a Mojo toolchain's zig (the graph names any
release) and 64 MiB for a mopm tarball. `//ci:negative.bxl:check` reads every unpacking action of the build and requires the pinned program and the four values.
The output trees are what busybox's `tar` made of the same archives: `//tools/bootstrap:real_unit` compares them entry by entry (kind, executable bit, size, content digest, link target).

`conda_unpack` (`rules/zig` and `rules/mojo/tools`) is not unpack's: the members of a `.conda` package are zstd tars, which `unpack` does not decode, and the programs hold the closure policy of the Mojo
compiler. They do not run busybox, and are unchanged.

Memory (`tools/bootstrap/README.md`, "Limits"): a tar.gz costs about its own size, and a tar.xz about three times its decompressed size, because the standard library's decoder holds a whole xz block.
The zig 0.12.0 tarball peaks at 754 MiB, so an action that unpacks a distribution holds that much while it runs.

On macOS the program is checked in two places, neither of them a pull-request check. On the farm's macOS workers (`.github/workflows/farm-macos.yml`, RELEASING.md "macOS on the farm"),
each unit test is compiled for aarch64-macos on linux and run on a Mac, and the pinned program unpacks the real darwin zig 0.12.0 tarball of `hosts.bzl` (an action input: a Mac action has
no network) into a tree equal to the system tar's, whose zig runs (`tools/bootstrap/src/darwin_test.zig`). On GitHub's `macos-15` runner, while the repository variable `MACOS_ON_FARM` is
not `true`, the `unpack_macos` job of `beta.yml` (a leg of the beta stage of the release) builds the program with the pinned zig for macOS, runs its unit tests natively, unpacks the same
tarball, and runs the zig it made; `ci/unpack_macos_check.zig` holds that job to the table.

The minimum macOS of the macOS programs is 13.0, what the pinned zig 0.15.2 targets for `aarch64-macos` with no version; the pinned cross-built program has it, and it does not depend on the runner, because zig on linux makes it. A build made natively on the runner would take the runner's own version (15.x on `macos-15`), so the job builds unpack again for `-target aarch64-macos.13.0` and reads the Mach-O's `minos` (`ci/macho_minos.zig`, the field `otool -l` prints) of that build and of the pinned program: above 13.0 fails the job. `//tools/bootstrap:unpack_macos_minos` reads the pinned program's on linux, on every pull request. The `tools` job of `beta.yml` reads the shipped `macos-arm64` command line the same way (`//ci:macho_minos_exe`, which runs on linux), so the file the native macOS leg runs is held to 13.0 too.

## Other hosts (linux-aarch64, macos-aarch64)

`rules/pins/hosts.bzl` holds the downloads the two other hosts need from the same upstream releases: zig 0.12.0 and 0.15.2, node 24.21.0 and rustc 1.95.0 and 1.85.0 with
rust-std, cargo, clippy (and llvm-tools for 1.95.0), for `aarch64-unknown-linux-gnu` and `aarch64-apple-darwin`. Sources: ziglang.org's `download/index.json` (zig), nodejs.org's `SHASUMS256.txt`
(node), the `.sha256` file beside each tarball on static.rust-lang.org (rust); the size is the file's `content-length`. `buck2 build //rules/pins:host_downloads`
downloads every row and fails on a sha256 or size that is not the file's; the `host_arm` job of `beta.yml` (the beta stage of the release) runs it on GitHub's `ubuntu-24.04-arm` runner, with the buck2 release that
`tools/buck2` pins for `linux-aarch64`.

What the pins do not do yet: nothing unpacks them, except the zig and mopm of a Mac that runs Buck2 itself. Every other unpack action runs under the pinned busybox, and busybox.net publishes no static 1.35.0 for aarch64 (its multi-arch
1.31.0 build has only a 32-bit `armv8l`, which 64-bit-only Arm cores do not execute; not tried on a runner) and none for macOS. A first-party static build of the same source is the way out, and it is the
next step of the host work, not a pin that exists today.
