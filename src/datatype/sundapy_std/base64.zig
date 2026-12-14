const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;

const b64_std_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
const b64_url_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";
const b32_chars = "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";

fn extractSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

fn encode64(src: []const u8, table: []const u8, alloc: std.mem.Allocator) ![]const u8 {
    const groups = src.len / 3 + @intFromBool(src.len % 3 != 0);
    const out_len = try std.math.mul(usize, groups, 4);
    if (out_len == 0) return "";
    const out = try alloc.alloc(u8, out_len);

    var in_idx: usize = 0;
    var out_idx: usize = 0;
    while (in_idx + 3 <= src.len) : (in_idx += 3) {
        const v = (@as(u32, src[in_idx]) << 16) | (@as(u32, src[in_idx + 1]) << 8) | @as(u32, src[in_idx + 2]);
        out[out_idx] = table[(v >> 18) & 0x3f];
        out[out_idx + 1] = table[(v >> 12) & 0x3f];
        out[out_idx + 2] = table[(v >> 6) & 0x3f];
        out[out_idx + 3] = table[v & 0x3f];
        out_idx += 4;
    }
    const rem = src.len - in_idx;
    if (rem == 1) {
        const v = @as(u32, src[in_idx]) << 16;
        out[out_idx] = table[(v >> 18) & 0x3f];
        out[out_idx + 1] = table[(v >> 12) & 0x3f];
        out[out_idx + 2] = '=';
        out[out_idx + 3] = '=';
    } else if (rem == 2) {
        const v = (@as(u32, src[in_idx]) << 16) | (@as(u32, src[in_idx + 1]) << 8);
        out[out_idx] = table[(v >> 18) & 0x3f];
        out[out_idx + 1] = table[(v >> 12) & 0x3f];
        out[out_idx + 2] = table[(v >> 6) & 0x3f];
        out[out_idx + 3] = '=';
    }
    return out;
}

const b64_decode_lut = blk: {
    var t: [256]u8 = @splat(0xff);
    for (b64_std_chars, 0..) |c, i| t[c] = @intCast(i);
    break :blk t;
};

fn decode64(src: []const u8, alt_plus: u8, alt_slash: u8, alloc: std.mem.Allocator) ![]const u8 {
    if (src.len == 0) return "";
    const max_len = try std.math.add(usize, (src.len / 4) * 3, 4);
    const out = try alloc.alloc(u8, max_len);
    errdefer alloc.free(out);

    var buf: u32 = 0;
    var bits: u6 = 0;
    var out_idx: usize = 0;

    for (src) |c| {
        if (c == ' ' or c == '\t' or c == '\r' or c == '\n') continue;
        if (c == '=') break;

        var v: u8 = 0xff;
        if (c == alt_plus) v = 62
        else if (c == alt_slash) v = 63
        else v = b64_decode_lut[c];

        if (v != 0xff) {
            buf = (buf << 6) | @as(u32, v);
            bits += 6;
            if (bits >= 8) {
                bits -= 8;
                out[out_idx] = @truncate(buf >> @as(u5, @truncate(bits)));
                out_idx += 1;
            }
        }
    }
    if (out_idx == 0) {
        alloc.free(out);
        return "";
    }
    return alloc.realloc(out, out_idx) catch out[0..out_idx];
}

pub fn b64encode(s: anytype) anyerror!Dynamic {
    return b64encode_alt(s, Dynamic.initNone());
}

pub fn b64encode_alt(s: anytype, altchars: anytype) anyerror!Dynamic {
    const src = extractSlice(Dynamic.fromAny(s));
    const alt = Dynamic.fromAny(altchars);
    const alloc = std.heap.c_allocator;
    var table_buf: [64]u8 = undefined;
    @memcpy(&table_buf, b64_std_chars);
    if (!alt.isNone()) {
        const alt_str = extractSlice(alt);
        if (alt_str.len >= 2) {
            table_buf[62] = alt_str[0];
            table_buf[63] = alt_str[1];
        }
    }
    const res = try encode64(src, &table_buf, alloc);
    return Dynamic{ .value = .{ .bytes_type = res } };
}

pub fn b64decode(s: anytype) anyerror!Dynamic {
    return b64decode_alt(s, Dynamic.initNone());
}

pub fn b64decode_alt(s: anytype, altchars: anytype) anyerror!Dynamic {
    const src = extractSlice(Dynamic.fromAny(s));
    const alt = Dynamic.fromAny(altchars);
    const alloc = std.heap.c_allocator;
    var alt_plus: u8 = '+';
    var alt_slash: u8 = '/';
    if (!alt.isNone()) {
        const alt_str = extractSlice(alt);
        if (alt_str.len >= 2) {
            alt_plus = alt_str[0];
            alt_slash = alt_str[1];
        }
    }
    const res = try decode64(src, alt_plus, alt_slash, alloc);
    return Dynamic{ .value = .{ .bytes_type = res } };
}

pub fn standard_b64encode(s: anytype) anyerror!Dynamic {
    return b64encode(s);
}

pub fn standard_b64decode(s: anytype) anyerror!Dynamic {
    return b64decode(s);
}

pub fn urlsafe_b64encode(s: anytype) anyerror!Dynamic {
    const src = extractSlice(Dynamic.fromAny(s));
    const alloc = std.heap.c_allocator;
    const res = try encode64(src, b64_url_chars, alloc);
    return Dynamic{ .value = .{ .bytes_type = res } };
}

pub fn urlsafe_b64decode(s: anytype) anyerror!Dynamic {
    const src = extractSlice(Dynamic.fromAny(s));
    const alloc = std.heap.c_allocator;
    const res = try decode64(src, '-', '_', alloc);
    return Dynamic{ .value = .{ .bytes_type = res } };
}

pub fn b16encode(s: anytype) anyerror!Dynamic {
    const src = extractSlice(Dynamic.fromAny(s));
    const alloc = std.heap.c_allocator;
    const hex_chars = "0123456789ABCDEF";
    const out_len = try std.math.mul(usize, src.len, 2);
    const out = try alloc.alloc(u8, out_len);
    for (src, 0..) |byte, i| {
        out[i * 2] = hex_chars[byte >> 4];
        out[i * 2 + 1] = hex_chars[byte & 0x0f];
    }
    return Dynamic{ .value = .{ .bytes_type = out } };
}

pub fn b16decode(s: anytype) anyerror!Dynamic {
    const src = extractSlice(Dynamic.fromAny(s));
    if (src.len % 2 != 0) return error.ValueError;
    const alloc = std.heap.c_allocator;
    const out = try alloc.alloc(u8, src.len / 2);
    var i: usize = 0;
    while (i < src.len) : (i += 2) {
        const h1 = try std.fmt.charToDigit(src[i], 16);
        const h2 = try std.fmt.charToDigit(src[i + 1], 16);
        out[i / 2] = (h1 << 4) | h2;
    }
    return Dynamic{ .value = .{ .bytes_type = out } };
}

pub fn b32encode(s: anytype) anyerror!Dynamic {
    const src = extractSlice(Dynamic.fromAny(s));
    const alloc = std.heap.c_allocator;
    const groups = src.len / 5 + @intFromBool(src.len % 5 != 0);
    const out_len = try std.math.mul(usize, groups, 8);
    if (out_len == 0) return Dynamic{ .value = .{ .bytes_type = "" } };
    const out = try alloc.alloc(u8, out_len);

    var in_idx: usize = 0;
    var out_idx: usize = 0;
    while (in_idx < src.len) {
        var chunk: [5]u8 = @splat(0);
        const take = @min(5, src.len - in_idx);
        @memcpy(chunk[0..take], src[in_idx .. in_idx + take]);
        in_idx += take;

        const val: u40 = (@as(u40, chunk[0]) << 32) |
            (@as(u40, chunk[1]) << 24) |
            (@as(u40, chunk[2]) << 16) |
            (@as(u40, chunk[3]) << 8) |
            @as(u40, chunk[4]);

        out[out_idx] = b32_chars[@intCast((val >> 35) & 0x1f)];
        out[out_idx + 1] = b32_chars[@intCast((val >> 30) & 0x1f)];
        out[out_idx + 2] = if (take >= 2) b32_chars[@intCast((val >> 25) & 0x1f)] else '=';
        out[out_idx + 3] = if (take >= 2) b32_chars[@intCast((val >> 20) & 0x1f)] else '=';
        out[out_idx + 4] = if (take >= 3) b32_chars[@intCast((val >> 15) & 0x1f)] else '=';
        out[out_idx + 5] = if (take >= 4) b32_chars[@intCast((val >> 10) & 0x1f)] else '=';
        out[out_idx + 6] = if (take >= 4) b32_chars[@intCast((val >> 5) & 0x1f)] else '=';
        out[out_idx + 7] = if (take >= 5) b32_chars[@intCast(val & 0x1f)] else '=';
        out_idx += 8;
    }
    return Dynamic{ .value = .{ .bytes_type = out } };
}

pub fn b32decode(s: anytype) anyerror!Dynamic {
    const src = extractSlice(Dynamic.fromAny(s));
    const alloc = std.heap.c_allocator;
    var slice = src;
    while (slice.len > 0 and slice[slice.len - 1] == '=') {
        slice = slice[0 .. slice.len - 1];
    }
    if (slice.len == 0) return Dynamic{ .value = .{ .bytes_type = "" } };

    const init_cap = try std.math.add(usize, (slice.len / 8) * 5, 5);
    var out = try std.ArrayList(u8).initCapacity(alloc, init_cap);
    defer out.deinit(alloc);

    var buf: u40 = 0;
    var bits: u6 = 0;
    for (slice) |c| {
        var v: ?u5 = null;
        if (c >= 'A' and c <= 'Z') v = @intCast(c - 'A')
        else if (c >= 'a' and c <= 'z') v = @intCast(c - 'a')
        else if (c >= '2' and c <= '7') v = @intCast(c - '2' + 26);

        if (v) |val| {
            buf = (buf << 5) | @as(u40, val);
            bits += 5;
            if (bits >= 8) {
                bits -= 8;
                try out.append(alloc, @truncate(buf >> bits));
            }
        }
    }
    return Dynamic{ .value = .{ .bytes_type = try out.toOwnedSlice(alloc) } };
}

fn dyn_b64encode(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    const alt = if (args.len > 1) args[1] else Dynamic.initNone();
    return b64encode_alt(args[0], alt);
}

fn dyn_b64decode(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    const alt = if (args.len > 1) args[1] else Dynamic.initNone();
    return b64decode_alt(args[0], alt);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "b64encode")) return Dynamic{ .value = .{ .func_type_slice = dyn_b64encode } };
    if (std.mem.eql(u8, attr, "b64decode")) return Dynamic{ .value = .{ .func_type_slice = dyn_b64decode } };
    if (std.mem.eql(u8, attr, "standard_b64encode")) return @import("datatype/dynamic.zig").toDynamicFunc(standard_b64encode);
    if (std.mem.eql(u8, attr, "standard_b64decode")) return @import("datatype/dynamic.zig").toDynamicFunc(standard_b64decode);
    if (std.mem.eql(u8, attr, "urlsafe_b64encode")) return @import("datatype/dynamic.zig").toDynamicFunc(urlsafe_b64encode);
    if (std.mem.eql(u8, attr, "urlsafe_b64decode")) return @import("datatype/dynamic.zig").toDynamicFunc(urlsafe_b64decode);
    if (std.mem.eql(u8, attr, "b16encode")) return @import("datatype/dynamic.zig").toDynamicFunc(b16encode);
    if (std.mem.eql(u8, attr, "b16decode")) return @import("datatype/dynamic.zig").toDynamicFunc(b16decode);
    if (std.mem.eql(u8, attr, "b32encode")) return @import("datatype/dynamic.zig").toDynamicFunc(b32encode);
    if (std.mem.eql(u8, attr, "b32decode")) return @import("datatype/dynamic.zig").toDynamicFunc(b32decode);
    if (std.mem.eql(u8, attr, "encodebytes")) return Dynamic{ .value = .{ .func_type_slice = dyn_b64encode } };
    if (std.mem.eql(u8, attr, "decodebytes")) return Dynamic{ .value = .{ .func_type_slice = dyn_b64decode } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
