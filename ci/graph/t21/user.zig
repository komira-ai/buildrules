//! The one source of user_a, user_b and user_c (ci/graph/t21/BUCK): three libraries of the same text, each over another `dep`.

const dep = @import("dep");

pub fn run() u32 {
    return dep.value();
}
