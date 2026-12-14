//! Comptime HTML5 TagId enum and O(1) TagFlags table for fast tree construction and serialization.

const std = @import("std");

pub const TagId = enum(u8) {
    unknown = 0,
    a,
    address,
    applet,
    area,
    article,
    aside,
    b,
    base,
    basefont,
    bgsound,
    big,
    blockquote,
    body,
    br,
    button,
    caption,
    center,
    code,
    col,
    colgroup,
    dd,
    details,
    dialog,
    dir,
    div,
    dl,
    dt,
    em,
    embed,
    fieldset,
    figcaption,
    figure,
    font,
    footer,
    form,
    frame,
    frameset,
    h1,
    h2,
    h3,
    h4,
    h5,
    h6,
    head,
    header,
    hgroup,
    hr,
    html,
    i,
    iframe,
    img,
    input,
    li,
    link,
    listing,
    main,
    marquee,
    math,
    menu,
    meta,
    nav,
    nobr,
    noembed,
    noframes,
    noscript,
    object,
    ol,
    optgroup,
    option,
    p,
    param,
    plaintext,
    pre,
    ruby,
    s,
    script,
    search,
    section,
    select,
    small,
    source,
    span,
    strike,
    strong,
    style,
    sub,
    summary,
    sup,
    svg,
    table,
    tbody,
    td,
    template,
    textarea,
    tfoot,
    th,
    thead,
    title,
    tr,
    track,
    tt,
    u,
    ul,
    @"var",
    wbr,
    xmp,

    pub inline fn flags(self: TagId) TagFlags {
        return FLAG_TABLE[@backingInt(self)];
    }

    pub inline fn isVoid(self: TagId) bool {
        return FLAG_TABLE[@backingInt(self)].is_void;
    }

    pub inline fn isHeading(self: TagId) bool {
        return FLAG_TABLE[@backingInt(self)].is_heading;
    }

    pub inline fn isFormatting(self: TagId) bool {
        return FLAG_TABLE[@backingInt(self)].is_formatting;
    }

    pub inline fn isScopeBarrier(self: TagId) bool {
        return FLAG_TABLE[@backingInt(self)].is_scope_barrier;
    }

    pub inline fn isSpecial(self: TagId) bool {
        return FLAG_TABLE[@backingInt(self)].is_special;
    }

    pub inline fn isRawText(self: TagId) bool {
        return FLAG_TABLE[@backingInt(self)].is_raw_text;
    }

    pub inline fn isBlockPCloser(self: TagId) bool {
        return FLAG_TABLE[@backingInt(self)].is_block_p_closer;
    }

    pub inline fn isHeadInBody(self: TagId) bool {
        return FLAG_TABLE[@backingInt(self)].is_head_in_body;
    }
};

pub const TagFlags = packed struct(u8) {
    is_void: bool = false,
    is_heading: bool = false,
    is_formatting: bool = false,
    is_scope_barrier: bool = false,
    is_special: bool = false,
    is_raw_text: bool = false,
    is_block_p_closer: bool = false,
    is_head_in_body: bool = false,
};

const TAG_MAP = std.StaticStringMap(TagId).initComptime(.{
    .{ "a", .a },
    .{ "address", .address },
    .{ "applet", .applet },
    .{ "area", .area },
    .{ "article", .article },
    .{ "aside", .aside },
    .{ "b", .b },
    .{ "base", .base },
    .{ "basefont", .basefont },
    .{ "bgsound", .bgsound },
    .{ "big", .big },
    .{ "blockquote", .blockquote },
    .{ "body", .body },
    .{ "br", .br },
    .{ "button", .button },
    .{ "caption", .caption },
    .{ "center", .center },
    .{ "code", .code },
    .{ "col", .col },
    .{ "colgroup", .colgroup },
    .{ "dd", .dd },
    .{ "details", .details },
    .{ "dialog", .dialog },
    .{ "dir", .dir },
    .{ "div", .div },
    .{ "dl", .dl },
    .{ "dt", .dt },
    .{ "em", .em },
    .{ "embed", .embed },
    .{ "fieldset", .fieldset },
    .{ "figcaption", .figcaption },
    .{ "figure", .figure },
    .{ "font", .font },
    .{ "footer", .footer },
    .{ "form", .form },
    .{ "frame", .frame },
    .{ "frameset", .frameset },
    .{ "h1", .h1 },
    .{ "h2", .h2 },
    .{ "h3", .h3 },
    .{ "h4", .h4 },
    .{ "h5", .h5 },
    .{ "h6", .h6 },
    .{ "head", .head },
    .{ "header", .header },
    .{ "hgroup", .hgroup },
    .{ "hr", .hr },
    .{ "html", .html },
    .{ "i", .i },
    .{ "iframe", .iframe },
    .{ "img", .img },
    .{ "input", .input },
    .{ "li", .li },
    .{ "link", .link },
    .{ "listing", .listing },
    .{ "main", .main },
    .{ "marquee", .marquee },
    .{ "math", .math },
    .{ "menu", .menu },
    .{ "meta", .meta },
    .{ "nav", .nav },
    .{ "nobr", .nobr },
    .{ "noembed", .noembed },
    .{ "noframes", .noframes },
    .{ "noscript", .noscript },
    .{ "object", .object },
    .{ "ol", .ol },
    .{ "optgroup", .optgroup },
    .{ "option", .option },
    .{ "p", .p },
    .{ "param", .param },
    .{ "plaintext", .plaintext },
    .{ "pre", .pre },
    .{ "ruby", .ruby },
    .{ "s", .s },
    .{ "script", .script },
    .{ "search", .search },
    .{ "section", .section },
    .{ "select", .select },
    .{ "small", .small },
    .{ "source", .source },
    .{ "span", .span },
    .{ "strike", .strike },
    .{ "strong", .strong },
    .{ "style", .style },
    .{ "sub", .sub },
    .{ "summary", .summary },
    .{ "sup", .sup },
    .{ "svg", .svg },
    .{ "table", .table },
    .{ "tbody", .tbody },
    .{ "td", .td },
    .{ "template", .template },
    .{ "textarea", .textarea },
    .{ "tfoot", .tfoot },
    .{ "th", .th },
    .{ "thead", .thead },
    .{ "title", .title },
    .{ "tr", .tr },
    .{ "track", .track },
    .{ "tt", .tt },
    .{ "u", .u },
    .{ "ul", .ul },
    .{ "var", .@"var" },
    .{ "wbr", .wbr },
    .{ "xmp", .xmp },
});

/// Resolve a lowercased ASCII tag name to its `TagId` in O(1) using packed integer switch for common lengths.
pub inline fn fromLower(name: []const u8) TagId {
    return switch (name.len) {
        1 => switch (name[0]) {
            'a' => .a,
            'p' => .p,
            'b' => .b,
            'i' => .i,
            's' => .s,
            'u' => .u,
            else => .unknown,
        },
        2 => switch (@as(u16, name[0]) | (@as(u16, name[1]) << 8)) {
            comptime pack2("li") => .li,
            comptime pack2("td") => .td,
            comptime pack2("tr") => .tr,
            comptime pack2("th") => .th,
            comptime pack2("ul") => .ul,
            comptime pack2("ol") => .ol,
            comptime pack2("br") => .br,
            comptime pack2("hr") => .hr,
            comptime pack2("em") => .em,
            comptime pack2("h1") => .h1,
            comptime pack2("h2") => .h2,
            comptime pack2("h3") => .h3,
            comptime pack2("h4") => .h4,
            comptime pack2("h5") => .h5,
            comptime pack2("h6") => .h6,
            comptime pack2("dd") => .dd,
            comptime pack2("dl") => .dl,
            comptime pack2("dt") => .dt,
            comptime pack2("tt") => .tt,
            else => .unknown,
        },
        3 => switch (pack3(name)) {
            comptime pack3("div") => .div,
            comptime pack3("img") => .img,
            comptime pack3("nav") => .nav,
            comptime pack3("pre") => .pre,
            comptime pack3("svg") => .svg,
            comptime pack3("col") => .col,
            comptime pack3("sub") => .sub,
            comptime pack3("sup") => .sup,
            comptime pack3("big") => .big,
            comptime pack3("dir") => .dir,
            comptime pack3("var") => .@"var",
            comptime pack3("wbr") => .wbr,
            comptime pack3("xmp") => .xmp,
            else => .unknown,
        },
        4 => switch (pack4(name)) {
            comptime pack4("span") => .span,
            comptime pack4("meta") => .meta,
            comptime pack4("link") => .link,
            comptime pack4("body") => .body,
            comptime pack4("head") => .head,
            comptime pack4("html") => .html,
            comptime pack4("form") => .form,
            comptime pack4("code") => .code,
            comptime pack4("main") => .main,
            comptime pack4("area") => .area,
            comptime pack4("base") => .base,
            comptime pack4("font") => .font,
            comptime pack4("math") => .math,
            comptime pack4("menu") => .menu,
            comptime pack4("nobr") => .nobr,
            comptime pack4("ruby") => .ruby,
            else => .unknown,
        },
        else => TAG_MAP.get(name) orelse .unknown,
    };
}

inline fn pack2(s: []const u8) u16 {
    return @as(u16, s[0]) | (@as(u16, s[1]) << 8);
}

inline fn pack3(s: []const u8) u24 {
    return @as(u24, s[0]) | (@as(u24, s[1]) << 8) | (@as(u24, s[2]) << 16);
}

inline fn pack4(s: []const u8) u32 {
    return @as(u32, s[0]) | (@as(u32, s[1]) << 8) | (@as(u32, s[2]) << 16) | (@as(u32, s[3]) << 24);
}

const FLAG_TABLE: [256]TagFlags = blk: {
    var t: [256]TagFlags = @splat(.{});

    const void_tags = [_]TagId{
        .area, .base, .br, .col, .embed, .hr, .img, .input, .link, .meta, .source, .track, .wbr,
    };
    for (void_tags) |id| t[@backingInt(id)].is_void = true;

    const heading_tags = [_]TagId{ .h1, .h2, .h3, .h4, .h5, .h6 };
    for (heading_tags) |id| t[@backingInt(id)].is_heading = true;

    const formatting_tags = [_]TagId{
        .b, .big, .code, .em, .font, .i, .nobr, .s, .small, .strike, .strong, .tt, .u,
    };
    for (formatting_tags) |id| t[@backingInt(id)].is_formatting = true;

    const scope_barriers = [_]TagId{
        .applet, .caption, .html, .table, .td, .th, .marquee, .object, .template,
    };
    for (scope_barriers) |id| t[@backingInt(id)].is_scope_barrier = true;

    const special_tags = [_]TagId{
        .address,    .applet,  .area,   .article,   .aside,   .base,     .basefont, .bgsound,
        .blockquote, .body,    .br,     .button,    .caption, .center,   .col,      .colgroup,
        .dd,         .details, .dir,    .div,       .dl,      .dt,       .embed,    .fieldset,
        .figcaption, .figure,  .footer, .form,      .frame,   .frameset, .h1,       .h2,
        .h3,         .h4,      .h5,     .h6,        .head,    .header,   .hgroup,   .hr,
        .html,       .iframe,  .img,    .input,     .li,      .link,     .listing,  .main,
        .marquee,    .menu,    .meta,   .nav,       .noembed, .noframes, .noscript, .object,
        .ol,         .p,       .param,  .plaintext, .pre,     .script,   .search,   .section,
        .select,     .source,  .style,  .summary,   .table,   .tbody,    .td,       .template,
        .textarea,   .tfoot,   .th,     .thead,     .title,   .tr,       .track,    .ul,
        .wbr,        .xmp,
    };
    for (special_tags) |id| t[@backingInt(id)].is_special = true;

    const raw_text_tags = [_]TagId{
        .style, .script, .xmp, .iframe, .noembed, .noframes, .plaintext,
    };
    for (raw_text_tags) |id| t[@backingInt(id)].is_raw_text = true;

    const block_p_closers = [_]TagId{
        .address, .article, .aside,   .blockquote, .center,     .details, .dialog,
        .dir,     .div,     .dl,      .fieldset,   .figcaption, .figure,  .footer,
        .header,  .hgroup,  .main,    .menu,       .nav,        .ol,      .p,
        .search,  .section, .summary, .ul,
    };
    for (block_p_closers) |id| t[@backingInt(id)].is_block_p_closer = true;

    const head_in_body = [_]TagId{
        .base, .basefont, .bgsound, .link, .meta, .noframes, .script, .style, .template, .title,
    };
    for (head_in_body) |id| t[@backingInt(id)].is_head_in_body = true;

    break :blk t;
};
