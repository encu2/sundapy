const std = @import("std");
const ast = @import("../core/ast.zig");
const Parser = @import("parser.zig").Parser;

pub fn parsePrefix(self: *Parser) anyerror!*ast.Node {
    try self.checkLexerErr();
    const p_span = self.curSpan();
    const node = try self.allocator.create(ast.Node);
    switch (self.current.type) {
        .Minus, .KeywordNot, .Tilde, .Plus, .Star, .StarStar => {
            const op = self.current.lexeme;
            const t = self.current.type;
            self.advance();
            const right = if (t == .KeywordNot)
                try self.parseExpr(.not_op)
            else
                try self.parseExpr(.unary);
            if (t == .Star) {
                node.* = .{ .starred = .{ .value = right, .span = p_span } };
            } else {
                node.* = .{ .unary = .{ .op = op, .right = right, .span = p_span } };
            }
        },
        .KeywordAwait => {
            self.advance();
            const right = try self.parseExpr(.power);
            node.* = .{ .await_expr = .{ .value = right, .span = p_span } };
        },
        .Integer => {
            node.* = .{ .integer = self.current.lexeme };
            self.advance();
        },
        .Float => {
            const f_raw = self.current.lexeme;
            var f_norm: []const u8 = f_raw;
            if (f_raw.len > 0 and f_raw[0] == '.') {
                f_norm = try std.fmt.allocPrint(self.allocator, "0{s}", .{f_raw});
            } else if (f_raw.len > 0 and f_raw[f_raw.len - 1] == '.') {
                f_norm = try std.fmt.allocPrint(self.allocator, "{s}0", .{f_raw});
            } else if (std.mem.indexOf(u8, f_raw, ".e")) |idx| {
                f_norm = try std.fmt.allocPrint(self.allocator, "{s}.0e{s}", .{ f_raw[0..idx], f_raw[idx + 2 ..] });
            } else if (std.mem.indexOf(u8, f_raw, ".E")) |idx| {
                f_norm = try std.fmt.allocPrint(self.allocator, "{s}.0E{s}", .{ f_raw[0..idx], f_raw[idx + 2 ..] });
            }
            node.* = .{ .float = f_norm };
            self.advance();
        },
        .String, .FString => {
            var has_fstring = self.current.type == .FString;
            var total_len: usize = self.current.lexeme.len;
            var parts: std.ArrayList([]const u8) = .empty;
            defer parts.deinit(self.allocator);
            try parts.append(self.allocator, self.current.lexeme);
            self.advance();
            while (self.current.type == .String or self.current.type == .FString) {
                if (self.current.type == .FString) has_fstring = true;
                try parts.append(self.allocator, self.current.lexeme);
                total_len += self.current.lexeme.len;
                self.advance();
            }

            const merged = try self.allocator.alloc(u8, total_len);
            var offset: usize = 0;
            for (parts.items) |part| {
                @memcpy(merged[offset .. offset + part.len], part);
                offset += part.len;
            }

            if (has_fstring) {
                node.* = .{ .fstring = .{ .value = merged, .span = p_span } };
            } else {
                node.* = .{ .string = merged };
            }
        },
        .Bytes => {
            var total_len: usize = self.current.lexeme.len;
            var parts: std.ArrayList([]const u8) = .empty;
            defer parts.deinit(self.allocator);
            try parts.append(self.allocator, self.current.lexeme);
            self.advance();
            while (self.current.type == .Bytes) {
                try parts.append(self.allocator, self.current.lexeme);
                total_len += self.current.lexeme.len;
                self.advance();
            }
            const merged = try self.allocator.alloc(u8, total_len);
            var offset: usize = 0;
            for (parts.items) |part| {
                @memcpy(merged[offset .. offset + part.len], part);
                offset += part.len;
            }
            node.* = .{ .bytes_lit = merged };
        },
        .TString => {
            var total_len: usize = self.current.lexeme.len;
            var parts: std.ArrayList([]const u8) = .empty;
            defer parts.deinit(self.allocator);
            try parts.append(self.allocator, self.current.lexeme);
            self.advance();
            while (self.current.type == .TString) {
                try parts.append(self.allocator, self.current.lexeme);
                total_len += self.current.lexeme.len;
                self.advance();
            }
            const merged = try self.allocator.alloc(u8, total_len);
            var offset: usize = 0;
            for (parts.items) |part| {
                @memcpy(merged[offset .. offset + part.len], part);
                offset += part.len;
            }
            node.* = .{ .tstring = .{ .value = merged, .span = p_span } };
        },
        .DString => {
            const val = self.current.lexeme;
            self.advance();
            node.* = .{ .dstring = .{ .value = val, .span = p_span } };
        },
        .Ellipsis => {
            self.advance();
            node.* = .ellipsis;
            return node;
        },
        .Identifier => {
            node.* = .{ .identifier = .{ .name = self.current.lexeme, .span = p_span } };
            self.advance();
        },
        .KeywordTrue => {
            node.* = .{ .identifier = .{ .name = "True", .span = p_span } };
            self.advance();
        },
        .KeywordFalse => {
            node.* = .{ .identifier = .{ .name = "False", .span = p_span } };
            self.advance();
        },
        .KeywordNone => {
            node.* = .none;
            self.advance();
        },
        .LBracket => {
            self.advance();
            if (self.current.type == .RBracket) {
                self.advance();
                node.* = .{ .list_expr = .{ .items = .empty, .span = p_span } };
                return node;
            }
            const first_expr = try self.parseExpr(.none);
            if (self.current.type == .KeywordFor or (self.current.type == .KeywordAsync and self.peek_token.type == .KeywordFor)) {
                const clauses = try parseCompClauses(self);
                try self.expect(.RBracket);
                node.* = .{ .list_comp = .{ .expression = first_expr, .clauses = clauses, .span = p_span } };
            } else {
                var items: std.ArrayList(*ast.Node) = .empty;
                try items.append(self.allocator, first_expr);
                if (self.match(.Comma)) {
                    while (self.current.type != .RBracket) {
                        try items.append(self.allocator, try self.parseExpr(.none));
                        if (!self.match(.Comma)) {
                            if (self.current.type != .RBracket) return error.ParseError;
                            break;
                        }
                    }
                }
                try self.expect(.RBracket);
                node.* = .{ .list_expr = .{ .items = items, .span = p_span } };
            }
        },
        .LParen => {
            self.advance();
            var items: std.ArrayList(*ast.Node) = .empty;
            var is_tuple = false;

            if (self.current.type == .RParen) {
                self.advance();
                is_tuple = true;
            } else {
                const first = try self.parseExpr(.none);
                if (self.current.type == .KeywordFor or (self.current.type == .KeywordAsync and self.peek_token.type == .KeywordFor)) {
                    const clauses = try parseCompClauses(self);
                    try self.expect(.RParen);
                    node.* = .{ .list_comp = .{ .expression = first, .clauses = clauses, .span = p_span } };
                    return node;
                }

                try items.append(self.allocator, first);

                if (self.match(.Comma)) {
                    is_tuple = true;
                    while (self.current.type != .RParen) {
                        try items.append(self.allocator, try self.parseExpr(.none));
                        if (!self.match(.Comma)) {
                            if (self.current.type != .RParen) return error.ParseError;
                            break;
                        }
                    }
                }
                try self.expect(.RParen);
            }

            if (is_tuple) {
                node.* = .{ .tuple_expr = .{ .items = items, .span = p_span } };
                return node;
            }
            const single = items.items[0];
            if (single.* == .binary) single.binary.is_parenthesized = true;
            return single;
        },
        .LBrace => {
            self.advance();
            if (self.match(.RBrace)) {
                node.* = .{ .dict_expr = .{ .keys = .empty, .values = .empty, .span = p_span } };
                return node;
            }
            var keys: std.ArrayList(*ast.Node) = .empty;
            var values: std.ArrayList(*ast.Node) = .empty;
            const first_expr = try self.parseExpr(.none);
            if (self.current.type == .KeywordFor or (self.current.type == .KeywordAsync and self.peek_token.type == .KeywordFor)) {
                const clauses = try parseCompClauses(self);
                try self.expect(.RBrace);
                if (first_expr.* == .unary and std.mem.eql(u8, first_expr.unary.op, "**")) {
                    const dummy_val = try self.allocator.create(ast.Node);
                    dummy_val.* = .none;
                    node.* = .{ .dict_comp = .{ .key = first_expr, .value = dummy_val, .clauses = clauses, .span = p_span } };
                } else {
                    node.* = .{ .set_comp = .{ .expression = first_expr, .clauses = clauses, .span = p_span } };
                }
                return node;
            }
            if (first_expr.* == .unary and std.mem.eql(u8, first_expr.unary.op, "**")) {
                try keys.append(self.allocator, first_expr);
                const dummy_val = try self.allocator.create(ast.Node);
                dummy_val.* = .none;
                try values.append(self.allocator, dummy_val);
                if (!self.match(.Comma) and self.current.type != .RBrace) return error.ParseError;
            } else if (self.match(.Colon)) {
                const first_val = try self.parseExpr(.none);
                if (self.current.type == .KeywordFor or (self.current.type == .KeywordAsync and self.peek_token.type == .KeywordFor)) {
                    const clauses = try parseCompClauses(self);
                    try self.expect(.RBrace);
                    node.* = .{ .dict_comp = .{ .key = first_expr, .value = first_val, .clauses = clauses, .span = p_span } };
                    return node;
                }
                try keys.append(self.allocator, first_expr);
                try values.append(self.allocator, first_val);
                if (!self.match(.Comma) and self.current.type != .RBrace) return error.ParseError;
            } else {
                try keys.append(self.allocator, first_expr);
                if (!self.match(.Comma) and self.current.type != .RBrace) return error.ParseError;
            }
            while (self.current.type != .RBrace) {
                const key_expr = try self.parseExpr(.none);
                try keys.append(self.allocator, key_expr);
                if (key_expr.* == .unary and std.mem.eql(u8, key_expr.unary.op, "**")) {
                    const dummy_val = try self.allocator.create(ast.Node);
                    dummy_val.* = .none;
                    try values.append(self.allocator, dummy_val);
                } else if (self.match(.Colon)) {
                    try values.append(self.allocator, try self.parseExpr(.none));
                } else if (values.items.len > 0) {
                    return error.ParseError;
                }
                if (!self.match(.Comma)) {
                    if (self.current.type != .RBrace) return error.ParseError;
                    break;
                }
            }
            try self.expect(.RBrace);
            node.* = .{ .dict_expr = .{ .keys = keys, .values = values, .span = p_span } };
        },
        .KeywordYield => {
            self.advance();
            var is_from = false;
            var val: ?*ast.Node = null;
            if (self.match(.KeywordFrom)) {
                is_from = true;
                val = try self.parseExpr(.none);
            } else if (self.current.type != .Newline and self.current.type != .RParen and self.current.type != .Semicolon and self.current.type != .RBracket and self.current.type != .RBrace) {
                val = try self.parseExpr(.none);
            }
            node.* = .{ .yield_expr = .{ .value = val, .is_from = is_from, .span = p_span } };
        },
        .KeywordLambda => {
            self.advance();
            var params = std.ArrayList(ast.Param).empty;
            while (self.current.type != .Colon and self.current.type != .EOF) {
                if (self.match(.StarStar)) {
                    const p_name = self.current.lexeme;
                    try self.expect(.Identifier);
                    try params.append(self.allocator, .{ .name = p_name, .type_ann = null, .is_varkw = true });
                    _ = self.match(.Comma);
                    continue;
                } else if (self.match(.Star)) {
                    if (self.current.type == .Identifier) {
                        const p_name = self.current.lexeme;
                        self.advance();
                        try params.append(self.allocator, .{ .name = p_name, .type_ann = null, .is_vararg = true });
                    }
                    _ = self.match(.Comma);
                    continue;
                } else if (self.current.type == .Identifier) {
                    const p_name = self.current.lexeme;
                    self.advance();
                    var def_val: ?*ast.Node = null;
                    if (self.match(.Eq)) def_val = try self.parseExpr(.assignment);
                    try params.append(self.allocator, .{ .name = p_name, .type_ann = null, .default_value = def_val });
                    _ = self.match(.Comma);
                    continue;
                } else break;
            }
            try self.expect(.Colon);
            const body = try self.parseExpr(.none);
            node.* = .{ .lambda_expr = .{ .params = params, .body = body, .span = p_span } };
        },
        else => {
            if (!self.quiet) {
                std.debug.print("ParseError on line {d}:{d} (parsePrefix): Token: {any} '{s}'\n", .{ self.current.line, self.current.col, self.current.type, self.current.lexeme });
            }
            return error.ParseError;
        },
    }
    return node;
}

pub fn parseCompClauses(self: *Parser) !std.ArrayList(ast.CompClause) {
    var clauses = std.ArrayList(ast.CompClause).empty;
    while (self.current.type == .KeywordFor or (self.current.type == .KeywordAsync and self.peek_token.type == .KeywordFor)) {
        const c_span = self.curSpan();
        var is_async_comp = false;
        if (self.match(.KeywordAsync)) is_async_comp = true;
        self.advance(); // skip 'for'
        var targets_buf: std.ArrayList(u8) = .empty;
        var p_depth: usize = 0;
        while (true) {
            if (self.current.type == .LParen or self.current.type == .LBracket) {
                p_depth += 1;
                self.advance();
                continue;
            }
            if (self.current.type == .RParen or self.current.type == .RBracket) {
                if (p_depth > 0) p_depth -= 1;
                self.advance();
                if (p_depth == 0 and self.current.type != .Comma) break;
                continue;
            }
            try targets_buf.appendSlice(self.allocator, self.current.lexeme);
            try self.expect(.Identifier);
            if (self.match(.Comma)) {
                try targets_buf.append(self.allocator, ',');
                if (p_depth > 0 and (self.current.type == .RParen or self.current.type == .RBracket)) {
                    p_depth -= 1;
                    self.advance();
                    if (p_depth == 0 and self.current.type != .Comma) break;
                }
            } else if (p_depth > 0 and (self.current.type == .RParen or self.current.type == .RBracket)) {
                p_depth -= 1;
                self.advance();
                if (p_depth == 0 and self.current.type != .Comma) break;
            } else break;
        }
        while (p_depth > 0) : (p_depth -= 1) {
            if (self.current.type == .RParen or self.current.type == .RBracket) self.advance();
        }
        const target_name = targets_buf.items;
        try self.expect(.KeywordIn);
        const iter_expr = try self.parseExpr(.ternary);
        var cond: ?*ast.Node = null;
        while (self.current.type == .KeywordIf) {
            self.advance();
            const next_cond = try self.parseExpr(.ternary);
            if (cond) |c| {
                const bin = try self.allocator.create(ast.Node);
                bin.* = .{ .binary = .{ .op = "and", .left = c, .right = next_cond, .span = c_span } };
                cond = bin;
            } else {
                cond = next_cond;
            }
        }
        try clauses.append(self.allocator, .{
            .target = target_name,
            .iterable = iter_expr,
            .condition = cond,
            .is_async = is_async_comp,
            .span = c_span,
        });
    }
    return clauses;
}
