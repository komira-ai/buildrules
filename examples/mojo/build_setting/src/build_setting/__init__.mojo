"""build_setting: a library of a package that says where its programs run. It reads no setting: its `.mojoc` is the same for every one."""


def place_line(runs_on: String, host: String) -> String:
    """The line a program prints for where it was built to run: the place, and the host on a machine."""
    if host:
        return "runs-on " + runs_on + ", host " + host
    return "runs-on " + runs_on
