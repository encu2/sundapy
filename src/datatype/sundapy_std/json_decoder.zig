const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;

const MAX_JSON_DEPTH: usize = 512;

pub const Parser = struct {
    src: []const u8,
    pos: usize = 0,
    depth: usize = 0,
    alloc: std.mem.Allocator,

    fn skipWhitespace(self: *Parser) void {
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if (c == ' ' or c == '\t' or c == '\n' or c == '\r') {
                self.pos += 1;
            } else {
                break;
            }
        }
    }

    fn peek(self: *Parser) ?u8 {
        self.skipWhitespace();
        if (self.pos >= self.src.len) return null;
        return self.src[self.pos];
    }

    fn consume(self: *Parser) ?u8 {
        self.skipWhitespace();
        if (self.pos >= self.src.len) return null;
        const c = self.src[self.pos];
        self.pos += 1;
        return c;
    }

    pub fn parseValue(self: *Parser) anyerror!Dynamic {
        const c = self.peek() orelse return error.UnexpectedEof;
        return switch (c) {
            '{' => try self.parseObject(),
            '[' => try self.parseArray(),
            '"' => try self.parseString(),
            't', 'f' => try self.parseBool(),
            'n' => try self.parseNull(),
            '-', '0'...'9', 'N', 'I' => try self.parseNumber(),
            else => error.JsonSyntaxError,
        };
    }

    fn parseString(self: *Parser) anyerror!Dynamic {
        _ = self.consume(); // eat '"'
        const start = self.pos;
        var idx = start;
        var has_escapes = false;
        while (idx < self.src.len) : (idx += 1) {
            const b = self.src[idx];
            if (b == '"') {
                self.pos = idx + 1;
                const duped = try self.alloc.dupe(u8, self.src[start..idx]);
                return Dynamic.initStr(duped);
            } else if (b == '\\') {
                has_escapes = true;
                break;
            }
        }
        if (!has_escapes) return error.UnexpectedEof;

        var buf = std.ArrayList(u8).empty;
        errdefer buf.deinit(self.alloc);
        if (idx > start) {
            try buf.appendSlice(self.alloc, self.src[start..idx]);
        }
        self.pos = idx;

        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            self.pos += 1;
            if (c == '"') {
                return Dynamic.initStr(try buf.toOwnedSlice(self.alloc));
            } else if (c == '\\') {
                if (self.pos >= self.src.len) return error.UnexpectedEof;
                const esc = self.src[self.pos];
                self.pos += 1;
                switch (esc) {
                    '"' => try buf.append(self.alloc, '"'),
                    '\\' => try buf.append(self.alloc, '\\'),
                    '/' => try buf.append(self.alloc, '/'),
                    'b' => try buf.append(self.alloc, 0x08),
                    'f' => try buf.append(self.alloc, 0x0c),
                    'n' => try buf.append(self.alloc, '\n'),
                    'r' => try buf.append(self.alloc, '\r'),
                    't' => try buf.append(self.alloc, '\t'),
                    'u' => {
                        if (self.src.len - self.pos < 4) return error.UnexpectedEof;
                        const hex = self.src[self.pos .. self.pos + 4];
                        self.pos += 4;
                        const code1 = std.fmt.parseInt(u21, hex, 16) catch return error.JsonSyntaxError;
                        var cp: u21 = code1;
                        if (code1 >= 0xD800 and code1 <= 0xDBFF) {
                            if (self.src.len - self.pos < 6 or self.src[self.pos] != '\\' or self.src[self.pos + 1] != 'u') {
                                return error.JsonSyntaxError;
                            }
                            const lo = std.fmt.parseInt(u21, self.src[self.pos + 2 .. self.pos + 6], 16) catch return error.JsonSyntaxError;
                            if (lo < 0xDC00 or lo > 0xDFFF) return error.JsonSyntaxError;
                            self.pos += 6;
                            cp = 0x10000 + ((code1 - 0xD800) << 10) + (lo - 0xDC00);
                        } else if (code1 >= 0xDC00 and code1 <= 0xDFFF) {
                            return error.JsonSyntaxError;
                        }
                        var utf8_buf: [4]u8 = undefined;
                        const len = std.unicode.utf8Encode(cp, &utf8_buf) catch return error.JsonSyntaxError;
                        try buf.appendSlice(self.alloc, utf8_buf[0..len]);
                    },
                    else => try buf.append(self.alloc, esc),
                }
            } else {
                try buf.append(self.alloc, c);
            }
        }
        return error.UnexpectedEof;
    }

    fn parseArray(self: *Parser) anyerror!Dynamic {
        if (self.depth >= MAX_JSON_DEPTH) return error.JsonDepthError;
        self.depth += 1;
        defer self.depth -= 1;
        _ = self.consume(); // eat '['
        var list = std.ArrayList(Dynamic).empty;
        errdefer list.deinit(self.alloc);

        self.skipWhitespace();
        if (self.peek()) |p| {
            if (p == ']') {
                _ = self.consume();
                return Dynamic.initList(list);
            }
        }

        while (true) {
            const val = try self.parseValue();
            try list.append(self.alloc, val);

            self.skipWhitespace();
            const next_c = self.consume() orelse return error.UnexpectedEof;
            if (next_c == ']') {
                break;
            } else if (next_c == ',') {
                continue;
            } else {
                return error.JsonSyntaxError;
            }
        }
        return Dynamic.initList(list);
    }

    fn parseObject(self: *Parser) anyerror!Dynamic {
        if (self.depth >= MAX_JSON_DEPTH) return error.JsonDepthError;
        self.depth += 1;
        defer self.depth -= 1;
        _ = self.consume(); // eat '{'
        var dict_dyn = Dynamic.initDict(self.alloc);

        self.skipWhitespace();
        if (self.peek()) |p| {
            if (p == '}') {
                _ = self.consume();
                return dict_dyn;
            }
        }

        while (true) {
            self.skipWhitespace();
            if (self.peek() != '"') return error.JsonSyntaxError;
            const key_dyn = try self.parseString();

            self.skipWhitespace();
            const colon = self.consume() orelse return error.UnexpectedEof;
            if (colon != ':') return error.JsonSyntaxError;

            const val = try self.parseValue();
            try dict_dyn.value.dict_type.put(key_dyn, val);

            self.skipWhitespace();
            const next_c = self.consume() orelse return error.UnexpectedEof;
            if (next_c == '}') {
                break;
            } else if (next_c == ',') {
                continue;
            } else {
                return error.JsonSyntaxError;
            }
        }
        return dict_dyn;
    }

    fn parseBool(self: *Parser) anyerror!Dynamic {
        if (std.mem.startsWith(u8, self.src[self.pos..], "true")) {
            self.pos += 4;
            return Dynamic.initBool(true);
        } else if (std.mem.startsWith(u8, self.src[self.pos..], "false")) {
            self.pos += 5;
            return Dynamic.initBool(false);
        }
        return error.JsonSyntaxError;
    }

    fn parseNull(self: *Parser) anyerror!Dynamic {
        if (std.mem.startsWith(u8, self.src[self.pos..], "null")) {
            self.pos += 4;
            return Dynamic.initNone();
        }
        return error.JsonSyntaxError;
    }

    fn parseNumber(self: *Parser) anyerror!Dynamic {
        if (std.mem.startsWith(u8, self.src[self.pos..], "NaN")) {
            self.pos += 3;
            return Dynamic.initFloat(std.math.nan(f64));
        } else if (std.mem.startsWith(u8, self.src[self.pos..], "Infinity")) {
            self.pos += 8;
            return Dynamic.initFloat(std.math.inf(f64));
        } else if (std.mem.startsWith(u8, self.src[self.pos..], "-Infinity")) {
            self.pos += 9;
            return Dynamic.initFloat(-std.math.inf(f64));
        }

        const start = self.pos;
        var is_float = false;
        if (self.pos < self.src.len and self.src[self.pos] == '-') {
            self.pos += 1;
        }
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if (c >= '0' and c <= '9') {
                self.pos += 1;
            } else if (c == '.' or c == 'e' or c == 'E' or c == '+' or c == '-') {
                is_float = true;
                self.pos += 1;
            } else {
                break;
            }
        }
        const num_str = self.src[start..self.pos];
        if (is_float) {
            const f = std.fmt.parseFloat(f64, num_str) catch return error.JsonSyntaxError;
            return Dynamic.initFloat(f);
        } else {
            const i = std.fmt.parseInt(i64, num_str, 10) catch return error.JsonSyntaxError;
            return Dynamic.initInt(i);
        }
    }
};

pub fn decode(src: []const u8, alloc: std.mem.Allocator) !Dynamic {
    var p = Parser{ .src = src, .alloc = alloc };
    const val = try p.parseValue();
    p.skipWhitespace();
    if (p.pos != p.src.len) return error.JsonSyntaxError;
    return val;
}
