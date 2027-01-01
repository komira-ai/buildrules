//! Copies the program `FIXTURE_STATIC_INIT` names (an absolute path, given by the run's `build_script_files`) into OUT_DIR, where the library
//! embeds it: what a crate that embeds a static init does once the program is a declared input and not a compile of its own.

use std::{env, fs, path::Path};

fn main() {
    let from = env::var("FIXTURE_STATIC_INIT").expect("FIXTURE_STATIC_INIT names the program to embed (build_script_files)");
    assert!(Path::new(&from).is_absolute(), "FIXTURE_STATIC_INIT is not an absolute path: {from}");
    let out = Path::new(&env::var("OUT_DIR").expect("OUT_DIR")).join("init");
    fs::copy(&from, &out).unwrap_or_else(|e| panic!("cannot copy {from}: {e}"));
    println!("cargo:rerun-if-env-changed=FIXTURE_STATIC_INIT");
}
