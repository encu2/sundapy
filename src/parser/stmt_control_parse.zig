const std = @import("std");
const ast = @import("../core/ast.zig");
const Parser = @import("parser.zig").Parser;

pub fn parseTryStmt(self: *Parser) anyerror!*ast.Node {
    const start_span = self.curSpan();
    try self.expect(.Colon);
    const try_block = try self.parseBlock();

    var except_clauses = std.ArrayList(ast.ExceptClause).empty;
    var first_except_block: ?std.ArrayList(*ast.Node) = null;
    var first_except_type: ?[]const u8 = null;
    var first_except_as: ?[]const u8 = null;
    var first_is_star = false;

    while (self.match(.KeywordExcept)) {
        const ec_span = self.curSpan();
        var is_star = false;
        if (self.match(.Star)) is_star = true;
        var exc_type: ?[]const u8 = null;
        var exc_as: ?[]const u8 = null;
        if (self.current.type != .Colon) {
            const start_ptr = self.current.lexeme.ptr;
            var end_ptr = start_ptr;
            var paren_depth: usize = 0;
            while (self.current.type != .EOF) {
                if (self.current.type == .LParen or self.current.type == .LBracket) {
                    paren_depth += 1;
                } else if (self.current.type == .RParen or self.current.type == .RBracket) {
                    if (paren_depth > 0) paren_depth -= 1;
                } else if (paren_depth == 0) {
                    if (self.current.type == .KeywordAs or self.current.type == .Colon) {
                        end_ptr = self.current.lexeme.ptr;
                        break;
                    }
                }
                end_ptr = self.current.lexeme.ptr + self.current.lexeme.len;
                self.advance();
            }
            const type_len = @intFromPtr(end_ptr) - @intFromPtr(start_ptr);
            exc_type = std.mem.trim(u8, start_ptr[0..type_len], " \t\r\n");

            if (self.match(.KeywordAs)) {
                if (self.current.type == .Identifier) {
                    exc_as = self.current.lexeme;
                    self.advance();
                }
            }
        }
        while (self.current.type != .Colon and self.current.type != .EOF) self.advance();
        try self.expect(.Colon);
        const block = try self.parseBlock();
        if (first_except_block == null) {
            first_except_block = block;
            first_except_type = exc_type;
            first_except_as = exc_as;
            first_is_star = is_star;
        }
        try except_clauses.append(self.allocator, .{
            .except_type = exc_type,
            .except_as = exc_as,
            .is_star = is_star,
            .body = block,
            .span = ec_span,
        });
    }

    var else_block: ?std.ArrayList(*ast.Node) = null;
    if (self.match(.KeywordElse)) {
        try self.expect(.Colon);
        else_block = try self.parseBlock();
    }

    var finally_block: ?std.ArrayList(*ast.Node) = null;
    if (self.match(.KeywordFinally)) {
        try self.expect(.Colon);
        finally_block = try self.parseBlock();
    }

    const node = try self.allocator.create(ast.Node);
    node.* = .{ .try_stmt = .{
        .body = try_block,
        .except_clauses = except_clauses,
        .except_branch = first_except_block,
        .except_type = first_except_type,
        .except_as = first_except_as,
        .is_star = first_is_star,
        .finally_branch = finally_block,
        .else_branch = else_block,
        .span = start_span,
    } };
    return node;
}

pub fn parseIfStmt(self: *Parser) anyerror!*ast.Node {
    const start_span = self.curSpan();
    const cond = try self.parseExpr(.none);
    try self.expect(.Colon);
    const block = try self.parseBlock();

    var elifs: std.ArrayList(ast.ElifBranch) = .empty;
    while (self.match(.KeywordElif)) {
        const es = self.curSpan();
        const econd = try self.parseExpr(.none);
        try self.expect(.Colon);
        const eblock = try self.parseBlock();
        try elifs.append(self.allocator, .{ .condition = econd, .then_branch = eblock, .span = es });
    }

    var else_branch: ?std.ArrayList(*ast.Node) = null;
    if (self.match(.KeywordElse)) {
        try self.expect(.Colon);
        else_branch = try self.parseBlock();
    }

    const node = try self.allocator.create(ast.Node);
    node.* = .{ .if_stmt = .{ .condition = cond, .then_branch = block, .elifs = elifs, .else_branch = else_branch, .span = start_span } };
    return node;
}

pub fn parseMatchStmt(self: *Parser) anyerror!*ast.Node {
    const start_span = self.curSpan();
    const subject = try self.parseExpr(.none);
    try self.expect(.Colon);
    try self.expect(.Newline);
    try self.expect(.Indent);
    var cases: std.ArrayList(ast.CaseBranch) = .empty;
    while (self.current.type != .Dedent and self.current.type != .EOF) {
        if (self.match(.Newline)) continue;
        if (self.current.type == .Identifier and std.mem.eql(u8, self.current.lexeme, "case")) {
            const cspan = self.curSpan();
            self.advance();
            var pattern = try self.parseExpr(.logicalOr);
            if (self.match(.Comma)) {
                var items: std.ArrayList(*ast.Node) = .empty;
                try items.append(self.allocator, pattern);
                while (self.current.type != .Colon and self.current.type != .KeywordIf and self.current.type != .KeywordAs and self.current.type != .EOF) {
                    try items.append(self.allocator, try self.parseExpr(.logicalOr));
                    if (!self.match(.Comma)) break;
                }
                const tup = try self.allocator.create(ast.Node);
                tup.* = .{ .tuple_expr = .{ .items = items, .span = cspan } };
                pattern = tup;
            }
            var as_name: ?[]const u8 = null;
            if (self.match(.KeywordAs)) {
                as_name = self.current.lexeme;
                try self.expect(.Identifier);
            }
            var guard: ?*ast.Node = null;
            if (self.match(.KeywordIf)) guard = try self.parseExpr(.none);
            try self.expect(.Colon);
            const block = try self.parseBlock();
            try cases.append(self.allocator, .{ .pattern = pattern, .guard = guard, .as_name = as_name, .body = block, .span = cspan });
        } else {
            if (!self.quiet) std.debug.print("ParseError: expected 'case' inside match block, got {any} ('{s}') on line {d}:{d}\n", .{ self.current.type, self.current.lexeme, self.current.line, self.current.col });
            return error.ParseError;
        }
    }
    if (self.current.type == .Dedent) self.advance();
    const node = try self.allocator.create(ast.Node);
    node.* = .{ .match_stmt = .{ .subject = subject, .cases = cases, .span = start_span } };
    return node;
}

pub fn parseWhileStmt(self: *Parser) anyerror!*ast.Node {
    const start_span = self.curSpan();
    const cond = try self.parseExpr(.none);
    try self.expect(.Colon);
    const block = try self.parseBlock();
    var else_block: ?std.ArrayList(*ast.Node) = null;
    if (self.match(.KeywordElse)) {
        try self.expect(.Colon);
        else_block = try self.parseBlock();
    }
    const node = try self.allocator.create(ast.Node);
    node.* = .{ .while_stmt = .{ .condition = cond, .body = block, .else_body = else_block, .span = start_span } };
    return node;
}

pub fn parseForStmt(self: *Parser, is_async: bool) anyerror!*ast.Node {
    const start_span = self.curSpan();
    const start_pos = self.current.lexeme.ptr;
    while (self.current.type != .KeywordIn and self.current.type != .EOF) self.advance();
    const len = @intFromPtr(self.current.lexeme.ptr) - @intFromPtr(start_pos);
    const iter_name = start_pos[0..len];
    try self.expect(.KeywordIn);
    var iter = try self.parseExpr(.none);
    if (self.match(.Comma)) iter = try @import("stmt_assign_parse.zig").parseCommaTuple(self, iter);
    try self.expect(.Colon);
    const block = try self.parseBlock();
    var else_block: ?std.ArrayList(*ast.Node) = null;
    if (self.match(.KeywordElse)) {
        try self.expect(.Colon);
        else_block = try self.parseBlock();
    }
    const node = try self.allocator.create(ast.Node);
    node.* = .{ .for_stmt = .{ .is_async = is_async, .iterator = iter_name, .iterable = iter, .body = block, .else_body = else_block, .span = start_span } };
    return node;
}

pub fn parseWithStmt(self: *Parser, is_async: bool) anyerror!*ast.Node {
    const start_span = self.curSpan();
    var is_parenthesized = false;
    if (self.match(.LParen)) is_parenthesized = true;

    var items = std.ArrayList(struct { expr: *ast.Node, as_name: ?[]const u8 }).empty;
    defer items.deinit(self.allocator);

    while (true) {
        const context_expr = try self.parseExpr(.none);
        var as_name: ?[]const u8 = null;
        if (self.match(.KeywordAs)) {
            const start_ptr = self.current.lexeme.ptr;
            var end_ptr = start_ptr + self.current.lexeme.len;
            self.advance();
            while (self.match(.Dot)) {
                if (self.current.type == .Identifier) {
                    end_ptr = self.current.lexeme.ptr + self.current.lexeme.len;
                    self.advance();
                } else break;
            }
            const len = @intFromPtr(end_ptr) - @intFromPtr(start_ptr);
            as_name = start_ptr[0..len];
        }
        try items.append(self.allocator, .{ .expr = context_expr, .as_name = as_name });
        if (!self.match(.Comma)) break;
        if (is_parenthesized and self.current.type == .RParen) break;
        if (self.current.type == .Colon) break;
    }
    if (is_parenthesized) try self.expect(.RParen);
    try self.expect(.Colon);
    const body = try self.parseBlock();

    var cur_body = body;
    var idx = items.items.len;
    var result_node: *ast.Node = undefined;
    while (idx > 0) {
        idx -= 1;
        const item = items.items[idx];
        const node = try self.allocator.create(ast.Node);
        node.* = .{ .with_stmt = .{
            .context_expr = item.expr,
            .as_name = item.as_name,
            .body = cur_body,
            .is_async = is_async,
            .span = start_span,
        } };
        result_node = node;
        if (idx > 0) {
            var new_body = std.ArrayList(*ast.Node).empty;
            try new_body.append(self.allocator, node);
            cur_body = new_body;
        }
    }
    return result_node;
}

pub fn parseDeferStmt(self: *Parser, is_err: bool, start_span: ast.Span) anyerror!*ast.Node {
    var body: std.ArrayList(*ast.Node) = .empty;
    if (self.match(.Colon)) {
        body = try self.parseBlock();
    } else {
        const inner = try self.parseStmt();
        try body.append(self.allocator, inner);
    }
    const node = try self.allocator.create(ast.Node);
    node.* = if (is_err)
        .{ .errdefer_stmt = .{ .body = body, .span = start_span } }
    else
        .{ .defer_stmt = .{ .body = body, .span = start_span } };
    return node;
}

