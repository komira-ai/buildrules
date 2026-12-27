//! The action key (`AKEY`, version 1): what an action does and what it reads, once its inputs are laid out, as canonical bytes, and
//! their SHA-256. The record of a run of the action is the object `ac/<key>` of the store (engine/store/ac_record.zig), so two runs of
//! one key give one record: a second build finds it and runs nothing. docs/action-cache.md says what is in the key, what is not and why.
//!
//! The key is made from an action's record (engine/actions/record.zig) after rendering, and what the job that runs the action knows
//! of its inputs (`Resolution`): where the sandbox puts each input and its digest, the digests of the tools, and the execution
//! platform's properties. The record's category and identifier are its display names and are not in the key, nor are the names of
//! the targets that made its inputs: an input is its sandbox path, its kind, its mode and its digest.
//!
//! The bytes:
//!
//!     "AKEY"  version u8 (1)  kind u8  argv strs  env map  input_count uvarint  input*  tool_count uvarint  digest*
//!     output_count uvarint  output*  platform map  payload
//!     input:   path str  kind u8 (1 file, 2 directory, 3 symlink)  mode u16 (big endian)  digest (32 bytes)
//!     output:  path str  type u8 (0 file or directory, 1 file, 2 directory)
//!     payload: run:                   no_outputs_cleanup bool
//!              write:                 content str  is_executable bool
//!              write_json:            content str
//!              write_macros_to_file:  strs        (the bytes of each output, in their order)
//!              copy:                  mode u8 (1 copy, 2 symlink)  executable opt(bool)
//!              symlinked_dir:         mode u8  executable opt(bool)  count uvarint  (path str  source str)*
//!                                     (each entry's path in the directory and the sandbox path of its input, in the record's order)
//!              download_file:         count uvarint  pin*  size opt(uvarint)  is_executable bool
//!              cas_artifact:          pin  size uvarint  is_executable bool
//!              npm_unpack:            name str  version str
//!              npm_tree:              count uvarint  (path str  source opt(str)  bin map)*  [count uvarint (path str  target str)*]
//!                                     (each package's path, the sandbox path of its input, none for a bundled one, and its bin, in
//!                                     the record's order; then, when it has one at least, each link to a workspace member, its path
//!                                     and the member's directory, in the record's order: a tree with no link has the bytes it had
//!                                     before links)
//!              npm_scripts:           path str  name str  version str
//!     pin:     kind u8 (1 sha1, 2 sha256, 3 sha512, 4 sha384)  digest str
//!     map: count uvarint, then each entry's key str and value str.  strs: count uvarint, then each str.
//!     str: length uvarint, then the bytes.  opt(x): 0, or 1 then x.  bool: 0 or 1.  Every varint in its shortest form.
//!
//! `argv` is a run's `exe` then its `arguments`; `env` is a run's environment, sorted by name. Both are empty for every other kind. The
//! inputs are sorted by path, the tools sorted and each given once, the platform's properties sorted by name; the outputs are in the
//! record's order, the order the analysis declared them in (a write's macro files are matched to their bytes by it). So one action
//! laid out one way has one key, whatever order its environment, inputs, tools and properties were handed in.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Sha256 = std.crypto.hash.sha2.Sha256;
const record = @import("actions").record;

pub const magic = "AKEY";
pub const version: u8 = 1;

/// A SHA-256.
pub const Digest = [Sha256.digest_length]u8;

/// What an input is where the sandbox puts it.
pub const InputKind = enum(u8) {
    file = 1,
    directory = 2,
    symlink = 3,
};

/// One input of an action as the sandbox lays it out.
pub const Input = struct {
    /// Below the sandbox's root, `/`-separated: not empty, not absolute, no name of it empty, `.` or `..`. A checkout's own directory
    /// is never in it, so two checkouts of one commit give one path.
    path: []const u8,
    kind: InputKind,
    /// Permission bits with setuid, setgid and sticky (a file's; a directory's, of its root).
    mode: u12,
    /// A file's: the SHA-256 of its bytes. A directory's: the digest of its folder record (engine/store/tstr.zig). A symlink's: the
    /// SHA-256 of its target's text.
    digest: Digest,
};

/// What the job that runs an action knows of it besides its record.
pub const Resolution = struct {
    /// One for each input of the record, in its order. Null for an input a run's dep file left out (docs/action-cache.md, "Dep
    /// files"): the key does not count it. Only a run's inputs can be left out.
    inputs: []const ?Input,
    /// The digests of the tools the action runs with, besides its inputs (a toolchain's tree): any order, a digest given twice is one.
    tools: []const Digest = &.{},
    /// The properties of the execution platform the action runs on, as its executor reports them: any order, each name once.
    platform: []const record.Pair = &.{},
};

/// Why an action has no key.
pub const Error = Allocator.Error || error{
    /// The resolution has not one input for each input of the record, or a symlinked directory's entry or an npm tree's package
    /// names an input the record does not have.
    InputsMismatch,
    /// An input's path that is empty, absolute, or has a name that is empty, `.` or `..`: `Refusal.name`.
    BadInputPath,
    /// Two inputs at one path: `Refusal.name`.
    InputPathTwice,
    /// A variable of a run's environment named twice: `Refusal.name`.
    EnvNameTwice,
    /// A property of the platform named twice: `Refusal.name`.
    PlatformNameTwice,
    /// An input left out (null) of an action that is not a run: `Refusal.name` is the action's kind.
    InputLeftOut,
};

/// What an `Error` refused: the path or the name, borrowed from what was handed in.
pub const Refusal = struct { name: []const u8 = "" };

/// The prefix of the object of a cache record.
pub const ac_prefix = "ac/";

/// The object a cache record is stored as: `ac/<64 lowercase hex>`.
pub const Path = [ac_prefix.len + 2 * Sha256.digest_length]u8;

/// An action key: the SHA-256 of the bytes `encode` gives.
pub const Key = struct {
    digest: Digest,

    /// The object the record that answers the key is stored as.
    pub fn path(k: Key) Path {
        var p: Path = undefined;
        @memcpy(p[0..ac_prefix.len], ac_prefix);
        p[ac_prefix.len..].* = std.fmt.bytesToHex(k.digest, .lower);
        return p;
    }
};

/// The key of the action `r` laid out as `res` says.
pub fn of(a: Allocator, r: record.Record, res: Resolution, refusal: *Refusal) Error!Key {
    const bytes = try encode(a, r, res, refusal);
    var d: Digest = undefined;
    Sha256.hash(bytes, &d, .{});
    return .{ .digest = d };
}

/// The canonical bytes of the action `r` laid out as `res` says, made in `a`.
pub fn encode(a: Allocator, r: record.Record, res: Resolution, refusal: *Refusal) Error![]u8 {
    if (res.inputs.len != r.inputs.len) return error.InputsMismatch;
    var inputs: std.ArrayList(Input) = .empty;
    for (res.inputs) |maybe| {
        const in = maybe orelse {
            if (r.payload != .run) {
                refusal.name = @tagName(r.payload);
                return error.InputLeftOut;
            }
            continue;
        };
        if (!relative(in.path)) {
            refusal.name = in.path;
            return error.BadInputPath;
        }
        try inputs.append(a, in);
    }
    std.mem.sort(Input, inputs.items, {}, struct {
        fn less(_: void, x: Input, y: Input) bool {
            return std.mem.lessThan(u8, x.path, y.path);
        }
    }.less);
    if (twice(Input, inputs.items, "path")) |p| {
        refusal.name = p;
        return error.InputPathTwice;
    }
    const tools = try a.dupe(Digest, res.tools);
    std.mem.sort(Digest, tools, {}, struct {
        fn less(_: void, x: Digest, y: Digest) bool {
            return std.mem.lessThan(u8, &x, &y);
        }
    }.less);
    var distinct: usize = 0;
    for (tools) |d| {
        if (distinct != 0 and std.mem.eql(u8, &tools[distinct - 1], &d)) continue;
        tools[distinct] = d;
        distinct += 1;
    }
    const platform = try sortedPairs(a, res.platform, refusal, error.PlatformNameTwice);
    const env: []const record.Pair = switch (r.payload) {
        .run => |x| try sortedPairs(a, x.env, refusal, error.EnvNameTwice),
        else => &.{},
    };
    switch (r.payload) {
        .symlinked_dir => |x| for (x.entries) |e| if (e.input >= res.inputs.len) return error.InputsMismatch,
        .npm_tree => |x| for (x.packages) |p| if (p.input) |i| if (i >= res.inputs.len) return error.InputsMismatch,
        else => {},
    }

    const s: Sorted = .{ .inputs = inputs.items, .tools = tools[0..distinct], .platform = platform, .env = env };
    var measure: Out = .{};
    emit(&measure, r, res, s);
    var w: Out = .{ .buf = try a.alloc(u8, measure.len) };
    emit(&w, r, res, s);
    return w.buf;
}

/// What `encode` sorted, for `emit`.
const Sorted = struct { inputs: []const Input, tools: []const Digest, platform: []const record.Pair, env: []const record.Pair };

/// Whether `p` is a path below a root: not empty, not absolute, and no name of it empty, `.` or `..`.
fn relative(p: []const u8) bool {
    if (p.len == 0) return false;
    var names = std.mem.splitScalar(u8, p, '/');
    while (names.next()) |n| {
        if (n.len == 0 or std.mem.eql(u8, n, ".") or std.mem.eql(u8, n, "..")) return false;
    }
    return true;
}

/// The `field` of the first of two neighbours of `xs` (sorted by it) that have the same one, or null.
fn twice(comptime T: type, xs: []const T, comptime field: []const u8) ?[]const u8 {
    for (xs[@min(1, xs.len)..], 0..) |x, i| {
        if (std.mem.eql(u8, @field(xs[i], field), @field(x, field))) return @field(x, field);
    }
    return null;
}

/// `pairs` sorted by key, made in `a`; `err` with the key in `refusal` when a key is there twice.
fn sortedPairs(a: Allocator, pairs: []const record.Pair, refusal: *Refusal, comptime err: Error) Error![]const record.Pair {
    const out = try a.dupe(record.Pair, pairs);
    std.mem.sort(record.Pair, out, {}, struct {
        fn less(_: void, x: record.Pair, y: record.Pair) bool {
            return std.mem.lessThan(u8, x.key, y.key);
        }
    }.less);
    if (twice(record.Pair, out, "key")) |k| {
        refusal.name = k;
        return err;
    }
    return out;
}

fn emit(w: *Out, r: record.Record, res: Resolution, s: Sorted) void {
    w.bytes(magic);
    w.byte(version);
    w.byte(@intFromEnum(r.kind()));
    switch (r.payload) {
        .run => |x| {
            w.uvarint(x.exe.len + x.arguments.len);
            for (x.exe) |arg| w.str(arg);
            for (x.arguments) |arg| w.str(arg);
        },
        else => w.uvarint(0),
    }
    w.map(s.env);
    w.uvarint(s.inputs.len);
    for (s.inputs) |in| {
        w.str(in.path);
        w.byte(@intFromEnum(in.kind));
        w.byte(@intCast(in.mode >> 8));
        w.byte(@truncate(in.mode));
        w.bytes(&in.digest);
    }
    w.uvarint(s.tools.len);
    for (s.tools) |d| w.bytes(&d);
    w.uvarint(r.outputs.len);
    for (r.outputs) |o| {
        w.str(o.path);
        w.byte(@intFromEnum(o.type));
    }
    w.map(s.platform);
    switch (r.payload) {
        .run => |x| w.boolean(x.no_outputs_cleanup),
        .write => |x| {
            w.str(x.content);
            w.boolean(x.is_executable);
        },
        .write_json => |x| w.str(x.content),
        .write_macros_to_file => |x| {
            w.uvarint(x.contents.len);
            for (x.contents) |c| w.str(c);
        },
        .copy => |x| {
            w.byte(@intFromEnum(x.mode));
            w.optBool(x.executable);
        },
        .symlinked_dir => |x| {
            w.byte(@intFromEnum(x.mode));
            w.optBool(x.executable);
            w.uvarint(x.entries.len);
            for (x.entries) |e| {
                w.str(e.path);
                // Not a run: `encode` refused an input left out.
                w.str(res.inputs[e.input].?.path);
            }
        },
        .download_file => |x| {
            w.uvarint(x.pins.len);
            for (x.pins) |p| w.pin(p);
            w.boolean(x.size != null);
            if (x.size) |n| w.uvarint(n);
            w.boolean(x.is_executable);
        },
        .cas_artifact => |x| {
            w.pin(x.pin);
            w.uvarint(x.size);
            w.boolean(x.is_executable);
        },
        .npm_unpack => |x| {
            w.str(x.name);
            w.str(x.version);
        },
        .npm_tree => |x| {
            w.uvarint(x.packages.len);
            for (x.packages) |p| {
                w.str(p.path);
                w.boolean(p.input != null);
                // Not a run: `encode` refused an input left out.
                if (p.input) |i| w.str(res.inputs[i].?.path);
                w.map(p.bin);
            }
            if (x.links.len != 0) {
                w.uvarint(x.links.len);
                for (x.links) |l| {
                    w.str(l.path);
                    w.str(l.target);
                }
            }
        },
        .npm_scripts => |x| {
            w.str(x.path);
            w.str(x.name);
            w.str(x.version);
        },
    }
}

/// Where `emit` writes: `buf`, or, while it is empty, nowhere (the length is measured).
const Out = struct {
    buf: []u8 = &.{},
    len: usize = 0,

    fn byte(w: *Out, b: u8) void {
        w.bytes(&.{b});
    }

    fn bytes(w: *Out, s: []const u8) void {
        if (w.buf.len != 0) @memcpy(w.buf[w.len..][0..s.len], s);
        w.len += s.len;
    }

    fn boolean(w: *Out, b: bool) void {
        w.byte(@intFromBool(b));
    }

    fn optBool(w: *Out, b: ?bool) void {
        w.boolean(b != null);
        if (b) |x| w.boolean(x);
    }

    fn uvarint(w: *Out, n: u64) void {
        var x = n;
        while (x >= 0x80) : (x >>= 7) w.byte(@as(u8, @truncate(x)) | 0x80);
        w.byte(@truncate(x));
    }

    fn str(w: *Out, s: []const u8) void {
        w.uvarint(s.len);
        w.bytes(s);
    }

    fn map(w: *Out, xs: []const record.Pair) void {
        w.uvarint(xs.len);
        for (xs) |x| {
            w.str(x.key);
            w.str(x.value);
        }
    }

    fn pin(w: *Out, p: record.Pin) void {
        w.byte(@intFromEnum(p.kind));
        w.str(p.digest);
    }
};
