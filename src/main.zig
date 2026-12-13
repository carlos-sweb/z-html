//! Tiny CLI for inspecting `z-html` parsing and serialization.

const std = @import("std");
const zhtml = @import("zhtml");

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;
    const arena = init.arena.allocator();

    var stdout_buf: [4096]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writer(io, &stdout_buf);
    const stdout = &stdout_w.interface;

    var args_it = try std.process.Args.Iterator.initAllocator(init.minimal.args, arena);
    defer args_it.deinit();
    _ = args_it.skip();

    var path: ?[]const u8 = null;
    while (args_it.next()) |a| {
        path = a;
    }

    const html: []const u8 = if (path) |p|
        try std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(64 * 1024 * 1024))
    else
        "<!DOCTYPE html><html><body><h1>Hello z-html</h1></body></html>";
    defer if (path != null) gpa.free(html);

    var doc = try zhtml.parseDocument(gpa, html);
    defer doc.deinit();

    const out = try zhtml.serializeDocument(gpa, &doc);
    defer gpa.free(out);

    try stdout.writeAll(out);
    try stdout.writeByte('\n');
    try stdout.flush();
}
