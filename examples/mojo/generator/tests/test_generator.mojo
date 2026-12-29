from std.pathlib import Path
from std.testing import TestSuite, assert_equal

from generator import exclaimed, greeting


def test_the_greeting_is_made_from_the_input_of_this_build() raises:
    # The library is compiled from the generator's output; the input is staged as the test's data. They agree only when the output was made from this input: an
    # edit of greeting.txt that did not run the generator again would leave the library's text behind the file's.
    assert_equal(greeting() + "\n", Path("greeting.txt").read_text())


def test_a_hand_written_function_calls_the_generated_one() raises:
    assert_equal(exclaimed(), greeting() + "!")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
