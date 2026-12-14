//! Official `html5lib-tests/tokenizer/*.test` conformance runner for `z-html`.

const std = @import("std");
const zhtml = @import("zhtml");

const test_files = [_][]const u8{
    "namedEntities.test",
    "entities.test",
    "numericEntities.test",
    "test1.test",
    "test2.test",
    "test3.test",
    "test4.test",
    "contentModelFlags.test",
    "domjs.test",
    "escapeFlag.test",
    "unicodeChars.test",
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const io = init.io;

    var stdout_buf: [8192]u8 = undefined;
    var stdout_w = std.Io.File.stdout().writer(io, &stdout_buf);
    const stdout = &stdout_w.interface;

    var total_pass: usize = 0;
    var total_cases: usize = 0;
    var total_skipped_xml: usize = 0;

    try stdout.writeAll("=== html5lib-tests Tokenizer Conformance ===\n");

    for (test_files) |fname| {
        const path = try std.fmt.allocPrint(gpa, "tests/.cache/html5lib-tests/tokenizer/{s}", .{fname});
        defer gpa.free(path);

        const content = std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .limited(16 * 1024 * 1024)) catch {
            try stdout.print("  [SKIP] {s} (run git clone html5lib-tests into tests/.cache/html5lib-tests)\n", .{fname});
            continue;
        };
        defer gpa.free(content);

        var parsed = try std.json.parseFromSlice(std.json.Value, gpa, content, .{});
        defer parsed.deinit();

        const tests_val = parsed.value.object.get("tests") orelse continue;
        var file_pass: usize = 0;
        var file_total: usize = 0;
        var shown_fails: usize = 0;

        for (tests_val.array.items) |case_val| {
            const obj = case_val.object;
            if (obj.get("doubleEscaped")) |de| {
                if (de == .bool and de.bool) continue; // skip invalid lone-surrogate UTF-16 cases
            }
            if (isXmlProcessingInstructionTest(obj)) {
                total_skipped_xml += 1;
                continue;
            }
            const desc = if (obj.get("description")) |d| d.string else "";
            const input = obj.get("input").?.string;
            const expected_arr = obj.get("output").?.array.items;
            const last_start = if (obj.get("lastStartTag")) |ls| ls.string else "";

            var states_buf: [8]zhtml.tokenizer.State = undefined;
            var states_len: usize = 0;
            if (obj.get("initialStates")) |is_val| {
                for (is_val.array.items) |st_v| {
                    if (mapState(st_v.string)) |st| {
                        states_buf[states_len] = st;
                        states_len += 1;
                    }
                }
            } else {
                states_buf[0] = .data;
                states_len = 1;
            }

            for (states_buf[0..states_len]) |init_state| {
                file_total += 1;
                total_cases += 1;

                const ok = try runOneCase(gpa, input, init_state, last_start, expected_arr);
                if (ok) {
                    file_pass += 1;
                    total_pass += 1;
                } else if (shown_fails < 3) {
                    shown_fails += 1;
                    try stdout.print("    FAIL [{s}] ({s}): input=\"{s}\"\n", .{ fname, desc, input });
                }
            }
        }

        const pct: f64 = if (file_total == 0) 100.0 else (@as(f64, @floatFromInt(file_pass)) * 100.0 / @as(f64, @floatFromInt(file_total)));
        try stdout.print("  {s:<26} {d:>5} / {d:<5} ({d:>5.1}%)\n", .{ fname, file_pass, file_total, pct });
    }

    const tot_pct: f64 = if (total_cases == 0) 100.0 else (@as(f64, @floatFromInt(total_pass)) * 100.0 / @as(f64, @floatFromInt(total_cases)));
    try stdout.print("----------------------------------------------\n", .{});
    try stdout.print("  TOTAL                      {d:>5} / {d:<5} ({d:>5.1}%)\n", .{ total_pass, total_cases, tot_pct });
    if (total_skipped_xml > 0) {
        try stdout.print("  (skipped {d} non-HTML5 XML ProcessingInstruction tests)\n", .{total_skipped_xml});
    }
    try stdout.flush();
    if (total_pass != total_cases) return error.Html5libConformanceFailed;
}

fn isXmlProcessingInstructionTest(obj: std.json.ObjectMap) bool {
    if (obj.get("output")) |out_v| {
        for (out_v.array.items) |tok_v| {
            if (tok_v.array.items.len > 0 and std.mem.eql(u8, tok_v.array.items[0].string, "ProcessingInstruction")) {
                return true;
            }
        }
    }
    if (obj.get("errors")) |err_v| {
        for (err_v.array.items) |e| {
            if (e.object.get("code")) |c| {
                if (std.mem.indexOf(u8, c.string, "processing-instruction") != null) return true;
            }
        }
    }
    return false;
}

fn mapState(name: []const u8) ?zhtml.tokenizer.State {
    if (std.mem.eql(u8, name, "Data state")) return .data;
    if (std.mem.eql(u8, name, "RCDATA state")) return .rcdata;
    if (std.mem.eql(u8, name, "RAWTEXT state")) return .rawtext;
    if (std.mem.eql(u8, name, "Script data state")) return .script_data;
    if (std.mem.eql(u8, name, "PLAINTEXT state")) return .plaintext;
    return null;
}

fn runOneCase(
    gpa: std.mem.Allocator,
    input: []const u8,
    init_state: zhtml.tokenizer.State,
    last_start_tag: []const u8,
    expected: []const std.json.Value,
) !bool {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const alloc = arena_state.allocator();

    var tz = try zhtml.Tokenizer.init(alloc, input);
    tz.setState(init_state);
    tz.last_start_tag = last_start_tag;

    // Collect actual tokens, coalescing adjacent `.text` tokens (as html5lib-tests specifies)
    var actual: std.ArrayList(zhtml.Token) = .empty;
    while (true) {
        const tok = try tz.nextToken();
        if (tok == .eof) break;
        if (tok == .text) {
            if (tok.text.len == 0) continue;
            if (actual.items.len > 0 and actual.items[actual.items.len - 1] == .text) {
                const prev = actual.items[actual.items.len - 1].text;
                const merged = try alloc.alloc(u8, prev.len + tok.text.len);
                @memcpy(merged[0..prev.len], prev);
                @memcpy(merged[prev.len..], tok.text);
                actual.items[actual.items.len - 1] = .{ .text = merged };
                continue;
            }
        }
        try actual.append(alloc, tok);
    }

    if (actual.items.len != expected.len) return false;

    for (actual.items, expected) |act, exp_val| {
        const arr = exp_val.array.items;
        const kind = arr[0].string;

        if (std.mem.eql(u8, kind, "Character")) {
            if (act != .text) return false;
            if (!std.mem.eql(u8, act.text, arr[1].string)) return false;
        } else if (std.mem.eql(u8, kind, "Comment")) {
            if (act != .comment) return false;
            if (!std.mem.eql(u8, act.comment, arr[1].string)) return false;
        } else if (std.mem.eql(u8, kind, "EndTag")) {
            if (act != .end_tag) return false;
            if (!std.mem.eql(u8, act.end_tag.name, arr[1].string)) return false;
        } else if (std.mem.eql(u8, kind, "StartTag")) {
            if (act != .start_tag) return false;
            if (!std.mem.eql(u8, act.start_tag.name, arr[1].string)) return false;
            const exp_sc = if (arr.len >= 4) arr[3].bool else false;
            if (act.start_tag.self_closing != exp_sc) return false;
            const exp_attrs = arr[2].object;
            if (act.start_tag.attrs.len != exp_attrs.count()) return false;
            for (act.start_tag.attrs) |a| {
                const ev = exp_attrs.get(a.name) orelse return false;
                if (!std.mem.eql(u8, a.value, ev.string)) return false;
            }
        } else if (std.mem.eql(u8, kind, "DOCTYPE")) {
            if (act != .doctype) return false;
            if (!optStrEql(act.doctype.name, arr[1])) return false;
            if (!optStrEql(act.doctype.public_id, arr[2])) return false;
            if (!optStrEql(act.doctype.system_id, arr[3])) return false;
            const exp_correct = arr[4].bool;
            if ((!act.doctype.force_quirks) != exp_correct) return false;
        } else {
            return false;
        }
    }
    return true;
}

fn optStrEql(actual: ?[]const u8, exp: std.json.Value) bool {
    return switch (exp) {
        .null => actual == null,
        .string => |s| if (actual) |a| std.mem.eql(u8, a, s) else false,
        else => false,
    };
}
