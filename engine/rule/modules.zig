//! `evalModules`: `.bzl` files loaded one after another in one session of the interpreter, each as a `load()` of it would load it: each
//! sees what package.zig says a `.bzl` file sees, in the session of a package whose build file is not read. A file a
//! later one loads is not evaluated again; a file whose evaluation failed is evaluated again when another loads it, as the session keeps
//! no failed module. Each file gives one `Loaded`: its module, or the error the interpreter renders.
//!
//! The rules the files define (`Rule`, spec.zig) are those `rule()` made while they ran, each named by the last global of its module it was
//! assigned to (Buck2's `export_as` renames a rule each time) or by the symbol `load_symbols` set to it; `ruleNames` lists the named ones, sorted, each once.

const std = @import("std");
const Allocator = std.mem.Allocator;
const eval = @import("starlark_eval");
const package = @import("package.zig");

/// What loading one file gave.
pub const Loaded = struct {
    /// `cell//path`.
    file: []const u8,
    /// Null when the file loaded; else the interpreter's message (`message`) and its rendering, with the file, line and source line of
    /// the error when it has a place.
    failure: ?package.Failure = null,
    /// Where the error was raised, `cell//path:line:column` (the line and column from 1, the column in bytes); empty when the error has
    /// no place, such as a load the tree could not answer.
    place: []const u8 = "",
};

/// The files loaded and the session they were loaded in. `deinit` frees the session, and with it every module and rule.
pub const Modules = struct {
    loaded: []const Loaded,
    host: *package.Host,

    pub fn deinit(m: *Modules) void {
        m.host.session.deinit();
    }

    /// How many files loaded without an error.
    pub fn ok(m: *const Modules) usize {
        var n: usize = 0;
        for (m.loaded) |l| n += @intFromBool(l.failure == null);
        return n;
    }

    /// The names of the rules the files defined, sorted byte for byte, each once; allocated from `a`.
    pub fn ruleNames(m: *const Modules, a: Allocator) Allocator.Error![]const []const u8 {
        var names: std.ArrayList([]const u8) = .empty;
        for (m.host.made.items) |r| {
            const n = r.name orelse continue;
            for (names.items) |x| {
                if (std.mem.eql(u8, x, n)) break;
            } else try names.append(a, n);
        }
        std.mem.sort([]const u8, names.items, {}, lessThan);
        return names.items;
    }
};

fn lessThan(_: void, x: []const u8, y: []const u8) bool {
    return std.mem.lessThan(u8, x, y);
}

/// Loads each of `files` (a place in a cell, read through the host's loader as a `load` reads it) in order, in one session of a host made
/// for the package `o.package` (package.zig, `begin`), whose build file is not read. Results are allocated from `a`.
pub fn evalModules(a: Allocator, o: package.Options, files: []const eval.loader.Path, failure: *package.Failure) package.EvalError!Modules {
    const h = try package.begin(a, o, failure);
    errdefer h.session.deinit();
    const loaded = try a.alloc(Loaded, files.len);
    for (files, loaded) |at, *l| {
        const text = try std.fmt.allocPrint(a, "{f}", .{at});
        l.* = .{ .file = text };
        h.load_failure = null;
        const file = try package.Host.read(h, a, at) orelse {
            const message = h.load_failure.?;
            l.failure = .{ .message = message, .rendered = try std.fmt.allocPrint(a, "error: {s}\n", .{message}) };
            continue;
        };
        _ = h.session.run(.{ .path = text, .text = file.text, .file_type = .bzl, .at = file.at orelse at }) catch |e| {
            var f: package.Failure = .{};
            switch (h.failed(&f, e)) {
                error.OutOfMemory => return error.OutOfMemory,
                error.PackageFailed => {},
            }
            l.failure = f;
            l.place = try place(a, h, e);
        };
    }
    return .{ .loaded = loaded, .host = h };
}

/// The place of the error `e` the session's last evaluation raised: `path:line:column`, or empty.
fn place(a: Allocator, h: *package.Host, e: eval.interp.Error) Allocator.Error![]const u8 {
    if (e != error.Starlark) return "";
    const f = h.session.failure();
    const span = f.span orelse return "";
    const m = f.module orelse return "";
    const before = m.src[0..span.begin];
    const line = std.mem.count(u8, before, "\n") + 1;
    const start = if (std.mem.lastIndexOfScalar(u8, before, '\n')) |i| i + 1 else 0;
    return std.fmt.allocPrint(a, "{s}:{d}:{d}", .{ m.path, line, span.begin - start + 1 });
}
