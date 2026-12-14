//! WHATWG HTML5 Character References (§13.2.5.72 – §13.2.5.80 & §13.5).
//! Full 2,231 official named character references (longest-prefix match),
//! decimal (`&#123;`), hexadecimal (`&#x1F600;`), and Windows-1252 C1 replacements.

const std = @import("std");
const table = @import("entities_table.zig");

/// WHATWG §13.2.5.80 Windows-1252 replacement table for code points 0x80..0x9F.
const win1252_table = [32]u21{
    0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
    0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
};

pub const DecodedRef = struct {
    /// Bytes consumed from `src` starting at `&`.
    consumed: usize,
    /// Decoded UTF-8 bytes stored inside `buf[0..len]`.
    buf: [8]u8 = undefined,
    len: usize = 0,

    pub fn slice(self: *const DecodedRef) []const u8 {
        return self.buf[0..self.len];
    }
};

fn lookupExact(name: []const u8) ?[]const u8 {
    var lo: usize = 0;
    var hi: usize = table.entries.len;
    while (lo < hi) {
        const mid = lo + (hi - lo) / 2;
        const ord = std.mem.order(u8, table.entries[mid].name, name);
        switch (ord) {
            .eq => return table.entries[mid].value,
            .lt => lo = mid + 1,
            .gt => hi = mid,
        }
    }
    return null;
}

/// Decode an HTML character reference starting at `src[0] == '&'`.
/// Implements WHATWG §13.2.5.72–§13.2.5.80 including longest-prefix matching.
/// Returns `null` if no valid character reference is present (caller emits literal `&`).
pub fn decodeCharRef(src: []const u8, in_attribute: bool) ?DecodedRef {
    if (src.len < 2 or src[0] != '&') return null;

    // 1. Numeric character reference: &#... or &#x...
    if (src[1] == '#') {
        if (src.len < 3) return null;
        var pos: usize = 2;
        var is_hex = false;
        if (src[pos] == 'x' or src[pos] == 'X') {
            is_hex = true;
            pos += 1;
        }
        const digits_start = pos;
        var cp: u32 = 0;
        while (pos < src.len) : (pos += 1) {
            const c = src[pos];
            const digit: ?u32 = if (is_hex) switch (c) {
                '0'...'9' => c - '0',
                'a'...'f' => c - 'a' + 10,
                'A'...'F' => c - 'A' + 10,
                else => null,
            } else switch (c) {
                '0'...'9' => c - '0',
                else => null,
            };
            if (digit) |d| {
                if (cp < 0x110000) {
                    cp = cp * (if (is_hex) @as(u32, 16) else @as(u32, 10)) + d;
                }
            } else break;
        }
        if (pos == digits_start) return null;
        if (pos < src.len and src[pos] == ';') pos += 1;

        const mapped = normalizeNumericCodePoint(cp);
        var res = DecodedRef{ .consumed = pos };
        const n = std.unicode.utf8Encode(mapped, &res.buf) catch return null;
        res.len = n;
        return res;
    }

    // 2. Named character reference: longest-prefix match over all 2,231 official HTML5 entries
    if (!std.ascii.isAlphabetic(src[1])) return null;

    const rest = src[1..];
    var scan_len: usize = 0;
    const max_len = @min(rest.len, table.max_name_len);
    while (scan_len < max_len) : (scan_len += 1) {
        const c = rest[scan_len];
        if (std.ascii.isAlphanumeric(c)) continue;
        if (c == ';') {
            scan_len += 1;
            break;
        }
        break;
    }

    // Search longest matching prefix (from scan_len down to 2)
    var try_len = scan_len;
    while (try_len >= 2) : (try_len -= 1) {
        const cand = rest[0..try_len];
        if (lookupExact(cand)) |utf8| {
            const ends_with_semi = cand[cand.len - 1] == ';';
            if (!ends_with_semi and in_attribute) {
                const after_idx = 1 + try_len;
                if (after_idx < src.len and (src[after_idx] == '=' or std.ascii.isAlphanumeric(src[after_idx]))) {
                    return null;
                }
            }
            var res = DecodedRef{ .consumed = 1 + try_len, .len = utf8.len };
            @memcpy(res.buf[0..utf8.len], utf8);
            return res;
        }
    }

    return null;
}

/// WHATWG §13.2.5.80 numeric character reference end state normalization.
pub fn normalizeNumericCodePoint(cp: u32) u21 {
    if (cp == 0 or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF)) {
        return 0xFFFD;
    }
    if (cp >= 0x80 and cp <= 0x9F) {
        return win1252_table[cp - 0x80];
    }
    return @intCast(cp);
}

/// Decode all character references inside `input` into a freshly allocated buffer.
pub fn decodeInto(allocator: std.mem.Allocator, input: []const u8, in_attribute: bool) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, input.len);

    var i: usize = 0;
    while (i < input.len) {
        if (input[i] == '&') {
            if (decodeCharRef(input[i..], in_attribute)) |dec| {
                try out.appendSlice(allocator, dec.slice());
                i += dec.consumed;
                continue;
            }
        }
        try out.append(allocator, input[i]);
        i += 1;
    }
    return out.toOwnedSlice(allocator);
}
