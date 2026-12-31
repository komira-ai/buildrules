"""The checks of `blackbox_test` (defs.bzl), of its platform, its image and of each package's pin: pure functions of plain values. Each takes `refuse`, `fail` in the rule; a test passes a recorder
(rules/rust/refusal.bzl), so every refusal is held by a target that is green when the check refuses and red when it accepts what it must refuse."""

_HEX = "0123456789abcdef"

def _is_sha256(text):
    return len(text) == 64 and all([c in _HEX for c in text.elems()])

def check_image(who, image, refuse = fail):
    """`image` names a container image by its digest: `[docker://]<repository>@sha256:<64 lower-case hex>`. A tag (`:latest`, `:24.04`), alone or beside
    the digest, is refused: a tag moves, and the farm and docker would then run what the tag says that day."""
    ref = image[len("docker://"):] if image.startswith("docker://") else image
    if "@" not in ref:
        refuse("{}: `image` {} has no digest: name the image as `<repository>@sha256:<64 hex digits>` (a tag is not accepted)".format(who, repr(image)))
        return
    repo, digest = ref.split("@", 1)
    if not digest.startswith("sha256:") or not _is_sha256(digest[len("sha256:"):]):
        refuse("{}: `image` {}: the digest must be `sha256:` and 64 lower-case hex digits".format(who, repr(image)))
    if not repo or repo.endswith("/") or repo.startswith("/"):
        refuse("{}: `image` {} names no repository before its digest".format(who, repr(image)))
    elif ":" in repo.split("/")[-1]:
        refuse("{}: `image` {} has a tag (`{}`): name the image by its digest alone".format(who, repr(image), repo.split("/")[-1].split(":", 1)[1]))

def check_pin(who, what, url, sha256, size, refuse = fail):
    """A package is pinned by its URL, its sha256 (64 lower-case hex digits) and its length (a positive number of bytes); `what` says where the values came
    from (the `package` attribute, or the `-c` keys of a candidate)."""
    if not url.strip():
        refuse("{}: {}: the url is empty".format(who, what))
    elif not url.startswith("https://"):
        refuse("{}: {}: the url {} is not https".format(who, what, repr(url)))
    if not _is_sha256(sha256):
        refuse("{}: {}: the sha256 must be 64 lower-case hex digits, got {}".format(who, what, repr(sha256)))
    if type(size) != "int" or size <= 0:
        refuse("{}: {}: the size must be the package's positive length in bytes, got {}".format(who, what, repr(size)))

def candidate_keys(candidate):
    """The `[blackbox]` keys a caller passes the candidate package by (`-c blackbox.<candidate>_url=...`): url, sha256, size."""
    return [candidate + "_url", candidate + "_sha256", candidate + "_size"]

def check_candidate(who, candidate, values, refuse = fail):
    """`values`: the three `[blackbox]` values of `candidate_keys(candidate)`, as the configuration holds them ("" when absent). None set: the package is
    the pinned one. Some set: all three must be, and pin the package as `check_pin` says; a key set to an empty value is refused (an orchestrator that
    lost its value must not test the pinned release in its place). Returns the pin (url, sha256, size) or None."""
    if not candidate or any([c not in "abcdefghijklmnopqrstuvwxyz0123456789_" for c in candidate.elems()]):
        refuse("{}: `candidate` {} is not a name of lower-case letters, digits and `_`".format(who, repr(candidate)))
        return None
    keys = candidate_keys(candidate)
    given = [k for k, v in zip(keys, values) if v != None]
    if not given:
        return None
    missing = [k for k, v in zip(keys, values) if v == None or not v.strip()]
    if missing:
        refuse("{}: the candidate package is passed by `-c blackbox.<key>=...` with all of {} set and not empty: {} {} not".format(
            who,
            ", ".join(keys),
            ", ".join(missing),
            "is" if len(missing) == 1 else "are",
        ))
        return None
    url, sha256, size_text = [v.strip() for v in values]
    size = int(size_text) if size_text.isdigit() else -1
    check_pin(who, "the candidate package (`-c blackbox.{}_*`)".format(candidate), url, sha256, size, refuse = refuse)
    return struct(url = url, sha256 = sha256, size = size)

# The devices a test may ask its farm job for (`blackbox_test(devices = [...])`), and the properties each adds to the test's executor. `fuse`: the job
# service's FUSE device (`/dev/fuse`), asked for by its key for the device alone, `fuse-device`, which places the job on a host that offers the device
# and no other and gives the job no capability (the job service's `fuse-jobs`, the device with a capability, is never asked for).
DEVICES = {
    "fuse": {"fuse-device": "true"},
}

def _check_names(who, arg, what, one, names, table, refuse, asker = "a blackbox test"):
    """`names`: a list of the keys of `table`, each at most once. In a message, `arg` is the argument's name, `what` the kind of its names, `one` what
    one name is (with its article) and `asker` what takes the argument (with its article)."""
    if type(names) != "list":
        refuse("{}: `{}` must be a list of {} names (one of: {}), got {}".format(who, arg, what, ", ".join(sorted(table.keys())), repr(names)))
        return
    seen = []
    for name in names:
        if type(name) != "string" or name not in table:
            refuse("{}: `{}`: {} is not {} {} can ask for (one of: {})".format(who, arg, repr(name), one, asker, ", ".join(sorted(table.keys()))))
        elif name in seen:
            refuse("{}: `{}` names {} twice".format(who, arg, repr(name)))
        else:
            seen.append(name)

def check_devices(who, devices, refuse = fail):
    """`devices`: a list of the names of `DEVICES`, each at most once. An unknown name is refused: a test that asks for a device the farm does not give
    must not run without it, and a misspelt one must not pass as no request."""
    _check_names(who, "devices", "device", "a device", devices, DEVICES, refuse)

# What a Mac test may ask its job for beyond what every Mac job has (`blackbox_test(platform = "macos-arm64", access = [...])`), and the
# `[buildrules_re]` key that holds the platform properties each adds to the test's executor (`access_properties`). Every Mac job has TCP and UDP on the
# Mac's loopback. `loopback`: Unix sockets too, bound and connected below the job's own directory. `mount`: a mount of a file system at a directory
# strictly below the job's own directory, as the job's account, such as an NFS export served on 127.0.0.1 (`mount_nfs`) or a disk image (`hdiutil
# attach`). What property asks the farm for each is the farm's, so it is configured beside the workers' property sets (.buckconfig.local), not
# written here.
ACCESS = {
    "loopback": "macos_loopback_properties",
    "mount": "macos_mount_properties",
}

# What each of `ACCESS` gives the job, in a message.
_ACCESS_GIVES = {
    "loopback": "Unix sockets below the job's directory",
    "mount": "a mount below the job's directory",
}

def check_access(who, access, refuse = fail, names = None, asker = "a blackbox test"):
    """`access`: a list of the names of `ACCESS`, each at most once. An unknown name is refused, as an unknown device is (`check_devices`). `names`, when
    given, are the names of `ACCESS` the caller takes (a Mojo package takes `loopback` alone, rules/mojo/access.bzl), and `asker` says in a refusal what
    asks (with its article)."""
    table = ACCESS if names == None else {n: ACCESS[n] for n in names}
    _check_names(who, "access", "access", "an access", access, table, refuse, asker = asker)

def access_properties(who, access, read, refuse = fail):
    """The platform properties `access` (names of `ACCESS`, already checked) adds to a Mac test's executor: for each name, the `key=value` pairs, comma
    separated, of its `[buildrules_re]` key, read by `read(key)` (None when unset, as `read_root_config` answers). A name whose key is unset or empty, or
    holds a pair with no `=`, is refused naming the key: a test that asks for access the configuration cannot give must not run without it."""
    props = {}
    for name in access:
        key = ACCESS[name]
        raw = (read(key) or "").strip()
        if not raw:
            refuse(("{}: `access` names {}, and `[buildrules_re] {}` is not set: set it in .buckconfig.local to the platform properties (key=value, " +
                    "comma separated) with which the farm gives a Mac job {} (rules/blackbox/README.md)").format(who, repr(name), key, _ACCESS_GIVES[name]))
            continue
        for pair in [p.strip() for p in raw.split(",") if p.strip()]:
            if "=" not in pair or not pair.split("=", 1)[0].strip():
                refuse("{}: `[buildrules_re] {}`: expected key=value, got {}".format(who, key, repr(pair)))
                continue
            k, v = pair.split("=", 1)
            props[k.strip()] = v.strip()
    return props

def check_driver(who, driver, driver_in_package, refuse = fail):
    """A test has one driver: `driver`, a binary target, or `driver_in_package`, the path of a program one of its packages ships (relative, as the
    package names it: no leading `/`, no empty, `.` or `..` part). The runner checks again, before anything is written, that a package ships it."""
    if (driver == None) == (driver_in_package == None):
        refuse("{}: give the driver once: `driver` (a binary target) or `driver_in_package` (the path of a program a package ships), {}".format(
            who,
            "not both" if driver != None else "neither is given",
        ))
        return
    if driver_in_package == None:
        return
    path = driver_in_package
    if type(path) != "string" or not path:
        refuse("{}: `driver_in_package` must be the path of a program a package ships, got {}".format(who, repr(path)))
    elif path.startswith("/"):
        refuse("{}: `driver_in_package` {} is absolute: name it as the package does, relative to the root the packages are put onto".format(who, repr(path)))
    elif [part for part in path.split("/") if part in ("", ".", "..")]:
        refuse("{}: `driver_in_package` {} has an empty, `.` or `..` part: name it as the package does".format(who, repr(path)))

# The platforms a blackbox test runs on (`blackbox_test(platform = ...)`), by the release platforms' names. linux-x86_64: a container job on the farm's
# base image, its packages Debian packages put over the image's root. macos-arm64: a job on a farm's Mac, which runs no image: an account of its own
# (the runner requires one no earlier black-box run used, not root), its packages a release's tar archives put onto a fresh root.
PLATFORMS = ["linux-x86_64", "macos-arm64"]

# Why linux-arm64 is not a platform yet: what the farm would need first (README.md, "linux arm64").
LINUX_ARM64_NEEDS = ("the farm has no linux arm64 job yet. It needs linux arm64 workers that run container jobs, registered with their property set " +
                     "(`[buildrules_re] linux_aarch64_properties`), and a frontend that serves them an arm64 manifest of the base image (today it serves " +
                     "the linux-amd64 manifest alone and refuses any other digest)")

def check_platform(who, platform, image, devices, refuse = fail, access = [], vm_image = None):
    """`platform` is one of `PLATFORMS`; linux-arm64 is refused with what the farm would need. A Linux test names its `image`, or (`vm_image`) the
    guest image of the VM it books in its place, and asks for no `access` (a Linux job has loopback and Unix sockets in its own network namespace, and
    mounts in namespaces of its own, `devices`); a Mac test names none of the two (a Mac job runs no container image and books no VM) and asks for no
    `devices` (each device is a Linux job's)."""
    if platform == "linux-arm64":
        refuse("{}: `platform` linux-arm64: {}".format(who, LINUX_ARM64_NEEDS))
        return
    if platform not in PLATFORMS:
        refuse("{}: `platform` {} is not one a blackbox test runs on (one of: {})".format(who, repr(platform), ", ".join(PLATFORMS)))
        return
    if platform == "macos-arm64":
        if image != None:
            refuse("{}: `image` with `platform` macos-arm64: a Mac job runs no container image; its packages go onto a fresh root of a fresh account".format(who))
        if vm_image != None:
            refuse("{}: `vm_image` with `platform` macos-arm64: a VM is booked on the Linux hosts; a Mac job runs as a fresh account, in no VM".format(who))
        if devices:
            refuse("{}: `devices` with `platform` macos-arm64: the devices a test can ask for are a Linux job's".format(who))
    else:
        if image == None and vm_image == None:
            refuse("{}: `image` is required on {}: the base image, by digest, its packages are put onto (or `vm_image`, the guest image of a VM)".format(who, platform))
        if image != None and vm_image != None:
            refuse("{}: `image` and `vm_image` together: a test runs in a container of `image` or in a VM of `vm_image`, not both".format(who))
        if access:
            refuse(("{}: `access` with `platform` {}: a Linux job already has loopback and Unix sockets in its own network namespace, and mounts in " +
                    "namespaces of its own (a FUSE mount: `devices = [\"fuse\"]`); `access` is a Mac job's").format(who, platform))

def check_vm(who, vm_image, cpus, memory_gib, devices, refuse = fail):
    """A test that books a VM (`vm_image`) books its size too: `cpus` whole CPUs and `memory_gib` GiB of memory (the guest's and the VM's own overhead
    together), each a whole number above 0, and asks for no `devices` (a device is a container job's; the guest's kernel has its own). A test that
    books no VM names neither size: a container job is not booked by size."""
    if vm_image == None:
        given = [name for name, value in (("cpus", cpus), ("memory_gib", memory_gib)) if value != None]
        if given:
            refuse("{}: {} without `vm_image`: the size of a VM, and a test that names no `vm_image` books none".format(who, " and ".join(["`{}`".format(n) for n in given])))
        return
    for name, value in (("cpus", cpus), ("memory_gib", memory_gib)):
        if value == None:
            refuse("{}: `{}` is required with `vm_image`: a VM is booked in full, its CPUs and its memory".format(who, name))
        elif type(value) != "int" or value <= 0 or value > MAX_VM_SIZE:
            refuse("{}: `{}` must be a whole number from 1 to {}, got {}".format(who, name, MAX_VM_SIZE, repr(value)))
    if devices:
        refuse("{}: `devices` with `vm_image`: a device is asked for by a container job; a VM's guest has its own kernel".format(who))

# The largest `cpus` and `memory_gib`: the farm reads each as an unsigned 32-bit number.
MAX_VM_SIZE = 4294967295

# The longest name of a guest image, in bytes: a whole reference, `<name>@sha256:<64 hex>`, is then at most 128 bytes, the longest value a host
# reports an image by.
MAX_VM_IMAGE_NAME_LEN = 56

_VM_NAME_FIRST = "abcdefghijklmnopqrstuvwxyz0123456789"

def check_vm_reference(who, reference, refuse = fail):
    """`reference`, the guest image a VM test books (its `vm_image`'s `VmImageInfo.reference`), is `<name>@sha256:<64 lower-case hex>`: the name 1 to
    `MAX_VM_IMAGE_NAME_LEN` bytes of `[a-z0-9][a-z0-9._-]*`, the digest the SHA-256 of the image's manifest. Anything else is refused, as the farm
    and the job service refuse it."""
    if type(reference) != "string" or "@sha256:" not in reference:
        refuse("{}: the guest image {} has no digest: a `vm_image` names its image as `<name>@sha256:<64 lower-case hex digits>`".format(who, repr(reference)))
        return
    name, hex = reference.split("@sha256:", 1)
    if not _is_sha256(hex):
        refuse("{}: the guest image {}: the digest must be `sha256:` and 64 lower-case hex digits".format(who, repr(reference)))
    if not name or len(name) > MAX_VM_IMAGE_NAME_LEN or name[0] not in _VM_NAME_FIRST or [c for c in name.elems() if c not in _VM_NAME_FIRST + "._-"]:
        refuse("{}: the guest image {}: its name must be 1 to {} bytes of a-z, 0-9, `.`, `_` and `-`, starting with a letter or digit".format(
            who,
            repr(reference),
            MAX_VM_IMAGE_NAME_LEN,
        ))

# The `[buildrules_re]` key that holds the platform properties with which the farm books a VM for a test (`vm_template`), and the three values a VM
# test fills in. Which properties ask the farm for a VM, and by what names, is the farm's, so it is configured beside the workers' property sets
# (.buckconfig.local), as `ACCESS`'s are, not written here.
VM_PROPERTIES_KEY = "vm_properties"

VM_FIELDS = {
    "{cpus}": "the whole CPUs it books (`cpus`)",
    "{image}": "the guest image's reference (`vm_image`)",
    "{memory_gib}": "the GiB of memory it books (`memory_gib`)",
}

def vm_template(who, read, refuse = fail):
    """The platform properties with which the farm books a VM for a test, read by `read(VM_PROPERTIES_KEY)` (None when unset, as `read_root_config`
    answers): `key=value` pairs, comma separated, where a value is either text sent as it is or one of `VM_FIELDS`, which the test fills in
    (`vm_properties`). An unset or empty key is refused naming it, and so is a pair with no `=`, a value with a brace that is not one of `VM_FIELDS`
    whole, and a template that leaves one of them out: a test whose image or size would not reach the farm must not run. Returns the pairs."""
    raw = (read(VM_PROPERTIES_KEY) or "").strip()
    if not raw:
        refuse(("{}: `vm_image` books a VM, and `[buildrules_re] {}` is not set: set it in .buckconfig.local to the platform properties (key=value, " +
                "comma separated) with which the farm books a VM, the values the test gives written {} (rules/blackbox/README.md)").format(
            who,
            VM_PROPERTIES_KEY,
            ", ".join(sorted(VM_FIELDS.keys())),
        ))
        return {}
    template = {}
    for pair in [p.strip() for p in raw.split(",") if p.strip()]:
        if "=" not in pair or not pair.split("=", 1)[0].strip():
            refuse("{}: `[buildrules_re] {}`: expected key=value, got {}".format(who, VM_PROPERTIES_KEY, repr(pair)))
            continue
        k, v = [x.strip() for x in pair.split("=", 1)]
        if ("{" in v or "}" in v) and v not in VM_FIELDS:
            refuse("{}: `[buildrules_re] {}`: the value of {} is {}, and a value with a brace is one of {} whole".format(
                who,
                VM_PROPERTIES_KEY,
                repr(k),
                repr(v),
                ", ".join(sorted(VM_FIELDS.keys())),
            ))
            continue
        template[k] = v
    for field, what in sorted(VM_FIELDS.items()):
        if field not in template.values():
            refuse("{}: `[buildrules_re] {}` has no value {}: {} would not reach the farm".format(who, VM_PROPERTIES_KEY, field, what))
    return template

def vm_compatible(workers, template_text):
    """Whether a VM test is compatible: in local mode (`workers` is None: the test builds its check and never runs) or with `[buildrules_re]
    vm_properties` (`template_text`, None when unset) set to more than blanks. A farm that books no VM leaves the key unset and skips the test."""
    return workers == None or bool((template_text or "").strip())

def vm_properties(template, reference, cpus, memory_gib):
    """The properties a VM test adds to the workers' set: the pairs of `template` (`vm_template`), each of `VM_FIELDS` replaced by the test's value:
    `{image}` by `reference`, `{cpus}` and `{memory_gib}` by the whole CPUs and GiB it books."""
    values = {"{cpus}": str(cpus), "{image}": reference, "{memory_gib}": str(memory_gib)}
    return {k: values.get(v, v) for k, v in template.items()}

def executor_properties(base, image, devices = [], access = {}, vm = {}):
    """The property set a blackbox test is sent to the farm with: the workers' own (`base`, which the test's executor replaces whole, so every key of it
    is repeated) with `container-image` set to the test's image (none for a Mac test or a VM test, `image` None), the properties of each of `devices`
    (`DEVICES`), the properties of a Mac test's `access` (`access_properties`) and those of a VM test's booking (`vm_properties`)."""
    props = dict(base)
    if image != None:
        props["container-image"] = image if image.startswith("docker://") else "docker://" + image
    for device in devices:
        props.update(DEVICES[device])
    props.update(access)
    props.update(vm)
    return props
