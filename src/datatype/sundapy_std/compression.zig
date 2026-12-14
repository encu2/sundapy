const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;
const zlib = @import("zlib.zig");
const gzip = @import("gzip.zig");
const bz2 = @import("bz2.zig");
const lzma = @import("lzma.zig");
pub const zstd = @import("compression_zstd.zig");

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .bytes_type => |b| b,
        .str_type => |s| s,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

pub fn compress(data_arg: anytype, fmt_arg: anytype) anyerror!Dynamic {
    const fmt = toSlice(Dynamic.fromAny(fmt_arg));
    if (std.mem.eql(u8, fmt, "gzip") or std.mem.eql(u8, fmt, "gz")) {
        return gzip.compress(data_arg, Dynamic.initInt(9));
    } else if (std.mem.eql(u8, fmt, "bz2") or std.mem.eql(u8, fmt, "bzip2")) {
        return bz2.compress(data_arg, Dynamic.initInt(9));
    } else if (std.mem.eql(u8, fmt, "lzma") or std.mem.eql(u8, fmt, "xz")) {
        return lzma.compress(data_arg, Dynamic.initInt(lzma.FORMAT_XZ), Dynamic.initInt(lzma.CHECK_CRC32), Dynamic.initInt(lzma.PRESET_DEFAULT));
    } else if (std.mem.eql(u8, fmt, "zstd") or std.mem.eql(u8, fmt, "zstandard")) {
        return zstd.compress(data_arg, Dynamic.initInt(zstd.COMPRESSION_LEVEL_DEFAULT));
    } else {
        return zlib.compress(data_arg, Dynamic.initInt(zlib.Z_DEFAULT_COMPRESSION));
    }
}

pub fn decompress(data_arg: anytype, fmt_arg: anytype) anyerror!Dynamic {
    const fmt = toSlice(Dynamic.fromAny(fmt_arg));
    if (std.mem.eql(u8, fmt, "gzip") or std.mem.eql(u8, fmt, "gz")) {
        return gzip.decompress(data_arg);
    } else if (std.mem.eql(u8, fmt, "bz2") or std.mem.eql(u8, fmt, "bzip2")) {
        return bz2.decompress(data_arg);
    } else if (std.mem.eql(u8, fmt, "lzma") or std.mem.eql(u8, fmt, "xz")) {
        return lzma.decompress(data_arg);
    } else if (std.mem.eql(u8, fmt, "zstd") or std.mem.eql(u8, fmt, "zstandard")) {
        return zstd.decompress(data_arg);
    } else {
        return zlib.decompress(data_arg, Dynamic.initInt(zlib.MAX_WBITS));
    }
}

fn dyn_compress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const fmt = if (args.len > 1) args[1] else Dynamic.initStr("zlib");
    return compress(args[0], fmt);
}

fn dyn_decompress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const fmt = if (args.len > 1) args[1] else Dynamic.initStr("zlib");
    return decompress(args[0], fmt);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "compress")) return Dynamic{ .value = .{ .func_type_slice = dyn_compress } };
    if (std.mem.eql(u8, attr, "decompress")) return Dynamic{ .value = .{ .func_type_slice = dyn_decompress } };
    if (std.mem.eql(u8, attr, "zstd")) return zstd.get_module_dict();
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
