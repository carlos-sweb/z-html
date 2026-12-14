//! WHATWG HTML5 Living Standard Tokenizer (§13.2.5).
//! Pull-based tokenizer supporting Data, RCDATA, RAWTEXT, Script data,
//! PLAINTEXT, Comments, DOCTYPE, CDATA (foreign content), and Character References.

const std = @import("std");
const entities = @import("entities.zig");
const limits = @import("limits.zig");

pub const State = enum {
    data,
    rcdata,
    rawtext,
    script_data,
    plaintext,
};

pub const RawAttr = struct {
    name: []const u8,
    value: []const u8,
};

pub const DoctypeToken = struct {
    name: ?[]const u8 = null,
    public_id: ?[]const u8 = null,
    system_id: ?[]const u8 = null,
    force_quirks: bool = false,
};

pub const TagToken = struct {
    name: []const u8,
    self_closing: bool = false,
    attrs: []const RawAttr = &.{},
};

pub const Token = union(enum) {
    doctype: DoctypeToken,
    start_tag: TagToken,
    end_tag: TagToken,
    comment: []const u8,
    text: []const u8,
    eof: void,
};

pub const Tokenizer = struct {
    arena: std.mem.Allocator,
    src: []const u8,
    pos: usize = 0,
    state: State = .data,
    last_start_tag: []const u8 = "",
    allow_cdata: bool = false,

    pub fn init(arena: std.mem.Allocator, raw_html: []const u8) !Tokenizer {
        // Preprocess CRLF / CR -> LF per WHATWG §13.2.3.5 (zero-copy if no '\r')
        const preprocessed: []const u8 = if (std.mem.indexOfScalar(u8, raw_html, '\r') == null)
            raw_html
        else blk: {
            var buf: std.ArrayList(u8) = .empty;
            try buf.ensureTotalCapacity(arena, raw_html.len);
            var i: usize = 0;
            while (i < raw_html.len) : (i += 1) {
                if (raw_html[i] == '\r') {
                    try buf.append(arena, '\n');
                    if (i + 1 < raw_html.len and raw_html[i + 1] == '\n') i += 1;
                } else {
                    try buf.append(arena, raw_html[i]);
                }
            }
            break :blk try buf.toOwnedSlice(arena);
        };

        return .{
            .arena = arena,
            .src = preprocessed,
        };
    }

    pub fn setState(self: *Tokenizer, new_state: State) void {
        self.state = new_state;
    }

    pub fn nextToken(self: *Tokenizer) std.mem.Allocator.Error!Token {
        if (self.pos >= self.src.len) return .eof;

        return switch (self.state) {
            .data => self.lexData(),
            .rcdata => self.lexRcdata(),
            .rawtext => self.lexRawtext(),
            .script_data => self.lexScriptData(),
            .plaintext => self.lexPlaintext(),
        };
    }

    fn lexPlaintext(self: *Tokenizer) !Token {
        const start = self.pos;
        self.pos = self.src.len;
        const txt = try self.replaceNul(self.src[start..]);
        return .{ .text = txt };
    }

    fn lexData(self: *Tokenizer) !Token {
        if (self.src[self.pos] == '<') {
            return self.lexTagOrMarkup();
        }

        const start = self.pos;
        var has_special = false;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (c == '<') break;
            if (c == '&' or c == 0) has_special = true;
        }
        const raw = self.src[start..self.pos];
        if (!has_special) return .{ .text = raw };

        // Decode character references and preserve NUL (tree builder strips NUL in body)
        const decoded = try entities.decodeInto(self.arena, raw, false);
        return .{ .text = decoded };
    }

    fn lexRcdata(self: *Tokenizer) !Token {
        if (self.isMatchingEndTagAt(self.pos)) {
            self.state = .data;
            return self.lexEndTag();
        }
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            if (self.src[self.pos] == '<' and self.isMatchingEndTagAt(self.pos)) break;
        }
        const raw = self.src[start..self.pos];
        const no_nul = try self.replaceNul(raw);
        const decoded = try entities.decodeInto(self.arena, no_nul, false);
        return .{ .text = decoded };
    }

    fn lexRawtext(self: *Tokenizer) !Token {
        if (self.isMatchingEndTagAt(self.pos)) {
            self.state = .data;
            return self.lexEndTag();
        }
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            if (self.src[self.pos] == '<' and self.isMatchingEndTagAt(self.pos)) break;
        }
        const raw = self.src[start..self.pos];
        return .{ .text = try self.replaceNul(raw) };
    }

    fn lexScriptData(self: *Tokenizer) !Token {
        if (self.isMatchingEndTagAt(self.pos)) {
            self.state = .data;
            return self.lexEndTag();
        }
        const start = self.pos;
        var in_comment = false;
        var in_double_escaped = false;
        while (self.pos < self.src.len) {
            if (!in_comment and !in_double_escaped and self.isMatchingEndTagAt(self.pos)) break;
            if (!in_comment and self.startsWithAt(self.pos, "<!--")) {
                in_comment = true;
                self.pos += 4;
                continue;
            }
            if (in_comment) {
                if (self.startsWithAt(self.pos, "-->")) {
                    in_comment = false;
                    in_double_escaped = false;
                    self.pos += 3;
                    continue;
                }
                if (!in_double_escaped and self.startsWithIgnoreCaseAt(self.pos, "<script")) {
                    const after = self.pos + 7;
                    if (after < self.src.len and (isAsciiWs(self.src[after]) or self.src[after] == '/' or self.src[after] == '>')) {
                        in_double_escaped = true;
                    }
                } else if (in_double_escaped and self.startsWithIgnoreCaseAt(self.pos, "</script")) {
                    const after = self.pos + 8;
                    if (after < self.src.len and (isAsciiWs(self.src[after]) or self.src[after] == '/' or self.src[after] == '>')) {
                        in_double_escaped = false;
                    }
                } else if (!in_double_escaped and self.isMatchingEndTagAt(self.pos)) {
                    break;
                }
            }
            self.pos += 1;
        }
        const raw = self.src[start..self.pos];
        return .{ .text = try self.replaceNul(raw) };
    }

    fn lexTagOrMarkup(self: *Tokenizer) !Token {
        std.debug.assert(self.src[self.pos] == '<');
        if (self.pos + 1 >= self.src.len) {
            self.pos += 1;
            return .{ .text = "<" };
        }
        const next = self.src[self.pos + 1];
        if (next == '!') {
            return self.lexMarkupDeclaration();
        } else if (next == '/') {
            if (self.pos + 2 >= self.src.len) {
                self.pos += 2;
                return .{ .text = "</" };
            }
            const c2 = self.src[self.pos + 2];
            if (std.ascii.isAlphabetic(c2)) {
                return self.lexEndTag();
            } else if (c2 == '>') {
                self.pos += 3;
                return self.nextToken(); // empty `</>` ignored per spec
            } else {
                self.pos += 2;
                return self.lexBogusComment();
            }
        } else if (next == '?') {
            // WHATWG §13.2.5.6: reconsume '?' in bogus comment state
            self.pos += 1;
            return self.lexBogusComment();
        } else if (std.ascii.isAlphabetic(next)) {
            return self.lexStartTag();
        } else {
            self.pos += 1;
            return .{ .text = "<" };
        }
    }

    fn lexMarkupDeclaration(self: *Tokenizer) !Token {
        // `<!` is at self.pos
        if (self.startsWithAt(self.pos, "<!--")) {
            return self.lexComment();
        }
        if (self.startsWithIgnoreCaseAt(self.pos, "<!DOCTYPE")) {
            return self.lexDoctype();
        }
        if (self.allow_cdata and self.startsWithAt(self.pos, "<![CDATA[")) {
            return self.lexCdata();
        }
        self.pos += 2;
        return self.lexBogusComment();
    }

    fn lexComment(self: *Tokenizer) !Token {
        // Exact WHATWG §13.2.5.42 – §13.2.5.51 Comment state machine.
        self.pos += 4; // skip `<!--`
        var out: std.ArrayList(u8) = .empty;

        const CState = enum {
            start,
            start_dash,
            body,
            lt,
            lt_bang,
            lt_bang_dash,
            lt_bang_dash_dash,
            end_dash,
            end,
            end_bang,
        };
        var st: CState = .start;

        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            self.pos += 1;
            switch (st) {
                .start => switch (c) {
                    '-' => st = .start_dash,
                    '>' => return .{ .comment = try out.toOwnedSlice(self.arena) },
                    else => {
                        self.pos -= 1;
                        st = .body;
                    },
                },
                .start_dash => switch (c) {
                    '-' => st = .end,
                    '>' => return .{ .comment = try out.toOwnedSlice(self.arena) },
                    else => {
                        try out.append(self.arena, '-');
                        self.pos -= 1;
                        st = .body;
                    },
                },
                .body => switch (c) {
                    '<' => {
                        try out.append(self.arena, '<');
                        st = .lt;
                    },
                    '-' => st = .end_dash,
                    0 => try out.appendSlice(self.arena, "\u{FFFD}"),
                    else => try out.append(self.arena, c),
                },
                .lt => switch (c) {
                    '!' => {
                        try out.append(self.arena, '!');
                        st = .lt_bang;
                    },
                    '<' => try out.append(self.arena, '<'),
                    else => {
                        self.pos -= 1;
                        st = .body;
                    },
                },
                .lt_bang => switch (c) {
                    '-' => st = .lt_bang_dash,
                    else => {
                        self.pos -= 1;
                        st = .body;
                    },
                },
                .lt_bang_dash => switch (c) {
                    '-' => st = .lt_bang_dash_dash,
                    else => {
                        try out.append(self.arena, '-');
                        self.pos -= 1;
                        st = .body;
                    },
                },
                .lt_bang_dash_dash => switch (c) {
                    '>' => {
                        self.pos -= 1;
                        st = .end;
                    },
                    else => {
                        try out.appendSlice(self.arena, "--");
                        self.pos -= 1;
                        st = .body;
                    },
                },
                .end_dash => switch (c) {
                    '-' => st = .end,
                    else => {
                        try out.append(self.arena, '-');
                        self.pos -= 1;
                        st = .body;
                    },
                },
                .end => switch (c) {
                    '>' => return .{ .comment = try out.toOwnedSlice(self.arena) },
                    '!' => st = .end_bang,
                    '-' => try out.append(self.arena, '-'),
                    else => {
                        try out.appendSlice(self.arena, "--");
                        self.pos -= 1;
                        st = .body;
                    },
                },
                .end_bang => switch (c) {
                    '-' => {
                        try out.appendSlice(self.arena, "--!");
                        st = .end_dash;
                    },
                    '>' => return .{ .comment = try out.toOwnedSlice(self.arena) },
                    else => {
                        try out.appendSlice(self.arena, "--!");
                        self.pos -= 1;
                        st = .body;
                    },
                },
            }
        }
        // EOF in any comment state emits the comment buffer as-is (without pending end dashes)
        return .{ .comment = try out.toOwnedSlice(self.arena) };
    }

    fn lexBogusComment(self: *Tokenizer) !Token {
        const start = self.pos;
        while (self.pos < self.src.len and self.src[self.pos] != '>') : (self.pos += 1) {}
        const raw = self.src[start..self.pos];
        if (self.pos < self.src.len and self.src[self.pos] == '>') self.pos += 1;
        return .{ .comment = try self.replaceNul(raw) };
    }

    fn lexCdata(self: *Tokenizer) !Token {
        self.pos += 9; // skip `<![CDATA[`
        const start = self.pos;
        if (std.mem.indexOfPos(u8, self.src, self.pos, "]]>")) |end_idx| {
            self.pos = end_idx + 3;
            return .{ .text = self.src[start..end_idx] };
        }
        self.pos = self.src.len;
        return .{ .text = self.src[start..] };
    }

    fn lexDoctype(self: *Tokenizer) !Token {
        self.pos += 9; // skip `<!DOCTYPE`
        var dt: DoctypeToken = .{};
        self.skipWs();
        if (self.pos >= self.src.len) {
            dt.force_quirks = true;
            return .{ .doctype = dt };
        }
        if (self.src[self.pos] == '>') {
            dt.force_quirks = true;
            self.pos += 1;
            return .{ .doctype = dt };
        }

        // Read DOCTYPE name (lowercased)
        const name_start = self.pos;
        while (self.pos < self.src.len and !isAsciiWs(self.src[self.pos]) and self.src[self.pos] != '>') : (self.pos += 1) {}
        dt.name = try self.toLowerAlloc(self.src[name_start..self.pos]);

        self.skipWs();
        if (self.pos >= self.src.len) {
            dt.force_quirks = true;
            return .{ .doctype = dt };
        }
        if (self.src[self.pos] == '>') {
            self.pos += 1;
            return .{ .doctype = dt };
        }

        if (self.startsWithIgnoreCaseAt(self.pos, "PUBLIC")) {
            self.pos += 6;
            self.skipWs();
            if (self.pos >= self.src.len) {
                dt.force_quirks = true;
                return .{ .doctype = dt };
            }
            if (self.src[self.pos] != '"' and self.src[self.pos] != '\'') {
                dt.force_quirks = true;
            } else {
                dt.public_id = try self.lexQuotedDoctypeId(&dt.force_quirks);
                self.skipWs();
                if (self.pos >= self.src.len) {
                    dt.force_quirks = true;
                    return .{ .doctype = dt };
                } else if (self.src[self.pos] == '>') {
                    self.pos += 1;
                    return .{ .doctype = dt };
                } else if (self.src[self.pos] == '"' or self.src[self.pos] == '\'') {
                    dt.system_id = try self.lexQuotedDoctypeId(&dt.force_quirks);
                    self.skipWs();
                    if (self.pos >= self.src.len) {
                        dt.force_quirks = true;
                        return .{ .doctype = dt };
                    }
                    if (self.src[self.pos] == '>') {
                        self.pos += 1;
                        return .{ .doctype = dt };
                    }
                    // Anything else enters bogus DOCTYPE state (§13.2.5.66: does NOT set force_quirks on EOF)
                } else {
                    dt.force_quirks = true;
                }
            }
        } else if (self.startsWithIgnoreCaseAt(self.pos, "SYSTEM")) {
            self.pos += 6;
            self.skipWs();
            if (self.pos >= self.src.len) {
                dt.force_quirks = true;
                return .{ .doctype = dt };
            }
            if (self.src[self.pos] != '"' and self.src[self.pos] != '\'') {
                dt.force_quirks = true;
            } else {
                dt.system_id = try self.lexQuotedDoctypeId(&dt.force_quirks);
                self.skipWs();
                if (self.pos >= self.src.len) {
                    dt.force_quirks = true;
                    return .{ .doctype = dt };
                }
                if (self.src[self.pos] == '>') {
                    self.pos += 1;
                    return .{ .doctype = dt };
                }
                // Anything else enters bogus DOCTYPE state (§13.2.5.66: does NOT set force_quirks on EOF)
            }
        } else {
            dt.force_quirks = true;
        }

        // Bogus DOCTYPE state (§13.2.5.66): skip until '>' or EOF without modifying force_quirks
        while (self.pos < self.src.len and self.src[self.pos] != '>') : (self.pos += 1) {}
        if (self.pos < self.src.len) self.pos += 1;
        return .{ .doctype = dt };
    }

    fn lexQuotedDoctypeId(self: *Tokenizer, force_quirks: *bool) !?[]const u8 {
        if (self.pos >= self.src.len) {
            force_quirks.* = true;
            return null;
        }
        const quote = self.src[self.pos];
        if (quote != '"' and quote != '\'') {
            force_quirks.* = true;
            return null;
        }
        self.pos += 1;
        const start = self.pos;
        while (self.pos < self.src.len and self.src[self.pos] != quote and self.src[self.pos] != '>') : (self.pos += 1) {}
        const val = try self.replaceNul(self.src[start..self.pos]);
        if (self.pos < self.src.len and self.src[self.pos] == quote) {
            self.pos += 1;
        } else {
            force_quirks.* = true;
        }
        return val;
    }

    fn lexStartTag(self: *Tokenizer) !Token {
        self.pos += 1; // skip `<`
        const name_start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (isAsciiWs(c) or c == '/' or c == '>') break;
        }
        const name = try self.toLowerAlloc(self.src[name_start..self.pos]);

        var attrs: std.ArrayList(RawAttr) = .empty;
        var self_closing = false;
        var closed = false;

        while (self.pos < self.src.len) {
            self.skipWs();
            if (self.pos >= self.src.len) break;
            const c = self.src[self.pos];
            if (c == '>') {
                self.pos += 1;
                closed = true;
                break;
            }
            if (c == '/') {
                self.pos += 1;
                if (self.pos < self.src.len and self.src[self.pos] == '>') {
                    self_closing = true;
                    self.pos += 1;
                    closed = true;
                    break;
                }
                continue;
            }

            // Attribute name: per WHATWG §13.2.5.32, a leading '=' is part of the attribute name!
            const attr_start = self.pos;
            if (self.src[self.pos] == '=') self.pos += 1;
            while (self.pos < self.src.len) : (self.pos += 1) {
                const ac = self.src[self.pos];
                if (isAsciiWs(ac) or ac == '=' or ac == '/' or ac == '>') break;
            }
            const attr_name = try self.toLowerAlloc(self.src[attr_start..self.pos]);
            self.skipWs();

            var attr_val: []const u8 = "";
            if (self.pos < self.src.len and self.src[self.pos] == '=') {
                self.pos += 1;
                self.skipWs();
                if (self.pos < self.src.len and self.src[self.pos] == '>') {
                    // Missing attribute value (`<a b=>`): empty value, do not consume '>'
                } else {
                    attr_val = try self.lexAttrValue();
                }
            }

            // WHATWG §13.2.5.33: ignore duplicate attribute names (first wins)
            if (attrs.items.len < limits.MAX_ATTRIBUTES) {
                var dup = false;
                for (attrs.items) |existing| {
                    if (std.mem.eql(u8, existing.name, attr_name)) {
                        dup = true;
                        break;
                    }
                }
                if (!dup) {
                    try attrs.append(self.arena, .{ .name = attr_name, .value = attr_val });
                }
            }
        }

        // WHATWG §13.2.5: EOF inside start tag discards the incomplete tag
        if (!closed) return .eof;

        self.last_start_tag = name;
        return .{ .start_tag = .{
            .name = name,
            .self_closing = self_closing,
            .attrs = try attrs.toOwnedSlice(self.arena),
        } };
    }

    fn lexEndTag(self: *Tokenizer) !Token {
        self.pos += 2; // skip `</`
        const name_start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (isAsciiWs(c) or c == '/' or c == '>') break;
        }
        const name = try self.toLowerAlloc(self.src[name_start..self.pos]);

        // Discard any trailing attributes on end tags until '>'
        var closed = false;
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if (c == '>') {
                self.pos += 1;
                closed = true;
                break;
            }
            if (c == '"' or c == '\'') {
                const q = c;
                self.pos += 1;
                while (self.pos < self.src.len and self.src[self.pos] != q) : (self.pos += 1) {}
                if (self.pos < self.src.len) self.pos += 1;
            } else {
                self.pos += 1;
            }
        }
        if (!closed) return .eof;
        return .{ .end_tag = .{ .name = name } };
    }

    fn lexAttrValue(self: *Tokenizer) ![]const u8 {
        if (self.pos >= self.src.len) return "";
        const first = self.src[self.pos];
        if (first == '"' or first == '\'') {
            const quote = first;
            self.pos += 1;
            const start = self.pos;
            while (self.pos < self.src.len and self.src[self.pos] != quote) : (self.pos += 1) {}
            const raw = self.src[start..self.pos];
            if (self.pos < self.src.len and self.src[self.pos] == quote) self.pos += 1;
            const no_nul = try self.replaceNul(raw);
            return try entities.decodeInto(self.arena, no_nul, true);
        }
        // Unquoted attribute value
        const start = self.pos;
        while (self.pos < self.src.len) : (self.pos += 1) {
            const c = self.src[self.pos];
            if (isAsciiWs(c) or c == '>') break;
        }
        const raw = self.src[start..self.pos];
        const no_nul = try self.replaceNul(raw);
        return try entities.decodeInto(self.arena, no_nul, true);
    }

    fn isMatchingEndTagAt(self: *const Tokenizer, idx: usize) bool {
        if (self.last_start_tag.len == 0) return false;
        if (idx + 2 + self.last_start_tag.len >= self.src.len) {
            if (idx + 2 + self.last_start_tag.len != self.src.len) return false;
        }
        if (self.src[idx] != '<' or self.src[idx + 1] != '/') return false;
        const cand = self.src[idx + 2 .. idx + 2 + self.last_start_tag.len];
        if (!std.ascii.eqlIgnoreCase(cand, self.last_start_tag)) return false;
        const after = idx + 2 + self.last_start_tag.len;
        if (after >= self.src.len) return false;
        const next = self.src[after];
        return isAsciiWs(next) or next == '/' or next == '>';
    }

    fn skipWs(self: *Tokenizer) void {
        while (self.pos < self.src.len and isAsciiWs(self.src[self.pos])) : (self.pos += 1) {}
    }

    fn startsWithAt(self: *const Tokenizer, idx: usize, needle: []const u8) bool {
        if (idx + needle.len > self.src.len) return false;
        return std.mem.eql(u8, self.src[idx .. idx + needle.len], needle);
    }

    fn startsWithIgnoreCaseAt(self: *const Tokenizer, idx: usize, needle: []const u8) bool {
        if (idx + needle.len > self.src.len) return false;
        return std.ascii.eqlIgnoreCase(self.src[idx .. idx + needle.len], needle);
    }

    fn toLowerAlloc(self: *Tokenizer, s: []const u8) ![]const u8 {
        var needs_alloc = false;
        for (s) |c| {
            if ((c >= 'A' and c <= 'Z') or c == 0) {
                needs_alloc = true;
                break;
            }
        }
        if (!needs_alloc) return s;

        var buf: std.ArrayList(u8) = .empty;
        try buf.ensureTotalCapacity(self.arena, s.len);
        for (s) |c| {
            if (c == 0) {
                try buf.appendSlice(self.arena, "\u{FFFD}");
            } else {
                try buf.append(self.arena, std.ascii.toLower(c));
            }
        }
        return try buf.toOwnedSlice(self.arena);
    }

    fn replaceNul(self: *Tokenizer, s: []const u8) ![]const u8 {
        if (std.mem.indexOfScalar(u8, s, 0) == null) return s;
        var buf: std.ArrayList(u8) = .empty;
        try buf.ensureTotalCapacity(self.arena, s.len);
        for (s) |c| {
            if (c == 0) {
                try buf.appendSlice(self.arena, "\u{FFFD}");
            } else {
                try buf.append(self.arena, c);
            }
        }
        return try buf.toOwnedSlice(self.arena);
    }
};

pub fn isAsciiWs(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\x0C' or c == '\r';
}
