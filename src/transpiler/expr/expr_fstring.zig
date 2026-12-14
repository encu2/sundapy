const std = @import("std");
const Transpiler = @import("../transpiler.zig").Transpiler;
const helper = @import("../driver_helper.zig");

const tools = @import("expr_string_tools.zig");

fn skipQuotedInExpr(s: []const u8, start: usize) usize {
    const q = s[start];
    if (start + 2 < s.len and s[start + 1] == q and s[start + 2] == q) {
        var j = start + 3;
        while (j + 2 < s.len) {
            if (s[j] == '\\' and j + 1 < s.len) { j += 2; continue; }
            if (s[j] == q and s[j + 1] == q and s[j + 2] == q) return j + 3;
            j += 1;
        }
        return s.len;
    }
    var j = start + 1;
    while (j < s.len) {
        if (s[j] == '\\' and j + 1 < s.len) { j += 2; continue; }
        if (s[j] == q) return j + 1;
        j += 1;
    }
    return s.len;
}

pub fn transpileFString(self: *Transpiler, f: anytype, is_strict: bool) !void {
    if (std.mem.indexOfAny(u8, f.value, "{}") == null) {
        const escaped = try tools.escapeDoubleQuotesForZig(self.allocator, f.value);
        if (is_strict) {
            try self.emit("\"{s}\"", .{escaped});
        } else {
            try self.emit("Dynamic{{ .value = .{{ .str_type = \"{s}\" }} }}", .{escaped});
        }
        return;
    }

    self.label_counter += 1;
    const lid = self.label_counter;
    try helper.emitPropagateOpen(self);
    try self.emit("(blk_{d}: {{\n", .{lid});
    try self.emit("    const _parts_{d} = [_][]const u8{{\n", .{lid});

    var i: usize = 0;
    var start_idx: usize = 0;
    while (i < f.value.len) {
        if (f.value[i] == '{') {
            if (i + 1 < f.value.len and f.value[i + 1] == '{') {
                if (i > start_idx) {
                    const esc = try tools.escapeDoubleQuotesForZig(self.allocator, f.value[start_idx..i]);
                    try self.emit("        \"{s}\",\n", .{esc});
                }
                try self.emit("        \"{{\",\n", .{});
                i += 2;
                start_idx = i;
                continue;
            }

            if (i > start_idx) {
                const esc = try tools.escapeDoubleQuotesForZig(self.allocator, f.value[start_idx..i]);
                try self.emit("        \"{s}\",\n", .{esc});
            }
            i += 1;
            const var_start = i;
            var depth: usize = 1;
            while (i < f.value.len and depth > 0) {
                if (f.value[i] == '"' or f.value[i] == '\'') {
                    i = skipQuotedInExpr(f.value, i);
                    continue;
                }
                if (f.value[i] == '{') {
                    depth += 1;
                } else if (f.value[i] == '}') {
                    depth -= 1;
                    if (depth == 0) break;
                }
                i += 1;
            }
            if (i < f.value.len and f.value[i] == '}') {
                const var_name = f.value[var_start..i];
                var actual_var = var_name;
                var b_paren: usize = 0;
                var b_bracket: usize = 0;
                var b_brace: usize = 0;
                var v_i: usize = 0;
                while (v_i < var_name.len) {
                    const ch = var_name[v_i];
                    if (ch == '"' or ch == '\'') {
                        v_i = skipQuotedInExpr(var_name, v_i);
                        continue;
                    }
                    if (ch == '(') b_paren += 1
                    else if (ch == ')') { if (b_paren > 0) b_paren -= 1; }
                    else if (ch == '[') b_bracket += 1
                    else if (ch == ']') { if (b_bracket > 0) b_bracket -= 1; }
                    else if (ch == '{') b_brace += 1
                    else if (ch == '}') { if (b_brace > 0) b_brace -= 1; }
                    else if (b_paren == 0 and b_bracket == 0 and b_brace == 0) {
                        if (ch == ':') {
                            actual_var = var_name[0..v_i];
                            break;
                        } else if (ch == '!' and v_i + 1 < var_name.len and (var_name[v_i + 1] == 'r' or var_name[v_i + 1] == 's' or var_name[v_i + 1] == 'a')) {
                            actual_var = var_name[0..v_i];
                            break;
                        }
                    }
                    v_i += 1;
                }
                const trimmed_var = std.mem.trim(u8, actual_var, " \t\r\n");
                if (trimmed_var.len == 0) {
                    try self.emit("        \"\",\n", .{});
                    start_idx = i + 1;
                    continue;
                }
                var sub_lexer = @import("../../lexer/lexer.zig").Lexer.init(self.allocator, trimmed_var);
                defer sub_lexer.deinit();
                var sub_parser = @import("../../parser/parser.zig").Parser.initQuiet(self.allocator, &sub_lexer);
                if (sub_parser.parseExpr(.none)) |expr_node| {
                    if (is_strict) {
                        try self.emit("        _sundapy_strict_str(_sundapy_arena.alloc, ", .{});
                        self.transpileExprStrict(expr_node) catch {
                            try self.transpileExpr(expr_node);
                        };
                        try self.emit("),\n", .{});
                    } else {
                        try self.emit("        (dynamic.tryStringifyStr(_sundapy_arena.alloc, ", .{});
                        try self.transpileExpr(expr_node);
                        try self.emit(") catch |_e| break :blk_{d} @as(anyerror!Dynamic, _e)),\n", .{lid});
                    }
                } else |_| {
                    const esc = try @import("expr_string_tools.zig").escapeForZig(self.allocator, trimmed_var);
                    if (is_strict) {
                        try self.emit("        _sundapy_strict_str(_sundapy_arena.alloc, \"{s}\"),\n", .{esc});
                    } else {
                        try self.emit("        (dynamic.tryStringifyStr(_sundapy_arena.alloc, \"{s}\") catch |_e| break :blk_{d} @as(anyerror!Dynamic, _e)),\n", .{ esc, lid });
                    }
                }
                start_idx = i + 1;
            }
        } else if (f.value[i] == '}') {
            // Escaped brace: }} -> literal "}"
            if (i + 1 < f.value.len and f.value[i + 1] == '}') {
                if (i > start_idx) {
                    const esc = try tools.escapeDoubleQuotesForZig(self.allocator, f.value[start_idx..i]);
                    try self.emit("        \"{s}\",\n", .{esc});
                }
                try self.emit("        \"}}\",\n", .{});
                i += 2;
                start_idx = i;
                continue;
            }
        }
        i += 1;
    }
    if (start_idx < f.value.len) {
        const esc = try tools.escapeDoubleQuotesForZig(self.allocator, f.value[start_idx..]);
        try self.emit("        \"{s}\",\n", .{esc});
    }
    try self.emit("    }};\n", .{});
    if (is_strict) {
        try self.emit("    const _fs_{d} = std.mem.concat(_sundapy_arena.alloc, u8, &_parts_{d}) catch |_e| break :blk_{d} @as(anyerror![]const u8, _e);\n", .{ lid, lid, lid });
        try self.emit("    break :blk_{d} @as(anyerror![]const u8, _fs_{d});\n", .{ lid, lid });
        try self.emit("}})", .{});
        try helper.emitPropagateCloseOr(self, "\"\"");
    } else {
        try self.emit("    const _fs_{d} = std.mem.concat(_sundapy_arena.alloc, u8, &_parts_{d}) catch |_e| break :blk_{d} @as(anyerror!Dynamic, _e);\n", .{ lid, lid, lid });
        try self.emit("    break :blk_{d} @as(anyerror!Dynamic, Dynamic{{ .value = .{{ .str_type = _fs_{d} }} }});\n", .{ lid, lid });
        try self.emit("}})", .{});
        try helper.emitPropagateCloseOr(self, "Dynamic.initStr(\"\")");
    }
}
