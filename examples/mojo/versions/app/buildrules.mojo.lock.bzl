# Fixture (examples/mojo/versions/README.md): what `buildrules mojo sync` writes for a mopm.toml that lists four Mojo versions. GRAPH is the pinned mopm's
# own output for Mojo 1.0.0; the blocks of 1.1.0, 1.2.0 and 1.3.0 are that graph with the version and the closure hash replaced by hand, with the compiler
# package for 1.1.0 and 1.2.0 and, for 1.3.0, the toolchain section mopm 0.0.168 prints (examples/mojo/mojo13), and MOJOS names the four.
SCHEMA = 1
MOPM = {"version": "0.0.48", "origin": "builtin", "workspace_root": True}
MOJO = "1.0.0"
CLOSURE_SHA256 = "fd654c4192487587d8f8d9402d060e45e218b79da7b8964503a703710e49b15d"
MANIFEST_SHA256 = {
    "../../mopm-toolchain.toml": "9448a09a1f7bd0e205c1044dd369f6143163628a3ebb027034fe0272d2065750",
    "../util/mopm.toml": "e5fa8b5a93d1208e1a3abee9b1627eb8b54c6b07b8c90c8e159e8e40f3cebca0",
    "mopm.lock": "a813d40d6b3b864d81c9ed32fbc45a25703f4bd3ba4e17da4f407088fa390f12",
    "mopm.toml": "bbc373b57d778d60c9121411d89568a7477327bc20c06bb1a557ff8bc182469e",
}
GRAPH_JSON = r'''{
  "unit_graph": 2,
  "package": "versions_app@0.1.0",
  "mojo": "1.0.0",
  "toolchain": {
    "mojo": "1.0.0",
    "subdir": "linux-64",
    "cc_target": "x86_64-linux-gnu.2.34",
    "closure_sha256": "fd654c4192487587d8f8d9402d060e45e218b79da7b8964503a703710e49b15d",
    "zig": {"version": "0.12.0", "url": "https://ziglang.org/download/0.12.0/zig-linux-x86_64-0.12.0.tar.xz", "sha256": "c7ae866b8a76a568e2d5cfd31fe89cdb629bdd161fdd5018b29a4a0a17045cad", "size": 45480516},
    "components": [
      {"name": "libgcc", "version": "16.2.0", "url": "https://conda.anaconda.org/conda-forge/linux-64/libgcc-16.2.0-ha9f2e26_7.conda", "sha256": "e031634c3a928f9594eba868bc46ef5230d6571a364a0c63215b06c4563bfcea", "size": 1058444},
      {"name": "libstdcxx", "version": "16.2.0", "url": "https://conda.anaconda.org/conda-forge/linux-64/libstdcxx-16.2.0-h934c35e_7.conda", "sha256": "fa7018298629fc429971fffd6ecba3d27a7b02e4e890d6a93ea01ffebe8cb745", "size": 6615436},
      {"name": "mojo-compiler", "version": "1.0.0", "url": "https://conda.modular.com/max/linux-64/mojo-compiler-1.0.0-release.conda", "sha256": "4394c6146d47ec7794a9a3ed5775ae158f59f83f8e1aed59408b17c4909821b3", "size": 68511359}
    ]
  },
  "units": [
    {
      "id": "versions_app@0.1.0#mojo1.0.0/lib",
      "package": "versions_app",
      "version": "0.1.0",
      "kind": "lib",
      "root": "examples/mojo/versions/app/src/versions_app",
      "srcs": [
        {"path": "examples/mojo/versions/app/src/versions_app/__init__.mojo", "sha256": "2db2f59d144a9434a50713b5aefa917cb41633743e5a0a1f7cc7fc2576003ba0"}
      ],
      "deps": ["versions_util@0.1.0#mojo1.0.0/lib"],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["versions_app.mojoc"]
    },
    {
      "id": "versions_app@0.1.0#mojo1.0.0/test:examples/mojo/versions/app/tests/test_versions_app.mojo",
      "package": "versions_app",
      "version": "0.1.0",
      "kind": "test",
      "srcs": [
        {"path": "examples/mojo/versions/app/tests/test_versions_app.mojo", "sha256": "e74519a70b69ffac9713ef5938a4b154632cad6640a9e46693fa6fd67d0cf6db"}
      ],
      "deps": ["versions_app@0.1.0#mojo1.0.0/lib"],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["test_versions_app.pass"]
    },
    {
      "id": "versions_util@0.1.0#mojo1.0.0/lib",
      "package": "versions_util",
      "version": "0.1.0",
      "kind": "lib",
      "root": "examples/mojo/versions/util/src/versions_util",
      "deps": [],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["versions_util.mojoc"]
    }
  ]
}
'''
GRAPH = json.decode(GRAPH_JSON)
GRAPH_JSON_MOJO_1_1_0 = r'''{
  "unit_graph": 2,
  "package": "versions_app@0.1.0",
  "mojo": "1.1.0",
  "toolchain": {
    "mojo": "1.1.0",
    "subdir": "linux-64",
    "cc_target": "x86_64-linux-gnu.2.34",
    "closure_sha256": "291873e432f256930c957d2e816a0e8bf8b750ff745e26469fc8ae6f92b7547f",
    "zig": {"version": "0.12.0", "url": "https://ziglang.org/download/0.12.0/zig-linux-x86_64-0.12.0.tar.xz", "sha256": "c7ae866b8a76a568e2d5cfd31fe89cdb629bdd161fdd5018b29a4a0a17045cad", "size": 45480516},
    "components": [
      {"name": "libgcc", "version": "16.2.0", "url": "https://conda.anaconda.org/conda-forge/linux-64/libgcc-16.2.0-ha9f2e26_7.conda", "sha256": "e031634c3a928f9594eba868bc46ef5230d6571a364a0c63215b06c4563bfcea", "size": 1058444},
      {"name": "libstdcxx", "version": "16.2.0", "url": "https://conda.anaconda.org/conda-forge/linux-64/libstdcxx-16.2.0-h934c35e_7.conda", "sha256": "fa7018298629fc429971fffd6ecba3d27a7b02e4e890d6a93ea01ffebe8cb745", "size": 6615436},
      {"name": "mojo-compiler", "version": "1.1.0", "url": "https://conda.modular.com/max/linux-64/mojo-compiler-1.1.0-release.conda", "sha256": "1ff52b39a0d2a1bedb8c4705aadc460205ca62fc19f63426bc545e4b60a31aa0", "size": 69781261}
    ]
  },
  "units": [
    {
      "id": "versions_app@0.1.0#mojo1.1.0/lib",
      "package": "versions_app",
      "version": "0.1.0",
      "kind": "lib",
      "root": "examples/mojo/versions/app/src/versions_app",
      "srcs": [
        {"path": "examples/mojo/versions/app/src/versions_app/__init__.mojo", "sha256": "2db2f59d144a9434a50713b5aefa917cb41633743e5a0a1f7cc7fc2576003ba0"}
      ],
      "deps": ["versions_util@0.1.0#mojo1.1.0/lib"],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["versions_app.mojoc"]
    },
    {
      "id": "versions_app@0.1.0#mojo1.1.0/test:examples/mojo/versions/app/tests/test_versions_app.mojo",
      "package": "versions_app",
      "version": "0.1.0",
      "kind": "test",
      "srcs": [
        {"path": "examples/mojo/versions/app/tests/test_versions_app.mojo", "sha256": "e74519a70b69ffac9713ef5938a4b154632cad6640a9e46693fa6fd67d0cf6db"}
      ],
      "deps": ["versions_app@0.1.0#mojo1.1.0/lib"],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["test_versions_app.pass"]
    },
    {
      "id": "versions_util@0.1.0#mojo1.1.0/lib",
      "package": "versions_util",
      "version": "0.1.0",
      "kind": "lib",
      "root": "examples/mojo/versions/util/src/versions_util",
      "deps": [],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["versions_util.mojoc"]
    }
  ]
}
'''
GRAPH_JSON_MOJO_1_2_0 = r'''{
  "unit_graph": 2,
  "package": "versions_app@0.1.0",
  "mojo": "1.2.0",
  "toolchain": {
    "mojo": "1.2.0",
    "subdir": "linux-64",
    "cc_target": "x86_64-linux-gnu.2.34",
    "closure_sha256": "dcff0208cf6e6e2217e863a311f72b8d3363aa1db21a0d6a964b29e4b8a87d49",
    "zig": {"version": "0.12.0", "url": "https://ziglang.org/download/0.12.0/zig-linux-x86_64-0.12.0.tar.xz", "sha256": "c7ae866b8a76a568e2d5cfd31fe89cdb629bdd161fdd5018b29a4a0a17045cad", "size": 45480516},
    "components": [
      {"name": "libgcc", "version": "16.2.0", "url": "https://conda.anaconda.org/conda-forge/linux-64/libgcc-16.2.0-ha9f2e26_7.conda", "sha256": "e031634c3a928f9594eba868bc46ef5230d6571a364a0c63215b06c4563bfcea", "size": 1058444},
      {"name": "libstdcxx", "version": "16.2.0", "url": "https://conda.anaconda.org/conda-forge/linux-64/libstdcxx-16.2.0-h934c35e_7.conda", "sha256": "fa7018298629fc429971fffd6ecba3d27a7b02e4e890d6a93ea01ffebe8cb745", "size": 6615436},
      {"name": "mojo-compiler", "version": "1.2.0", "url": "https://conda.modular.com/max/linux-64/mojo-compiler-1.2.0-release.conda", "sha256": "a746d7db173a9882e7073ae6d905acfe383a754faecb4a53710b7b90db377e6b", "size": 71258238}
    ]
  },
  "units": [
    {
      "id": "versions_app@0.1.0#mojo1.2.0/lib",
      "package": "versions_app",
      "version": "0.1.0",
      "kind": "lib",
      "root": "examples/mojo/versions/app/src/versions_app",
      "srcs": [
        {"path": "examples/mojo/versions/app/src/versions_app/__init__.mojo", "sha256": "2db2f59d144a9434a50713b5aefa917cb41633743e5a0a1f7cc7fc2576003ba0"}
      ],
      "deps": ["versions_util@0.1.0#mojo1.2.0/lib"],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["versions_app.mojoc"]
    },
    {
      "id": "versions_app@0.1.0#mojo1.2.0/test:examples/mojo/versions/app/tests/test_versions_app.mojo",
      "package": "versions_app",
      "version": "0.1.0",
      "kind": "test",
      "srcs": [
        {"path": "examples/mojo/versions/app/tests/test_versions_app.mojo", "sha256": "e74519a70b69ffac9713ef5938a4b154632cad6640a9e46693fa6fd67d0cf6db"}
      ],
      "deps": ["versions_app@0.1.0#mojo1.2.0/lib"],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["test_versions_app.pass"]
    },
    {
      "id": "versions_util@0.1.0#mojo1.2.0/lib",
      "package": "versions_util",
      "version": "0.1.0",
      "kind": "lib",
      "root": "examples/mojo/versions/util/src/versions_util",
      "deps": [],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["versions_util.mojoc"]
    }
  ]
}
'''
GRAPH_JSON_MOJO_1_3_0 = r'''{
  "unit_graph": 2,
  "package": "versions_app@0.1.0",
  "mojo": "1.3.0",
  "toolchain": {
    "mojo": "1.3.0",
    "subdir": "linux-64",
    "cc_target": "x86_64-linux-gnu.2.34",
    "closure_sha256": "e8ee6069fcb4d59e98b1d9476bb9fdedfc621731f93b00412c4e1963931f24f6",
    "zig": {"version": "0.12.0", "url": "https://ziglang.org/download/0.12.0/zig-linux-x86_64-0.12.0.tar.xz", "sha256": "c7ae866b8a76a568e2d5cfd31fe89cdb629bdd161fdd5018b29a4a0a17045cad", "size": 45480516},
    "components": [
      {"name": "libgcc", "version": "16.2.0", "url": "https://conda.anaconda.org/conda-forge/linux-64/libgcc-16.2.0-ha9f2e26_8.conda", "sha256": "95d27d2942f5fc6e381bfd5e3113476aa67e92a79f74c482685fb423cc114618", "size": 1059928},
      {"name": "libstdcxx", "version": "16.2.0", "url": "https://conda.anaconda.org/conda-forge/linux-64/libstdcxx-16.2.0-h934c35e_8.conda", "sha256": "c5b1574a8f1a09ef5bd949726861969e096cd6196e28bb423776156c4dc2a399", "size": 6616511},
      {"name": "mojo-compiler", "version": "1.3.0", "url": "https://conda.modular.com/max/linux-64/mojo-compiler-1.3.0-release.conda", "sha256": "447ca10a96813d70f8ae7e8cb6e5d0b43b426081456d1cd1b15eea78388448b4", "size": 55336156}
    ]
  },
  "units": [
    {
      "id": "versions_app@0.1.0#mojo1.3.0/lib",
      "package": "versions_app",
      "version": "0.1.0",
      "kind": "lib",
      "root": "examples/mojo/versions/app/src/versions_app",
      "srcs": [
        {"path": "examples/mojo/versions/app/src/versions_app/__init__.mojo", "sha256": "2db2f59d144a9434a50713b5aefa917cb41633743e5a0a1f7cc7fc2576003ba0"}
      ],
      "deps": ["versions_util@0.1.0#mojo1.3.0/lib"],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["versions_app.mojoc"]
    },
    {
      "id": "versions_app@0.1.0#mojo1.3.0/test:examples/mojo/versions/app/tests/test_versions_app.mojo",
      "package": "versions_app",
      "version": "0.1.0",
      "kind": "test",
      "srcs": [
        {"path": "examples/mojo/versions/app/tests/test_versions_app.mojo", "sha256": "e74519a70b69ffac9713ef5938a4b154632cad6640a9e46693fa6fd67d0cf6db"}
      ],
      "deps": ["versions_app@0.1.0#mojo1.3.0/lib"],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["test_versions_app.pass"]
    },
    {
      "id": "versions_util@0.1.0#mojo1.3.0/lib",
      "package": "versions_util",
      "version": "0.1.0",
      "kind": "lib",
      "root": "examples/mojo/versions/util/src/versions_util",
      "deps": [],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["versions_util.mojoc"]
    }
  ]
}
'''
MOJOS = {
    "1.0.0": {"CLOSURE_SHA256": CLOSURE_SHA256, "GRAPHS": {"linux-64": GRAPH}},
    "1.1.0": {"CLOSURE_SHA256": "291873e432f256930c957d2e816a0e8bf8b750ff745e26469fc8ae6f92b7547f", "GRAPHS": {"linux-64": json.decode(GRAPH_JSON_MOJO_1_1_0)}},
    "1.2.0": {"CLOSURE_SHA256": "dcff0208cf6e6e2217e863a311f72b8d3363aa1db21a0d6a964b29e4b8a87d49", "GRAPHS": {"linux-64": json.decode(GRAPH_JSON_MOJO_1_2_0)}},
    "1.3.0": {"CLOSURE_SHA256": "e8ee6069fcb4d59e98b1d9476bb9fdedfc621731f93b00412c4e1963931f24f6", "GRAPHS": {"linux-64": json.decode(GRAPH_JSON_MOJO_1_3_0)}},
}
