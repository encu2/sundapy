const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub const unidata_version = "15.1.0";

fn decodeFirstCodepoint(s: []const u8) ?u21 {
    if (s.len == 0) return null;
    const len = std.unicode.utf8ByteSequenceLength(s[0]) catch return s[0];
    if (len > s.len) return s[0];
    return std.unicode.utf8Decode(s[0..len]) catch s[0];
}

pub fn category(chr_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(chr_arg));
    const cp = decodeFirstCodepoint(s) orelse return Dynamic.initStr("Cn");
    if (cp < 0x20 or cp == 0x7F) return Dynamic.initStr("Cc");
    if (cp == ' ') return Dynamic.initStr("Zs");
    if (cp >= 'A' and cp <= 'Z') return Dynamic.initStr("Lu");
    if (cp >= 'a' and cp <= 'z') return Dynamic.initStr("Ll");
    if (cp >= '0' and cp <= '9') return Dynamic.initStr("Nd");
    return switch (cp) {
        '_', 0x203F, 0x2040 => Dynamic.initStr("Pc"),
        '-', 0x2010...0x2015 => Dynamic.initStr("Pd"),
        '(', '[', '{' => Dynamic.initStr("Ps"),
        ')', ']', '}' => Dynamic.initStr("Pe"),
        '$', 0x00A2...0x00A5, 0x20AC => Dynamic.initStr("Sc"),
        '+', '<', '=', '>', '|', '~' => Dynamic.initStr("Sm"),
        '^', '`' => Dynamic.initStr("Sk"),
        '!', '"', '#', '%', '&', '\'', '*', ',', '.', '/', ':', ';', '?', '@', '\\' => Dynamic.initStr("Po"),
        else => if (cp >= 0x300 and cp <= 0x36F) Dynamic.initStr("Mn") else Dynamic.initStr("So"),
    };
}

pub fn name(chr_arg: anytype, default_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(chr_arg));
    const cp = decodeFirstCodepoint(s) orelse return Dynamic.fromAny(default_arg);
    const alloc = std.heap.c_allocator;
    if (cp >= 'A' and cp <= 'Z') {
        const str = std.fmt.allocPrint(alloc, "LATIN CAPITAL LETTER {c}", .{@as(u8, @intCast(cp))}) catch return Dynamic.fromAny(default_arg);
        return Dynamic.initStr(str);
    }
    if (cp >= 'a' and cp <= 'z') {
        const str = std.fmt.allocPrint(alloc, "LATIN SMALL LETTER {c}", .{std.ascii.toUpper(@as(u8, @intCast(cp)))}) catch return Dynamic.fromAny(default_arg);
        return Dynamic.initStr(str);
    }
    if (cp >= '0' and cp <= '9') {
        const names = [_][]const u8{ "ZERO", "ONE", "TWO", "THREE", "FOUR", "FIVE", "SIX", "SEVEN", "EIGHT", "NINE" };
        const str = std.fmt.allocPrint(alloc, "DIGIT {s}", .{names[cp - '0']}) catch return Dynamic.fromAny(default_arg);
        return Dynamic.initStr(str);
    }
    return switch (cp) {
        ' ' => Dynamic.initStr("SPACE"),
        '!' => Dynamic.initStr("EXCLAMATION MARK"),
        '"' => Dynamic.initStr("QUOTATION MARK"),
        '#' => Dynamic.initStr("NUMBER SIGN"),
        '$' => Dynamic.initStr("DOLLAR SIGN"),
        '%' => Dynamic.initStr("PERCENT SIGN"),
        '&' => Dynamic.initStr("AMPERSAND"),
        '\'' => Dynamic.initStr("APOSTROPHE"),
        '(' => Dynamic.initStr("LEFT PARENTHESIS"),
        ')' => Dynamic.initStr("RIGHT PARENTHESIS"),
        '*' => Dynamic.initStr("ASTERISK"),
        '+' => Dynamic.initStr("PLUS SIGN"),
        ',' => Dynamic.initStr("COMMA"),
        '-' => Dynamic.initStr("HYPHEN-MINUS"),
        '.' => Dynamic.initStr("FULL STOP"),
        '/' => Dynamic.initStr("SOLIDUS"),
        ':' => Dynamic.initStr("COLON"),
        ';' => Dynamic.initStr("SEMICOLON"),
        '<' => Dynamic.initStr("LESS-THAN SIGN"),
        '=' => Dynamic.initStr("EQUALS SIGN"),
        '>' => Dynamic.initStr("GREATER-THAN SIGN"),
        '?' => Dynamic.initStr("QUESTION MARK"),
        '@' => Dynamic.initStr("COMMERCIAL AT"),
        '_' => Dynamic.initStr("LOW LINE"),
        else => Dynamic.fromAny(default_arg),
    };
}

pub fn decimal(chr_arg: anytype, default_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(chr_arg));
    const cp = decodeFirstCodepoint(s) orelse return Dynamic.fromAny(default_arg);
    if (cp >= '0' and cp <= '9') return Dynamic.initInt(@intCast(cp - '0'));
    return Dynamic.fromAny(default_arg);
}

pub const digit = decimal;

pub fn numeric(chr_arg: anytype, default_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(chr_arg));
    const cp = decodeFirstCodepoint(s) orelse return Dynamic.fromAny(default_arg);
    if (cp >= '0' and cp <= '9') return Dynamic.initFloat(@floatFromInt(cp - '0'));
    return Dynamic.fromAny(default_arg);
}

pub fn normalize(form_arg: anytype, unistr_arg: anytype) Dynamic {
    _ = form_arg;
    return Dynamic.fromAny(unistr_arg);
}

pub fn east_asian_width(chr_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(chr_arg));
    const cp = decodeFirstCodepoint(s) orelse return Dynamic.initStr("N");
    if (cp >= 0x20 and cp <= 0x7E) return Dynamic.initStr("Na");
    if ((cp >= 0x1100 and cp <= 0x115F) or (cp >= 0x2E80 and cp <= 0x9FFF) or (cp >= 0xAC00 and cp <= 0xD7A3)) return Dynamic.initStr("W");
    if (cp >= 0xFF01 and cp <= 0xFF60) return Dynamic.initStr("F");
    return Dynamic.initStr("N");
}

pub fn combining(chr_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(chr_arg));
    const cp = decodeFirstCodepoint(s) orelse return Dynamic.initInt(0);
    if (cp >= 0x0300 and cp <= 0x036F) return Dynamic.initInt(230);
    return Dynamic.initInt(0);
}

pub fn mirrored(chr_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(chr_arg));
    const cp = decodeFirstCodepoint(s) orelse return Dynamic.initInt(0);
    return switch (cp) {
        '(', ')', '[', ']', '{', '}', '<', '>' => Dynamic.initInt(1),
        else => Dynamic.initInt(0),
    };
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "unidata_version")) return Dynamic.initStr(unidata_version);
    if (std.mem.eql(u8, attr, "category")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return category(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "name")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return name(a[0], if (a.len > 1) a[1] else Dynamic.initStr("UNKNOWN")); } }.f } };
    if (std.mem.eql(u8, attr, "decimal")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return decimal(a[0], if (a.len > 1) a[1] else Dynamic.initInt(0)); } }.f } };
    if (std.mem.eql(u8, attr, "digit")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return digit(a[0], if (a.len > 1) a[1] else Dynamic.initInt(0)); } }.f } };
    if (std.mem.eql(u8, attr, "numeric")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return numeric(a[0], if (a.len > 1) a[1] else Dynamic.initFloat(0.0)); } }.f } };
    if (std.mem.eql(u8, attr, "normalize")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len < 2) return error.TypeError; return normalize(a[0], a[1]); } }.f } };
    if (std.mem.eql(u8, attr, "east_asian_width")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return east_asian_width(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "combining")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return combining(a[0]); } }.f } };
    if (std.mem.eql(u8, attr, "mirrored")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return mirrored(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
