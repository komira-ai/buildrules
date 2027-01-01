//! The library the static program depends on: compiled for the program's musl triple (the transition on a musl binary's `deps`), or the
//! program does not link.

/// What the program prints.
pub fn greeting() -> String {
    format!("hello from a static program ({})", std::env::consts::ARCH)
}
