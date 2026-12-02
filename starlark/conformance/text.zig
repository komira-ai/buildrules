//! The two texts the runner writes: the message of an error (`Diag`) and the report (`Report`).
//!
//! Both format through one non-generic function each (`Diag.set`, `Report.put`) that holds the only error path: each call site's formatting
//! is a generic function with no error path of its own, so however many messages there are, a failed write is one place.

const std = @import("std");

/// The errors of the runner's own functions: `Data`, with its message in the `Diag` given, or out of memory.
pub const Error = error{ Data, OutOfMemory };

const Write = *const fn (p: *const anyopaque, w: *std.Io.Writer) std.Io.Writer.Error!void;

/// The message of the error that stopped the run. A message longer than the buffer is cut at its end.
pub const Diag = struct {
    buf: [1024]u8 = undefined,
    len: usize = 0,

    pub fn message(d: *const Diag) []const u8 {
        return d.buf[0..d.len];
    }

    /// Sets the message and returns `error.Data`, for `return d.fail(...)`.
    pub fn fail(d: *Diag, comptime fmt: []const u8, args: anytype) error{Data} {
        const Msg = struct {
            args: @TypeOf(args),
            fn write(p: *const anyopaque, w: *std.Io.Writer) std.Io.Writer.Error!void {
                const self: *const @This() = @ptrCast(@alignCast(p));
                return w.print(fmt, self.args);
            }
        };
        const m = Msg{ .args = args };
        d.set(&m, Msg.write);
        return error.Data;
    }

    fn set(d: *Diag, p: *const anyopaque, write: Write) void {
        var w = std.Io.Writer.fixed(&d.buf);
        // A message that does not fit stops at the end of the buffer.
        write(p, &w) catch {};
        d.len = w.end;
    }
};

/// The report, line by line, in memory. An allocation that fails sets `failed`; the caller then reports out of memory.
pub const Report = struct {
    w: std.Io.Writer.Allocating,
    failed: bool = false,

    pub fn init(a: std.mem.Allocator) Report {
        return .{ .w = std.Io.Writer.Allocating.init(a) };
    }

    /// One line: `fmt` and a newline.
    pub fn line(r: *Report, comptime fmt: []const u8, args: anytype) void {
        const Line = struct {
            args: @TypeOf(args),
            fn write(p: *const anyopaque, w: *std.Io.Writer) std.Io.Writer.Error!void {
                const self: *const @This() = @ptrCast(@alignCast(p));
                return w.print(fmt ++ "\n", self.args);
            }
        };
        const l = Line{ .args = args };
        r.put(&l, Line.write);
    }

    fn put(r: *Report, p: *const anyopaque, write: Write) void {
        write(p, &r.w.writer) catch {
            r.failed = true;
        };
    }

    pub fn written(r: *Report) []const u8 {
        return r.w.written();
    }
};
