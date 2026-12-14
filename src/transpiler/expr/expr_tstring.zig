const std = @import("std");
const Transpiler = @import("../transpiler.zig").Transpiler;
const tools = @import("expr_string_tools.zig");
const helper = @import("../driver_helper.zig");

const InterpSpec = struct {
    expr_text: []const u8,
    raw_expr_src: []const u8,
    eq_prefix: ?[]const u8,
    conv: ?[]const u8,
    format_spec: []const u8,
};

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

fn findTopLevelDelim(s: []const u8, target: u8) ?usize {
    var b_paren: usize = 0;
    var b_bracket: usize = 0;
    var b_brace: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const ch = s[i];
        if (ch == '"' or ch == '\'') { i = skipQuotedInExpr(s, i); continue; }
        if (ch == '(') b_paren += 1
        else if (ch == ')') { if (b_paren > 0) b_paren -= 1; }
        else if (ch == '[') b_bracket += 1
        else if (ch == ']') { if (b_bracket > 0) b_bracket -= 1; }
        else if (ch == '{') b_brace += 1
        else if (ch == '}') { if (b_brace > 0) b_brace -= 1; }
        else if (b_paren == 0 and b_bracket == 0 and b_brace == 0 and ch == target) {
            if (target == '!' and i + 1 < s.len and s[i + 1] == '=') { i += 2; continue; }
            return i;
        }
        i += 1;
    }
    return null;
}

fn splitInterpField(raw_field: []const u8) InterpSpec {
    var head = raw_field;
    var format_spec: []const u8 = "";
    if (findTopLevelDelim(raw_field, ':')) |colon_idx| {
        head = raw_field[0..colon_idx];
        format_spec = raw_field[colon_idx + 1 ..];
    }
    var conv: ?[]const u8 = null;
    var expr_and_eq = head;
    if (findTopLevelDelim(head, '!')) |bang_idx| {
        const tail = std.mem.trim(u8, head[bang_idx + 1 ..], " \t\r\n");
        if (tail.len > 0) conv = tail[0..1];
        expr_and_eq = head[0..bang_idx];
    }
    var eq_prefix: ?[]const u8 = null;
    const trimmed_eq = std.mem.trimEnd(u8, expr_and_eq, " \t\r\n");
    if (trimmed_eq.len > 0 and trimmed_eq[trimmed_eq.len - 1] == '=') {
        const is_op = if (trimmed_eq.len >= 2) switch (trimmed_eq[trimmed_eq.len - 2]) {
            '=', '!', '<', '>', ':' => true,
            else => false,
        } else false;
        if (!is_op) {
            eq_prefix = expr_and_eq;
            const inner = std.mem.trim(u8, trimmed_eq[0 .. trimmed_eq.len - 1], " \t\r\n");
            if (conv == null and format_spec.len == 0) conv = "r";
            return .{ .expr_text = inner, .raw_expr_src = inner, .eq_prefix = eq_prefix, .conv = conv, .format_spec = format_spec };
        }
    }
    const trimmed = std.mem.trim(u8, expr_and_eq, " \t\r\n");
    return .{ .expr_text = trimmed, .raw_expr_src = trimmed, .eq_prefix = null, .conv = conv, .format_spec = format_spec };
}

fn emitStrictTString(self: *Transpiler, lid: usize, str_parts: []const []const u8, interps: []const InterpSpec) !void {
    // PEP 750 in #strict: zero-allocation .rodata Template & Interpolation structs!
    try self.emit("(blk_{d}: {{\n", .{lid});
    try self.emit("    const _t_strs_{d} = [_][]const u8{{\n", .{lid});
    for (str_parts) |part| {
        const esc = try tools.escapeDoubleQuotesForZig(self.allocator, part);
        try self.emit("        \"{s}\",\n", .{esc});
    }
    try self.emit("    }};\n", .{});
    for (interps, 0..) |spec, idx| {
        try self.emit("    const _tv_{d}_{d} = ", .{ lid, idx });
        var sub_lexer = @import("../../lexer/lexer.zig").Lexer.init(self.allocator, spec.expr_text);
        defer sub_lexer.deinit();
        var sub_parser = @import("../../parser/parser.zig").Parser.initQuiet(self.allocator, &sub_lexer);
        if (spec.expr_text.len > 0) {
            if (sub_parser.parseExpr(.none)) |expr_node| {
                try self.transpileExprStrict(expr_node);
            } else |_| {
                try self.emit("\"{s}\"", .{try tools.escapeForZig(self.allocator, spec.expr_text)});
            }
        } else {
            try self.emit("\"\"", .{});
        }
        try self.emit(";\n", .{});
        const expr_esc = try tools.escapeForZig(self.allocator, spec.raw_expr_src);
        const spec_esc = try tools.escapeDoubleQuotesForZig(self.allocator, spec.format_spec);
        try self.emit("    const _ti_{d}_{d} = struct {{ value: @TypeOf(_tv_{d}_{d}), expression: []const u8, conversion: ?[]const u8, format_spec: []const u8 }}{{ .value = _tv_{d}_{d}, .expression = \"{s}\", .conversion = ", .{ lid, idx, lid, idx, lid, idx, expr_esc });
        if (spec.conv) |cv| {
            try self.emit("\"{s}\"", .{try tools.escapeForZig(self.allocator, cv)});
        } else {
            try self.emit("null", .{});
        }
        try self.emit(", .format_spec = \"{s}\" }};\n", .{spec_esc});
    }
    try self.emit("    const _t_interps_{d} = .{{", .{lid});
    for (0..interps.len) |idx| {
        if (idx > 0) try self.emit(", ", .{});
        try self.emit("_ti_{d}_{d}", .{ lid, idx });
    }
    try self.emit("}};\n", .{});
    try self.emit("    const _t_vals_{d} = .{{", .{lid});
    for (0..interps.len) |idx| {
        if (idx > 0) try self.emit(", ", .{});
        try self.emit("_tv_{d}_{d}", .{ lid, idx });
    }
    try self.emit("}};\n", .{});
    try self.emit("    const _StrictTemplate_{d} = struct {{ pub const __sundapy_class_name__ = \"Template\"; strings: []const []const u8, interpolations: @TypeOf(_t_interps_{d}), values: @TypeOf(_t_vals_{d}) }};\n", .{ lid, lid, lid });
    try self.emit("    break :blk_{d} _StrictTemplate_{d}{{ .strings = &_t_strs_{d}, .interpolations = _t_interps_{d}, .values = _t_vals_{d} }};\n", .{ lid, lid, lid, lid, lid });
    try self.emit("}})", .{});
}

pub fn transpileTString(self: *Transpiler, t: anytype, is_strict: bool) !void {
    var str_parts: std.ArrayList([]const u8) = .empty;
    defer {
        for (str_parts.items) |p| self.allocator.free(p);
        str_parts.deinit(self.allocator);
    }
    var interps: std.ArrayList(InterpSpec) = .empty;
    defer interps.deinit(self.allocator);
    var cur: std.ArrayList(u8) = .empty;
    defer cur.deinit(self.allocator);

    var i: usize = 0;
    while (i < t.value.len) {
        if (t.value[i] == '{') {
            if (i + 1 < t.value.len and t.value[i + 1] == '{') {
                try cur.append(self.allocator, '{');
                i += 2;
                continue;
            }
            i += 1;
            const var_start = i;
            var depth: usize = 1;
            while (i < t.value.len and depth > 0) {
                if (t.value[i] == '"' or t.value[i] == '\'') { i = skipQuotedInExpr(t.value, i); continue; }
                if (t.value[i] == '{') depth += 1
                else if (t.value[i] == '}') {
                    depth -= 1;
                    if (depth == 0) break;
                }
                i += 1;
            }
            if (i < t.value.len and t.value[i] == '}') {
                const spec = splitInterpField(t.value[var_start..i]);
                if (spec.eq_prefix) |ep| try cur.appendSlice(self.allocator, ep);
                try str_parts.append(self.allocator, try cur.toOwnedSlice(self.allocator));
                try interps.append(self.allocator, spec);
                i += 1;
                continue;
            }
        } else if (t.value[i] == '}' and i + 1 < t.value.len and t.value[i + 1] == '}') {
            try cur.append(self.allocator, '}');
            i += 2;
            continue;
        }
        try cur.append(self.allocator, t.value[i]);
        i += 1;
    }
    try str_parts.append(self.allocator, try cur.toOwnedSlice(self.allocator));

    self.label_counter += 1;
    const lid = self.label_counter;
    if (is_strict) {
        try emitStrictTString(self, lid, str_parts.items, interps.items);
        return;
    }

    try self.emit("(blk_{d}: {{\n", .{lid});
    try self.emit("    const _t_strs_{d} = [_][]const u8{{\n", .{lid});
    for (str_parts.items) |part| {
        const esc = try tools.escapeDoubleQuotesForZig(self.allocator, part);
        try self.emit("        \"{s}\",\n", .{esc});
    }
    try self.emit("    }};\n", .{});
    if (interps.items.len == 0) {
        try self.emit("    const _t_interps_{d} = [_]Dynamic{{}};\n", .{lid});
    } else {
        try self.emit("    const _t_interps_{d} = [_]Dynamic{{\n", .{lid});
        for (interps.items) |spec| {
            try self.emit("        Dynamic.makeInterpolation(", .{});
            var sub_lexer = @import("../../lexer/lexer.zig").Lexer.init(self.allocator, spec.expr_text);
            defer sub_lexer.deinit();
            var sub_parser = @import("../../parser/parser.zig").Parser.initQuiet(self.allocator, &sub_lexer);
            if (spec.expr_text.len > 0) {
                if (sub_parser.parseExpr(.none)) |expr_node| {
                    const is_local = if (expr_node.* == .identifier) ((if (self.current_declared_vars) |dv| dv.contains(expr_node.identifier.name) else false) or self.scoped_aliases.contains(expr_node.identifier.name)) else true;
                    if (expr_node.* == .identifier and !is_local) {
                        const id_n = expr_node.identifier.name;
                        const esc_id = try self.escapeKeyword(id_n);
                        defer self.allocator.free(esc_id);
                        try self.emit("(if (comptime @hasDecl(_sundapy_mod, \"{s}\")) ", .{id_n});
                        try helper.emitPropagateOpen(self);
                        try self.emit("_sundapy_as_dyn(@field(_sundapy_mod, \"{s}\"))", .{esc_id});
                        try helper.emitPropagateClose(self);
                        try self.emit(" else Dynamic.initStr(\"{s}\"))", .{try tools.escapeForZig(self.allocator, id_n)});
                    } else {
                        try helper.emitPropagateOpen(self);
                        try self.emit("_sundapy_as_dyn(", .{});
                        try self.transpileExpr(expr_node);
                        try self.emit(")", .{});
                        try helper.emitPropagateClose(self);
                    }
                } else |_| {
                    try self.emit("Dynamic.initStr(\"{s}\")", .{try tools.escapeForZig(self.allocator, spec.expr_text)});
                }
            } else {
                try self.emit("Dynamic.initStr(\"\")", .{});
            }
            const expr_esc = try tools.escapeForZig(self.allocator, spec.raw_expr_src);
            const spec_esc = try tools.escapeDoubleQuotesForZig(self.allocator, spec.format_spec);
            if (spec.conv) |cv| {
                try self.emit(", \"{s}\", \"{s}\", \"{s}\"),\n", .{ expr_esc, try tools.escapeForZig(self.allocator, cv), spec_esc });
            } else {
                try self.emit(", \"{s}\", null, \"{s}\"),\n", .{ expr_esc, spec_esc });
            }
        }
        try self.emit("    }};\n", .{});
    }
    try self.emit("    break :blk_{d} Dynamic.makeTemplateFromParts(_sundapy_arena.alloc, &_t_strs_{d}, &_t_interps_{d});\n", .{ lid, lid, lid });
    try self.emit("}})", .{});
}
