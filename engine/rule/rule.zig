//! The `rule` module of the build engine (engine/README.md): rules and the target nodes of a package.
//!
//! - spec.zig: `rule()`, the rules it makes and the attributes every rule has, as Buck2 has them;
//! - transition.zig: `transition()`, which makes the transition objects of engine/attrs, its arguments and `impl` checked as Buck2 checks them;
//! - package.zig: `evalPackage`, one package evaluated over the repository's tree: its nodes, the files it loaded and its validity set,
//!   with the natives a build file and a `.bzl` file see;
//! - package_file.zig: the package files (`RULES.defaults`, or `PACKAGE` with BUCK build files) of a package's directory and the directories above it, evaluated
//!   before its build file into its super package, and `package()` and the package values;
//! - visibility.zig: `visibility` and `within_view`, a dependency edge refused when its target is not visible to the depender, and a
//!   target's dependencies held to its `within_view`;
//! - plugins.zig: `plugins`, the namespace of `plugins.kind()` and `plugins.All`, and the plugin kind a value is;
//! - npm.zig: `npm_lock(path)`, the entries of a package's package-lock.json, and `npm_script(path, script)`, the commands of a script of its
//!   package.json read without a shell, each read through the package's recording of the tree with engine/npm_lock;
//! - modules.zig: `evalModules`, `.bzl` files loaded one after another in one session, each file's result and the rules they defined;
//! - call_stack.zig: `call_stack()`, the calls being run as text, as Buck2 gives it;
//! - load_natives.zig: the natives Buck2 registers for every file (`sha256`, `regex`, `warning`, `bxl`, ..., and `host_info`, which describes the machine `Options.machine` names);
//! - buck2_config.zig: Buck2's configuration, which `read_config` reads in place of RULES.toml's when a package is evaluated as Buck2 evaluates one;
//! - stubs.zig: the natives of Buck2 the engine does not implement yet, each a global that fails when called (docs/prelude-stubs.md);
//! - json.zig: target nodes as `buck2 targets --json --output-all-attributes` prints them;
//! - targets.zig: `buildrules targets --json PATTERN...`, the packages of the patterns evaluated and printed over a tree;
//! - here: `holds`, whether a package's validity set holds at another tree.

const std = @import("std");
const Allocator = std.mem.Allocator;
const tree = @import("tree");

pub const spec = @import("spec.zig");
pub const package = @import("package.zig");
pub const json = @import("json.zig");
pub const targets = @import("targets.zig");
pub const package_file = @import("package_file.zig");
pub const visibility = @import("visibility.zig");
pub const transition = @import("transition.zig");
pub const plugins = @import("plugins.zig");
pub const modules = @import("modules.zig");
pub const stubs = @import("stubs.zig");
pub const call_stack = @import("call_stack.zig");
pub const load_natives = @import("load_natives.zig");
pub const buck2_config = @import("buck2_config.zig");

pub const Rule = spec.Rule;
pub const Node = package.Node;
pub const Package = package.Package;
pub const evalPackage = package.evalPackage;

/// Whether the package whose validity set is `records` holds at the tree `t`: each call made again at `t` sees the digest it saw, or
/// fails with the class it failed with.
pub fn holds(a: Allocator, records: []const tree.Recording.Record, t: tree.Tree) Allocator.Error!bool {
    for (records) |r| {
        if (!std.meta.eql(try replay(a, r, t), r.seen)) return false;
    }
    return true;
}

/// What the call of the record `r`, made again at `t`, sees.
fn replay(a: Allocator, r: tree.Recording.Record, t: tree.Tree) Allocator.Error!tree.Recording.Seen {
    var tf: tree.Failure = .{};
    const got: tree.Error!tree.Recording.Seen = switch (r.op) {
        .read => if (t.read(a, r.path, &tf)) |bytes| .{ .digest = tree.sha256(bytes) } else |e| e,
        .list => if (t.list(a, r.path, &tf)) |entries| .{ .digest = tree.listingDigest(entries) } else |e| e,
        .stat => if (t.stat(a, r.path, &tf)) |st| .{ .digest = tree.statDigest(st) } else |e| e,
        .digest => if (t.digest(a, r.path, &tf)) |d| known(d) else |e| e,
    };
    return got catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.TreeFailed => .{ .failed = tf.class },
    };
}

fn known(d: ?tree.Digest) tree.Recording.Seen {
    const x = d orelse return .unknown;
    return .{ .digest = x };
}
