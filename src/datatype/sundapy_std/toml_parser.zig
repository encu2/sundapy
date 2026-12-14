const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;

const MAX_TOML_DEPTH: usize = 256;

pub const TomlParser = struct {
    src: []const u8,
    pos: usize = 0,
    depth: usize = 0,
    alloc: std.mem.Allocator,
    root: Dynamic,
    current_table: Dynamic,

    pub fn init(src: []const u8, alloc: std.mem.Allocator) TomlParser {
        const r = Dynamic.initDict(alloc);
        return .{
            .src = src,
            .pos = 0,
            .alloc = alloc,
            .root = r,
            .current_table = r,
        };
    }

    fn skipWhitespaceInline(self: *TomlParser) void {
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if (c == ' ' or c == '\t' or c == '\r') {
                self.pos += 1;
            } else {
                break;
            }
        }
    }

    fn skipWhitespaceAndNewlines(self: *TomlParser) void {
        while (self.pos < self.src.len) {
            const c = self.src[self.pos];
            if (c == ' ' or c == '\t' or c == '\r' or c == '\n') {
                self.pos += 1;
            } else if (c == '#') {
                while (self.pos < self.src.len and self.src[self.pos] != '\n') : (self.pos += 1) {}
            } else {
                break;
            }
        }
    }

    pub fn parse(self: *TomlParser) anyerror!Dynamic {
        while (self.pos < self.src.len) {
            self.skipWhitespaceInline();
            if (self.pos >= self.src.len) break;
            const c = self.src[self.pos];
            if (c == '\n') {
                self.pos += 1;
                continue;
            }
            if (c == '#') {
                while (self.pos < self.src.len and self.src[self.pos] != '\n') : (self.pos += 1) {}
                continue;
            }

            if (c == '[') {
                try self.parseTableHeader();
            } else {
                try self.parseKeyValue(self.current_table);
            }
        }
        return self.root;
    }

    fn parseTableHeader(self: *TomlParser) anyerror!void {
        _ = self.src[self.pos];
        self.pos += 1; // eat '['
        const is_array = (self.pos < self.src.len and self.src[self.pos] == '[');
        if (is_array) self.pos += 1;

        var keys = std.ArrayList([]const u8).empty;
        defer keys.deinit(self.alloc);

        while (true) {
            self.skipWhitespaceInline();
            const k = try self.parseKeySegment();
            try keys.append(self.alloc, k);
            self.skipWhitespaceInline();
            if (self.pos >= self.src.len) return error.TomlDecodeError;
            if (self.src[self.pos] == '.') {
                self.pos += 1;
                continue;
            } else if (self.src[self.pos] == ']') {
                self.pos += 1;
                if (is_array) {
                    if (self.pos >= self.src.len or self.src[self.pos] != ']') return error.TomlDecodeError;
                    self.pos += 1;
                }
                break;
            } else {
                return error.TomlDecodeError;
            }
        }

        // Navigate / create nested tables
        var cur = self.root;
        for (keys.items, 0..) |k, idx| {
            const is_last = (idx == keys.items.len - 1);
            const k_dyn = Dynamic.initStr(k);
            if (is_last and is_array) {
                var arr_dyn = cur.value.dict_type.get(k_dyn);
                if (arr_dyn == null or arr_dyn.?.value != .list_type) {
                    const new_list = Dynamic.initList(std.ArrayList(Dynamic).empty);
                    try cur.value.dict_type.put(k_dyn, new_list);
                    arr_dyn = new_list;
                }
                const new_tbl = Dynamic.initDict(self.alloc);
                try arr_dyn.?.value.list_type.items.append(self.alloc, new_tbl);
                self.current_table = new_tbl;
            } else {
                var sub = cur.value.dict_type.get(k_dyn);
                if (sub == null or sub.?.value != .dict_type) {
                    const new_sub = Dynamic.initDict(self.alloc);
                    try cur.value.dict_type.put(k_dyn, new_sub);
                    sub = new_sub;
                }
                cur = sub.?;
                if (is_last) {
                    self.current_table = cur;
                }
            }
        }
    }

    fn parseKeySegment(self: *TomlParser) anyerror![]const u8 {
        self.skipWhitespaceInline();
        if (self.pos >= self.src.len) return error.TomlDecodeError;
        const c = self.src[self.pos];
        if (c == '"' or c == '\'') {
            return self.parseQuotedString(c);
        }
        const start = self.pos;
        while (self.pos < self.src.len) {
            const ch = self.src[self.pos];
            if ((ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z') or (ch >= '0' and ch <= '9') or ch == '-' or ch == '_') {
                self.pos += 1;
            } else {
                break;
            }
        }
        if (start == self.pos) return error.TomlDecodeError;
        return self.src[start..self.pos];
    }

    fn parseQuotedString(self: *TomlParser, quote: u8) anyerror![]const u8 {
        var is_multiline = false;
        if (self.pos + 2 < self.src.len and self.src[self.pos + 1] == quote and self.src[self.pos + 2] == quote) {
            is_multiline = true;
            self.pos += 3;
            if (self.pos < self.src.len and self.src[self.pos] == '\r') self.pos += 1;
            if (self.pos < self.src.len and self.src[self.pos] == '\n') self.pos += 1;
        } else {
            self.pos += 1;
        }
        var buf = std.ArrayList(u8).empty;
        errdefer buf.deinit(self.alloc);
        while (self.pos < self.src.len) {
            if (is_multiline) {
                if (self.src[self.pos] == quote and self.pos + 2 < self.src.len and self.src[self.pos + 1] == quote and self.src[self.pos + 2] == quote) {
                    self.pos += 3;
                    return buf.toOwnedSlice(self.alloc);
                }
            } else {
                if (self.src[self.pos] == quote) {
                    self.pos += 1;
                    return buf.toOwnedSlice(self.alloc);
                }
            }
            const c = self.src[self.pos];
            self.pos += 1;
            if (quote == '"' and c == '\\') {
                if (self.pos >= self.src.len) return error.TomlDecodeError;
                const esc = self.src[self.pos];
                self.pos += 1;
                switch (esc) {
                    '"' => try buf.append(self.alloc, '"'),
                    '\\' => try buf.append(self.alloc, '\\'),
                    'n' => try buf.append(self.alloc, '\n'),
                    'r' => try buf.append(self.alloc, '\r'),
                    't' => try buf.append(self.alloc, '\t'),
                    else => try buf.append(self.alloc, esc),
                }
            } else {
                try buf.append(self.alloc, c);
            }
        }
        return error.TomlDecodeError;
    }

    fn parseKeyValue(self: *TomlParser, target_dict: Dynamic) anyerror!void {
        var keys = std.ArrayList([]const u8).empty;
        defer keys.deinit(self.alloc);

        while (true) {
            const k = try self.parseKeySegment();
            try keys.append(self.alloc, k);
            self.skipWhitespaceInline();
            if (self.pos < self.src.len and self.src[self.pos] == '.') {
                self.pos += 1;
                continue;
            }
            break;
        }

        self.skipWhitespaceInline();
        if (self.pos >= self.src.len or self.src[self.pos] != '=') return error.TomlDecodeError;
        self.pos += 1; // eat '='
        self.skipWhitespaceInline();

        const val = try self.parseValue();

        // Assign to nested keys
        var cur = target_dict;
        for (keys.items, 0..) |k, idx| {
            const k_dyn = Dynamic.initStr(k);
            if (idx == keys.items.len - 1) {
                try cur.value.dict_type.put(k_dyn, val);
            } else {
                var sub = cur.value.dict_type.get(k_dyn);
                if (sub == null or sub.?.value != .dict_type) {
                    const new_sub = Dynamic.initDict(self.alloc);
                    try cur.value.dict_type.put(k_dyn, new_sub);
                    sub = new_sub;
                }
                cur = sub.?;
            }
        }
    }

    pub fn parseValue(self: *TomlParser) anyerror!Dynamic {
        self.skipWhitespaceInline();
        if (self.pos >= self.src.len) return error.TomlDecodeError;
        const c = self.src[self.pos];

        if (c == '"' or c == '\'') {
            const s = try self.parseQuotedString(c);
            return Dynamic.initStr(s);
        } else if (c == '[') {
            return self.parseArray();
        } else if (c == '{') {
            return self.parseInlineTable();
        } else if (std.mem.startsWith(u8, self.src[self.pos..], "true")) {
            self.pos += 4;
            return Dynamic.initBool(true);
        } else if (std.mem.startsWith(u8, self.src[self.pos..], "false")) {
            self.pos += 5;
            return Dynamic.initBool(false);
        } else {
            return self.parseLiteralOrNumber();
        }
    }

    fn parseArray(self: *TomlParser) anyerror!Dynamic {
        if (self.depth >= MAX_TOML_DEPTH) return error.TomlDecodeError;
        self.depth += 1;
        defer self.depth -= 1;
        self.pos += 1; // eat '['
        var list = std.ArrayList(Dynamic).empty;
        errdefer list.deinit(self.alloc);

        while (true) {
            self.skipWhitespaceAndNewlines();
            if (self.pos >= self.src.len) return error.TomlDecodeError;
            if (self.src[self.pos] == ']') {
                self.pos += 1;
                break;
            }
            const item = try self.parseValue();
            try list.append(self.alloc, item);

            self.skipWhitespaceAndNewlines();
            if (self.pos >= self.src.len) return error.TomlDecodeError;
            if (self.src[self.pos] == ',') {
                self.pos += 1;
            } else if (self.src[self.pos] == ']') {
                self.pos += 1;
                break;
            } else {
                return error.TomlDecodeError;
            }
        }
        return Dynamic.initList(list);
    }

    fn parseInlineTable(self: *TomlParser) anyerror!Dynamic {
        if (self.depth >= MAX_TOML_DEPTH) return error.TomlDecodeError;
        self.depth += 1;
        defer self.depth -= 1;
        self.pos += 1; // eat '{'
        const table = Dynamic.initDict(self.alloc);
        while (true) {
            self.skipWhitespaceInline();
            if (self.pos >= self.src.len) return error.TomlDecodeError;
            if (self.src[self.pos] == '}') {
                self.pos += 1;
                break;
            }
            try self.parseKeyValue(table);

            self.skipWhitespaceInline();
            if (self.pos >= self.src.len) return error.TomlDecodeError;
            if (self.src[self.pos] == ',') {
                self.pos += 1;
            } else if (self.src[self.pos] == '}') {
                self.pos += 1;
                break;
            } else {
                return error.TomlDecodeError;
            }
        }
        return table;
    }

    fn parseLiteralOrNumber(self: *TomlParser) anyerror!Dynamic {
        const start = self.pos;
        var is_float = false;
        while (self.pos < self.src.len) {
            const ch = self.src[self.pos];
            if (ch == ' ' or ch == '\t' or ch == '\r' or ch == '\n' or ch == ',' or ch == ']' or ch == '}' or ch == '#') {
                break;
            }
            if (ch == '.' or ch == 'e' or ch == 'E') is_float = true;
            self.pos += 1;
        }
        const raw = self.src[start..self.pos];
        if (raw.len == 0) return error.TomlDecodeError;

        if (std.mem.eql(u8, raw, "nan") or std.mem.eql(u8, raw, "+nan") or std.mem.eql(u8, raw, "-nan")) {
            return Dynamic.initFloat(std.math.nan(f64));
        } else if (std.mem.eql(u8, raw, "inf") or std.mem.eql(u8, raw, "+inf")) {
            return Dynamic.initFloat(std.math.inf(f64));
        } else if (std.mem.eql(u8, raw, "-inf")) {
            return Dynamic.initFloat(-std.math.inf(f64));
        }

        // Clean underscores in numbers (heap fallback avoids silent >128B truncation)
        var stack_buf: [128]u8 = undefined;
        var heap_buf: ?[]u8 = null;
        defer if (heap_buf) |hb| self.alloc.free(hb);
        const dest: []u8 = if (raw.len <= stack_buf.len) &stack_buf else blk: {
            const hb = try self.alloc.alloc(u8, raw.len);
            heap_buf = hb;
            break :blk hb;
        };
        var clean_len: usize = 0;
        for (raw) |b| {
            if (b != '_') {
                dest[clean_len] = b;
                clean_len += 1;
            }
        }
        const clean_slice = dest[0..clean_len];

        if (clean_slice.len > 2 and clean_slice[0] == '0') {
            if (clean_slice[1] == 'x' or clean_slice[1] == 'X') {
                const i = std.fmt.parseInt(i64, clean_slice[2..], 16) catch return Dynamic.initStr(try self.alloc.dupe(u8, raw));
                return Dynamic.initInt(i);
            } else if (clean_slice[1] == 'o' or clean_slice[1] == 'O') {
                const i = std.fmt.parseInt(i64, clean_slice[2..], 8) catch return Dynamic.initStr(try self.alloc.dupe(u8, raw));
                return Dynamic.initInt(i);
            } else if (clean_slice[1] == 'b' or clean_slice[1] == 'B') {
                const i = std.fmt.parseInt(i64, clean_slice[2..], 2) catch return Dynamic.initStr(try self.alloc.dupe(u8, raw));
                return Dynamic.initInt(i);
            }
        }

        if (is_float) {
            const f = std.fmt.parseFloat(f64, clean_slice) catch return Dynamic.initStr(try self.alloc.dupe(u8, raw));
            return Dynamic.initFloat(f);
        } else {
            const i = std.fmt.parseInt(i64, clean_slice, 10) catch return Dynamic.initStr(try self.alloc.dupe(u8, raw));
            return Dynamic.initInt(i);
        }
    }
};
