// SPDX-License-Identifier: Apache-2.0
//! Reproducible library (D-152): no link timestamp in the Windows DLL, so
//! the same source builds the same bytes and a Steam update leaves an
//! unchanged library alone. Set here rather than in RUSTFLAGS, which CI
//! sets for its own use and which would replace a config file's flags.

fn main() {
    let os = std::env::var("CARGO_CFG_TARGET_OS").unwrap_or_default();
    let env = std::env::var("CARGO_CFG_TARGET_ENV").unwrap_or_default();
    if os == "windows" {
        if env == "msvc" {
            println!("cargo:rustc-cdylib-link-arg=/Brepro");
            // Only the debug file's name, not the folder it was built in,
            // so two checkouts build the same bytes.
            println!("cargo:rustc-cdylib-link-arg=/PDBALTPATH:%_PDB%");
        } else {
            println!("cargo:rustc-cdylib-link-arg=-Wl,--no-insert-timestamp");
        }
    }
    println!("cargo:rerun-if-changed=build.rs");
}
