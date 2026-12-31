//! The action record (record.zig): its bytes, written and read back, each form `decode` refuses, and the names of one analysis's
//! actions (`Names`).

const std = @import("std");
const kit = @import("kit_test.zig");
const record = @import("record.zig");
const t = std.testing;
const Record = record.Record;

/// One record of each kind, with every optional field set and not.
const records = [_]Record{
    .{ .category = "write", .identifier = "a.txt", .inputs = &.{}, .outputs = &.{.{ .path = "out/a.txt", .type = .file, .content_based = true }}, .payload = .{ .write = .{ .content = "x\ny" } } },
    .{ .category = "write", .identifier = "b.sh", .inputs = &.{}, .outputs = &.{.{ .path = "out/b.sh", .type = .file_or_directory, .content_based = false }}, .payload = .{ .write = .{ .content = "", .is_executable = true, .absolute = true, .macro_files = &.{ "out/m/0.macro", "out/m/1.macro" } } } },
    .{ .category = "write", .identifier = null, .inputs = &.{}, .outputs = &.{.{ .path = "o", .type = .file, .content_based = true }}, .payload = .{ .write = .{ .content = "c", .macro_files = &.{} } } },
    .{ .category = "write_json", .identifier = "j.json", .inputs = &.{}, .outputs = &.{.{ .path = "out/j.json", .type = .file, .content_based = true }}, .payload = .{ .write_json = .{ .content = "{\n  \"a\": 1\n}\n", .pretty = true, .absolute = true } } },
    .{ .category = "write_macros_to_file", .identifier = "b.sh", .inputs = &.{}, .outputs = &.{ .{ .path = "out/m/0.macro", .type = .file, .content_based = true }, .{ .path = "out/m/1.macro", .type = .file, .content_based = true } }, .payload = .{ .write_macros_to_file = .{ .contents = &.{ "p", "" } } } },
    .{ .category = "copy", .identifier = "c", .inputs = &.{.{ .base = .{ .source = .{ .cell = "root", .path = "src/a.c" } } }}, .outputs = &.{.{ .path = "out/c", .type = .file_or_directory, .content_based = true }}, .payload = .{ .copy = .{ .mode = .copy, .executable = false } } },
    .{ .category = "copy", .identifier = "l", .inputs = &.{.{ .base = .{ .output = .{ .owner = "root//:d (cfg)", .action = 300, .path = "out/d/x" } }, .tree = "out/d" }}, .outputs = &.{.{ .path = "out/l", .type = .directory, .content_based = true }}, .payload = .{ .copy = .{ .mode = .symlink } } },
    .{ .category = "symlinked_dir", .identifier = "d", .inputs = &.{ .{ .base = .{ .source = .{ .cell = "other", .path = "f" } } }, .{ .base = .{ .output = .{ .owner = "root//:e (cfg)", .action = 0, .path = "out/e" } } } }, .outputs = &.{.{ .path = "out/d", .type = .directory, .content_based = true }}, .payload = .{ .symlinked_dir = .{ .mode = .copy, .executable = true, .entries = &.{ .{ .path = "a", .input = 1 }, .{ .path = "b/c", .input = 0 }, .{ .path = "z", .input = 1 } } } } },
    .{ .category = "symlinked_dir", .identifier = "e", .inputs = &.{}, .outputs = &.{.{ .path = "out/e", .type = .directory, .content_based = false }}, .payload = .{ .symlinked_dir = .{ .mode = .symlink, .entries = &.{} } } },
    .{ .category = "download_file", .identifier = "a.tgz", .inputs = &.{}, .outputs = &.{.{ .path = "out/a.tgz", .type = .file, .content_based = true }}, .payload = .{ .download_file = .{ .url = "https://example.com/a.tgz", .pins = &.{ sha1_empty, sha256_empty, sha512_empty }, .size = 300, .is_executable = true } } },
    .{ .category = "download_file", .identifier = "b", .inputs = &.{}, .outputs = &.{.{ .path = "out/b", .type = .file_or_directory, .content_based = false }}, .payload = .{ .download_file = .{ .url = "", .pins = &.{sha512_empty} } } },
    .{ .category = "cas_artifact", .identifier = "c", .inputs = &.{}, .outputs = &.{.{ .path = "out/c", .type = .file, .content_based = true }}, .payload = .{ .cas_artifact = .{ .pin = sha256_empty, .size = 0 } } },
    .{ .category = "cas_artifact", .identifier = "x", .inputs = &.{}, .outputs = &.{.{ .path = "out/x", .type = .file, .content_based = false }}, .payload = .{ .cas_artifact = .{ .pin = sha256_empty, .size = 1 << 40, .is_executable = true } } },
    .{ .category = "run", .identifier = null, .inputs = &.{}, .outputs = &.{.{ .path = "out/r", .type = .file_or_directory, .content_based = true }}, .payload = .{ .run = .{ .arguments = &.{"true"} } } },
    .{ .category = "cxx_compile", .identifier = "a.c", .inputs = &.{ .{ .base = .{ .source = .{ .cell = "root", .path = "a.c" } } }, .{ .base = .{ .output = .{ .owner = "root//:d (cfg)", .action = 2, .path = "out/d/t" } }, .tree = "out/d" } }, .outputs = &.{ .{ .path = "out/a.o", .type = .file_or_directory, .content_based = false }, .{ .path = "out/e", .type = .directory, .content_based = true } }, .payload = .{ .run = run_all } },
    .{ .category = "run", .identifier = "p", .inputs = &.{}, .outputs = &.{.{ .path = "out/p", .type = .file, .content_based = true }}, .payload = .{ .run = .{ .arguments = &.{}, .executor = .local_only, .weight = .{ .permits = 4 }, .allow_cache_upload = true, .expect_eligible_for_dedupe = true } } },
    .{ .category = "npm_unpack", .identifier = "u", .inputs = &.{.{ .base = .{ .output = .{ .owner = "root//:d (cfg)", .action = 1, .path = "out/a.tgz" } } }}, .outputs = &.{.{ .path = "out/u", .type = .directory, .content_based = true }}, .payload = .{ .npm_unpack = .{ .name = "@s/a", .version = "1.0.0-rc.1" } } },
    .{ .category = "npm_tree", .identifier = "t", .inputs = &.{ .{ .base = .{ .source = .{ .cell = "root", .path = "a" } } }, .{ .base = .{ .output = .{ .owner = "root//:d (cfg)", .action = 2, .path = "out/u" } } } }, .outputs = &.{.{ .path = "out/t", .type = .directory, .content_based = true }}, .payload = .{ .npm_tree = .{ .packages = &.{
        .{ .path = "node_modules/a", .input = 1, .bin = &.{ .{ .key = "a", .value = "bin/a.js" }, .{ .key = "b", .value = "bin/b.js" } } },
        .{ .path = "node_modules/a/node_modules/c", .input = null },
        .{ .path = "x/node_modules/a", .input = 1 },
        .{ .path = "node_modules/z", .input = 0 },
    } } } },
    .{ .category = "npm_tree", .identifier = null, .inputs = &.{}, .outputs = &.{.{ .path = "out/e", .type = .directory, .content_based = false }}, .payload = .{ .npm_tree = .{ .packages = &.{} } } },
    .{ .category = "npm_scripts", .identifier = "s", .inputs = &.{ .{ .base = .{ .output = .{ .owner = "root//:d (cfg)", .action = 3, .path = "out/t" } } }, .{ .base = .{ .output = .{ .owner = "root//:n (cfg)", .action = 0, .path = "out/n" } } } }, .outputs = &.{.{ .path = "out/s", .type = .directory, .content_based = true }}, .payload = .{ .npm_scripts = .{ .path = "node_modules/@s/a", .name = "@s/a", .version = "1.0.0" } } },
    .{ .category = "link", .identifier = null, .inputs = &.{}, .outputs = &.{.{ .path = "out/l", .type = .file, .content_based = true }}, .payload = .{ .run = .{ .arguments = &.{"ld"} } }, .exec_group = "Link" },
    .{ .category = "copy", .identifier = "dyn", .inputs = &.{.{ .base = .{ .dynamic = .{ .owner = "root//:d (cfg)", .step = 2, .action = null, .path = "out/d/y" } } }}, .outputs = &.{.{ .path = "out/q", .type = .file, .content_based = true }}, .payload = .{ .copy = .{ .mode = .copy } } },
    .{ .category = "copy", .identifier = "dyn2", .inputs = &.{.{ .base = .{ .dynamic = .{ .owner = "root//:d (cfg)", .step = 0, .action = 300, .path = "out/d/__dynamic_0__/z" } }, .tree = "out/d/__dynamic_0__" }}, .outputs = &.{.{ .path = "out/q2", .type = .file, .content_based = true }}, .payload = .{ .copy = .{ .mode = .copy } } },
};

/// A run with every field other than its default.
const run_all: record.Run = .{
    .exe = &.{ "tool", "./t" },
    .arguments = &.{ "-c", "a.c" },
    .env = &.{ .{ .key = "A", .value = "1" }, .{ .key = "B", .value = "" } },
    .executor = .prefer_remote,
    .low_pass_filter = false,
    .always_print_stderr = true,
    .weight = .{ .percentage = 100 },
    .metadata = .{ .env_var = "M", .path = "m.json" },
    .no_outputs_cleanup = true,
    .incremental_remote_outputs = true,
    .allow_cache_upload = false,
    .allow_dep_file_cache_upload = true,
    .allow_offline_output_cache = true,
    .force_full_hybrid_if_capable = true,
    .unique_input_inodes = true,
    .error_handler = .{ .module = "root//defs.bzl", .name = "h" },
    .remote_execution_dependencies = &.{&.{ .{ .key = "smc_tier", .value = "t" }, .{ .key = "id", .value = "i" } }},
    .re_gang_workers = &.{ &.{}, &.{.{ .key = "os", .value = "linux" }} },
    .remote_execution_dynamic_image = "{}",
    .timeout_seconds = 300,
    .meta_internal_extra_params = "{\"a\":1}",
    .outputs_for_error_handler = &.{ 1, 0 },
    .expect_eligible_for_dedupe = false,
};

/// The bytes the hexadecimal `h` writes.
fn bytesOf(comptime h: []const u8) []const u8 {
    comptime {
        var out: [h.len / 2]u8 = undefined;
        _ = std.fmt.hexToBytes(&out, h) catch unreachable;
        const final = out;
        return &final;
    }
}

/// The hashes of no bytes.
const sha1_empty: record.Pin = .{ .kind = .sha1, .digest = bytesOf(sha1_empty_hex) };
const sha256_empty: record.Pin = .{ .kind = .sha256, .digest = bytesOf(sha256_empty_hex) };
const sha512_empty: record.Pin = .{ .kind = .sha512, .digest = bytesOf(sha512_empty_hex) };
const sha1_empty_hex = "da39a3ee5e6b4b0d3255bfef95601890afd80709";
const sha256_empty_hex = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
const sha512_empty_hex = "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e";
const sha384_empty: record.Pin = .{ .kind = .sha384, .digest = bytesOf(sha384_empty_hex) };
const sha384_empty_hex = "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b";

test "record: every kind written and read back is the record it was, and written again is the same bytes (defect: a field lost or reordered on the way)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    for (records) |r| {
        const bytes = try record.encode(a, r);
        const back = try record.decode(a, bytes);
        try t.expectEqualStrings(try kit.describe(a, r), try kit.describe(a, back));
        try t.expectEqual(r.kind(), back.kind());
        try t.expectEqualSlices(u8, bytes, try record.encode(a, back));
    }
}

test "record: the bytes of a copy are exactly the documented layout (defect: an encoding that drifts from the format a key hashes)" {
    const bytes = try record.encode(t.allocator, records[6]);
    defer t.allocator.free(bytes);
    const want = "TACT\x01\x04" ++ "\x04copy" ++ "\x01\x01l" ++ "\x01" ++ "\x02\x0eroot//:d (cfg)\xac\x02\x07out/d/x" ++ "\x01\x05out/d" ++
        "\x01" ++ "\x05out/l\x02\x01" ++ "\x02\x00";
    try t.expectEqualSlices(u8, want, bytes);
}

test "record: the bytes of an input a dynamic step produces are exactly the documented layout, its action written once the step ran and not before (defect: a read of a step's output written as an action's, or its action lost)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const before = try record.encode(a, records[records.len - 2]);
    try t.expectEqualSlices(u8, "TACT\x01\x04" ++ "\x04copy" ++ "\x01\x03dyn" ++ "\x01" ++ "\x03\x0eroot//:d (cfg)\x02\x00\x07out/d/y" ++ "\x00" ++
        "\x01" ++ "\x05out/q\x01\x01" ++ "\x01\x00", before);
    const after = try record.encode(a, records[records.len - 1]);
    try t.expect(std.mem.indexOf(u8, after, "\x03\x0eroot//:d (cfg)\x00\x01\xac\x02\x15out/d/__dynamic_0__/z\x01\x13out/d/__dynamic_0__") != null);
}

test "record: a record whose counts do not agree with its kind is not written (defect: encode emits bytes decode would refuse)" {
    const out: []const record.Output = &.{.{ .path = "o", .type = .file, .content_based = true }};
    const src: []const record.Input = &.{.{ .base = .{ .source = .{ .cell = "root", .path = "a" } } }};
    const bad = [_]Record{
        // A write that reads an input.
        .{ .category = "write", .identifier = "o", .inputs = src, .outputs = out, .payload = .{ .write = .{ .content = "" } } },
        // A write with two outputs.
        .{ .category = "write", .identifier = "o", .inputs = &.{}, .outputs = &.{ out[0], out[0] }, .payload = .{ .write_json = .{ .content = "" } } },
        // A copy of nothing.
        .{ .category = "copy", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .copy = .{ .mode = .copy } } },
        // Macros: one content, no output.
        .{ .category = "write_macros_to_file", .identifier = "o", .inputs = &.{}, .outputs = &.{}, .payload = .{ .write_macros_to_file = .{ .contents = &.{""} } } },
        // An entry whose input is past the inputs.
        .{ .category = "symlinked_dir", .identifier = "o", .inputs = src, .outputs = out, .payload = .{ .symlinked_dir = .{ .mode = .copy, .entries = &.{.{ .path = "a", .input = 1 }} } } },
        // An unpack of no tarball, and of two.
        .{ .category = "npm_unpack", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .npm_unpack = .{ .name = "a", .version = "1" } } },
        .{ .category = "npm_unpack", .identifier = "o", .inputs = &.{ src[0], src[0] }, .outputs = out, .payload = .{ .npm_unpack = .{ .name = "a", .version = "1" } } },
        // A tree whose package's input is past the inputs, and one with a package's input and no input at all.
        .{ .category = "npm_tree", .identifier = "o", .inputs = src, .outputs = out, .payload = .{ .npm_tree = .{ .packages = &.{.{ .path = "node_modules/a", .input = 1 }} } } },
        .{ .category = "npm_tree", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .npm_tree = .{ .packages = &.{.{ .path = "node_modules/a", .input = 0 }} } } },
        // A tree with two outputs.
        .{ .category = "npm_tree", .identifier = "o", .inputs = &.{}, .outputs = &.{ out[0], out[0] }, .payload = .{ .npm_tree = .{ .packages = &.{} } } },
        // The scripts of a package with the tree and no node, and with a third input.
        .{ .category = "npm_scripts", .identifier = "o", .inputs = src, .outputs = out, .payload = .{ .npm_scripts = .{ .path = "node_modules/a", .name = "a", .version = "1" } } },
        .{ .category = "npm_scripts", .identifier = "o", .inputs = &.{ src[0], src[0], src[0] }, .outputs = out, .payload = .{ .npm_scripts = .{ .path = "node_modules/a", .name = "a", .version = "1" } } },
        // A run with no output.
        .{ .category = "run", .identifier = "o", .inputs = &.{}, .outputs = &.{}, .payload = .{ .run = .{ .arguments = &.{} } } },
        // A run's values `run` refuses: no permit, a percentage past 100, a timeout of 0.
        .{ .category = "run", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .run = .{ .arguments = &.{}, .weight = .{ .permits = 0 } } } },
        .{ .category = "run", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .run = .{ .arguments = &.{}, .weight = .{ .percentage = 101 } } } },
        .{ .category = "run", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .run = .{ .arguments = &.{}, .timeout_seconds = 0 } } },
        // An environment out of order, and one with a name twice.
        .{ .category = "run", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .run = .{ .arguments = &.{}, .env = &.{ .{ .key = "B", .value = "" }, .{ .key = "A", .value = "" } } } } },
        .{ .category = "run", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .run = .{ .arguments = &.{}, .env = &.{ .{ .key = "A", .value = "1" }, .{ .key = "A", .value = "2" } } } } },
        // An output for the error handler past the outputs, and one named twice.
        .{ .category = "run", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .run = .{ .arguments = &.{}, .outputs_for_error_handler = &.{1} } } },
        .{ .category = "run", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .run = .{ .arguments = &.{}, .outputs_for_error_handler = &.{ 0, 0 } } } },
    };
    for (bad) |r| try t.expectError(error.Inconsistent, record.encode(t.allocator, r));
}

test "record: the pin text is stable: `<kind>:<lowercase hex>`, and a download's bytes are exactly the documented layout (defect: a pin whose text, and so the key made from it, drifts)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings("sha1:" ++ sha1_empty_hex, try std.fmt.allocPrint(a, "{f}", .{sha1_empty}));
    try t.expectEqualStrings("sha256:" ++ sha256_empty_hex, try std.fmt.allocPrint(a, "{f}", .{sha256_empty}));
    try t.expectEqualStrings("sha512:" ++ sha512_empty_hex, try std.fmt.allocPrint(a, "{f}", .{sha512_empty}));
    try t.expectEqualSlices(u8, "TACT\x01\x06" ++ "\x0ddownload_file" ++ "\x01\x05a.tgz" ++ "\x00" ++ "\x01\x09out/a.tgz\x01\x01" ++
        "\x19https://example.com/a.tgz" ++ "\x03" ++ "\x2dsha1:" ++ sha1_empty_hex ++ "\x47sha256:" ++ sha256_empty_hex ++
        "\x87\x01sha512:" ++ sha512_empty_hex ++ "\x01\xac\x02" ++ "\x01", try record.encode(a, records[9]));
    try t.expectEqualSlices(u8, "TACT\x01\x07" ++ "\x0ccas_artifact" ++ "\x01\x01c" ++ "\x00" ++ "\x01\x05out/c\x01\x01" ++
        "\x47sha256:" ++ sha256_empty_hex ++ "\x00" ++ "\x00", try record.encode(a, records[11]));
}

test "record: a SHA-384 pin, as an npm integrity gives, is `sha384:<lowercase hex>`, numbered after a SHA-512, and a download pinned by it is written and read back (defect: the kind npm writes refused or misread)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqual(@as(usize, 48), record.HashKind.sha384.size());
    try t.expectEqualStrings("sha384:" ++ sha384_empty_hex, try std.fmt.allocPrint(a, "{f}", .{sha384_empty}));
    const out: []const record.Output = &.{.{ .path = "o", .type = .file, .content_based = true }};
    const r: Record = .{ .category = "download_file", .identifier = null, .inputs = &.{}, .outputs = out, .payload = .{ .download_file = .{ .url = "", .pins = &.{ sha512_empty, sha384_empty } } } };
    const bytes = try record.encode(a, r);
    try t.expectEqualSlices(u8, "TACT\x01\x06" ++ "\x0ddownload_file" ++ "\x00" ++ "\x00" ++ "\x01\x01o\x01\x01" ++ "\x00" ++ "\x02" ++
        "\x87\x01sha512:" ++ sha512_empty_hex ++ "\x67sha384:" ++ sha384_empty_hex ++ "\x00" ++ "\x00", bytes);
    const back = try record.decode(a, bytes);
    try t.expectEqualStrings(try kit.describe(a, r), try kit.describe(a, back));
    // Out of the order of their numbers; a SHA-384 pin with a SHA-256's digest, written and read.
    var swapped = r;
    swapped.payload.download_file.pins = &.{ sha384_empty, sha512_empty };
    try t.expectError(error.Inconsistent, record.encode(a, swapped));
    var short = r;
    short.payload.download_file.pins = &.{.{ .kind = .sha384, .digest = sha256_empty.digest }};
    try t.expectError(error.Inconsistent, record.encode(a, short));
    try expectDecodeError(error.BadPin, "TACT\x01\x06\x0ddownload_file\x00\x00\x01\x01o\x01\x01\x00\x01\x47sha384:" ++ sha256_empty_hex ++ "\x00\x00");
}

test "record: a download or a blob whose pins do not agree with its kind is not written (defect: an unpinned download, or a blob not read by its SHA-256, stored)" {
    const out: []const record.Output = &.{.{ .path = "o", .type = .file, .content_based = true }};
    const src: []const record.Input = &.{.{ .base = .{ .source = .{ .cell = "root", .path = "a" } } }};
    const short: record.Pin = .{ .kind = .sha256, .digest = sha1_empty.digest };
    const bad = [_]Record{
        // No pin; pins out of the order of their kinds' numbers; one kind twice; a digest shorter than its kind's.
        .{ .category = "download_file", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .download_file = .{ .url = "u", .pins = &.{} } } },
        .{ .category = "download_file", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .download_file = .{ .url = "u", .pins = &.{ sha256_empty, sha1_empty } } } },
        .{ .category = "download_file", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .download_file = .{ .url = "u", .pins = &.{ sha256_empty, sha256_empty } } } },
        .{ .category = "download_file", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .download_file = .{ .url = "u", .pins = &.{ sha1_empty, short } } } },
        // A download that reads an input.
        .{ .category = "download_file", .identifier = "o", .inputs = src, .outputs = out, .payload = .{ .download_file = .{ .url = "u", .pins = &.{sha1_empty} } } },
        // A blob by a SHA-1; by a short SHA-256; reading an input.
        .{ .category = "cas_artifact", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .cas_artifact = .{ .pin = sha1_empty, .size = 0 } } },
        .{ .category = "cas_artifact", .identifier = "o", .inputs = &.{}, .outputs = out, .payload = .{ .cas_artifact = .{ .pin = short, .size = 0 } } },
        .{ .category = "cas_artifact", .identifier = "o", .inputs = src, .outputs = out, .payload = .{ .cas_artifact = .{ .pin = sha256_empty, .size = 0 } } },
    };
    for (bad) |r| try t.expectError(error.Inconsistent, record.encode(t.allocator, r));
}

/// The bytes of a blob's record whose pin's text is `pin`.
fn casBytes(comptime pin: []const u8) []const u8 {
    return "TACT\x01\x07\x0ccas_artifact\x00\x00\x01\x01o\x01\x01" ++ [_]u8{pin.len} ++ pin ++ "\x00\x00";
}

test "record: decode refuses a pin's text that is not in its form, and a blob pinned by other than a SHA-256 (defect: a malformed pin read as one)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    _ = try record.decode(arena.allocator(), casBytes("sha256:" ++ sha256_empty_hex));
    // No colon; an unknown kind; a digest of the wrong length; an uppercase digit first in its byte, and second.
    try expectDecodeError(error.BadPin, casBytes("sha256" ++ sha256_empty_hex));
    try expectDecodeError(error.BadPin, casBytes("md5:d41d8cd98f00b204e9800998ecf8427e"));
    try expectDecodeError(error.BadPin, casBytes("sha256:" ++ sha1_empty_hex));
    try expectDecodeError(error.BadPin, casBytes("sha256:E" ++ sha256_empty_hex[1..]));
    try expectDecodeError(error.BadPin, casBytes("sha256:e" ++ "G" ++ sha256_empty_hex[2..]));
    try expectDecodeError(error.Inconsistent, casBytes("sha1:" ++ sha1_empty_hex));
}

/// The bytes of `records[0]`, a write, for the refusals below to break.
const good = "TACT\x01\x01\x05write\x01\x05a.txt\x00\x01\x09out/a.txt\x01\x01\x03x\ny\x00\x00\x00";

fn expectDecodeError(want: record.DecodeError, bytes: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    try t.expectError(want, record.decode(arena.allocator(), bytes));
}

test "record: decode refuses each form that is not a record's one encoding, and reads the good one (defect: two encodings of one record, or garbage read as a record)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    _ = try record.decode(arena.allocator(), good);
    try expectDecodeError(error.BadMagic, "TACX\x01");
    try expectDecodeError(error.Truncated, "TAC");
    try expectDecodeError(error.UnsupportedVersion, "TACT\x00\x01");
    try expectDecodeError(error.UnsupportedVersion, "TACT\x03\x01");
    // The first kind past the last one this format has.
    const past = comptime past: {
        var last: u8 = 0;
        for (std.enums.values(record.Kind)) |k| last = @max(last, @intFromEnum(k));
        break :past last + 1;
    };
    try expectDecodeError(error.UnknownValue, "TACT\x01" ++ [_]u8{past});
    try expectDecodeError(error.UnknownValue, "TACT\x01\x00");
    try expectDecodeError(error.TrailingBytes, good ++ "\x00");
    // Each strict prefix of each record's bytes ends inside a field.
    for (records) |r| {
        const bytes = try record.encode(arena.allocator(), r);
        for (0..bytes.len) |n| try expectDecodeError(error.Truncated, bytes[0..n]);
    }
    // The category's length written in two bytes.
    try expectDecodeError(error.NonMinimalVarint, "TACT\x01\x01\x85\x00write");
    // A varint of eleven bytes, and one of ten whose last byte sets a bit past 64.
    try expectDecodeError(error.VarintOverflow, "TACT\x01\x01\xff\xff\xff\xff\xff\xff\xff\xff\xff\xff\x01");
    try expectDecodeError(error.VarintOverflow, "TACT\x01\x01\x80\x80\x80\x80\x80\x80\x80\x80\x80\x02");
    // An identifier's option byte of 2; an input's base of 4; an output's type of 3; a mode of 0.
    try expectDecodeError(error.BadFlag, "TACT\x01\x01\x05write\x02");
    try expectDecodeError(error.UnknownValue, "TACT\x01\x04\x04copy\x00\x01\x04");
    // A dynamic input's option byte of its action of 2.
    try expectDecodeError(error.BadFlag, "TACT\x01\x04\x04copy\x00\x01\x03\x01d\x00\x02");
    try expectDecodeError(error.UnknownValue, "TACT\x01\x01\x05write\x00\x00\x01\x01o\x03");
    try expectDecodeError(error.UnknownValue, "TACT\x01\x04\x04copy\x00\x00\x01\x01o\x00\x01\x00");
    // A bool of 2: the output's `content_based`.
    try expectDecodeError(error.BadFlag, "TACT\x01\x01\x05write\x00\x00\x01\x01o\x01\x02");
    // An action index past 32 bits.
    try expectDecodeError(error.VarintOverflow, "TACT\x01\x04\x04copy\x00\x01\x02\x01o\x80\x80\x80\x80\x10");
    // A count larger than the bytes left: refused before anything is allocated for it.
    try expectDecodeError(error.Truncated, "TACT\x01\x01\x05write\x00\xff\xff\xff\xff\x0f");
    // A well-formed copy with no input.
    try expectDecodeError(error.Inconsistent, "TACT\x01\x04\x04copy\x00\x00\x01\x01o\x00\x01\x01\x00");
    // A run (`records[13]`, one output) with an executor of 4, a weight of kind 3, and a percentage past a byte.
    const run_head = "TACT\x01\x08\x03run\x00\x00\x01\x05out/r\x00\x01" ++ "\x00\x01\x04true\x00";
    try expectDecodeError(error.UnknownValue, run_head ++ "\x04");
    try expectDecodeError(error.UnknownValue, run_head ++ "\x00\x01\x00\x03");
    try expectDecodeError(error.VarintOverflow, run_head ++ "\x00\x01\x00\x02\x80\x02");
    // The same run with an output for the error handler whose index is past 32 bits.
    try expectDecodeError(error.VarintOverflow, run_head ++ "\x00\x01\x00\x01\x01" ++ "\x00" ++ "\x00\x00\x00\x00\x00\x00\x00" ++ "\x00\x00\x00\x00\x00\x00" ++ "\x01\x80\x80\x80\x80\x10");
    // The same run, well formed but with no output.
    const no_output = "TACT\x01\x08\x03run\x00\x00\x00" ++ "\x00\x01\x04true\x00" ++ "\x00\x01\x00\x01\x01" ++ "\x00" ++ "\x00\x00\x00\x00\x00\x00\x00" ++ "\x00\x00\x00\x00\x00\x00\x00\x00";
    try expectDecodeError(error.Inconsistent, no_output);
}

test "record: a record with an execution group is version 2, the group's name after its identifier, and read back; one with none keeps version 1's bytes (defect: every record's bytes changed by groups, or the group lost)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try t.expectEqualStrings(good, try record.encode(a, records[0]));
    var grouped = records[0];
    grouped.exec_group = "DefaultExecGroup";
    const bytes = try record.encode(a, grouped);
    try t.expectEqualStrings("TACT\x02\x01\x05write\x01\x05a.txt\x10DefaultExecGroup" ++ good["TACT\x01\x01\x05write\x01\x05a.txt".len..], bytes);
    try t.expectEqualStrings("DefaultExecGroup", (try record.decode(a, bytes)).exec_group.?);
    try t.expect((try record.decode(a, good)).exec_group == null);
    // A version 2 record that ends before its group, or inside it.
    try expectDecodeError(error.Truncated, "TACT\x02\x01\x05write\x01\x05a.txt");
    try expectDecodeError(error.Truncated, "TACT\x02\x01\x05write\x01\x05a.txt\x04Li");
}

test "record: the bytes of a run are exactly the documented layout (defect: a run field dropped or written out of order)" {
    const bytes = try record.encode(t.allocator, records[13]);
    defer t.allocator.free(bytes);
    const want = "TACT\x01\x08\x03run\x00\x00\x01\x05out/r\x00\x01" ++
        // exe, arguments, env; executor, low_pass_filter, always_print_stderr; weight; metadata
        "\x00\x01\x04true\x00" ++ "\x00\x01\x00" ++ "\x01\x01" ++ "\x00" ++
        // no_outputs_cleanup, incremental_remote_outputs, allow_cache_upload, allow_dep_file_cache_upload, allow_offline_output_cache,
        // force_full_hybrid_if_capable, unique_input_inodes; error_handler
        "\x00\x00\x00\x00\x00\x00\x00" ++ "\x00" ++
        // remote_execution_dependencies, re_gang_workers, remote_execution_dynamic_image, timeout_seconds, meta_internal_extra_params,
        // outputs_for_error_handler, expect_eligible_for_dedupe
        "\x00\x00\x00\x00\x00\x00\x00";
    try t.expectEqualSlices(u8, want, bytes);
}

fn names(a: std.mem.Allocator, rs: []const Record) !?[]const u8 {
    var n: record.Names = .{};
    for (rs) |r| if (try n.add(a, r)) |m| return m;
    return null;
}

fn named(category: []const u8, identifier: ?[]const u8) Record {
    return .{ .category = category, .identifier = identifier, .inputs = &.{}, .outputs = &.{}, .payload = .{ .write_macros_to_file = .{ .contents = &.{} } } };
}

test "record: the names of one analysis's actions are unique by category and identifier, as Buck2 checks them in order (defect: two actions under one name)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    // One identifier in two categories, and an identifier after an action of its category without one: both pass in Buck2.
    try t.expectEqual(null, try names(a, &.{ named("copy", "x"), named("write", "x"), named("run", null), named("run", "y") }));
    try t.expectEqualStrings("Action category `copy` contains duplicate identifier `x`; category-identifier pairs must be unique within a rule", (try names(a, &.{ named("copy", "x"), named("write", "y"), named("copy", "x") })).?);
    const none_after = "Analysis produced multiple actions with category `run` and at least one of them had no identifier. Add an identifier to these actions to disambiguate them";
    try t.expectEqualStrings(none_after, (try names(a, &.{ named("run", "y"), named("run", null) })).?);
    try t.expectEqualStrings(none_after, (try names(a, &.{ named("run", null), named("run", null) })).?);
}

test "record: writing, reading and naming records run out of memory cleanly" {
    try kit.sweep({}, struct {
        fn run(_: void, a: std.mem.Allocator) !void {
            for (records) |r| _ = try record.decode(a, try record.encode(a, r));
            _ = try names(a, &.{ named("copy", "x"), named("copy", "x") });
            _ = try names(a, &.{ named("run", null), named("run", null) });
        }
    }.run);
}

test "record: the bytes of an npm_unpack and an npm_tree are exactly the documented layout (defect: a package field dropped, or its bundled flag or input written out of order)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const u = try record.encode(a, npmRecord("npm_unpack"));
    try t.expectEqualSlices(u8, "TACT\x01\x09" ++ "\x0anpm_unpack" ++ "\x01\x01u" ++ "\x01" ++ "\x02\x0eroot//:d (cfg)\x01\x09out/a.tgz" ++ "\x00" ++
        "\x01" ++ "\x05out/u\x02\x01" ++ "\x04@s/a" ++ "\x0a1.0.0-rc.1", u);
    const tr = try record.encode(a, npmRecord("npm_tree"));
    try t.expectEqualSlices(u8, "TACT\x01\x0a" ++ "\x08npm_tree" ++ "\x01\x01t" ++ "\x02" ++ "\x01\x04root\x01a" ++ "\x00" ++ "\x02\x0eroot//:d (cfg)\x02\x05out/u" ++ "\x00" ++
        "\x01" ++ "\x05out/t\x02\x01" ++ "\x04" ++
        "\x0enode_modules/a" ++ "\x01\x01" ++ "\x02" ++ "\x01a\x08bin/a.js" ++ "\x01b\x08bin/b.js" ++
        "\x1dnode_modules/a/node_modules/c" ++ "\x00" ++ "\x00" ++
        "\x10x/node_modules/a" ++ "\x01\x01" ++ "\x00" ++
        "\x0enode_modules/z" ++ "\x01\x00" ++ "\x00", tr);
}

test "record: the bytes of an npm_scripts are exactly the documented layout, and one without its two inputs is not read (defect: the package's path, name or version dropped, or scripts run without node)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const s = try record.encode(a, npmRecord("npm_scripts"));
    try t.expectEqualSlices(u8, "TACT\x01\x0b" ++ "\x0bnpm_scripts" ++ "\x01\x01s" ++ "\x02" ++ "\x02\x0eroot//:d (cfg)\x03\x05out/t" ++ "\x00" ++
        "\x02\x0eroot//:n (cfg)\x00\x05out/n" ++ "\x00" ++ "\x01" ++ "\x05out/s\x02\x01" ++ "\x11node_modules/@s/a" ++ "\x04@s/a" ++ "\x051.0.0", s);
    // Well formed, with one input.
    try expectDecodeError(error.Inconsistent, "TACT\x01\x0b\x0bnpm_scripts\x00\x01\x01\x04root\x01a\x00\x01\x01o\x02\x01\x0enode_modules/a\x01a\x011");
}

fn npmRecord(comptime category: []const u8) Record {
    for (records) |r| if (std.mem.eql(u8, r.category, category)) return r;
    unreachable;
}

test "record: decode refuses an npm_unpack with no tarball and an npm_tree whose package's input is past the inputs (defect: a package that names an input the record lacks read as a record)" {
    // Well formed, but no input.
    try expectDecodeError(error.Inconsistent, "TACT\x01\x09\x0anpm_unpack\x00\x00\x01\x01o\x02\x01\x01a\x011");
    // A tree of one package, whose input is 0, with no inputs; with one input, the same bytes are read.
    try expectDecodeError(error.Inconsistent, "TACT\x01\x0a\x08npm_tree\x00\x00\x01\x01o\x02\x01\x01\x0enode_modules/a\x01\x00\x00");
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const ok = try record.decode(arena.allocator(), "TACT\x01\x0a\x08npm_tree\x00\x01\x01\x01a\x01b\x00\x01\x01o\x02\x01\x01\x0enode_modules/a\x01\x00\x00");
    try t.expectEqual(@as(?u32, 0), ok.payload.npm_tree.packages[0].input);
    // A package's bundled flag of 2.
    try expectDecodeError(error.BadFlag, "TACT\x01\x0a\x08npm_tree\x00\x00\x01\x01o\x02\x01\x01\x0enode_modules/a\x02");
}

test "record: an npm_tree's links are written after its packages, only when there is one, and read back; a tree with none keeps the bytes it had (defect: every tree's key changed by links, or a link lost on the way)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const without = npmRecord("npm_tree");
    var with = without;
    with.payload.npm_tree.links = &.{ .{ .path = "node_modules/@s/two", .target = "packages/two" }, .{ .path = "node_modules/self", .target = "" } };
    const plain = try record.encode(a, without);
    const linked = try record.encode(a, with);
    try t.expectEqualSlices(u8, plain, linked[0..plain.len]);
    try t.expectEqualSlices(u8, "\x02" ++ "\x13node_modules/@s/two\x0cpackages/two" ++ "\x11node_modules/self\x00", linked[plain.len..]);
    const back = try record.decode(a, linked);
    try t.expectEqualStrings(try kit.describe(a, with), try kit.describe(a, back));
    try t.expectEqual(@as(usize, 2), back.payload.npm_tree.links.len);
    try t.expectEqualStrings("packages/two", back.payload.npm_tree.links[0].target);
    try t.expectEqualStrings("", back.payload.npm_tree.links[1].target);
    try t.expectEqualSlices(u8, linked, try record.encode(a, back));
    // The bytes up to the last package are the tree with no link.
    try t.expectEqual(@as(usize, 0), (try record.decode(a, plain)).payload.npm_tree.links.len);
    // A count of 0 is not the one encoding of no link; each strict prefix of the links ends inside a field.
    try expectDecodeError(error.Inconsistent, try std.mem.concat(a, u8, &.{ plain, "\x00" }));
    for (plain.len + 1..linked.len) |n| try expectDecodeError(error.Truncated, linked[0..n]);
}
