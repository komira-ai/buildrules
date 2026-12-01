from std.testing import TestSuite, assert_equal

from shared_native import engine_answer, sdk_answer


def test_the_linked_shared_library_answers() raises:
    # libsdk is on the link line and found at run time in `lib/` beside the binary.
    assert_equal(sdk_answer(), 4242)


def test_the_loaded_shared_library_is_opened_by_its_bare_name() raises:
    # libengine is not linked: the test opens it by its bare name, and the loader finds it in `lib/` beside the binary.
    assert_equal(engine_answer(), 77)


def main() raises:
    TestSuite.discover_tests[__functions_in_module()]().run()
