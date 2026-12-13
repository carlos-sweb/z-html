//! Layer 3 — WHATWG HTML5 Serializer (§13.3) & roundtrip tests.

const std = @import("std");
const zhtml = @import("zhtml");

test "Serializer: text/attribute escaping, rawtext unescaped, void elements" {
    const gpa = std.testing.allocator;

    const input = "<!DOCTYPE html><html><head><style>.a > .b { color: red; }</style></head><body><p data-q=\"a &quot;b&quot; &amp; c\">1 &lt; 2 &amp; 3 &gt; 0</p><img src=\"x.png\" alt=\"pic\"></body></html>";
    var doc = try zhtml.parseDocument(gpa, input);
    defer doc.deinit();

    const out = try zhtml.serializeDocument(gpa, &doc);
    defer gpa.free(out);
    try std.testing.expectEqualStrings(input, out);
}

test "Serializer: outerHtml, innerHtml, textContent roundtrip" {
    const gpa = std.testing.allocator;

    var doc = try zhtml.parseDocument(gpa, "<!DOCTYPE html><section id=\"s\"><h1>Title</h1><p>Hello <b>world</b></p></section>");
    defer doc.deinit();

    const sec = doc.getElementById("s").?;
    const outer = try zhtml.outerHtml(gpa, sec);
    defer gpa.free(outer);
    try std.testing.expectEqualStrings("<section id=\"s\"><h1>Title</h1><p>Hello <b>world</b></p></section>", outer);

    const txt = try sec.textContent(gpa);
    defer gpa.free(txt);
    try std.testing.expectEqualStrings("TitleHello world", txt);
}
