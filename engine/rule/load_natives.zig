//! Natives of every file that Buck2 registers for its `.bzl` files (app/buck2_interpreter_for_build/src/interpreter/globals.rs,
//! `register_load_natives`, at the commit attrs.zig names): each as Buck2 has it. All but `host_info` need no package (`globals`); `host_info`
//! is bound to the package's host (package.zig's `predeclared`), whose `machine` it reads.
//!
//! | native | what it gives |
//! |---|---|
//! | `sha1(val, /)`, `sha256(val, /)` | the digest of the string's bytes, as lower-case hexadecimal (functions/sha1.rs, sha256.rs) |
//! | `regex(regex, /, *, fancy=False)` | a compiled regular expression (engine/regex), a value of type `BuckRegex` (buck2_interpreter/src/types/regex.rs); a pattern it refuses fails the call with engine/regex's reason; `fancy`, a bool, is accepted and changes nothing: every pattern is read with the one syntax engine/regex has |
//! | `BuckRegex` | the type of those values, in a type annotation (`regex` names it too, as Buck2's `as_type`) |
//! | `regex_match(regex, str, /)` | whether the pattern matches anywhere in the string (functions/regex.rs) |
//! | `host_info()`, bound to the package | the struct Buck2 gives (functions/host_info.rs): `os` and `arch`, a struct of `is_<name>` flags each, the one of the machine its caller names true (`Machine`), `is_unknown` when it names none; `buck2 = True`; `xcode`, a struct of `version_string`, `major_version`, `minor_version`, `patch_version` and `build_number`, each `None` (the engine reads no Xcode) |
//! | `deprecation(category, message, /, *, owner, started, stack=True)` | `None`, and nothing printed (Buck2 logs it where no user sees it, functions/deprecation.rs); the call is refused, with Buck2's text, when `owner` is empty, `category` does not start with `starlark_` or is not lower snake case (`a-z` words joined by one `_`), or `started` is not a `YYYY-MM-DD` date |
//! | `warning(x, /)` | `None`; the message goes where `print` writes, after `warning: ` (Buck2 logs it) |
//! | `bxl` | the types of Buck2's `bxl` namespace (`bxl.Context`, `bxl.ConfiguredTargetNode`, ...), for annotations: no value is of one, as this engine runs no BXL script; the namespace's functions are not here |
//! | `get_path_without_materialization(artifact, ctx, /, *, abs=False)`, `get_paths_without_materialization(cmd_line, ctx, /, *, abs=False)` | names Buck2 registers for every file (buck2_bxl's `register_artifact_function`), so that a `.bzl` file a BXL script loads, and a build file loads too, resolves them; a call fails, needing a `bxl.Context`, which no value is here |
//!
//! A `BuckRegex` has Buck2's methods: `match(str)` (a match anywhere), `any_match(strs)`, `all_match(strs)` and `replace_all(str,
//! replacement)` (the `regex` crate's `replace_all`); `repr` is `regex("<pattern>")`, the pattern escaped as Rust's `{:?}` writes a
//! string. A text that engine/regex cannot judge as Rust does (a Unicode class on a text above ASCII) fails the call by name.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const eval = @import("starlark_eval");
const regex = @import("regex");
const spec = @import("spec.zig");
const Value = eval.value.Value;
const Args = eval.value.Args;
const Eval = eval.interp.Eval;
const Error = eval.interp.Error;

/// The natives, sorted by name.
pub const globals = [_]eval.value.Named{
    .{ .name = "BuckRegex", .value = .{ .builtin = &b_buck_regex } },
    .{ .name = "bxl", .value = .{ .structure = &bxl } },
    .{ .name = "deprecation", .value = .{ .builtin = &b_deprecation } },
    .{ .name = "get_path_without_materialization", .value = .{ .builtin = &b_get_path } },
    .{ .name = "get_paths_without_materialization", .value = .{ .builtin = &b_get_paths } },
    .{ .name = "regex", .value = .{ .builtin = &b_regex } },
    .{ .name = "regex_match", .value = .{ .builtin = &b_regex_match } },
    .{ .name = "sha1", .value = .{ .builtin = &b_sha1 } },
    .{ .name = "sha256", .value = .{ .builtin = &b_sha256 } },
    .{ .name = "warning", .value = .{ .builtin = &b_warning } },
};

const b_sha1: eval.value.Builtin = .{ .name = "sha1", .call = sha1Fn };
const b_sha256: eval.value.Builtin = .{ .name = "sha256", .call = sha256Fn };
const b_regex: eval.value.Builtin = .{ .name = "regex", .call = regexFn, .as_type = &regex_type };
const b_regex_match: eval.value.Builtin = .{ .name = "regex_match", .call = regexMatchFn };
const b_warning: eval.value.Builtin = .{ .name = "warning", .call = warningFn };
const b_deprecation: eval.value.Builtin = .{ .name = "deprecation", .call = deprecationFn };
const b_buck_regex: eval.value.Builtin = .{ .name = "BuckRegex", .call = callType, .as_type = &regex_type };

const regex_type: eval.types.Type = .{ .custom = &.{ .name = "BuckRegex", .id = 0, .matches = isRegex } };

fn isRegex(_: u64, v: Value) bool {
    return v == .host and v.host.kind == &regex_kind;
}

/// Calling a type is refused, as Buck2 refuses it.
fn callType(ev: *Eval, _: ?Value, _: Args) Error!Value {
    return ev.fail("Operation `call` not supported on type `type`", &.{});
}

// ---------------------------------------------------------------------------------------------------------------------------------
// sha1, sha256.

fn sha1Fn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const s = try oneString(ev, "sha1", "val", args);
    var d: [std.crypto.hash.Sha1.digest_length]u8 = undefined;
    std.crypto.hash.Sha1.hash(s, &d, .{});
    return .{ .string = try ev.arena.dupe(u8, &std.fmt.bytesToHex(d, .lower)) };
}

fn sha256Fn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const s = try oneString(ev, "sha256", "val", args);
    var d: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
    std.crypto.hash.sha2.Sha256.hash(s, &d, .{});
    return .{ .string = try ev.arena.dupe(u8, &std.fmt.bytesToHex(d, .lower)) };
}

/// The one positional string argument `param` of `func`.
fn oneString(ev: *Eval, func: []const u8, param: []const u8, args: Args) Error![]const u8 {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, func, args, &.{.{ .name = param, .required = true, .positional_only = true }}, &out);
    const v = out[0].?;
    if (v != .string) return spec.paramType(ev, param, "str", v);
    return v.string;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// host_info.

/// The machine `host_info()` describes: the one its caller names (engine/rule's `Options.machine`; the command line passes its own), each
/// part `unknown` when it names none, so that an evaluation depends on its inputs alone.
pub const Machine = struct {
    system: Os = .unknown,
    arch: Arch = .unknown,

    /// Buck2's operating systems, in its order.
    pub const Os = enum { linux, macos, windows, freebsd, unknown };
    /// Buck2's architectures, in its order; `armeb`, `mipsel` and `mipsel64` are never the machine's there.
    pub const Arch = enum { x86_64, aarch64, arm, riscv64, armeb, i386, mips, mips64, mipsel, mipsel64, powerpc, ppc64, unknown };
};

/// `host_info`, bound to the package's host (package.zig), whose `machine` it reads.
pub const b_host_info: eval.value.Builtin = .{ .name = "host_info", .call = hostInfoFn };

const xcode_names = [_][]const u8{ "version_string", "major_version", "minor_version", "patch_version", "build_number" };

fn hostInfoFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const described = @import("package.zig").Host.of(self).machine;
    var none: [0]?Value = .{};
    try eval.args.bind(ev, "host_info", args, &.{}, &none);
    const xcode_values = try ev.arena.alloc(Value, xcode_names.len);
    @memset(xcode_values, .none);
    const names = try ev.arena.dupe([]const u8, &.{ "os", "arch", "buck2", "xcode" });
    const values = try ev.arena.dupe(Value, &.{
        try flags(ev, Machine.Os, described.system),
        try flags(ev, Machine.Arch, described.arch),
        .{ .bool = true },
        try structure(ev, &xcode_names, xcode_values),
    });
    return structure(ev, names, values);
}

/// The struct of `is_<name>` flags of the enum `E`, in its order, the one of `which` true.
fn flags(ev: *Eval, comptime E: type, which: E) Error!Value {
    const fields = @typeInfo(E).@"enum".fields;
    const names = comptime blk: {
        var out: [fields.len][]const u8 = undefined;
        for (&out, fields) |*n, f| n.* = "is_" ++ f.name;
        break :blk out;
    };
    const values = try ev.arena.alloc(Value, fields.len);
    for (values, 0..) |*v, i| v.* = .{ .bool = i == @intFromEnum(which) };
    return structure(ev, &names, values);
}

fn structure(ev: *Eval, names: []const []const u8, values: []const Value) Error!Value {
    const st = try ev.arena.create(eval.value.Struct);
    st.* = .{ .names = names, .values = values };
    return .{ .structure = st };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// warning.

fn warningFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const x = try oneString(ev, "warning", "x", args);
    try ev.session.print(try std.fmt.allocPrint(ev.arena, "warning: {s}\n", .{x}));
    return .none;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// deprecation.

fn deprecationFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    const params = [_]eval.args.Param{
        .{ .name = "category", .required = true, .positional_only = true },
        .{ .name = "message", .required = true, .positional_only = true },
        .{ .name = "owner", .required = true, .named_only = true },
        .{ .name = "started", .required = true, .named_only = true },
        .{ .name = "stack", .named_only = true },
    };
    var out: [params.len]?Value = undefined;
    try eval.args.bind(ev, "deprecation", args, &params, &out);
    var text: [4][]const u8 = undefined;
    for (text[0..], params[0..4], out[0..4]) |*s, p, v| {
        if (v.? != .string) return spec.paramType(ev, p.name, "str", v.?);
        s.* = v.?.string;
    }
    if (out[4]) |v| if (v != .bool) return spec.paramType(ev, "stack", "bool", v);
    const category = text[0];
    if (text[2].len == 0) return ev.fail("`owner` must be the unixname of the person driving the removal", &.{});
    if (!std.mem.startsWith(u8, category, "starlark_"))
        return ev.fail("Deprecation category must start with `starlark_`, got: `{}`", &.{.{ .s = category }});
    if (!snakeCase(category)) return ev.fail("Invalid category, must be lower_snake_case, got `{}`", &.{.{ .s = category }});
    if (!isDay(text[3])) return ev.fail("Invalid deprecation start, must be a `YYYY-MM-DD` date, got `{}`", &.{.{ .s = text[3] }});
    return .none;
}

/// Buck2's `validate_logview_category`: `a-z` letters, each `_` after a letter, the last a letter.
fn snakeCase(s: []const u8) bool {
    var after_letter = false;
    for (s) |c| {
        if (std.ascii.isLower(c)) {
            after_letter = true;
        } else if (after_letter and c == '_') {
            after_letter = false;
        } else return false;
    }
    return after_letter;
}

/// Buck2's `validate_deprecation_start`: ten characters, `-` at 4 and 7, digits elsewhere.
fn isDay(s: []const u8) bool {
    if (s.len != 10) return false;
    for (s, 0..) |c, i| {
        const ok = if (i == 4 or i == 7) c == '-' else std.ascii.isDigit(c);
        if (!ok) return false;
    }
    return true;
}

// ---------------------------------------------------------------------------------------------------------------------------------
// regex.

/// A `BuckRegex`: the pattern as written and its program.
const Compiled = struct {
    pattern: []const u8,
    re: regex.Regex,
};

const regex_kind: eval.value.HostKind = .{ .name = "BuckRegex", .repr = writeRegex, .attr = regexAttr, .attr_names = regexAttrNames };

fn compiledOf(ptr: *const anyopaque) *const Compiled {
    return @ptrCast(@alignCast(ptr));
}

/// The pattern and the program of `v` when it is a `BuckRegex` (what `regex(...)` gives), or null: for the natives that take one where
/// they take a pattern string (engine/analysis's `cmd_args(replace_regex = ...)`).
pub fn regexOf(v: Value) ?struct { pattern: []const u8, re: regex.Regex } {
    if (!isRegex(0, v)) return null;
    const c = compiledOf(v.host.ptr);
    return .{ .pattern = c.pattern, .re = c.re };
}

fn writeRegex(ptr: *const anyopaque, w: *Writer, _: usize) Writer.Error!void {
    return writePattern(w, compiledOf(ptr).pattern);
}

/// `regex("<pattern>")`, the pattern written as Rust's `{:?}` writes a string: `"` and `\` escaped, and the control characters
/// (`\u{1}`), each character by one write.
pub fn writePattern(w: *Writer, pattern: []const u8) Writer.Error!void {
    try w.writeAll("regex(\"");
    for (pattern) |c| {
        var buf: [6]u8 = undefined;
        const piece: []const u8 = switch (c) {
            '"' => "\\\"",
            '\\' => "\\\\",
            '\n' => "\\n",
            '\r' => "\\r",
            '\t' => "\\t",
            0...8, 11, 12, 14...31, 127 => escaped(&buf, c),
            else => blk: {
                buf[0] = c;
                break :blk buf[0..1];
            },
        };
        try w.writeAll(piece);
    }
    try w.writeAll("\")");
}

/// `\u{<hex>}` of the control character `c`, in `buf`.
fn escaped(buf: *[6]u8, c: u8) []const u8 {
    const hex = "0123456789abcdef";
    buf[0..3].* = "\\u{".*;
    var n: usize = 3;
    if (c >= 16) {
        buf[n] = hex[c >> 4];
        n += 1;
    }
    buf[n] = hex[c & 15];
    buf[n + 1] = '}';
    return buf[0 .. n + 2];
}

/// The pattern compiled, or the call refused with engine/regex's reason.
fn compile(ev: *Eval, pattern: []const u8) Error!regex.Regex {
    var why: []const u8 = "";
    return regex.compile(ev.arena, pattern, &why) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidRegex => return ev.fail("regex `{}` is refused: {}", &.{ .{ .s = pattern }, .{ .s = why } }),
    };
}

fn regexFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "regex", args, &.{ .{ .name = "regex", .required = true, .positional_only = true }, .{ .name = "fancy", .named_only = true } }, &out);
    const pattern = out[0].?;
    if (pattern != .string) return spec.paramType(ev, "regex", "str", pattern);
    if (out[1]) |f| if (f != .bool) return spec.paramType(ev, "fancy", "bool", f);
    const c = try ev.arena.create(Compiled);
    c.* = .{ .pattern = pattern.string, .re = try compile(ev, pattern.string) };
    return .{ .host = .{ .kind = &regex_kind, .ptr = c } };
}

fn regexMatchFn(ev: *Eval, _: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "regex_match", args, &.{ .{ .name = "regex", .required = true, .positional_only = true }, .{ .name = "str", .required = true, .positional_only = true } }, &out);
    for (out, [_][]const u8{ "regex", "str" }) |v, p| if (v.? != .string) return spec.paramType(ev, p, "str", v.?);
    return .{ .bool = try isMatch(ev, try compile(ev, out[0].?.string), out[1].?.string) };
}

fn isMatch(ev: *Eval, re: regex.Regex, text: []const u8) Error!bool {
    return re.isMatch(ev.arena, text) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.UnicodeText => return ev.fail("regex: the text `{}` is not ASCII, and the pattern uses a Unicode class", &.{.{ .s = text }}),
    };
}

const method_names = [_][]const u8{ "all_match", "any_match", "match", "replace_all" };

fn regexAttrNames(_: *Eval, _: *const anyopaque) Error![]const []const u8 {
    return &method_names;
}

const methods = [_]eval.value.Builtin{
    .{ .name = "all_match", .call = allMatchFn },
    .{ .name = "any_match", .call = anyMatchFn },
    .{ .name = "match", .call = matchFn },
    .{ .name = "replace_all", .call = replaceAllFn },
};

fn regexAttr(ev: *Eval, ptr: *const anyopaque, name: []const u8) Error!?Value {
    for (&methods) |*m| {
        if (!std.mem.eql(u8, m.name, name)) continue;
        const b = try ev.arena.create(eval.value.Bound);
        b.* = .{ .receiver = .{ .host = .{ .kind = &regex_kind, .ptr = ptr } }, .method = m };
        return .{ .bound = b };
    }
    return null;
}

fn receiver(self: ?Value) *const Compiled {
    return compiledOf(self.?.host.ptr);
}

fn matchFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    const s = try oneString(ev, "match", "str", args);
    return .{ .bool = try isMatch(ev, receiver(self).re, s) };
}

fn anyMatchFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return .{ .bool = try matchAll(ev, self, args, "any_match", true) };
}

fn allMatchFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    return .{ .bool = try matchAll(ev, self, args, "all_match", false) };
}

/// Whether any (`any`) or every string of the one argument matches.
fn matchAll(ev: *Eval, self: ?Value, args: Args, func: []const u8, any: bool) Error!bool {
    var out: [1]?Value = undefined;
    try eval.args.bind(ev, func, args, &.{.{ .name = "strs", .required = true, .positional_only = true }}, &out);
    for (try eval.ops.items(ev, out[0].?, func)) |x| {
        if (x != .string) return spec.paramType(ev, "strs", "list[str]", out[0].?);
        if (try isMatch(ev, receiver(self).re, x.string) == any) return any;
    }
    return !any;
}

fn replaceAllFn(ev: *Eval, self: ?Value, args: Args) Error!Value {
    var out: [2]?Value = undefined;
    try eval.args.bind(ev, "replace_all", args, &.{ .{ .name = "str", .required = true, .positional_only = true }, .{ .name = "replacement", .required = true, .positional_only = true } }, &out);
    for (out, [_][]const u8{ "str", "replacement" }) |v, p| if (v.? != .string) return spec.paramType(ev, p, "str", v.?);
    const got = receiver(self).re.replaceAll(ev.arena, out[0].?.string, out[1].?.string) catch |e| switch (e) {
        error.OutOfMemory => return error.OutOfMemory,
        error.UnicodeText => return ev.fail("regex: the text `{}` is not ASCII, and the pattern uses a Unicode class", &.{.{ .s = out[0].?.string }}),
    };
    return .{ .string = got };
}

// ---------------------------------------------------------------------------------------------------------------------------------
// bxl.

/// The BXL types of Buck2's `bxl` namespace (buck2_bxl/src/bxl/starlark_defs/type_names.rs), each matching no value.
const bxl_type_names = [_][]const u8{ "ActionAttr", "ActionQueryNode", "Actions", "AnalysisResult", "AqueryContext", "AuditContext", "BuildResult", "BuiltArtifactsIterable", "CliArgs", "ConfiguredAttr", "ConfiguredTargetNode", "ConfiguredTargetSet", "Context", "CqueryContext", "EnsuredArtifact", "Error", "FailedArtifactsIterable", "FileNode", "Filesystem", "Lazy", "LazyAttrs", "LazyContext", "LazyCqueryContext", "LazyResolvedAttrs", "LazyUqueryContext", "OutputStream", "Result", "TargetUniverse", "UnconfiguredTargetNode", "UnconfiguredTargetSet", "UqueryContext" };

const bxl_builtins = blk: {
    var out: [bxl_type_names.len]eval.value.Builtin = undefined;
    for (&out, bxl_type_names, &bxl_types) |*b, n, *ty| b.* = .{ .name = n, .call = callType, .as_type = ty };
    break :blk out;
};

const bxl_types = blk: {
    var out: [bxl_type_names.len]eval.types.Type = undefined;
    for (&out, bxl_type_names) |*ty, n| ty.* = .{ .custom = &.{ .name = "bxl." ++ n, .id = 0, .matches = noValue } };
    break :blk out;
};

fn noValue(_: u64, _: Value) bool {
    return false;
}

const bxl_values = blk: {
    var out: [bxl_type_names.len]Value = undefined;
    for (&out, &bxl_builtins) |*v, *b| v.* = .{ .builtin = b };
    break :blk out;
};

var bxl: eval.value.Struct = .{ .names = &bxl_type_names, .values = &bxl_values, .kind = .namespace };

const b_get_path: eval.value.Builtin = .{ .name = "get_path_without_materialization", .call = bxlOnly("get_path_without_materialization") };
const b_get_paths: eval.value.Builtin = .{ .name = "get_paths_without_materialization", .call = bxlOnly("get_paths_without_materialization") };

/// The call of a BXL function named `name`, which needs a `bxl.Context`: no value is one here, so every call fails.
fn bxlOnly(comptime name: []const u8) *const fn (*Eval, ?Value, Args) Error!Value {
    return struct {
        fn call(ev: *Eval, _: ?Value, _: Args) Error!Value {
            return ev.fail("`{}()` needs a `bxl.Context`, and the build engine runs no BXL script", &.{.{ .s = name }});
        }
    }.call;
}
