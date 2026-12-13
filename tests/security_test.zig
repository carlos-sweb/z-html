//! Layer 4 — Security, hostile HTML, deep nesting and deterministic fuzz tests (0 leaks).

const std = @import("std");
const zhtml = @import("zhtml");

test "Security: 1500 nested divs never overflow stack or leak memory" {
    const gpa = std.testing.allocator;
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(gpa);

    for (0..1500) |_| try buf.appendSlice(gpa, "<div>");
    try buf.appendSlice(gpa, "deep");
    for (0..1500) |_| try buf.appendSlice(gpa, "</div>");

    var doc = try zhtml.parseDocument(gpa, buf.items);
    defer doc.deinit();

    const out = try zhtml.serializeDocument(gpa, &doc);
    defer gpa.free(out);
    try std.testing.expect(out.len > 0);
}

test "Security: hostile NUL, invalid UTF-8, unclosed tags/comments, deterministic fuzz" {
    const gpa = std.testing.allocator;

    const nasty = [_][]const u8{
        "",
        "\x00\x00\xff\xfe",
        "<!-->",
        "<!--->",
        "<!DOCTYPE",
        "<div a=\"unterminated",
        "<table><tr><td><script><!-- <script> alert(1)",
        "</></><><<<<>>>>&&&&&#xFFFFFFFF;&#999999999999;",
        "<b><i><u><s><a><div></b></i></u></s></a></div>",
    };

    for (nasty) |case| {
        var doc = try zhtml.parseDocument(gpa, case);
        defer doc.deinit();
        const s = try zhtml.serializeDocument(gpa, &doc);
        defer gpa.free(s);
    }

    // Deterministic PRNG fuzzing (200 hostile inputs, 0 crashes, 0 leaks)
    var prng = std.Random.DefaultPrng.init(0x5A48544D);
    const rand = prng.random();
    const alphabet = "<>/!\"'=&; \t\n\r\x00abdivptabletrtdsvgscriptstyle!--?";

    var fbuf: [128]u8 = undefined;
    for (0..200) |_| {
        const len = rand.intRangeAtMost(usize, 1, fbuf.len);
        for (0..len) |i| {
            fbuf[i] = alphabet[rand.uintLessThan(usize, alphabet.len)];
        }
        var doc = try zhtml.parseDocument(gpa, fbuf[0..len]);
        defer doc.deinit();
        const s = try zhtml.serializeDocument(gpa, &doc);
        defer gpa.free(s);
    }
}
