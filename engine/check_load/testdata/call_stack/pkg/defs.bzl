# What the fixture's build file calls: call_stack() from functions nested in this file, through builtins, with frames stripped, and from
# calls whose line is longer than Buck2 prints whole. Each text is printed on one line, `PRINT <what> <the text as JSON>`, so that
# tools/buck2_cases/prelude_prints.zig keeps it whole.

def _impl(_ctx):
    return []

fixture = rule(impl = _impl, attrs = {})

def show(what, text):
    print("PRINT " + what + " " + json.encode(text))

def _innermost(*_):
    return call_stack()

def _middle():
    return _innermost()

def _strip(n):
    return call_stack(strip_frames = n)

def nested():
    show("nested", _middle())
    show("strip_one", _strip(1))
    show("strip_two", _strip(2))
    show("strip_past_the_outermost", _strip(100))
    show("partial", partial(_innermost)())
    show("map", list(map(_innermost, [0]))[0])
    show("lambda", (lambda: call_stack())())
    show("multi_line", _middle(
    ))
    show("long_line", _innermost("a long argument that takes the line of this call past eighty characters"))
    show("wide_line", _innermost("éééééééééééééééééééééééééééééééééééééééééééééééééééééééééééé"))
    show("wide_eighty", _innermost("ééééééééééééééééééééééééééééééééééééééééééééé"))
