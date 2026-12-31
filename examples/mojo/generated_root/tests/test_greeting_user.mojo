from std.testing import TestSuite, assert_equal

from greeting_user import exclaimed


def test_the_member_built_from_its_generators_output_is_imported() raises:
    assert_equal(exclaimed(), "hello from a library that is all generated!")


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
