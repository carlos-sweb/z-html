//! Layer 2 — WHATWG HTML5 Tree Builder & DOM conformance tests.

const std = @import("std");
const zhtml = @import("zhtml");

test "Implicit structure, DOCTYPE QuirksMode, void elements and DOM queries" {
    const gpa = std.testing.allocator;

    var doc = try zhtml.parseDocument(gpa, "<!DOCTYPE html><p id=\"main\" class=\"a b\">One<br>Two<p>Three");
    defer doc.deinit();

    try std.testing.expectEqual(zhtml.QuirksMode.no_quirks, doc.quirks_mode);
    try std.testing.expect(doc.html != null);
    try std.testing.expect(doc.head != null);
    try std.testing.expect(doc.body != null);

    const p = doc.getElementById("main").?;
    try std.testing.expectEqualStrings("p", p.tag_name);
    try std.testing.expect(p.hasClass("a"));
    try std.testing.expect(p.hasClass("b"));
    try std.testing.expect(!p.hasClass("ab"));

    // Second <p> implicitly closes the first <p>
    const next_p = p.nextElementSibling().?;
    try std.testing.expectEqualStrings("p", next_p.tag_name);
    const t2 = try next_p.textContent(gpa);
    defer gpa.free(t2);
    try std.testing.expectEqualStrings("Three", t2);

    // Missing DOCTYPE triggers quirks mode
    var qdoc = try zhtml.parseDocument(gpa, "<div>quirks</div>");
    defer qdoc.deinit();
    try std.testing.expectEqual(zhtml.QuirksMode.quirks, qdoc.quirks_mode);
}

test "Adoption Agency Algorithm for misnested formatting tags" {
    const gpa = std.testing.allocator;

    var doc = try zhtml.parseDocument(gpa, "<!DOCTYPE html><div><b><i>foo</b>bar</i></div>");
    defer doc.deinit();

    const body_html = try zhtml.innerHtml(gpa, doc.body.?);
    defer gpa.free(body_html);
    try std.testing.expectEqualStrings("<div><b><i>foo</i></b><i>bar</i></div>", body_html);
}

test "Tables: implicit tbody, tr/td closing, and Foster Parenting" {
    const gpa = std.testing.allocator;

    var doc = try zhtml.parseDocument(gpa, "<!DOCTYPE html><table>foster<tr><td>A<td>B</tr></table>");
    defer doc.deinit();

    const body_html = try zhtml.innerHtml(gpa, doc.body.?);
    defer gpa.free(body_html);
    try std.testing.expectEqualStrings("foster<table><tbody><tr><td>A</td><td>B</td></tr></tbody></table>", body_html);
}

test "Template element stores children in template_content" {
    const gpa = std.testing.allocator;

    var doc = try zhtml.parseDocument(gpa, "<!DOCTYPE html><template id=\"t\"><span class=\"x\">inside</span></template>");
    defer doc.deinit();

    const tpl = doc.getElementById("t").?;
    try std.testing.expect(tpl.first_child == null);
    try std.testing.expect(tpl.template_content != null);

    const inner = try zhtml.innerHtml(gpa, tpl);
    defer gpa.free(inner);
    try std.testing.expectEqualStrings("<span class=\"x\">inside</span>", inner);
}

test "Foreign content: SVG namespace and tag/attr casing adjustment" {
    const gpa = std.testing.allocator;

    var doc = try zhtml.parseDocument(gpa, "<!DOCTYPE html><svg viewbox=\"0 0 100 100\"><lineargradient id=\"g\"></lineargradient></svg>");
    defer doc.deinit();

    const svg = doc.body.?.firstElementChild().?;
    try std.testing.expectEqual(zhtml.Namespace.svg, svg.namespace);
    try std.testing.expectEqualStrings("0 0 100 100", svg.getAttribute("viewBox").?);

    const grad = svg.firstElementChild().?;
    try std.testing.expectEqual(zhtml.Namespace.svg, grad.namespace);
    try std.testing.expectEqualStrings("linearGradient", grad.tag_name);
}

test "Fragment parsing (innerHTML context)" {
    const gpa = std.testing.allocator;

    var frag = try zhtml.parseFragment(gpa, "<tr><td>1</td><td>2</td></tr>", "tbody");
    defer frag.deinit();

    const html_root = frag.html.?;
    const out = try zhtml.innerHtml(gpa, html_root);
    defer gpa.free(out);
    try std.testing.expectEqualStrings("<tr><td>1</td><td>2</td></tr>", out);
}
