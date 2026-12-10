from std.sys.defines import get_defined_string, is_defined
from std.testing import TestSuite, assert_equal, assert_false, assert_true

from build_setting import place_line


def test_the_setting_reaches_the_test_build() raises:
    # mopm.toml says `runs-on = "machine"`, `host = "owned"`: with no override `mopm unit build` writes both defines from the unit's profile (the rules pass no flag:
    # ci/build_setting.bzl holds that, and that the profile says machine and owned). A platform that overrides the setting gives its own place, which this build of the
    # test (the gate of the library a program imports) is then compiled for. Either way the place is defined.
    assert_true(is_defined["MOPM_RUNS_ON"]())


def test_a_host_is_defined_exactly_on_a_machine() raises:
    comptime runs_on = get_defined_string["MOPM_RUNS_ON"]()
    comptime if is_defined["MOPM_HOST"]():
        assert_equal(String(runs_on), String("machine"))
        comptime host = get_defined_string["MOPM_HOST"]()
        assert_true(String(host) == "owned" or String(host) == "shared")
    else:
        assert_true(String(runs_on) == "aws-lambda" or String(runs_on) == "cloud-run")


def test_the_place_line_names_the_host_only_on_a_machine() raises:
    assert_equal(place_line("machine", "owned"), String("runs-on machine, host owned"))
    assert_equal(place_line("aws-lambda", ""), String("runs-on aws-lambda"))
    assert_false(place_line("cloud-run", "") == place_line("aws-lambda", ""))


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
