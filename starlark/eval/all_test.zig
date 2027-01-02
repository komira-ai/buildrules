//! Every test file of the package in one program, for the coverage figure: coverage keeps, for a source position the compiler emits several
//! blocks for (the instantiations of a generic function), the largest count of blocks that ran in any one test program, so the tests that
//! each run some of them count together only in one program. Each file is also a test program of its own (BUCK), one per scenario.

test {
    _ = @import("annotations_test.zig");
    _ = @import("args_test.zig");
    _ = @import("bigint_test.zig");
    _ = @import("builtins_test.zig");
    _ = @import("call_stack_test.zig");
    _ = @import("calls_test.zig");
    _ = @import("collections_test.zig");
    _ = @import("comprehension_test.zig");
    _ = @import("control_test.zig");
    _ = @import("defaults_test.zig");
    _ = @import("enums_test.zig");
    _ = @import("equality_test.zig");
    _ = @import("extensions_test.zig");
    _ = @import("float_test.zig");
    _ = @import("frozen_test.zig");
    _ = @import("heap_test.zig");
    _ = @import("host_test.zig");
    _ = @import("host_hooks_test.zig");
    _ = @import("json_test.zig");
    _ = @import("limits_test.zig");
    _ = @import("loader_test.zig");
    _ = @import("loads_test.zig");
    _ = @import("operators_test.zig");
    _ = @import("partial_test.zig");
    _ = @import("propagation_test.zig");
    _ = @import("records_test.zig");
    _ = @import("recursion_test.zig");
    _ = @import("render_test.zig");
    _ = @import("scoping_test.zig");
    _ = @import("str_methods_test.zig");
    _ = @import("strings_test.zig");
    _ = @import("structs_test.zig");
    _ = @import("sweep_test.zig");
    _ = @import("unpack_test.zig");
    _ = @import("writers_test.zig");
}
