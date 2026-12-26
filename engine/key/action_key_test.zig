//! The action key (action_key.zig): what changes it, what does not, and each refusal.

const std = @import("std");
const Allocator = std.mem.Allocator;
const record = @import("actions").record;
const action_key = @import("action_key.zig");
const dep_file = @import("actions").dep_file;
const t = std.testing;
const Record = record.Record;
const Input = action_key.Input;
const Resolution = action_key.Resolution;
const Digest = action_key.Digest;

fn sha(bytes: []const u8) Digest {
    var d: Digest = undefined;
    std.crypto.hash.sha2.Sha256.hash(bytes, &d, .{});
    return d;
}

fn fill(b: u8) Digest {
    return [_]u8{b} ** 32;
}

const src_a: record.Input = .{ .base = .{ .source = .{ .cell = "root", .path = "pkg/a.c" } } };
const src_h: record.Input = .{ .base = .{ .output = .{ .owner = "root//pkg:h (cfg)", .action = 0, .path = "out/h/a.h" } } };

/// A compile: two inputs, one output, an environment of two variables.
fn compile(env: []const record.Pair) Record {
    return .{
        .category = "cc",
        .identifier = "a.c",
        .inputs = &.{ src_a, src_h },
        .outputs = &.{.{ .path = "out/a.o", .type = .file, .content_based = false }},
        .payload = .{ .run = .{ .exe = &.{"cc"}, .arguments = &.{ "-c", "pkg/a.c" }, .env = env } },
    };
}

const env_sorted = [_]record.Pair{ .{ .key = "LANG", .value = "C" }, .{ .key = "PATH", .value = "/bin" } };
const env_reversed = [_]record.Pair{ .{ .key = "PATH", .value = "/bin" }, .{ .key = "LANG", .value = "C" } };

const in_a: Input = .{ .path = "pkg/a.c", .kind = .file, .mode = 0o644, .digest = fill(1) };
const in_h: Input = .{ .path = "out/h/a.h", .kind = .file, .mode = 0o644, .digest = fill(2) };

const resolved: Resolution = .{
    .inputs = &.{ in_a, in_h },
    .tools = &.{ fill(7), fill(8) },
    .platform = &.{ .{ .key = "OSFamily", .value = "linux" }, .{ .key = "ISA", .value = "x86_64" } },
};

/// The key of `r` laid out as `res` says; a refusal fails the test.
fn keyOf(r: Record, res: Resolution) !Digest {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var refusal: action_key.Refusal = .{};
    return (try action_key.of(arena.allocator(), r, res, &refusal)).digest;
}

fn expectSame(x: Digest, y: Digest) !void {
    try t.expectEqualSlices(u8, &x, &y);
}

fn expectOther(x: Digest, y: Digest) !void {
    try t.expect(!std.mem.eql(u8, &x, &y));
}

test "action key: the order of a run's environment changes nothing (defect: the environment hashed in the order it was given)" {
    try expectSame(try keyOf(compile(&env_sorted), resolved), try keyOf(compile(&env_reversed), resolved));
    // A value is in the key, and so is a name.
    try expectOther(try keyOf(compile(&env_sorted), resolved), try keyOf(compile(&.{ .{ .key = "LANG", .value = "C.UTF-8" }, .{ .key = "PATH", .value = "/bin" } }), resolved));
    try expectOther(try keyOf(compile(&env_sorted), resolved), try keyOf(compile(&.{ .{ .key = "LANG", .value = "C" }, .{ .key = "PATHS", .value = "/bin" } }), resolved));
}

test "action key: one changed byte of an input changes the key (defect: an input counted by its path, not its digest)" {
    const before = try keyOf(compile(&env_sorted), resolved);
    var changed = in_a;
    changed.digest = sha("int main(void) { return 0; }\n");
    var changed2 = in_a;
    changed2.digest = sha("int main(void) { return 1; }\n");
    const k1 = try keyOf(compile(&env_sorted), .{ .inputs = &.{ changed, in_h }, .tools = resolved.tools, .platform = resolved.platform });
    const k2 = try keyOf(compile(&env_sorted), .{ .inputs = &.{ changed2, in_h }, .tools = resolved.tools, .platform = resolved.platform });
    try expectOther(k1, k2);
    try expectOther(before, k1);
}

test "action key: an input's path, kind and mode are in the key" {
    const before = try keyOf(compile(&env_sorted), resolved);
    var moved = in_a;
    moved.path = "pkg/b.c";
    var dir = in_a;
    dir.kind = .directory;
    var exec = in_a;
    exec.mode = 0o755;
    for ([_]Input{ moved, dir, exec }) |x| {
        try expectOther(before, try keyOf(compile(&env_sorted), .{ .inputs = &.{ x, in_h }, .tools = resolved.tools, .platform = resolved.platform }));
    }
}

test "action key: a changed tool digest changes the key (defect: the tools left out of the key)" {
    const before = try keyOf(compile(&env_sorted), resolved);
    const after = try keyOf(compile(&env_sorted), .{ .inputs = resolved.inputs, .tools = &.{ fill(7), fill(9) }, .platform = resolved.platform });
    try expectOther(before, after);
    // No tools is another key too.
    try expectOther(before, try keyOf(compile(&env_sorted), .{ .inputs = resolved.inputs, .platform = resolved.platform }));
}

test "action key: the order of the inputs, the tools and the platform's properties, and a tool given twice, change nothing" {
    const before = try keyOf(compile(&env_sorted), resolved);
    const shuffled: Resolution = .{
        .inputs = &.{ in_a, in_h },
        .tools = &.{ fill(8), fill(7), fill(8) },
        .platform = &.{ .{ .key = "ISA", .value = "x86_64" }, .{ .key = "OSFamily", .value = "linux" } },
    };
    try expectSame(before, try keyOf(compile(&env_sorted), shuffled));
    // The record's inputs in the other order, each resolved where it is: the same layout, the same key.
    var r = compile(&env_sorted);
    r.inputs = &.{ src_h, src_a };
    try expectSame(before, try keyOf(r, .{ .inputs = &.{ in_h, in_a }, .tools = resolved.tools, .platform = resolved.platform }));
}

test "action key: the platform is in the key (defect: one key for two platforms)" {
    const before = try keyOf(compile(&env_sorted), resolved);
    const arm = try keyOf(compile(&env_sorted), .{ .inputs = resolved.inputs, .tools = resolved.tools, .platform = &.{ .{ .key = "OSFamily", .value = "linux" }, .{ .key = "ISA", .value = "aarch64" } } });
    try expectOther(before, arm);
}

test "action key: the category, the identifier and what names the inputs' owners are not in the key; the command and outputs are" {
    const before = try keyOf(compile(&env_sorted), resolved);
    var renamed = compile(&env_sorted);
    renamed.category = "cxx_compile";
    renamed.identifier = null;
    const other_owner: record.Input = .{ .base = .{ .output = .{ .owner = "root//other:h (cfg)", .action = 3, .path = "out/elsewhere/a.h" } } };
    renamed.inputs = &.{ src_a, other_owner };
    // A run's arguments that only steer where and how it is scheduled or reported are not in the key either.
    renamed.payload.run.executor = .local_only;
    renamed.payload.run.weight = .{ .permits = 8 };
    renamed.payload.run.timeout_seconds = 60;
    renamed.payload.run.allow_cache_upload = false;
    try expectSame(before, try keyOf(renamed, resolved));

    var args = compile(&env_sorted);
    args.payload.run.arguments = &.{ "-c", "pkg/a.c", "-O2" };
    try expectOther(before, try keyOf(args, resolved));
    // `exe` and `arguments` are one command: where one ends and the other begins is not in the key.
    var split = compile(&env_sorted);
    split.payload.run.exe = &.{ "cc", "-c" };
    split.payload.run.arguments = &.{"pkg/a.c"};
    try expectSame(before, try keyOf(split, resolved));
    var out = compile(&env_sorted);
    out.outputs = &.{.{ .path = "out/a.o", .type = .directory, .content_based = false }};
    try expectOther(before, try keyOf(out, resolved));
    out.outputs = &.{.{ .path = "out/b.o", .type = .file, .content_based = false }};
    try expectOther(before, try keyOf(out, resolved));
    // Whether an output's path is made from its content is not: its path is the same either way.
    out.outputs = &.{.{ .path = "out/a.o", .type = .file, .content_based = true }};
    try expectSame(before, try keyOf(out, resolved));
}

test "action key: the order of the outputs is in the key, and so is a run's no_outputs_cleanup (defect: two output lists, or a stale-output run, under one key)" {
    var two = compile(&env_sorted);
    two.outputs = &.{ .{ .path = "out/a.o", .type = .file, .content_based = false }, .{ .path = "out/a.d", .type = .file, .content_based = false } };
    var swapped = two;
    swapped.outputs = &.{ .{ .path = "out/a.d", .type = .file, .content_based = false }, .{ .path = "out/a.o", .type = .file, .content_based = false } };
    try expectOther(try keyOf(two, resolved), try keyOf(swapped, resolved));
    var kept = compile(&env_sorted);
    kept.payload.run.no_outputs_cleanup = true;
    try expectOther(try keyOf(compile(&env_sorted), resolved), try keyOf(kept, resolved));
}

test "action key: an input a dep file left out is not counted (defect: a narrowed input's digest in the key)" {
    const narrowed = try keyOf(compile(&env_sorted), .{ .inputs = &.{ in_a, null }, .tools = resolved.tools, .platform = resolved.platform });
    try expectOther(try keyOf(compile(&env_sorted), resolved), narrowed);
    var r = compile(&env_sorted);
    r.inputs = &.{src_a};
    try expectSame(narrowed, try keyOf(r, .{ .inputs = &.{in_a}, .tools = resolved.tools, .platform = resolved.platform }));
}

/// One record of each kind but `run`, and what each lays its inputs out as.
const Case = struct { r: Record, inputs: []const ?Input };

const out_file = [_]record.Output{.{ .path = "out/f", .type = .file, .content_based = false }};
const out_dir = [_]record.Output{.{ .path = "out/d", .type = .directory, .content_based = false }};
const sha256_pin: record.Pin = .{ .kind = .sha256, .digest = &([_]u8{0x44} ** 32) };
const sha512_pin: record.Pin = .{ .kind = .sha512, .digest = &([_]u8{0x55} ** 64) };
const sha384_pin: record.Pin = .{ .kind = .sha384, .digest = &([_]u8{0x55} ** 48) };

const cases = [_]Case{
    .{ .r = .{ .category = "write", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .write = .{ .content = "x" } } }, .inputs = &.{} },
    .{ .r = .{ .category = "write", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .write = .{ .content = "x", .is_executable = true } } }, .inputs = &.{} },
    .{ .r = .{ .category = "write", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .write = .{ .content = "y" } } }, .inputs = &.{} },
    .{ .r = .{ .category = "write_json", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .write_json = .{ .content = "x" } } }, .inputs = &.{} },
    .{ .r = .{ .category = "write_macros_to_file", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .write_macros_to_file = .{ .contents = &.{"x"} } } }, .inputs = &.{} },
    .{ .r = .{ .category = "copy", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_file, .payload = .{ .copy = .{ .mode = .copy } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "copy", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_file, .payload = .{ .copy = .{ .mode = .symlink } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "copy", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_file, .payload = .{ .copy = .{ .mode = .copy, .executable = true } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "copy", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_file, .payload = .{ .copy = .{ .mode = .copy, .executable = false } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "symlinked_dir", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_file, .payload = .{ .symlinked_dir = .{ .mode = .copy, .entries = &.{ .{ .path = "a", .input = 0 }, .{ .path = "b", .input = 1 } } } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "symlinked_dir", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_file, .payload = .{ .symlinked_dir = .{ .mode = .copy, .entries = &.{ .{ .path = "a", .input = 1 }, .{ .path = "b", .input = 0 } } } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "symlinked_dir", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_file, .payload = .{ .symlinked_dir = .{ .mode = .symlink, .executable = false, .entries = &.{} } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "download_file", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .download_file = .{ .url = "https://example.com/f", .pins = &.{sha256_pin} } } }, .inputs = &.{} },
    .{ .r = .{ .category = "download_file", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .download_file = .{ .url = "https://example.com/f", .pins = &.{ sha256_pin, sha512_pin } } } }, .inputs = &.{} },
    .{ .r = .{ .category = "download_file", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .download_file = .{ .url = "https://example.com/f", .pins = &.{sha384_pin} } } }, .inputs = &.{} },
    .{ .r = .{ .category = "download_file", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .download_file = .{ .url = "https://example.com/f", .pins = &.{ sha512_pin, sha384_pin } } } }, .inputs = &.{} },
    .{ .r = .{ .category = "download_file", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .download_file = .{ .url = "https://example.com/f", .pins = &.{sha256_pin}, .size = 3 } } }, .inputs = &.{} },
    .{ .r = .{ .category = "download_file", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .download_file = .{ .url = "https://example.com/f", .pins = &.{sha256_pin}, .is_executable = true } } }, .inputs = &.{} },
    .{ .r = .{ .category = "cas_artifact", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .cas_artifact = .{ .pin = sha256_pin, .size = 3 } } }, .inputs = &.{} },
    .{ .r = .{ .category = "cas_artifact", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .cas_artifact = .{ .pin = sha256_pin, .size = 4 } } }, .inputs = &.{} },
    .{ .r = .{ .category = "cas_artifact", .identifier = "f", .inputs = &.{}, .outputs = &out_file, .payload = .{ .cas_artifact = .{ .pin = sha256_pin, .size = 3, .is_executable = true } } }, .inputs = &.{} },
    .{ .r = .{ .category = "npm_unpack", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_dir, .payload = .{ .npm_unpack = .{ .name = "a", .version = "1.0.0" } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "npm_unpack", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_dir, .payload = .{ .npm_unpack = .{ .name = "a", .version = "1.0.1" } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "npm_unpack", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_dir, .payload = .{ .npm_unpack = .{ .name = "b", .version = "1.0.0" } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{ .{ .path = "node_modules/a", .input = 0 }, .{ .path = "node_modules/b", .input = 1 } } } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{ .{ .path = "node_modules/c", .input = 0 }, .{ .path = "node_modules/b", .input = 1 } } } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{ .{ .path = "node_modules/b", .input = 1 }, .{ .path = "node_modules/a", .input = 0 } } } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{ .{ .path = "node_modules/a", .input = 1 }, .{ .path = "node_modules/b", .input = 1 } } } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{ .{ .path = "node_modules/a", .input = null }, .{ .path = "node_modules/b", .input = 1 } } } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{ .{ .path = "node_modules/a", .input = 0, .bin = &.{ .{ .key = "a", .value = "bin/a.js" } } }, .{ .path = "node_modules/b", .input = 1 } } } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{ .{ .path = "node_modules/a", .input = 0, .bin = &.{ .{ .key = "b", .value = "bin/a.js" } } }, .{ .path = "node_modules/b", .input = 1 } } } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{ .{ .path = "node_modules/a", .input = 0, .bin = &.{ .{ .key = "a", .value = "bin/b.js" } } }, .{ .path = "node_modules/b", .input = 1 } } } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{ .{ .path = "node_modules/a", .input = 0, .bin = &.{ .{ .key = "a", .value = "bin/a.js" }, .{ .key = "b", .value = "bin/b.js" } } }, .{ .path = "node_modules/b", .input = 1 } } } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{ .{ .path = "node_modules/a", .input = 0, .bin = &.{ .{ .key = "b", .value = "bin/b.js" }, .{ .key = "a", .value = "bin/a.js" } } }, .{ .path = "node_modules/b", .input = 1 } } } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{ src_a }, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{ .{ .path = "node_modules/a", .input = 0 } } } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{  }, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{  } } } }, .inputs = &.{} },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{.{ .path = "node_modules/a", .input = 0 }}, .links = &.{.{ .path = "node_modules/m", .target = "packages/m" }} } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{.{ .path = "node_modules/a", .input = 0 }}, .links = &.{.{ .path = "node_modules/n", .target = "packages/m" }} } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{.{ .path = "node_modules/a", .input = 0 }}, .links = &.{.{ .path = "node_modules/m", .target = "packages/n" }} } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{.{ .path = "node_modules/a", .input = 0 }}, .links = &.{.{ .path = "node_modules/m", .target = "" }} } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{.{ .path = "node_modules/a", .input = 0 }}, .links = &.{ .{ .path = "node_modules/m", .target = "packages/m" }, .{ .path = "node_modules/n", .target = "packages/n" } } } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "npm_tree", .identifier = "f", .inputs = &.{src_a}, .outputs = &out_dir, .payload = .{ .npm_tree = .{ .packages = &.{.{ .path = "node_modules/a", .input = 0 }}, .links = &.{ .{ .path = "node_modules/n", .target = "packages/n" }, .{ .path = "node_modules/m", .target = "packages/m" } } } } }, .inputs = &.{in_a} },
    .{ .r = .{ .category = "npm_scripts", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_scripts = .{ .path = "node_modules/a", .name = "a", .version = "1.0.0" } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_scripts", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_scripts = .{ .path = "x/node_modules/a", .name = "a", .version = "1.0.0" } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_scripts", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_scripts = .{ .path = "node_modules/a", .name = "b", .version = "1.0.0" } } }, .inputs = &.{ in_a, in_h } },
    .{ .r = .{ .category = "npm_scripts", .identifier = "f", .inputs = &.{ src_a, src_h }, .outputs = &out_dir, .payload = .{ .npm_scripts = .{ .path = "node_modules/a", .name = "a", .version = "1.0.1" } } }, .inputs = &.{ in_a, in_h } },
};

/// The key of `compile` with a dep file `deps` (output 0) that tags the header `out/h/a.h` (input 1), read as `content` says (null: the
/// tool wrote none), the header's digest `header`: each input the dep file leaves out null in the resolution (actions' dep_file.zig).
fn narrowedKey(content: ?[]const u8, header: Digest) !Digest {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var r = compile(&env_sorted);
    r.payload.run.dep_files = &.{.{ .key = "deps", .output = 0, .inputs = &.{1} }};
    var refusal: dep_file.Refusal = .{};
    var key: []const u8 = "";
    const kept = try dep_file.narrow(a, r.payload.run, &.{ in_a.path, in_h.path }, &.{content}, &refusal, &key);
    var h = in_h;
    h.digest = header;
    const all = [_]Input{ in_a, h };
    const inputs = try a.alloc(?Input, all.len);
    for (all, kept, inputs) |x, k, *o| o.* = if (k) x else null;
    var kr: action_key.Refusal = .{};
    return (try action_key.of(a, r, .{ .inputs = inputs, .tools = resolved.tools, .platform = resolved.platform }, &kr)).digest;
}

test "action key: a tagged input is excluded from the key when the dep file says it was unread (defect: a dep file that cannot narrow the key)" {
    // The dep file names the source only: the header's digest changes nothing.
    try expectSame(try narrowedKey("pkg/a.c\n", fill(2)), try narrowedKey("pkg/a.c\n", fill(9)));
    // It names the header, or no dep file was written: the header's digest is in the key.
    try expectOther(try narrowedKey("out/h/a.h\n", fill(2)), try narrowedKey("out/h/a.h\n", fill(9)));
    try expectOther(try narrowedKey(null, fill(2)), try narrowedKey(null, fill(9)));
    // The untagged source is in the key whatever the dep file says.
    try expectSame(try narrowedKey(null, fill(2)), try narrowedKey("out/h/a.h", fill(2)));
}

test "action key: each kind's payload is in the key, each field of it that changes what the action writes (defect: a payload field left out)" {
    var keys: [cases.len]Digest = undefined;
    for (cases, &keys) |c, *k| k.* = try keyOf(c.r, .{ .inputs = c.inputs });
    for (keys, 0..) |x, i| for (keys[i + 1 ..]) |y| try expectOther(x, y);
}

test "action key: a download's URL is not in the key: a mirror of the same bytes is the same action" {
    var mirror = cases[12].r;
    mirror.payload.download_file.url = "https://mirror.example.org/f";
    try expectSame(try keyOf(cases[12].r, .{ .inputs = &.{} }), try keyOf(mirror, .{ .inputs = &.{} }));
}

test "action key: the object of the record that answers a key is ac/ and its digest in lowercase hexadecimal" {
    const k: action_key.Key = .{ .digest = [_]u8{ 0x00, 0xab } ++ [_]u8{0xff} ** 30 };
    try t.expectEqualStrings("ac/00ab" ++ "ff" ** 30, &k.path());
}

/// The refusal `encode` gives for `r` laid out as `res`, and the name it gives.
fn expectRefused(r: Record, res: Resolution, want: action_key.Error, name: []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    var refusal: action_key.Refusal = .{};
    try t.expectError(want, action_key.encode(arena.allocator(), r, res, &refusal));
    try t.expectEqualStrings(name, refusal.name);
}

test "action key: an input's path that is not below the sandbox's root is refused, by its path (defect: a checkout's directory in the key)" {
    for ([_][]const u8{ "", "/pkg/a.c", "pkg//a.c", "./pkg/a.c", "pkg/../a.c", "pkg/a.c/", ".", ".." }) |p| {
        var x = in_a;
        x.path = p;
        try expectRefused(compile(&env_sorted), .{ .inputs = &.{ x, in_h } }, error.BadInputPath, p);
    }
}

test "action key: two inputs at one path are refused, by the path" {
    var x = in_h;
    x.path = "pkg/a.c";
    try expectRefused(compile(&env_sorted), .{ .inputs = &.{ in_a, x } }, error.InputPathTwice, "pkg/a.c");
}

test "action key: a variable of the environment, or a property of the platform, named twice is refused, by its name" {
    try expectRefused(compile(&.{ .{ .key = "A", .value = "1" }, .{ .key = "A", .value = "2" } }), resolved, error.EnvNameTwice, "A");
    try expectRefused(compile(&env_sorted), .{ .inputs = resolved.inputs, .platform = &.{ .{ .key = "ISA", .value = "x" }, .{ .key = "ISA", .value = "y" } } }, error.PlatformNameTwice, "ISA");
}

test "action key: a resolution of another number of inputs, and a symlinked directory's entry past the inputs, are refused" {
    try expectRefused(compile(&env_sorted), .{ .inputs = &.{in_a} }, error.InputsMismatch, "");
    try expectRefused(compile(&env_sorted), .{ .inputs = &.{ in_a, in_h, in_h } }, error.InputsMismatch, "");
    var dir = cases[9].r;
    dir.payload.symlinked_dir.entries = &.{.{ .path = "a", .input = 2 }};
    try expectRefused(dir, .{ .inputs = cases[9].inputs }, error.InputsMismatch, "");
}

test "action key: an input left out of an action that is not a run is refused, by the action's kind" {
    try expectRefused(cases[5].r, .{ .inputs = &.{null} }, error.InputLeftOut, "copy");
    try expectRefused(cases[9].r, .{ .inputs = &.{ in_a, null } }, error.InputLeftOut, "symlinked_dir");
}

test "action key: every allocation failing in turn gives OutOfMemory, and the key once none fails" {
    var index: usize = 0;
    const want = try keyOf(compile(&env_reversed), resolved);
    while (true) : (index += 1) {
        var arena = std.heap.ArenaAllocator.init(t.allocator);
        defer arena.deinit();
        var failing = t.FailingAllocator.init(arena.allocator(), .{ .fail_index = index });
        var refusal: action_key.Refusal = .{};
        const k = action_key.of(failing.allocator(), compile(&env_reversed), resolved, &refusal) catch |e| {
            try t.expectEqual(error.OutOfMemory, e);
            continue;
        };
        try t.expect(!failing.has_induced_failure);
        try expectSame(want, k.digest);
        break;
    }
}

test "action key: an npm_unpack's key changes with its name and its version, and an npm_tree's with a package's path, its input's sandbox path and digest, whether it is bundled, its bins' names and files, and the order of its packages (defect: a tree laid out differently under one key)" {
    const tree_base = cases[24].r;
    const before = try keyOf(tree_base, .{ .inputs = cases[24].inputs });
    // The same record, its inputs resolved elsewhere or to other bytes.
    var moved = in_a;
    moved.path = "pkg/moved.tgz";
    var digested = in_a;
    digested.digest = fill(9);
    var kind = in_a;
    kind.kind = .directory;
    for ([_]Input{ moved, digested, kind }) |x| try expectOther(before, try keyOf(tree_base, .{ .inputs = &.{ x, in_h } }));
    // A package's input is the path it was resolved to, not its place among the record's inputs.
    var swapped = tree_base;
    swapped.inputs = &.{ src_h, src_a };
    swapped.payload.npm_tree.packages = &.{ .{ .path = "node_modules/a", .input = 1 }, .{ .path = "node_modules/b", .input = 0 } };
    try expectSame(before, try keyOf(swapped, .{ .inputs = &.{ in_h, in_a } }));
}

test "action key: an npm_tree whose package names an input past the resolution's inputs is refused" {
    var r = cases[24].r;
    r.payload.npm_tree.packages = &.{.{ .path = "node_modules/a", .input = 2 }};
    try expectRefused(r, .{ .inputs = cases[24].inputs }, error.InputsMismatch, "");
    // A bundled package names none, and one left out of a run's resolution is refused by the kind.
    try expectRefused(cases[24].r, .{ .inputs = &.{ in_a, null } }, error.InputLeftOut, "npm_tree");
    try expectRefused(cases[21].r, .{ .inputs = &.{null} }, error.InputLeftOut, "npm_unpack");
}

test "action key: an npm_scripts's identifier is not in its key, and one whose node is left out of the resolution is refused" {
    const before = try keyOf(cases[42].r, .{ .inputs = cases[42].inputs });
    var renamed = cases[42].r;
    renamed.identifier = "scripts/elsewhere";
    try expectSame(before, try keyOf(renamed, .{ .inputs = cases[42].inputs }));
    try expectRefused(cases[42].r, .{ .inputs = &.{ in_a, null } }, error.InputLeftOut, "npm_scripts");
}

test "action key: an npm_tree's links are written after its packages only when it has one, so a tree with no link keeps its bytes and its key (defect: every tree's cached record lost to links, or a link left out of the key)" {
    var arena = std.heap.ArenaAllocator.init(t.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const plain = cases[34];
    const linked = cases[36];
    var refusal: action_key.Refusal = .{};
    const without = try action_key.encode(a, plain.r, .{ .inputs = plain.inputs }, &refusal);
    const with = try action_key.encode(a, linked.r, .{ .inputs = linked.inputs }, &refusal);
    try t.expectEqualSlices(u8, without, with[0..without.len]);
    try t.expectEqualSlices(u8, "\x01" ++ "\x0enode_modules/m\x0apackages/m", with[without.len..]);
}
