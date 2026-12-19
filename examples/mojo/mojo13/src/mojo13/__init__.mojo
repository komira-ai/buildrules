"""mojo13: a library that compiles with Mojo 1.3.0 and with no older Mojo. `String.find` returns an `Optional[Int]` and `pow` takes a modulus only since 1.3.0."""


def word_at(text: String, word: String) -> Int:
    """Where `word` starts in `text`, or -1 when it is not there."""
    var at = text.find(word)
    if at:
        return at.value()
    return -1


def power_mod(base: Int, exp: Int, mod: Int) -> Int:
    """`base` to the power `exp`, modulo `mod`."""
    return pow(base, exp, mod)
