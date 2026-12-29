"""generator: a library whose submodule `greeting` a generator writes in the build (`[generated.greeting]` of mopm.toml); this file is the hand-written rest."""

from .greeting import greeting


def exclaimed() -> String:
    return greeting() + "!"
