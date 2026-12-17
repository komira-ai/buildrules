//! The action record (`TACT`, version 1): one action an analysis registered, as data and as canonical bytes. A record names what the
//! action reads (its inputs), what it writes (its outputs) and what it does (its payload, one shape for each kind of action), and holds
//! nothing of the evaluator: no Starlark value, no pointer into an analysis. Its bytes are what the action key hashes and what the store
//! keeps.
//!
//! The kinds, each with Buck2's category and identifier (app/buck2_action_impl/src/actions/impls at the commit analysis.zig names):
//!
//! | kind | category | identifier | inputs | outputs | payload |
//! |---|---|---|---|---|---|
//! | `write` | `write` | the output's declared path | none | the file | the bytes, whether the file is executable, whether its paths are absolute, the macro files it names (`allow_args`) |
//! | `write_json` | `write_json` | the output's declared path | none | the file | the bytes, `pretty`, `absolute` |
//! | `write_macros_to_file` | `write_macros_to_file` | the short path of the write's output | none | one file per macro | the bytes of each file |
//! | `copy` | `copy` | the output's declared path | the source | the copy | copy or symlink, and the executable bit's override |
//! | `symlinked_dir` | `symlinked_dir` | the output's declared path | each entry's artifact, once | the directory | copy or symlink, the override, and each entry: its path in the directory and its input |
//! | `download_file` | `download_file` | the output's declared path | none | the file | the URL, each pin given, the size when given, whether the file is executable |
//! | `cas_artifact` | `cas_artifact` | the output's declared path | none | the file | the blob's pin (its SHA-256), its size, whether the file is executable |
//!
//! A write's bytes are rendered when the analysis is done (registry.zig), so a record holds them and reads no input: a path is all a
//! write needs of an artifact, and a path is known without the artifact being built (analysis/docs/output-paths.md).
//!
//! **Pins.** A download is pinned by one hash or more: the bytes fetched from its URL must have each. A `cas_artifact` is a blob of the
//! store, read by its SHA-256 and size, with no URL. A pin is written `<kind>:<hex>` (`Pin`): the kind `sha1`, `sha256` or `sha512`, a
//! colon, and the digest in lowercase hexadecimal, as long as the kind's digest. A download's pins are in the order of their kinds, one
//! of each kind at most; the last is the strongest.
//!
//! The bytes:
//!
//!     "TACT"  version u8 (1)  kind u8  category str  identifier opt(str)  input_count uvarint  input*  output_count uvarint  output*
//!     payload
//!     input:   base u8 (1 source, 2 output)
//!              source: cell str  path str                          (the path below the cell)
//!              output: owner str  action uvarint  path str         (the configured target that declared it, the index of the
//!                                                                  action that produces it in that target's analysis, its path
//!                                                                  below the project's root)
//!              tree opt(str)                                       (the directory output it is, or is below: its path below the
//!                                                                  project's root)
//!     output:  path str  type u8 (0 file or directory, 1 file, 2 directory)  content_based bool
//!     payload: write:                 content str  is_executable bool  absolute bool  macro_files opt(count uvarint  str*)
//!              write_json:            content str  pretty bool  absolute bool
//!              write_macros_to_file:  count uvarint  str*         (as many as there are outputs, in their order)
//!              copy:                  mode u8 (1 copy, 2 symlink)  executable opt(bool)
//!              symlinked_dir:         mode u8  executable opt(bool)  count uvarint  entry*
//!              entry:                 path str  input uvarint     (an index into the inputs)
//!              download_file:         url str  count uvarint  pin*  size opt(uvarint)  is_executable bool
//!              cas_artifact:          pin  size uvarint  is_executable bool
//!     pin: str, the text `<kind>:<hex>`.
//!     str: length uvarint, then the bytes.  opt(x): 0, or 1 then x.  bool: 0 or 1.
//!
//! Every varint is in its shortest form, every byte that holds a choice holds one of its values, every pin is in its form (above), and
//! the counts agree with the kind (one output for each kind but `write_macros_to_file`, which has as many as its contents; one input for
//! `copy`; none for the writes and the reads of a download or a blob; an entry's input among the inputs; one pin at least for a
//! download, of increasing kinds; a SHA-256 for a blob), so one record has one encoding. `decode` refuses whatever is not that form;
//! `encode` refuses a record whose counts or pins do not agree with its kind, so every record it writes is one `decode` reads back equal.

const std = @import("std");
const Allocator = std.mem.Allocator;

pub const magic = "TACT";
pub const version: u8 = 1;

/// The kind of an action, as its record's kind byte holds it.
pub const Kind = enum(u8) {
    write = 1,
    write_json = 2,
    write_macros_to_file = 3,
    copy = 4,
    symlinked_dir = 5,
    download_file = 6,
    cas_artifact = 7,
};

/// Whether an output is a file, a directory, or either (Buck2's `OutputType`).
pub const OutputType = enum(u8) {
    file_or_directory = 0,
    file = 1,
    directory = 2,
};

/// How a copy lays out its source (Buck2's `CopyMode`).
pub const Mode = enum(u8) {
    copy = 1,
    symlink = 2,
};

/// An artifact an action reads.
pub const Input = struct {
    base: Base,
    /// The directory output the artifact is, or is below: its path below the project's root, the edge to the tree the executor reads
    /// the artifact from (the directory's `Output.tree`, analysis/artifact.zig). Null for a source and for a file output.
    tree: ?[]const u8 = null,
};

pub const Base = union(enum) {
    /// A file or directory of a cell: the cell and the path below it.
    source: struct { cell: []const u8, path: []const u8 },
    /// An output of an action: the configured target that declared it (its text, `cell//pkg:name (cfg)`), the index of the action that
    /// produces it among that target's actions, and its path below the project's root (out_path.zig, `output`), projection included.
    output: struct { owner: []const u8, action: u32, path: []const u8 },
};

/// A file or directory an action writes.
pub const Output = struct {
    /// Below the project's root (out_path.zig, `output`).
    path: []const u8,
    type: OutputType,
    /// What `has_content_based_path` said when it was declared; its path does not depend on it.
    content_based: bool,
};

pub const Write = struct {
    content: []const u8,
    is_executable: bool = false,
    absolute: bool = false,
    /// With `allow_args = True`: the files the write's macros were written to (their paths below the project's root), in order.
    macro_files: ?[]const []const u8 = null,
};

pub const WriteJson = struct {
    content: []const u8,
    pretty: bool = false,
    absolute: bool = false,
};

pub const WriteMacros = struct {
    /// The bytes of each output, in their order.
    contents: []const []const u8,
};

pub const Copy = struct {
    mode: Mode,
    /// Sets (true) or clears (false) the copy's executable bit; null keeps the source's. `symlink_file` gives null.
    executable: ?bool = null,
};

pub const Entry = struct {
    /// Below the directory.
    path: []const u8,
    /// Its index among the record's inputs.
    input: u32,
};

pub const Dir = struct {
    mode: Mode,
    executable: ?bool = null,
    /// In the order the directory is laid out in: a later copy over an earlier one wins.
    entries: []const Entry,
};

/// The kind of a hash, in increasing strength.
pub const HashKind = enum(u8) {
    sha1 = 1,
    sha256 = 2,
    sha512 = 3,

    /// The length of its digest, in bytes.
    pub fn size(k: HashKind) usize {
        return switch (k) {
            .sha1 => 20,
            .sha256 => 32,
            .sha512 => 64,
        };
    }
};

/// A hash the bytes of a download or a blob must have (see the file comment).
pub const Pin = struct {
    kind: HashKind,
    /// The digest's bytes, `kind.size()` of them.
    digest: []const u8,

    /// Whether the digest is as long as its kind's.
    pub fn valid(p: Pin) bool {
        return p.digest.len == p.kind.size();
    }

    /// The pin's text, `<kind>:<hex>`, the hexadecimal in lowercase.
    pub fn format(p: Pin, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{s}:", .{@tagName(p.kind)});
        for (p.digest) |b| try w.print("{x:0>2}", .{b});
    }

    /// The pin the text `s` is, its digest made in `a`; null when `s` is not a pin's text: a kind, a colon, and as many lowercase
    /// hexadecimal digits as the kind's digest has.
    pub fn parse(a: Allocator, s: []const u8) Allocator.Error!?Pin {
        const colon = std.mem.indexOfScalar(u8, s, ':') orelse return null;
        const k = std.meta.stringToEnum(HashKind, s[0..colon]) orelse return null;
        const hex = s[colon + 1 ..];
        if (hex.len != 2 * k.size()) return null;
        const digest = try a.alloc(u8, k.size());
        for (digest, 0..) |*b, i| {
            const hi = lowerHex(hex[2 * i]) orelse return null;
            const lo = lowerHex(hex[2 * i + 1]) orelse return null;
            b.* = hi << 4 | lo;
        }
        return .{ .kind = k, .digest = digest };
    }
};

/// The value of the lowercase hexadecimal digit `c`, or null.
fn lowerHex(c: u8) ?u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        else => null,
    };
}

pub const Download = struct {
    url: []const u8,
    /// One of each kind given at most, in the order of their kinds; one at least. The fetched bytes must have each.
    pins: []const Pin,
    /// The length of the file in bytes, when it was given.
    size: ?u64 = null,
    is_executable: bool = false,
};

pub const CasArtifact = struct {
    /// A SHA-256.
    pin: Pin,
    /// The length of the blob in bytes.
    size: u64,
    is_executable: bool = false,
};

pub const Payload = union(Kind) {
    write: Write,
    write_json: WriteJson,
    write_macros_to_file: WriteMacros,
    copy: Copy,
    symlinked_dir: Dir,
    download_file: Download,
    cas_artifact: CasArtifact,
};

/// One action.
pub const Record = struct {
    category: []const u8,
    identifier: ?[]const u8,
    inputs: []const Input,
    outputs: []const Output,
    payload: Payload,

    pub fn kind(r: Record) Kind {
        return r.payload;
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Names.

/// The names of the actions of one analysis seen so far, in the order they were registered (Buck2's `ActionsRegistry::finalize`, at the
/// commit analysis.zig names, which checks each action as it registers it).
pub const Names = struct {
    seen: std.StringHashMapUnmanaged(std.StringHashMapUnmanaged(void)) = .empty,

    /// Adds the name of `r`, or gives Buck2's refusal of it, made in `a`: an action with an identifier is refused when an earlier one of
    /// its category had that identifier (``Action category `<category>` contains duplicate identifier `<identifier>`;
    /// category-identifier pairs must be unique within a rule``); one without an identifier is refused when an earlier one had its
    /// category, with or without an identifier (``Analysis produced multiple actions with category `<category>` and at least one of
    /// them had no identifier. Add an identifier to these actions to disambiguate them``). An action with an identifier after one
    /// without, of one category, passes, as it does in Buck2.
    pub fn add(n: *Names, a: Allocator, r: Record) Allocator.Error!?[]const u8 {
        const ids = try n.seen.getOrPut(a, r.category);
        const id = r.identifier orelse {
            if (ids.found_existing) {
                return try std.fmt.allocPrint(a, "Analysis produced multiple actions with category `{s}` and at least one of them had no identifier. Add an identifier to these actions to disambiguate them", .{r.category});
            }
            ids.value_ptr.* = .empty;
            return null;
        };
        if (!ids.found_existing) ids.value_ptr.* = .empty;
        if ((try ids.value_ptr.getOrPut(a, id)).found_existing) {
            return try std.fmt.allocPrint(a, "Action category `{s}` contains duplicate identifier `{s}`; category-identifier pairs must be unique within a rule", .{ r.category, id });
        }
        return null;
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Writing.

/// Why a record cannot be written: its counts do not agree with its kind (see the file comment).
pub const EncodeError = Allocator.Error || error{Inconsistent};

/// The canonical bytes of `r`, made in `a`.
pub fn encode(a: Allocator, r: Record) EncodeError![]u8 {
    if (!consistent(r)) return error.Inconsistent;
    // Measured, then written into a buffer of that length.
    var measure: Out = .{};
    emit(&measure, r);
    var w: Out = .{ .buf = try a.alloc(u8, measure.len) };
    emit(&w, r);
    return w.buf;
}

fn emit(w: *Out, r: Record) void {
    w.bytes(magic);
    w.byte(version);
    w.byte(@intFromEnum(r.kind()));
    w.str(r.category);
    w.optStr(r.identifier);
    w.uvarint(r.inputs.len);
    for (r.inputs) |in| {
        switch (in.base) {
            .source => |s| {
                w.byte(1);
                w.str(s.cell);
                w.str(s.path);
            },
            .output => |o| {
                w.byte(2);
                w.str(o.owner);
                w.uvarint(o.action);
                w.str(o.path);
            },
        }
        w.optStr(in.tree);
    }
    w.uvarint(r.outputs.len);
    for (r.outputs) |o| {
        w.str(o.path);
        w.byte(@intFromEnum(o.type));
        w.boolean(o.content_based);
    }
    switch (r.payload) {
        .write => |x| {
            w.str(x.content);
            w.boolean(x.is_executable);
            w.boolean(x.absolute);
            w.boolean(x.macro_files != null);
            if (x.macro_files) |files| w.strs(files);
        },
        .write_json => |x| {
            w.str(x.content);
            w.boolean(x.pretty);
            w.boolean(x.absolute);
        },
        .write_macros_to_file => |x| w.strs(x.contents),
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
                w.uvarint(e.input);
            }
        },
        .download_file => |x| {
            w.str(x.url);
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
    }
}

/// Whether the counts and the pins of `r` agree with its kind (see the file comment).
fn consistent(r: Record) bool {
    const outputs: usize = switch (r.payload) {
        .write_macros_to_file => |x| x.contents.len,
        else => 1,
    };
    if (r.outputs.len != outputs) return false;
    return switch (r.payload) {
        .write, .write_json, .write_macros_to_file => r.inputs.len == 0,
        .copy => r.inputs.len == 1,
        .symlinked_dir => |x| for (x.entries) |e| {
            if (e.input >= r.inputs.len) break false;
        } else true,
        .download_file => |x| r.inputs.len == 0 and increasing(x.pins),
        .cas_artifact => |x| r.inputs.len == 0 and x.pin.kind == .sha256 and x.pin.valid(),
    };
}

/// Whether `pins` are one at least, each valid, of increasing kinds.
fn increasing(pins: []const Pin) bool {
    if (pins.len == 0) return false;
    for (pins, 0..) |p, i| {
        if (!p.valid()) return false;
        if (i != 0 and @intFromEnum(pins[i - 1].kind) >= @intFromEnum(p.kind)) return false;
    }
    return true;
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

    fn uvarint(w: *Out, n: u64) void {
        var x = n;
        while (x >= 0x80) : (x >>= 7) w.byte(@as(u8, @truncate(x)) | 0x80);
        w.byte(@truncate(x));
    }

    fn str(w: *Out, s: []const u8) void {
        w.uvarint(s.len);
        w.bytes(s);
    }

    fn strs(w: *Out, xs: []const []const u8) void {
        w.uvarint(xs.len);
        for (xs) |x| w.str(x);
    }

    fn optStr(w: *Out, s: ?[]const u8) void {
        w.boolean(s != null);
        if (s) |x| w.str(x);
    }

    fn optBool(w: *Out, b: ?bool) void {
        w.boolean(b != null);
        if (b) |x| w.boolean(x);
    }

    /// The text of `p` as a str.
    fn pin(w: *Out, p: Pin) void {
        const name = @tagName(p.kind);
        w.uvarint(name.len + 1 + 2 * p.digest.len);
        w.bytes(name);
        w.byte(':');
        for (p.digest) |b| w.bytes(&std.fmt.bytesToHex([1]u8{b}, .lower));
    }
};

// ---------------------------------------------------------------------------------------------------------------------------------
// Reading.

/// Why bytes are not a record.
pub const DecodeError = Allocator.Error || error{
    /// The bytes do not begin with `TACT`.
    BadMagic,
    /// A version other than 1.
    UnsupportedVersion,
    /// The bytes end inside a field.
    Truncated,
    /// Bytes after the payload.
    TrailingBytes,
    /// A varint with a last byte of zero after the first: not in its shortest form.
    NonMinimalVarint,
    /// A varint that does not fit in 64 bits, or a count or an index that does not fit its field.
    VarintOverflow,
    /// A kind, an input's base, an output's type or a mode that is none of its values.
    UnknownValue,
    /// A bool or an option's byte other than 0 and 1.
    BadFlag,
    /// Counts or pins that do not agree with the kind.
    Inconsistent,
    /// A pin's text that is not in its form (`Pin.parse`).
    BadPin,
};

/// The record `bytes` hold, its strings borrowed from `bytes` and its lists made in `a`.
pub fn decode(a: Allocator, bytes: []const u8) DecodeError!Record {
    var r: In = .{ .bytes = bytes };
    if (!std.mem.eql(u8, try r.take(magic.len), magic)) return error.BadMagic;
    if (try r.byte() != version) return error.UnsupportedVersion;
    const k = try r.choice(Kind);
    const category = try r.str();
    const identifier = try r.optStr();
    const inputs = try a.alloc(Input, try r.count());
    for (inputs) |*in| {
        const base: Base = switch (try r.byte()) {
            1 => .{ .source = .{ .cell = try r.str(), .path = try r.str() } },
            2 => .{ .output = .{ .owner = try r.str(), .action = try r.int(u32), .path = try r.str() } },
            else => return error.UnknownValue,
        };
        in.* = .{ .base = base, .tree = try r.optStr() };
    }
    const outputs = try a.alloc(Output, try r.count());
    for (outputs) |*o| o.* = .{ .path = try r.str(), .type = try r.choice(OutputType), .content_based = try r.boolean() };
    const payload: Payload = switch (k) {
        .write => .{ .write = .{
            .content = try r.str(),
            .is_executable = try r.boolean(),
            .absolute = try r.boolean(),
            .macro_files = if (try r.boolean()) try r.strs(a) else null,
        } },
        .write_json => .{ .write_json = .{ .content = try r.str(), .pretty = try r.boolean(), .absolute = try r.boolean() } },
        .write_macros_to_file => .{ .write_macros_to_file = .{ .contents = try r.strs(a) } },
        .copy => .{ .copy = .{ .mode = try r.choice(Mode), .executable = try r.optBool() } },
        .symlinked_dir => blk: {
            const mode = try r.choice(Mode);
            const executable = try r.optBool();
            const entries = try a.alloc(Entry, try r.count());
            for (entries) |*e| e.* = .{ .path = try r.str(), .input = try r.int(u32) };
            break :blk .{ .symlinked_dir = .{ .mode = mode, .executable = executable, .entries = entries } };
        },
        .download_file => blk: {
            const url = try r.str();
            const pins = try a.alloc(Pin, try r.count());
            for (pins) |*p| p.* = try r.pin(a);
            const size = if (try r.boolean()) try r.uvarint() else null;
            break :blk .{ .download_file = .{ .url = url, .pins = pins, .size = size, .is_executable = try r.boolean() } };
        },
        .cas_artifact => .{ .cas_artifact = .{ .pin = try r.pin(a), .size = try r.uvarint(), .is_executable = try r.boolean() } },
    };
    if (r.at != bytes.len) return error.TrailingBytes;
    const rec: Record = .{ .category = category, .identifier = identifier, .inputs = inputs, .outputs = outputs, .payload = payload };
    if (!consistent(rec)) return error.Inconsistent;
    return rec;
}

const In = struct {
    bytes: []const u8,
    at: usize = 0,

    fn take(r: *In, n: u64) DecodeError![]const u8 {
        if (n > r.bytes.len - r.at) return error.Truncated;
        const s = r.bytes[r.at..][0..@intCast(n)];
        r.at += @intCast(n);
        return s;
    }

    fn byte(r: *In) DecodeError!u8 {
        return (try r.take(1))[0];
    }

    fn boolean(r: *In) DecodeError!bool {
        return switch (try r.byte()) {
            0 => false,
            1 => true,
            else => error.BadFlag,
        };
    }

    fn choice(r: *In, comptime E: type) DecodeError!E {
        return std.enums.fromInt(E, try r.byte()) orelse error.UnknownValue;
    }

    fn uvarint(r: *In) DecodeError!u64 {
        var n: u64 = 0;
        var shift: u7 = 0;
        while (true) : (shift += 7) {
            const b = try r.byte();
            if (shift == 63 and b > 1) return error.VarintOverflow;
            n |= @as(u64, b & 0x7f) << @intCast(shift);
            if (b & 0x80 == 0) {
                if (b == 0 and shift != 0) return error.NonMinimalVarint;
                return n;
            }
        }
    }

    fn int(r: *In, comptime T: type) DecodeError!T {
        return std.math.cast(T, try r.uvarint()) orelse error.VarintOverflow;
    }

    /// A count of elements, each at least one byte long: more than the bytes left is truncated before anything is allocated for them.
    fn count(r: *In) DecodeError!usize {
        const n = try r.uvarint();
        if (n > r.bytes.len - r.at) return error.Truncated;
        return @intCast(n);
    }

    fn str(r: *In) DecodeError![]const u8 {
        return r.take(try r.uvarint());
    }

    fn strs(r: *In, a: Allocator) DecodeError![]const []const u8 {
        const xs = try a.alloc([]const u8, try r.count());
        for (xs) |*x| x.* = try r.str();
        return xs;
    }

    fn optStr(r: *In) DecodeError!?[]const u8 {
        return if (try r.boolean()) try r.str() else null;
    }

    fn optBool(r: *In) DecodeError!?bool {
        return if (try r.boolean()) try r.boolean() else null;
    }

    /// A pin, its digest made in `a`.
    fn pin(r: *In, a: Allocator) DecodeError!Pin {
        return try Pin.parse(a, try r.str()) orelse error.BadPin;
    }
};
