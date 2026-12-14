//! Stable C-ABI v1 export surface for `z-html` (`libzhtml.{a,lib,so,dll}`).
//! Uses `std.heap.smp_allocator` (zero-libc for static builds).

const std = @import("std");
const zhtml = @import("root.zig");

const gpa = std.heap.smp_allocator;

const CStr = zhtml.dom_vtable.CStr;
const DomVTable = zhtml.dom_vtable.DomVTable;

const DocHandle = struct {
    doc: zhtml.Document,
};

export fn zhtml_abi_version() callconv(.c) u32 {
    return zhtml.abi_version;
}

export fn zhtml_version() callconv(.c) [*:0]const u8 {
    return zhtml.version;
}

export fn zhtml_parse_document(html: ?[*]const u8, len: usize) callconv(.c) ?*DocHandle {
    const src: []const u8 = if (html) |p| p[0..len] else &.{};
    const doc = zhtml.parseDocument(gpa, src) catch return null;
    const h = gpa.create(DocHandle) catch {
        var tmp = doc;
        tmp.deinit();
        return null;
    };
    h.* = .{ .doc = doc };
    return h;
}

export fn zhtml_parse_fragment(
    html: ?[*]const u8,
    len: usize,
    context_tag: ?[*]const u8,
    context_len: usize,
) callconv(.c) ?*DocHandle {
    const src: []const u8 = if (html) |p| p[0..len] else &.{};
    const ctx: []const u8 = if (context_tag) |p| p[0..context_len] else "div";
    const doc = zhtml.parseFragment(gpa, src, ctx) catch return null;
    const h = gpa.create(DocHandle) catch {
        var tmp = doc;
        tmp.deinit();
        return null;
    };
    h.* = .{ .doc = doc };
    return h;
}

export fn zhtml_document_destroy(doc: ?*DocHandle) callconv(.c) void {
    const h = doc orelse return;
    h.doc.deinit();
    gpa.destroy(h);
}

export fn zhtml_document_root(doc: ?*const DocHandle) callconv(.c) ?*const zhtml.Node {
    const h = doc orelse return null;
    return h.doc.root;
}

export fn zhtml_document_html(doc: ?*const DocHandle) callconv(.c) ?*const zhtml.Node {
    const h = doc orelse return null;
    return h.doc.html;
}

export fn zhtml_document_head(doc: ?*const DocHandle) callconv(.c) ?*const zhtml.Node {
    const h = doc orelse return null;
    return h.doc.head;
}

export fn zhtml_document_body(doc: ?*const DocHandle) callconv(.c) ?*const zhtml.Node {
    const h = doc orelse return null;
    return h.doc.body;
}

export fn zhtml_document_quirks_mode(doc: ?*const DocHandle) callconv(.c) c_int {
    const h = doc orelse return 0;
    return @backingInt(h.doc.quirks_mode);
}

export fn zhtml_document_get_element_by_id(
    doc: ?*const DocHandle,
    id_ptr: ?[*]const u8,
    id_len: usize,
) callconv(.c) ?*const zhtml.Node {
    const h = doc orelse return null;
    const p = id_ptr orelse return null;
    return h.doc.getElementById(p[0..id_len]);
}

export fn zhtml_node_get_kind(node: ?*const zhtml.Node) callconv(.c) c_int {
    const n = node orelse return 0;
    return @backingInt(n.kind);
}

export fn zhtml_node_get_namespace(node: ?*const zhtml.Node) callconv(.c) c_int {
    const n = node orelse return 0;
    return @backingInt(n.namespace);
}

export fn zhtml_node_tag_name(node: ?*const zhtml.Node) callconv(.c) CStr {
    const n = node orelse return .empty;
    return CStr.fromSlice(n.tag_name);
}

export fn zhtml_node_data(node: ?*const zhtml.Node) callconv(.c) CStr {
    const n = node orelse return .empty;
    return CStr.fromSlice(n.data);
}

export fn zhtml_node_get_attribute(
    node: ?*const zhtml.Node,
    name_ptr: ?[*]const u8,
    name_len: usize,
) callconv(.c) CStr {
    const n = node orelse return .empty;
    const p = name_ptr orelse return .empty;
    return CStr.fromSlice(n.getAttribute(p[0..name_len]) orelse "");
}

export fn zhtml_node_has_class(
    node: ?*const zhtml.Node,
    cls_ptr: ?[*]const u8,
    cls_len: usize,
) callconv(.c) c_int {
    const n = node orelse return 0;
    const p = cls_ptr orelse return 0;
    return if (n.hasClass(p[0..cls_len])) 1 else 0;
}

export fn zhtml_node_attr_count(node: ?*const zhtml.Node) callconv(.c) usize {
    const n = node orelse return 0;
    return n.attrs.items.len;
}

export fn zhtml_node_parent(node: ?*const zhtml.Node) callconv(.c) ?*const zhtml.Node {
    const n = node orelse return null;
    return n.parent;
}

export fn zhtml_node_first_child(node: ?*const zhtml.Node) callconv(.c) ?*const zhtml.Node {
    const n = node orelse return null;
    return n.first_child;
}

export fn zhtml_node_last_child(node: ?*const zhtml.Node) callconv(.c) ?*const zhtml.Node {
    const n = node orelse return null;
    return n.last_child;
}

export fn zhtml_node_prev_sibling(node: ?*const zhtml.Node) callconv(.c) ?*const zhtml.Node {
    const n = node orelse return null;
    return n.prev_sibling;
}

export fn zhtml_node_next_sibling(node: ?*const zhtml.Node) callconv(.c) ?*const zhtml.Node {
    const n = node orelse return null;
    return n.next_sibling;
}

export fn zhtml_node_template_content(node: ?*const zhtml.Node) callconv(.c) ?*const zhtml.Node {
    const n = node orelse return null;
    return n.template_content;
}

export fn zhtml_serialize_document(
    doc: ?*const DocHandle,
    out_ptr: ?*?[*]u8,
    out_len: ?*usize,
) callconv(.c) c_int {
    const h = doc orelse return 1;
    const p_slot = out_ptr orelse return 1;
    const l_slot = out_len orelse return 1;
    const s = zhtml.serializeDocument(gpa, &h.doc) catch return 2;
    p_slot.* = if (s.len == 0) null else s.ptr;
    l_slot.* = s.len;
    return 0;
}

export fn zhtml_node_outer_html(
    node: ?*const zhtml.Node,
    out_ptr: ?*?[*]u8,
    out_len: ?*usize,
) callconv(.c) c_int {
    const n = node orelse return 1;
    const p_slot = out_ptr orelse return 1;
    const l_slot = out_len orelse return 1;
    const s = zhtml.outerHtml(gpa, n) catch return 2;
    p_slot.* = if (s.len == 0) null else s.ptr;
    l_slot.* = s.len;
    return 0;
}

export fn zhtml_node_inner_html(
    node: ?*const zhtml.Node,
    out_ptr: ?*?[*]u8,
    out_len: ?*usize,
) callconv(.c) c_int {
    const n = node orelse return 1;
    const p_slot = out_ptr orelse return 1;
    const l_slot = out_len orelse return 1;
    const s = zhtml.innerHtml(gpa, n) catch return 2;
    p_slot.* = if (s.len == 0) null else s.ptr;
    l_slot.* = s.len;
    return 0;
}

export fn zhtml_node_text_content(
    node: ?*const zhtml.Node,
    out_ptr: ?*?[*]u8,
    out_len: ?*usize,
) callconv(.c) c_int {
    const n = node orelse return 1;
    const p_slot = out_ptr orelse return 1;
    const l_slot = out_len orelse return 1;
    const s = n.textContent(gpa) catch return 2;
    p_slot.* = if (s.len == 0) null else s.ptr;
    l_slot.* = s.len;
    return 0;
}

export fn zhtml_string_destroy(ptr: ?[*]u8, len: usize) callconv(.c) void {
    const p = ptr orelse return;
    if (len == 0) return;
    gpa.free(p[0..len]);
}

export fn zhtml_get_dom_vtable() callconv(.c) *const DomVTable {
    return &zhtml.dom_vtable.default_vtable;
}

// --- DOM Mutation C-ABI ---
export fn zhtml_document_create_element(
    doc: ?*DocHandle,
    tag_ptr: ?[*]const u8,
    tag_len: usize,
    ns: c_int,
) callconv(.c) ?*zhtml.Node {
    const h = doc orelse return null;
    const tp = tag_ptr orelse return null;
    const ns_enum: zhtml.Namespace = switch (ns) {
        1 => .svg,
        2 => .mathml,
        else => .html,
    };
    return h.doc.createElement(tp[0..tag_len], ns_enum) catch null;
}

export fn zhtml_document_create_text(
    doc: ?*DocHandle,
    text_ptr: ?[*]const u8,
    text_len: usize,
) callconv(.c) ?*zhtml.Node {
    const h = doc orelse return null;
    const s: []const u8 = if (text_ptr) |p| p[0..text_len] else "";
    return h.doc.createText(s) catch null;
}

export fn zhtml_document_create_comment(
    doc: ?*DocHandle,
    text_ptr: ?[*]const u8,
    text_len: usize,
) callconv(.c) ?*zhtml.Node {
    const h = doc orelse return null;
    const s: []const u8 = if (text_ptr) |p| p[0..text_len] else "";
    return h.doc.createComment(s) catch null;
}

export fn zhtml_document_clone_node(
    doc: ?*DocHandle,
    node: ?*const zhtml.Node,
    deep: c_int,
) callconv(.c) ?*zhtml.Node {
    const h = doc orelse return null;
    const n = node orelse return null;
    return h.doc.cloneNode(n, deep != 0) catch null;
}

export fn zhtml_node_append_child(parent: ?*zhtml.Node, child: ?*zhtml.Node) callconv(.c) c_int {
    const p = parent orelse return 1;
    const c = child orelse return 1;
    p.appendChild(c);
    return 0;
}

export fn zhtml_node_insert_before(
    parent: ?*zhtml.Node,
    child: ?*zhtml.Node,
    ref: ?*zhtml.Node,
) callconv(.c) c_int {
    const p = parent orelse return 1;
    const c = child orelse return 1;
    p.insertBefore(c, ref);
    return 0;
}

export fn zhtml_node_remove_child(parent: ?*zhtml.Node, child: ?*zhtml.Node) callconv(.c) c_int {
    const p = parent orelse return 1;
    const c = child orelse return 1;
    p.removeChild(c);
    return 0;
}

export fn zhtml_node_set_attribute(
    doc: ?*DocHandle,
    node: ?*zhtml.Node,
    name_ptr: ?[*]const u8,
    name_len: usize,
    val_ptr: ?[*]const u8,
    val_len: usize,
) callconv(.c) c_int {
    const h = doc orelse return 1;
    const n = node orelse return 1;
    const np = name_ptr orelse return 1;
    const val: []const u8 = if (val_ptr) |vp| vp[0..val_len] else "";
    n.setAttribute(&h.doc, np[0..name_len], val) catch return 2;
    return 0;
}

export fn zhtml_node_remove_attribute(
    node: ?*zhtml.Node,
    name_ptr: ?[*]const u8,
    name_len: usize,
) callconv(.c) c_int {
    const n = node orelse return 0;
    const np = name_ptr orelse return 0;
    return if (n.removeAttribute(np[0..name_len])) 1 else 0;
}

export fn zhtml_node_set_text_content(
    doc: ?*DocHandle,
    node: ?*zhtml.Node,
    text_ptr: ?[*]const u8,
    text_len: usize,
) callconv(.c) c_int {
    const h = doc orelse return 1;
    const n = node orelse return 1;
    const txt: []const u8 = if (text_ptr) |p| p[0..text_len] else "";
    h.doc.setTextContent(n, txt) catch return 2;
    return 0;
}

export fn zhtml_node_set_inner_html(
    doc: ?*DocHandle,
    node: ?*zhtml.Node,
    html_ptr: ?[*]const u8,
    html_len: usize,
) callconv(.c) c_int {
    const h = doc orelse return 1;
    const n = node orelse return 1;
    const src: []const u8 = if (html_ptr) |p| p[0..html_len] else "";
    const ctx_tag = if (n.kind == .element and n.tag_name.len > 0) n.tag_name else "div";

    var frag = zhtml.parseFragment(gpa, src, ctx_tag) catch return 2;
    defer frag.deinit();

    const target = if (n.template_content) |tc| tc else n;
    zhtml.Document.clearChildren(target);

    if (frag.html) |frag_root| {
        var cur = frag_root.first_child;
        while (cur) |ch| {
            const cloned = h.doc.cloneNode(ch, true) catch return 2;
            target.appendChild(cloned);
            cur = ch.next_sibling;
        }
    }
    return 0;
}
