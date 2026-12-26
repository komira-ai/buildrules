//! The `aquery` module of the build engine (engine/README.md): the actions the engine gives the targets of a project, listed as
//! `buck2 aquery` lists them, and compared with Buck2's listing.
//!
//! | file | what |
//! |---|---|
//! | project.zig | `Project`: a project's configuration graph over its tree and its external cells, each target asked for configured for a target platform and analysed after its dependencies; the action records it gives; the failure of a package that does not load |
//! | listing.zig | Buck2's listing read (`parse`), the engine's records listed the same way (`fromRecords`), the paths of both output layouts made one (`normalize`, `resolveRelative`, `targetDir`), and the differences of one target's two listings (`compare`) |

pub const listing = @import("listing.zig");
pub const project = @import("project.zig");

pub const Project = project.Project;

/// The module's name, as engine/modules.bzl and engine/README.md list it.
pub fn name() []const u8 {
    return "aquery";
}
