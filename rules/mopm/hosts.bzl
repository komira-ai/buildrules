"""The mopm release tarballs of the hosts other than linux x86_64: URL, sha256, size and the directory each unpacks into.

A Mojo package built for linux aarch64 or macOS arm64 is planned, packed and compiled by a mopm that runs on that host (rules/mojo/exec.bzl), so
`toolchains//:mopm_<v>` is a `select` on the host that runs it. The rows below are those of the same release as the linux x86_64 row of
`MOPM_VERSIONS` (rules/mopm/pins.bzl): the sha256 is the one in the release's `SHA256SUMS` and the size the asset's, and each tarball unpacks into
`mopm-<version>-<platform>/{mopm,LICENSE}`. The spelling of the key is the one of `host_name()` (rules/platforms.bzl) and rules/pins/hosts.bzl.

A version with no row here has no pin for that host: a Mojo package that needs its mopm there fails analysis and says which version and host (rules/mopm/toolchain.bzl),
and a version the user pins in `buildrules-pins.toml` has linux x86_64 only. Every version of `MOPM_VERSIONS` has a row here for both hosts except 0.0.48, which is kept
linux x86_64 only as the subject of that refusal's check (ci/exec_select.bzl); `mopm-pin / verify` (ci/mopm_pin.zig, `linux_x86_64_only`) fails on any other version
without both. Never copy a hash from another release.
"""

MOPM_HOST_ASSETS = {
    "0.0.73": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.73/mopm-0.0.73-linux-aarch64.tar.gz",
            "sha256": "ef8ee9457d792c8fc4155ea04fcd0699d44834cb08d54fe0e72c7e9cbd5327c2",
            "size": 1253487,
            "dir": "mopm-0.0.73-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.73/mopm-0.0.73-macos-arm64.tar.gz",
            "sha256": "2cf41ad9368186b30e40d2d690910eb9c3e33b167c22f730a779b16b8ff85ddb",
            "size": 1290580,
            "dir": "mopm-0.0.73-macos-arm64",
        },
    },
    "0.0.81": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.81/mopm-0.0.81-linux-aarch64.tar.gz",
            "sha256": "7cba13c4f348ae862d95a1bbe07167210de10ca8ac1abbebcd2bb7954cc54cfe",
            "size": 1260526,
            "dir": "mopm-0.0.81-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.81/mopm-0.0.81-macos-arm64.tar.gz",
            "sha256": "26955e36948fa10ee38baf5d3ce2873058c4e33201e9eb8cff1709bbfce58985",
            "size": 1297577,
            "dir": "mopm-0.0.81-macos-arm64",
        },
    },
    "0.0.83": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.83/mopm-0.0.83-linux-aarch64.tar.gz",
            "sha256": "33deb4e8b1fdc059b7cf774eb426611c9b4edf7770ce922cc5e47c79f4dba212",
            "size": 1311237,
            "dir": "mopm-0.0.83-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.83/mopm-0.0.83-macos-arm64.tar.gz",
            "sha256": "f707288196c7256648a2023d45e5aa7e6577124e0eb6bb0cc36191041c2798a8",
            "size": 1353076,
            "dir": "mopm-0.0.83-macos-arm64",
        },
    },
    "0.0.85": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.85/mopm-0.0.85-linux-aarch64.tar.gz",
            "sha256": "59515f974676e91d017e2c86d2971a97eb1f6fec296ca1aed42538400ca37e68",
            "size": 1311922,
            "dir": "mopm-0.0.85-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.85/mopm-0.0.85-macos-arm64.tar.gz",
            "sha256": "d9e3ce9b40e9301bbf33f4ff0cc2f0a7bcabe52ac05c7e8a5d045a1f3e09b15f",
            "size": 1353538,
            "dir": "mopm-0.0.85-macos-arm64",
        },
    },
    "0.0.86": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.86/mopm-0.0.86-linux-aarch64.tar.gz",
            "sha256": "8e111516508f9fb599e4c78167c353bf4cb5c3bbff0aaf045b6504aa69e005f1",
            "size": 1310812,
            "dir": "mopm-0.0.86-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.86/mopm-0.0.86-macos-arm64.tar.gz",
            "sha256": "ea2e27a787a54c9ce5c4aff652276828a45f98ab568ffd9f5dd9278294ce9a08",
            "size": 1352329,
            "dir": "mopm-0.0.86-macos-arm64",
        },
    },
    "0.0.101": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.101/mopm-0.0.101-linux-aarch64.tar.gz",
            "sha256": "4a9ebecd61801bab1b0d8d00d9c6330681f5f86043aceb35c5ec4546b5ded865",
            "size": 1329270,
            "dir": "mopm-0.0.101-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.101/mopm-0.0.101-macos-arm64.tar.gz",
            "sha256": "99e2083041cc30f6165406fce24a1e2f1c6a91a1e1d55d51393a9a8b23a5333f",
            "size": 1370189,
            "dir": "mopm-0.0.101-macos-arm64",
        },
    },
    "0.0.113": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.113/mopm-0.0.113-linux-aarch64.tar.gz",
            "sha256": "b924fd6c69e11102b8c58c4a9c4579f73e0374d1cd1168cc1f058db43c2a40cf",
            "size": 1621843,
            "dir": "mopm-0.0.113-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.113/mopm-0.0.113-macos-arm64.tar.gz",
            "sha256": "039cb4b6b24617dfcd2d9afae9441877a1a5397887120563703dd34212fe9f22",
            "size": 1679774,
            "dir": "mopm-0.0.113-macos-arm64",
        },
    },
    "0.0.135": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.135/mopm-0.0.135-linux-aarch64.tar.gz",
            "sha256": "d8c494e86ae6c77857fbfbf0cee84193e27498fe0c6dcb057b35f29a2100926d",
            "size": 1640119,
            "dir": "mopm-0.0.135-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.135/mopm-0.0.135-macos-arm64.tar.gz",
            "sha256": "aa6f654519476d749a357fd03f39604dbabc51169cbfb6b389ddb99ba9bbd1ec",
            "size": 1699329,
            "dir": "mopm-0.0.135-macos-arm64",
        },
    },
    "0.0.138": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.138/mopm-0.0.138-linux-aarch64.tar.gz",
            "sha256": "b28c3d9eff71309b2da075b5b8c8ddcd6fb5f9c33d822f0a42a1a06a6ae6b1b8",
            "size": 1708275,
            "dir": "mopm-0.0.138-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.138/mopm-0.0.138-macos-arm64.tar.gz",
            "sha256": "be374a975d91316cea2a18eab545c80aa96b46cd5934f3e0ce14e31630939605",
            "size": 1773408,
            "dir": "mopm-0.0.138-macos-arm64",
        },
    },
    "0.0.151": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.151/mopm-0.0.151-linux-aarch64.tar.gz",
            "sha256": "61b793c08884195006e39dd5a1a5da2018ef8ee142f86197b083c109cc0dcca6",
            "size": 1718614,
            "dir": "mopm-0.0.151-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.151/mopm-0.0.151-macos-arm64.tar.gz",
            "sha256": "01dd0caa293bdb59606e4d3cdfdca2ebce15c81c72992d4acafd1a5c8be3672a",
            "size": 1784232,
            "dir": "mopm-0.0.151-macos-arm64",
        },
    },
    "0.0.159": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.159/mopm-0.0.159-linux-aarch64.tar.gz",
            "sha256": "4be475410bf7967b80ff69c3ec879b91ad022a6519c7f54cec1fd45b1c0839cd",
            "size": 1734434,
            "dir": "mopm-0.0.159-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.159/mopm-0.0.159-macos-arm64.tar.gz",
            "sha256": "c363c7aa90dbbdfa409246c13d9ccdade3ffaeac9b4870b01bb6fc8537d80ae5",
            "size": 1801570,
            "dir": "mopm-0.0.159-macos-arm64",
        },
    },
    "0.0.168": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.168/mopm-0.0.168-linux-aarch64.tar.gz",
            "sha256": "390adbe06b885c8814a459d7e67e53eb83a6a16f08651caad8a9b8515d90e7e0",
            "size": 1744346,
            "dir": "mopm-0.0.168-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.168/mopm-0.0.168-macos-arm64.tar.gz",
            "sha256": "928b68a63d19583b2ceafb3bc39b6f91f3c9118d142e6eba37b0b63fe0e9b886",
            "size": 1812615,
            "dir": "mopm-0.0.168-macos-arm64",
        },
    },
    "0.0.173": {
        "linux-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.173/mopm-0.0.173-linux-aarch64.tar.gz",
            "sha256": "e3f6b9d1f696ce6dbe9cde53e2b0485c85636f37d7813c70c285078dbdc58065",
            "size": 1777741,
            "dir": "mopm-0.0.173-linux-aarch64",
        },
        "macos-aarch64": {
            "url": "https://github.com/komira-ai/mopm/releases/download/v0.0.173/mopm-0.0.173-macos-arm64.tar.gz",
            "sha256": "52259aedc5611f944be26f49ce648cc040b96448a28a7fa77fe163aa890f2ef8",
            "size": 1846979,
            "dir": "mopm-0.0.173-macos-arm64",
        },
    },
}
