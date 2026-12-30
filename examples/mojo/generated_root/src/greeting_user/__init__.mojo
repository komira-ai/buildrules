"""greeting_user: imports the member greeting_proto, a library that is wholly a generator's output."""

from greeting_proto import greeting


def exclaimed() -> String:
    return greeting() + "!"
