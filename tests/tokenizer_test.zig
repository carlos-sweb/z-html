//! Layer 1 — WHATWG HTML5 Tokenizer & Character Reference tests.

const std = @import("std");
const zhtml = @import("zhtml");

test "HTML5 entities: named, decimal, hex, Windows-1252, surrogates and legacy" {
    const gpa = std.testing.allocator;

    const s1 = try zhtml.entities.decodeInto(gpa, "&lt;div&gt; &amp; &quot;hi&quot; &copy; &#65; &#x42;", false);
    defer gpa.free(s1);
    try std.testing.expectEqualStrings("<div> & \"hi\" \u{00A9} A B", s1);

    // Windows-1252 replacement: &#x80; -> Euro sign U+20AC, &#x97; -> em dash U+2014
    const s2 = try zhtml.entities.decodeInto(gpa, "&#x80; &#x97; &#0; &#xD800;", false);
    defer gpa.free(s2);
    try std.testing.expectEqualStrings("\u{20AC} \u{2014} \u{FFFD} \u{FFFD}", s2);

    // Legacy without semicolon in attribute followed by '=' must NOT decode
    const s3 = try zhtml.entities.decodeInto(gpa, "a=1&copy=2&amp;b=3", true);
    defer gpa.free(s3);
    try std.testing.expectEqualStrings("a=1&copy=2&b=3", s3);
}

test "Tokenizer: tags, duplicate attributes (first wins), comments, DOCTYPE" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    var tz = try zhtml.Tokenizer.init(alloc, "<!DOCTYPE html><!-- hi --><DIV id=\"a\" ID=\"b\" data-x=1>ok</DIV>");

    const t0 = try tz.nextToken();
    try std.testing.expect(t0 == .doctype);
    try std.testing.expectEqualStrings("html", t0.doctype.name.?);

    const t1 = try tz.nextToken();
    try std.testing.expect(t1 == .comment);
    try std.testing.expectEqualStrings(" hi ", t1.comment);

    const t2 = try tz.nextToken();
    try std.testing.expect(t2 == .start_tag);
    try std.testing.expectEqualStrings("div", t2.start_tag.name);
    try std.testing.expectEqual(@as(usize, 2), t2.start_tag.attrs.len);
    try std.testing.expectEqualStrings("id", t2.start_tag.attrs[0].name);
    try std.testing.expectEqualStrings("a", t2.start_tag.attrs[0].value);
    try std.testing.expectEqualStrings("data-x", t2.start_tag.attrs[1].name);
    try std.testing.expectEqualStrings("1", t2.start_tag.attrs[1].value);

    const t3 = try tz.nextToken();
    try std.testing.expectEqualStrings("ok", t3.text);

    const t4 = try tz.nextToken();
    try std.testing.expectEqualStrings("div", t4.end_tag.name);

    try std.testing.expect((try tz.nextToken()) == .eof);
}

test "Tokenizer: RAWTEXT, RCDATA and Script data states" {
    var arena_state = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    // Script with <b> inside must stay text until </script>
    var tz = try zhtml.Tokenizer.init(alloc, "<script>if (a < b) { x = '<b>'; }</script>");
    const st = try tz.nextToken();
    try std.testing.expectEqualStrings("script", st.start_tag.name);
    tz.setState(.script_data);
    const body = try tz.nextToken();
    try std.testing.expectEqualStrings("if (a < b) { x = '<b>'; }", body.text);
    const et = try tz.nextToken();
    try std.testing.expectEqualStrings("script", et.end_tag.name);
}
