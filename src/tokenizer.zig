//! WHATWG HTML5 Living Standard Tokenizer (§13.2.5).
//! High-throughput pull-based tokenizer using Zig 0.17 labeled `switch`
//! (threaded dispatch), 16-byte SIMD scanning (`@Vector(16, u8)`), and
//! stack-buffered attributes.

const std = @import("std");
const entities = @import("entities.zig");
const limits = @import("limits.zig");
const tags = @import("tags.zig");

pub const TagId = tags.TagId;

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
    tag_id: TagId = .unknown,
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

const Vec16 = @Vector(16, u8);

const WS_LUT: [256]bool = blk: {
    var t: [256]bool = @splat(false);
    t[' '] = true;
    t['\t'] = true;
    t['\n'] = true;
    t['\x0C'] = true;
    t['\r'] = true;
    break :blk t;
};

const TAG_NAME_STOP: [256]bool = blk: {
    var t = WS_LUT;
    t['/'] = true;
    t['>'] = true;
    break :blk t;
};

const ATTR_NAME_STOP: [256]bool = blk: {
    var t = WS_LUT;
    t['='] = true;
    t['/'] = true;
    t['>'] = true;
    break :blk t;
};

const UNQUOTED_VAL_STOP: [256]bool = blk: {
    var t = WS_LUT;
    t['>'] = true;
    break :blk t;
};

const ALPHA_LUT: [256]bool = blk: {
    var t: [256]bool = @splat(false);
    for ('a'..'z' + 1) |c| t[c] = true;
    for ('A'..'Z' + 1) |c| t[c] = true;
    break :blk t;
};

pub const Tokenizer = struct {
    arena: std.mem.Allocator,
    src: []const u8,
    pos: usize = 0,
    state: State = .data,
    last_start_tag: []const u8 = "",
    allow_cdata: bool = false,
    /// When false (used by TreeBuilder), `start_tag.attrs` borrows `attr_scratch`
    /// and is valid until the next `nextToken()` call — zero arena alloc per tag.
    copy_attrs_to_arena: bool = true,
    /// Set by `.data` text emission: false when no `&` or `\0` was present, so
    /// TreeBuilder can skip `stripNul` on 99%+ of text nodes.
    last_text_may_have_nul: bool = false,
    attr_scratch: [32]RawAttr = undefined,

    pub fn init(arena: std.mem.Allocator, raw_html: []const u8) !Tokenizer {
        const preprocessed = try preprocessNewlines(arena, raw_html, false);
        return .{
            .arena = arena,
            .src = preprocessed,
            .copy_attrs_to_arena = true,
        };
    }

    /// Initialize for `TreeBuilder`: guarantees `src` lives in `arena` (single copy)
    /// so all emitted slices can be stored zero-copy in `Document`, and reuses
    /// `attr_scratch` across tags.
    pub fn initForTreeBuilder(arena: std.mem.Allocator, raw_html: []const u8) !Tokenizer {
        const preprocessed = try preprocessNewlines(arena, raw_html, true);
        return .{
            .arena = arena,
            .src = preprocessed,
            .copy_attrs_to_arena = false,
        };
    }

    fn preprocessNewlines(arena: std.mem.Allocator, raw_html: []const u8, force_copy: bool) ![]const u8 {
        if (std.mem.indexOfScalar(u8, raw_html, '\r') == null) {
            if (!force_copy) return raw_html;
            return try arena.dupe(u8, raw_html);
        }
        var buf = try arena.alloc(u8, raw_html.len);
        var out_len: usize = 0;
        var i: usize = 0;
        while (i < raw_html.len) : (i += 1) {
            if (raw_html[i] == '\r') {
                buf[out_len] = '\n';
                out_len += 1;
                if (i + 1 < raw_html.len and raw_html[i + 1] == '\n') i += 1;
            } else {
                buf[out_len] = raw_html[i];
                out_len += 1;
            }
        }
        return buf[0..out_len];
    }

    pub inline fn setState(self: *Tokenizer, new_state: State) void {
        self.state = new_state;
    }

    pub fn nextToken(self: *Tokenizer) std.mem.Allocator.Error!Token {
        const src = self.src;
        if (self.pos >= src.len) return .eof;

        const Dispatch = enum {
            data,
            tag_open,
            rcdata,
            rawtext,
            script_data,
            plaintext,
        };

        const init_disp: Dispatch = switch (self.state) {
            .data => if (src[self.pos] == '<') .tag_open else .data,
            .rcdata => .rcdata,
            .rawtext => .rawtext,
            .script_data => .script_data,
            .plaintext => .plaintext,
        };

        disp: switch (init_disp) {
            .data => {
                const start = self.pos;
                var pos = start;
                var has_special = false;

                // SIMD 16-byte scan for '<', '&', '\0'
                const v_lt: Vec16 = @splat('<');
                const v_amp: Vec16 = @splat('&');
                const v_nul: Vec16 = @splat(0);

                while (pos + 16 <= src.len) {
                    const chunk: Vec16 = src[pos..][0..16].*;
                    const m_lt: u16 = @bitCast(chunk == v_lt);
                    const m_sp: u16 = @bitCast((chunk == v_amp) | (chunk == v_nul));
                    if ((m_lt | m_sp) != 0) {
                        if (m_lt != 0) {
                            const lt_off = @ctz(m_lt);
                            if (m_sp != 0 and @ctz(m_sp) < lt_off) has_special = true;
                            pos += lt_off;
                            break;
                        }
                        has_special = true;
                        pos += 16;
                        // Fast '<'-only SIMD scan once special char is already known
                        while (pos + 16 <= src.len) {
                            const c2: Vec16 = src[pos..][0..16].*;
                            const m2: u16 = @bitCast(c2 == v_lt);
                            if (m2 != 0) {
                                pos += @ctz(m2);
                                break;
                            }
                            pos += 16;
                        }
                        break;
                    }
                    pos += 16;
                }

                // Scalar tail
                while (pos < src.len) : (pos += 1) {
                    const c = src[pos];
                    if (c == '<') break;
                    if (c == '&' or c == 0) has_special = true;
                }

                self.pos = pos;
                const raw = src[start..pos];
                if (!has_special) {
                    self.last_text_may_have_nul = false;
                    return .{ .text = raw };
                }
                self.last_text_may_have_nul = true;
                return .{ .text = try entities.decodeInto(self.arena, raw, false) };
            },

            .tag_open => {
                const pos = self.pos;
                if (pos + 1 >= src.len) {
                    self.pos = pos + 1;
                    self.last_text_may_have_nul = false;
                    return .{ .text = "<" };
                }
                const next = src[pos + 1];
                if (ALPHA_LUT[next]) {
                    return self.lexStartTag();
                } else if (next == '/') {
                    if (pos + 2 >= src.len) {
                        self.pos = pos + 2;
                        self.last_text_may_have_nul = false;
                        return .{ .text = "</" };
                    }
                    const c2 = src[pos + 2];
                    if (ALPHA_LUT[c2]) {
                        return self.lexEndTag();
                    } else if (c2 == '>') {
                        // Empty `</>` ignored per spec — direct jump to next token!
                        self.pos = pos + 3;
                        if (self.pos >= src.len) return .eof;
                        if (src[self.pos] == '<') continue :disp .tag_open;
                        continue :disp .data;
                    } else {
                        self.pos = pos + 2;
                        return self.lexBogusComment();
                    }
                } else if (next == '!') {
                    return self.lexMarkupDeclaration();
                } else if (next == '?') {
                    // WHATWG §13.2.5.6: reconsume '?' in bogus comment state
                    self.pos = pos + 1;
                    return self.lexBogusComment();
                } else {
                    self.pos = pos + 1;
                    self.last_text_may_have_nul = false;
                    return .{ .text = "<" };
                }
            },

            .rcdata => return self.lexRcdata(),
            .rawtext => return self.lexRawtext(),
            .script_data => return self.lexScriptData(),
            .plaintext => return self.lexPlaintext(),
        }
    }

    fn lexPlaintext(self: *Tokenizer) !Token {
        const start = self.pos;
        self.pos = self.src.len;
        const txt = try self.replaceNul(self.src[start..]);
        return .{ .text = txt };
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
        const src = self.src;
        const v_lt: Vec16 = @splat('<');
        var pos = self.pos;
        while (pos < src.len) {
            while (pos + 16 <= src.len) {
                const chunk: Vec16 = src[pos..][0..16].*;
                const m: u16 = @bitCast(chunk == v_lt);
                if (m != 0) {
                    pos += @ctz(m);
                    break;
                }
                pos += 16;
            }
            if (pos >= src.len) break;
            if (src[pos] == '<' and self.isMatchingEndTagAt(pos)) break;
            pos += 1;
        }
        self.pos = pos;
        const raw = src[start..pos];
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
                    if (after < self.src.len and (WS_LUT[self.src[after]] or self.src[after] == '/' or self.src[after] == '>')) {
                        in_double_escaped = true;
                    }
                } else if (in_double_escaped and self.startsWithIgnoreCaseAt(self.pos, "</script")) {
                    const after = self.pos + 8;
                    if (after < self.src.len and (WS_LUT[self.src[after]] or self.src[after] == '/' or self.src[after] == '>')) {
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

    fn lexMarkupDeclaration(self: *Tokenizer) !Token {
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

    /// Exact WHATWG §13.2.5.42 – §13.2.5.51 Comment state machine using Zig 0.17 labeled `switch`.
    fn lexComment(self: *Tokenizer) !Token {
        const src = self.src;
        var pos = self.pos + 4; // skip `<!--`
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

        // Fast path: clean comment with no '<', '\0', or premature '--' before '-->'
        if (pos < src.len and src[pos] != '-' and src[pos] != '>') {
            const fast_start = pos;
            var fast_ok = true;
            while (pos < src.len) : (pos += 1) {
                const c = src[pos];
                if (c == '<' or c == 0) {
                    fast_ok = false;
                    break;
                }
                if (c == '-') {
                    if (pos + 2 < src.len and src[pos + 1] == '-' and src[pos + 2] == '>') {
                        self.pos = pos + 3;
                        return .{ .comment = src[fast_start..pos] };
                    }
                    fast_ok = false;
                    break;
                }
            }
            if (fast_ok) {
                // Reached EOF cleanly inside comment body
                self.pos = pos;
                return .{ .comment = src[fast_start..pos] };
            }
            // Fall through to full spec state machine from `self.pos + 4`
            pos = self.pos + 4;
        }

        state: switch (CState.start) {
            .start => {
                if (pos >= src.len) break :state;
                const c = src[pos];
                pos += 1;
                switch (c) {
                    '-' => continue :state .start_dash,
                    '>' => break :state,
                    else => {
                        pos -= 1;
                        continue :state .body;
                    },
                }
            },
            .start_dash => {
                if (pos >= src.len) break :state;
                const c = src[pos];
                pos += 1;
                switch (c) {
                    '-' => continue :state .end,
                    '>' => break :state,
                    else => {
                        try out.append(self.arena, '-');
                        pos -= 1;
                        continue :state .body;
                    },
                }
            },
            .body => {
                const run_start = pos;
                while (pos < src.len) {
                    const c = src[pos];
                    if (c == '<' or c == '-' or c == 0) break;
                    pos += 1;
                }
                if (pos > run_start) try out.appendSlice(self.arena, src[run_start..pos]);
                if (pos >= src.len) break :state;
                const c = src[pos];
                pos += 1;
                switch (c) {
                    '<' => {
                        try out.append(self.arena, '<');
                        continue :state .lt;
                    },
                    '-' => continue :state .end_dash,
                    0 => {
                        try out.appendSlice(self.arena, "\u{FFFD}");
                        continue :state .body;
                    },
                    else => unreachable,
                }
            },
            .lt => {
                if (pos >= src.len) break :state;
                const c = src[pos];
                pos += 1;
                switch (c) {
                    '!' => {
                        try out.append(self.arena, '!');
                        continue :state .lt_bang;
                    },
                    '<' => {
                        try out.append(self.arena, '<');
                        continue :state .lt;
                    },
                    else => {
                        pos -= 1;
                        continue :state .body;
                    },
                }
            },
            .lt_bang => {
                if (pos >= src.len) break :state;
                const c = src[pos];
                pos += 1;
                if (c == '-') continue :state .lt_bang_dash;
                pos -= 1;
                continue :state .body;
            },
            .lt_bang_dash => {
                if (pos >= src.len) break :state;
                const c = src[pos];
                pos += 1;
                if (c == '-') continue :state .lt_bang_dash_dash;
                try out.append(self.arena, '-');
                pos -= 1;
                continue :state .body;
            },
            .lt_bang_dash_dash => {
                if (pos >= src.len) break :state;
                const c = src[pos];
                pos += 1;
                if (c == '>') {
                    pos -= 1;
                    continue :state .end;
                }
                try out.appendSlice(self.arena, "--");
                pos -= 1;
                continue :state .body;
            },
            .end_dash => {
                if (pos >= src.len) break :state;
                const c = src[pos];
                pos += 1;
                if (c == '-') continue :state .end;
                try out.append(self.arena, '-');
                pos -= 1;
                continue :state .body;
            },
            .end => {
                if (pos >= src.len) break :state;
                const c = src[pos];
                pos += 1;
                switch (c) {
                    '>' => break :state,
                    '!' => continue :state .end_bang,
                    '-' => {
                        try out.append(self.arena, '-');
                        continue :state .end;
                    },
                    else => {
                        try out.appendSlice(self.arena, "--");
                        pos -= 1;
                        continue :state .body;
                    },
                }
            },
            .end_bang => {
                if (pos >= src.len) break :state;
                const c = src[pos];
                pos += 1;
                switch (c) {
                    '-' => {
                        try out.appendSlice(self.arena, "--!");
                        continue :state .end_dash;
                    },
                    '>' => break :state,
                    else => {
                        try out.appendSlice(self.arena, "--!");
                        pos -= 1;
                        continue :state .body;
                    },
                }
            },
        }

        self.pos = pos;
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
        self.pos += 9;
        const start = self.pos;
        if (std.mem.indexOfPos(u8, self.src, self.pos, "]]>")) |end_idx| {
            self.pos = end_idx + 3;
            return .{ .text = self.src[start..end_idx] };
        }
        self.pos = self.src.len;
        return .{ .text = self.src[start..] };
    }

    fn lexDoctype(self: *Tokenizer) !Token {
        self.pos += 9;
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

        const name_start = self.pos;
        while (self.pos < self.src.len and !WS_LUT[self.src[self.pos]] and self.src[self.pos] != '>') : (self.pos += 1) {}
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
            }
        } else {
            dt.force_quirks = true;
        }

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

    /// Start-tag + attribute tokenizer using Zig 0.17 labeled `switch` (threaded dispatch),
    /// SIMD 16B quoted-value scanning, and stack-buffered attributes (`attr_scratch`).
    fn lexStartTag(self: *Tokenizer) !Token {
        const src = self.src;
        var pos = self.pos + 1; // skip `<`

        // Scan tag name while checking for uppercase or NUL in the same pass
        const name_start = pos;
        var name_needs_lower = false;
        while (pos < src.len) : (pos += 1) {
            const c = src[pos];
            if (TAG_NAME_STOP[c]) break;
            if ((c >= 'A' and c <= 'Z') or c == 0) name_needs_lower = true;
        }
        const name_raw = src[name_start..pos];
        const name = if (name_needs_lower) try self.toLowerAllocForced(name_raw) else name_raw;

        // Fast path: `<tag>` with no attributes (extremely common: `<p>`, `<div>`, `<li>`, `<td>`, `<tr>`, `<span>`)
        if (pos < src.len and src[pos] == '>') {
            self.pos = pos + 1;
            self.last_start_tag = name;
            return .{ .start_tag = .{
                .name = name,
                .tag_id = tags.fromLower(name),
                .self_closing = false,
                .attrs = &.{},
            } };
        }

        var attr_count: usize = 0;
        var overflow: std.ArrayList(RawAttr) = .empty;
        var use_overflow = false;
        var self_closing = false;
        var closed = false;
        var cur_attr_name: []const u8 = "";

        const TState = enum {
            before_attr,
            attr_name,
            after_attr_name,
            before_attr_val,
            attr_val_double,
            attr_val_single,
            attr_val_unquoted,
            commit_attr,
        };

        var cur_attr_val: []const u8 = "";

        st: switch (TState.before_attr) {
            .before_attr => {
                while (pos < src.len and WS_LUT[src[pos]]) : (pos += 1) {}
                if (pos >= src.len) break :st;
                const c = src[pos];
                if (c == '>') {
                    pos += 1;
                    closed = true;
                    break :st;
                }
                if (c == '/') {
                    pos += 1;
                    if (pos < src.len and src[pos] == '>') {
                        self_closing = true;
                        pos += 1;
                        closed = true;
                        break :st;
                    }
                    continue :st .before_attr;
                }
                continue :st .attr_name;
            },

            .attr_name => {
                const a_start = pos;
                var a_needs_lower = false;
                // WHATWG §13.2.5.32: a leading '=' is part of the attribute name
                if (src[pos] == '=') pos += 1;
                while (pos < src.len) : (pos += 1) {
                    const ac = src[pos];
                    if (ATTR_NAME_STOP[ac]) break;
                    if ((ac >= 'A' and ac <= 'Z') or ac == 0) a_needs_lower = true;
                }
                const raw_aname = src[a_start..pos];
                cur_attr_name = if (a_needs_lower) try self.toLowerAllocForced(raw_aname) else raw_aname;
                cur_attr_val = "";
                continue :st .after_attr_name;
            },

            .after_attr_name => {
                while (pos < src.len and WS_LUT[src[pos]]) : (pos += 1) {}
                if (pos < src.len and src[pos] == '=') {
                    pos += 1;
                    continue :st .before_attr_val;
                }
                continue :st .commit_attr;
            },

            .before_attr_val => {
                while (pos < src.len and WS_LUT[src[pos]]) : (pos += 1) {}
                if (pos >= src.len) {
                    continue :st .commit_attr;
                }
                const vc = src[pos];
                if (vc == '"') {
                    pos += 1;
                    continue :st .attr_val_double;
                } else if (vc == '\'') {
                    pos += 1;
                    continue :st .attr_val_single;
                } else if (vc == '>') {
                    // Missing attribute value (`<a b=>`): empty value, do not consume '>'
                    continue :st .commit_attr;
                } else {
                    continue :st .attr_val_unquoted;
                }
            },

            .attr_val_double => {
                const v_start = pos;
                var has_special = false;
                const v_q: Vec16 = @splat('"');
                const v_amp: Vec16 = @splat('&');
                const v_nul: Vec16 = @splat(0);

                while (pos + 16 <= src.len) {
                    const chunk: Vec16 = src[pos..][0..16].*;
                    const m_q: u16 = @bitCast(chunk == v_q);
                    const m_sp: u16 = @bitCast((chunk == v_amp) | (chunk == v_nul));
                    if ((m_q | m_sp) != 0) {
                        if (m_q != 0) {
                            const q_off = @ctz(m_q);
                            if (m_sp != 0 and @ctz(m_sp) < q_off) has_special = true;
                            pos += q_off;
                            break;
                        }
                        has_special = true;
                        pos += 16;
                        while (pos + 16 <= src.len) {
                            const c2: Vec16 = src[pos..][0..16].*;
                            const m2: u16 = @bitCast(c2 == v_q);
                            if (m2 != 0) {
                                pos += @ctz(m2);
                                break;
                            }
                            pos += 16;
                        }
                        break;
                    }
                    pos += 16;
                }
                while (pos < src.len) : (pos += 1) {
                    const c = src[pos];
                    if (c == '"') break;
                    if (c == '&' or c == 0) has_special = true;
                }
                const raw = src[v_start..pos];
                if (pos < src.len and src[pos] == '"') pos += 1;
                if (!has_special) {
                    cur_attr_val = raw;
                } else {
                    const no_nul = try self.replaceNul(raw);
                    cur_attr_val = try entities.decodeInto(self.arena, no_nul, true);
                }
                continue :st .commit_attr;
            },

            .attr_val_single => {
                const v_start = pos;
                var has_special = false;
                const v_q: Vec16 = @splat('\'');
                const v_amp: Vec16 = @splat('&');
                const v_nul: Vec16 = @splat(0);

                while (pos + 16 <= src.len) {
                    const chunk: Vec16 = src[pos..][0..16].*;
                    const m_q: u16 = @bitCast(chunk == v_q);
                    const m_sp: u16 = @bitCast((chunk == v_amp) | (chunk == v_nul));
                    if ((m_q | m_sp) != 0) {
                        if (m_q != 0) {
                            const q_off = @ctz(m_q);
                            if (m_sp != 0 and @ctz(m_sp) < q_off) has_special = true;
                            pos += q_off;
                            break;
                        }
                        has_special = true;
                        pos += 16;
                        while (pos + 16 <= src.len) {
                            const c2: Vec16 = src[pos..][0..16].*;
                            const m2: u16 = @bitCast(c2 == v_q);
                            if (m2 != 0) {
                                pos += @ctz(m2);
                                break;
                            }
                            pos += 16;
                        }
                        break;
                    }
                    pos += 16;
                }
                while (pos < src.len) : (pos += 1) {
                    const c = src[pos];
                    if (c == '\'') break;
                    if (c == '&' or c == 0) has_special = true;
                }
                const raw = src[v_start..pos];
                if (pos < src.len and src[pos] == '\'') pos += 1;
                if (!has_special) {
                    cur_attr_val = raw;
                } else {
                    const no_nul = try self.replaceNul(raw);
                    cur_attr_val = try entities.decodeInto(self.arena, no_nul, true);
                }
                continue :st .commit_attr;
            },

            .attr_val_unquoted => {
                const v_start = pos;
                var has_special = false;
                while (pos < src.len) : (pos += 1) {
                    const c = src[pos];
                    if (UNQUOTED_VAL_STOP[c]) break;
                    if (c == '&' or c == 0) has_special = true;
                }
                const raw = src[v_start..pos];
                if (!has_special) {
                    cur_attr_val = raw;
                } else {
                    const no_nul = try self.replaceNul(raw);
                    cur_attr_val = try entities.decodeInto(self.arena, no_nul, true);
                }
                continue :st .commit_attr;
            },

            .commit_attr => {
                // WHATWG §13.2.5.33: ignore duplicate attribute names (first wins)
                const existing_slice = if (use_overflow) overflow.items else self.attr_scratch[0..attr_count];
                if (existing_slice.len < limits.MAX_ATTRIBUTES) {
                    var dup = false;
                    for (existing_slice) |existing| {
                        if (std.mem.eql(u8, existing.name, cur_attr_name)) {
                            dup = true;
                            break;
                        }
                    }
                    if (!dup) {
                        const entry = RawAttr{ .name = cur_attr_name, .value = cur_attr_val };
                        if (!use_overflow) {
                            if (attr_count < self.attr_scratch.len) {
                                self.attr_scratch[attr_count] = entry;
                                attr_count += 1;
                            } else {
                                try overflow.ensureTotalCapacity(self.arena, self.attr_scratch.len * 2);
                                overflow.appendSliceAssumeCapacity(&self.attr_scratch);
                                overflow.appendAssumeCapacity(entry);
                                use_overflow = true;
                            }
                        } else {
                            try overflow.append(self.arena, entry);
                        }
                    }
                }
                continue :st .before_attr;
            },
        }

        self.pos = pos;

        // WHATWG §13.2.5: EOF inside start tag discards the incomplete tag
        if (!closed) return .eof;

        self.last_start_tag = name;
        const attrs_slice: []const RawAttr = if (use_overflow)
            try overflow.toOwnedSlice(self.arena)
        else if (attr_count == 0)
            &.{}
        else if (self.copy_attrs_to_arena)
            try self.arena.dupe(RawAttr, self.attr_scratch[0..attr_count])
        else
            self.attr_scratch[0..attr_count];

        return .{ .start_tag = .{
            .name = name,
            .tag_id = tags.fromLower(name),
            .self_closing = self_closing,
            .attrs = attrs_slice,
        } };
    }

    fn lexEndTag(self: *Tokenizer) !Token {
        const src = self.src;
        var pos = self.pos + 2; // skip `</`
        const name_start = pos;
        var name_needs_lower = false;
        while (pos < src.len) : (pos += 1) {
            const c = src[pos];
            if (TAG_NAME_STOP[c]) break;
            if ((c >= 'A' and c <= 'Z') or c == 0) name_needs_lower = true;
        }
        const name_raw = src[name_start..pos];
        const name = if (name_needs_lower) try self.toLowerAllocForced(name_raw) else name_raw;

        // Fast path: `</tag>`
        if (pos < src.len and src[pos] == '>') {
            self.pos = pos + 1;
            return .{ .end_tag = .{ .name = name, .tag_id = tags.fromLower(name) } };
        }

        // Discard any trailing attributes on end tags until '>'
        var closed = false;
        while (pos < src.len) {
            const c = src[pos];
            if (c == '>') {
                pos += 1;
                closed = true;
                break;
            }
            if (c == '"' or c == '\'') {
                const q = c;
                pos += 1;
                while (pos < src.len and src[pos] != q) : (pos += 1) {}
                if (pos < src.len) pos += 1;
            } else {
                pos += 1;
            }
        }
        self.pos = pos;
        if (!closed) return .eof;
        return .{ .end_tag = .{ .name = name, .tag_id = tags.fromLower(name) } };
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
        return WS_LUT[next] or next == '/' or next == '>';
    }

    inline fn skipWs(self: *Tokenizer) void {
        while (self.pos < self.src.len and WS_LUT[self.src[self.pos]]) : (self.pos += 1) {}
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
        return self.toLowerAllocForced(s);
    }

    fn toLowerAllocForced(self: *Tokenizer, s: []const u8) ![]const u8 {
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

pub inline fn isAsciiWs(c: u8) bool {
    return WS_LUT[c];
}
