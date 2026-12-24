//! out_cmd: `buildrules build --out` and `--json` against a fake runner. A directory output's tree is copied to DIR and its path printed;
//! several outputs go into DIR by name; a refused plan, a failed build, a missing output and an unwritable DIR copy nothing and exit 1;
//! `-` writes the one file to standard output with the lines on standard error; `--json` prints one object with what the lines say.
const std = @import("std");
const kit = @import("kit_test.zig");
const t = std.testing;

const tree_answer = [_]kit.Answer{.{
    .pattern = "root//a:tree",
    .batch = .{ .targets = &.{.{ .label = "root//a:tree", .status = .ran, .outputs = &.{.{ .path = "buck-out/a/tree" }} }}, .jobs = .{ .jobs = 1, .ran = 1 } },
}};

fn withTree(h: *kit.Harness) !void {
    try h.put("buck-out/a/tree/top.txt", "top");
    try h.put("buck-out/a/tree/sub/leaf.txt", "leaf");
}

test "out_cmd: --out of a directory output copies its tree to DIR and prints the label and the path (defect: the tree not copied, flattened, or its path not printed)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try withTree(h);
    h.fake.answers = &tree_answer;
    const r = try h.run(.build, &.{ "//a:tree", "--out", "dist" });
    try t.expectEqualStrings("", r.err);
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("Request: req-1\nran root//a:tree\nroot//a:tree dist\nJobs: 1 (cached: 0, ran: 1, failed: 0)\n", r.out);
    try t.expectEqualStrings("top", try h.read("dist/top.txt"));
    try t.expectEqualStrings("leaf", try h.read("dist/sub/leaf.txt"));
}

const two_files = [_]kit.Answer{
    .{ .pattern = "root//a:x", .batch = .{ .targets = &.{.{ .label = "root//a:x", .status = .hit, .outputs = &.{.{ .path = "buck-out/a/x.bin" }} }}, .jobs = .{ .jobs = 1, .cached = 1 } } },
    .{ .pattern = "root//b:y", .batch = .{ .targets = &.{.{ .label = "root//b:y", .status = .ran, .outputs = &.{ .{ .path = "buck-out/b/y.txt" }, .{ .path = "buck-out/b/z.bin" } } }}, .jobs = .{ .jobs = 1, .ran = 1 } } },
};

test "out_cmd: several outputs are each copied into DIR under their own name (defect: outputs copied onto one path)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try h.put("buck-out/a/x.bin", "x");
    try h.put("buck-out/b/y.txt", "y");
    try h.put("buck-out/b/z.bin", "z");
    h.fake.answers = &two_files;
    const r = try h.run(.build, &.{ "//a:x", "//b:y", "--out", "dist" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("Request: req-1\nhit root//a:x\nran root//b:y\nroot//a:x dist/x.bin\nroot//b:y dist/y.txt\nroot//b:y dist/z.bin\nJobs: 2 (cached: 1, ran: 1, failed: 0)\n", r.out);
    try t.expectEqualStrings("x", try h.read("dist/x.bin"));
    try t.expectEqualStrings("z", try h.read("dist/z.bin"));
}

test "out_cmd: a refused plan, a failed build, a missing output or an unwritable DIR copies nothing and exits 1 with the reason (defect: a partial or stale copy reported as done)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    const same = [_]kit.Answer{.{ .pattern = "root//a:", .batch = .{ .targets = &.{ .{ .label = "root//a:p", .status = .ran, .outputs = &.{.{ .path = "buck-out/p/lib.a" }} }, .{ .label = "root//a:q", .status = .ran, .outputs = &.{.{ .path = "buck-out/q/lib.a" }} } } } }};
    h.fake.answers = &same;
    const dup = try h.run(.build, &.{ "//a:", "--out", "dist" });
    try t.expectEqual(@as(u8, 1), dup.code);
    try t.expectEqualStrings("buildrules: build: --out dist: two outputs are named lib.a: buck-out/p/lib.a and buck-out/q/lib.a\n", dup.err);
    try t.expectEqualStrings("Request: req-1\nran root//a:p\nran root//a:q\nJobs: 0 (cached: 0, ran: 0, failed: 0)\n", dup.out);
    try t.expect(!h.has("dist"));

    h.fake.answers = &.{};
    const none = try h.run(.build, &.{ "//a:b", "--out", "dist" });
    try t.expectEqual(@as(u8, 1), none.code);
    try t.expectEqualStrings("buildrules: build: --out dist: the targets have no outputs\n", none.err);

    const failed = [_]kit.Answer{
        .{ .pattern = "root//a:x", .batch = .{ .targets = &.{.{ .label = "root//a:x", .status = .ran, .outputs = &.{.{ .path = "buck-out/a/x.bin" }} }} } },
        .{ .pattern = "root//a:bad", .batch = .{ .targets = &.{.{ .label = "root//a:bad", .status = .failed, .message = "refused" }} } },
    };
    try h.put("buck-out/a/x.bin", "x");
    h.fake.answers = &failed;
    const f = try h.run(.build, &.{ "//a:x", "//a:bad", "--out", "dist" });
    try t.expectEqual(@as(u8, 1), f.code);
    try t.expectEqualStrings("", f.err);
    try t.expect(!h.has("dist"));

    h.fake.answers = &tree_answer;
    const missing = try h.run(.build, &.{ "//a:tree", "--out", "dist" });
    try t.expectEqual(@as(u8, 1), missing.code);
    try t.expectEqualStrings("buildrules: build: --out: cannot copy buck-out/a/tree to dist: FileNotFound\n", missing.err);
    try t.expectEqualStrings("Request: req-1\nran root//a:tree\nJobs: 1 (cached: 0, ran: 1, failed: 0)\n", missing.out);

    try withTree(h);
    try h.put("dist", "a file where DIR goes");
    const blocked = try h.run(.build, &.{ "//a:tree", "--out", "dist" });
    try t.expectEqual(@as(u8, 1), blocked.code);
    try t.expect(std.mem.startsWith(u8, blocked.err, "buildrules: build: --out: cannot copy buck-out/a/tree to dist: "));
}

test "out_cmd: --out - writes the one output's bytes to standard output and the lines to standard error (defect: lines mixed into the output's bytes)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    h.writers = false;
    const one = [_]kit.Answer{.{ .pattern = "root//a:x", .batch = .{ .targets = &.{.{ .label = "root//a:x", .status = .ran, .outputs = &.{.{ .path = "buck-out/a/x.txt" }} }}, .jobs = .{ .jobs = 1, .ran = 1 } } }};
    try h.put("buck-out/a/x.txt", "the bytes\n");
    h.fake.answers = &one;
    const r = try h.run(.build, &.{ "//a:x", "--out", "-" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings("the bytes\n", r.out);
    try t.expectEqualStrings("Request: req-1\nran root//a:x\nJobs: 1 (cached: 0, ran: 1, failed: 0)\n", r.err);
    // The cases below fail before standard output is written, so streams that fail do not change their exit.
    h.writers = true;

    try withTree(h);
    h.fake.answers = &tree_answer;
    const dir = try h.run(.build, &.{ "//a:tree", "--out", "-" });
    try t.expectEqual(@as(u8, 1), dir.code);
    try t.expectEqualStrings("", dir.out);
    try t.expectEqualStrings("buildrules: build: --out -: cannot read buck-out/a/tree: IsDir\nRequest: req-1\nran root//a:tree\nJobs: 1 (cached: 0, ran: 1, failed: 0)\n", dir.err);

    try h.put("buck-out/a/x.bin", "x");
    try h.put("buck-out/b/y.txt", "y");
    try h.put("buck-out/b/z.bin", "z");
    h.fake.answers = &two_files;
    const many = try h.run(.build, &.{ "//a:x", "//b:y", "--out", "-" });
    try t.expectEqual(@as(u8, 1), many.code);
    try t.expect(std.mem.startsWith(u8, many.err, "buildrules: build: --out -: the targets have 3 outputs, and - takes one file\n"));

    // Standard output that cannot be written is the command's failure: the bytes were asked for.
    h.fake.answers = &one;
    var out = std.Io.Writer.failing;
    var err = std.Io.Writer.Allocating.init(h.a());
    const code = @import("build_cmd.zig").run(.{ .arena = h.a(), .dir = h.tmp.dir, .out = &out, .err = &err.writer, .runner = h.fake.runnerOf(), .spawn = h.spawner.spawnOf() }, .build, &.{ "//a:x", "--out", "-" });
    try t.expectEqual(@as(u8, 1), code);
    try t.expect(std.mem.startsWith(u8, err.written(), "buildrules: build: --out -: cannot write standard output\n"));
    var both = std.Io.Writer.failing;
    try t.expectEqual(@as(u8, 1), @import("build_cmd.zig").run(.{ .arena = h.a(), .dir = h.tmp.dir, .out = &out, .err = &both, .runner = h.fake.runnerOf(), .spawn = h.spawner.spawnOf() }, .build, &.{ "//a:x", "--out", "-" }));
}

test "out_cmd: --json prints one object with the request, each target's status and outputs, what --out copied and the jobs (defect: a field of the lines missing from the object)" {
    const h = try kit.Harness.create();
    defer h.destroy();
    try withTree(h);
    h.fake.answers = &tree_answer;
    const r = try h.run(.build, &.{ "//a:tree", "--out", "dist", "--json" });
    try t.expectEqual(@as(u8, 0), r.code);
    try t.expectEqualStrings(
        \\{
        \\  "success": true,
        \\  "request": "req-1",
        \\  "targets": [
        \\    {
        \\      "label": "root//a:tree",
        \\      "status": "ran",
        \\      "outputs": [
        \\        "buck-out/a/tree"
        \\      ]
        \\    }
        \\  ],
        \\  "out": [
        \\    {
        \\      "label": "root//a:tree",
        \\      "path": "dist"
        \\    }
        \\  ],
        \\  "jobs": {
        \\    "jobs": 1,
        \\    "cached": 0,
        \\    "ran": 1,
        \\    "failed": 0
        \\  }
        \\}
        \\
    , r.out);
    const failed = [_]kit.Answer{.{ .pattern = "root//a:bad", .batch = .{ .targets = &.{.{ .label = "root//a:bad", .status = .failed, .message = "refused" }}, .jobs = .{ .jobs = 1, .failed = 1 } } }};
    h.fake.answers = &failed;
    const f = try h.run(.build, &.{ "//a:bad", "//a:next", "--json", "--no-keep-going" });
    try t.expectEqual(@as(u8, 1), f.code);
    try t.expectEqualStrings(
        \\{
        \\  "success": false,
        \\  "request": "req-1",
        \\  "targets": [
        \\    {
        \\      "label": "root//a:bad",
        \\      "status": "failed",
        \\      "outputs": [],
        \\      "message": "refused"
        \\    },
        \\    {
        \\      "label": "root//a:next",
        \\      "status": "skipped",
        \\      "outputs": []
        \\    }
        \\  ],
        \\  "jobs": {
        \\    "jobs": 1,
        \\    "cached": 0,
        \\    "ran": 0,
        \\    "failed": 1
        \\  }
        \\}
        \\
    , f.out);
}
