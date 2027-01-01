# The local cache

The local runner keeps the result of each target, each action and each test in a store: a directory on your machine. A build first
looks in the store. When the store holds the result, the runner prints `hit` and runs nothing. When it does not, the runner builds
the target, prints `ran` and writes the result to the store.

The blocks of this page run in an empty directory with no network, in page order, and the build holds their output to the page.

## 1. Where the store is

The store is `~/.cache/buildrules` when no flag is given. `--store DIR` puts it in `DIR`; the runner makes the directory when it is not
there. The store has the same layout as each store of buildrules:

| path | what it holds |
|---|---|
| `cas/` | the bytes of each file, named by their SHA-256 |
| `trees/` | each directory output, named by the SHA-256 of its record |
| `ns/shared/` | the result record of each target job and the cache record of each action |
| `requests/` | the events of each request, which `buildrules log` prints again |

This repository has one target. The blocks build it into two stores:

```toml file=RULES.toml group=cache
execution_platforms = ["exec"]
globals = "prelude.bzl"

[cells]
root = "."

[platforms]
exec = "root//:exec"
linux = "root//:linux"
```

```sh group=cache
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
printf '%s\n' \
  'def _note(ctx):' \
  '    return [DefaultInfo(default_output = ctx.actions.write(ctx.label.name + ".txt", ctx.attrs.text))]' \
  'note = rule(impl = _note, attrs = {"text": attrs.string()})' > defs.bzl
printf '%s\n' \
  'load("//:defs.bzl", "note")' \
  'constraint_setting(name = "os")' \
  'constraint_value(name = "linux_os", constraint_setting = ":os")' \
  'constraint_value(name = "exec_os", constraint_setting = ":os")' \
  'platform(name = "linux", constraint_values = [":linux_os"])' \
  'platform(name = "exec", constraint_values = [":exec_os"])' \
  'note(name = "greeting", text = "hello")' > RULES
```

The first build into `cache-a` builds the target. The second build finds it:

```sh group=cache
for i in 1 2; do
  buildrules build //:greeting --platform //:linux --store cache-a | while read -r l; do case $l in Request:*) ;; *) echo "$l" ;; esac; done
done
```

```output
ran root//:greeting
Jobs: 1 (cached: 0, ran: 1, failed: 0)
hit root//:greeting
Jobs: 1 (cached: 1, ran: 0, failed: 0)
```

Another store holds nothing yet, so the same build runs again there:

```sh group=cache
buildrules build //:greeting --platform //:linux --store cache-b | while read -r l; do case $l in Request:*) ;; *) echo "$l" ;; esac; done
```

```output
ran root//:greeting
Jobs: 1 (cached: 0, ran: 1, failed: 0)
```

The store now holds `cas`, `ns` and `requests`. `trees` appears when a target has a directory output:

```sh group=cache
for d in cas ns requests; do
  if [ -d "cache-a/$d" ]; then echo "$d"; fi
done
```

```output
cas
ns
requests
```

## 2. What a result is keyed by

A result is kept under a key. The key of a target is made of what the target reads: its label and attributes, the files of its sources,
the `.bzl` files of its rules, its toolchains and platforms, the configuration keys of `RULES.toml`, the version of the engine, and the
result of each dependency. It holds no absolute path. So:

- Two clones of one repository at different paths share the results of one store.
- A change of a source file, of an attribute or of a rule builds again the targets that read it. A target that depends on one of them is
  built again only when the result of that dependency changed. The other targets are found in the store.
- A change of the default of a configuration key in `RULES.toml` changes the key of each target, so each target is built again. So does
  a new version of `buildrules`.

The engine's pages `engine/key/docs/target-key.md` and `engine/key/docs/action-cache.md` give each byte of the two keys.

## 3. Tests

The result of each test is kept in the store with its own key. The status is in the result: `pass`, `fail`, `timeout` or `skip`. The key
is made of the key of the target, the key of the command, the timeout and the value of the configuration key `rerun`. So the same test
at the same inputs does not run again, also when it failed.

To run each test again and keep each target result, declare `rerun` in `RULES.toml`:

```toml
[config.rerun]
type = "string"
default = ""
doc = "Change the value to run every test again."
```

and give a new value: `buildrules test //:hello_unit --config rerun=2`. `rerun` is the one configuration key that the local runner takes.

## 4. Limits

- One person, one store. The local runner writes each result to the shared namespace of the store, as the principal `local`. It does not
  read the results of a farm.
- `buildrules log` reads the events of a request from the store: give it the same `--store`.
- Nothing in the store is needed to build again: when you delete the store, the next build runs each target again and writes a new
  store.
