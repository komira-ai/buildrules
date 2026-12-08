//! The `sandbox` module of the build engine (engine/README.md): running one action process with only its declared inputs, read-only, a
//! writable outputs directory, a clean environment and no network.
//!
//! - spec.zig: what a run is asked (`Spec`) and gives back (`Result`), the same for every platform, and `validate`.
//! - linux.zig: the Linux sandbox, `linux.run`.
//! - macos.zig: the macOS sandbox, `macos.run`: the same spec and result, a Seatbelt profile over a directory it lays out.
//! - outputs.zig: what a run finds at each declared output once its processes have ended; macos_outputs.zig, the same on macOS.
//! - os.zig: the one seam to each kernel (`Os` for Linux, `Mac` for macOS), which the unit tests replace with a fake.

pub const spec = @import("spec.zig");
pub const linux = @import("linux.zig");
pub const macos = @import("macos.zig");
pub const outputs = @import("outputs.zig");
pub const macos_outputs = @import("macos_outputs.zig");
pub const os = @import("os.zig");

pub const Spec = spec.Spec;
pub const Result = spec.Result;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "sandbox";
}
