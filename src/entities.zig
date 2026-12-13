//! WHATWG HTML5 Character References (§13.2.5.72 – §13.2.5.80 & §13.5).
//! Handles decimal (`&#123;`), hexadecimal (`&#x1F600;`), Windows-1252 C1
//! replacements (`0x80..0x9F`), and common HTML5 named character references.

const std = @import("std");

/// WHATWG §13.2.5.80 Windows-1252 replacement table for code points 0x80..0x9F.
const win1252_table = [32]u21{
    0x20AC, 0x0081, 0x201A, 0x0192, 0x201E, 0x2026, 0x2020, 0x2021,
    0x02C6, 0x2030, 0x0160, 0x2039, 0x0152, 0x008D, 0x017D, 0x008F,
    0x0090, 0x2018, 0x2019, 0x201C, 0x201D, 0x2022, 0x2013, 0x2014,
    0x02DC, 0x2122, 0x0161, 0x203A, 0x0153, 0x009D, 0x017E, 0x0178,
};

/// Core HTML5 named character references (with trailing `;` stripped in map keys).
const named_entities = std.StaticStringMap([]const u8).initComptime(.{
    .{ "amp", "&" },
    .{ "AMP", "&" },
    .{ "lt", "<" },
    .{ "LT", "<" },
    .{ "gt", ">" },
    .{ "GT", ">" },
    .{ "quot", "\"" },
    .{ "QUOT", "\"" },
    .{ "apos", "'" },
    .{ "nbsp", "\u{00A0}" },
    .{ "iexcl", "\u{00A1}" },
    .{ "cent", "\u{00A2}" },
    .{ "pound", "\u{00A3}" },
    .{ "curren", "\u{00A4}" },
    .{ "yen", "\u{00A5}" },
    .{ "brvbar", "\u{00A6}" },
    .{ "sect", "\u{00A7}" },
    .{ "uml", "\u{00A8}" },
    .{ "copy", "\u{00A9}" },
    .{ "COPY", "\u{00A9}" },
    .{ "ordf", "\u{00AA}" },
    .{ "laquo", "\u{00AB}" },
    .{ "not", "\u{00AC}" },
    .{ "shy", "\u{00AD}" },
    .{ "reg", "\u{00AE}" },
    .{ "REG", "\u{00AE}" },
    .{ "macr", "\u{00AF}" },
    .{ "deg", "\u{00B0}" },
    .{ "plusmn", "\u{00B1}" },
    .{ "sup2", "\u{00B2}" },
    .{ "sup3", "\u{00B3}" },
    .{ "acute", "\u{00B4}" },
    .{ "micro", "\u{00B5}" },
    .{ "para", "\u{00B6}" },
    .{ "middot", "\u{00B7}" },
    .{ "cedil", "\u{00B8}" },
    .{ "sup1", "\u{00B9}" },
    .{ "ordm", "\u{00BA}" },
    .{ "raquo", "\u{00BB}" },
    .{ "frac14", "\u{00BC}" },
    .{ "frac12", "\u{00BD}" },
    .{ "frac34", "\u{00BE}" },
    .{ "iquest", "\u{00BF}" },
    .{ "times", "\u{00D7}" },
    .{ "divide", "\u{00F7}" },
    .{ "Agrave", "\u{00C0}" },
    .{ "Aacute", "\u{00C1}" },
    .{ "Acirc", "\u{00C2}" },
    .{ "Atilde", "\u{00C3}" },
    .{ "Auml", "\u{00C4}" },
    .{ "Aring", "\u{00C5}" },
    .{ "AElig", "\u{00C6}" },
    .{ "Ccedil", "\u{00C7}" },
    .{ "Egrave", "\u{00C8}" },
    .{ "Eacute", "\u{00C9}" },
    .{ "Ecirc", "\u{00CA}" },
    .{ "Euml", "\u{00CB}" },
    .{ "Igrave", "\u{00CC}" },
    .{ "Iacute", "\u{00CD}" },
    .{ "Icirc", "\u{00CE}" },
    .{ "Iuml", "\u{00CF}" },
    .{ "Ntilde", "\u{00D1}" },
    .{ "Ograve", "\u{00D2}" },
    .{ "Oacute", "\u{00D3}" },
    .{ "Ocirc", "\u{00D4}" },
    .{ "Otilde", "\u{00D5}" },
    .{ "Ouml", "\u{00D6}" },
    .{ "Ugrave", "\u{00D9}" },
    .{ "Uacute", "\u{00DA}" },
    .{ "Ucirc", "\u{00DB}" },
    .{ "Uuml", "\u{00DC}" },
    .{ "szlig", "\u{00DF}" },
    .{ "agrave", "\u{00E0}" },
    .{ "aacute", "\u{00E1}" },
    .{ "acirc", "\u{00E2}" },
    .{ "atilde", "\u{00E3}" },
    .{ "auml", "\u{00E4}" },
    .{ "aring", "\u{00E5}" },
    .{ "aelig", "\u{00E6}" },
    .{ "ccedil", "\u{00E7}" },
    .{ "egrave", "\u{00E8}" },
    .{ "eacute", "\u{00E9}" },
    .{ "ecirc", "\u{00EA}" },
    .{ "euml", "\u{00EB}" },
    .{ "igrave", "\u{00EC}" },
    .{ "iacute", "\u{00ED}" },
    .{ "icirc", "\u{00EE}" },
    .{ "iuml", "\u{00EF}" },
    .{ "ntilde", "\u{00F1}" },
    .{ "ograve", "\u{00F2}" },
    .{ "oacute", "\u{00F3}" },
    .{ "ocirc", "\u{00F4}" },
    .{ "otilde", "\u{00F5}" },
    .{ "ouml", "\u{00F6}" },
    .{ "ugrave", "\u{00F9}" },
    .{ "uacute", "\u{00FA}" },
    .{ "ucirc", "\u{00FB}" },
    .{ "uuml", "\u{00FC}" },
    .{ "ndash", "\u{2013}" },
    .{ "mdash", "\u{2014}" },
    .{ "lsquo", "\u{2018}" },
    .{ "rsquo", "\u{2019}" },
    .{ "ldquo", "\u{201C}" },
    .{ "rdquo", "\u{201D}" },
    .{ "bull", "\u{2022}" },
    .{ "hellip", "\u{2026}" },
    .{ "permil", "\u{2030}" },
    .{ "euro", "\u{20AC}" },
    .{ "trade", "\u{2122}" },
    .{ "larr", "\u{2190}" },
    .{ "uarr", "\u{2191}" },
    .{ "rarr", "\u{2192}" },
    .{ "darr", "\u{2193}" },
    .{ "harr", "\u{2194}" },
    .{ "le", "\u{2264}" },
    .{ "ge", "\u{2265}" },
    .{ "ne", "\u{2260}" },
    .{ "infin", "\u{221E}" },
    .{ "Checkmark", "\u{2713}" },
    .{ "check", "\u{2713}" },
    .{ "Tab", "\t" },
    .{ "NewLine", "\n" },
});

/// Legacy named entities allowed without trailing semicolon in text content.
const legacy_no_semi = std.StaticStringMap([]const u8).initComptime(.{
    .{ "amp", "&" },
    .{ "AMP", "&" },
    .{ "lt", "<" },
    .{ "LT", "<" },
    .{ "gt", ">" },
    .{ "GT", ">" },
    .{ "quot", "\"" },
    .{ "QUOT", "\"" },
    .{ "nbsp", "\u{00A0}" },
    .{ "copy", "\u{00A9}" },
    .{ "COPY", "\u{00A9}" },
    .{ "reg", "\u{00AE}" },
    .{ "REG", "\u{00AE}" },
});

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

/// Decode an HTML character reference starting at `src[0] == '&'`.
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

    // 2. Named character reference: &name; or legacy &name
    var pos: usize = 1;
    const max_name_len = @min(src.len, 34);
    while (pos < max_name_len and std.ascii.isAlphanumeric(src[pos])) : (pos += 1) {}
    if (pos == 1) return null;

    const name = src[1..pos];
    if (pos < src.len and src[pos] == ';') {
        if (named_entities.get(name)) |utf8| {
            var res = DecodedRef{ .consumed = pos + 1, .len = utf8.len };
            @memcpy(res.buf[0..utf8.len], utf8);
            return res;
        }
        return null;
    }

    // Without semicolon: only legacy entities, and in attributes only if next char is NOT '=' or alphanumeric
    if (legacy_no_semi.get(name)) |utf8| {
        if (in_attribute and pos < src.len and (src[pos] == '=' or std.ascii.isAlphanumeric(src[pos]))) {
            return null;
        }
        var res = DecodedRef{ .consumed = pos, .len = utf8.len };
        @memcpy(res.buf[0..utf8.len], utf8);
        return res;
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
