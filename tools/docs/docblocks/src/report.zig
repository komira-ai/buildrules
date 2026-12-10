//! The refusal report of docblocks: the JSON file a verb writes and the lines it prints.
//!
//!     {"refusals":[{"file":"docs/a.md","line":3,"code":"stale","message":"..."},...]}
//!
//! The report of `links` has a second array after the first, `listed`: rows of the same keys that are not refusals (the external links,
//! listed and not fetched), in the same order (`renderListed`):
//!
//!     {"refusals":[...],"listed":[{"file":"docs/a.md","line":9,"code":"link-external-listed","message":"https://..."}]}
//!
//! One line, then a newline. The refusals are in the order `before` gives (file, then line, then code, then message, each byte-wise), never
//! the order they were found in; the keys are in the order above; a file is named relative to the repository, and a report that would name
//! one by an absolute path is not written (`error.AbsolutePath`; only `file` is checked, a message is the caller's text). Every string must be
//! valid UTF-8, as JSON is, or the report is not written (`error.InvalidUtf8`). Nothing else is in it: no time, no path prefix, no order of a hash map, so
//! the same refusals give the same bytes on every machine.
//!
//! The text is measured, then written into one buffer of that size (`Sink`), so rendering allocates once and has no error past that.

const std = @import("std");
const Allocator = std.mem.Allocator;

/// One refusal: what a check refused, and where.
pub const Refusal = struct {
    /// The file, relative to the repository.
    file: []const u8,
    /// Its line, from 1.
    line: u32,
    /// A short fixed name of the rule (a word, or words joined by `-`).
    code: []const u8,
    /// What is wrong, for a person to read.
    message: []const u8,
};

pub const RenderError = error{ AbsolutePath, InvalidUtf8 } || Allocator.Error;

/// The order of a report: by file, then line, then code, then message.
pub fn before(_: void, a: Refusal, b: Refusal) bool {
    switch (std.mem.order(u8, a.file, b.file)) {
        .lt => return true,
        .gt => return false,
        .eq => {},
    }
    if (a.line != b.line) return a.line < b.line;
    switch (std.mem.order(u8, a.code, b.code)) {
        .lt => return true,
        .gt => return false,
        .eq => {},
    }
    return std.mem.order(u8, a.message, b.message) == .lt;
}

/// The exit status of a verb that wrote `refusals`: 1 when there is one, else 0.
pub fn exitCode(refusals: []const Refusal) u8 {
    return if (refusals.len == 0) 0 else 1;
}

/// Counts the bytes put (no buffer), or copies them into `buf`, which `render` sized by counting first.
pub const Sink = struct {
    buf: ?[]u8,
    n: usize = 0,

    pub fn put(self: *Sink, bytes: []const u8) void {
        if (self.buf) |b| @memcpy(b[self.n..][0..bytes.len], bytes);
        self.n += bytes.len;
    }
};

pub fn number(s: *Sink, n: u32) void {
    var digits: [10]u8 = undefined;
    var i: usize = digits.len;
    var v = n;
    while (true) {
        i -= 1;
        digits[i] = '0' + @as(u8, @truncate(v % 10));
        v /= 10;
        if (v == 0) break;
    }
    s.put(digits[i..]);
}

const hex = "0123456789abcdef";

/// `value` as a JSON string: `"` and `\` escaped, a newline as `\n`, any other control byte as `\u00XX`; every other byte as it is (render checked it is UTF-8).
pub fn string(s: *Sink, value: []const u8) void {
    s.put("\"");
    for (value) |c| {
        switch (c) {
            '"' => s.put("\\\""),
            '\\' => s.put("\\\\"),
            '\n' => s.put("\\n"),
            0...0x09, 0x0b...0x1f => {
                const escaped = [6]u8{ '\\', 'u', '0', '0', hex[c >> 4], hex[c & 0xf] };
                s.put(&escaped);
            },
            else => {
                const byte = [1]u8{c};
                s.put(&byte);
            },
        }
    }
    s.put("\"");
}

/// The rows of an array: `refusals` or `listed`.
fn rows(s: *Sink, key: []const u8, list: []const Refusal) void {
    s.put("\"");
    s.put(key);
    s.put("\":[");
    for (list, 0..) |r, i| {
        if (i != 0) s.put(",");
        refusal(s, r);
    }
    s.put("]");
}

/// What a report holds: the refusals, and the rows of `listed` when the verb lists any (null: the report has no `listed` array).
const Body = struct { refusals: []const Refusal, listed: ?[]const Refusal };

fn json(s: *Sink, body: Body) void {
    s.put("{");
    rows(s, "refusals", body.refusals);
    if (body.listed) |l| {
        s.put(",");
        rows(s, "listed", l);
    }
    s.put("}\n");
}

/// One refusal as a JSON object, the keys in the order above.
pub fn refusal(s: *Sink, r: Refusal) void {
    s.put("{\"file\":");
    string(s, r.file);
    s.put(",\"line\":");
    number(s, r.line);
    s.put(",\"code\":");
    string(s, r.code);
    s.put(",\"message\":");
    string(s, r.message);
    s.put("}");
}

/// Whether `refusals` can be written: no file named by an absolute path, every string UTF-8.
pub fn check(refusals: []const Refusal) RenderError!void {
    for (refusals) |r| {
        if (std.fs.path.isAbsolute(r.file)) return error.AbsolutePath;
        for ([_][]const u8{ r.file, r.code, r.message }) |x| {
            if (!std.unicode.utf8ValidateSlice(x)) return error.InvalidUtf8;
        }
    }
}

fn plain(s: *Sink, refusals: []const Refusal) void {
    for (refusals) |r| {
        s.put(r.file);
        s.put(":");
        number(s, r.line);
        s.put(":");
        s.put(r.code);
        s.put(": ");
        s.put(r.message);
        s.put("\n");
    }
}

fn twice(alloc: Allocator, what: anytype, comptime write: fn (*Sink, @TypeOf(what)) void) Allocator.Error![]u8 {
    var count = Sink{ .buf = null };
    write(&count, what);
    const buf = try alloc.alloc(u8, count.n);
    var fill = Sink{ .buf = buf };
    write(&fill, what);
    return buf;
}

/// The report of `refusals`, which it sorts in place (`before`) first: the caller's slice is then in report order, as `lines` wants it.
pub fn render(alloc: Allocator, refusals: []Refusal) RenderError![]u8 {
    try check(refusals);
    std.mem.sort(Refusal, refusals, {}, before);
    return twice(alloc, Body{ .refusals = refusals, .listed = null }, json);
}

/// The report of `refusals` and the rows of `listed` (the `links` report), each sorted in place (`before`) first and held to the rules of
/// `render`.
pub fn renderListed(alloc: Allocator, refusals: []Refusal, listed: []Refusal) RenderError![]u8 {
    try check(refusals);
    try check(listed);
    std.mem.sort(Refusal, refusals, {}, before);
    std.mem.sort(Refusal, listed, {}, before);
    return twice(alloc, Body{ .refusals = refusals, .listed = listed }, json);
}

/// `<file>:<line>:<code>: <message>`, a line per refusal, in the order of `refusals` (`render` sorted them).
pub fn lines(alloc: Allocator, refusals: []const Refusal) Allocator.Error![]u8 {
    return twice(alloc, refusals, plain);
}
