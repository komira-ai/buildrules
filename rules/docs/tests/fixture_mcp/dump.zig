// SPDX-License-Identifier: Apache-2.0
//! The descriptor dump of the MCP fixture (BUCK, `descriptors`): stands in for a repository's dump binary (rules/docs/README.md,
//! "What a dump binary does"). It writes the FileDescriptorSet of proto/demo.proto, built by hand at compile time with the few lines of
//! protobuf encoding below, so the bytes are the same on every run and nothing is read from the machine.
//!
//! The set is what a compiler writes for proto/demo.proto with imports and source code info: the file (name, package, syntax), its four
//! messages, the service Greeter and its two methods; `Greet` carries the method option 50300 = 1 (`(buildrules.mcp.access) =
//! ACCESS_READ`, proto/buildrules/mcp/options.proto) and `Reset` carries none, as docs.toml leaves it out of the catalog by name. The
//! source code info holds the leading comment of each message, field, service and method (a method's is the description of its tool,
//! and every element has one, as the API pages require), and no other location.
//!
//! `run` is the program: `--out FILE` writes the set to FILE in a directory, and anything else is a usage error. dump_main.zig hands it
//! the arguments.

const std = @import("std");

/// The varint of `v`.
pub fn varint(comptime v: u64) []const u8 {
    comptime var out: []const u8 = "";
    comptime var x = v;
    inline while (x >= 0x80) : (x >>= 7) out = out ++ [_]u8{@as(u8, @truncate(x)) | 0x80};
    return out ++ [_]u8{@as(u8, @truncate(x))};
}

/// A varint field: the tag of `number` with wire type 0, then `v`.
pub fn int(comptime number: u64, comptime v: u64) []const u8 {
    return varint(number << 3) ++ varint(v);
}

/// A length-delimited field holding `bytes`: the tag of `number` with wire type 2, the length, the bytes.
pub fn str(comptime number: u64, comptime bytes: []const u8) []const u8 {
    return varint(number << 3 | 2) ++ varint(bytes.len) ++ bytes;
}

/// The concatenation of `parts`: a message's body.
pub fn cat(comptime parts: []const []const u8) []const u8 {
    comptime var out: []const u8 = "";
    inline for (parts) |p| out = out ++ p;
    return out;
}

/// A length-delimited field holding the concatenation of `parts`: a nested message.
pub fn msg(comptime number: u64, comptime parts: []const []const u8) []const u8 {
    return str(number, cat(parts));
}

/// The int32 values `vs` packed into one length-delimited field.
pub fn packed32(comptime number: u64, comptime vs: []const u64) []const u8 {
    comptime var body: []const u8 = "";
    inline for (vs) |v| body = body ++ varint(v);
    return str(number, body);
}

/// FieldDescriptorProto.Type TYPE_STRING and FieldDescriptorProto.Label LABEL_OPTIONAL.
const type_string = 9;
const label_optional = 1;

/// The extension number of `(buildrules.mcp.access)` in MethodOptions and its value ACCESS_READ.
const access_option = 50300;
const access_read = 1;

/// A string field `name` of number `number`, with the json_name a compiler writes.
fn stringField(comptime name: []const u8, comptime number: u64, comptime json: []const u8) []const u8 {
    return msg(2, &.{ str(1, name), int(3, number), int(4, label_optional), int(5, type_string), str(10, json) });
}

/// A message of the file, field 4 of it.
fn message(comptime name: []const u8, comptime fields: []const []const u8) []const u8 {
    return msg(4, &.{ str(1, name), cat(fields) });
}

/// A method of the service: its name, input and output types, and its options message when it has any.
fn method(comptime name: []const u8, comptime input: []const u8, comptime output: []const u8, comptime options: []const u8) []const u8 {
    return msg(2, &.{ str(1, name), str(2, input), str(3, output), options });
}

/// The comment of the element at `path`, `text` as a compiler records it (a leading space on each line and a newline at the end), with the
/// span of the element: its line, the column it starts at and the column it ends at, or for an element over several lines its first line,
/// its first column, its last line and the column after its last character.
fn comment(comptime path: []const u64, comptime span: []const u64, comptime text: []const u8) []const u8 {
    return msg(1, &.{ packed32(1, path), packed32(2, span), str(3, text) });
}

/// The bytes of the FileDescriptorSet of proto/demo.proto.
pub const set: []const u8 = msg(1, &.{
    // The file: name (the path under the include directory), package, and syntax.
    str(1, "demo.proto"),
    str(2, "demo.v1"),
    message("GreetRequest", &.{stringField("name", 1, "name")}),
    message("GreetReply", &.{stringField("greeting", 1, "greeting")}),
    message("ResetRequest", &.{}),
    message("ResetReply", &.{}),
    // The service Greeter: Greet is ACCESS_READ, Reset has no class (docs.toml excludes it by name).
    msg(6, &.{
        str(1, "Greeter"),
        method("Greet", ".demo.v1.GreetRequest", ".demo.v1.GreetReply", msg(4, &.{int(access_option, access_read)})),
        method("Reset", ".demo.v1.ResetRequest", ".demo.v1.ResetReply", ""),
    }),
    // The source code info: the leading comment of each message, field, service and method, in the order of the file.
    msg(9, &.{
        comment(&.{ 4, 0 }, &.{ 10, 0, 13, 1 }, " What to greet.\n"),
        comment(&.{ 4, 0, 2, 0 }, &.{ 12, 2, 18 }, " The name to greet.\n"),
        comment(&.{ 4, 1 }, &.{ 16, 0, 19, 1 }, " The greeting.\n"),
        comment(&.{ 4, 1, 2, 0 }, &.{ 18, 2, 22 }, " The words of the greeting.\n"),
        comment(&.{ 4, 2 }, &.{ 22, 0, 23 }, " Asks to forget the names greeted so far. It holds nothing.\n"),
        comment(&.{ 4, 3 }, &.{ 25, 0, 21 }, " The answer to a reset. It holds nothing.\n"),
        comment(&.{ 6, 0 }, &.{ 28, 0, 34, 1 }, " Greets by name, and forgets the names it greeted.\n"),
        comment(&.{ 6, 0, 2, 0 }, &.{ 30, 2, 47 }, " Greets the name it is given. Changes nothing.\n"),
        comment(&.{ 6, 0, 2, 1 }, &.{ 33, 2, 47 }, " Forgets every name greeted so far.\n"),
    }),
    str(12, "proto3"),
});

/// What `run` did.
pub const Outcome = union(enum) {
    /// The set is in the file.
    written,
    /// The arguments are not `--out FILE`.
    usage,
    /// The file could not be written.
    cannot_write: anyerror,
};

/// The program given `args` (the arguments after its own name): `--out FILE` writes `set` to FILE, relative to `dir`, replacing a file there.
pub fn run(args: []const []const u8, dir: std.fs.Dir) Outcome {
    if (args.len != 2 or !std.mem.eql(u8, args[0], "--out")) return .usage;
    dir.writeFile(.{ .sub_path = args[1], .data = set }) catch |e| return .{ .cannot_write = e };
    return .written;
}
