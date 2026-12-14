//! WHATWG HTML5 Living Standard Tree Construction (§13.2.6).
//! Implements insertion modes, Stack of Open Elements, Active Formatting Elements
//! with the Adoption Agency Algorithm, Foster Parenting in tables, void elements,
//! `<template>`, foreign content (`<svg>`/`<math>`), Quirks Mode, and fragment parsing.

const std = @import("std");
const dom = @import("dom.zig");
const tok = @import("tokenizer.zig");
const limits = @import("limits.zig");
const tags = @import("tags.zig");

pub const Document = dom.Document;
pub const Node = dom.Node;
pub const Namespace = dom.Namespace;
pub const TagId = tags.TagId;

const InsertionMode = enum {
    initial,
    before_html,
    before_head,
    in_head,
    after_head,
    in_body,
    text,
    in_table,
    in_caption,
    in_column_group,
    in_table_body,
    in_row,
    in_cell,
    in_select,
    in_template,
    after_body,
    in_frameset,
    after_frameset,
    after_after_body,
};

const FormattingEntry = union(enum) {
    marker: void,
    element: *Node,
};

pub fn parseDocument(backing_allocator: std.mem.Allocator, html: []const u8) !Document {
    var doc = try Document.initWithHint(backing_allocator, html.len);
    errdefer doc.deinit();

    var builder = try TreeBuilder.init(&doc, html, null);
    try builder.run();
    return doc;
}

/// Parse an HTML fragment as if setting `innerHTML` on `context_tag` (e.g. `"div"`, `"tbody"`).
pub fn parseFragment(backing_allocator: std.mem.Allocator, html: []const u8, context_tag: []const u8) !Document {
    var doc = try Document.initWithHint(backing_allocator, html.len);
    errdefer doc.deinit();

    var builder = try TreeBuilder.init(&doc, html, context_tag);
    try builder.run();
    return doc;
}

const TreeBuilder = struct {
    doc: *Document,
    tokenizer: tok.Tokenizer,
    mode: InsertionMode = .initial,
    original_mode: InsertionMode = .in_body,
    open_elements: std.ArrayListUnmanaged(*Node) = .empty,
    active_formatting: std.ArrayListUnmanaged(FormattingEntry) = .empty,
    template_modes: std.ArrayListUnmanaged(InsertionMode) = .empty,
    frameset_ok: bool = true,
    foster_parenting: bool = false,
    is_fragment: bool = false,

    fn init(doc: *Document, html: []const u8, context_tag: ?[]const u8) !TreeBuilder {
        const alloc = doc.allocator();
        var tb = TreeBuilder{
            .doc = doc,
            .tokenizer = try tok.Tokenizer.initForTreeBuilder(alloc, html),
        };
        try tb.open_elements.ensureTotalCapacity(alloc, 32);

        if (context_tag) |ctx| {
            tb.is_fragment = true;
            const root_html = try doc.createElement("html", .html);
            doc.root.appendChild(root_html);
            doc.html = root_html;
            try tb.open_elements.append(alloc, root_html);

            if (std.ascii.eqlIgnoreCase(ctx, "title") or std.ascii.eqlIgnoreCase(ctx, "textarea")) {
                tb.tokenizer.setState(.rcdata);
                tb.tokenizer.last_start_tag = try toLower(alloc, ctx);
                tb.mode = .text;
            } else if (std.ascii.eqlIgnoreCase(ctx, "style") or std.ascii.eqlIgnoreCase(ctx, "xmp") or
                std.ascii.eqlIgnoreCase(ctx, "iframe") or std.ascii.eqlIgnoreCase(ctx, "noembed") or
                std.ascii.eqlIgnoreCase(ctx, "noframes"))
            {
                tb.tokenizer.setState(.rawtext);
                tb.tokenizer.last_start_tag = try toLower(alloc, ctx);
                tb.mode = .text;
            } else if (std.ascii.eqlIgnoreCase(ctx, "script")) {
                tb.tokenizer.setState(.script_data);
                tb.tokenizer.last_start_tag = "script";
                tb.mode = .text;
            } else if (std.ascii.eqlIgnoreCase(ctx, "plaintext")) {
                tb.tokenizer.setState(.plaintext);
                tb.mode = .text;
            } else if (std.ascii.eqlIgnoreCase(ctx, "tbody") or std.ascii.eqlIgnoreCase(ctx, "thead") or
                std.ascii.eqlIgnoreCase(ctx, "tfoot"))
            {
                tb.mode = .in_table_body;
            } else if (std.ascii.eqlIgnoreCase(ctx, "tr")) {
                tb.mode = .in_row;
            } else if (std.ascii.eqlIgnoreCase(ctx, "td") or std.ascii.eqlIgnoreCase(ctx, "th")) {
                tb.mode = .in_cell;
            } else if (std.ascii.eqlIgnoreCase(ctx, "table")) {
                tb.mode = .in_table;
            } else if (std.ascii.eqlIgnoreCase(ctx, "select")) {
                tb.mode = .in_select;
            } else if (std.ascii.eqlIgnoreCase(ctx, "template")) {
                tb.mode = .in_template;
            } else {
                tb.mode = .in_body;
            }
        }
        return tb;
    }

    fn run(self: *TreeBuilder) !void {
        while (true) {
            const cn = self.currentNode();
            const is_foreign = if (cn) |n| n.namespace != .html else false;
            self.tokenizer.allow_cdata = is_foreign;
            const token = try self.tokenizer.nextToken();
            if (token == .eof) {
                try self.processToken(token);
                break;
            }
            if (!is_foreign and self.mode == .in_body) {
                try self.modeInBody(token);
            } else {
                try self.processToken(token);
            }
        }
    }

    fn currentNode(self: *const TreeBuilder) ?*Node {
        if (self.open_elements.items.len == 0) return null;
        return self.open_elements.items[self.open_elements.items.len - 1];
    }

    fn processToken(self: *TreeBuilder, token: tok.Token) anyerror!void {
        // Foreign content dispatch (SVG / MathML)
        if (self.currentNode()) |cn| {
            if (cn.namespace != .html and !isHtmlIntegrationPoint(cn, token)) {
                return self.processForeignContent(token);
            }
        }

        switch (self.mode) {
            .initial => try self.modeInitial(token),
            .before_html => try self.modeBeforeHtml(token),
            .before_head => try self.modeBeforeHead(token),
            .in_head => try self.modeInHead(token),
            .after_head => try self.modeAfterHead(token),
            .in_body => try self.modeInBody(token),
            .text => try self.modeText(token),
            .in_table => try self.modeInTable(token),
            .in_caption => try self.modeInCaption(token),
            .in_column_group => try self.modeInColumnGroup(token),
            .in_table_body => try self.modeInTableBody(token),
            .in_row => try self.modeInRow(token),
            .in_cell => try self.modeInCell(token),
            .in_select => try self.modeInSelect(token),
            .in_template => try self.modeInTemplate(token),
            .after_body => try self.modeAfterBody(token),
            .in_frameset => try self.modeInFrameset(token),
            .after_frameset => try self.modeAfterFrameset(token),
            .after_after_body => try self.modeAfterAfterBody(token),
        }
    }

    fn modeInitial(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .text => |t| {
                const trimmed = trimLeadingAsciiWs(t);
                if (trimmed.len == 0) return;
                self.doc.quirks_mode = .quirks;
                self.mode = .before_html;
                try self.processToken(.{ .text = trimmed });
            },
            .comment => |c| {
                const cn = try self.doc.createCommentOwned(c);
                self.doc.root.appendChild(cn);
            },
            .doctype => |dt| {
                const name = dt.name orelse "";
                const pub_id = dt.public_id orelse "";
                const sys_id = dt.system_id orelse "";
                const dnode = try self.doc.createDoctypeOwned(name, pub_id, sys_id);
                self.doc.root.appendChild(dnode);
                self.doc.doctype = dnode;
                self.doc.quirks_mode = detectQuirksMode(dt);
                self.mode = .before_html;
            },
            else => {
                self.doc.quirks_mode = .quirks;
                self.mode = .before_html;
                try self.processToken(token);
            },
        }
    }

    fn modeBeforeHtml(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .doctype => {},
            .comment => |c| {
                const cn = try self.doc.createComment(c);
                self.doc.root.appendChild(cn);
            },
            .text => |t| {
                const trimmed = trimLeadingAsciiWs(t);
                if (trimmed.len == 0) return;
                try self.insertImplicitHtml();
                self.mode = .before_head;
                try self.processToken(.{ .text = trimmed });
            },
            .start_tag => |st| {
                if (std.mem.eql(u8, st.name, "html")) {
                    const el = try self.createElementFromTag(st, .html);
                    self.doc.root.appendChild(el);
                    self.doc.html = el;
                    try self.pushOpen(el);
                    self.mode = .before_head;
                    return;
                }
                try self.insertImplicitHtml();
                self.mode = .before_head;
                try self.processToken(token);
            },
            .end_tag => |et| {
                if (isTagIn(et.name, &.{ "head", "body", "html", "br" })) {
                    try self.insertImplicitHtml();
                    self.mode = .before_head;
                    try self.processToken(token);
                }
            },
            .eof => {
                try self.insertImplicitHtml();
                self.mode = .before_head;
                try self.processToken(token);
            },
        }
    }

    fn modeBeforeHead(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .doctype => {},
            .comment => |c| try self.insertComment(c),
            .text => |t| {
                const trimmed = trimLeadingAsciiWs(t);
                if (trimmed.len == 0) return;
                try self.insertImplicitHead();
                self.mode = .in_head;
                try self.processToken(.{ .text = trimmed });
            },
            .start_tag => |st| {
                if (std.mem.eql(u8, st.name, "html")) {
                    try self.mergeAttrs(self.doc.html, st.attrs);
                    return;
                }
                if (std.mem.eql(u8, st.name, "head")) {
                    const el = try self.insertElement(st, .html);
                    self.doc.head = el;
                    self.mode = .in_head;
                    return;
                }
                try self.insertImplicitHead();
                self.mode = .in_head;
                try self.processToken(token);
            },
            .end_tag => |et| {
                if (isTagIn(et.name, &.{ "head", "body", "html", "br" })) {
                    try self.insertImplicitHead();
                    self.mode = .in_head;
                    try self.processToken(token);
                }
            },
            .eof => {
                try self.insertImplicitHead();
                self.mode = .in_head;
                try self.processToken(token);
            },
        }
    }

    fn modeInHead(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .doctype => {},
            .comment => |c| try self.insertComment(c),
            .text => |t| {
                const ws_len = leadingAsciiWsLen(t);
                if (ws_len > 0) try self.insertText(t[0..ws_len]);
                if (ws_len < t.len) {
                    self.popTag("head");
                    self.mode = .after_head;
                    try self.processToken(.{ .text = t[ws_len..] });
                }
            },
            .start_tag => |st| {
                if (std.mem.eql(u8, st.name, "html")) {
                    try self.mergeAttrs(self.doc.html, st.attrs);
                } else if (isTagIn(st.name, &.{ "base", "basefont", "bgsound", "link", "meta" })) {
                    _ = try self.insertVoidElement(st, .html);
                } else if (std.mem.eql(u8, st.name, "title")) {
                    _ = try self.insertElement(st, .html);
                    self.tokenizer.setState(.rcdata);
                    self.original_mode = self.mode;
                    self.mode = .text;
                } else if (isTagIn(st.name, &.{ "noframes", "style" })) {
                    _ = try self.insertElement(st, .html);
                    self.tokenizer.setState(.rawtext);
                    self.original_mode = self.mode;
                    self.mode = .text;
                } else if (std.mem.eql(u8, st.name, "script")) {
                    _ = try self.insertElement(st, .html);
                    self.tokenizer.setState(.script_data);
                    self.original_mode = self.mode;
                    self.mode = .text;
                } else if (std.mem.eql(u8, st.name, "noscript")) {
                    _ = try self.insertElement(st, .html);
                } else if (std.mem.eql(u8, st.name, "template")) {
                    _ = try self.insertElement(st, .html);
                    try self.pushFormattingMarker();
                    self.frameset_ok = false;
                    self.mode = .in_template;
                    try self.template_modes.append(self.doc.allocator(), .in_template);
                } else if (std.mem.eql(u8, st.name, "head")) {
                    // Ignore duplicate <head>
                } else {
                    self.popTag("head");
                    self.mode = .after_head;
                    try self.processToken(token);
                }
            },
            .end_tag => |et| {
                if (std.mem.eql(u8, et.name, "head")) {
                    self.popTag("head");
                    self.mode = .after_head;
                } else if (std.mem.eql(u8, et.name, "noscript")) {
                    self.popTag("noscript");
                } else if (std.mem.eql(u8, et.name, "template")) {
                    if (self.hasOpenTag("template")) {
                        self.popUntilTag("template");
                        self.clearActiveFormattingToMarker();
                        if (self.template_modes.items.len > 0) _ = self.template_modes.pop();
                        self.resetInsertionMode();
                    }
                } else if (isTagIn(et.name, &.{ "body", "html", "br" })) {
                    self.popTag("head");
                    self.mode = .after_head;
                    try self.processToken(token);
                }
            },
            .eof => {
                self.popTag("head");
                self.mode = .after_head;
                try self.processToken(token);
            },
        }
    }

    fn modeAfterHead(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .doctype => {},
            .comment => |c| try self.insertComment(c),
            .text => |t| {
                const ws_len = leadingAsciiWsLen(t);
                if (ws_len > 0) try self.insertText(t[0..ws_len]);
                if (ws_len < t.len) {
                    try self.insertImplicitBody();
                    self.mode = .in_body;
                    try self.processToken(.{ .text = t[ws_len..] });
                }
            },
            .start_tag => |st| {
                if (std.mem.eql(u8, st.name, "html")) {
                    try self.mergeAttrs(self.doc.html, st.attrs);
                } else if (std.mem.eql(u8, st.name, "body")) {
                    const el = try self.insertElement(st, .html);
                    self.doc.body = el;
                    self.frameset_ok = false;
                    self.mode = .in_body;
                } else if (std.mem.eql(u8, st.name, "frameset")) {
                    _ = try self.insertElement(st, .html);
                    self.mode = .in_frameset;
                } else if (isTagIn(st.name, &.{ "base", "basefont", "bgsound", "link", "meta", "noframes", "script", "style", "template", "title" })) {
                    if (self.doc.head) |h| try self.pushOpen(h);
                    try self.modeInHead(token);
                    self.removeOpenNode(self.doc.head);
                } else if (std.mem.eql(u8, st.name, "head")) {
                    // ignore
                } else {
                    try self.insertImplicitBody();
                    self.mode = .in_body;
                    try self.processToken(token);
                }
            },
            .end_tag => |et| {
                if (std.mem.eql(u8, et.name, "template")) {
                    try self.modeInHead(token);
                } else if (isTagIn(et.name, &.{ "body", "html", "br" })) {
                    try self.insertImplicitBody();
                    self.mode = .in_body;
                    try self.processToken(token);
                }
            },
            .eof => {
                try self.insertImplicitBody();
                self.mode = .in_body;
                try self.processToken(token);
            },
        }
    }

    fn modeInBody(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .doctype => {},
            .comment => |c| try self.insertComment(c),
            .text => |t| {
                // Strip NUL bytes in body per WHATWG §13.2.6.4.7 (only when tokenizer saw special chars)
                const clean = if (self.tokenizer.last_text_may_have_nul)
                    try stripNul(self.doc.allocator(), t)
                else
                    t;
                if (clean.len == 0) return;
                if (self.active_formatting.items.len > 0) try self.reconstructActiveFormatting();
                try self.insertText(clean);
                if (self.frameset_ok and !isAllAsciiWs(clean)) self.frameset_ok = false;
            },
            .start_tag => |st| {
                const fl = st.tag_id.flags();
                if (fl.is_block_p_closer) {
                    self.closePIfInButtonScope();
                    _ = try self.insertElement(st, .html);
                } else if (fl.is_void) {
                    try self.reconstructActiveFormatting();
                    _ = try self.insertVoidElement(st, .html);
                    self.frameset_ok = false;
                } else if (fl.is_formatting) {
                    try self.reconstructActiveFormatting();
                    const el = try self.insertElement(st, .html);
                    try self.pushActiveFormatting(el);
                } else if (fl.is_heading) {
                    self.closePIfInButtonScope();
                    if (self.currentNode()) |cn| {
                        if (cn.tag_id.isHeading()) _ = self.popOpen();
                    }
                    _ = try self.insertElement(st, .html);
                } else if (fl.is_head_in_body) {
                    try self.modeInHead(token);
                } else switch (st.tag_id) {
                    .html => try self.mergeAttrs(self.doc.html, st.attrs),
                    .body => {
                        try self.mergeAttrs(self.doc.body, st.attrs);
                        self.frameset_ok = false;
                    },
                    .pre, .listing => {
                        self.closePIfInButtonScope();
                        _ = try self.insertElement(st, .html);
                        self.frameset_ok = false;
                    },
                    .li => {
                        self.frameset_ok = false;
                        var i = self.open_elements.items.len;
                        while (i > 0) {
                            i -= 1;
                            const n = self.open_elements.items[i];
                            if (n.tag_id == .li) {
                                self.popUntilTagId(.li);
                                break;
                            }
                            if (n.tag_id.isSpecial() and n.tag_id != .address and n.tag_id != .div and n.tag_id != .p) break;
                        }
                        self.closePIfInButtonScope();
                        _ = try self.insertElement(st, .html);
                    },
                    .dd, .dt => {
                        self.frameset_ok = false;
                        var i = self.open_elements.items.len;
                        while (i > 0) {
                            i -= 1;
                            const n = self.open_elements.items[i];
                            if (n.tag_id == .dd or n.tag_id == .dt) {
                                self.popUntilTagId(n.tag_id);
                                break;
                            }
                            if (n.tag_id.isSpecial() and n.tag_id != .address and n.tag_id != .div and n.tag_id != .p) break;
                        }
                        self.closePIfInButtonScope();
                        _ = try self.insertElement(st, .html);
                    },
                    .plaintext => {
                        self.closePIfInButtonScope();
                        _ = try self.insertElement(st, .html);
                        self.tokenizer.setState(.plaintext);
                    },
                    .button => {
                        if (self.hasInScopeId(.button)) self.popUntilTagId(.button);
                        try self.reconstructActiveFormatting();
                        _ = try self.insertElement(st, .html);
                        self.frameset_ok = false;
                    },
                    .a => {
                        if (self.findActiveFormatting("a")) |_| {
                            try self.runAdoptionAgency("a");
                        }
                        try self.reconstructActiveFormatting();
                        const el = try self.insertElement(st, .html);
                        try self.pushActiveFormatting(el);
                    },
                    .table => {
                        if (self.doc.quirks_mode != .quirks) self.closePIfInButtonScope();
                        _ = try self.insertElement(st, .html);
                        self.frameset_ok = false;
                        self.mode = .in_table;
                    },
                    .textarea => {
                        _ = try self.insertElement(st, .html);
                        self.tokenizer.setState(.rcdata);
                        self.original_mode = self.mode;
                        self.frameset_ok = false;
                        self.mode = .text;
                    },
                    .xmp, .iframe, .noembed => {
                        if (st.tag_id == .xmp) self.closePIfInButtonScope();
                        try self.reconstructActiveFormatting();
                        self.frameset_ok = false;
                        _ = try self.insertElement(st, .html);
                        self.tokenizer.setState(.rawtext);
                        self.original_mode = self.mode;
                        self.mode = .text;
                    },
                    .select => {
                        try self.reconstructActiveFormatting();
                        _ = try self.insertElement(st, .html);
                        self.frameset_ok = false;
                        self.mode = .in_select;
                    },
                    .optgroup, .option => {
                        if (self.currentNode()) |cn| {
                            if (cn.tag_id == .option) _ = self.popOpen();
                        }
                        try self.reconstructActiveFormatting();
                        _ = try self.insertElement(st, .html);
                    },
                    .math => {
                        try self.reconstructActiveFormatting();
                        if (st.self_closing) {
                            _ = try self.insertVoidElement(st, .mathml);
                        } else {
                            _ = try self.insertElement(st, .mathml);
                        }
                    },
                    .svg => {
                        try self.reconstructActiveFormatting();
                        if (st.self_closing) {
                            _ = try self.insertVoidElement(st, .svg);
                        } else {
                            _ = try self.insertElement(st, .svg);
                        }
                    },
                    else => {
                        try self.reconstructActiveFormatting();
                        _ = try self.insertElement(st, .html);
                    },
                }
            },
            .end_tag => |et| {
                const fl = et.tag_id.flags();
                if (fl.is_formatting or et.tag_id == .a) {
                    try self.runAdoptionAgency(et.name);
                } else if (fl.is_heading) {
                    if (self.hasAnyHeadingInScope()) {
                        while (self.open_elements.items.len > 1) {
                            const popped = self.popOpen().?;
                            if (popped.tag_id.isHeading()) break;
                        }
                    }
                } else switch (et.tag_id) {
                    .template => try self.modeInHead(token),
                    .body => {
                        if (self.hasInScopeId(.body)) self.mode = .after_body;
                    },
                    .html => {
                        if (self.hasInScopeId(.body)) {
                            self.mode = .after_body;
                            try self.processToken(token);
                        }
                    },
                    .p => {
                        if (!self.hasInButtonScopeId(.p)) {
                            _ = try self.insertElement(.{ .name = "p", .tag_id = .p }, .html);
                        }
                        self.popUntilTagId(.p);
                    },
                    .br => {
                        try self.reconstructActiveFormatting();
                        _ = try self.insertVoidElement(.{ .name = "br", .tag_id = .br }, .html);
                        self.frameset_ok = false;
                    },
                    else => {
                        // Any other end tag (§13.2.6.4.7)
                        var i = self.open_elements.items.len;
                        while (i > 0) {
                            i -= 1;
                            const n = self.open_elements.items[i];
                            const matched = if (et.tag_id != .unknown)
                                n.tag_id == et.tag_id
                            else
                                n.tag_id == .unknown and std.mem.eql(u8, n.tag_name, et.name);
                            if (matched) {
                                self.open_elements.items.len = i;
                                break;
                            }
                            if (n.tag_id.isSpecial()) break;
                        }
                    },
                }
            },
            .eof => {},
        }
    }

    fn modeText(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .text => |t| try self.insertText(t),
            .end_tag => {
                _ = self.popOpen();
                self.mode = self.original_mode;
            },
            .eof => {
                _ = self.popOpen();
                self.mode = self.original_mode;
            },
            else => {},
        }
    }

    fn modeInTable(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .doctype => {},
            .comment => |c| try self.insertComment(c),
            .text => |t| {
                if (isAllAsciiWs(t)) {
                    try self.insertText(t);
                    return;
                }
                self.foster_parenting = true;
                try self.modeInBody(token);
                self.foster_parenting = false;
            },
            .start_tag => |st| {
                if (std.mem.eql(u8, st.name, "caption")) {
                    self.clearStackToTableContext();
                    try self.pushFormattingMarker();
                    _ = try self.insertElement(st, .html);
                    self.mode = .in_caption;
                } else if (std.mem.eql(u8, st.name, "colgroup")) {
                    self.clearStackToTableContext();
                    _ = try self.insertElement(st, .html);
                    self.mode = .in_column_group;
                } else if (std.mem.eql(u8, st.name, "col")) {
                    self.clearStackToTableContext();
                    _ = try self.insertElement(.{ .name = "colgroup" }, .html);
                    self.mode = .in_column_group;
                    try self.processToken(token);
                } else if (isTagIn(st.name, &.{ "tbody", "tfoot", "thead" })) {
                    self.clearStackToTableContext();
                    _ = try self.insertElement(st, .html);
                    self.mode = .in_table_body;
                } else if (isTagIn(st.name, &.{ "td", "th", "tr" })) {
                    self.clearStackToTableContext();
                    _ = try self.insertElement(.{ .name = "tbody" }, .html);
                    self.mode = .in_table_body;
                    try self.processToken(token);
                } else if (std.mem.eql(u8, st.name, "table")) {
                    if (self.hasInTableScope("table")) {
                        self.popUntilTag("table");
                        self.resetInsertionMode();
                        try self.processToken(token);
                    }
                } else if (isTagIn(st.name, &.{ "style", "script", "template" })) {
                    try self.modeInHead(token);
                } else {
                    self.foster_parenting = true;
                    try self.modeInBody(token);
                    self.foster_parenting = false;
                }
            },
            .end_tag => |et| {
                if (std.mem.eql(u8, et.name, "table")) {
                    if (self.hasInTableScope("table")) {
                        self.popUntilTag("table");
                        self.resetInsertionMode();
                    }
                } else if (std.mem.eql(u8, et.name, "template")) {
                    try self.modeInHead(token);
                } else if (isTagIn(et.name, &.{ "body", "caption", "col", "colgroup", "html", "tbody", "td", "tfoot", "th", "thead", "tr" })) {
                    // ignore
                } else {
                    self.foster_parenting = true;
                    try self.modeInBody(token);
                    self.foster_parenting = false;
                }
            },
            .eof => {},
        }
    }

    fn modeInCaption(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .end_tag => |et| {
                if (std.mem.eql(u8, et.name, "caption")) {
                    if (self.hasInTableScope("caption")) {
                        self.popUntilTag("caption");
                        self.clearActiveFormattingToMarker();
                        self.mode = .in_table;
                    }
                    return;
                }
                if (std.mem.eql(u8, et.name, "table")) {
                    if (self.hasInTableScope("caption")) {
                        self.popUntilTag("caption");
                        self.clearActiveFormattingToMarker();
                        self.mode = .in_table;
                        try self.processToken(token);
                    }
                    return;
                }
                try self.modeInBody(token);
            },
            .start_tag => |st| {
                if (isTagIn(st.name, &.{ "caption", "col", "colgroup", "tbody", "td", "tfoot", "th", "thead", "tr" })) {
                    if (self.hasInTableScope("caption")) {
                        self.popUntilTag("caption");
                        self.clearActiveFormattingToMarker();
                        self.mode = .in_table;
                        try self.processToken(token);
                    }
                    return;
                }
                try self.modeInBody(token);
            },
            else => try self.modeInBody(token),
        }
    }

    fn modeInColumnGroup(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .text => |t| {
                const ws_len = leadingAsciiWsLen(t);
                if (ws_len > 0) try self.insertText(t[0..ws_len]);
                if (ws_len < t.len) {
                    self.popTag("colgroup");
                    self.mode = .in_table;
                    try self.processToken(.{ .text = t[ws_len..] });
                }
            },
            .comment => |c| try self.insertComment(c),
            .start_tag => |st| {
                if (std.mem.eql(u8, st.name, "col")) {
                    _ = try self.insertVoidElement(st, .html);
                } else {
                    self.popTag("colgroup");
                    self.mode = .in_table;
                    try self.processToken(token);
                }
            },
            .end_tag => |et| {
                if (std.mem.eql(u8, et.name, "colgroup")) {
                    self.popTag("colgroup");
                    self.mode = .in_table;
                } else if (!std.mem.eql(u8, et.name, "col")) {
                    self.popTag("colgroup");
                    self.mode = .in_table;
                    try self.processToken(token);
                }
            },
            else => {},
        }
    }

    fn modeInTableBody(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .start_tag => |st| {
                if (std.mem.eql(u8, st.name, "tr")) {
                    self.clearStackToTableBodyContext();
                    _ = try self.insertElement(st, .html);
                    self.mode = .in_row;
                } else if (isTagIn(st.name, &.{ "th", "td" })) {
                    self.clearStackToTableBodyContext();
                    _ = try self.insertElement(.{ .name = "tr" }, .html);
                    self.mode = .in_row;
                    try self.processToken(token);
                } else if (isTagIn(st.name, &.{ "caption", "col", "colgroup", "tbody", "tfoot", "thead" })) {
                    self.clearStackToTableBodyContext();
                    _ = self.popOpen();
                    self.mode = .in_table;
                    try self.processToken(token);
                } else {
                    try self.modeInTable(token);
                }
            },
            .end_tag => |et| {
                if (isTagIn(et.name, &.{ "tbody", "tfoot", "thead" })) {
                    if (self.hasInTableScope(et.name)) {
                        self.clearStackToTableBodyContext();
                        _ = self.popOpen();
                        self.mode = .in_table;
                    }
                } else if (std.mem.eql(u8, et.name, "table")) {
                    self.clearStackToTableBodyContext();
                    _ = self.popOpen();
                    self.mode = .in_table;
                    try self.processToken(token);
                } else {
                    try self.modeInTable(token);
                }
            },
            else => try self.modeInTable(token),
        }
    }

    fn modeInRow(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .start_tag => |st| {
                if (isTagIn(st.name, &.{ "th", "td" })) {
                    self.clearStackToTableRowContext();
                    _ = try self.insertElement(st, .html);
                    self.mode = .in_cell;
                    try self.pushFormattingMarker();
                } else if (isTagIn(st.name, &.{ "caption", "col", "colgroup", "tbody", "tfoot", "thead", "tr" })) {
                    if (self.hasInTableScope("tr")) {
                        self.clearStackToTableRowContext();
                        _ = self.popOpen();
                        self.mode = .in_table_body;
                        try self.processToken(token);
                    }
                } else {
                    try self.modeInTable(token);
                }
            },
            .end_tag => |et| {
                if (std.mem.eql(u8, et.name, "tr")) {
                    if (self.hasInTableScope("tr")) {
                        self.clearStackToTableRowContext();
                        _ = self.popOpen();
                        self.mode = .in_table_body;
                    }
                } else if (isTagIn(et.name, &.{ "table", "tbody", "tfoot", "thead" })) {
                    if (self.hasInTableScope("tr")) {
                        self.clearStackToTableRowContext();
                        _ = self.popOpen();
                        self.mode = .in_table_body;
                        try self.processToken(token);
                    }
                } else {
                    try self.modeInTable(token);
                }
            },
            else => try self.modeInTable(token),
        }
    }

    fn modeInCell(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .end_tag => |et| {
                if (isTagIn(et.name, &.{ "td", "th" })) {
                    if (self.hasInTableScope(et.name)) {
                        self.popUntilTag(et.name);
                        self.clearActiveFormattingToMarker();
                        self.mode = .in_row;
                    }
                } else if (isTagIn(et.name, &.{ "table", "tbody", "tfoot", "thead", "tr" })) {
                    self.closeCell();
                    try self.processToken(token);
                } else {
                    try self.modeInBody(token);
                }
            },
            .start_tag => |st| {
                if (isTagIn(st.name, &.{ "caption", "col", "colgroup", "tbody", "td", "tfoot", "th", "thead", "tr" })) {
                    self.closeCell();
                    try self.processToken(token);
                } else {
                    try self.modeInBody(token);
                }
            },
            else => try self.modeInBody(token),
        }
    }

    fn modeInSelect(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .text => |t| try self.insertText(t),
            .comment => |c| try self.insertComment(c),
            .start_tag => |st| {
                if (std.mem.eql(u8, st.name, "option")) {
                    if (self.currentNode()) |cn| {
                        if (std.mem.eql(u8, cn.tag_name, "option")) _ = self.popOpen();
                    }
                    _ = try self.insertElement(st, .html);
                } else if (std.mem.eql(u8, st.name, "optgroup")) {
                    if (self.currentNode()) |cn| {
                        if (std.mem.eql(u8, cn.tag_name, "option")) _ = self.popOpen();
                    }
                    if (self.currentNode()) |cn| {
                        if (std.mem.eql(u8, cn.tag_name, "optgroup")) _ = self.popOpen();
                    }
                    _ = try self.insertElement(st, .html);
                } else if (std.mem.eql(u8, st.name, "select")) {
                    self.popUntilTag("select");
                    self.resetInsertionMode();
                } else if (isTagIn(st.name, &.{ "input", "keygen", "textarea" })) {
                    self.popUntilTag("select");
                    self.resetInsertionMode();
                    try self.processToken(token);
                }
            },
            .end_tag => |et| {
                if (std.mem.eql(u8, et.name, "optgroup")) {
                    if (self.currentNode()) |cn| {
                        if (std.mem.eql(u8, cn.tag_name, "option")) _ = self.popOpen();
                    }
                    if (self.currentNode()) |cn| {
                        if (std.mem.eql(u8, cn.tag_name, "optgroup")) _ = self.popOpen();
                    }
                } else if (std.mem.eql(u8, et.name, "option")) {
                    if (self.currentNode()) |cn| {
                        if (std.mem.eql(u8, cn.tag_name, "option")) _ = self.popOpen();
                    }
                } else if (std.mem.eql(u8, et.name, "select")) {
                    self.popUntilTag("select");
                    self.resetInsertionMode();
                }
            },
            else => {},
        }
    }

    fn modeInTemplate(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .end_tag => |et| {
                if (std.mem.eql(u8, et.name, "template")) {
                    try self.modeInHead(token);
                }
            },
            .eof => {
                if (self.hasOpenTag("template")) {
                    self.popUntilTag("template");
                    self.clearActiveFormattingToMarker();
                    if (self.template_modes.items.len > 0) _ = self.template_modes.pop();
                    self.resetInsertionMode();
                }
            },
            else => try self.modeInBody(token),
        }
    }

    fn modeAfterBody(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .comment => |c| {
                if (self.doc.html) |h| {
                    const cn = try self.doc.createComment(c);
                    h.appendChild(cn);
                }
            },
            .text => |t| {
                if (isAllAsciiWs(t)) {
                    try self.modeInBody(token);
                } else {
                    self.mode = .in_body;
                    try self.processToken(token);
                }
            },
            .end_tag => |et| {
                if (std.mem.eql(u8, et.name, "html")) {
                    self.mode = .after_after_body;
                } else {
                    self.mode = .in_body;
                    try self.processToken(token);
                }
            },
            .eof => {},
            else => {
                self.mode = .in_body;
                try self.processToken(token);
            },
        }
    }

    fn modeInFrameset(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .comment => |c| try self.insertComment(c),
            .start_tag => |st| {
                if (std.mem.eql(u8, st.name, "frameset")) {
                    _ = try self.insertElement(st, .html);
                } else if (std.mem.eql(u8, st.name, "frame")) {
                    _ = try self.insertVoidElement(st, .html);
                }
            },
            .end_tag => |et| {
                if (std.mem.eql(u8, et.name, "frameset")) {
                    if (self.open_elements.items.len > 1) _ = self.popOpen();
                    if (self.currentNode()) |cn| {
                        if (!std.mem.eql(u8, cn.tag_name, "frameset")) self.mode = .after_frameset;
                    }
                }
            },
            else => {},
        }
    }

    fn modeAfterFrameset(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .comment => |c| try self.insertComment(c),
            .end_tag => |et| {
                if (std.mem.eql(u8, et.name, "html")) self.mode = .after_after_body;
            },
            else => {},
        }
    }

    fn modeAfterAfterBody(self: *TreeBuilder, token: tok.Token) !void {
        switch (token) {
            .comment => |c| {
                const cn = try self.doc.createComment(c);
                self.doc.root.appendChild(cn);
            },
            .eof => {},
            else => {
                self.mode = .in_body;
                try self.processToken(token);
            },
        }
    }

    fn processForeignContent(self: *TreeBuilder, token: tok.Token) !void {
        const cn = self.currentNode() orelse return;
        switch (token) {
            .text => |t| {
                const clean = try replaceNulWithFffd(self.doc.allocator(), t);
                try self.insertText(clean);
            },
            .comment => |c| try self.insertComment(c),
            .doctype => {},
            .start_tag => |st| {
                if (isForeignBreakoutTag(st.name)) {
                    while (self.open_elements.items.len > 1) {
                        const top = self.currentNode().?;
                        if (top.namespace == .html) break;
                        _ = self.popOpen();
                    }
                    try self.processToken(token);
                    return;
                }
                const adjusted_name = if (cn.namespace == .svg) adjustSvgTagName(st.name) else st.name;
                var adj_st = st;
                adj_st.name = adjusted_name;
                if (st.self_closing) {
                    _ = try self.insertVoidElement(adj_st, cn.namespace);
                } else {
                    _ = try self.insertElement(adj_st, cn.namespace);
                }
            },
            .end_tag => |et| {
                var i = self.open_elements.items.len;
                while (i > 0) {
                    i -= 1;
                    const n = self.open_elements.items[i];
                    if (std.ascii.eqlIgnoreCase(n.tag_name, et.name)) {
                        self.open_elements.items.len = i;
                        return;
                    }
                    if (n.namespace == .html) break;
                }
            },
            .eof => {},
        }
    }

    // --- Adoption Agency Algorithm (§13.2.6.4.7 simplified conforming core) ---
    fn runAdoptionAgency(self: *TreeBuilder, subject: []const u8) !void {
        if (self.currentNode()) |cn| {
            if (std.mem.eql(u8, cn.tag_name, subject) and self.findActiveFormattingNode(cn) == null) {
                _ = self.popOpen();
                return;
            }
        }

        var outer: usize = 0;
        while (outer < limits.MAX_ADOPTION_OUTER_LOOPS) : (outer += 1) {
            const fmt_idx = self.findActiveFormatting(subject) orelse return;
            const fmt_el = self.active_formatting.items[fmt_idx].element;
            const fmt_open_idx = self.findOpenNode(fmt_el) orelse {
                _ = self.active_formatting.orderedRemove(fmt_idx);
                return;
            };
            if (!self.hasInScope(subject)) return;

            // Find furthest block after fmt_open_idx
            var furthest_idx: ?usize = null;
            for (fmt_open_idx + 1..self.open_elements.items.len) |idx| {
                if (isSpecialTag(self.open_elements.items[idx].tag_name)) {
                    furthest_idx = idx;
                    break;
                }
            }
            if (furthest_idx == null) {
                self.open_elements.items.len = fmt_open_idx;
                _ = self.active_formatting.orderedRemove(fmt_idx);
                return;
            }

            const furthest_block = self.open_elements.items[furthest_idx.?];
            const common_ancestor = if (fmt_open_idx > 0) self.open_elements.items[fmt_open_idx - 1] else self.doc.root;

            var node_idx = furthest_idx.?;
            var last_node = furthest_block;
            var inner: usize = 0;
            while (node_idx > fmt_open_idx) {
                inner += 1;
                node_idx -= 1;
                const node = self.open_elements.items[node_idx];
                if (node == fmt_el) break;

                const af_idx = self.findActiveFormattingNode(node);
                if (inner > limits.MAX_ADOPTION_INNER_LOOPS and af_idx != null) {
                    _ = self.active_formatting.orderedRemove(af_idx.?);
                    continue;
                }
                if (af_idx == null) {
                    _ = self.open_elements.orderedRemove(node_idx);
                    continue;
                }

                const cloned = try self.cloneElementShallow(node);
                self.active_formatting.items[af_idx.?] = .{ .element = cloned };
                self.open_elements.items[node_idx] = cloned;
                cloned.appendChild(last_node);
                last_node = cloned;
            }

            common_ancestor.appendChild(last_node);

            const new_fmt = try self.cloneElementShallow(fmt_el);
            while (furthest_block.first_child) |ch| {
                new_fmt.appendChild(ch);
            }
            furthest_block.appendChild(new_fmt);

            _ = self.active_formatting.orderedRemove(fmt_idx);
            try self.pushActiveFormatting(new_fmt);
            _ = self.open_elements.orderedRemove(fmt_open_idx);
            if (self.findOpenNode(furthest_block)) |fb_idx| {
                try self.open_elements.insert(self.doc.allocator(), fb_idx + 1, new_fmt);
            }
        }
    }

    fn reconstructActiveFormatting(self: *TreeBuilder) !void {
        if (self.active_formatting.items.len == 0) return;
        const last = self.active_formatting.items[self.active_formatting.items.len - 1];
        if (last == .marker) return;
        if (self.findOpenNode(last.element) != null) return;

        var idx = self.active_formatting.items.len - 1;
        while (idx > 0) {
            const prev = self.active_formatting.items[idx - 1];
            if (prev == .marker or self.findOpenNode(prev.element) != null) break;
            idx -= 1;
        }
        while (idx < self.active_formatting.items.len) : (idx += 1) {
            const entry = self.active_formatting.items[idx];
            if (entry == .marker) continue;
            const cloned = try self.cloneElementShallow(entry.element);
            self.appendToCurrentLocation(cloned);
            try self.pushOpen(cloned);
            self.active_formatting.items[idx] = .{ .element = cloned };
        }
    }

    // --- DOM & Stack Helpers ---
    fn insertImplicitHtml(self: *TreeBuilder) !void {
        const el = try self.doc.createElementOwned("html", .html, .html);
        self.doc.root.appendChild(el);
        self.doc.html = el;
        try self.pushOpen(el);
    }

    fn insertImplicitHead(self: *TreeBuilder) !void {
        const el = try self.doc.createElementOwned("head", .head, .html);
        self.appendToCurrentLocation(el);
        self.doc.head = el;
        try self.pushOpen(el);
    }

    fn insertImplicitBody(self: *TreeBuilder) !void {
        const el = try self.doc.createElementOwned("body", .body, .html);
        self.appendToCurrentLocation(el);
        self.doc.body = el;
        try self.pushOpen(el);
    }

    fn createElementFromTag(self: *TreeBuilder, st: tok.TagToken, ns: Namespace) !*Node {
        const tid = if (st.tag_id != .unknown) st.tag_id else tags.fromLower(st.name);
        const el = try self.doc.createElementOwned(st.name, tid, ns);
        if (st.attrs.len > 0) {
            const dst = try self.doc.allocAttrs(st.attrs.len);
            if (ns == .svg) {
                for (st.attrs, 0..) |a, idx| {
                    dst[idx] = .{ .name = adjustSvgAttrName(a.name), .value = a.value };
                }
            } else {
                for (st.attrs, 0..) |a, idx| {
                    dst[idx] = .{ .name = a.name, .value = a.value };
                }
            }
            el.attrs = .fromOwnedSlice(dst);
        }
        return el;
    }

    fn insertElement(self: *TreeBuilder, st: tok.TagToken, ns: Namespace) !*Node {
        const el = try self.createElementFromTag(st, ns);
        self.appendToCurrentLocation(el);
        try self.pushOpen(el);
        return el;
    }

    fn insertVoidElement(self: *TreeBuilder, st: tok.TagToken, ns: Namespace) !*Node {
        const el = try self.createElementFromTag(st, ns);
        self.appendToCurrentLocation(el);
        return el;
    }

    fn insertComment(self: *TreeBuilder, text: []const u8) !void {
        const cn = try self.doc.createCommentOwned(text);
        self.appendToCurrentLocation(cn);
    }

    fn insertText(self: *TreeBuilder, text: []const u8) !void {
        if (text.len == 0) return;
        if (self.foster_parenting) {
            if (self.fosterTarget()) |ft| {
                const tn = try self.doc.createTextOwned(text);
                ft.parent.insertBefore(tn, ft.before);
                return;
            }
        }
        const target = self.appropriateInsertParent();
        try self.doc.appendTextOwned(target, text);
    }

    const FosterTarget = struct { parent: *Node, before: ?*Node };

    fn fosterTarget(self: *const TreeBuilder) ?FosterTarget {
        var i = self.open_elements.items.len;
        while (i > 0) {
            i -= 1;
            const n = self.open_elements.items[i];
            if (std.mem.eql(u8, n.tag_name, "table")) {
                if (n.parent) |p| return .{ .parent = p, .before = n };
                if (i > 0) return .{ .parent = self.open_elements.items[i - 1], .before = null };
            }
        }
        return null;
    }

    fn appropriateInsertParent(self: *const TreeBuilder) *Node {
        const cur = self.currentNode() orelse return self.doc.root;
        if (cur.template_content) |tc| return tc;
        return cur;
    }

    fn appendToCurrentLocation(self: *TreeBuilder, node: *Node) void {
        if (self.foster_parenting) {
            if (self.fosterTarget()) |ft| {
                ft.parent.insertBefore(node, ft.before);
                return;
            }
        }
        const parent = self.appropriateInsertParent();
        parent.appendChild(node);
    }

    fn mergeAttrs(self: *TreeBuilder, target_opt: ?*Node, attrs: []const tok.RawAttr) !void {
        const target = target_opt orelse return;
        for (attrs) |a| {
            if (!target.hasAttribute(a.name)) {
                try target.setAttribute(self.doc, a.name, a.value);
            }
        }
    }

    fn cloneElementShallow(self: *TreeBuilder, src: *const Node) !*Node {
        const el = try self.doc.createElementOwned(src.tag_name, src.tag_id, src.namespace);
        if (src.attrs.items.len > 0) {
            const alloc = self.doc.allocator();
            try el.attrs.ensureTotalCapacityPrecise(alloc, src.attrs.items.len);
            el.attrs.appendSliceAssumeCapacity(src.attrs.items);
        }
        return el;
    }

    fn pushOpen(self: *TreeBuilder, node: *Node) !void {
        if (self.open_elements.items.len >= limits.MAX_OPEN_ELEMENTS) return;
        try self.open_elements.append(self.doc.allocator(), node);
    }

    fn popOpen(self: *TreeBuilder) ?*Node {
        if (self.open_elements.items.len == 0) return null;
        return self.open_elements.pop();
    }

    fn popTag(self: *TreeBuilder, tag: []const u8) void {
        if (self.currentNode()) |cn| {
            if (std.mem.eql(u8, cn.tag_name, tag)) _ = self.popOpen();
        }
    }

    fn popUntilTag(self: *TreeBuilder, tag: []const u8) void {
        while (self.open_elements.items.len > 1) {
            const popped = self.popOpen().?;
            if (std.mem.eql(u8, popped.tag_name, tag)) break;
        }
    }

    fn removeOpenNode(self: *TreeBuilder, target_opt: ?*Node) void {
        const target = target_opt orelse return;
        if (self.findOpenNode(target)) |idx| {
            _ = self.open_elements.orderedRemove(idx);
        }
    }

    fn findOpenNode(self: *const TreeBuilder, target: *const Node) ?usize {
        var i = self.open_elements.items.len;
        while (i > 0) {
            i -= 1;
            if (self.open_elements.items[i] == target) return i;
        }
        return null;
    }

    fn hasOpenTag(self: *const TreeBuilder, tag: []const u8) bool {
        for (self.open_elements.items) |n| {
            if (std.mem.eql(u8, n.tag_name, tag)) return true;
        }
        return false;
    }

    fn hasInScope(self: *const TreeBuilder, tag: []const u8) bool {
        var i = self.open_elements.items.len;
        while (i > 0) {
            i -= 1;
            const n = self.open_elements.items[i];
            if (std.mem.eql(u8, n.tag_name, tag)) return true;
            if (isScopeBarrier(n.tag_name)) return false;
        }
        return false;
    }

    fn hasInButtonScope(self: *const TreeBuilder, tag: []const u8) bool {
        var i = self.open_elements.items.len;
        while (i > 0) {
            i -= 1;
            const n = self.open_elements.items[i];
            if (std.mem.eql(u8, n.tag_name, tag)) return true;
            if (std.mem.eql(u8, n.tag_name, "button") or isScopeBarrier(n.tag_name)) return false;
        }
        return false;
    }

    fn hasInTableScope(self: *const TreeBuilder, tag: []const u8) bool {
        var i = self.open_elements.items.len;
        while (i > 0) {
            i -= 1;
            const n = self.open_elements.items[i];
            if (std.mem.eql(u8, n.tag_name, tag)) return true;
            if (isTagIn(n.tag_name, &.{ "html", "table", "template" })) return false;
        }
        return false;
    }

    fn popUntilTagId(self: *TreeBuilder, id: TagId) void {
        while (self.open_elements.items.len > 1) {
            const popped = self.popOpen().?;
            if (popped.tag_id == id) break;
        }
    }

    fn hasInScopeId(self: *const TreeBuilder, id: TagId) bool {
        var i = self.open_elements.items.len;
        while (i > 0) {
            i -= 1;
            const n = self.open_elements.items[i];
            if (n.tag_id == id) return true;
            if (n.tag_id.isScopeBarrier()) return false;
        }
        return false;
    }

    fn hasInButtonScopeId(self: *const TreeBuilder, id: TagId) bool {
        var i = self.open_elements.items.len;
        while (i > 0) {
            i -= 1;
            const n = self.open_elements.items[i];
            if (n.tag_id == id) return true;
            if (n.tag_id == .button or n.tag_id.isScopeBarrier()) return false;
        }
        return false;
    }

    fn hasAnyHeadingInScope(self: *const TreeBuilder) bool {
        var i = self.open_elements.items.len;
        while (i > 0) {
            i -= 1;
            const n = self.open_elements.items[i];
            if (n.tag_id.isHeading()) return true;
            if (n.tag_id.isScopeBarrier()) return false;
        }
        return false;
    }

    inline fn closePIfInButtonScope(self: *TreeBuilder) void {
        if (self.hasInButtonScopeId(.p)) self.popUntilTagId(.p);
    }

    fn closeCell(self: *TreeBuilder) void {
        if (self.hasInTableScope("td")) {
            self.popUntilTag("td");
        } else if (self.hasInTableScope("th")) {
            self.popUntilTag("th");
        }
        self.clearActiveFormattingToMarker();
        self.mode = .in_row;
    }

    fn clearStackToTableContext(self: *TreeBuilder) void {
        while (self.open_elements.items.len > 1) {
            const cn = self.currentNode().?;
            if (isTagIn(cn.tag_name, &.{ "table", "template", "html" })) break;
            _ = self.popOpen();
        }
    }

    fn clearStackToTableBodyContext(self: *TreeBuilder) void {
        while (self.open_elements.items.len > 1) {
            const cn = self.currentNode().?;
            if (isTagIn(cn.tag_name, &.{ "tbody", "tfoot", "thead", "template", "html" })) break;
            _ = self.popOpen();
        }
    }

    fn clearStackToTableRowContext(self: *TreeBuilder) void {
        while (self.open_elements.items.len > 1) {
            const cn = self.currentNode().?;
            if (isTagIn(cn.tag_name, &.{ "tr", "template", "html" })) break;
            _ = self.popOpen();
        }
    }

    fn resetInsertionMode(self: *TreeBuilder) void {
        var i = self.open_elements.items.len;
        while (i > 0) {
            i -= 1;
            const n = self.open_elements.items[i];
            if (std.mem.eql(u8, n.tag_name, "select")) {
                self.mode = .in_select;
                return;
            } else if (std.mem.eql(u8, n.tag_name, "td") or std.mem.eql(u8, n.tag_name, "th")) {
                self.mode = .in_cell;
                return;
            } else if (std.mem.eql(u8, n.tag_name, "tr")) {
                self.mode = .in_row;
                return;
            } else if (isTagIn(n.tag_name, &.{ "tbody", "thead", "tfoot" })) {
                self.mode = .in_table_body;
                return;
            } else if (std.mem.eql(u8, n.tag_name, "caption")) {
                self.mode = .in_caption;
                return;
            } else if (std.mem.eql(u8, n.tag_name, "colgroup")) {
                self.mode = .in_column_group;
                return;
            } else if (std.mem.eql(u8, n.tag_name, "table")) {
                self.mode = .in_table;
                return;
            } else if (std.mem.eql(u8, n.tag_name, "template")) {
                self.mode = if (self.template_modes.items.len > 0)
                    self.template_modes.items[self.template_modes.items.len - 1]
                else
                    .in_template;
                return;
            } else if (std.mem.eql(u8, n.tag_name, "head")) {
                self.mode = .in_head;
                return;
            } else if (std.mem.eql(u8, n.tag_name, "body")) {
                self.mode = .in_body;
                return;
            } else if (std.mem.eql(u8, n.tag_name, "frameset")) {
                self.mode = .in_frameset;
                return;
            }
        }
        self.mode = .in_body;
    }

    fn pushFormattingMarker(self: *TreeBuilder) !void {
        if (self.active_formatting.items.len >= limits.MAX_ACTIVE_FORMATTING) return;
        try self.active_formatting.append(self.doc.allocator(), .marker);
    }

    fn pushActiveFormatting(self: *TreeBuilder, el: *Node) !void {
        if (self.active_formatting.items.len >= limits.MAX_ACTIVE_FORMATTING) return;
        try self.active_formatting.append(self.doc.allocator(), .{ .element = el });
    }

    fn clearActiveFormattingToMarker(self: *TreeBuilder) void {
        while (self.active_formatting.items.len > 0) {
            const top = self.active_formatting.pop().?;
            if (top == .marker) break;
        }
    }

    fn findActiveFormatting(self: *const TreeBuilder, tag: []const u8) ?usize {
        var i = self.active_formatting.items.len;
        while (i > 0) {
            i -= 1;
            switch (self.active_formatting.items[i]) {
                .marker => return null,
                .element => |el| if (std.mem.eql(u8, el.tag_name, tag)) return i,
            }
        }
        return null;
    }

    fn findActiveFormattingNode(self: *const TreeBuilder, target: *const Node) ?usize {
        var i = self.active_formatting.items.len;
        while (i > 0) {
            i -= 1;
            switch (self.active_formatting.items[i]) {
                .marker => {},
                .element => |el| if (el == target) return i,
            }
        }
        return null;
    }
};

// --- Classification helpers ---
fn detectQuirksMode(dt: tok.DoctypeToken) dom.QuirksMode {
    if (dt.force_quirks) return .quirks;
    const name = dt.name orelse return .quirks;
    if (!std.mem.eql(u8, name, "html")) return .quirks;
    if (dt.public_id) |pid| {
        if (std.ascii.startsWithIgnoreCase(pid, "-//W3C//DTD HTML 4.01 Transitional//") or
            std.ascii.startsWithIgnoreCase(pid, "-//W3C//DTD HTML 4.01 Frameset//"))
        {
            return if (dt.system_id == null) .quirks else .limited_quirks;
        }
        if (std.ascii.startsWithIgnoreCase(pid, "-//W3C//DTD XHTML 1.0 Transitional//") or
            std.ascii.startsWithIgnoreCase(pid, "-//W3C//DTD XHTML 1.0 Frameset//"))
        {
            return .limited_quirks;
        }
        if (std.ascii.startsWithIgnoreCase(pid, "-//W3C//DTD HTML 4.0 Transitional//") or
            std.ascii.startsWithIgnoreCase(pid, "-//W3C//DTD HTML 3.2"))
        {
            return .quirks;
        }
    }
    return .no_quirks;
}

pub inline fn isVoidTag(name: []const u8) bool {
    return tags.fromLower(name).isVoid();
}

fn isHeadingTag(name: []const u8) bool {
    return tags.fromLower(name).isHeading();
}

fn isFormattingTag(name: []const u8) bool {
    return tags.fromLower(name).isFormatting();
}

fn isScopeBarrier(name: []const u8) bool {
    return tags.fromLower(name).isScopeBarrier();
}

fn isSpecialTag(name: []const u8) bool {
    return tags.fromLower(name).isSpecial();
}

fn isForeignBreakoutTag(name: []const u8) bool {
    return isTagIn(name, &.{
        "b",     "big",   "blockquote", "body",   "br",   "center", "code",  "dd", "div",  "dl",   "dt",
        "em",    "embed", "h1",         "h2",     "h3",   "h4",     "h5",    "h6", "head", "hr",   "i",
        "img",   "li",    "listing",    "menu",   "meta", "nobr",   "ol",    "p",  "pre",  "ruby", "s",
        "small", "span",  "strong",     "strike", "sub",  "sup",    "table", "tt", "u",    "ul",   "var",
    });
}

fn isHtmlIntegrationPoint(cn: *const Node, token: tok.Token) bool {
    if (token == .eof) return true;
    if (cn.namespace == .svg and isTagIn(cn.tag_name, &.{ "foreignObject", "desc", "title" })) {
        return true;
    }
    if (cn.namespace == .mathml and isTagIn(cn.tag_name, &.{ "mi", "mo", "mn", "ms", "mtext" })) {
        return true;
    }
    return false;
}

fn adjustSvgTagName(name: []const u8) []const u8 {
    const map = std.StaticStringMap([]const u8).initComptime(.{
        .{ "clippath", "clipPath" },
        .{ "fecolormatrix", "feColorMatrix" },
        .{ "fecomposite", "feComposite" },
        .{ "fegaussianblur", "feGaussianBlur" },
        .{ "femerge", "feMerge" },
        .{ "femergenode", "feMergeNode" },
        .{ "feoffset", "feOffset" },
        .{ "foreignobject", "foreignObject" },
        .{ "lineargradient", "linearGradient" },
        .{ "radialgradient", "radialGradient" },
        .{ "textpath", "textPath" },
    });
    return map.get(name) orelse name;
}

fn adjustSvgAttrName(name: []const u8) []const u8 {
    const map = std.StaticStringMap([]const u8).initComptime(.{
        .{ "viewbox", "viewBox" },
        .{ "preserveaspectratio", "preserveAspectRatio" },
        .{ "gradientunits", "gradientUnits" },
        .{ "gradienttransform", "gradientTransform" },
        .{ "patternunits", "patternUnits" },
        .{ "clippathunits", "clipPathUnits" },
        .{ "stddeviation", "stdDeviation" },
    });
    return map.get(name) orelse name;
}

fn isTagIn(name: []const u8, list: []const []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, name, item)) return true;
    }
    return false;
}

fn leadingAsciiWsLen(s: []const u8) usize {
    var i: usize = 0;
    while (i < s.len and tok.isAsciiWs(s[i])) : (i += 1) {}
    return i;
}

fn trimLeadingAsciiWs(s: []const u8) []const u8 {
    return s[leadingAsciiWsLen(s)..];
}

fn isAllAsciiWs(s: []const u8) bool {
    return leadingAsciiWsLen(s) == s.len;
}

fn stripNul(alloc: std.mem.Allocator, s: []const u8) ![]const u8 {
    if (std.mem.indexOfScalar(u8, s, 0) == null) return s;
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(alloc, s.len);
    for (s) |c| {
        if (c != 0) try out.append(alloc, c);
    }
    return try out.toOwnedSlice(alloc);
}

fn replaceNulWithFffd(alloc: std.mem.Allocator, s: []const u8) ![]const u8 {
    if (std.mem.indexOfScalar(u8, s, 0) == null) return s;
    var out: std.ArrayList(u8) = .empty;
    try out.ensureTotalCapacity(alloc, s.len);
    for (s) |c| {
        if (c == 0) {
            try out.appendSlice(alloc, "\u{FFFD}");
        } else {
            try out.append(alloc, c);
        }
    }
    return try out.toOwnedSlice(alloc);
}

fn toLower(alloc: std.mem.Allocator, s: []const u8) ![]u8 {
    const out = try alloc.alloc(u8, s.len);
    for (s, 0..) |c, i| out[i] = std.ascii.toLower(c);
    return out;
}
