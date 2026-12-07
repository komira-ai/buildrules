//! glocked: a member a pull request adds, whose dependency Cargo.lock already pins (examples/gitcrates/crates/glocked/BUCK).

use thiserror::Error;

/// The one error of the crate.
#[derive(Debug, Error)]
#[error("empty")]
pub struct Empty;
