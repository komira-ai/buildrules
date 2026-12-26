//! symbol_list_matches_exports: symbols.txt names exactly the symbols the built library exports, read from its dynamic symbol table (each
//! defined symbol of global or weak binding and default visibility). The test target hands the library in `FARMRUNNER_LIB` (exec_tools,
//! an absolute path); without it the test fails naming it.
const std = @import("std");
const elf = std.elf;
const symbols = @import("symbols_kit.zig");
const t = std.testing;

// The fields of an ELF file this reads (the System V ABI's names): the identification bytes, the dynamic symbol table's section type,
// the undefined section, and the binding and visibility of a symbol.
const ei_class = 4;
const ei_data = 5;
const class_64 = 2;
const data_lsb = 1;
const sht_dynsym = 11;
const shn_undef = 0;
const stb_global = 1;
const stb_weak = 2;
const stv_default = 0;

/// `T` at `offset` of `bytes`, or `error.Truncated`.
fn at(comptime T: type, bytes: []const u8, offset: u64) !T {
    if (offset > bytes.len or bytes.len - offset < @sizeOf(T)) return error.Truncated;
    return std.mem.bytesToValue(T, bytes[@intCast(offset)..][0..@sizeOf(T)]);
}

/// The names of the symbols the 64-bit little-endian ELF file `bytes` exports, as views into `bytes`.
fn exports(gpa: std.mem.Allocator, bytes: []const u8) ![]const []const u8 {
    if (bytes.len < 16 or !std.mem.eql(u8, bytes[0..4], "\x7fELF")) return error.NotElf;
    if (bytes[ei_class] != class_64 or bytes[ei_data] != data_lsb) return error.NotElf64Le;
    const eh = try at(elf.Elf64_Ehdr, bytes, 0);
    var out: std.ArrayList([]const u8) = .empty;
    errdefer out.deinit(gpa);
    var found = false;
    for (0..eh.e_shnum) |i| {
        const sh = try at(elf.Elf64_Shdr, bytes, eh.e_shoff + i * eh.e_shentsize);
        if (sh.sh_type != sht_dynsym) continue;
        found = true;
        const strtab = try at(elf.Elf64_Shdr, bytes, eh.e_shoff + @as(u64, sh.sh_link) * eh.e_shentsize);
        const n = sh.sh_size / @sizeOf(elf.Elf64_Sym);
        for (1..n) |j| {
            const sym = try at(elf.Elf64_Sym, bytes, sh.sh_offset + j * @sizeOf(elf.Elf64_Sym));
            if (sym.st_shndx == shn_undef) continue;
            const bind = sym.st_info >> 4;
            if (bind != stb_global and bind != stb_weak) continue;
            if (sym.st_other & 0x3 != stv_default) continue;
            const start = strtab.sh_offset + sym.st_name;
            if (start >= bytes.len) return error.Truncated;
            const name = std.mem.sliceTo(bytes[@intCast(start)..], 0);
            try out.append(gpa, name);
        }
    }
    if (!found) return error.NoDynamicSymbols;
    return out.toOwnedSlice(gpa);
}

test "symbol_list_matches_exports: symbols.txt names every symbol of the built library's dynamic symbol table, and no other" {
    const path = std.posix.getenv("FARMRUNNER_LIB") orelse return error.LibraryNotInEnvironment;
    const bytes = try std.fs.cwd().readFileAlloc(t.allocator, path, 64 << 20);
    defer t.allocator.free(bytes);
    const got = try exports(t.allocator, bytes);
    defer t.allocator.free(got);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(t.allocator);
    try symbols.problems(t.allocator, symbols.listed_text, got, &out);
    try t.expectEqualStrings("", out.items);
    // The table read is the library's: functions of each part of it are in it.
    for ([_][]const u8{ "fr_abi_version", "fr_affected", "fr_close" }) |name| {
        const there = for (got) |g| {
            if (std.mem.eql(u8, g, name)) break true;
        } else false;
        try t.expect(there);
    }
}

test "the export reader refuses a file that is no 64-bit ELF, and one cut short" {
    try t.expectError(error.NotElf, exports(t.allocator, "not an object file\n" ** 8));
    var short: [64]u8 = @splat(0);
    @memcpy(short[0..4], "\x7fELF");
    short[ei_class] = 1;
    try t.expectError(error.NotElf64Le, exports(t.allocator, &short));
    short[ei_class] = class_64;
    short[ei_data] = data_lsb;
    // No section: no dynamic symbol table.
    try t.expectError(error.NoDynamicSymbols, exports(t.allocator, &short));
    try t.expectError(error.Truncated, at(u64, &short, 60));
}
