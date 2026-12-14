const std = @import("std");
const ast = @import("../core/ast.zig");
const Parser = @import("parser.zig").Parser;

fn parseSliceOrExpr(self: *Parser, target_node: *ast.Node) anyerror!*ast.Node {
    const s_span = self.curSpan();
    if (self.current.type == .Colon) {
        self.advance();
        var slice_stop: ?*ast.Node = null;
        var slice_step: ?*ast.Node = null;
        if (self.current.type != .Colon and self.current.type != .Comma and self.current.type != .RBracket) {
            slice_stop = try self.parseExpr(.none);
        }
        if (self.match(.Colon)) {
            if (self.current.type != .Comma and self.current.type != .RBracket) {
                slice_step = try self.parseExpr(.none);
            }
        }
        const s_node = try self.allocator.create(ast.Node);
        s_node.* = .{ .slice = .{ .target = target_node, .start = null, .stop = slice_stop, .step = slice_step, .span = s_span } };
        return s_node;
    }
    const first = try self.parseExpr(.none);
    if (self.match(.Colon)) {
        var slice_stop: ?*ast.Node = null;
        var slice_step: ?*ast.Node = null;
        if (self.current.type != .Colon and self.current.type != .Comma and self.current.type != .RBracket) {
            slice_stop = try self.parseExpr(.none);
        }
        if (self.match(.Colon)) {
            if (self.current.type != .Comma and self.current.type != .RBracket) {
                slice_step = try self.parseExpr(.none);
            }
        }
        const s_node = try self.allocator.create(ast.Node);
        s_node.* = .{ .slice = .{ .target = target_node, .start = first, .stop = slice_stop, .step = slice_step, .span = s_span } };
        return s_node;
    }
    return first;
}

pub fn parseInfix(self: *Parser, left: *ast.Node) anyerror!*ast.Node {
    try self.checkLexerErr();
    const op_span = self.curSpan();
    const node = try self.allocator.create(ast.Node);
    const t = self.current.type;
    const op = self.current.lexeme;

    if (t == .LParen) {
        self.advance();
        var args: std.ArrayList(*ast.Node) = .empty;
        var kwargs: std.ArrayList(ast.KeywordArg) = .empty;
        while (self.current.type != .RParen) {
            if (self.current.type == .Identifier and self.peek_token.type == .Eq) {
                const kw_span = self.curSpan();
                const key = self.current.lexeme;
                self.advance();
                self.advance();
                const val = try self.parseExpr(.none);
                try kwargs.append(self.allocator, .{ .key = key, .value = val, .span = kw_span });
            } else {
                var arg_expr = try self.parseExpr(.none);
                if (self.current.type == .KeywordFor or (self.current.type == .KeywordAsync and self.peek_token.type == .KeywordFor)) {
                    const clauses = try @import("expr_prefix.zig").parseCompClauses(self);
                    const comp_node = try self.allocator.create(ast.Node);
                    comp_node.* = .{ .list_comp = .{ .expression = arg_expr, .clauses = clauses, .span = op_span } };
                    arg_expr = comp_node;
                }
                try args.append(self.allocator, arg_expr);
            }
            if (!self.match(.Comma)) {
                if (self.current.type != .RParen) return error.ParseError;
                break;
            }
        }
        try self.expect(.RParen);

        if (left.* == .getattr) {
            node.* = .{ .method_call = .{ .target = left.getattr.target, .method = left.getattr.attr, .args = args, .kwargs = kwargs, .span = ast.nodeSpan(left) } };
        } else {
            node.* = .{ .call = .{ .callee = left, .args = args, .kwargs = kwargs, .span = ast.nodeSpan(left) } };
        }
        return node;
    }

    if (t == .Dot) {
        self.advance();
        const attr = self.current.lexeme;
        try self.expect(.Identifier);
        node.* = .{ .getattr = .{ .target = left, .attr = attr, .span = op_span } };
        return node;
    }

    if (t == .QuestionDot) {
        self.advance();
        const attr = self.current.lexeme;
        try self.expect(.Identifier);
        node.* = .{ .safe_getattr = .{ .target = left, .attr = attr, .span = op_span } };
        return node;
    }

    if (t == .QuestionQuestion) {
        self.advance();
        const right = try self.parseExpr(.logicalOr);
        node.* = .{ .coalesce_expr = .{ .left = left, .right = right, .span = op_span } };
        return node;
    }

    if (t == .LBracket) {
        self.advance();
        const dummy_node = try self.allocator.create(ast.Node);
        dummy_node.* = .{ .dummy_expr = .{ .desc = "slice_item" } };
        const first_elem = try parseSliceOrExpr(self, dummy_node);
        if (self.match(.Comma)) {
            var items: std.ArrayList(*ast.Node) = .empty;
            try items.append(self.allocator, first_elem);
            while (self.current.type != .RBracket and self.current.type != .EOF) {
                try items.append(self.allocator, try parseSliceOrExpr(self, dummy_node));
                if (!self.match(.Comma)) break;
            }
            try self.expect(.RBracket);
            const tuple_node = try self.allocator.create(ast.Node);
            tuple_node.* = .{ .tuple_expr = .{ .items = items, .span = op_span } };
            node.* = .{ .subscript = .{ .target = left, .index = tuple_node, .span = op_span } };
            return node;
        }
        try self.expect(.RBracket);
        if (first_elem.* == .slice) {
            first_elem.slice.target = left;
            return first_elem;
        }
        node.* = .{ .subscript = .{ .target = left, .index = first_elem, .span = op_span } };
        return node;
    }

    if (t == .ColonEq) {
        self.advance();
        const right = try self.parseExpr(.none);
        node.* = .{ .assign_expr = .{ .target = left, .value = right, .span = op_span } };
        return node;
    }

    if (t == .KeywordIn) {
        self.advance();
        const right = try self.parseExpr(Parser.getPrecedence(.KeywordIn));
        node.* = .{ .binary = .{ .op = "in", .left = left, .right = right, .span = op_span } };
        return node;
    }
    if (t == .KeywordIs) {
        self.advance();
        if (self.current.type == .KeywordNot) {
            self.advance();
            const right = try self.parseExpr(Parser.getPrecedence(.KeywordIs));
            node.* = .{ .binary = .{ .op = "is_not", .left = left, .right = right, .span = op_span } };
            return node;
        }
        const right = try self.parseExpr(Parser.getPrecedence(.KeywordIs));
        node.* = .{ .binary = .{ .op = "is", .left = left, .right = right, .span = op_span } };
        return node;
    }
    if (t == .KeywordNot) {
        self.advance();
        if (self.current.type == .KeywordIn) {
            self.advance();
            const right = try self.parseExpr(Parser.getPrecedence(.KeywordNot));
            node.* = .{ .binary = .{ .op = "not_in", .left = left, .right = right, .span = op_span } };
            return node;
        }
        return error.ParseError;
    }

    if (t == .KeywordIf) {
        self.advance();
        const cond = try self.parseExpr(.none);
        try self.expect(.KeywordElse);
        const false_expr = try self.parseExpr(.assignment);
        node.* = .{ .ternary_expr = .{ .condition = cond, .true_expr = left, .false_expr = false_expr, .span = op_span } };
        return node;
    }

    self.advance();
    const next_prec: @import("parser.zig").Precedence = if (t == .StarStar) .unary else Parser.getPrecedence(t);
    const right = try self.parseExpr(next_prec);
    node.* = .{ .binary = .{ .op = op, .left = left, .right = right, .span = op_span } };
    return node;
}
