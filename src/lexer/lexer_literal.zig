const std = @import("std");
const Lexer = @import("lexer.zig").Lexer;
const Token = @import("token.zig").Token;

fn isExpStart(src: []const u8, idx: usize) bool {
    if (idx >= src.len or (src[idx] != 'e' and src[idx] != 'E')) return false;
    var q = idx + 1;
    if (q < src.len and (src[q] == '+' or src[q] == '-')) q += 1;
    return q < src.len and std.ascii.isDigit(src[q]);
}

pub fn lexStringLiteral(self: *Lexer, quote: u8) []const u8 {
    const is_triple = (self.peek() == quote and self.pos + 1 < self.source.len and self.source[self.pos + 1] == quote);
    if (is_triple) {
        _ = self.advance();
        _ = self.advance();
        const s_start = self.pos;
        while (self.pos + 2 < self.source.len) {
            if (self.peek() == '\\' and self.pos + 1 < self.source.len) {
                _ = self.advance();
                if (self.peek() == '\r' and self.pos + 1 < self.source.len and self.source[self.pos + 1] == '\n') {
                    _ = self.advance();
                    _ = self.advance();
                    self.markNewline();
                    continue;
                }
                if (self.advance() == '\n') self.markNewline();
                continue;
            }
            if (self.source[self.pos] == quote and self.source[self.pos + 1] == quote and self.source[self.pos + 2] == quote) {
                const lex = self.source[s_start..self.pos];
                self.pos += 3;
                return lex;
            }
            if (self.advance() == '\n') self.markNewline();
        }
        return self.source[s_start..self.pos];
    }

    const s_start = self.pos;
    while (self.peek() != quote and self.peek() != 0 and self.peek() != '\n') {
        if (self.peek() == '\\' and self.pos + 1 < self.source.len) {
            _ = self.advance();
            if (self.peek() == '\r' and self.pos + 1 < self.source.len and self.source[self.pos + 1] == '\n') {
                _ = self.advance();
                _ = self.advance();
                self.markNewline();
                continue;
            }
            if (self.advance() == '\n') self.markNewline();
            continue;
        }
        _ = self.advance();
    }
    const lex = self.source[s_start..self.pos];
    if (self.peek() == quote) _ = self.advance();
    return lex;
}

pub fn lexRawStringLiteral(self: *Lexer, quote: u8) ![]const u8 {
    const raw = lexStringLiteral(self, quote);
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(self.allocator);
    for (raw) |ch| {
        if (ch == '\\') {
            try out.appendSlice(self.allocator, "\\\\");
        } else {
            try out.append(self.allocator, ch);
        }
    }
    return out.items;
}

fn appendRange(out: *std.ArrayList(u8), allocator: std.mem.Allocator, slice: []const u8, double_bs: bool) !void {
    if (!double_bs) {
        try out.appendSlice(allocator, slice);
        return;
    }
    for (slice) |ch| {
        if (ch == '\\') {
            try out.appendSlice(allocator, "\\\\");
        } else {
            try out.append(allocator, ch);
        }
    }
}

pub fn lexFStringLiteral(self: *Lexer, quote: u8, is_raw: bool) ![]const u8 {
    const is_triple = (self.peek() == quote and self.pos + 1 < self.source.len and self.source[self.pos + 1] == quote);
    if (is_triple) {
        _ = self.advance();
        _ = self.advance();
    }
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(self.allocator);
    var brace_depth: usize = 0;

    while (self.pos < self.source.len) {
        const ch = self.peek();
        if (brace_depth == 0) {
            if (is_triple) {
                if (self.pos + 2 < self.source.len and self.source[self.pos] == quote and self.source[self.pos + 1] == quote and self.source[self.pos + 2] == quote) {
                    self.pos += 3;
                    break;
                }
            } else {
                if (ch == quote) {
                    _ = self.advance();
                    break;
                }
                if (ch == '\n') break;
            }
            if (ch == '\\' and self.pos + 1 < self.source.len) {
                const start_esc = self.pos;
                _ = self.advance();
                if (self.peek() == '\r' and self.pos + 1 < self.source.len and self.source[self.pos + 1] == '\n') {
                    _ = self.advance();
                    _ = self.advance();
                    self.markNewline();
                } else if (self.advance() == '\n') {
                    self.markNewline();
                }
                try appendRange(&out, self.allocator, self.source[start_esc..self.pos], is_raw);
                continue;
            }
            if (ch == '{') {
                if (self.pos + 1 < self.source.len and self.source[self.pos + 1] == '{') {
                    try out.appendSlice(self.allocator, "{{");
                    self.pos += 2;
                    continue;
                }
                brace_depth = 1;
                try out.append(self.allocator, self.advance());
                continue;
            }
            const adv = self.advance();
            if (adv == '\n') self.markNewline();
            try out.append(self.allocator, adv);
        } else {
            if (ch == '"' or ch == '\'') {
                const q_pos = self.pos;
                const inner_q = self.advance();
                _ = lexStringLiteral(self, inner_q);
                try out.appendSlice(self.allocator, self.source[q_pos..self.pos]);
                continue;
            }
            if (ch == '#') {
                const c_start = self.pos;
                while (self.peek() != '\n' and self.peek() != 0) _ = self.advance();
                try out.appendSlice(self.allocator, self.source[c_start..self.pos]);
                continue;
            }
            if (ch == '{') {
                brace_depth += 1;
            } else if (ch == '}') {
                brace_depth -= 1;
            }
            const adv = self.advance();
            if (adv == '\n') self.markNewline();
            try out.append(self.allocator, adv);
        }
    }
    return out.items;
}

pub fn lexNumber(self: *Lexer) Token {
    const start = self.pos;
    const tok_line = self.line;
    const tok_col = self.colAt(start);
    if (self.source[start] == '0' and start + 1 < self.source.len) {
        const prefix = self.source[start + 1];
        if (prefix == 'x' or prefix == 'X') {
            self.pos += 2;
            while (std.ascii.isHex(self.peek()) or self.peek() == '_') _ = self.advance();
            return .{ .type = .Integer, .lexeme = self.source[start..self.pos], .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
        }
        if (prefix == 'b' or prefix == 'B') {
            self.pos += 2;
            while (self.peek() == '0' or self.peek() == '1' or self.peek() == '_') _ = self.advance();
            return .{ .type = .Integer, .lexeme = self.source[start..self.pos], .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
        }
        if (prefix == 'o' or prefix == 'O') {
            self.pos += 2;
            while ((self.peek() >= '0' and self.peek() <= '7') or self.peek() == '_') _ = self.advance();
            return .{ .type = .Integer, .lexeme = self.source[start..self.pos], .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
        }
    }

    var is_float = false;
    while (std.ascii.isDigit(self.peek()) or self.peek() == '_') _ = self.advance();

    const is_exp_after_dot = isExpStart(self.source, self.pos + 1);
    const is_attr_dot = !is_exp_after_dot and (self.pos + 1 < self.source.len and
        (std.ascii.isAlphabetic(self.source[self.pos + 1]) or self.source[self.pos + 1] == '_'));
    const is_ellipsis = (self.pos + 2 < self.source.len and self.source[self.pos + 1] == '.' and self.source[self.pos + 2] == '.');
    if (!is_attr_dot and self.peek() == '.' and !is_ellipsis) {
        is_float = true;
        _ = self.advance();
        while (std.ascii.isDigit(self.peek()) or self.peek() == '_') _ = self.advance();
    }
    if (isExpStart(self.source, self.pos)) {
        is_float = true;
        _ = self.advance();
        if (self.peek() == '+' or self.peek() == '-') _ = self.advance();
        while (std.ascii.isDigit(self.peek()) or self.peek() == '_') _ = self.advance();
    }
    return .{ .type = if (is_float) .Float else .Integer, .lexeme = self.source[start..self.pos], .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
}

pub fn lexDotFloat(self: *Lexer, start: usize, tok_line: usize, tok_col: usize) Token {
    while (std.ascii.isDigit(self.peek()) or self.peek() == '_') _ = self.advance();
    if (isExpStart(self.source, self.pos)) {
        _ = self.advance();
        if (self.peek() == '+' or self.peek() == '-') _ = self.advance();
        while (std.ascii.isDigit(self.peek()) or self.peek() == '_') _ = self.advance();
    }
    return .{ .type = .Float, .lexeme = self.source[start..self.pos], .line = tok_line, .col = tok_col, .start = start, .end = self.pos };
}
