const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const arena = @import("datatype/arena.zig");

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn escape(s_arg: anytype, quote_arg: anytype) anyerror!Dynamic {
    const s = toSlice(Dynamic.fromAny(s_arg));
    const q_dyn = Dynamic.fromAny(quote_arg);
    const quote = if (q_dyn.value == .none_type) true else q_dyn.toBool();
    const needles: []const u8 = if (quote) "&<>\"'" else "&<>";
    if (std.mem.indexOfAny(u8, s, needles) == null) return Dynamic.initStr(s);

    const alloc = arena.alloc;
    var res = std.ArrayList(u8).empty;
    errdefer res.deinit(alloc);
    try res.ensureTotalCapacity(alloc, s.len + 16);
    for (s) |c| {
        if (c == '&') try res.appendSlice(alloc, "&amp;")
        else if (c == '<') try res.appendSlice(alloc, "&lt;")
        else if (c == '>') try res.appendSlice(alloc, "&gt;")
        else if (quote and c == '"') try res.appendSlice(alloc, "&quot;")
        else if (quote and c == '\'') try res.appendSlice(alloc, "&#x27;")
        else try res.append(alloc, c);
    }
    return Dynamic.initStr(try res.toOwnedSlice(alloc));
}

pub fn unescape(s_arg: anytype) anyerror!Dynamic {
    const s = toSlice(Dynamic.fromAny(s_arg));
    if (std.mem.indexOfScalar(u8, s, '&') == null) return Dynamic.initStr(s);
    const alloc = arena.alloc;
    var res = std.ArrayList(u8).empty;
    errdefer res.deinit(alloc);
    try res.ensureTotalCapacity(alloc, s.len);
    var i: usize = 0;
    while (i < s.len) {
        if (std.mem.startsWith(u8, s[i..], "&amp;")) { try res.append(alloc, '&'); i += 5; }
        else if (std.mem.startsWith(u8, s[i..], "&lt;")) { try res.append(alloc, '<'); i += 4; }
        else if (std.mem.startsWith(u8, s[i..], "&gt;")) { try res.append(alloc, '>'); i += 4; }
        else if (std.mem.startsWith(u8, s[i..], "&quot;")) { try res.append(alloc, '"'); i += 6; }
        else if (std.mem.startsWith(u8, s[i..], "&#x27;") or std.mem.startsWith(u8, s[i..], "&apos;")) {
            try res.append(alloc, '\'');
            i += 6;
        }
        else if (std.mem.startsWith(u8, s[i..], "&#x") or std.mem.startsWith(u8, s[i..], "&#X")) {
            if (std.mem.indexOfScalar(u8, s[i + 3 ..], ';')) |semi| {
                const hex_str = s[i + 3 .. i + 3 + semi];
                if (std.fmt.parseInt(u21, hex_str, 16)) |cp| {
                    var buf: [4]u8 = undefined;
                    const len = std.unicode.utf8Encode(cp, &buf) catch 0;
                    try res.appendSlice(alloc, buf[0..len]);
                    i += 3 + semi + 1;
                    continue;
                } else |_| {}
            }
            try res.append(alloc, s[i]);
            i += 1;
        }
        else if (std.mem.startsWith(u8, s[i..], "&#")) {
            if (std.mem.indexOfScalar(u8, s[i + 2 ..], ';')) |semi| {
                const dec_str = s[i + 2 .. i + 2 + semi];
                if (std.fmt.parseInt(u21, dec_str, 10)) |cp| {
                    var buf: [4]u8 = undefined;
                    const len = std.unicode.utf8Encode(cp, &buf) catch 0;
                    try res.appendSlice(alloc, buf[0..len]);
                    i += 2 + semi + 1;
                    continue;
                } else |_| {}
            }
            try res.append(alloc, s[i]);
            i += 1;
        }
        else { try res.append(alloc, s[i]); i += 1; }
    }
    return Dynamic.initStr(try res.toOwnedSlice(alloc));
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "escape")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return escape(a[0], if (a.len > 1) a[1] else Dynamic.initBool(true)); } }.f } };
    if (std.mem.eql(u8, attr, "unescape")) return .{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return unescape(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
