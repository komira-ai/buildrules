//! The source of `real_module` (ci/graph/BUCK): a library indexed by the default indexer, whose public symbols graph_subtarget_each_rule reads.

pub fn answer() u32 {
    return helper() + 1;
}

fn helper() u32 {
    return 41;
}

pub const Counter = struct {
    count: u32 = 0,
};
