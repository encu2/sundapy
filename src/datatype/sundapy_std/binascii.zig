const std = @import("std");
const dynamic = @import("datatype/dynamic.zig");
const Dynamic = dynamic.Dynamic;
const base64 = @import("base64.zig");

fn extractSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .str_type => |s| s,
        .bytes_type => |b| b,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

const hex_chars = "0123456789abcdef";

const hex_decode_table = blk: {
    var t: [256]u8 = @splat(0xff);
    for ('0'..('9' + 1)) |c| t[c] = @intCast(c - '0');
    for ('a'..('f' + 1)) |c| t[c] = @intCast(c - 'a' + 10);
    for ('A'..('F' + 1)) |c| t[c] = @intCast(c - 'A' + 10);
    break :blk t;
};

const crc32_table = blk: {
    @setEvalBranchQuota(10000);
    var table: [256]u32 = undefined;
    for (0..256) |i| {
        var c: u32 = @intCast(i);
        for (0..8) |_| {
            c = if ((c & 1) != 0) (c >> 1) ^ 0xedb88320 else (c >> 1);
        }
        table[i] = c;
    }
    break :blk table;
};

pub fn hexlify(data_arg: anytype) anyerror!Dynamic {
    const src = extractSlice(Dynamic.fromAny(data_arg));
    const alloc = std.heap.c_allocator;
    const out_len = try std.math.mul(usize, src.len, 2);
    const out = try alloc.alloc(u8, out_len);
    for (src, 0..) |byte, i| {
        out[i * 2] = hex_chars[byte >> 4];
        out[i * 2 + 1] = hex_chars[byte & 0x0f];
    }
    return Dynamic{ .value = .{ .bytes_type = out } };
}

pub fn b2a_hex(data_arg: anytype) anyerror!Dynamic {
    return hexlify(data_arg);
}

pub fn unhexlify(hex_arg: anytype) anyerror!Dynamic {
    const src = extractSlice(Dynamic.fromAny(hex_arg));
    if (src.len % 2 != 0) return error.ValueError;
    const alloc = std.heap.c_allocator;
    const out = try alloc.alloc(u8, src.len / 2);
    var i: usize = 0;
    while (i < src.len) : (i += 2) {
        const h1 = hex_decode_table[src[i]];
        const h2 = hex_decode_table[src[i + 1]];
        if (h1 == 0xff or h2 == 0xff) return error.ValueError;
        out[i / 2] = (h1 << 4) | h2;
    }
    return Dynamic{ .value = .{ .bytes_type = out } };
}

pub fn a2b_hex(hex_arg: anytype) anyerror!Dynamic {
    return unhexlify(hex_arg);
}

pub fn crc32(data_arg: anytype) anyerror!Dynamic {
    return crc32_val(data_arg, Dynamic.initInt(0));
}

pub fn crc32_val(data_arg: anytype, val_arg: anytype) anyerror!Dynamic {
    const src = extractSlice(Dynamic.fromAny(data_arg));
    const v_dyn = Dynamic.fromAny(val_arg);
    const prev_crc: u32 = if (v_dyn.value == .i64_type) @truncate(@as(u64, @bitCast(v_dyn.value.i64_type))) else 0;

    var c = prev_crc ^ 0xffffffff;
    for (src) |b| {
        c = (c >> 8) ^ crc32_table[(c ^ b) & 0xff];
    }
    const result: u32 = c ^ 0xffffffff;
    return Dynamic.initInt(@as(i64, @intCast(result)));
}

pub fn b2a_base64(data_arg: anytype) anyerror!Dynamic {
    return b2a_base64_nl(data_arg, Dynamic.initBool(true));
}

pub fn b2a_base64_nl(data_arg: anytype, newline_arg: anytype) anyerror!Dynamic {
    const b64_res = try base64.standard_b64encode(data_arg);
    const nl_dyn = Dynamic.fromAny(newline_arg);
    const add_nl = if (nl_dyn.value == .bool_type) nl_dyn.value.bool_type else true;
    if (!add_nl) return b64_res;

    const alloc = std.heap.c_allocator;
    if (b64_res.value != .bytes_type) return b64_res;
    const b = b64_res.value.bytes_type;
    const out = try alloc.alloc(u8, try std.math.add(usize, b.len, 1));
    @memcpy(out[0..b.len], b);
    if (b.len > 0) alloc.free(b);
    out[b.len] = '\n';
    return Dynamic{ .value = .{ .bytes_type = out } };
}

pub fn a2b_base64(data_arg: anytype) anyerror!Dynamic {
    return base64.standard_b64decode(data_arg);
}

fn dyn_hexlify(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    return hexlify(args[0]);
}

fn dyn_unhexlify(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    return unhexlify(args[0]);
}

fn dyn_crc32(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    const val_arg = if (args.len > 1) args[1] else Dynamic.initNone();
    return crc32_val(args[0], val_arg);
}

fn dyn_b2a_base64(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    const nl = if (args.len > 1) args[1] else Dynamic.initNone();
    return b2a_base64_nl(args[0], nl);
}

fn dyn_a2b_base64(alloc: std.mem.Allocator, args: []const Dynamic, kwargs: ?Dynamic) anyerror!Dynamic {
    _ = alloc; _ = kwargs;
    if (args.len == 0) return error.TypeError;
    return a2b_base64(args[0]);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "hexlify") or std.mem.eql(u8, attr, "b2a_hex")) return Dynamic{ .value = .{ .func_type_slice = dyn_hexlify } };
    if (std.mem.eql(u8, attr, "unhexlify") or std.mem.eql(u8, attr, "a2b_hex")) return Dynamic{ .value = .{ .func_type_slice = dyn_unhexlify } };
    if (std.mem.eql(u8, attr, "crc32")) return Dynamic{ .value = .{ .func_type_slice = dyn_crc32 } };
    if (std.mem.eql(u8, attr, "b2a_base64")) return Dynamic{ .value = .{ .func_type_slice = dyn_b2a_base64 } };
    if (std.mem.eql(u8, attr, "a2b_base64")) return Dynamic{ .value = .{ .func_type_slice = dyn_a2b_base64 } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
