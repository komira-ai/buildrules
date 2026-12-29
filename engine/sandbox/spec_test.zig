//! The tests of spec.zig: every reason `validate` refuses a spec for, each at the field and index it names, and the paths it accepts.

const std = @import("std");
const spec = @import("spec.zig");
const t = std.testing;

const exe = spec.Input{ .path = "/bin/tool", .source = "tool", .kind = .executable };

fn base() spec.Spec {
    return .{ .argv = &.{"/bin/tool"}, .inputs = &.{exe}, .dir = "d" };
}

fn expectRefused(s: spec.Spec, reason: spec.Reason, index: usize) !void {
    const got = try spec.validate(t.allocator, s);
    try t.expectEqual(@as(?spec.Refusal, .{ .reason = reason, .index = index }), got);
}

test "spec: a spec with inputs, outputs, environment and limits that share parents is accepted" {
    var s = base();
    s.argv = &.{ "/bin/tool", "--flag", "" };
    s.env = &.{ .{ .name = "A", .value = "1" }, .{ .name = "B", .value = "" } };
    s.inputs = &.{
        exe,
        .{ .path = "/src/a", .source = "/x/a", .kind = .file },
        .{ .path = "/src/a-b", .source = "/x/ab", .kind = .file },
        .{ .path = "/src/b", .source = "/x/b", .kind = .directory },
        .{ .path = "/devices", .source = "/x/c", .kind = .file },
        .{ .path = "/proc", .source = "/x/p", .kind = .directory },
    };
    s.outputs = &.{ .{ .path = "lib/a.o", .kind = .file }, .{ .path = "lib/b", .kind = .directory }, .{ .path = "home", .kind = .file } };
    s.out_path = "/work/out";
    s.cwd = "/work";
    try t.expectEqual(@as(?spec.Refusal, null), try spec.validate(t.allocator, s));
    s.cwd = "/";
    try t.expectEqual(@as(?spec.Refusal, null), try spec.validate(t.allocator, s));
}

test "spec: the command must be there, absolute and free of NUL" {
    var s = base();
    s.argv = &.{};
    try expectRefused(s, .argv_empty, 0);
    s.argv = &.{"tool"};
    try expectRefused(s, .argv_not_absolute, 0);
    s.argv = &.{ "/bin/tool", "a\x00b" };
    try expectRefused(s, .nul_in_argv, 1);
    s.argv = &.{"/bin/../tool"};
    try expectRefused(s, .argv_not_absolute, 0);
}

test "spec: an environment name must be plain, its value free of NUL, each name once, and HOME and TMPDIR are the sandbox's" {
    var s = base();
    s.env = &.{ .{ .name = "A", .value = "1" }, .{ .name = "", .value = "" } };
    try expectRefused(s, .env_name_bad, 1);
    s.env = &.{.{ .name = "A=B", .value = "" }};
    try expectRefused(s, .env_name_bad, 0);
    s.env = &.{.{ .name = "A\x00", .value = "" }};
    try expectRefused(s, .nul_in_env, 0);
    s.env = &.{.{ .name = "A", .value = "\x00" }};
    try expectRefused(s, .nul_in_env, 0);
    s.env = &.{.{ .name = "HOME", .value = "/h" }};
    try expectRefused(s, .env_reserved, 0);
    s.env = &.{.{ .name = "TMPDIR", .value = "/t" }};
    try expectRefused(s, .env_reserved, 0);
    s.env = &.{ .{ .name = "A", .value = "1" }, .{ .name = "B", .value = "2" }, .{ .name = "A", .value = "3" } };
    try expectRefused(s, .env_repeated, 2);
}

test "spec: an input's path is one absolute spelling outside /dev, and its source is a path" {
    var s = base();
    for ([_][]const u8{ "", "/", "src", "/src/", "//src", "/src//a", "/src/./a", "/src/../a", "/a\x00" }) |p| {
        s.inputs = &.{ exe, .{ .path = p, .source = "s", .kind = .file } };
        try expectRefused(s, .input_path_bad, 1);
    }
    for ([_][]const u8{ "/dev", "/dev/null" }) |p| {
        s.inputs = &.{.{ .path = p, .source = "s", .kind = .file }};
        try expectRefused(s, .input_path_reserved, 0);
    }
    s.inputs = &.{ exe, .{ .path = "/a", .source = "", .kind = .file } };
    try expectRefused(s, .input_source_bad, 1);
    s.inputs = &.{ exe, .{ .path = "/a", .source = "s\x00", .kind = .file } };
    try expectRefused(s, .input_source_bad, 1);
}

test "spec: two inputs at one path, or one inside another, are refused at the later of the first such pair" {
    var s = base();
    s.inputs = &.{ exe, .{ .path = "/src", .source = "s", .kind = .directory }, .{ .path = "/src", .source = "t", .kind = .file } };
    try expectRefused(s, .input_overlaps_input, 2);
    // A descendant sorts before the siblings that extend its ancestor's name ("/src-x", "/src.y", whose '-' and '.' are bytes below
    // '/'), right after the ancestor, so it is found; whichever of the two comes first in the list.
    s.inputs = &.{
        .{ .path = "/src-x", .source = "s", .kind = .file },
        .{ .path = "/src/a/b", .source = "s", .kind = .file },
        .{ .path = "/src.y", .source = "s", .kind = .file },
        exe,
        .{ .path = "/src", .source = "s", .kind = .directory },
    };
    try expectRefused(s, .input_overlaps_input, 4);
    s.inputs = &.{
        .{ .path = "/src/a/b", .source = "s", .kind = .file },
        .{ .path = "/src-x", .source = "s", .kind = .file },
        .{ .path = "/src.y", .source = "s", .kind = .file },
        exe,
        .{ .path = "/src", .source = "s", .kind = .directory },
    };
    try expectRefused(s, .input_overlaps_input, 4);
    // Two pairs: the one whose later input comes first in the list is named.
    s.inputs = &.{
        .{ .path = "/z", .source = "s", .kind = .directory },
        .{ .path = "/a", .source = "s", .kind = .directory },
        .{ .path = "/a/b", .source = "s", .kind = .file },
        .{ .path = "/z/y", .source = "s", .kind = .file },
        exe,
    };
    try expectRefused(s, .input_overlaps_input, 2);
    s.inputs = &.{
        .{ .path = "/z", .source = "s", .kind = .directory },
        .{ .path = "/a", .source = "s", .kind = .directory },
        .{ .path = "/z/y", .source = "s", .kind = .file },
        .{ .path = "/a/b", .source = "s", .kind = .file },
        exe,
    };
    try expectRefused(s, .input_overlaps_input, 2);
}

test "spec: the outputs directory is an absolute path outside /dev, not at an input, above one or below a file" {
    var s = base();
    for ([_][]const u8{ "", "/", "out", "/out/", "/out/../x" }) |p| {
        s.out_path = p;
        try expectRefused(s, .out_path_bad, 0);
    }
    s.out_path = "/dev/out";
    try expectRefused(s, .out_path_reserved, 0);
    s.out_path = "/dev";
    try expectRefused(s, .out_path_reserved, 0);
    s.out_path = "/bin";
    try expectRefused(s, .input_overlaps_out, 0);
    s.out_path = "/bin/tool/out";
    try expectRefused(s, .input_overlaps_out, 0);
    s.out_path = "/bi";
    try t.expectEqual(@as(?spec.Refusal, null), try spec.validate(t.allocator, s));
}

test "spec: the outputs directory may be below a directory input, which outHolder names; an input inside it is still refused" {
    var s = base();
    s.inputs = &.{ exe, .{ .path = "/tree", .source = "s", .kind = .directory }, .{ .path = "/tree-b", .source = "s", .kind = .directory } };
    s.out_path = "/tree/a/b";
    try t.expectEqual(@as(?spec.Refusal, null), try spec.validate(t.allocator, s));
    try t.expectEqual(@as(?usize, 1), spec.outHolder(s));
    // At the input, or beside it under a name that starts with its own.
    s.out_path = "/tree";
    try expectRefused(s, .input_overlaps_out, 1);
    try t.expectEqual(@as(?usize, null), spec.outHolder(s));
    s.out_path = "/tree-c";
    try t.expectEqual(@as(?spec.Refusal, null), try spec.validate(t.allocator, s));
    try t.expectEqual(@as(?usize, null), spec.outHolder(s));
    // Holding an input.
    s.inputs = &.{ exe, .{ .path = "/tree/a/b/c", .source = "s", .kind = .directory } };
    s.out_path = "/tree/a";
    try expectRefused(s, .input_overlaps_out, 1);
    // Below a file.
    for ([_]spec.InputKind{ .file, .executable }) |kind| {
        s.inputs = &.{ exe, .{ .path = "/tree", .source = "s", .kind = kind } };
        try expectRefused(s, .input_overlaps_out, 1);
    }
}

test "spec: the start of the outputs directory is a path with no NUL, relative or absolute" {
    var s = base();
    for ([_][]const u8{ "", "a\x00" }) |p| {
        s.out_start = p;
        try expectRefused(s, .out_start_bad, 0);
    }
    for ([_][]const u8{ "start", "/w/start" }) |p| {
        s.out_start = p;
        try t.expectEqual(@as(?spec.Refusal, null), try spec.validate(t.allocator, s));
    }
}

test "spec: an output is one relative spelling, not .home or .tmp or below them, and not inside another output" {
    var s = base();
    for ([_][]const u8{ "", "/a", "a/", "a//b", "./a", "a/../b", "..", "a\x00" }) |p| {
        s.outputs = &.{ .{ .path = "ok", .kind = .file }, .{ .path = p, .kind = .file } };
        try expectRefused(s, .output_path_bad, 1);
    }
    for ([_][]const u8{ ".home", ".tmp", ".home/x", ".tmp/y" }) |p| {
        s.outputs = &.{.{ .path = p, .kind = .file }};
        try expectRefused(s, .output_path_reserved, 0);
    }
    s.outputs = &.{ .{ .path = "lib", .kind = .directory }, .{ .path = "lib/a", .kind = .file } };
    try expectRefused(s, .output_overlaps_output, 1);
    s.outputs = &.{ .{ .path = "a", .kind = .file }, .{ .path = "a", .kind = .file } };
    try expectRefused(s, .output_overlaps_output, 1);
    s.outputs = &.{ .{ .path = ".homex", .kind = .file }, .{ .path = "x.tmp", .kind = .file } };
    try t.expectEqual(@as(?spec.Refusal, null), try spec.validate(t.allocator, s));
}

test "spec: the working directory is absolute, and the run's directory is a path" {
    var s = base();
    for ([_][]const u8{ "", "w", "/w/", "/w/../x" }) |p| {
        s.cwd = p;
        try expectRefused(s, .cwd_bad, 0);
    }
    s.cwd = "/";
    s.dir = "";
    try expectRefused(s, .dir_bad, 0);
    s.dir = "a\x00";
    try expectRefused(s, .dir_bad, 0);
}

test "spec: validate runs out of memory cleanly" {
    var s = base();
    s.outputs = &.{.{ .path = "a", .kind = .file }};
    var fail = t.FailingAllocator.init(t.allocator, .{ .fail_index = 0 });
    try t.expectError(error.OutOfMemory, spec.validate(fail.allocator(), s));
}

test "spec: within, isAbsolute and isRelative" {
    try t.expect(spec.within("/a/b", "/a"));
    try t.expect(spec.within("/a", "/a"));
    try t.expect(!spec.within("/ab", "/a"));
    try t.expect(!spec.within("/a", "/a/b"));
    try t.expect(spec.isAbsolute("/a/b"));
    try t.expect(!spec.isAbsolute("/"));
    try t.expect(spec.isRelative("a/b"));
    try t.expect(!spec.isRelative("/a"));
}
