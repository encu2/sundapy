const std = @import("std");
const ast = @import("../core/ast.zig");
const lexer = @import("../lexer/lexer.zig");
const Parser = @import("parser.zig").Parser;
const TokenType = lexer.TokenType;

const stmt_assign = @import("stmt_assign_parse.zig");
const stmt_decl = @import("stmt_decl.zig");
const isAugAssignOp = stmt_assign.isAugAssignOp;
const augAssignOpToBinOp = stmt_assign.augAssignOpToBinOp;
const parseCommaTuple = stmt_assign.parseCommaTuple;

pub fn parseBlock(self: *Parser) anyerror!std.ArrayList(*ast.Node) {
    try self.checkLexerErr();
    var stmts: std.ArrayList(*ast.Node) = .empty;
    errdefer stmts.deinit(self.allocator);
    if (self.match(.Newline)) {
        try self.expect(.Indent);
        while (self.current.type != .Dedent and self.current.type != .EOF) {
            try self.checkLexerErr();
            if (self.match(.Newline)) continue;
            if (self.match(.Semicolon)) continue;
            const stmt = try self.parseStmt();
            if (stmt.* == .compound_stmt) {
                for (stmt.compound_stmt.items.items) |s| try stmts.append(self.allocator, s);
            } else {
                try stmts.append(self.allocator, stmt);
            }
        }
        if (self.current.type == .Dedent) self.advance();
    } else {
        while (self.current.type != .Newline and self.current.type != .EOF and self.current.type != .Dedent) {
            try self.checkLexerErr();
            if (self.match(.Semicolon)) continue;
            const stmt = try self.parseStmt();
            if (stmt.* == .compound_stmt) {
                for (stmt.compound_stmt.items.items) |s| try stmts.append(self.allocator, s);
            } else {
                try stmts.append(self.allocator, stmt);
            }
        }
        _ = self.match(.Newline);
    }
    return stmts;
}

pub fn parseStmt(self: *Parser) anyerror!*ast.Node {
    while (self.match(.Newline)) {}
    try self.checkLexerErr();
    const s_span = self.curSpan();

    if (self.match(.KeywordPass)) { try self.consumeStmtEnd(); const node = try self.allocator.create(ast.Node); node.* = .pass_stmt; return node; }
    if (self.match(.Ellipsis)) { try self.consumeStmtEnd(); const node = try self.allocator.create(ast.Node); node.* = .ellipsis; return node; }
    if (self.match(.KeywordContinue)) { try self.consumeStmtEnd(); const node = try self.allocator.create(ast.Node); node.* = .continue_stmt; return node; }
    if (self.match(.KeywordBreak)) { try self.consumeStmtEnd(); const node = try self.allocator.create(ast.Node); node.* = .break_stmt; return node; }
    if (self.match(.KeywordDel)) {
        const first = try self.parseExpr(.none);
        if (self.match(.Comma)) {
            var del_stmts: std.ArrayList(*ast.Node) = .empty;
            const d1 = try self.allocator.create(ast.Node);
            d1.* = .{ .del_stmt = .{ .target = first, .span = s_span } };
            try del_stmts.append(self.allocator, d1);
            while (self.current.type != .Newline and self.current.type != .Semicolon and self.current.type != .EOF and self.current.type != .Dedent) {
                const next_target = try self.parseExpr(.none);
                const d_next = try self.allocator.create(ast.Node);
                d_next.* = .{ .del_stmt = .{ .target = next_target, .span = s_span } };
                try del_stmts.append(self.allocator, d_next);
                if (!self.match(.Comma)) break;
            }
            try self.consumeStmtEnd();
            const comp = try self.allocator.create(ast.Node);
            comp.* = .{ .compound_stmt = .{ .items = del_stmts, .span = s_span } };
            return comp;
        }
        try self.consumeStmtEnd();
        const node = try self.allocator.create(ast.Node);
        node.* = .{ .del_stmt = .{ .target = first, .span = s_span } };
        return node;
    }
    if (self.match(.KeywordAssert)) {
        const cond = try self.parseExpr(.none);
        var msg: ?*ast.Node = null;
        if (self.match(.Comma)) msg = try self.parseExpr(.none);
        try self.consumeStmtEnd();
        const node = try self.allocator.create(ast.Node);
        node.* = .{ .assert_stmt = .{ .condition = cond, .message = msg, .span = s_span } };
        return node;
    }
    if (self.match(.KeywordReturn)) {
        var val: ?*ast.Node = null;
        if (self.current.type != .Newline and self.current.type != .Semicolon and self.current.type != .Dedent and self.current.type != .EOF) {
            val = try self.parseExpr(.none);
            if (self.match(.Comma)) val = try parseCommaTuple(self, val.?);
        }
        try self.consumeStmtEnd();
        const node = try self.allocator.create(ast.Node);
        node.* = .{ .return_stmt = .{ .value = val, .span = s_span } };
        return node;
    }
    if (self.match(.KeywordYield)) {
        var is_from = false;
        var val: ?*ast.Node = null;
        if (self.match(.KeywordFrom)) {
            is_from = true;
            val = try self.parseExpr(.none);
        } else if (self.current.type != .Newline and self.current.type != .Semicolon and self.current.type != .Dedent and self.current.type != .EOF) {
            val = try self.parseExpr(.none);
            if (self.match(.Comma)) val = try parseCommaTuple(self, val.?);
        }
        try self.consumeStmtEnd();
        const node = try self.allocator.create(ast.Node);
        node.* = .{ .yield_stmt = .{ .value = val, .is_from = is_from, .span = s_span } };
        return node;
    }
    if (self.match(.KeywordRaise)) {
        var val: ?*ast.Node = null;
        var from_exc: ?*ast.Node = null;
        if (self.current.type != .Newline and self.current.type != .Semicolon and self.current.type != .Dedent and self.current.type != .EOF) {
            val = try self.parseExpr(.none);
            if (self.match(.KeywordFrom)) from_exc = try self.parseExpr(.none);
        }
        try self.consumeStmtEnd();
        const node = try self.allocator.create(ast.Node);
        node.* = .{ .raise_stmt = .{ .value = val, .from_exc = from_exc, .span = s_span } };
        return node;
    }
    if (self.match(.KeywordTry)) return try @import("stmt_control_parse.zig").parseTryStmt(self);
    if (self.match(.KeywordIf)) return try @import("stmt_control_parse.zig").parseIfStmt(self);
    if (self.current.type == .Identifier and std.mem.eql(u8, self.current.lexeme, "match") and stmt_decl.isMatchStmt(self)) {
        self.advance();
        return try @import("stmt_control_parse.zig").parseMatchStmt(self);
    }
    if (self.current.type == .Identifier and (std.mem.eql(u8, self.current.lexeme, "defer") or std.mem.eql(u8, self.current.lexeme, "errdefer")) and stmt_decl.isDeferStmt(self)) {
        const is_err = std.mem.eql(u8, self.current.lexeme, "errdefer");
        self.advance();
        return try @import("stmt_control_parse.zig").parseDeferStmt(self, is_err, s_span);
    }
    if (self.match(.KeywordWhile)) return try @import("stmt_control_parse.zig").parseWhileStmt(self);
    if (self.match(.KeywordFor)) return try @import("stmt_control_parse.zig").parseForStmt(self, false);
    if (self.match(.KeywordWith)) return try @import("stmt_control_parse.zig").parseWithStmt(self, false);
    if (self.match(.DirectiveStrict)) {
        try self.consumeStmtEnd();
        const node = try self.allocator.create(ast.Node);
        node.* = .directive_strict;
        return node;
    }

    if (self.match(.KeywordGlobal)) {
        var names: std.ArrayList(u8) = .empty;
        try names.appendSlice(self.allocator, self.current.lexeme);
        try self.expect(.Identifier);
        while (self.match(.Comma)) {
            try names.appendSlice(self.allocator, ", ");
            try names.appendSlice(self.allocator, self.current.lexeme);
            try self.expect(.Identifier);
        }
        try self.consumeStmtEnd();
        const node = try self.allocator.create(ast.Node);
        node.* = .{ .global_decl = .{ .name = names.items, .span = s_span } };
        return node;
    }

    if (self.match(.KeywordNonlocal)) {
        var names: std.ArrayList(u8) = .empty;
        try names.appendSlice(self.allocator, self.current.lexeme);
        try self.expect(.Identifier);
        while (self.match(.Comma)) {
            try names.appendSlice(self.allocator, ", ");
            try names.appendSlice(self.allocator, self.current.lexeme);
            try self.expect(.Identifier);
        }
        try self.consumeStmtEnd();
        const node = try self.allocator.create(ast.Node);
        node.* = .{ .nonlocal_decl = .{ .name = names.items, .span = s_span } };
        return node;
    }

    if (self.current.type == .Identifier and std.mem.eql(u8, self.current.lexeme, "type") and stmt_decl.isTypeAliasStmt(self)) {
        self.advance();
        const alias_name = self.current.lexeme;
        try self.expect(.Identifier);
        const type_params = try stmt_decl.parseTypeParams(self);
        try self.expect(.Eq);
        var rhs = try self.parseExpr(.none);
        if (self.match(.Comma)) rhs = try parseCommaTuple(self, rhs);
        try self.consumeStmtEnd();
        const node = try self.allocator.create(ast.Node);
        node.* = .{ .type_alias = .{ .name = alias_name, .type_params = type_params, .value = rhs, .span = s_span } };
        return node;
    }

    if (self.current.type == .Identifier and std.mem.eql(u8, self.current.lexeme, "const") and self.peek_token.type == .Identifier) {
        self.advance();
        const target = self.current.lexeme;
        try self.expect(.Identifier);
        var type_ann: ?[]const u8 = null;
        if (self.match(.Colon)) {
            const t_node = try self.parseExpr(.none);
            type_ann = try stmt_decl.formatTypeAnn(self.allocator, t_node);
        }
        try self.expect(.Eq);
        const val = try self.parseExpr(.none);
        try self.consumeStmtEnd();
        const node = try self.allocator.create(ast.Node);
        node.* = .{ .const_assign = .{ .target = target, .type_ann = type_ann, .value = val, .span = s_span } };
        return node;
    }

    if (self.current.type == .Identifier and std.mem.eql(u8, self.current.lexeme, "lazy") and
        (self.peek_token.type == .KeywordImport or self.peek_token.type == .KeywordFrom))
    {
        self.advance();
        if (self.match(.KeywordImport)) return try @import("stmt_import_parse.zig").parseImportStmtLazy(self, true);
        if (self.match(.KeywordFrom)) return try @import("stmt_import_parse.zig").parseFromImportLazy(self, true);
    }

    var decorators: std.ArrayList(*ast.Node) = .empty;
    while (self.match(.At)) {
        const dec = try self.parseExpr(.none);
        try decorators.append(self.allocator, dec);
        try self.consumeStmtEnd();
        while (self.match(.Newline)) {}
    }

    if (self.match(.KeywordDef)) return try stmt_decl.parseDefStmt(self, false, decorators);
    if (self.match(.KeywordAsync)) {
        if (self.match(.KeywordDef)) return try stmt_decl.parseDefStmt(self, true, decorators);
        if (self.match(.KeywordWith)) {
            if (decorators.items.len > 0) return error.ParseError;
            return try @import("stmt_control_parse.zig").parseWithStmt(self, true);
        }
        if (self.match(.KeywordFor)) {
            if (decorators.items.len > 0) return error.ParseError;
            return try @import("stmt_control_parse.zig").parseForStmt(self, true);
        }
        if (!self.quiet) std.debug.print("ParseError on line {d}:{d}: syntax error at token {any} ('{s}')\n", .{ self.current.line, self.current.col, self.current.type, self.current.lexeme });
        return error.ParseError;
    }
    if (self.match(.KeywordClass)) return try stmt_decl.parseClassStmt(self, decorators);

    if (decorators.items.len > 0) {
        if (!self.quiet) std.debug.print("ParseError on line {d}:{d}: unexpected decorator before {any}\n", .{ self.current.line, self.current.col, self.current.type });
        return error.ParseError;
    }
    if (self.match(.KeywordImport)) return try @import("stmt_import_parse.zig").parseImportStmt(self);
    if (self.match(.KeywordFrom)) return try @import("stmt_import_parse.zig").parseFromImport(self);

    if (self.current.type == .Identifier) {
        if (self.peek_token.type == .Eq) {
            const target = self.current.lexeme;
            const id_span = self.curSpan();
            self.advance();
            self.advance();
            const target_node = try self.allocator.create(ast.Node);
            target_node.* = .{ .identifier = .{ .name = target, .span = id_span } };
            return try stmt_assign.parseAssignmentOrChained(self, target_node);
        } else if (isAugAssignOp(self.peek_token.type)) {
            const target = self.current.lexeme;
            const id_span = self.curSpan();
            self.advance();
            const op = augAssignOpToBinOp(self.current.type);
            self.advance();
            const val = try self.parseExpr(.none);
            try self.consumeStmtEnd();
            const target_ident = try self.allocator.create(ast.Node);
            target_ident.* = .{ .identifier = .{ .name = target, .span = id_span } };
            const desugared_val = try self.allocator.create(ast.Node);
            desugared_val.* = .{ .binary = .{ .left = target_ident, .op = op, .right = val, .span = id_span } };
            const node = try self.allocator.create(ast.Node);
            node.* = .{ .assign = .{ .target = target, .type_ann = null, .value = desugared_val, .span = id_span } };
            return node;
        } else if (self.peek_token.type == .Colon) {
            const target = self.current.lexeme;
            const id_span = self.curSpan();
            self.advance();
            self.advance();
            const type_ann_node = try self.parseExpr(.none);
            const type_ann = try stmt_decl.formatTypeAnn(self.allocator, type_ann_node);
            if (self.match(.Eq)) {
                const val = try self.parseExpr(.none);
                try self.consumeStmtEnd();
                const node = try self.allocator.create(ast.Node);
                node.* = .{ .assign = .{ .target = target, .type_ann = type_ann, .value = val, .span = id_span } };
                return node;
            }
            try self.consumeStmtEnd();
            const node = try self.allocator.create(ast.Node);
            node.* = .{ .ann_decl = .{ .target = target, .type_ann = type_ann, .span = id_span } };
            return node;
        }
    }

    const expr = try self.parseExpr(.none);

    if (self.match(.Comma)) {
        var items = std.ArrayList(*ast.Node).empty;
        try items.append(self.allocator, expr);
        while (self.current.type != .Newline and self.current.type != .Semicolon and self.current.type != .EOF and self.current.type != .Dedent and self.current.type != .Eq) {
            const item = try self.parseExpr(.none);
            try items.append(self.allocator, item);
            if (!self.match(.Comma)) break;
        }
        if (self.match(.Eq)) return try stmt_assign.parseTupleAssign(self, items);
        try self.consumeStmtEnd();
        const tup = try self.allocator.create(ast.Node);
        tup.* = .{ .tuple_expr = .{ .items = items, .span = s_span } };
        return tup;
    }

    if (expr.* == .starred and self.match(.Eq)) {
        std.debug.print("SyntaxError on line {d}:{d}: starred assignment target must be in a list or tuple\n", .{ self.current.line, self.current.col });
        return error.ParseError;
    }

    if (expr.* == .getattr and self.match(.Colon)) {
        _ = try self.parseExpr(.none);
        if (self.match(.Eq)) {
            var val = try self.parseExpr(.none);
            if (self.match(.Comma)) val = try parseCommaTuple(self, val);
            try self.consumeStmtEnd();
            const node = try self.allocator.create(ast.Node);
            node.* = .{ .setattr = .{ .target = expr.getattr.target, .attr = expr.getattr.attr, .value = val, .span = s_span } };
            return node;
        }
        try self.consumeStmtEnd();
        const node = try self.allocator.create(ast.Node);
        node.* = .pass_stmt;
        return node;
    }

    if ((expr.* == .getattr or expr.* == .subscript or expr.* == .slice or expr.* == .list_expr or expr.* == .tuple_expr) and self.match(.Eq)) {
        return try stmt_assign.parseAssignmentOrChained(self, expr);
    } else if (expr.* == .getattr and isAugAssignOp(self.current.type)) {
        const op = augAssignOpToBinOp(self.current.type);
        self.advance();
        const val = try self.parseExpr(.none);
        try self.consumeStmtEnd();
        const desugared_val = try self.allocator.create(ast.Node);
        desugared_val.* = .{ .binary = .{ .left = expr, .op = op, .right = val, .span = s_span } };
        const node = try self.allocator.create(ast.Node);
        node.* = .{ .setattr = .{ .target = expr.getattr.target, .attr = expr.getattr.attr, .value = desugared_val, .span = s_span } };
        return node;
    } else if (expr.* == .subscript and isAugAssignOp(self.current.type)) {
        const op = augAssignOpToBinOp(self.current.type);
        self.advance();
        const val = try self.parseExpr(.none);
        try self.consumeStmtEnd();
        const desugared_val = try self.allocator.create(ast.Node);
        desugared_val.* = .{ .binary = .{ .left = expr, .op = op, .right = val, .span = s_span } };
        const node = try self.allocator.create(ast.Node);
        node.* = .{ .subscript_assign = .{ .target = expr.subscript.target, .index = expr.subscript.index, .value = desugared_val, .span = s_span } };
        return node;
    }

    try self.consumeStmtEnd();
    return expr;
}
