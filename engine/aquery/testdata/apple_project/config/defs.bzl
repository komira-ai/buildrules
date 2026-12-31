# The settings of `config//` that the prelude's Apple rules name in the defaults of their attributes and in their transitions, which
# its open-source build does not hold: each is a setting no platform of the project sets, so that no select names it.

def settings(pairs):
    """A constraint setting for each of `pairs` (setting, [value, ...]) and a constraint value of it for each of its values."""
    for setting, values in pairs:
        native.constraint_setting(
            name = setting,
            visibility = ["PUBLIC"],
        )
        for v in values:
            native.constraint_value(
                name = v,
                constraint_setting = ":" + setting,
                visibility = ["PUBLIC"],
            )

def constraints(pairs):
    """A constraint for each of `pairs` (name, [value, ...]), whose sub-targets are its values and the default `unset`."""
    for name, values in pairs:
        native.constraint(
            name = name,
            values = values + ["unset"],
            default = "unset",
            visibility = ["PUBLIC"],
        )
