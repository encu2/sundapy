const std = @import("std");
const ast = @import("../core/ast.zig");
const Parser = @import("parser.zig").Parser;

pub fn formatTypeAnn(allocator: std.mem.Allocator, node: *ast.Node) anyerror!?[]const u8 {
    return switch (node.*) {
        .identifier => |id| id.name,
        .none => "None",
        .ellipsis => "...",
        .integer => |s| s,
        .float => |s| s,
        .string => |s| try std.fmt.allocPrint(allocator, "\"{s}\"", .{s}),
        .bytes_lit => |b| try std.fmt.allocPrint(allocator, "b\"{s}\"", .{b}),
        .starred => |st| {
            const inner = (try formatTypeAnn(allocator, st.value)) orelse return null;
            return try std.fmt.allocPrint(allocator, "*{s}", .{inner});
        },
        .getattr => |g| {
            const lhs = (try formatTypeAnn(allocator, g.target)) orelse return null;
            return try std.fmt.allocPrint(allocator, "{s}.{s}", .{ lhs, g.attr });
        },
        .subscript => |s| {
            const tgt = (try formatTypeAnn(allocator, s.target)) orelse return null;
            const idx = (try formatTypeAnn(allocator, s.index)) orelse return null;
            return try std.fmt.allocPrint(allocator, "{s}[{s}]", .{ tgt, idx });
        },
        .tuple_expr => |t| {
            var buf: std.ArrayList(u8) = .empty;
            for (t.items.items, 0..) |item, i| {
                if (i > 0) try buf.appendSlice(allocator, ", ");
                const part = (try formatTypeAnn(allocator, item)) orelse return null;
                try buf.appendSlice(allocator, part);
            }
            return buf.items;
        },
        .list_expr => |l| {
            var buf: std.ArrayList(u8) = .empty;
            try buf.append(allocator, '[');
            for (l.items.items, 0..) |item, i| {
                if (i > 0) try buf.appendSlice(allocator, ", ");
                const part = (try formatTypeAnn(allocator, item)) orelse return null;
                try buf.appendSlice(allocator, part);
            }
            try buf.append(allocator, ']');
            return buf.items;
        },
        .dict_expr => |d| {
            var buf: std.ArrayList(u8) = .empty;
            try buf.append(allocator, '{');
            for (d.keys.items, 0..) |k, i| {
                if (i > 0) try buf.appendSlice(allocator, ", ");
                const ks = (try formatTypeAnn(allocator, k)) orelse return null;
                try buf.appendSlice(allocator, ks);
                if (i < d.values.items.len) {
                    const vs = (try formatTypeAnn(allocator, d.values.items[i])) orelse return null;
                    try buf.appendSlice(allocator, ": ");
                    try buf.appendSlice(allocator, vs);
                }
            }
            try buf.append(allocator, '}');
            return buf.items;
        },
        .binary => |b| {
            const lhs = (try formatTypeAnn(allocator, b.left)) orelse return null;
            const rhs = (try formatTypeAnn(allocator, b.right)) orelse return null;
            return try std.fmt.allocPrint(allocator, "{s} {s} {s}", .{ lhs, b.op, rhs });
        },
        else => null,
    };
}

pub fn parseTypeParams(self: *Parser) anyerror!?[]const u8 {
    if (!self.match(.LBracket)) return null;
    const start_ptr = self.current.lexeme.ptr;
    var end_ptr = start_ptr;
    var depth: usize = 1;
    while (depth > 0 and self.current.type != .EOF) {
        if (self.current.type == .LBracket) depth += 1 else if (self.current.type == .RBracket) {
            depth -= 1;
            if (depth == 0) break;
        }
        end_ptr = self.current.lexeme.ptr + self.current.lexeme.len;
        self.advance();
    }
    const len = @intFromPtr(end_ptr) - @intFromPtr(start_ptr);
    try self.expect(.RBracket);
    return std.mem.trim(u8, start_ptr[0..len], " \t\r\n");
}

pub fn isDeferStmt(self: *Parser) bool {
    if (self.peek_token.type == .Colon) {
        var idx = self.lexer.pos;
        const src = self.lexer.source;
        while (idx < src.len and (src[idx] == ' ' or src[idx] == '\t')) idx += 1;
        if (idx >= src.len or src[idx] == '\n' or src[idx] == '\r' or src[idx] == '#') return true;
        return false;
    }
    return self.peek_token.type == .Identifier or self.peek_token.type == .KeywordPass or
        self.peek_token.type == .KeywordDel or self.peek_token.type == .LParen;
}

pub fn isMatchStmt(self: *Parser) bool {
    if (self.peek_token.type == .Colon or self.peek_token.type == .Eq) return false;
    var idx = self.lexer.pos;
    const src = self.lexer.source;
    var depth: usize = if (self.peek_token.type == .LParen or self.peek_token.type == .LBracket or self.peek_token.type == .LBrace) 1 else 0;
    var quote: u8 = 0;
    var last_non_ws: u8 = 0;
    while (idx < src.len) : (idx += 1) {
        const ch = src[idx];
        if (quote != 0) {
            if (ch == '\\' and idx + 1 < src.len) { idx += 1; continue; }
            if (ch == quote) { quote = 0; last_non_ws = ch; }
            continue;
        }
        if (ch == '"' or ch == '\'') { quote = ch; last_non_ws = ch; continue; }
        if (ch == '#') {
            while (idx < src.len and src[idx] != '\n') idx += 1;
            if (depth == 0) break;
            continue;
        }
        if ((ch == '\n' or ch == '\r') and depth == 0) break;
        if (ch == '(' or ch == '[' or ch == '{') depth += 1
        else if ((ch == ')' or ch == ']' or ch == '}') and depth > 0) depth -= 1;
        if (ch != ' ' and ch != '\t' and ch != '\n' and ch != '\r') last_non_ws = ch;
    }
    return last_non_ws == ':';
}

pub fn isTypeAliasStmt(self: *Parser) bool {
    if (self.peek_token.type != .Identifier) return false;
    var idx = self.lexer.pos;
    const src = self.lexer.source;
    while (idx < src.len and (src[idx] == ' ' or src[idx] == '\t')) idx += 1;
    if (idx < src.len and src[idx] == '[') {
        var depth: usize = 1;
        idx += 1;
        while (idx < src.len and depth > 0) : (idx += 1) {
            if (src[idx] == '[') depth += 1 else if (src[idx] == ']') depth -= 1;
        }
        while (idx < src.len and (src[idx] == ' ' or src[idx] == '\t')) idx += 1;
    }
    return idx < src.len and src[idx] == '=' and (idx + 1 >= src.len or src[idx + 1] != '=');
}

pub fn parseDefStmt(self: *Parser, is_async: bool, decorators: std.ArrayList(*ast.Node)) anyerror!*ast.Node {
    const def_span = self.curSpan();
    const name = self.current.lexeme;
    try self.expect(.Identifier);
    const type_params = try parseTypeParams(self);
    try self.expect(.LParen);
    var params: std.ArrayList(ast.Param) = .empty;
    var kwonly = false;
    while (self.current.type != .RParen) {
        const p_span = self.curSpan();
        if (self.match(.StarStar)) {
            const p_name = self.current.lexeme;
            try self.expect(.Identifier);
            var p_type: ?[]const u8 = null;
            if (self.match(.Colon)) {
                const t_expr = try self.parseExpr(.none);
                p_type = try formatTypeAnn(self.allocator, t_expr);
            }
            try params.append(self.allocator, .{ .name = p_name, .type_ann = p_type, .default_value = null, .is_varkw = true, .span = p_span });
            _ = self.match(.Comma);
            continue;
        } else if (self.match(.Star)) {
            if (self.current.type == .Identifier) {
                const p_name = self.current.lexeme;
                try self.expect(.Identifier);
                var p_type: ?[]const u8 = null;
                if (self.match(.Colon)) {
                    const t_expr = try self.parseExpr(.none);
                    p_type = try formatTypeAnn(self.allocator, t_expr);
                }
                try params.append(self.allocator, .{ .name = p_name, .type_ann = p_type, .default_value = null, .is_vararg = true, .span = p_span });
            } else {
                kwonly = true;
            }
            _ = self.match(.Comma);
            continue;
        } else if (self.match(.Slash)) {
            for (params.items) |*p| p.is_posonly = true;
            _ = self.match(.Comma);
            continue;
        }

        const p_name = self.current.lexeme;
        try self.expect(.Identifier);
        var p_type: ?[]const u8 = null;
        if (self.match(.Colon)) {
            const t_expr = try self.parseExpr(.none);
            p_type = try formatTypeAnn(self.allocator, t_expr);
        }
        var default_val: ?*ast.Node = null;
        if (self.match(.Eq)) default_val = try self.parseExpr(.none);
        try params.append(self.allocator, .{ .name = p_name, .type_ann = p_type, .default_value = default_val, .is_kwonly = kwonly, .span = p_span });
        _ = self.match(.Comma);
    }
    try self.expect(.RParen);
    var ret_type: ?[]const u8 = null;
    if (self.current.type == .Identifier and std.mem.eql(u8, self.current.lexeme, "->")) {
        self.advance();
        const ret_expr = try self.parseExpr(.none);
        ret_type = try formatTypeAnn(self.allocator, ret_expr);
    } else if (self.match(.Minus)) {
        _ = try self.parseExpr(.none);
    }
    try self.expect(.Colon);
    const block = try self.parseBlock();
    var is_strict = false;
    if (block.items.len > 0 and block.items[0].* == .directive_strict) is_strict = true;
    const node = try self.allocator.create(ast.Node);
    node.* = .{ .def_stmt = .{ .name = name, .type_params = type_params, .params = params, .return_type = ret_type, .body = block, .is_strict = is_strict, .is_async = is_async, .decorators = decorators, .span = def_span } };
    return node;
}

pub fn parseClassStmt(self: *Parser, decorators: std.ArrayList(*ast.Node)) anyerror!*ast.Node {
    const cls_span = self.curSpan();
    const name = self.current.lexeme;
    try self.expect(.Identifier);
    const type_params = try parseTypeParams(self);
    var base_class: ?[]const u8 = null;
    var base_classes: std.ArrayList([]const u8) = .empty;
    if (self.match(.LParen)) {
        var depth: usize = 0;
        var seg_start: ?[*]const u8 = null;
        var seg_end: [*]const u8 = undefined;
        while (self.current.type != .EOF) {
            if (depth == 0 and (self.current.type == .RParen or self.current.type == .Comma)) {
                if (seg_start) |sp| {
                    const seg = std.mem.trim(u8, sp[0 .. @intFromPtr(seg_end) - @intFromPtr(sp)], " \t\r\n");
                    if (seg.len > 0 and std.mem.indexOfScalar(u8, seg, '=') == null) {
                        try base_classes.append(self.allocator, seg);
                    }
                    seg_start = null;
                }
                if (self.current.type == .RParen) break;
                self.advance();
                continue;
            }
            if (self.current.type == .LParen or self.current.type == .LBracket) depth += 1
            else if ((self.current.type == .RParen or self.current.type == .RBracket) and depth > 0) depth -= 1;
            if (seg_start == null) seg_start = self.current.lexeme.ptr;
            seg_end = self.current.lexeme.ptr + self.current.lexeme.len;
            self.advance();
        }
        if (base_classes.items.len > 0) base_class = base_classes.items[0];
        try self.expect(.RParen);
    }
    try self.expect(.Colon);
    const block = try self.parseBlock();
    const node = try self.allocator.create(ast.Node);
    node.* = .{ .class_stmt = .{ .name = name, .type_params = type_params, .base_class = base_class, .base_classes = base_classes, .methods = block, .decorators = decorators, .span = cls_span } };
    return node;
}
