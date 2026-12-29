from std.pathlib import Path
from std.testing import TestSuite, assert_equal

from greeting_proto import greeting


def test_the_library_is_the_output_of_this_builds_input() raises:
    # Every source of the library is the generator's output; the input is staged as the test's data. They agree only when the library was compiled from the
    # output this input made.
    assert_equal(greeting() + "\n", Path("greeting.txt").read_text())


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
