//! gunlocked: a member a pull request adds with a crate Cargo.lock does not pin (examples/gitcrates/crates/gunlocked/BUCK).

/// A map keyed by the hash of fnv.
pub type Map = fnv::FnvHashMap<u32, u32>;
