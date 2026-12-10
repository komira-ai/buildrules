from std.sys.defines import get_defined_string, is_defined

from build_setting import place_line


def main():
    # The setting the compile was given (`-D MOPM_RUNS_ON`, and `-D MOPM_HOST` on a machine): the package's own from mopm.toml, or the target platform's override.
    comptime if is_defined["MOPM_HOST"]():
        print(place_line(String(get_defined_string["MOPM_RUNS_ON"]()), String(get_defined_string["MOPM_HOST"]())))
    else:
        print(place_line(String(get_defined_string["MOPM_RUNS_ON"]()), String("")))
