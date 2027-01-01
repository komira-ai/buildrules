# Public and farm

The build engine makes the same key for a target on your machine and on a farm. It keeps its results in stores of one layout. The files
of a repository (`RULES`, `RULES.toml` and the `.bzl` files) do not name a farm.

To the repository, a farm is configuration. You give its addresses and the properties of its workers to the program that runs the build.
You put them in a flag or in a file that you do not commit. This page tells where each of them goes. It names no address: a farm is
yours, and so are its addresses.

The blocks of this page run in an empty directory with no network, in page order, and the build holds their output to the page.

## 1. What is the same

- The key of a target is made of what the target reads ([local-cache.md](local-cache.md), "What a result is keyed by"). It holds no
  address, no host name and no absolute path, so one target at one commit has one key on each machine.
- A store has one layout for each runner: the bytes of each file under `cas/`, directory records under `trees/`, and the records of
  targets and actions under `ns/`. A store on your disk and the store of a farm name a record by the same key, in the same format.
- The rules, the pinned toolchains and the sandbox of an action are the same: an action has only its declared inputs and no network.

The store of a local build has that layout. The result of each target is under `ns/shared/tr/`, and the record of each action is under
`ns/shared/ac/`:

```toml file=RULES.toml group=farm
execution_platforms = ["exec"]
globals = "prelude.bzl"

[cells]
root = "."

[platforms]
exec = "root//:exec"
linux = "root//:linux"
```

```sh group=farm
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
buildrules build //:greeting --platform //:linux --store store > /dev/null
for d in tr ac; do
  if [ -d "store/ns/shared/$d" ]; then echo "ns/shared/$d"; fi
done
```

```output
ns/shared/tr
ns/shared/ac
```

## 2. What is different

| | your machine | a farm |
|---|---|---|
| who runs the actions | the local runner of `buildrules build`, `test` and `run` | the workers of the farm |
| where the results are | the store directory, `~/.cache/buildrules` or `--store DIR` | the store of the farm |
| who can read a result | you | each person and job that the farm lets read its store |
| what you configure | nothing | the addresses of the farm and the properties of its workers |

The local runner writes each result as the principal `local` and does not read the results of a farm ([local.md](local.md), "Limits").

## 3. Where the configuration goes

**`buildrules build`, `test` and `run`** build on your machine. They have no flag that names a farm.

**Queries** (`deps`, `rdeps`, `owners`, `targets`, `uquery`, `affected`) with no store flag evaluate the build files of the working
directory. With a flag, they read a stored build graph. `--store DIR` reads a directory.
`--endpoint URL --bucket NAME` reads a store behind an S3 front, and signs each request with `AWS_ACCESS_KEY_ID`,
`AWS_SECRET_ACCESS_KEY` and `AWS_REGION` when they are set. The address is a flag of each command, not a file of the repository.

**`buildrules job-build`** builds one target at a captured tree into a store. A runner starts it, not a person. It takes the store as a
flag too: `--store DIR`, or `--endpoint URL --bucket NAME`.

**Buck2 with the rules of buildrules** sends actions to a farm that speaks the Remote Execution API. It reads the farm from
`.buckconfig.local` at the root of the repository, which `.gitignore` lists: copy `.buckconfig.local.example` and fill it in.
`[buck2_re_client]` holds the addresses (`engine_address`, `action_cache_address`, `cas_address`) and `instance_name`;
`[buildrules_re]` holds the property set of each kind of worker (`linux_x86_64_properties` and the others). With no farm,
`-c buildrules_re.mode=local` runs each action on your machine. [how.md](how.md), sections "Say where actions run" and "Where actions
run", gives each key.

## 4. What the repository holds

The repository holds no address, host name, IP address, instance name or worker property set of a farm. `RULES.toml` has no key for one:
`[buck2_re_client]` of `.buckconfig` is refused there, because the client that runs a build chooses where it runs
([rules-toml.md](rules-toml.md), "Sections of .buckconfig that are gone"). In this repository, `//tools/scrub:scrub` reads each tracked
file and fails on a host of a private network, an IP address other than loopback and the documentation ranges, and a remote-execution
endpoint.
