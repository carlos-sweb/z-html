//! WHATWG HTML5 Living Standard Serializer (§13.3).
//! High-throughput serializer using O(1) `TagId` flags and 16-byte SIMD
//! chunked escaping (`@Vector(16, u8)`).

const std = @import("std");
const dom = @import("dom.zig");
const limits = @import("limits.zig");

pub const Document = dom.Document;
pub const Node = dom.Node;

const Vec16 = @Vector(16, u8);

pub fn serializeDocument(allocator: std.mem.Allocator, doc: *const Document) ![]u8 {
    return innerHtml(allocator, doc.root);
}

pub fn outerHtml(allocator: std.mem.Allocator, node: *const Node) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, 4096);
    try writeNode(&out, allocator, node, 0);
    return out.toOwnedSlice(allocator);
}

pub fn innerHtml(allocator: std.mem.Allocator, node: *const Node) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try out.ensureTotalCapacity(allocator, 4096);
    const parent = if (node.template_content) |tc| tc else node;
    var cur = parent.first_child;
    while (cur) |child| {
        try writeNode(&out, allocator, child, 0);
        cur = child.next_sibling;
    }
    return out.toOwnedSlice(allocator);
}

fn writeNode(out: *std.ArrayList(u8), alloc: std.mem.Allocator, node: *const Node, depth: usize) !void {
    if (depth > limits.MAX_TREE_DEPTH) return;

    switch (node.kind) {
        .document => {
            var cur = node.first_child;
            while (cur) |child| {
                try writeNode(out, alloc, child, depth + 1);
                cur = child.next_sibling;
            }
        },
        .doctype => {
            try out.appendSlice(alloc, "<!DOCTYPE ");
            try out.appendSlice(alloc, if (node.tag_name.len > 0) node.tag_name else "html");
            try out.append(alloc, '>');
        },
        .comment => {
            try out.appendSlice(alloc, "<!--");
            try out.appendSlice(alloc, node.data);
            try out.appendSlice(alloc, "-->");
        },
        .text => {
            const raw_parent = if (node.parent) |p|
                (p.kind == .element and p.namespace == .html and p.tag_id.isRawText())
            else
                false;
            if (raw_parent) {
                try out.appendSlice(alloc, node.data);
            } else {
                try appendEscapedText(out, alloc, node.data);
            }
        },
        .element => {
            try out.ensureUnusedCapacity(alloc, node.tag_name.len + 2);
            out.appendAssumeCapacity('<');
            out.appendSliceAssumeCapacity(node.tag_name);

            for (node.attrs.items) |a| {
                try out.ensureUnusedCapacity(alloc, a.name.len + 4);
                out.appendAssumeCapacity(' ');
                out.appendSliceAssumeCapacity(a.name);
                out.appendSliceAssumeCapacity("=\"");
                try appendEscapedAttr(out, alloc, a.value);
                try out.append(alloc, '"');
            }
            try out.append(alloc, '>');

            if (node.namespace == .html and node.tag_id.isVoid()) {
                return;
            }

            const children_owner = if (node.template_content) |tc| tc else node;
            var cur = children_owner.first_child;
            while (cur) |child| {
                try writeNode(out, alloc, child, depth + 1);
                cur = child.next_sibling;
            }

            try out.ensureUnusedCapacity(alloc, node.tag_name.len + 3);
            out.appendSliceAssumeCapacity("</");
            out.appendSliceAssumeCapacity(node.tag_name);
            out.appendAssumeCapacity('>');
        },
    }
}

fn appendEscapedText(out: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    const v_amp: Vec16 = @splat('&');
    const v_lt: Vec16 = @splat('<');
    const v_gt: Vec16 = @splat('>');
    const v_c2: Vec16 = @splat(0xC2);

    var start: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        // SIMD 16-byte scan for '&', '<', '>', 0xC2
        while (i + 16 <= s.len) {
            const chunk: Vec16 = s[i..][0..16].*;
            const mask: u16 = @bitCast((chunk == v_amp) | (chunk == v_lt) | (chunk == v_gt) | (chunk == v_c2));
            if (mask != 0) {
                i += @ctz(mask);
                break;
            }
            i += 16;
        }
        if (i >= s.len) break;

        const c = s[i];
        if (c == '&') {
            if (i > start) try out.appendSlice(alloc, s[start..i]);
            try out.appendSlice(alloc, "&amp;");
            i += 1;
            start = i;
        } else if (c == '<') {
            if (i > start) try out.appendSlice(alloc, s[start..i]);
            try out.appendSlice(alloc, "&lt;");
            i += 1;
            start = i;
        } else if (c == '>') {
            if (i > start) try out.appendSlice(alloc, s[start..i]);
            try out.appendSlice(alloc, "&gt;");
            i += 1;
            start = i;
        } else if (c == 0xC2 and i + 1 < s.len and s[i + 1] == 0xA0) {
            if (i > start) try out.appendSlice(alloc, s[start..i]);
            try out.appendSlice(alloc, "&nbsp;");
            i += 2;
            start = i;
        } else {
            i += 1;
        }
    }
    if (start < s.len) try out.appendSlice(alloc, s[start..]);
}

fn appendEscapedAttr(out: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    const v_amp: Vec16 = @splat('&');
    const v_quot: Vec16 = @splat('"');
    const v_c2: Vec16 = @splat(0xC2);

    var start: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        while (i + 16 <= s.len) {
            const chunk: Vec16 = s[i..][0..16].*;
            const mask: u16 = @bitCast((chunk == v_amp) | (chunk == v_quot) | (chunk == v_c2));
            if (mask != 0) {
                i += @ctz(mask);
                break;
            }
            i += 16;
        }
        if (i >= s.len) break;

        const c = s[i];
        if (c == '&') {
            if (i > start) try out.appendSlice(alloc, s[start..i]);
            try out.appendSlice(alloc, "&amp;");
            i += 1;
            start = i;
        } else if (c == '"') {
            if (i > start) try out.appendSlice(alloc, s[start..i]);
            try out.appendSlice(alloc, "&quot;");
            i += 1;
            start = i;
        } else if (c == 0xC2 and i + 1 < s.len and s[i + 1] == 0xA0) {
            if (i > start) try out.appendSlice(alloc, s[start..i]);
            try out.appendSlice(alloc, "&nbsp;");
            i += 2;
            start = i;
        } else {
            i += 1;
        }
    }
    if (start < s.len) try out.appendSlice(alloc, s[start..]);
}
