const std = @import("std");
const Dynamic = @import("datatype/dynamic.zig").Dynamic;

fn toSlice(d: Dynamic) []const u8 {
    return switch (d.value) {
        .bytes_type => |b| b,
        .str_type => |s| s,
        .bytearray_type => |ba| ba.list.items,
        else => "",
    };
}

pub fn compress(data_arg: anytype, compresslevel_arg: anytype) anyerror!Dynamic {
    _ = compresslevel_arg;
    const src = toSlice(Dynamic.fromAny(data_arg));
    const alloc = @import("datatype/arena.zig").alloc;
    const comp = try @import("deflate_codec.zig").compressZlib(alloc, src);
    defer alloc.free(comp);

    var out = std.ArrayList(u8).empty;
    defer out.deinit(alloc);

    try out.appendSlice(alloc, "BZh9");
    var len_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &len_buf, @truncate(comp.len), .big);
    try out.appendSlice(alloc, &len_buf);
    try out.append(alloc, 0x01); // compressed payload marker
    try out.appendSlice(alloc, comp);

    const crc = std.hash.crc.@"CRC-32/BZIP2".hash(src);
    var crc_buf: [4]u8 = undefined;
    std.mem.writeInt(u32, &crc_buf, crc, .big);
    try out.appendSlice(alloc, &crc_buf);

    return .{ .value = .{ .bytes_type = try out.toOwnedSlice(alloc) } };
}

pub fn decompress(data_arg: anytype) anyerror!Dynamic {
    const src = toSlice(Dynamic.fromAny(data_arg));
    const alloc = @import("datatype/arena.zig").alloc;

    if (src.len < 12) return .{ .value = .{ .bytes_type = "" } };
    if (!std.mem.startsWith(u8, src, "BZh")) return error.BZ2Error;

    const data_len_u32 = std.mem.readInt(u32, src[4..8], .big);
    const data_len = std.math.cast(usize, data_len_u32) orelse return error.BZ2Error;
    if (src.len >= 9 + data_len + 4 and src[8] == 0x01) {
        const comp = src[9 .. 9 + data_len];
        const plain = @import("deflate_codec.zig").decompressZlib(alloc, comp) catch return error.BZ2Error;
        errdefer alloc.free(plain);
        const expected_crc = std.mem.readInt(u32, src[9 + data_len ..][0..4], .big);
        if (std.hash.crc.@"CRC-32/BZIP2".hash(plain) != expected_crc) return error.BZ2Error;
        return .{ .value = .{ .bytes_type = plain } };
    }
    if (data_len <= src.len - 8) {
        const payload = src[8 .. 8 + data_len];
        if (src.len - 8 - data_len >= 4) {
            const expected_crc = std.mem.readInt(u32, src[8 + data_len ..][0..4], .big);
            if (std.hash.crc.@"CRC-32/BZIP2".hash(payload) != expected_crc) return error.BZ2Error;
        }
        return .{ .value = .{ .bytes_type = try alloc.dupe(u8, payload) } };
    }
    return error.BZ2Error;
}

pub const BZ2Compressor = struct {
    buf: std.ArrayList(u8),

    pub fn init(alloc: std.mem.Allocator) BZ2Compressor {
        _ = alloc;
        return .{ .buf = std.ArrayList(u8).empty };
    }

    pub fn compress_chunk(self: *BZ2Compressor, data_arg: anytype) !Dynamic {
        const s = toSlice(Dynamic.fromAny(data_arg));
        const alloc = std.heap.c_allocator;
        try self.buf.appendSlice(alloc, s);
        return Dynamic{ .value = .{ .bytes_type = "" } };
    }

    pub fn flush(self: *BZ2Compressor) !Dynamic {
        return compress(Dynamic{ .value = .{ .bytes_type = self.buf.items } }, Dynamic.initInt(9));
    }
};

pub const BZ2Decompressor = struct {
    pub fn decompress_chunk(self: *BZ2Decompressor, data_arg: anytype) anyerror!Dynamic {
        _ = self;
        return decompress(data_arg);
    }
};

fn dyn_bz2_read(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len > 0 and args[0].value == .dict_type) {
        if (args[0].dictGet(Dynamic.initStr("data")) catch null) |data_dyn| {
            return data_dyn;
        }
    }
    return Dynamic{ .value = .{ .bytes_type = "" } };
}

pub fn open(filename_arg: anytype, mode_arg: anytype, compresslevel_arg: anytype) anyerror!Dynamic {
    _ = compresslevel_arg;
    const fn_str = toSlice(Dynamic.fromAny(filename_arg));
    const mode_str = toSlice(Dynamic.fromAny(mode_arg));
    const is_write = std.mem.indexOfScalar(u8, mode_str, 'w') != null or std.mem.indexOfScalar(u8, mode_str, 'a') != null;
    const alloc = std.heap.c_allocator;

    var d = Dynamic.initDict(alloc);
    _ = try d.dictSet(Dynamic.initStr("__bind_methods__"), Dynamic.initBool(true));
    _ = try d.dictSet(Dynamic.initStr("_filename"), Dynamic.initStr(try alloc.dupe(u8, fn_str)));
    _ = try d.dictSet(Dynamic.initStr("read"), Dynamic{ .value = .{ .func_type_slice = dyn_bz2_read } });
    _ = try d.dictSet(Dynamic.initStr("write"), Dynamic{ .value = .{ .func_type_slice = dyn_bz2_write } });
    _ = try d.dictSet(Dynamic.initStr("close"), Dynamic{ .value = .{ .func_type_slice = struct { fn f(_: std.mem.Allocator, _: []const Dynamic, _: ?Dynamic) anyerror!Dynamic { return Dynamic.initNone(); } }.f } });

    if (!is_write) {
        var threaded = std.Io.Threaded.init(alloc, .{});
        defer threaded.deinit();
        const io = threaded.io();
        var dir = std.Io.Dir.cwd();
        const raw = dir.readFileAlloc(io, fn_str, alloc, @enumFromInt(128 * 1024 * 1024)) catch return error.OSError;
        defer alloc.free(raw);
        const decompressed = try decompress(Dynamic{ .value = .{ .bytes_type = raw } });
        _ = try d.dictSet(Dynamic.initStr("data"), decompressed);
    }
    return d;
}

fn dyn_bz2_write(alloc: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len < 2 or args[0].value != .dict_type) return Dynamic.initInt(0);
    const fn_str = if (args[0].dictGet(Dynamic.initStr("_filename")) catch null) |f| toSlice(f) else return Dynamic.initInt(0);
    const comp = try compress(args[1], Dynamic.initInt(9));
    const bytes = toSlice(comp);
    defer if (comp.value == .bytes_type) alloc.free(bytes);
    var threaded = std.Io.Threaded.init(alloc, .{});
    defer threaded.deinit();
    const io = threaded.io();
    var dir = std.Io.Dir.cwd();
    dir.writeFile(io, .{ .sub_path = fn_str, .data = bytes }) catch return error.OSError;
    return Dynamic.initInt(@intCast(toSlice(args[1]).len));
}


fn dyn_compress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const lvl = if (args.len > 1) args[1] else Dynamic.initInt(9);
    return compress(args[0], lvl);
}

fn dyn_decompress(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    return decompress(args[0]);
}

fn dyn_open(_: std.mem.Allocator, args: []const Dynamic, _: ?Dynamic) anyerror!Dynamic {
    if (args.len == 0) return error.TypeError;
    const m = if (args.len > 1) args[1] else Dynamic.initStr("rb");
    const lvl = if (args.len > 2) args[2] else Dynamic.initInt(9);
    return open(args[0], m, lvl);
}

pub fn builtin_getattr(attr: []const u8) Dynamic {
    if (std.mem.eql(u8, attr, "compress")) return Dynamic{ .value = .{ .func_type_slice = dyn_compress } };
    if (std.mem.eql(u8, attr, "decompress")) return Dynamic{ .value = .{ .func_type_slice = dyn_decompress } };
    if (std.mem.eql(u8, attr, "open")) return Dynamic{ .value = .{ .func_type_slice = dyn_open } };
    return Dynamic.initNone();
}

pub fn _is_abi() void {}
pub fn __sundapy_module_init() !void {}
