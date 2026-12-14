const std = @import("std");
const ast = @import("../core/ast.zig");
const lexer_mod = @import("../lexer/lexer.zig");
const Lexer = lexer_mod.Lexer;
const Token = lexer_mod.Token;
const TokenType = lexer_mod.TokenType;

pub const Precedence = enum(u8) {
    none = 0,
    assignment = 1,
    ternary = 2,
    logicalOr = 3,
    logicalAnd = 4,
    not_op = 5,
    comparison = 6,
    bitwiseOr = 7,
    bitwiseXor = 8,
    bitwiseAnd = 9,
    shift = 10,
    term = 11,
    factor = 12,
    unary = 13,
    power = 14,
    call = 15,
    primary = 16,
};

pub const Parser = struct {
    allocator: std.mem.Allocator,
    lexer: *Lexer,
    current: Token,
    peek_token: Token,
    quiet: bool = false,
    lexer_err: ?anyerror = null,

    pub fn init(allocator: std.mem.Allocator, lexer: *Lexer) Parser {
        return initOpts(allocator, lexer, false);
    }

    pub fn initQuiet(allocator: std.mem.Allocator, lexer: *Lexer) Parser {
        return initOpts(allocator, lexer, true);
    }

    fn pullToken(self: *Parser) Token {
        return self.lexer.nextToken() catch |err| {
            if (self.lexer_err == null) self.lexer_err = err;
            return .{ .type = .EOF, .lexeme = "", .line = self.lexer.line, .col = self.lexer.colAt(self.lexer.pos), .start = self.lexer.pos, .end = self.lexer.pos };
        };
    }

    pub fn initOpts(allocator: std.mem.Allocator, lexer: *Lexer, quiet: bool) Parser {
        var p = Parser{
            .allocator = allocator,
            .lexer = lexer,
            .current = undefined,
            .peek_token = undefined,
            .quiet = quiet,
            .lexer_err = null,
        };
        p.current = p.pullToken();
        p.peek_token = p.pullToken();
        return p;
    }

    pub fn checkLexerErr(self: *const Parser) anyerror!void {
        if (self.lexer_err) |err| return err;
    }

    pub fn curSpan(self: *const Parser) ast.Span {
        return .{ .line = self.current.line, .col = self.current.col, .start = self.current.start, .end = self.current.end };
    }

    pub fn spanFrom(self: *const Parser, s: ast.Span) ast.Span {
        const end = if (self.current.start > s.end) self.current.start else s.end;
        return .{ .line = s.line, .col = s.col, .start = s.start, .end = end };
    }

    pub fn advance(self: *Parser) void {
        self.current = self.peek_token;
        self.peek_token = self.pullToken();
    }

    pub fn match(self: *Parser, t: TokenType) bool {
        if (self.current.type == t) {
            self.advance();
            return true;
        }
        return false;
    }

    pub fn expect(self: *Parser, t: TokenType) !void {
        try self.checkLexerErr();
        if (self.current.type == t) {
            self.advance();
        } else if (t == .Identifier and self.current.type == .KeywordFrom) {
            self.advance();
        } else {
            if (!self.quiet) {
                std.debug.print("ParseError on line {d}:{d} (expect): Expected {any}, got {any} '{s}'\n", .{ self.current.line, self.current.col, t, self.current.type, self.current.lexeme });
            }
            return error.ParseError;
        }
    }

    pub fn getPrecedence(t: TokenType) Precedence {
        return switch (t) {
            .ColonEq => .assignment,
            .KeywordIf => .ternary,
            .KeywordOr, .QuestionQuestion => .logicalOr,
            .KeywordAnd => .logicalAnd,
            .Pipe => .bitwiseOr,
            .Caret => .bitwiseXor,
            .Ampersand => .bitwiseAnd,
            .EqEq, .BangEq, .Lt, .Gt, .LtEq, .GtEq, .KeywordIn, .KeywordIs, .KeywordNot => .comparison,
            .LtLt, .GtGt => .shift,
            .Plus, .Minus => .term,
            .Star, .Slash, .SlashSlash, .Percent, .At => .factor,
            .StarStar => .power,
            .LParen, .Dot, .QuestionDot, .LBracket => .call,
            else => .none,
        };
    }

    pub fn parseProgram(self: *Parser) anyerror!std.ArrayList(*ast.Node) {
        try self.checkLexerErr();
        var stmts: std.ArrayList(*ast.Node) = .empty;
        errdefer stmts.deinit(self.allocator);
        while (self.current.type != .EOF) {
            try self.checkLexerErr();
            if (self.match(.Newline)) continue;
            if (self.match(.Semicolon)) continue;
            const stmt = try self.parseStmt();
            if (stmt.* == .compound_stmt) {
                for (stmt.compound_stmt.items.items) |s| {
                    try stmts.append(self.allocator, s);
                }
            } else {
                try stmts.append(self.allocator, stmt);
            }
        }
        try self.checkLexerErr();
        return stmts;
    }

    pub const parseBlock = @import("stmt.zig").parseBlock;
    pub fn consumeStmtEnd(self: *Parser) !void {
        try self.checkLexerErr();
        if (self.current.type == .Newline) return;
        if (self.match(.Semicolon)) return;
        if (self.current.type == .EOF or self.current.type == .Dedent) return;

        if (!self.quiet) {
            std.debug.print("ParseError on line {d}:{d}: expected newline or semicolon at end of statement, got {any} ('{s}')\n", .{ self.current.line, self.current.col, self.current.type, self.current.lexeme });
        }
        return error.ParseError;
    }

    pub const parseStmt = @import("stmt.zig").parseStmt;
    pub const parseExpr = @import("expr.zig").parseExpr;
};
