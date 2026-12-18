from std.testing import TestSuite, assert_equal

from mojo13 import power_mod, word_at


def test_word_at_finds_a_word_and_says_minus_one_for_a_missing_one() raises:
    assert_equal(word_at("one two three", "two"), 4)
    assert_equal(word_at("one two three", "one"), 0)
    assert_equal(word_at("one two three", "four"), -1)


def test_power_mod_is_the_power_modulo_the_modulus() raises:
    assert_equal(power_mod(3, 4, 5), 1)
    assert_equal(power_mod(2, 10, 1000), 24)
    assert_equal(power_mod(7, 0, 13), 1)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
