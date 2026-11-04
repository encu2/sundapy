const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

const hex_chars = "0123456789ABCDEF";

fn hexVal(c: u8) ?u8 {
    if (c >= '0' and c <= '9') return c - '0';
    if (c >= 'A' and c <= 'F') return c - 'A' + 10;
    if (c >= 'a' and c <= 'f') return c - 'a' + 10;
    return null;
}

pub fn qp_encode(alloc: std.mem.Allocator, src: []const u8, quotetabs: bool, header: bool) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var col: usize = 0;

    for (src, 0..) |c, idx| {
        if (header and c == ' ') {
            try out.append(alloc, '_');
            col += 1;
            continue;
        }

        const needs_escape = blk: {
            if (c == '=') break :blk true;
            if (header and (c == '_' or c == '?' or c < 33 or c > 126)) break :blk true;
            if (c == '\t' or c == ' ') {
                if (quotetabs) break :blk true;
                if (idx + 1 == src.len or src[idx + 1] == '\r' or src[idx + 1] == '\n') break :blk true;
                break :blk false;
            }
            if (c >= 33 and c <= 126) break :blk false;
            if (c == '\r' or c == '\n') break :blk false;
            break :blk true;
        };

        if (needs_escape) {
            if (!header and col + 3 > 75) {
                try out.appendSlice(alloc, "=\n");
                col = 0;
            }
            try out.append(alloc, '=');
            try out.append(alloc, hex_chars[(c >> 4) & 0x0F]);
            try out.append(alloc, hex_chars[c & 0x0F]);
            col += 3;
        } else {
            if (c == '\n') {
                try out.append(alloc, '\n');
                col = 0;
            } else if (c == '\r') {
                try out.append(alloc, '\r');
            } else {
                if (!header and col + 1 > 75) {
                    try out.appendSlice(alloc, "=\n");
                    col = 0;
                }
                try out.append(alloc, c);
                col += 1;
            }
        }
    }
    return out.toOwnedSlice(alloc);
}

pub fn qp_decode(alloc: std.mem.Allocator, src: []const u8, header: bool) ![]const u8 {
    var out = std.ArrayList(u8).empty;
    var i: usize = 0;

    while (i < src.len) {
        const c = src[i];
        if (header and c == '_') {
            try out.append(alloc, ' ');
            i += 1;
            continue;
        }
        if (c == '=') {
            if (i + 1 < src.len and src[i + 1] == '\n') {
                // Soft newline
                i += 2;
                continue;
            }
            if (i + 2 < src.len and src[i + 1] == '\r' and src[i + 2] == '\n') {
                // Soft CRLF
                i += 3;
                continue;
            }
            if (i + 2 < src.len) {
                const h1 = hexVal(src[i + 1]);
                const h2 = hexVal(src[i + 2]);
                if (h1 != null and h2 != null) {
                    const byte_val = (h1.? << 4) | h2.?;
                    try out.append(alloc, byte_val);
                    i += 3;
                    continue;
                }
            }
        }
        try out.append(alloc, c);
        i += 1;
    }
    return out.toOwnedSlice(alloc);
}

pub fn encodestring(s_arg: anytype, quotetabs_arg: anytype, header_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const s = toSlice(Dynamic.fromAny(s_arg));
    const quotetabs = Dynamic.fromAny(quotetabs_arg).toBool();
    const header = Dynamic.fromAny(header_arg).toBool();

    const enc = qp_encode(alloc, s, quotetabs, header) catch s;
    return Dynamic{ .value = .{ .bytes_type = enc } };
}

pub fn decodestring(s_arg: anytype, header_arg: anytype) Dynamic {
    const alloc = std.heap.c_allocator;
    const s = toSlice(Dynamic.fromAny(s_arg));
    const header = Dynamic.fromAny(header_arg).toBool();

    const dec = qp_decode(alloc, s, header) catch s;
    return Dynamic{ .value = .{ .bytes_type = dec } };
}

pub fn encode(input: anytype, output: anytype, quotetabs: anytype, header: anytype) void {
    const in_d = Dynamic.fromAny(input);
    const out_d = Dynamic.fromAny(output);
    const alloc = std.heap.c_allocator;

    var in_bytes: []const u8 = "";
    if (in_d.value == .str_type or in_d.value == .bytes_type) {
        in_bytes = toSlice(in_d);
    } else {
        const read_res = in_d.builtin_getattr("read").builtin_call(alloc, &.{}, null) catch Dynamic.initNone();
        in_bytes = toSlice(read_res);
    }

    const enc = encodestring(Dynamic{ .value = .{ .bytes_type = in_bytes } }, quotetabs, header);
    _ = out_d.builtin_getattr("write").builtin_call(alloc, &[_]Dynamic{enc}, null) catch {};
}

pub fn decode(input: anytype, output: anytype, header: anytype) void {
    const in_d = Dynamic.fromAny(input);
    const out_d = Dynamic.fromAny(output);
    const alloc = std.heap.c_allocator;

    var in_bytes: []const u8 = "";
    if (in_d.value == .str_type or in_d.value == .bytes_type) {
        in_bytes = toSlice(in_d);
    } else {
        const read_res = in_d.builtin_getattr("read").builtin_call(alloc, &.{}, null) catch Dynamic.initNone();
        in_bytes = toSlice(read_res);
    }

    const dec = decodestring(Dynamic{ .value = .{ .bytes_type = in_bytes } }, header);
    _ = out_d.builtin_getattr("write").builtin_call(alloc, &[_]Dynamic{dec}, null) catch {};
}

fn dyn_encode(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const qt = if (a.len > 2) a[2] else Dynamic.initBool(false);
    const hdr = if (a.len > 3) a[3] else Dynamic.initBool(false);
    encode(a[0], a[1], qt, hdr);
    return Dynamic.initNone();
}

fn dyn_decode(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len < 2) return error.TypeError;
    const hdr = if (a.len > 2) a[2] else Dynamic.initBool(false);
    decode(a[0], a[1], hdr);
    return Dynamic.initNone();
}

fn dyn_encodestring(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    const qt = if (a.len > 1) a[1] else Dynamic.initBool(false);
    const hdr = if (a.len > 2) a[2] else Dynamic.initBool(false);
    return encodestring(a[0], qt, hdr);
}

fn dyn_decodestring(_: std.mem.Allocator, a: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (a.len == 0) return error.TypeError;
    const hdr = if (a.len > 1) a[1] else Dynamic.initBool(false);
    return decodestring(a[0], hdr);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "encodestring")) return Dynamic{ .value = .{ .func_type_slice = dyn_encodestring } };
    if (std.mem.eql(u8, attr, "decodestring")) return Dynamic{ .value = .{ .func_type_slice = dyn_decodestring } };
    if (std.mem.eql(u8, attr, "encode")) return Dynamic{ .value = .{ .func_type_slice = dyn_encode } };
    if (std.mem.eql(u8, attr, "decode")) return Dynamic{ .value = .{ .func_type_slice = dyn_decode } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
