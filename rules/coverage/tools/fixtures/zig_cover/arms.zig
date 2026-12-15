//! The code under test of the block positions case of zig_cover_exe_test.zig: an error arm the tests run and two arms they do not, in the shape of a
//! function that unwraps an optional error union and returns another error union as is.
pub const Error = error{ Refused, OutOfMemory };

/// Null for 7; an error for 9, which no test asks for; the number otherwise.
pub fn lookup(x: u32) Error!?u32 {
    if (x == 7) return null;
    if (x == 9) return error.OutOfMemory;
    return x;
}

/// Refused for 0, twice the number otherwise.
pub fn check(x: u32) Error!u32 {
    if (x == 0) return error.Refused;
    return x * 2;
}

/// `check` of what `lookup` finds, 1000 when it finds nothing. The error arm of `try` is never taken by a test; the error `check` returns is.
pub fn resolve(x: u32) Error!u32 {
    const p = try lookup(x) orelse return 1000;
    return check(p);
}
