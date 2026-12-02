"""A configuration section as a table: `[blackbox]` for the cases of the candidate keys (`blackbox_package(config = ...)`), `[buildrules_re]` for
the properties of a Mac test's access (`access_properties`)."""

def config_of(table):
    """A reader of `<section> <key>` that answers from `table` (None for a key it does not hold, as `read_root_config` does)."""
    return lambda key: table.get(key)
