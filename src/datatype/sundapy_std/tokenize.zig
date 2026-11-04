const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const token = @import("token.zig");

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn make_token_info(tok_type: i64, tok_str: []const u8, start_row: i64, start_col: i64, end_row: i64, end_col: i64, line_str: []const u8) Dynamic {
    const alloc = std.heap.c_allocator;
    const s_items = alloc.alloc(Dynamic, 2) catch return Dynamic.initNone();
    s_items[0] = Dynamic.initInt(start_row);
    s_items[1] = Dynamic.initInt(start_col);
    const start_tup = Dynamic{ .value = .{ .tuple_type = .{ .items = s_items, .allocator = alloc } } };

    const e_items = alloc.alloc(Dynamic, 2) catch return Dynamic.initNone();
    e_items[0] = Dynamic.initInt(end_row);
    e_items[1] = Dynamic.initInt(end_col);
    const end_tup = Dynamic{ .value = .{ .tuple_type = .{ .items = e_items, .allocator = alloc } } };

    const t_items = alloc.alloc(Dynamic, 5) catch return Dynamic.initNone();
    t_items[0] = Dynamic.initInt(tok_type);
    t_items[1] = Dynamic.initStr(alloc.dupe(u8, tok_str) catch tok_str);
    t_items[2] = start_tup;
    t_items[3] = end_tup;
    t_items[4] = Dynamic.initStr(alloc.dupe(u8, line_str) catch line_str);

    return Dynamic{ .value = .{ .tuple_type = .{ .items = t_items, .allocator = alloc } } };
}

pub fn TokenInfo(tok_type: anytype, tok_str: anytype, start: anytype, end: anytype, line: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const t_items = alloc.alloc(Dynamic, 5) catch return Dynamic.initNone();
    t_items[0] = Dynamic.fromAny(tok_type);
    t_items[1] = Dynamic.fromAny(tok_str);
    t_items[2] = Dynamic.fromAny(start);
    t_items[3] = Dynamic.fromAny(end);
    t_items[4] = Dynamic.fromAny(line);
    return Dynamic{ .value = .{ .tuple_type = .{ .items = t_items, .allocator = alloc } } };
}

pub fn tokenize_string(src: []const u8) Dynamic {
    const alloc = std.heap.c_allocator;
    var list = std.ArrayList(Dynamic).empty;

    // First token in Python 3 is ENCODING ("utf-8")
    const enc_tok = make_token_info(token.ENCODING, "utf-8", 0, 0, 0, 0, "");
    list.append(alloc, enc_tok) catch {};

    var indent_stack = std.ArrayList(usize).empty;
    defer indent_stack.deinit(alloc);
    indent_stack.append(alloc, 0) catch {};

    var line_num: i64 = 1;
    var it = std.mem.splitScalar(u8, src, '\n');

    while (it.next()) |raw_line| {
        const line = if (raw_line.len > 0 and raw_line[raw_line.len - 1] == '\r') raw_line[0 .. raw_line.len - 1] else raw_line;
        var col: usize = 0;

        // Count leading whitespace for INDENT / DEDENT
        while (col < line.len and (line[col] == ' ' or line[col] == '\t')) {
            col += 1;
        }

        if (col == line.len or (col < line.len and line[col] == '#')) {
            // Blank or comment-only line does not affect indentation
            if (col < line.len and line[col] == '#') {
                const comment_str = line[col..];
                const tok = make_token_info(token.COMMENT, comment_str, line_num, @intCast(col), line_num, @intCast(line.len), line);
                list.append(alloc, tok) catch {};
            }
            if (col == line.len and line.len > 0) {
                const nl = make_token_info(token.NL, "\n", line_num, @intCast(line.len), line_num, @intCast(line.len + 1), line);
                list.append(alloc, nl) catch {};
            }
            line_num += 1;
            continue;
        }

        const cur_indent = indent_stack.items[indent_stack.items.len - 1];
        if (col > cur_indent) {
            indent_stack.append(alloc, col) catch {};
            const ind_tok = make_token_info(token.INDENT, line[0..col], line_num, 0, line_num, @intCast(col), line);
            list.append(alloc, ind_tok) catch {};
        } else if (col < cur_indent) {
            while (indent_stack.items.len > 1 and indent_stack.items[indent_stack.items.len - 1] > col) {
                _ = indent_stack.pop();
                const ded_tok = make_token_info(token.DEDENT, "", line_num, @intCast(col), line_num, @intCast(col), line);
                list.append(alloc, ded_tok) catch {};
            }
        }

        while (col < line.len) {
            const c = line[col];
            if (c == ' ' or c == '\t' or c == '\r') {
                col += 1;
                continue;
            }
            if (c == '#') {
                const comment_str = line[col..];
                const tok = make_token_info(token.COMMENT, comment_str, line_num, @intCast(col), line_num, @intCast(line.len), line);
                list.append(alloc, tok) catch {};
                col = line.len;
                break;
            }

            if (std.ascii.isAlphabetic(c) or c == '_') {
                const start_col = col;
                while (col < line.len and (std.ascii.isAlphanumeric(line[col]) or line[col] == '_')) {
                    col += 1;
                }
                const tok = make_token_info(token.NAME, line[start_col..col], line_num, @intCast(start_col), line_num, @intCast(col), line);
                list.append(alloc, tok) catch {};
                continue;
            }

            if (std.ascii.isDigit(c)) {
                const start_col = col;
                while (col < line.len and (std.ascii.isAlphanumeric(line[col]) or line[col] == '.')) {
                    col += 1;
                }
                const tok = make_token_info(token.NUMBER, line[start_col..col], line_num, @intCast(start_col), line_num, @intCast(col), line);
                list.append(alloc, tok) catch {};
                continue;
            }

            if (c == '"' or c == '\'') {
                const quote = c;
                const start_col = col;
                col += 1;
                while (col < line.len and line[col] != quote) {
                    if (line[col] == '\\' and col + 1 < line.len) col += 1;
                    col += 1;
                }
                if (col < line.len) col += 1;
                const tok = make_token_info(token.STRING, line[start_col..col], line_num, @intCast(start_col), line_num, @intCast(col), line);
                list.append(alloc, tok) catch {};
                continue;
            }

            // Multi-char operators
            const start_col = col;
            if (col + 1 < line.len) {
                const two = line[col .. col + 2];
                if (std.mem.eql(u8, two, "==") or std.mem.eql(u8, two, "!=") or
                    std.mem.eql(u8, two, "<=") or std.mem.eql(u8, two, ">=") or
                    std.mem.eql(u8, two, "+=") or std.mem.eql(u8, two, "-=") or
                    std.mem.eql(u8, two, "*=") or std.mem.eql(u8, two, "/=") or
                    std.mem.eql(u8, two, "**") or std.mem.eql(u8, two, "//") or
                    std.mem.eql(u8, two, "->") or std.mem.eql(u8, two, ":="))
                {
                    col += 2;
                    const tok = make_token_info(token.OP, two, line_num, @intCast(start_col), line_num, @intCast(col), line);
                    list.append(alloc, tok) catch {};
                    continue;
                }
            }

            // Single char operator
            col += 1;
            const tok = make_token_info(token.OP, line[start_col..col], line_num, @intCast(start_col), line_num, @intCast(col), line);
            list.append(alloc, tok) catch {};
        }

        const nl_tok = make_token_info(token.NEWLINE, "\n", line_num, @intCast(line.len), line_num, @intCast(line.len + 1), line);
        list.append(alloc, nl_tok) catch {};
        line_num += 1;
    }

    // Unwind any remaining indents
    while (indent_stack.items.len > 1) {
        _ = indent_stack.pop();
        const ded_tok = make_token_info(token.DEDENT, "", line_num, 0, line_num, 0, "");
        list.append(alloc, ded_tok) catch {};
    }

    const end_tok = make_token_info(token.ENDMARKER, "", line_num, 0, line_num, 0, "");
    list.append(alloc, end_tok) catch {};
    return Dynamic.initList(list);
}

pub fn tokenize(readline_arg: anytype) Dynamic {
    const d = Dynamic.fromAny(readline_arg);
    const alloc = std.heap.c_allocator;

    if (d.value == .str_type or d.value == .bytes_type) {
        return tokenize_string(toSlice(d));
    }

    // If callable readline function
    var full_src = std.ArrayList(u8).empty;
    defer full_src.deinit(alloc);

    while (true) {
        const line_dyn = d.builtin_call(alloc, &.{}, null) catch break;
        const line_slice = toSlice(line_dyn);
        if (line_slice.len == 0) break;
        full_src.appendSlice(alloc, line_slice) catch break;
    }

    return tokenize_string(full_src.items);
}

pub fn untokenize(tokens_arg: anytype) Dynamic {
    const d = Dynamic.fromAny(tokens_arg);
    const alloc = std.heap.c_allocator;
    var out = std.ArrayList(u8).empty;

    if (d.value == .list_type) {
        for (d.value.list_type.items.items) |tok| {
            if (tok.value == .tuple_type) {
                if (tok.value.tuple_type.items.len > 1) {
                    const s = toSlice(tok.value.tuple_type.items[1]);
                    out.appendSlice(alloc, s) catch break;
                    if (tok.value.tuple_type.items.len > 0 and tok.value.tuple_type.items[0].toInt() == token.NAME) {
                        out.append(alloc, ' ') catch break;
                    }
                }
            }
        }
    }
    return Dynamic.initStr(out.toOwnedSlice(alloc) catch "");
}

fn dyn_tokenize(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    if (args.len == 0) return error.TypeError;
    return tokenize(args[0]);
}

fn dyn_untokenize(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    if (args.len == 0) return error.TypeError;
    return untokenize(args[0]);
}

fn dyn_TokenInfo_ctor(alloc: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    _ = alloc;
    if (a.len < 5) return error.TypeError;
    return TokenInfo(a[0], a[1], a[2], a[3], a[4]);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "tokenize")) return Dynamic{ .value = .{ .func_type_slice = dyn_tokenize } };
    if (std.mem.eql(u8, attr, "generate_tokens")) return Dynamic{ .value = .{ .func_type_slice = dyn_tokenize } };
    if (std.mem.eql(u8, attr, "untokenize")) return Dynamic{ .value = .{ .func_type_slice = dyn_untokenize } };
    if (std.mem.eql(u8, attr, "TokenInfo")) return Dynamic{ .value = .{ .func_type_slice = dyn_TokenInfo_ctor } };
    return token.builtin_getattr(attr);
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
