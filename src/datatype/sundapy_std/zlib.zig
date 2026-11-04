const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

pub const Z_NO_COMPRESSION: i64 = 0;
pub const Z_BEST_SPEED: i64 = 1;
pub const Z_BEST_COMPRESSION: i64 = 9;
pub const Z_DEFAULT_COMPRESSION: i64 = -1;
pub const DEFLATED: i64 = 8;
pub const MAX_WBITS: i64 = 15;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .bytes_type => |b| b,
        .str_type => |s| s,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

pub fn crc32(data_arg: anytype, val_arg: anytype) Dynamic {
    const data = toSlice(Dynamic.fromAny(data_arg));
    const v_dyn = Dynamic.fromAny(val_arg);
    const init_crc: u32 = if (v_dyn.value == .none_type) 0 else @truncate(@as(u64, @bitCast(v_dyn.toInt())));
    var h = std.hash.crc.Crc32.init();
    h.crc = ~init_crc;
    h.update(data);
    return Dynamic.initInt(@intCast(h.final()));
}

pub fn adler32(data_arg: anytype, val_arg: anytype) Dynamic {
    const data = toSlice(Dynamic.fromAny(data_arg));
    const v_dyn = Dynamic.fromAny(val_arg);
    const init_adler: u32 = if (v_dyn.value == .none_type) 1 else @truncate(@as(u64, @bitCast(v_dyn.toInt())));
    var h = std.hash.Adler32{ .adler = init_adler };
    h.update(data);
    return Dynamic.initInt(@intCast(h.adler));
}

pub fn compress(data_arg: anytype, level_arg: anytype) anyerror!Dynamic {
    _ = level_arg;
    const src = toSlice(Dynamic.fromAny(data_arg));
    const alloc = std.heap.c_allocator;

    var out = std.ArrayList(u8).empty;
    defer out.deinit(alloc);
    try out.ensureTotalCapacity(alloc, src.len + (src.len / 65535 + 1) * 5 + 6);

    // Zlib header: 0x78 0x9c (deflate, 32k window, default compression)
    try out.appendSlice(alloc, &[_]u8{ 0x78, 0x9c });

    // Emit stored deflate blocks (max 65535 bytes per block)
    var offset: usize = 0;
    while (offset < src.len or src.len == 0) {
        const chunk_len = @min(src.len - offset, 65535);
        const is_final: u8 = if (offset + chunk_len >= src.len) 1 else 0;

        try out.append(alloc, is_final); // bfinal=is_final, btype=00 (stored)

        const len_u16: u16 = @intCast(chunk_len);
        const nlen_u16: u16 = ~len_u16;
        var hdr_le: [4]u8 = undefined;
        std.mem.writeInt(u16, hdr_le[0..2], len_u16, .little);
        std.mem.writeInt(u16, hdr_le[2..4], nlen_u16, .little);
        try out.appendSlice(alloc, &hdr_le);
        if (chunk_len > 0) {
            try out.appendSlice(alloc, src[offset .. offset + chunk_len]);
        }
        offset += chunk_len;
        if (offset >= src.len) break;
    }

    // Zlib footer: Adler-32 in big-endian
    const adler = std.hash.Adler32.hash(src);
    var adler_be: [4]u8 = undefined;
    std.mem.writeInt(u32, &adler_be, adler, .big);
    try out.appendSlice(alloc, &adler_be);

    return Dynamic{ .value = .{ .bytes_type = try out.toOwnedSlice(alloc) } };
}

pub fn decompress(data_arg: anytype, wbits_arg: anytype) anyerror!Dynamic {
    _ = wbits_arg;
    const src = toSlice(Dynamic.fromAny(data_arg));
    const alloc = std.heap.c_allocator;

    if (src.len < 6) return Dynamic{ .value = .{ .bytes_type = "" } };

    // If stored deflate blocks inside zlib
    var out = std.ArrayList(u8).empty;
    defer out.deinit(alloc);

    var offset: usize = 2; // skip 2-byte zlib header
    while (offset + 5 <= src.len - 4) {
        const header = src[offset];
        const is_final = (header & 1) != 0;
        const btype = (header >> 1) & 3;

        if (btype == 0) {
            // Uncompressed block
            offset += 1;
            if (offset + 4 > src.len - 4) break;
            const len_u16 = std.mem.readInt(u16, src[offset..][0..2], .little);
            offset += 4;
            if (offset + len_u16 > src.len - 4) break;
            try out.appendSlice(alloc, src[offset .. offset + len_u16]);
            offset += len_u16;
            if (is_final) break;
        } else {
            // Fallback for non-stored blocks using std.compress.flate
            var reader: std.Io.Reader = .fixed(src);
            var decompress_buf: [std.compress.flate.max_window_len]u8 = undefined;
            var flate = std.compress.flate.Decompress.init(&reader, .zlib, &decompress_buf);
            const decompressed = flate.reader.allocRemaining(alloc, .limited(128 * 1024 * 1024)) catch return error.ZlibError;
            return Dynamic{ .value = .{ .bytes_type = decompressed } };
        }
    }

    return Dynamic{ .value = .{ .bytes_type = try out.toOwnedSlice(alloc) } };
}

fn dyn_compress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const lvl = if (args.len > 1) args[1] else Dynamic.initInt(Z_DEFAULT_COMPRESSION);
    return compress(args[0], lvl);
}

fn dyn_decompress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const wb = if (args.len > 1) args[1] else Dynamic.initInt(MAX_WBITS);
    return decompress(args[0], wb);
}

fn dyn_crc32(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const v = if (args.len > 1) args[1] else Dynamic.initInt(0);
    return crc32(args[0], v);
}

fn dyn_adler32(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const v = if (args.len > 1) args[1] else Dynamic.initInt(1);
    return adler32(args[0], v);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "compress")) return Dynamic{ .value = .{ .func_type_slice = dyn_compress } };
    if (std.mem.eql(u8, attr, "decompress")) return Dynamic{ .value = .{ .func_type_slice = dyn_decompress } };
    if (std.mem.eql(u8, attr, "crc32")) return Dynamic{ .value = .{ .func_type_slice = dyn_crc32 } };
    if (std.mem.eql(u8, attr, "adler32")) return Dynamic{ .value = .{ .func_type_slice = dyn_adler32 } };
    if (std.mem.eql(u8, attr, "Z_NO_COMPRESSION")) return Dynamic.initInt(Z_NO_COMPRESSION);
    if (std.mem.eql(u8, attr, "Z_BEST_SPEED")) return Dynamic.initInt(Z_BEST_SPEED);
    if (std.mem.eql(u8, attr, "Z_BEST_COMPRESSION")) return Dynamic.initInt(Z_BEST_COMPRESSION);
    if (std.mem.eql(u8, attr, "Z_DEFAULT_COMPRESSION")) return Dynamic.initInt(Z_DEFAULT_COMPRESSION);
    if (std.mem.eql(u8, attr, "DEFLATED")) return Dynamic.initInt(DEFLATED);
    if (std.mem.eql(u8, attr, "MAX_WBITS")) return Dynamic.initInt(MAX_WBITS);
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
