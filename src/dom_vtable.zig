//! Zero-allocation C-ABI DOM vtable compatible 1:1 with `zcss_dom_vtable`
//! (`carlos-sweb/z-css`), without importing or coupling `z-html` to `z-css`.

const std = @import("std");
const dom = @import("dom.zig");

pub const Node = dom.Node;

pub const CStr = extern struct {
    ptr: [*]const u8,
    len: usize,

    pub const empty: CStr = .{ .ptr = "", .len = 0 };

    pub fn fromSlice(s: []const u8) CStr {
        return .{ .ptr = if (s.len == 0) "" else s.ptr, .len = s.len };
    }
};

/// Exact ABI layout of `zcss_dom_vtable` (11 callbacks).
/// Consumers can pass `&zhtml.domVTable()` directly to `zcss_selector_matches`
/// or `zcss_cascade_index_compute` with zero allocations.
pub const DomVTable = extern struct {
    tag_name: ?*const fn (?*anyopaque, *const anyopaque) callconv(.c) CStr = null,
    namespace_uri: ?*const fn (?*anyopaque, *const anyopaque) callconv(.c) CStr = null,
    id: ?*const fn (?*anyopaque, *const anyopaque) callconv(.c) CStr = null,
    has_class: ?*const fn (?*anyopaque, *const anyopaque, [*]const u8, usize) callconv(.c) c_int = null,
    get_attribute: ?*const fn (?*anyopaque, *const anyopaque, [*]const u8, usize) callconv(.c) CStr = null,
    parent_element: ?*const fn (?*anyopaque, *const anyopaque) callconv(.c) ?*const anyopaque = null,
    prev_element_sibling: ?*const fn (?*anyopaque, *const anyopaque) callconv(.c) ?*const anyopaque = null,
    next_element_sibling: ?*const fn (?*anyopaque, *const anyopaque) callconv(.c) ?*const anyopaque = null,
    first_element_child: ?*const fn (?*anyopaque, *const anyopaque) callconv(.c) ?*const anyopaque = null,
    is_empty: ?*const fn (?*anyopaque, *const anyopaque) callconv(.c) c_int = null,
    matches_pseudo_class: ?*const fn (?*anyopaque, *const anyopaque, [*]const u8, usize) callconv(.c) c_int = null,
};

fn asNode(ptr: *const anyopaque) *const Node {
    return @ptrCast(@alignCast(ptr));
}

fn cbTagName(_: ?*anyopaque, raw: *const anyopaque) callconv(.c) CStr {
    const n = asNode(raw);
    if (n.kind != .element) return .empty;
    return CStr.fromSlice(n.tag_name);
}

fn cbNamespaceUri(_: ?*anyopaque, raw: *const anyopaque) callconv(.c) CStr {
    const n = asNode(raw);
    if (n.kind != .element) return .empty;
    return CStr.fromSlice(n.namespace.uri());
}

fn cbId(_: ?*anyopaque, raw: *const anyopaque) callconv(.c) CStr {
    const n = asNode(raw);
    if (n.kind != .element) return .empty;
    return CStr.fromSlice(n.id() orelse "");
}

fn cbHasClass(_: ?*anyopaque, raw: *const anyopaque, cls_ptr: [*]const u8, cls_len: usize) callconv(.c) c_int {
    const n = asNode(raw);
    if (n.kind != .element) return 0;
    return if (n.hasClass(cls_ptr[0..cls_len])) 1 else 0;
}

fn cbGetAttribute(_: ?*anyopaque, raw: *const anyopaque, name_ptr: [*]const u8, name_len: usize) callconv(.c) CStr {
    const n = asNode(raw);
    if (n.kind != .element) return .empty;
    return CStr.fromSlice(n.getAttribute(name_ptr[0..name_len]) orelse "");
}

fn cbParentElement(_: ?*anyopaque, raw: *const anyopaque) callconv(.c) ?*const anyopaque {
    const p = asNode(raw).parentElement() orelse return null;
    return p;
}

fn cbPrevElementSibling(_: ?*anyopaque, raw: *const anyopaque) callconv(.c) ?*const anyopaque {
    const s = asNode(raw).prevElementSibling() orelse return null;
    return s;
}

fn cbNextElementSibling(_: ?*anyopaque, raw: *const anyopaque) callconv(.c) ?*const anyopaque {
    const s = asNode(raw).nextElementSibling() orelse return null;
    return s;
}

fn cbFirstElementChild(_: ?*anyopaque, raw: *const anyopaque) callconv(.c) ?*const anyopaque {
    const c = asNode(raw).firstElementChild() orelse return null;
    return c;
}

fn cbIsEmpty(_: ?*anyopaque, raw: *const anyopaque) callconv(.c) c_int {
    return if (asNode(raw).isEmpty()) 1 else 0;
}

fn cbMatchesPseudoClass(_: ?*anyopaque, raw: *const anyopaque, name_ptr: [*]const u8, name_len: usize) callconv(.c) c_int {
    const n = asNode(raw);
    if (n.kind != .element) return 0;
    const name = name_ptr[0..name_len];
    if (std.ascii.eqlIgnoreCase(name, "root")) {
        return if (n.parent != null and n.parent.?.kind == .document) 1 else 0;
    }
    if (std.ascii.eqlIgnoreCase(name, "disabled")) {
        return if (n.hasAttribute("disabled")) 1 else 0;
    }
    if (std.ascii.eqlIgnoreCase(name, "enabled")) {
        return if (!n.hasAttribute("disabled") and isFormControl(n.tag_name)) 1 else 0;
    }
    if (std.ascii.eqlIgnoreCase(name, "checked")) {
        return if (n.hasAttribute("checked") or n.hasAttribute("selected")) 1 else 0;
    }
    if (std.ascii.eqlIgnoreCase(name, "link") or std.ascii.eqlIgnoreCase(name, "any-link")) {
        if ((std.mem.eql(u8, n.tag_name, "a") or std.mem.eql(u8, n.tag_name, "area")) and n.hasAttribute("href")) {
            return 1;
        }
        return 0;
    }
    return 0;
}

fn isFormControl(tag: []const u8) bool {
    return std.mem.eql(u8, tag, "button") or
        std.mem.eql(u8, tag, "input") or
        std.mem.eql(u8, tag, "select") or
        std.mem.eql(u8, tag, "textarea") or
        std.mem.eql(u8, tag, "option") or
        std.mem.eql(u8, tag, "optgroup") or
        std.mem.eql(u8, tag, "fieldset");
}

pub const default_vtable: DomVTable = .{
    .tag_name = cbTagName,
    .namespace_uri = cbNamespaceUri,
    .id = cbId,
    .has_class = cbHasClass,
    .get_attribute = cbGetAttribute,
    .parent_element = cbParentElement,
    .prev_element_sibling = cbPrevElementSibling,
    .next_element_sibling = cbNextElementSibling,
    .first_element_child = cbFirstElementChild,
    .is_empty = cbIsEmpty,
    .matches_pseudo_class = cbMatchesPseudoClass,
};

pub fn domVTable() DomVTable {
    return default_vtable;
}
