const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        else => "",
    };
}

pub fn escape(s_arg: anytype, quote_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(s_arg));
    const q_dyn = Dynamic.fromAny(quote_arg);
    const quote = if (q_dyn.value == .none_type) true else q_dyn.toBool();
    const needles: []const u8 = if (quote) "&<>\"'" else "&<>";
    if (std.mem.indexOfAny(u8, s, needles) == null) return Dynamic.initStr(s);

    const alloc = std.heap.c_allocator;
    var res = std.ArrayList(u8).empty;
    res.ensureTotalCapacity(alloc, s.len + 16) catch unreachable;
    for (s) |c| {
        if (c == '&') res.appendSlice(alloc, "&amp;") catch unreachable
        else if (c == '<') res.appendSlice(alloc, "&lt;") catch unreachable
        else if (c == '>') res.appendSlice(alloc, "&gt;") catch unreachable
        else if (quote and c == '"') res.appendSlice(alloc, "&quot;") catch unreachable
        else if (quote and c == '\'') res.appendSlice(alloc, "&#x27;") catch unreachable
        else res.append(alloc, c) catch unreachable;
    }
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch unreachable);
}

pub fn unescape(s_arg: anytype) Dynamic {
    const s = toSlice(Dynamic.fromAny(s_arg));
    if (std.mem.indexOfScalar(u8, s, '&') == null) return Dynamic.initStr(s);
    const alloc = std.heap.c_allocator;
    var res = std.ArrayList(u8).empty;
    res.ensureTotalCapacity(alloc, s.len) catch unreachable;
    var i: usize = 0;
    while (i < s.len) {
        if (std.mem.startsWith(u8, s[i..], "&amp;")) { res.append(alloc, '&') catch unreachable; i += 5; }
        else if (std.mem.startsWith(u8, s[i..], "&lt;")) { res.append(alloc, '<') catch unreachable; i += 4; }
        else if (std.mem.startsWith(u8, s[i..], "&gt;")) { res.append(alloc, '>') catch unreachable; i += 4; }
        else if (std.mem.startsWith(u8, s[i..], "&quot;")) { res.append(alloc, '"') catch unreachable; i += 6; }
        else if (std.mem.startsWith(u8, s[i..], "&#x27;") or std.mem.startsWith(u8, s[i..], "&apos;")) {
            res.append(alloc, '\'') catch unreachable;
            i += 6;
        }
        else if (std.mem.startsWith(u8, s[i..], "&#x") or std.mem.startsWith(u8, s[i..], "&#X")) {
            if (std.mem.indexOfScalar(u8, s[i + 3 ..], ';')) |semi| {
                const hex_str = s[i + 3 .. i + 3 + semi];
                if (std.fmt.parseInt(u21, hex_str, 16)) |cp| {
                    var buf: [4]u8 = undefined;
                    const len = std.unicode.utf8Encode(cp, &buf) catch 0;
                    res.appendSlice(alloc, buf[0..len]) catch unreachable;
                    i += 3 + semi + 1;
                    continue;
                } else |_| {}
            }
            res.append(alloc, s[i]) catch unreachable; i += 1;
        }
        else if (std.mem.startsWith(u8, s[i..], "&#")) {
            if (std.mem.indexOfScalar(u8, s[i + 2 ..], ';')) |semi| {
                const dec_str = s[i + 2 .. i + 2 + semi];
                if (std.fmt.parseInt(u21, dec_str, 10)) |cp| {
                    var buf: [4]u8 = undefined;
                    const len = std.unicode.utf8Encode(cp, &buf) catch 0;
                    res.appendSlice(alloc, buf[0..len]) catch unreachable;
                    i += 2 + semi + 1;
                    continue;
                } else |_| {}
            }
            res.append(alloc, s[i]) catch unreachable; i += 1;
        }
        else { res.append(alloc, s[i]) catch unreachable; i += 1; }
    }
    return Dynamic.initStr(res.toOwnedSlice(alloc) catch unreachable);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "escape")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return escape(a[0], if (a.len > 1) a[1] else Dynamic.initBool(true)); } }.f } };
    if (std.mem.eql(u8, attr, "unescape")) return Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { if (a.len == 0) return error.TypeError; return unescape(a[0]); } }.f } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
