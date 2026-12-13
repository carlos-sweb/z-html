//! WHATWG HTML5 Living Standard Serializer (§13.3).
//! Provides `serializeDocument`, `outerHtml`, and `innerHtml`.

const std = @import("std");
const dom = @import("dom.zig");
const tree_builder = @import("tree_builder.zig");
const limits = @import("limits.zig");

pub const Document = dom.Document;
pub const Node = dom.Node;

pub fn serializeDocument(allocator: std.mem.Allocator, doc: *const Document) ![]u8 {
    return innerHtml(allocator, doc.root);
}

pub fn outerHtml(allocator: std.mem.Allocator, node: *const Node) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    try writeNode(&out, allocator, node, 0);
    return out.toOwnedSlice(allocator);
}

pub fn innerHtml(allocator: std.mem.Allocator, node: *const Node) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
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
            const raw_parent = if (node.parent) |p| isRawTextElement(p) else false;
            if (raw_parent) {
                try out.appendSlice(alloc, node.data);
            } else {
                try appendEscapedText(out, alloc, node.data);
            }
        },
        .element => {
            try out.append(alloc, '<');
            try out.appendSlice(alloc, node.tag_name);
            for (node.attrs.items) |a| {
                try out.append(alloc, ' ');
                try out.appendSlice(alloc, a.name);
                try out.appendSlice(alloc, "=\"");
                try appendEscapedAttr(out, alloc, a.value);
                try out.append(alloc, '"');
            }
            try out.append(alloc, '>');

            if (node.namespace == .html and tree_builder.isVoidTag(node.tag_name)) {
                return;
            }

            const children_owner = if (node.template_content) |tc| tc else node;
            var cur = children_owner.first_child;
            while (cur) |child| {
                try writeNode(out, alloc, child, depth + 1);
                cur = child.next_sibling;
            }

            try out.appendSlice(alloc, "</");
            try out.appendSlice(alloc, node.tag_name);
            try out.append(alloc, '>');
        },
    }
}

fn isRawTextElement(p: *const Node) bool {
    if (p.kind != .element or p.namespace != .html) return false;
    const raw_tags = [_][]const u8{
        "style", "script", "xmp", "iframe", "noembed", "noframes", "plaintext",
    };
    for (raw_tags) |t| {
        if (std.mem.eql(u8, p.tag_name, t)) return true;
    }
    return false;
}

fn appendEscapedText(out: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c == '&') {
            try out.appendSlice(alloc, "&amp;");
            i += 1;
        } else if (c == '<') {
            try out.appendSlice(alloc, "&lt;");
            i += 1;
        } else if (c == '>') {
            try out.appendSlice(alloc, "&gt;");
            i += 1;
        } else if (c == 0xC2 and i + 1 < s.len and s[i + 1] == 0xA0) {
            try out.appendSlice(alloc, "&nbsp;");
            i += 2;
        } else {
            try out.append(alloc, c);
            i += 1;
        }
    }
}

fn appendEscapedAttr(out: *std.ArrayList(u8), alloc: std.mem.Allocator, s: []const u8) !void {
    var i: usize = 0;
    while (i < s.len) {
        const c = s[i];
        if (c == '&') {
            try out.appendSlice(alloc, "&amp;");
            i += 1;
        } else if (c == '"') {
            try out.appendSlice(alloc, "&quot;");
            i += 1;
        } else if (c == 0xC2 and i + 1 < s.len and s[i + 1] == 0xA0) {
            try out.appendSlice(alloc, "&nbsp;");
            i += 2;
        } else {
            try out.append(alloc, c);
            i += 1;
        }
    }
}
