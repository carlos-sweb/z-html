//! Arena-backed DOM for `z-html` with O(1) sibling/parent/child navigation
//! designed for zero-allocation bridging to `zcss_dom_vtable`.

const std = @import("std");
const limits = @import("limits.zig");
const tags = @import("tags.zig");

pub const TagId = tags.TagId;

pub const Namespace = enum(u8) {
    html = 0,
    svg = 1,
    mathml = 2,

    pub fn uri(self: Namespace) []const u8 {
        return switch (self) {
            .html => "http://www.w3.org/1999/xhtml",
            .svg => "http://www.w3.org/2000/svg",
            .mathml => "http://www.w3.org/1998/Math/MathML",
        };
    }
};

pub const QuirksMode = enum(u8) {
    no_quirks = 0,
    quirks = 1,
    limited_quirks = 2,
};

pub const NodeKind = enum(u8) {
    document = 0,
    doctype = 1,
    element = 2,
    text = 3,
    comment = 4,
};

pub const Attribute = struct {
    name: []const u8,
    value: []const u8,
};

pub const Node = struct {
    kind: NodeKind,
    namespace: Namespace = .html,
    tag_id: TagId = .unknown,
    tag_name: []const u8 = "",
    data: []const u8 = "",
    system_id: []const u8 = "",
    attrs: std.ArrayListUnmanaged(Attribute) = .empty,

    parent: ?*Node = null,
    first_child: ?*Node = null,
    last_child: ?*Node = null,
    prev_sibling: ?*Node = null,
    next_sibling: ?*Node = null,

    /// Non-null for `<template>` elements: holds the template's document-fragment root.
    template_content: ?*Node = null,

    pub fn getAttribute(self: *const Node, name: []const u8) ?[]const u8 {
        for (self.attrs.items) |a| {
            if (std.mem.eql(u8, a.name, name)) return a.value;
        }
        return null;
    }

    pub fn hasAttribute(self: *const Node, name: []const u8) bool {
        return self.getAttribute(name) != null;
    }

    pub fn setAttribute(self: *Node, doc: *Document, name: []const u8, value: []const u8) !void {
        const alloc = doc.allocator();
        const owned_val = try alloc.dupe(u8, value);
        for (self.attrs.items) |*a| {
            if (std.mem.eql(u8, a.name, name)) {
                a.value = owned_val;
                return;
            }
        }
        if (self.attrs.items.len >= limits.MAX_ATTRIBUTES) return;
        const owned_name = try alloc.dupe(u8, name);
        try self.attrs.append(alloc, .{ .name = owned_name, .value = owned_val });
    }

    pub fn removeAttribute(self: *Node, name: []const u8) bool {
        for (self.attrs.items, 0..) |a, i| {
            if (std.mem.eql(u8, a.name, name)) {
                _ = self.attrs.orderedRemove(i);
                return true;
            }
        }
        return false;
    }

    pub fn id(self: *const Node) ?[]const u8 {
        return self.getAttribute("id");
    }

    /// Zero-allocation ASCII whitespace-separated class token check.
    pub fn hasClass(self: *const Node, cls: []const u8) bool {
        if (cls.len == 0) return false;
        const attr = self.getAttribute("class") orelse return false;
        var i: usize = 0;
        while (i < attr.len) {
            while (i < attr.len and isAsciiWs(attr[i])) : (i += 1) {}
            const start = i;
            while (i < attr.len and !isAsciiWs(attr[i])) : (i += 1) {}
            if (i > start and std.mem.eql(u8, attr[start..i], cls)) return true;
        }
        return false;
    }

    pub fn parentElement(self: *const Node) ?*const Node {
        const p = self.parent orelse return null;
        return if (p.kind == .element) p else null;
    }

    pub fn firstElementChild(self: *const Node) ?*const Node {
        var cur = self.first_child;
        var steps: usize = 0;
        while (cur) |n| : (steps += 1) {
            if (steps >= limits.MAX_DOM_WALK) return null;
            if (n.kind == .element) return n;
            cur = n.next_sibling;
        }
        return null;
    }

    pub fn prevElementSibling(self: *const Node) ?*const Node {
        var cur = self.prev_sibling;
        var steps: usize = 0;
        while (cur) |n| : (steps += 1) {
            if (steps >= limits.MAX_DOM_WALK) return null;
            if (n.kind == .element) return n;
            cur = n.prev_sibling;
        }
        return null;
    }

    pub fn nextElementSibling(self: *const Node) ?*const Node {
        var cur = self.next_sibling;
        var steps: usize = 0;
        while (cur) |n| : (steps += 1) {
            if (steps >= limits.MAX_DOM_WALK) return null;
            if (n.kind == .element) return n;
            cur = n.next_sibling;
        }
        return null;
    }

    /// CSS `:empty` semantics: true iff no element children and no non-empty text children.
    pub fn isEmpty(self: *const Node) bool {
        var cur = self.first_child;
        var steps: usize = 0;
        while (cur) |n| : (steps += 1) {
            if (steps >= limits.MAX_DOM_WALK) return false;
            switch (n.kind) {
                .element => return false,
                .text => if (n.data.len > 0) return false,
                else => {},
            }
            cur = n.next_sibling;
        }
        return true;
    }

    pub fn appendChild(self: *Node, child: *Node) void {
        if (child.parent) |old_p| old_p.removeChild(child);
        child.parent = self;
        child.prev_sibling = self.last_child;
        child.next_sibling = null;
        if (self.last_child) |last| {
            last.next_sibling = child;
        } else {
            self.first_child = child;
        }
        self.last_child = child;
    }

    pub fn insertBefore(self: *Node, child: *Node, ref: ?*Node) void {
        const target = ref orelse {
            self.appendChild(child);
            return;
        };
        if (target.parent != self) {
            self.appendChild(child);
            return;
        }
        if (child.parent) |old_p| old_p.removeChild(child);
        child.parent = self;
        child.next_sibling = target;
        child.prev_sibling = target.prev_sibling;
        if (target.prev_sibling) |prev| {
            prev.next_sibling = child;
        } else {
            self.first_child = child;
        }
        target.prev_sibling = child;
    }

    pub fn removeChild(self: *Node, child: *Node) void {
        if (child.parent != self) return;
        if (child.prev_sibling) |prev| {
            prev.next_sibling = child.next_sibling;
        } else {
            self.first_child = child.next_sibling;
        }
        if (child.next_sibling) |next| {
            next.prev_sibling = child.prev_sibling;
        } else {
            self.last_child = child.prev_sibling;
        }
        child.parent = null;
        child.prev_sibling = null;
        child.next_sibling = null;
    }

    /// Depth-first search for first element with matching `id`.
    pub fn getElementById(self: *const Node, target_id: []const u8) ?*const Node {
        if (self.kind == .element) {
            if (self.id()) |nid| {
                if (std.mem.eql(u8, nid, target_id)) return self;
            }
        }
        var cur = self.first_child;
        while (cur) |child| {
            if (child.getElementById(target_id)) |found| return found;
            cur = child.next_sibling;
        }
        return null;
    }

    pub fn getElementsByTagName(self: *const Node, alloc: std.mem.Allocator, tag: []const u8) ![]*const Node {
        var out: std.ArrayList(*const Node) = .empty;
        errdefer out.deinit(alloc);
        try collectByTag(self, alloc, tag, &out, 0);
        return out.toOwnedSlice(alloc);
    }

    pub fn getElementsByClassName(self: *const Node, alloc: std.mem.Allocator, cls: []const u8) ![]*const Node {
        var out: std.ArrayList(*const Node) = .empty;
        errdefer out.deinit(alloc);
        try collectByClass(self, alloc, cls, &out, 0);
        return out.toOwnedSlice(alloc);
    }

    pub fn textContent(self: *const Node, alloc: std.mem.Allocator) ![]u8 {
        var out: std.ArrayList(u8) = .empty;
        errdefer out.deinit(alloc);
        try collectText(self, alloc, &out, 0);
        return out.toOwnedSlice(alloc);
    }
};

fn collectByTag(node: *const Node, alloc: std.mem.Allocator, tag: []const u8, out: *std.ArrayList(*const Node), depth: usize) !void {
    if (depth > limits.MAX_TREE_DEPTH) return;
    var cur = node.first_child;
    while (cur) |child| {
        if (child.kind == .element and (std.mem.eql(u8, tag, "*") or std.ascii.eqlIgnoreCase(child.tag_name, tag))) {
            try out.append(alloc, child);
        }
        try collectByTag(child, alloc, tag, out, depth + 1);
        cur = child.next_sibling;
    }
}

fn collectByClass(node: *const Node, alloc: std.mem.Allocator, cls: []const u8, out: *std.ArrayList(*const Node), depth: usize) !void {
    if (depth > limits.MAX_TREE_DEPTH) return;
    var cur = node.first_child;
    while (cur) |child| {
        if (child.kind == .element and child.hasClass(cls)) {
            try out.append(alloc, child);
        }
        try collectByClass(child, alloc, cls, out, depth + 1);
        cur = child.next_sibling;
    }
}

fn collectText(node: *const Node, alloc: std.mem.Allocator, out: *std.ArrayList(u8), depth: usize) !void {
    if (depth > limits.MAX_TREE_DEPTH) return;
    if (node.kind == .text) {
        try out.appendSlice(alloc, node.data);
        return;
    }
    var cur = node.first_child;
    while (cur) |child| {
        try collectText(child, alloc, out, depth + 1);
        cur = child.next_sibling;
    }
}

pub const Document = struct {
    arena_state: std.heap.ArenaAllocator,
    root: *Node,
    doctype: ?*Node = null,
    html: ?*Node = null,
    head: ?*Node = null,
    body: ?*Node = null,
    quirks_mode: QuirksMode = .no_quirks,
    node_slab: []Node = &.{},
    next_node_cap: usize = 64,
    attr_slab: []Attribute = &.{},
    next_attr_cap: usize = 128,

    pub fn init(backing_allocator: std.mem.Allocator) !Document {
        return initWithHint(backing_allocator, 0);
    }

    pub fn initWithHint(backing_allocator: std.mem.Allocator, html_len: usize) !Document {
        var arena_state = std.heap.ArenaAllocator.init(backing_allocator);
        errdefer arena_state.deinit();
        const alloc = arena_state.allocator();
        const init_nodes: usize = if (html_len == 0) 64 else @max(64, @min(html_len / 12, 8192));
        const init_attrs: usize = if (html_len == 0) 128 else @max(128, @min(html_len / 16, 8192));
        const slab = try alloc.alloc(Node, init_nodes);
        const root = &slab[0];
        root.* = .{ .kind = .document };
        return .{
            .arena_state = arena_state,
            .root = root,
            .node_slab = slab[1..],
            .next_node_cap = @min(init_nodes * 2, 8192),
            .next_attr_cap = init_attrs,
        };
    }

    pub inline fn allocNode(self: *Document) !*Node {
        if (self.node_slab.len == 0) {
            self.node_slab = try self.allocator().alloc(Node, self.next_node_cap);
            self.next_node_cap = @min(self.next_node_cap * 2, 8192);
        }
        const n = &self.node_slab[0];
        self.node_slab = self.node_slab[1..];
        return n;
    }

    pub inline fn allocAttrs(self: *Document, count: usize) ![]Attribute {
        if (self.attr_slab.len < count) {
            const cap = @max(self.next_attr_cap, count);
            self.attr_slab = try self.allocator().alloc(Attribute, cap);
            self.next_attr_cap = @min(cap * 2, 8192);
        }
        const slice = self.attr_slab[0..count];
        self.attr_slab = self.attr_slab[count..];
        return slice;
    }

    pub fn deinit(self: *Document) void {
        self.arena_state.deinit();
        self.* = undefined;
    }

    pub fn allocator(self: *Document) std.mem.Allocator {
        return self.arena_state.allocator();
    }

    pub fn createElement(self: *Document, tag_name: []const u8, ns: Namespace) !*Node {
        const alloc = self.allocator();
        const owned = try alloc.dupe(u8, tag_name);
        return self.createElementOwned(owned, tags.fromLower(owned), ns);
    }

    /// Zero-copy internal constructor: `tag_name` MUST already live in `self.arena_state` or static memory.
    pub inline fn createElementOwned(self: *Document, tag_name: []const u8, tag_id: TagId, ns: Namespace) !*Node {
        const n = try self.allocNode();
        n.* = .{
            .kind = .element,
            .namespace = ns,
            .tag_id = tag_id,
            .tag_name = tag_name,
        };
        if (ns == .html and tag_id == .template) {
            const frag = try self.allocNode();
            frag.* = .{ .kind = .document };
            n.template_content = frag;
        }
        return n;
    }

    pub fn createText(self: *Document, text: []const u8) !*Node {
        const alloc = self.allocator();
        return self.createTextOwned(try alloc.dupe(u8, text));
    }

    /// Zero-copy internal constructor: `text` MUST already live in `self.arena_state`.
    pub inline fn createTextOwned(self: *Document, text: []const u8) !*Node {
        const n = try self.allocNode();
        n.* = .{
            .kind = .text,
            .data = text,
        };
        return n;
    }

    pub fn createComment(self: *Document, comment: []const u8) !*Node {
        const alloc = self.allocator();
        return self.createCommentOwned(try alloc.dupe(u8, comment));
    }

    /// Zero-copy internal constructor: `comment` MUST already live in `self.arena_state`.
    pub inline fn createCommentOwned(self: *Document, comment: []const u8) !*Node {
        const n = try self.allocNode();
        n.* = .{
            .kind = .comment,
            .data = comment,
        };
        return n;
    }

    pub fn createDoctype(self: *Document, name: []const u8, public_id: []const u8, system_id: []const u8) !*Node {
        const alloc = self.allocator();
        return self.createDoctypeOwned(
            try alloc.dupe(u8, name),
            try alloc.dupe(u8, public_id),
            try alloc.dupe(u8, system_id),
        );
    }

    pub fn createDoctypeOwned(self: *Document, name: []const u8, public_id: []const u8, system_id: []const u8) !*Node {
        const n = try self.allocNode();
        n.* = .{
            .kind = .doctype,
            .tag_name = name,
            .data = public_id,
            .system_id = system_id,
        };
        return n;
    }

    /// Append text to `parent`, coalescing with an adjacent trailing `.text` node.
    pub fn appendText(self: *Document, parent: *Node, text: []const u8) !void {
        if (text.len == 0) return;
        if (parent.last_child) |last| {
            if (last.kind == .text) {
                const alloc = self.allocator();
                const merged = try alloc.alloc(u8, last.data.len + text.len);
                @memcpy(merged[0..last.data.len], last.data);
                @memcpy(merged[last.data.len..], text);
                last.data = merged;
                return;
            }
        }
        const tn = try self.createText(text);
        parent.appendChild(tn);
    }

    /// Zero-copy variant of `appendText`: `text` MUST already live in `self.arena_state`.
    pub fn appendTextOwned(self: *Document, parent: *Node, text: []const u8) !void {
        if (text.len == 0) return;
        if (parent.last_child) |last| {
            if (last.kind == .text) {
                const alloc = self.allocator();
                const merged = try alloc.alloc(u8, last.data.len + text.len);
                @memcpy(merged[0..last.data.len], last.data);
                @memcpy(merged[last.data.len..], text);
                last.data = merged;
                return;
            }
        }
        const tn = try self.createTextOwned(text);
        parent.appendChild(tn);
    }

    pub fn getElementById(self: *const Document, target_id: []const u8) ?*const Node {
        return self.root.getElementById(target_id);
    }

    pub fn cloneNode(self: *Document, src: *const Node, deep: bool) !*Node {
        return self.cloneNodeDepth(src, deep, 0);
    }

    fn cloneNodeDepth(self: *Document, src: *const Node, deep: bool, depth: usize) !*Node {
        const alloc = self.allocator();
        const copy = try alloc.create(Node);
        copy.* = .{
            .kind = src.kind,
            .namespace = src.namespace,
            .tag_id = src.tag_id,
            .tag_name = if (src.tag_name.len > 0) try alloc.dupe(u8, src.tag_name) else "",
            .data = if (src.data.len > 0) try alloc.dupe(u8, src.data) else "",
            .system_id = if (src.system_id.len > 0) try alloc.dupe(u8, src.system_id) else "",
        };
        for (src.attrs.items) |a| {
            try copy.attrs.append(alloc, .{
                .name = try alloc.dupe(u8, a.name),
                .value = try alloc.dupe(u8, a.value),
            });
        }
        if (deep and depth < limits.MAX_TREE_DEPTH) {
            var cur = src.first_child;
            while (cur) |ch| {
                const ch_copy = try self.cloneNodeDepth(ch, true, depth + 1);
                copy.appendChild(ch_copy);
                cur = ch.next_sibling;
            }
        }
        return copy;
    }

    pub fn clearChildren(node: *Node) void {
        while (node.first_child) |ch| {
            node.removeChild(ch);
        }
    }

    pub fn setTextContent(self: *Document, node: *Node, text: []const u8) !void {
        clearChildren(node);
        if (text.len > 0) {
            const tn = try self.createText(text);
            node.appendChild(tn);
        }
    }
};

fn isAsciiWs(c: u8) bool {
    return c == ' ' or c == '\t' or c == '\n' or c == '\x0C' or c == '\r';
}
