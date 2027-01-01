# Getting started

This page shows how to build with `buildrules` on your own machine. You install the program, write a `RULES.toml` and a `RULES` file,
and then build, run and test targets. You do not need a farm, a service or an account.

The blocks of this page run in an empty directory with no network, in page order, and the build holds their output to the page. They use
the local runner: [local.md](local.md) tells what it does, and [local-cache.md](local-cache.md) tells where it keeps its results.

## 1. Install the program

A release carries `buildrules` as a static program for `linux-x86_64`, `linux-aarch64` and `macos-arm64`. Download the tarball of your
platform, check its sha256, and put `buildrules` on your `PATH`. [how.md](how.md), section "Get the command line", gives the commands,
the install script and the other ways to get it. The local runner builds on Linux on x86_64.

Make sure that your shell finds it:

```sh
command -v buildrules > /dev/null && echo found
```

```output
found
```

## 2. Write RULES.toml

`RULES.toml` is one file at the root of the repository. It gives the cells, the file of globals that each build file reads, and the
platforms. [rules-toml.md](rules-toml.md) gives each key.

```toml file=RULES.toml group=start
execution_platforms = ["exec"]
globals = "prelude.bzl"

[cells]
root = "."

[platforms]
exec = "root//:exec"
linux = "root//:linux"
```

## 3. Write the globals and a rule

The file of globals gives each build file the rules that make the platforms. A repository that uses Buck2's prelude names the prelude's
file here ([prelude.md](prelude.md)). This small repository writes its own:

```sh group=start
printf '%s\n' \
  'def _impl(ctx):' \
  '    return [DefaultInfo()]' \
  'constraint_setting = rule(impl = _impl, is_configuration_rule = True, attrs = {})' \
  'constraint_value = rule(impl = _impl, is_configuration_rule = True, attrs = {' \
  '    "constraint_setting": attrs.dep(providers = [ConstraintSettingInfo]),' \
  '})' \
  'platform = rule(impl = _impl, is_configuration_rule = True, attrs = {' \
  '    "constraint_values": attrs.list(attrs.dep(providers = [ConfigurationInfo]), default = []),' \
  '})' > prelude.bzl
```

`defs.bzl` holds two rules. `note` writes a file of text. `command` gives a `RunInfo`: the command line that `buildrules run` runs.
[writing-a-rule.md](writing-a-rule.md) tells how to write a rule.

```sh group=start
printf '%s\n' \
  'def _note(ctx):' \
  '    return [DefaultInfo(default_output = ctx.actions.write(ctx.label.name + ".txt", ctx.attrs.text))]' \
  'note = rule(impl = _note, attrs = {' \
  '    "text": attrs.string(),' \
  '    "deps": attrs.list(attrs.dep(), default = []),' \
  '})' \
  'def _command(ctx):' \
  '    return [DefaultInfo(), RunInfo(args = cmd_args(ctx.attrs.argv))]' \
  'command = rule(impl = _command, attrs = {"argv": attrs.list(attrs.string())})' > defs.bzl
```

## 4. Write a RULES file

A `RULES` file is the build file of a package: the directory that holds it. It has the same form as a Buck2 `BUCK` file. It loads rules
and calls them, and each call declares a target. This one declares the platforms, two notes and one command:

```sh group=start
printf '%s\n' \
  'load("//:defs.bzl", "command", "note")' \
  'constraint_setting(name = "os")' \
  'constraint_value(name = "linux_os", constraint_setting = ":os")' \
  'constraint_value(name = "exec_os", constraint_setting = ":os")' \
  'platform(name = "linux", constraint_values = [":linux_os"])' \
  'platform(name = "exec", constraint_values = [":exec_os"])' \
  'note(name = "greeting", text = "hello")' \
  'note(name = "banner", text = "*** hello ***", deps = [":greeting"])' \
  'command(name = "users_of", argv = ["buildrules", "rdeps"])' > RULES
```

A repository that builds with Buck2 has `BUCK` files. `buildrules convert` writes a `RULES` file beside each `BUCK` file, byte for byte,
and `build_file_name = "BUCK"` in `RULES.toml` reads the `BUCK` files as they are ([buck2-differences.md](buck2-differences.md)).

## 5. Build

`buildrules build` builds each target and prints one line for each: `ran` when it built the target now, `hit` when the result was in the
store. Then it prints the summary line. The first line of each build is `Request: ID`, with a different ID each time. The blocks on this
page do not show that line (the `while` loop removes it).

```sh group=start
buildrules build //:greeting //:banner --platform //:linux | while read -r l; do case $l in Request:*) ;; *) echo "$l" ;; esac; done
```

```output
ran root//:greeting
ran root//:banner
Jobs: 2 (cached: 0, ran: 2, failed: 0)
```

`--out PATH` copies the outputs. With one output, the file goes to PATH itself:

```sh group=start
buildrules build //:greeting --platform //:linux --out greeting.txt > /dev/null
read -r text < greeting.txt || true
echo "$text"
```

```output
hello
```

## 6. Run

`buildrules run TARGET` builds one target and then runs the command line of its `RunInfo`. The arguments after `--` go after that
command line. The `Request:` line, the line of the target and the summary line go to standard error; standard output is the program's.

In your repository, the program is usually an output of a rule, for example the executable of a `zig_exe`. This page has no compiler,
so its `command` target runs `buildrules` itself: `buildrules rdeps //:greeting` prints `greeting` and each target that depends on it.

```sh group=start
buildrules run //:users_of --platform //:linux -- //:greeting 2> /dev/null
```

```output
root//:banner
root//:greeting
```

## 7. Test

`buildrules test TARGET` builds the target and runs each test it selects: a target that gives `ExternalRunnerTestInfo`, or the members
of a `test_suite`. It prints a line for each test (`pass`, `fail`, `timeout`, `skip` or `refused`), the line
`Tests: N (pass: N, fail: N, timeout: N, skip: N, refused: N)`, and the summary line. The store keeps the result of each test, whatever its
status, so the same test at the same inputs does not run again.

A test runs its command in the sandbox of the local runner, which holds only the inputs of the command. So the program of a test is an
output of a rule or a file of the repository, and a rule that compiles it downloads its pinned compiler. The blocks of this page have no
network, so this block is only checked, not run:

```sh no_run
buildrules test //:hello_unit //:hello
```

## 8. Build programs with the rules of buildrules

The rules of buildrules are a cell. `RULES.toml` names it in `[cells]`, as a directory of your repository. `[external_cells]` pins a cell
by its commit and the digest of its tree ([rules-toml.md](rules-toml.md)), but no command of `buildrules` fetches an external cell yet.

Each rule below downloads a pinned toolchain, so the blocks of this section do not run here. The CI of this repository builds the same
calls with Buck2, in `examples/zig`, `examples/node` and `examples/mojo`. [how.md](how.md), section 3, gives more about each language.

A Zig program and its unit tests. The executable is built only when its unit tests pass:

```text
load("@buildrules//rules/zig:zig.bzl", "zig_exe", "zig_test")

zig_test(
    name = "hello_unit",
    src = "hello_test.zig",
    imports = ["hello.zig"],
)

zig_exe(
    name = "hello",
    src = "main.zig",
    imports = ["hello.zig"],
    unit_tests = [":hello_unit"],
)
```

An npm package. `buildrules npm sync` reads `package.json` and `package-lock.json` and writes `buildrules.bzl`, which binds the table of
the lockfile to `npm_package`:

```text
load(":buildrules.bzl", "npm_package")

npm_package(path = ".")
```

A Mojo package. `buildrules mojo sync` reads the unit graph of mopm and writes `buildrules.mojo.bzl` beside the package's `mopm.toml`:

```text
load(":buildrules.mojo.bzl", "mojo_package")

mojo_package(path = ".")
```

Build them:

```sh ignore (each rule downloads a pinned toolchain, and the blocks of this page run with no network)
buildrules build //zig:hello //web:dist //pkg:lib
```

## 9. Next

- [commands.md](commands.md): each command and its flags.
- [writing-a-rule.md](writing-a-rule.md): `rule()`, attributes, providers and actions.
- [local-cache.md](local-cache.md): the store of the local runner.
- [public-and-farm.md](public-and-farm.md): what changes when a build runs on a farm.
