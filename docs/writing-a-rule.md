# Writing a rule

A rule is a Starlark function that turns the attributes of a target into actions and providers. The build engine follows Buck2:
`rule()`, `attrs`, `provider()`, `ctx.actions` and the builtin providers have Buck2's names, arguments and error texts. So you write a rule
for the engine as you write one for Buck2, and the rules of buildrules are Buck2 rules.

The blocks of this page run in an empty directory with no network, in page order, and the build holds their output to the page. They
write one small repository, as [getting-started.md](getting-started.md) does, and build it with the local runner.

## 1. The repository

`RULES.toml` and the file of globals are the ones of [getting-started.md](getting-started.md):

```toml file=RULES.toml group=rule
execution_platforms = ["exec"]
globals = "prelude.bzl"

[cells]
root = "."

[platforms]
exec = "root//:exec"
linux = "root//:linux"
```

```sh group=rule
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

## 2. rule(), attributes and providers

`rule(impl = F, attrs = {...})` declares a rule. Each key of `attrs` is an attribute of its targets, and its value gives the type. An
attribute with a `default` is optional; an attribute with no default must be given. The engine checks each value against its type when it
reads the build file, with Buck2's error texts.

| attribute | its value in `ctx.attrs` |
|---|---|
| `attrs.string()`, `attrs.int()`, `attrs.bool()` | the value |
| `attrs.list(T)`, `attrs.dict(K, V)`, `attrs.option(T)` | a list, a dict, or the value or `None` |
| `attrs.source()` | a file of the package, as an artifact |
| `attrs.dep(providers = [...])` | a dependency: the target must give each provider of the list |
| `attrs.exec_dep()`, `attrs.toolchain_dep()` | a dependency built for the execution platform: a tool that an action runs |

The function `F` gets `ctx`: `ctx.attrs`, `ctx.label` and `ctx.actions`. It returns a list of providers. `DefaultInfo` gives the default
outputs of the target; `RunInfo` gives the command line of `buildrules run`; `ExternalRunnerTestInfo` makes the target a test.
`provider(fields = [...])` declares a provider of your own. A rule reads it from a dependency with `dep[Provider]`.

`defs.bzl` below holds three rules:

- `greeting` writes a file with `ctx.actions.write` and gives it in `GreetingInfo`, a provider of its own.
- `card` reads `GreetingInfo` from each of its dependencies and writes a JSON file with `ctx.actions.write_json`. `attrs.dep(providers =
  [GreetingInfo])` makes the engine refuse a dependency that does not give it.
- `copy` copies a source file with `ctx.actions.copy_file`.

```sh group=rule
printf '%s\n' \
  'GreetingInfo = provider(fields = ["who", "file"])' \
  'def _greeting(ctx):' \
  '    out = ctx.actions.write(ctx.label.name + ".txt", "hello, " + ctx.attrs.who)' \
  '    return [DefaultInfo(default_output = out), GreetingInfo(who = ctx.attrs.who, file = out)]' \
  'greeting = rule(impl = _greeting, attrs = {"who": attrs.string()})' \
  'def _card(ctx):' \
  '    names = [g[GreetingInfo].who for g in ctx.attrs.greetings]' \
  '    out = ctx.actions.write_json(ctx.label.name + ".json", {"names": names, "title": ctx.attrs.title})' \
  '    return [DefaultInfo(default_output = out)]' \
  'card = rule(impl = _card, attrs = {' \
  '    "title": attrs.string(default = "cards"),' \
  '    "greetings": attrs.list(attrs.dep(providers = [GreetingInfo])),' \
  '})' \
  'def _copy(ctx):' \
  '    return [DefaultInfo(default_output = ctx.actions.copy_file(ctx.label.name + ".txt", ctx.attrs.src))]' \
  'copy = rule(impl = _copy, attrs = {"src": attrs.source()})' > defs.bzl
```

The `RULES` file declares the platforms and a target of each rule. `message.txt` is the source file of `copy`:

```sh group=rule
printf '%s\n' \
  'load("//:defs.bzl", "card", "copy", "greeting")' \
  'constraint_setting(name = "os")' \
  'constraint_value(name = "linux_os", constraint_setting = ":os")' \
  'constraint_value(name = "exec_os", constraint_setting = ":os")' \
  'platform(name = "linux", constraint_values = [":linux_os"])' \
  'platform(name = "exec", constraint_values = [":exec_os"])' \
  'greeting(name = "ada", who = "Ada")' \
  'greeting(name = "lin", who = "Lin")' \
  'card(name = "card", greetings = [":ada", ":lin"])' \
  'copy(name = "copy", src = "message.txt")' > RULES
printf '%s\n' 'first text' > message.txt
```

## 3. Build it

```sh group=rule
buildrules build //:ada //:lin //:card //:copy --platform //:linux | while read -r l; do case $l in Request:*) ;; *) echo "$l" ;; esac; done
```

```output
ran root//:ada
ran root//:lin
ran root//:card
ran root//:copy
Jobs: 4 (cached: 0, ran: 4, failed: 0)
```

The card holds the names it read from the providers of its dependencies:

```sh group=rule
buildrules build //:card --platform //:linux --out card.json > /dev/null
read -r json < card.json || true
echo "$json"
```

```output
{"names":["Ada","Lin"],"title":"cards"}
```

A change of a source file builds again only the targets that read it. Here `copy` runs again, and `ada` is found in the store:

```sh group=rule
printf '%s\n' 'second text' > message.txt
buildrules build //:ada //:copy --platform //:linux | while read -r l; do case $l in Request:*) ;; *) echo "$l" ;; esac; done
buildrules build //:copy --platform //:linux --out copy.txt > /dev/null
read -r text < copy.txt || true
echo "$text"
```

```output
hit root//:ada
ran root//:copy
Jobs: 2 (cached: 1, ran: 1, failed: 0)
second text
```

## 4. Actions

`ctx.actions` declares the actions of a target. Each action has declared inputs and declared outputs. The engine runs it only when the
store holds no result for its key: the key is made of its arguments, its environment, the path, mode and digest of each input, and the
properties of the execution platform.

| action | what it does | where it runs |
|---|---|---|
| `write(name, content, is_executable = False)` | writes a string, a `cmd_args` or a list to a file | in the process of the build |
| `write_json(name, value, pretty = False)` | writes a value as JSON | in the process of the build |
| `copy_file(name, src)`, `symlinked_dir(name, srcs)` | copies a file, or makes a directory of its entries | in the process of the build |
| `download_file(name, url, sha256 = ...)` | downloads a file and checks its hash; a download with no hash is refused | by the fetcher of the build |
| `declare_output(name)` and `run(cmd_args(...), category = ...)` | runs a program that writes the declared outputs | in a sandbox |

A `run` action runs its program in a sandbox that holds only its inputs and has no network. Its program is an input too: an output of a
dependency, often one that `attrs.exec_dep()` or `attrs.toolchain_dep()` names. This rule compiles one C file with a compiler that a
toolchain target gives:

```text
def _object(ctx):
    out = ctx.actions.declare_output(ctx.label.name + ".o")
    cc = ctx.attrs._cc[RunInfo]
    ctx.actions.run(cmd_args(cc, "-c", ctx.attrs.src, "-o", out.as_output()), category = "cc")
    return [DefaultInfo(default_output = out)]

c_object = rule(impl = _object, attrs = {
    "src": attrs.source(),
    "_cc": attrs.exec_dep(default = "//toolchains:cc", providers = [RunInfo]),
})
```

That rule needs a compiler, which the blocks of this page do not have, so the block above is only shown. The rules of buildrules
(`rules/zig`, `rules/cxx`, `rules/rust`, `rules/node`, `rules/mojo`) are rules of this kind, and their compilers are pinned downloads.

## 5. What is different from Buck2

The rules are the same. The differences are in the files around them and in the commands: [buck2-differences.md](buck2-differences.md)
lists each of them.
