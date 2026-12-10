"""mopm 0.0.159's unit graph of examples/mojo/build_setting for linux-64 (`plan --unit-graph --locked --workspace-root`), verbatim: format 7, the package's `[build]`
(`runs-on = "machine"`, `host = "owned"`) in the profile of its program and its test. The fixture of rules/mojo/tests/setting.bzl."""

GRAPH7_JSON = r'''{
  "unit_graph": 7,
  "package": "example/build_setting@0.1.0",
  "mojo": "1.0.0",
  "toolchain": {
    "mojo": "1.0.0",
    "subdir": "linux-64",
    "cc_target": "x86_64-linux-gnu.2.34",
    "closure_sha256": "3ed75e01401544e0d660ee48dc387dacce437e3833ac296d4a0601f28abd4aec",
    "zig": {"version": "0.12.0", "url": "https://ziglang.org/download/0.12.0/zig-linux-x86_64-0.12.0.tar.xz", "sha256": "c7ae866b8a76a568e2d5cfd31fe89cdb629bdd161fdd5018b29a4a0a17045cad", "size": 45480516},
    "components": [
      {"name": "libgcc", "version": "16.2.0", "url": "https://conda.anaconda.org/conda-forge/linux-64/libgcc-16.2.0-ha9f2e26_7.conda", "sha256": "e031634c3a928f9594eba868bc46ef5230d6571a364a0c63215b06c4563bfcea", "size": 1058444},
      {"name": "libstdcxx", "version": "16.2.0", "url": "https://conda.anaconda.org/conda-forge/linux-64/libstdcxx-16.2.0-h934c35e_7.conda", "sha256": "fa7018298629fc429971fffd6ecba3d27a7b02e4e890d6a93ea01ffebe8cb745", "size": 6615436},
      {"name": "mojo-compiler", "version": "1.0.0", "url": "https://conda.modular.com/max/linux-64/mojo-compiler-1.0.0-release.conda", "sha256": "4394c6146d47ec7794a9a3ed5775ae158f59f83f8e1aed59408b17c4909821b3", "size": 68511359}
    ]
  },
  "units": [
    {
      "id": "example/build_setting@0.1.0#mojo1.0.0/bin:where",
      "package": "example/build_setting",
      "import": "build_setting",
      "version": "0.1.0",
      "kind": "bin",
      "srcs": [
        {"path": "examples/mojo/build_setting/src/where.mojo", "sha256": "2f4edb662b3ecc49aa649a8d670be635f06076cb9b395f008e0abaee71a9fef8"}
      ],
      "deps": ["example/build_setting@0.1.0#mojo1.0.0/lib"],
      "natives": [],
      "profile": {"opt": 3, "assert": "none", "debug": false, "runs_on": "machine", "host": "owned"},
      "outputs": ["where"],
      "key": "fd4f337241ec4b0e3f82bfb66309c5a54958d648f3cc76ee7377eebf1f5a49d2"
    },
    {
      "id": "example/build_setting@0.1.0#mojo1.0.0/lib",
      "package": "example/build_setting",
      "import": "build_setting",
      "version": "0.1.0",
      "kind": "lib",
      "root": "examples/mojo/build_setting/src/build_setting",
      "srcs": [
        {"path": "examples/mojo/build_setting/src/build_setting/__init__.mojo", "sha256": "f8187b3207a2fc8fce8823977e78f3e8e1a404215ae28be13cad4c642005da62"}
      ],
      "deps": [],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false},
      "outputs": ["build_setting.mojoc"],
      "key": "79b308b2453ecf13d284a72edf44073c3ad8e14e73164798ee51015fab9ab5b0"
    },
    {
      "id": "example/build_setting@0.1.0#mojo1.0.0/test:examples/mojo/build_setting/tests/test_build_setting.mojo",
      "package": "example/build_setting",
      "import": "build_setting",
      "version": "0.1.0",
      "kind": "test",
      "srcs": [
        {"path": "examples/mojo/build_setting/tests/test_build_setting.mojo", "sha256": "bc3dbcbdab157946ee77a275c0b75b031e436af299f4b8c9cd316e6a98fcab93"}
      ],
      "deps": ["example/build_setting@0.1.0#mojo1.0.0/lib"],
      "natives": [],
      "profile": {"opt": 1, "assert": "all", "debug": false, "runs_on": "machine", "host": "owned"},
      "outputs": ["test_build_setting.pass"],
      "key": "d6fe6a3f23aa1debadc1547f4d6e856c5b083c218940a6c2fbf054aa30b1d73a"
    }
  ]
}
'''
