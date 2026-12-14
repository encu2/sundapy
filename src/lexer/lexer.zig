const std = @import("std");

const literal = @import("lexer_literal.zig");

pub const token_mod = @import("token.zig");
pub const TokenType = token_mod.TokenType;
pub const Token = token_mod.Token;

pub const Lexer = struct {
    allocator: std.mem.Allocator,
    source: []const u8,
    pos: usize,
    line: usize,
    line_start: usize,
    indents: std.ArrayList(usize),
    pending_tokens: std.ArrayList(Token),
    paren_level: usize,

    pub fn init(allocator: std.mem.Allocator, source: []const u8) Lexer {
        return Lexer{
            .allocator = allocator,
            .source = source,
            .pos = 0,
            .line = 1,
            .line_start = 0,
            .indents = .empty,
            .pending_tokens = .empty,
            .paren_level = 0,
        };
    }

    pub fn deinit(self: *Lexer) void {
        self.indents.deinit(self.allocator);
        self.pending_tokens.deinit(self.allocator);
    }

    pub fn currentIndent(self: *const Lexer) usize {
        if (self.indents.items.len == 0) return 0;
        return self.indents.items[self.indents.items.len - 1];
    }

    pub fn colAt(self: *const Lexer, offset: usize) usize {
        return (offset -| self.line_start) + 1;
    }

    pub fn markNewline(self: *Lexer) void {
        self.line += 1;
        self.line_start = self.pos;
    }

    pub fn peek(self: *Lexer) u8 {
        if (self.pos >= self.source.len) return 0;
        return self.source[self.pos];
    }

    pub fn advance(self: *Lexer) u8 {
        const c = self.peek();
        if (self.pos < self.source.len) self.pos += 1;
        return c;
    }

    fn tok(self: *const Lexer, t: TokenType, start: usize, line: usize, col: usize) Token {
        return .{ .type = t, .lexeme = self.source[start..self.pos], .line = line, .col = col, .start = start, .end = self.pos };
    }

    pub fn nextToken(self: *Lexer) !Token {
        if (self.pending_tokens.items.len > 0) {
            return self.pending_tokens.orderedRemove(0);
        }

        while (self.pos < self.source.len) {
            const c = self.peek();

            if (c == '\\') {
                _ = self.advance();
                if (self.peek() == '\n') {
                    _ = self.advance();
                    self.markNewline();
                } else if (self.peek() == '\r') {
                    _ = self.advance();
                    if (self.peek() == '\n') _ = self.advance();
                    self.markNewline();
                }
                continue;
            }

            if (c == ' ' or c == '\t' or c == '\r') {
                _ = self.advance();
                continue;
            }

            if (c == '\n') {
                const nl_start = self.pos;
                const nl_line = self.line;
                const nl_col = self.colAt(nl_start);
                _ = self.advance();
                self.markNewline();

                if (self.paren_level > 0) continue;

                var indent: usize = 0;
                while (self.peek() == ' ' or self.peek() == '\t') {
                    if (self.peek() == ' ') indent += 1 else indent += 4;
                    _ = self.advance();
                }

                if (self.peek() == '\n' or self.peek() == '\r' or self.peek() == 0) continue;

                if (self.peek() == '#') {
                    const is_strict = self.pos + 7 <= self.source.len and std.mem.eql(u8, self.source[self.pos .. self.pos + 7], "#strict");
                    if (!is_strict) continue;
                }

                const cur_ind = self.currentIndent();
                if (indent > cur_ind) {
                    try self.indents.append(self.allocator, indent);
                    try self.pending_tokens.append(self.allocator, .{ .type = .Indent, .lexeme = "", .line = self.line, .col = self.colAt(self.pos), .start = self.pos, .end = self.pos });
                } else if (indent < cur_ind) {
                    while (self.indents.items.len > 0 and self.indents.items[self.indents.items.len - 1] > indent) {
                        _ = self.indents.pop();
                        try self.pending_tokens.append(self.allocator, .{ .type = .Dedent, .lexeme = "", .line = self.line, .col = self.colAt(self.pos), .start = self.pos, .end = self.pos });
                    }
                }
                return .{ .type = .Newline, .lexeme = "\\n", .line = nl_line, .col = nl_col, .start = nl_start, .end = nl_start + 1 };
            }

            if (c == '#') {
                const start = self.pos;
                const tok_line = self.line;
                const tok_col = self.colAt(start);
                while (self.peek() != '\n' and self.peek() != 0) _ = self.advance();
                const lexeme = self.source[start..self.pos];
                if (std.mem.eql(u8, lexeme, "#strict")) {
                    return .{ .type = .DirectiveStrict, .lexeme = lexeme, .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
                }
                if (std.mem.startsWith(u8, lexeme, "#@link:") or std.mem.startsWith(u8, lexeme, "# @link:")) {
                    if (std.mem.indexOfScalar(u8, lexeme, ':')) |colon_pos| {
                        var it = std.mem.splitScalar(u8, lexeme[colon_pos + 1 ..], ',');
                        while (it.next()) |raw_lib| {
                            const lib = std.mem.trim(u8, raw_lib, " \t\r\n");
                            if (lib.len > 0) @import("../core/compiler.zig").addLinkLib(self.allocator, lib) catch {};
                        }
                    }
                }
                continue;
            }

            if (std.ascii.isAlphabetic(c) or c == '_') {
                const start = self.pos;
                const tok_line = self.line;
                const tok_col = self.colAt(start);
                if (try self.tryLexPrefixedString(c, start, tok_line, tok_col)) |st| return st;
                while (std.ascii.isAlphanumeric(self.peek()) or self.peek() == '_') _ = self.advance();
                const lexeme = self.source[start..self.pos];
                const tType = @import("lexer_keyword.zig").matchKeyword(lexeme);
                return .{ .type = tType, .lexeme = lexeme, .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
            }

            if (std.ascii.isDigit(c)) return literal.lexNumber(self);

            if (c == '"' or c == '\'') {
                const start = self.pos;
                const tok_line = self.line;
                const tok_col = self.colAt(start);
                const quote = self.advance();
                const lexeme = literal.lexStringLiteral(self, quote);
                return .{ .type = .String, .lexeme = lexeme, .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
            }

            return self.lexPunct();
        }

        while (self.indents.items.len > 0) {
            _ = self.indents.pop();
            try self.pending_tokens.append(self.allocator, .{ .type = .Dedent, .lexeme = "", .line = self.line, .col = self.colAt(self.pos), .start = self.pos, .end = self.pos });
        }

        if (self.pending_tokens.items.len > 0) return self.pending_tokens.orderedRemove(0);

        return .{ .type = .EOF, .lexeme = "", .line = self.line, .col = self.colAt(self.pos), .start = self.pos, .end = self.pos };
    }

    fn tryLexPrefixedString(self: *Lexer, c: u8, start: usize, tok_line: usize, tok_col: usize) !?Token {
        if ((c == 'f' or c == 'F') and self.pos + 1 < self.source.len and (self.source[self.pos + 1] == '"' or self.source[self.pos + 1] == '\'')) {
            _ = self.advance();
            const lex = try literal.lexFStringLiteral(self, self.advance(), false);
            return .{ .type = .FString, .lexeme = lex, .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
        }
        if ((c == 't' or c == 'T' or c == 'd' or c == 'D') and self.pos + 1 < self.source.len and (self.source[self.pos + 1] == '"' or self.source[self.pos + 1] == '\'')) {
            const is_tmpl = (c == 't' or c == 'T');
            _ = self.advance();
            const quote = self.advance();
            const lex = if (is_tmpl) try literal.lexFStringLiteral(self, quote, false) else literal.lexStringLiteral(self, quote);
            return .{ .type = if (is_tmpl) .TString else .DString, .lexeme = lex, .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
        }
        if (self.pos + 2 < self.source.len and (self.source[self.pos + 2] == '"' or self.source[self.pos + 2] == '\'')) {
            const c2 = self.source[self.pos + 1];
            const is_rb = ((c == 'r' or c == 'R') and (c2 == 'b' or c2 == 'B')) or ((c == 'b' or c == 'B') and (c2 == 'r' or c2 == 'R'));
            if (is_rb) {
                _ = self.advance();
                _ = self.advance();
                const lex = try literal.lexRawStringLiteral(self, self.advance());
                return .{ .type = .Bytes, .lexeme = lex, .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
            }
            const is_rf = ((c == 'r' or c == 'R') and (c2 == 'f' or c2 == 'F')) or ((c == 'f' or c == 'F') and (c2 == 'r' or c2 == 'R'));
            if (is_rf) {
                _ = self.advance();
                _ = self.advance();
                const lex = try literal.lexFStringLiteral(self, self.advance(), true);
                return .{ .type = .FString, .lexeme = lex, .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
            }
            const is_rt = ((c == 'r' or c == 'R') and (c2 == 't' or c2 == 'T')) or ((c == 't' or c == 'T') and (c2 == 'r' or c2 == 'R'));
            if (is_rt) {
                _ = self.advance();
                _ = self.advance();
                const lex = try literal.lexFStringLiteral(self, self.advance(), true);
                return .{ .type = .TString, .lexeme = lex, .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
            }
        }
        if ((c == 'b' or c == 'B' or c == 'r' or c == 'R' or c == 'u' or c == 'U') and self.pos + 1 < self.source.len and (self.source[self.pos + 1] == '"' or self.source[self.pos + 1] == '\'')) {
            const is_raw = (c == 'r' or c == 'R');
            const is_bytes = (c == 'b' or c == 'B');
            _ = self.advance();
            const quote = self.advance();
            const lex = if (is_raw) try literal.lexRawStringLiteral(self, quote) else literal.lexStringLiteral(self, quote);
            return .{ .type = if (is_bytes) .Bytes else .String, .lexeme = lex, .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
        }
        return null;
    }

    fn lexPunct(self: *Lexer) Token {
        const start = self.pos;
        const tok_line = self.line;
        const tok_col = self.colAt(start);
        const ch = self.advance();
        switch (ch) {
            '+' => {
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.PlusEq, start, tok_line, tok_col); }
                return self.tok(.Plus, start, tok_line, tok_col);
            },
            '-' => {
                if (self.peek() == '>') { _ = self.advance(); return self.tok(.Identifier, start, tok_line, tok_col); }
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.MinusEq, start, tok_line, tok_col); }
                return self.tok(.Minus, start, tok_line, tok_col);
            },
            '*' => {
                if (self.peek() == '*') {
                    _ = self.advance();
                    if (self.peek() == '=') { _ = self.advance(); return self.tok(.StarStarEq, start, tok_line, tok_col); }
                    return self.tok(.StarStar, start, tok_line, tok_col);
                }
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.StarEq, start, tok_line, tok_col); }
                return self.tok(.Star, start, tok_line, tok_col);
            },
            '/' => {
                if (self.peek() == '/') {
                    _ = self.advance();
                    if (self.peek() == '=') { _ = self.advance(); return self.tok(.SlashSlashEq, start, tok_line, tok_col); }
                    return self.tok(.SlashSlash, start, tok_line, tok_col);
                }
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.SlashEq, start, tok_line, tok_col); }
                return self.tok(.Slash, start, tok_line, tok_col);
            },
            '%' => {
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.PercentEq, start, tok_line, tok_col); }
                return self.tok(.Percent, start, tok_line, tok_col);
            },
            '!' => {
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.BangEq, start, tok_line, tok_col); }
                return self.tok(.Identifier, start, tok_line, tok_col);
            },
            '=' => {
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.EqEq, start, tok_line, tok_col); }
                return self.tok(.Eq, start, tok_line, tok_col);
            },
            '<' => {
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.LtEq, start, tok_line, tok_col); }
                if (self.peek() == '<') {
                    _ = self.advance();
                    if (self.peek() == '=') { _ = self.advance(); return self.tok(.LShiftEq, start, tok_line, tok_col); }
                    return self.tok(.LtLt, start, tok_line, tok_col);
                }
                return self.tok(.Lt, start, tok_line, tok_col);
            },
            '>' => {
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.GtEq, start, tok_line, tok_col); }
                if (self.peek() == '>') {
                    _ = self.advance();
                    if (self.peek() == '=') { _ = self.advance(); return self.tok(.RShiftEq, start, tok_line, tok_col); }
                    return self.tok(.GtGt, start, tok_line, tok_col);
                }
                return self.tok(.Gt, start, tok_line, tok_col);
            },
            '|' => {
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.PipeEq, start, tok_line, tok_col); }
                return self.tok(.Pipe, start, tok_line, tok_col);
            },
            '^' => {
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.CaretEq, start, tok_line, tok_col); }
                return self.tok(.Caret, start, tok_line, tok_col);
            },
            '&' => {
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.AmpersandEq, start, tok_line, tok_col); }
                return self.tok(.Ampersand, start, tok_line, tok_col);
            },
            '~' => return self.tok(.Tilde, start, tok_line, tok_col),
            ':' => {
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.ColonEq, start, tok_line, tok_col); }
                return self.tok(.Colon, start, tok_line, tok_col);
            },
            ';' => return self.tok(.Semicolon, start, tok_line, tok_col),
            ',' => return self.tok(.Comma, start, tok_line, tok_col),
            '.' => {
                if (self.peek() == '.' and self.pos + 1 < self.source.len and self.source[self.pos + 1] == '.') {
                    _ = self.advance();
                    _ = self.advance();
                    return self.tok(.Ellipsis, start, tok_line, tok_col);
                }
                if (std.ascii.isDigit(self.peek())) return literal.lexDotFloat(self, start, tok_line, tok_col);
                return self.tok(.Dot, start, tok_line, tok_col);
            },
            '?' => {
                if (self.peek() == '.') { _ = self.advance(); return self.tok(.QuestionDot, start, tok_line, tok_col); }
                if (self.peek() == '?') { _ = self.advance(); return self.tok(.QuestionQuestion, start, tok_line, tok_col); }
                return self.tok(.Identifier, start, tok_line, tok_col);
            },
            '@' => {
                if (self.peek() == '=') { _ = self.advance(); return self.tok(.AtEq, start, tok_line, tok_col); }
                return self.tok(.At, start, tok_line, tok_col);
            },
            '(' => { self.paren_level += 1; return self.tok(.LParen, start, tok_line, tok_col); },
            ')' => { if (self.paren_level > 0) self.paren_level -= 1; return self.tok(.RParen, start, tok_line, tok_col); },
            '[' => { self.paren_level += 1; return self.tok(.LBracket, start, tok_line, tok_col); },
            ']' => { if (self.paren_level > 0) self.paren_level -= 1; return self.tok(.RBracket, start, tok_line, tok_col); },
            '{' => { self.paren_level += 1; return self.tok(.LBrace, start, tok_line, tok_col); },
            '}' => { if (self.paren_level > 0) self.paren_level -= 1; return self.tok(.RBrace, start, tok_line, tok_col); },
            else => return self.tok(.Identifier, start, tok_line, tok_col),
        }
    }
};
