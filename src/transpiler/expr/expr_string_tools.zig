const std = @import("std");

/// Computes common indentation and dedents string at compile-time (PEP 822)
pub fn dedentString(allocator: std.mem.Allocator, input: []const u8) ![]const u8 {
    var min_indent: usize = std.math.maxInt(usize);
    var it = std.mem.splitScalar(u8, input, '\n');

    var is_first = true;
    while (it.next()) |line| {
        if (is_first) {
            is_first = false;
            if (line.len == 0) continue;
        }
        var indent: usize = 0;
        for (line) |ch| {
            if (ch == ' ') {
                indent += 1;
            } else if (ch == '\t') {
                indent += 4;
            } else {
                break;
            }
        }
        if (indent < line.len) {
            if (indent < min_indent) min_indent = indent;
        }
    }

    if (min_indent == std.math.maxInt(usize)) min_indent = 0;

    var res: std.ArrayList(u8) = .empty;
    errdefer res.deinit(allocator);
    var it2 = std.mem.splitScalar(u8, input, '\n');
    var is_first2 = true;
    while (it2.next()) |line| {
        if (!is_first2) try res.append(allocator, '\n');
        is_first2 = false;
        if (line.len > min_indent) {
            try res.appendSlice(allocator, line[min_indent..]);
        } else {
            const trimmed = std.mem.trim(u8, line, " \t");
            try res.appendSlice(allocator, trimmed);
        }
    }
    return res.items;
}

pub fn escapeForZig(allocator: std.mem.Allocator, s: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (s) |c| {
        if (c == '"') {
            try out.appendSlice(allocator, "\\\"");
        } else if (c == '\\') {
            try out.appendSlice(allocator, "\\\\");
        } else if (c == '\n') {
            try out.appendSlice(allocator, "\\n");
        } else if (c == '\r') {
            try out.appendSlice(allocator, "\\r");
        } else if (c == '\t') {
            try out.appendSlice(allocator, "\\t");
        } else {
            try out.append(allocator, c);
        }
    }
    return out.items;
}

fn isZigEscapeNext(ch: u8) bool {
    return ch == 'n' or ch == 'r' or ch == 't' or ch == '\\' or ch == '"' or ch == 'x';
}

pub fn escapeDoubleQuotesForZig(allocator: std.mem.Allocator, s: []const u8) ![]const u8 {
    var needs_escaping = false;
    var i: usize = 0;
    while (i < s.len) {
        if (s[i] == '\\') {
            if (i + 1 >= s.len or !isZigEscapeNext(s[i + 1])) {
                needs_escaping = true;
                break;
            }
            i += 2;
            continue;
        }
        if (s[i] == '"' or s[i] == '\n' or s[i] == '\r') {
            needs_escaping = true;
            break;
        }
        i += 1;
    }
    if (!needs_escaping) return s;

    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    i = 0;
    while (i < s.len) {
        if (s[i] == '\\') {
            if (i + 1 >= s.len) {
                try out.appendSlice(allocator, "\\\\");
                i += 1;
                continue;
            }
            const nx = s[i + 1];
            if (nx == '\n') {
                i += 2;
                continue;
            }
            if (nx == '\r') {
                i += if (i + 2 < s.len and s[i + 2] == '\n') @as(usize, 3) else @as(usize, 2);
                continue;
            }
            if (nx == '\'') {
                try out.append(allocator, '\'');
                i += 2;
                continue;
            }
            if (nx == 'a') { try out.appendSlice(allocator, "\\x07"); i += 2; continue; }
            if (nx == 'b') { try out.appendSlice(allocator, "\\x08"); i += 2; continue; }
            if (nx == 'f') { try out.appendSlice(allocator, "\\x0c"); i += 2; continue; }
            if (nx == 'v') { try out.appendSlice(allocator, "\\x0b"); i += 2; continue; }
            if (nx >= '0' and nx <= '7') {
                var oct_val: u8 = 0;
                var oct_len: usize = 0;
                while (oct_len < 3 and i + 1 + oct_len < s.len and s[i + 1 + oct_len] >= '0' and s[i + 1 + oct_len] <= '7') : (oct_len += 1) {
                    oct_val = oct_val * 8 + (s[i + 1 + oct_len] - '0');
                }
                const hex_chars = "0123456789abcdef";
                const hex = [4]u8{ '\\', 'x', hex_chars[oct_val >> 4], hex_chars[oct_val & 0xF] };
                try out.appendSlice(allocator, &hex);
                i += 1 + oct_len;
                continue;
            }
            if (nx == 'u' or nx == 'U') {
                const hex_digits_expected: usize = if (nx == 'U') 8 else 4;
                var hex_len: usize = 0;
                while (hex_len < hex_digits_expected and i + 2 + hex_len < s.len and std.ascii.isHex(s[i + 2 + hex_len])) : (hex_len += 1) {}
                if (hex_len == hex_digits_expected) {
                    try out.appendSlice(allocator, "\\u{");
                    try out.appendSlice(allocator, s[i + 2 .. i + 2 + hex_len]);
                    try out.append(allocator, '}');
                    i += 2 + hex_len;
                    continue;
                }
            }
            if (isZigEscapeNext(nx)) {
                try out.appendSlice(allocator, s[i .. i + 2]);
            } else {
                try out.appendSlice(allocator, "\\\\");
                try out.append(allocator, nx);
            }
            i += 2;
            continue;
        }
        if (s[i] == '"') {
            try out.appendSlice(allocator, "\\\"");
        } else if (s[i] == '\n') {
            try out.appendSlice(allocator, "\\n");
        } else if (s[i] == '\r') {
            try out.appendSlice(allocator, "\\r");
        } else {
            try out.append(allocator, s[i]);
        }
        i += 1;
    }
    return out.items;
}
